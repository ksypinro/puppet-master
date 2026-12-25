import Darwin
import Foundation

struct NativeRecoveryIndexEntry: Codable, Sendable {
    let actionID: String
    let journalDirectory: String
    let leaseEpoch: String
    var state: String
    let createdAt: String
    var updatedAt: String

    enum CodingKeys: String, CodingKey {
        case actionID = "action_id", journalDirectory = "journal_directory", leaseEpoch = "lease_epoch"
        case state, createdAt = "created_at", updatedAt = "updated_at"
    }
}

private struct NativeRecoveryIndexDocument: Codable {
    let schema: String
    let version: Int
    var entries: [NativeRecoveryIndexEntry]
}

/// Cross-root durable fence for actions sharing one logged-in desktop session. The index is
/// stored beside the canonical lease, independently of MACOS_DRIVER_STATE_DIR.
final class NativeRecoveryIndex {
    static var production: NativeRecoveryIndex { NativeRecoveryIndex(directory: RuntimePaths.desktopSessionDirectory) }

    private let directory: URL
    private let indexURL: URL
    private let lockURL: URL

    init(directory: URL) {
        self.directory = directory.standardizedFileURL
        indexURL = self.directory.appendingPathComponent("recovery-index.json")
        lockURL = self.directory.appendingPathComponent("recovery-index.lock")
    }

    func ensureMutationAdmission(excludingActionID: String? = nil) throws {
        try withLock {
            let document = try read()
            for entry in document.entries where entry.state == "unresolved" && entry.actionID != excludingActionID {
                try validateReferencedJournal(entry)
                throw DriverError(code: "JOURNAL_RECOVERY_REQUIRED",
                    message: "An unresolved desktop action in another journal root fences new mutations. Reconcile its recorded action before continuing.")
            }
        }
    }

    func register(actionID: String, journalDirectory: URL, leaseEpoch: String) throws {
        guard valid(actionID, limit: 128), valid(leaseEpoch, limit: 128), journalDirectory.path.hasPrefix("/") else {
            throw DriverError(code: "RECOVERY_INDEX_INVALID", message: "The recovery-index action identity is invalid.")
        }
        try withLock {
            var document = try read()
            if let existing = document.entries.first(where: { $0.actionID == actionID }) {
                guard existing.leaseEpoch == leaseEpoch,
                      existing.journalDirectory == journalDirectory.standardizedFileURL.path else {
                    throw DriverError(code: "RECOVERY_INDEX_CONFLICT", message: "The action is already indexed under a different lease or journal.")
                }
                return
            }
            let now = ISO8601DateFormatter().string(from: Date())
            if document.entries.count >= 4096 { document.entries.removeAll { $0.state == "resolved" } }
            guard document.entries.count < 4096 else {
                throw DriverError(code: "RECOVERY_INDEX_FULL", message: "The desktop recovery index is full of unresolved work; manual recovery is required.")
            }
            document.entries.append(NativeRecoveryIndexEntry(actionID: actionID,
                journalDirectory: journalDirectory.standardizedFileURL.path, leaseEpoch: leaseEpoch,
                state: "unresolved", createdAt: now, updatedAt: now))
            try write(document)
        }
    }

    func resolve(actionID: String) throws {
        guard valid(actionID, limit: 128) else { throw DriverError(code: "RECOVERY_INDEX_INVALID", message: "The recovery-index action identity is invalid.") }
        try withLock {
            var document = try read()
            guard let index = document.entries.firstIndex(where: { $0.actionID == actionID }) else { return }
            guard document.entries[index].state == "unresolved" else { return }
            document.entries[index].state = "resolved"
            document.entries[index].updatedAt = ISO8601DateFormatter().string(from: Date())
            try write(document)
        }
    }

