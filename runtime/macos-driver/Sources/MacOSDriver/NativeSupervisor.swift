import Darwin
import Foundation

enum NativeSupervisorState: String, Codable, Sendable { case stopped, starting, ready, closing, failed }

struct NativeServiceIdentity: Codable, Equatable, Sendable {
    let executablePath: String
    let executableIdentity: String
    let buildVersion: String
    let protocolVersion: Int
    let instanceID: String
    let processID: Int32
    let processStartIdentity: String
}

struct NativeOwnedProcess: Codable, Equatable, Sendable {
    let pid: Int32
    let processStartIdentity: String
    let instanceID: String
    let executableIdentity: String
}

struct SystemNativeClock: NativeMonotonicClock { var nowNanoseconds: UInt64 { DispatchTime.now().uptimeNanoseconds } }

protocol NativeProcessLauncher {
    func launch(executable: String, arguments: [String], identity: NativeServiceIdentity) throws -> NativeOwnedProcess
    func currentStartIdentity(pid: Int32) -> String?
    func terminate(pid: Int32) throws
    func awaitReadiness(identity: NativeServiceIdentity, timeout: TimeInterval) throws -> NativeServiceIdentity
}

struct SystemNativeProcessLauncher: NativeProcessLauncher {
    let directory: URL
    init(directory: URL = RuntimePaths.stateDirectory) { self.directory = directory }
    func launch(executable: String, arguments: [String], identity: NativeServiceIdentity) throws -> NativeOwnedProcess {
        try RuntimePaths.ensurePrivateDirectory(directory)
        let log = open(directory.appendingPathComponent("native-service.log").path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, 0o600)
        let input = open("/dev/null", O_RDONLY | O_CLOEXEC)
        guard log >= 0, input >= 0 else {
            if log >= 0 { Darwin.close(log) }; if input >= 0 { Darwin.close(input) }
            throw NativeSupervisorError.launchFailed
        }
        defer { Darwin.close(log); Darwin.close(input) }
        var info = stat()
        guard fstat(log, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { throw NativeSupervisorError.launchFailed }
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw NativeSupervisorError.launchFailed }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attributes) == 0 else { throw NativeSupervisorError.launchFailed }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP)) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawn_file_actions_adddup2(&actions, input, STDIN_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, log, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, log, STDERR_FILENO) == 0 else { throw NativeSupervisorError.launchFailed }
        let strings = ([executable] + arguments).map { strdup($0)! }
        defer { strings.forEach { free($0) } }
        var argv: [UnsafeMutablePointer<CChar>?] = strings.map(Optional.some); argv.append(nil)
        var pid: pid_t = 0
        let result = executable.withCString { path in
            argv.withUnsafeMutableBufferPointer { posix_spawn(&pid, path, &actions, &attributes, $0.baseAddress, environ) }
        }
        guard result == 0, pid > 0, let start = currentStartIdentity(pid: pid), start != "unavailable" else {
            throw NativeSupervisorError.launchFailed
        }
        return NativeOwnedProcess(pid: pid, processStartIdentity: start, instanceID: identity.instanceID, executableIdentity: identity.executableIdentity)
    }
    func currentStartIdentity(pid: Int32) -> String? { NativeSupervisor.processStartIdentityFor(pid) }
    func terminate(pid: Int32) throws { guard kill(pid, SIGTERM) == 0 else { throw NativeSupervisorError.unavailable } }
    func awaitReadiness(identity: NativeServiceIdentity, timeout: TimeInterval) throws -> NativeServiceIdentity {
        let end = DispatchTime.now().uptimeNanoseconds &+ UInt64(max(0, timeout) * 1_000_000_000)
        let ipc = try NativeIPCIdentity(instanceID: identity.instanceID, processID: identity.processID, processStartIdentity: identity.processStartIdentity)
        while DispatchTime.now().uptimeNanoseconds < end {
            do {
                let client = try NativeClient(workPath: directory.appendingPathComponent(NativeServiceLifecycle.workName).path, controlPath: directory.appendingPathComponent(NativeServiceLifecycle.controlName).path, identity: ipc, timeout: min(0.2, timeout))
                let control = NativeServiceControl(operation: "handshake", identity: identity)
                let bytes = try client.request(channel: .control, requestID: UUID().uuidString, payload: JSONEncoder().encode(control))
                let status = try JSONDecoder().decode(NativeLifecycleStatus.self, from: bytes)
                guard status.ready, status.processID == identity.processID, status.instanceID == identity.instanceID,
                      status.executableIdentity == identity.executableIdentity, status.buildVersion == identity.buildVersion,
                      status.protocolVersion == identity.protocolVersion,
                      currentStartIdentity(pid: identity.processID) == identity.processStartIdentity else { throw NativeSupervisorError.identityMismatch }
                return identity
            } catch let error as NativeSupervisorError { throw error }
            catch { Thread.sleep(forTimeInterval: 0.025) }
        }
        throw NativeSupervisorError.timeout
    }
}

