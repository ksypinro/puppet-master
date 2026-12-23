import Darwin
import Foundation

/// An input that this driver may release. This type intentionally cannot represent
/// arbitrary system-wide state; entries exist only after this driver prepared a down.
enum NativeHeldInput: Codable, Sendable, Hashable {
    case key(virtualKey: UInt16)
    case button(NativeEventButton)

    private enum CodingKeys: String, CodingKey { case kind, key, button }
    private enum Kind: String, Codable { case key, button }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        switch try values.decode(Kind.self, forKey: .kind) {
        case .key:
            let key = try values.decode(UInt16.self, forKey: .key)
            guard key <= 127 else { throw DecodingError.dataCorruptedError(forKey: .key, in: values, debugDescription: "Invalid virtual key") }
            self = .key(virtualKey: key)
        case .button:
            self = .button(try values.decode(NativeEventButton.self, forKey: .button))
        }
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .key(let key):
            try values.encode(Kind.key, forKey: .kind)
            try values.encode(key, forKey: .key)
        case .button(let button):
            try values.encode(Kind.button, forKey: .kind)
            try values.encode(button, forKey: .button)
        }
    }
}

struct NativeHeldInputRecord: Codable, Sendable, Equatable {
    let actionID: String
    let workerEpoch: UInt64
    let input: NativeHeldInput
    let pointerPosition: NativeDesktopPoint?
    let preparedAtMonotonicNS: UInt64
    enum CodingKeys: String, CodingKey {
        case actionID = "action_id", workerEpoch = "worker_epoch", input
        case pointerPosition = "pointer_position"
        case preparedAtMonotonicNS = "prepared_at_monotonic_ns"
    }
}

struct NativeHeldInputLedgerSnapshot: Codable, Sendable, Equatable {
    let version: Int
    let generation: UInt64
    let unresolved: Bool
    let entries: [NativeHeldInputRecord]
}

enum NativeHeldInputLedgerError: Error, Equatable {
    case invalidRecord, duplicate, missing, unsafeStorage, persistence
}

protocol NativeHeldInputLedger {
    func snapshot() throws -> NativeHeldInputLedgerSnapshot
    func prepare(_ record: NativeHeldInputRecord) throws
    func confirmReleased(actionID: String, workerEpoch: UInt64, input: NativeHeldInput) throws
    func markUnresolved() throws
    func markResolved() throws
}

/// A serial, atomically replaced ownership record. A down is never posted until its
/// possible ownership is durable. An up never clears ownership until its post succeeds.
final class FileNativeHeldInputLedger: NativeHeldInputLedger {
    private let lock = NSLock()
    private let directory: URL
    private var state: NativeHeldInputLedgerSnapshot
    private var persistenceFailed = false

    init(directory: URL = RuntimePaths.inputWatchdogDirectory) throws {
        self.directory = directory
        try RuntimePaths.ensurePrivateDirectory(directory)
        state = try Self.read(directory: directory)
    }

    func snapshot() throws -> NativeHeldInputLedgerSnapshot {
        lock.lock(); defer { lock.unlock() }
        // Cleanup still needs the last known owned set when persistence is broken.
        return NativeHeldInputLedgerSnapshot(version: state.version, generation: state.generation,
            unresolved: state.unresolved || persistenceFailed, entries: state.entries)
    }

    func prepare(_ record: NativeHeldInputRecord) throws {
        lock.lock(); defer { lock.unlock() }
        guard !persistenceFailed else { throw NativeHeldInputLedgerError.persistence }
        guard !record.actionID.isEmpty, record.actionID.utf8.count <= 128,
              record.workerEpoch > 0, record.preparedAtMonotonicNS > 0 else { throw NativeHeldInputLedgerError.invalidRecord }
        guard !state.entries.contains(where: { $0.input == record.input }) else { throw NativeHeldInputLedgerError.duplicate }
        try commit(NativeHeldInputLedgerSnapshot(version: 1, generation: state.generation &+ 1,
            unresolved: true, entries: state.entries + [record]))
    }