    func recordedState(actionID: String, journalDirectory: URL) throws -> String {
        try withLock {
            let matches = try read().entries.filter { $0.actionID == actionID }
            guard matches.count == 1, let entry = matches.first,
                  entry.journalDirectory == journalDirectory.standardizedFileURL.path,
                  entry.state == "unresolved" || entry.state == "resolved" else {
                throw DriverError(code: "RECOVERY_INDEX_CONFLICT", message: "Recovery must name the exact indexed action and retained journal.")
            }
            try validateReferencedJournal(entry)
            return entry.state
        }
    }

    /// The one indexed entry for an action whose journal directory is affirmatively missing,
    /// with the nearest ancestor that still exists.
    func lostJournalEntry(actionID: String) throws -> (NativeRecoveryIndexEntry, ancestor: String) {
        try withLock { try lostJournalEntry(actionID: actionID, in: try read()) }
    }

    /// Runs `record` under the index lock, then releases only this entry. `record` must make
    /// the operator disposition durable; if it throws, the entry stays unresolved.
    func releaseLostJournalEntry<T>(actionID: String, record: (NativeRecoveryIndexEntry) throws -> T) throws -> T {
        try withLock {
            var document = try read()
            let (entry, _) = try lostJournalEntry(actionID: actionID, in: document)
            let result = try record(entry)
            if entry.state == "unresolved" {
                for index in document.entries.indices where document.entries[index].actionID == actionID {
                    document.entries[index].state = "resolved"
                    document.entries[index].updatedAt = ISO8601DateFormatter().string(from: Date())
                }
                try write(document)
            }
            return result
        }
    }

    private func lostJournalEntry(actionID: String, in document: NativeRecoveryIndexDocument) throws -> (NativeRecoveryIndexEntry, ancestor: String) {
        let matches = document.entries.filter { $0.actionID == actionID }
        guard matches.count == 1, let entry = matches.first else {
            throw DriverError(code: "RECOVERY_INDEX_CONFLICT", message: "Recovery must name one exact indexed action.")
        }
        guard let ancestor = NativeLostJournalRecovery.nearestAncestorOfMissing(entry.journalDirectory) else {
            throw DriverError(code: "JOURNAL_NOT_LOST", message: "The indexed journal directory still exists or its absence cannot be proven. Use recovery-inspect with the retained journal.")
        }
        return (entry, ancestor)
    }

    private func validateReferencedJournal(_ entry: NativeRecoveryIndexEntry) throws {
        guard entry.journalDirectory.hasPrefix("/"), entry.journalDirectory.utf8.count < 4096 else {
            throw DriverError(code: "JOURNAL_RECOVERY_REQUIRED", message: "An indexed journal path is invalid; mutation admission remains fenced.")
        }
        let directoryURL = URL(fileURLWithPath: entry.journalDirectory, isDirectory: true)
        var directoryInfo = stat()
        guard lstat(directoryURL.path, &directoryInfo) == 0,
              directoryInfo.st_mode & S_IFMT == S_IFDIR,
              directoryInfo.st_uid == getuid(), directoryInfo.st_mode & 0o077 == 0 else {
            throw DriverError(code: "JOURNAL_RECOVERY_REQUIRED", message: "An outstanding journal directory is missing, unsafe or unreadable; mutation admission remains fenced.")
        }
        let databaseURL = directoryURL.appendingPathComponent("journal.sqlite")
        let descriptor = open(databaseURL.path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw DriverError(code: "JOURNAL_RECOVERY_REQUIRED", message: "An outstanding journal database cannot be opened; mutation admission remains fenced.") }
        defer { close(descriptor) }
        var fileInfo = stat()
        guard fstat(descriptor, &fileInfo) == 0, fileInfo.st_mode & S_IFMT == S_IFREG,
              fileInfo.st_uid == getuid(), fileInfo.st_mode & 0o077 == 0, fileInfo.st_size > 0 else {
            throw DriverError(code: "JOURNAL_RECOVERY_REQUIRED", message: "An outstanding journal database is unsafe or incomplete; mutation admission remains fenced.")
        }
        var probe: UInt8 = 0
        guard pread(descriptor, &probe, 1, 0) == 1 else {
            throw DriverError(code: "JOURNAL_RECOVERY_REQUIRED", message: "An outstanding journal database cannot be read; mutation admission remains fenced.")
        }
    }