protocol NativeOwnedRecordStore {
    func load() throws -> NativeOwnedProcess?
    func save(_ record: NativeOwnedProcess) throws
    func clear() throws
}

struct NativeSupervisorConfiguration: Sendable {
    let stateDirectory: URL
    let executablePath: String
    let executableIdentity: String
    let buildVersion: String
    let protocolVersion: Int
    let startupTimeout: TimeInterval
    let lockTimeout: TimeInterval
    let idleTimeout: TimeInterval
    let maximumStartupTimeout: TimeInterval
}

enum NativeSupervisorError: Error, Equatable { case busy, timeout, identityMismatch, launchFailed, unsafeShutdown, unavailable, closed }

final class NativeSupervisor: @unchecked Sendable {
    private let lock = NSCondition()
    private let clock: NativeMonotonicClock
    private let launcher: NativeProcessLauncher
    private let records: NativeOwnedRecordStore
    private let configuration: NativeSupervisorConfiguration
    private var state: NativeSupervisorState = .stopped
    private var identity: NativeServiceIdentity?
    private var activeMutations = 0
    private var heldInput = false
    private var unresolvedWork = false
    private var lastUse: UInt64
    private var startupOwner = false

    init(configuration: NativeSupervisorConfiguration, launcher: NativeProcessLauncher, clock: NativeMonotonicClock, records: NativeOwnedRecordStore) {
        self.configuration = configuration; self.launcher = launcher; self.clock = clock; self.records = records; lastUse = clock.nowNanoseconds
    }