    func confirmReleased(actionID: String, workerEpoch: UInt64, input: NativeHeldInput) throws {
        lock.lock(); defer { lock.unlock() }
        guard let index = state.entries.firstIndex(where: {
            $0.actionID == actionID && $0.workerEpoch == workerEpoch && $0.input == input
        }) else { throw NativeHeldInputLedgerError.missing }
        var entries = state.entries
        entries.remove(at: index)
        try commit(NativeHeldInputLedgerSnapshot(version: 1, generation: state.generation &+ 1,
            unresolved: state.unresolved || !entries.isEmpty, entries: entries))
    }

    func markUnresolved() throws {
        lock.lock(); defer { lock.unlock() }
        try commit(NativeHeldInputLedgerSnapshot(version: 1, generation: state.generation &+ 1,
            unresolved: true, entries: state.entries))
    }

    func markResolved() throws {
        lock.lock(); defer { lock.unlock() }
        guard state.entries.isEmpty else { throw NativeHeldInputLedgerError.missing }
        try commit(NativeHeldInputLedgerSnapshot(version: 1, generation: state.generation &+ 1,
            unresolved: false, entries: []))
    }

    private func commit(_ next: NativeHeldInputLedgerSnapshot) throws {
        do {
            let url = directory.appendingPathComponent("native-held-input.json")
            let data = try JSONEncoder.sorted.encode(next)
            guard data.count <= 65_536 else { throw NativeHeldInputLedgerError.persistence }
            let temporary = directory.appendingPathComponent(".held-" + UUID().uuidString.lowercased())
            let file = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard file >= 0 else { throw NativeHeldInputLedgerError.persistence }
            defer { close(file); _ = unlink(temporary.path) }
            let written = data.withUnsafeBytes { raw -> Bool in
                var offset = 0
                while offset < raw.count {
                    let count = Darwin.write(file, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { return false }
                    offset += count
                }
                return true
            }
            guard written, fsync(file) == 0, rename(temporary.path, url.path) == 0 else {
                throw NativeHeldInputLedgerError.persistence
            }
            let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard fd >= 0 else { throw NativeHeldInputLedgerError.persistence }
            let synced = fsync(fd) == 0
            close(fd)
            guard synced else { throw NativeHeldInputLedgerError.persistence }
            state = next
            persistenceFailed = false
        } catch let error as NativeHeldInputLedgerError { persistenceFailed = true; throw error }
        catch { persistenceFailed = true; throw NativeHeldInputLedgerError.persistence }
    }

    private static func read(directory: URL) throws -> NativeHeldInputLedgerSnapshot {
        let url = directory.appendingPathComponent("native-held-input.json")
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW)
        if descriptor < 0 {
            if errno == ENOENT { return NativeHeldInputLedgerSnapshot(version: 1, generation: 0, unresolved: false, entries: []) }
            throw NativeHeldInputLedgerError.unsafeStorage
        }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0,
              info.st_size >= 0, info.st_size <= 65_536 else { throw NativeHeldInputLedgerError.unsafeStorage }
        do {
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 8_192)
            while true {
                let count = Darwin.read(descriptor, &buffer, buffer.count)
                if count < 0 && errno == EINTR { continue }
                guard count >= 0 else { throw NativeHeldInputLedgerError.unsafeStorage }
                if count == 0 { break }
                guard data.count + count <= 65_536 else { throw NativeHeldInputLedgerError.unsafeStorage }
                data.append(contentsOf: buffer.prefix(count))
            }
            let value = try JSONDecoder().decode(NativeHeldInputLedgerSnapshot.self, from: data)
            guard value.version == 1, value.entries.count <= 256,
                  value.unresolved || value.entries.isEmpty,
                  Set(value.entries.map(\.input)).count == value.entries.count,
                  value.entries.allSatisfy({ record in
                      guard !record.actionID.isEmpty, record.workerEpoch > 0 else { return false }
                      if case .button = record.input { return record.pointerPosition != nil }
                      return true
                  }) else {
                throw NativeHeldInputLedgerError.unsafeStorage
            }
            return value
        } catch let error as NativeHeldInputLedgerError { throw error }
        catch { throw NativeHeldInputLedgerError.unsafeStorage }
    }
}
