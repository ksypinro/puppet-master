import Darwin
import Foundation

enum RuntimePaths {
    static var stateDirectory: URL {
        if let override = ProcessInfo.processInfo.environment["MACOS_DRIVER_STATE_DIR"], override.hasPrefix("/") {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("PuppetMaster/macos-driver", isDirectory: true)
    }

    /// Cross-process coordination for the logged-in GUI session. This intentionally ignores
    /// MACOS_DRIVER_STATE_DIR so isolated journals cannot create independent desktop leases.
    static var desktopSessionDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("PuppetMaster/desktop-session", isDirectory: true)
    }

    static var inputWatchdogDirectory: URL {
        desktopSessionDirectory.appendingPathComponent("input-watchdog", isDirectory: true)
    }

    static func ensurePrivateDirectory(_ directory: URL) throws {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
        } catch {
            throw DriverError(code: "LEASE_UNAVAILABLE", message: "Could not create the private desktop-session directory.")
        }
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            throw DriverError(code: "LEASE_UNAVAILABLE", message: "The desktop-session directory must be a real private directory owned by the current user.")
        }
    }
}

final class MutationLease {
    private let descriptor: Int32
    let leaseEpoch: String
    let canDispatch: Bool

    init(directory requestedDirectory: URL? = nil) throws {
        let directory = requestedDirectory ?? RuntimePaths.desktopSessionDirectory
        try RuntimePaths.ensurePrivateDirectory(directory)
        let lockPath = directory.appendingPathComponent("desktop-session.lease").path
        let opened = open(lockPath, O_CREAT | O_RDWR | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard opened >= 0 else { throw DriverError(code: "LEASE_UNAVAILABLE", message: "Could not open the canonical desktop mutation lease.") }
        var info = stat()
        guard fstat(opened, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(),
              info.st_mode & 0o077 == 0 else {
            close(opened)
            throw DriverError(code: "LEASE_UNAVAILABLE", message: "The mutation lease must be a private regular file owned by the current user.")
        }
        guard flock(opened, LOCK_EX | LOCK_NB) == 0 else {
            close(opened)
            throw DriverError(code: "LEASE_BUSY", message: "Another driver process owns the desktop input lease.")
        }
        do {
            if requestedDirectory == nil {
                let held = try FileNativeHeldInputLedger(directory: RuntimePaths.inputWatchdogDirectory).snapshot()
                guard !held.unresolved, held.entries.isEmpty else {
                    throw DriverError(code: "INPUT_RECOVERY_REQUIRED", message: "Canonical held-input recovery must finish before a new desktop mutation.")
                }
            }
            let epoch = UUID().uuidString.lowercased()
            let processStartIdentity = NativeSupervisor.processStartIdentity()
            guard processStartIdentity != "unavailable" else { throw DriverError(code: "LEASE_UNAVAILABLE", message: "The desktop lease owner identity is unavailable.") }
            let record = try JSONEncoder.sorted.encode(DesktopLeaseOwnershipRecord(epoch: epoch, processID: getpid(),
                processStartIdentity: processStartIdentity, acquiredAt: ISO8601DateFormatter().string(from: Date())))
            guard record.count <= 512, ftruncate(opened, 0) == 0 else { throw DriverError(code: "LEASE_UNAVAILABLE", message: "Could not persist the desktop lease epoch.") }
            var offset = 0
            let wroteAll = record.withUnsafeBytes { raw -> Bool in
                guard let base = raw.baseAddress else { return record.isEmpty }
                while offset < raw.count {
                    let count = Darwin.write(opened, base.advanced(by: offset), raw.count - offset)
                    if count < 0 && errno == EINTR { continue }
                    guard count > 0 else { return false }
                    offset += count
                }
                return true
            }
            guard wroteAll, fsync(opened) == 0 else { throw DriverError(code: "LEASE_UNAVAILABLE", message: "Could not durably persist the desktop lease epoch.") }
            let directoryFD = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard directoryFD >= 0 else { throw DriverError(code: "LEASE_UNAVAILABLE", message: "Could not sync the canonical desktop lease directory.") }
            let synced = fsync(directoryFD) == 0
            close(directoryFD)
            guard synced else { throw DriverError(code: "LEASE_UNAVAILABLE", message: "Could not sync the canonical desktop lease directory.") }
            self.descriptor = opened
            leaseEpoch = epoch
            canDispatch = requestedDirectory == nil
        } catch {
            _ = flock(opened, LOCK_UN)
            close(opened)
            throw error
        }
    }

    deinit {
        _ = flock(descriptor, LOCK_UN)
        close(descriptor)
    }
}

private struct DesktopLeaseOwnershipRecord: Codable {
    let epoch: String
    let processID: Int32
    let processStartIdentity: String
    let acquiredAt: String

    enum CodingKeys: String, CodingKey {
        case epoch, processID = "process_id", processStartIdentity = "process_start_identity", acquiredAt = "acquired_at"
    }
}

extension JSONEncoder {
    static var prettySorted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}