    func start() throws -> NativeServiceIdentity {
        let deadline = clock.nowNanoseconds &+ nanos(configuration.lockTimeout)
        lock.lock()
        while startupOwner {
            if clock.nowNanoseconds >= deadline { lock.unlock(); throw NativeSupervisorError.busy }
            _ = lock.wait(until: Date(timeIntervalSinceNow: min(0.025, max(0.001, Double(deadline &- clock.nowNanoseconds) / 1e9))))
        }
        if state == .ready, let identity { lastUse = clock.nowNanoseconds; lock.unlock(); return identity }
        startupOwner = true; state = .starting; lock.unlock()
        defer { lock.lock(); startupOwner = false; lock.broadcast(); lock.unlock() }
        do {
            return try withCrossProcessLock {
            if let existing = try records.load(), existing.executableIdentity == configuration.executableIdentity,
               existing.processStartIdentity == launcher.currentStartIdentity(pid: existing.pid) {
                let existingIdentity = NativeServiceIdentity(executablePath: configuration.executablePath, executableIdentity: existing.executableIdentity,
                    buildVersion: configuration.buildVersion, protocolVersion: configuration.protocolVersion, instanceID: existing.instanceID,
                    processID: existing.pid, processStartIdentity: existing.processStartIdentity)
                let ready = try launcher.awaitReadiness(identity: existingIdentity, timeout: min(configuration.startupTimeout, configuration.maximumStartupTimeout))
                try acceptReadiness(ready, expected: existingIdentity)
                lock.lock(); identity = existingIdentity; state = .ready; lastUse = clock.nowNanoseconds; lock.unlock()
                return existingIdentity
            }
            try recoverStaleOwnedProcess()
            let instance = UUID().uuidString.lowercased()
            let local = NativeServiceIdentity(executablePath: configuration.executablePath, executableIdentity: configuration.executableIdentity,
                buildVersion: configuration.buildVersion, protocolVersion: configuration.protocolVersion, instanceID: instance,
                processID: getpid(), processStartIdentity: Self.processStartIdentity())
            let child = try launcher.launch(executable: configuration.executablePath, arguments: ["native-service", "--instance-id", instance], identity: local)
            do {
                let childIdentity = NativeServiceIdentity(executablePath: configuration.executablePath, executableIdentity: configuration.executableIdentity,
                    buildVersion: configuration.buildVersion, protocolVersion: configuration.protocolVersion, instanceID: instance,
                    processID: child.pid, processStartIdentity: child.processStartIdentity)
                guard child.instanceID == instance, child.executableIdentity == configuration.executableIdentity,
                      child.processStartIdentity == launcher.currentStartIdentity(pid: child.pid),
                      childIdentity.protocolVersion == configuration.protocolVersion,
                      childIdentity.buildVersion == configuration.buildVersion,
                      childIdentity.executablePath == configuration.executablePath else { throw NativeSupervisorError.identityMismatch }
                let ready = try launcher.awaitReadiness(identity: childIdentity, timeout: min(configuration.startupTimeout, configuration.maximumStartupTimeout))
                try acceptReadiness(ready, expected: childIdentity)
                try records.save(child)
                lock.lock(); identity = childIdentity; state = .ready; lastUse = clock.nowNanoseconds; lock.unlock()
                return childIdentity
            } catch {
                // Startup is the only point where this freshly launched child may be cleaned up.
                // Recheck its OS process-start token first so a reused PID is never signaled.
                if launcher.currentStartIdentity(pid: child.pid) == child.processStartIdentity {
                    try? launcher.terminate(pid: child.pid)
                }
                throw error
            }
            }
        } catch { lock.lock(); state = .failed; identity = nil; lock.unlock(); throw error }
    }

    func acceptReadiness(_ candidate: NativeServiceIdentity, expected: NativeServiceIdentity) throws {
        guard candidate == expected, candidate.executableIdentity == configuration.executableIdentity,
              candidate.buildVersion == configuration.buildVersion, candidate.protocolVersion == configuration.protocolVersion,
              candidate.processStartIdentity == launcher.currentStartIdentity(pid: candidate.processID),
              !candidate.instanceID.isEmpty else { throw NativeSupervisorError.identityMismatch }
    }

    func status() -> (NativeSupervisorState, NativeServiceIdentity?) { lock.lock(); defer { lock.unlock() }; return (state, identity) }
    func setOutstanding(activeMutations: Int, heldInput: Bool, unresolvedWork: Bool) {
        lock.lock(); self.activeMutations = max(0, activeMutations); self.heldInput = heldInput; self.unresolvedWork = unresolvedWork; lock.unlock()
    }

    @discardableResult func close() throws -> Bool {
        lock.lock()
        guard state == .ready, let identity else { lock.unlock(); return false }
        guard activeMutations == 0, !heldInput, !unresolvedWork else { lock.unlock(); throw NativeSupervisorError.unsafeShutdown }
        state = .closing; lock.unlock()
        guard launcher.currentStartIdentity(pid: identity.processID) == identity.processStartIdentity else {
            lock.lock(); state = .failed; self.identity = nil; lock.unlock(); throw NativeSupervisorError.identityMismatch
        }
        try launcher.terminate(pid: identity.processID)
        try records.clear()
        lock.lock(); state = .stopped; self.identity = nil; lock.unlock(); return true
    }

    func shutdownIfIdle() throws -> Bool {
        lock.lock()
        guard state == .ready else { lock.unlock(); return false }
        if activeMutations > 0 || heldInput || unresolvedWork { lock.unlock(); throw NativeSupervisorError.unsafeShutdown }
        let idle = clock.nowNanoseconds &- lastUse >= nanos(configuration.idleTimeout)
        lock.unlock()
        return idle ? try close() : false
    }