    private func read() throws -> NativeRecoveryIndexDocument {
        try RuntimePaths.ensurePrivateDirectory(directory)
        let descriptor = open(indexURL.path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else {
            if errno == ENOENT { return NativeRecoveryIndexDocument(schema: "macos.driver.recovery_index", version: 1, entries: []) }
            throw DriverError(code: "RECOVERY_INDEX_UNAVAILABLE", message: "The desktop recovery index cannot be opened safely.")
        }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0,
              info.st_size > 0, info.st_size <= 1_048_576 else {
            throw DriverError(code: "RECOVERY_INDEX_UNAVAILABLE", message: "The desktop recovery index is unsafe or exceeds its bound.")
        }
        var bytes = Data(count: Int(info.st_size))
        var offset = 0
        let readAll = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            while offset < raw.count {
                let count = pread(descriptor, base.advanced(by: offset), raw.count - offset, off_t(offset))
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        guard readAll else { throw DriverError(code: "RECOVERY_INDEX_UNAVAILABLE", message: "The desktop recovery index could not be read completely.") }
        guard bytes.count <= 1_048_576,
              let document = try? JSONDecoder().decode(NativeRecoveryIndexDocument.self, from: bytes),
              document.schema == "macos.driver.recovery_index", document.version == 1,
              document.entries.count <= 4096,
              document.entries.allSatisfy({ valid($0.actionID, limit: 128) && valid($0.leaseEpoch, limit: 128) && ["unresolved", "resolved"].contains($0.state) }) else {
            throw DriverError(code: "RECOVERY_INDEX_UNAVAILABLE", message: "The desktop recovery index is malformed; mutation admission remains fenced.")
        }
        return document
    }

    private func write(_ document: NativeRecoveryIndexDocument) throws {
        let bytes = try JSONEncoder.sorted.encode(document)
        guard bytes.count <= 1_048_576 else { throw DriverError(code: "RECOVERY_INDEX_FULL", message: "The desktop recovery index exceeds its storage bound.") }
        try RuntimePaths.ensurePrivateDirectory(directory)
        let temporary = directory.appendingPathComponent("recovery-index.\(UUID().uuidString).tmp")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw DriverError(code: "RECOVERY_INDEX_WRITE_FAILED", message: "Could not create a private recovery-index update.") }
        defer { close(descriptor); _ = unlink(temporary.path) }
        var offset = 0
        let written = bytes.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return bytes.isEmpty }
            while offset < raw.count {
                let count = Darwin.write(descriptor, base.advanced(by: offset), raw.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        guard written, fsync(descriptor) == 0, rename(temporary.path, indexURL.path) == 0 else {
            throw DriverError(code: "RECOVERY_INDEX_WRITE_FAILED", message: "Could not durably replace the desktop recovery index.")
        }
        let directoryFD = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard directoryFD >= 0 else { throw DriverError(code: "RECOVERY_INDEX_WRITE_FAILED", message: "Could not sync the desktop recovery-index directory.") }
        defer { close(directoryFD) }
        guard fsync(directoryFD) == 0 else { throw DriverError(code: "RECOVERY_INDEX_WRITE_FAILED", message: "Could not sync the desktop recovery-index directory.") }
    }

    private func withLock<T>(_ body: () throws -> T) throws -> T {
        try RuntimePaths.ensurePrivateDirectory(directory)
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw DriverError(code: "RECOVERY_INDEX_UNAVAILABLE", message: "Could not open the desktop recovery-index lock.") }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            throw DriverError(code: "RECOVERY_INDEX_UNAVAILABLE", message: "The desktop recovery-index lock is unsafe.")
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            throw DriverError(code: "RECOVERY_INDEX_BUSY", message: "Another process is updating desktop recovery state.")
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        return try body()
    }

    private func valid(_ value: String, limit: Int) -> Bool { !value.isEmpty && value.utf8.count <= limit }
}