    private func recoverStaleOwnedProcess() throws {
        guard let old = try records.load() else { return }
        if let current = launcher.currentStartIdentity(pid: old.pid) {
            guard current == old.processStartIdentity else { throw NativeSupervisorError.identityMismatch }
            try launcher.terminate(pid: old.pid)
        }
        try records.clear()
    }
    private func withCrossProcessLock<T>(_ body: () throws -> T) throws -> T {
        let directory = configuration.stateDirectory
        try NativeServiceLifecycle.ensurePrivateDirectory(directory)
        let path = directory.appendingPathComponent("native-service.lock").path
        let fd = open(path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw NativeSupervisorError.unavailable }
        defer { _ = flock(fd, LOCK_UN); Darwin.close(fd) }
        var lockStat = stat()
        guard fstat(fd, &lockStat) == 0, lockStat.st_mode & S_IFMT == S_IFREG,
              lockStat.st_uid == getuid(), fchmod(fd, 0o600) == 0 else { throw NativeSupervisorError.unavailable }
        let end = DispatchTime.now().uptimeNanoseconds &+ nanos(configuration.lockTimeout)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            if errno != EWOULDBLOCK && errno != EAGAIN { throw NativeSupervisorError.unavailable }
            if DispatchTime.now().uptimeNanoseconds >= end { throw NativeSupervisorError.busy }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return try body()
    }
    private func nanos(_ seconds: TimeInterval) -> UInt64 { UInt64(max(0, min(seconds, 30)) * 1_000_000_000) }
    static func processStartIdentity() -> String {
        processStartIdentityFor(getpid()) ?? "unavailable"
    }
    static func processStartIdentityFor(_ pid: Int32) -> String? {
        // Nonzero arg includes exited children awaiting reaping (XNU proc_info).
        var info = proc_bsdinfo(); let size = proc_pidinfo(pid, PROC_PIDTBSDINFO, 1, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        guard size == MemoryLayout<proc_bsdinfo>.size else {
            if kill(pid, 0) != 0 && errno == ESRCH { return nil }
            return "unavailable"
        }
        // A zombie has exited and cannot execute work or hold input. Its PID may
        // remain until the owning parent reaps it; that delay is not live authority.
        if info.pbi_status == UInt32(SZOMB) { return nil }
        return "\(info.pbi_start_tvsec):\(info.pbi_start_tvusec)"
    }
}

final class FileNativeOwnedRecordStore: NativeOwnedRecordStore {
    private let url: URL
    init(directory: URL, filename: String = "native-service.owned") { url = directory.appendingPathComponent(filename) }
    func load() throws -> NativeOwnedProcess? {
        var st = stat(); guard lstat(url.path, &st) == 0 else { if errno == ENOENT { return nil }; throw NativeSupervisorError.unavailable }
        guard st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid(), st.st_mode & 0o777 == 0o600 else { throw NativeSupervisorError.unavailable }
        return try JSONDecoder().decode(NativeOwnedProcess.self, from: Data(contentsOf: url))
    }
    func save(_ record: NativeOwnedProcess) throws {
        let bytes = try JSONEncoder().encode(record)
        let temp = url.deletingLastPathComponent().appendingPathComponent(".native-service.owned.\(UUID().uuidString)")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw NativeSupervisorError.unavailable }
        do {
            try bytes.withUnsafeBytes { raw in guard write(fd, raw.baseAddress, raw.count) == raw.count else { throw NativeSupervisorError.unavailable } }
            guard fsync(fd) == 0 else { throw NativeSupervisorError.unavailable }
            Darwin.close(fd)
            guard rename(temp.path, url.path) == 0 else { throw NativeSupervisorError.unavailable }
            let dirFD = open(url.deletingLastPathComponent().path, O_RDONLY); if dirFD >= 0 { _ = fsync(dirFD); Darwin.close(dirFD) }
        } catch { Darwin.close(fd); _ = unlink(temp.path); throw error }
    }
    func clear() throws { if unlink(url.path) != 0 && errno != ENOENT { throw NativeSupervisorError.unavailable } }
}
