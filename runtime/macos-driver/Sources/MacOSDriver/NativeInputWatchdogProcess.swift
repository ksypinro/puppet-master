import CoreGraphics
import Darwin
import Foundation

private struct NativeWatchdogIPCRequest: Codable {
    let instanceID: String
    let requestID: String
    let operation: String
    let payload: Data
}

private struct NativeWatchdogIPCResponse: Codable {
    let instanceID: String
    let requestID: String
    let ready: Bool
    let payload: Data
    let error: String?
}

private struct NativeWatchdogExecutePayload: Codable {
    let sequence: NativeEventSequence
    let permit: NativeDispatchPermit
    let cancellationGeneration: UInt64
}

struct NativeWatchdogGuardChallenge: Codable {
    let actionID: String
    let generation: UInt64
    let ordinal: Int
}

private struct NativeWatchdogGuardAuthorization: Codable {
    let challenge: NativeWatchdogGuardChallenge
    let allowed: Bool
}

struct NativeWatchdogCancelMessage: Codable {
    let instanceID: String
    let actionID: String
    let generation: UInt64
}

/// Control messages may arrive before their work frame. Retain only bounded future identities;
/// completed generations never cancel later work, even if an action ID is reused.
final class NativeWatchdogLiveness: NativeCancellationToken, @unchecked Sendable {
    private let lock = NSLock()
    private var lost = false
    private var active: (id: String, generation: UInt64)?
    private var cancelled = false
    private var completed: UInt64 = 0
    private var pending: [UInt64: String] = [:]
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return lost || cancelled }
    var isLost: Bool { lock.lock(); defer { lock.unlock() }; return lost }
    func markLost() { lock.lock(); lost = true; cancelled = true; lock.unlock() }
    func cancel(actionID: String, generation: UInt64) {
        lock.lock(); defer { lock.unlock() }
        guard generation > completed else { return }
        if let active {
            if active.generation == generation && active.id == actionID { cancelled = true }
        } else if pending.count < 64 {
            pending[generation] = actionID
        } else { lost = true }
    }
    func begin(actionID: String, generation: UInt64) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !lost, active == nil, generation > completed else { return false }
        active = (actionID, generation)
        cancelled = pending.removeValue(forKey: generation) == actionID
        return true
    }
    func finish(generation: UInt64) {
        lock.lock(); defer { lock.unlock() }
        guard active?.generation == generation else { return }
        completed = generation; active = nil; cancelled = false
        pending = pending.filter { $0.key > completed }
    }
}

/// Parent-side owner. The independent process holds only pipe/socket descriptors; EOF on
/// its dedicated liveness socket asks it to stop dispatch and release ledger-owned input.
final class NativeInputWatchdogProcess: @unchecked Sendable {
    private let lock = NSLock()
    private let instanceID: String
    private let pid: Int32
    private let processStartIdentity: String
    private var workFD: Int32
    private var responseFD: Int32
    private var livenessFD: Int32
    private var nextRequest: UInt64 = 0
    private let actionLock = NSLock()
    private let executionLock = NSLock()
    private var activeActionID: String?
    private var actionGeneration: UInt64 = 0

    init(instanceID: String, pid: Int32, start: String, workFD: Int32, responseFD: Int32, livenessFD: Int32) {
        self.instanceID = instanceID; self.pid = pid; processStartIdentity = start
        self.workFD = workFD; self.responseFD = responseFD; self.livenessFD = livenessFD
    }

    static func start(executable: String = CommandLine.arguments[0],
                      startupTimeout: TimeInterval = 5) throws -> NativeInputWatchdogProcess {
        try RuntimePaths.ensurePrivateDirectory(RuntimePaths.inputWatchdogDirectory)
        var toChild = [Int32](repeating: -1, count: 2)
        var fromChild = [Int32](repeating: -1, count: 2)
        var liveness = [Int32](repeating: -1, count: 2)
        guard pipe(&toChild) == 0, pipe(&fromChild) == 0,
              socketpair(AF_UNIX, SOCK_STREAM, 0, &liveness) == 0 else {
            closeAll(toChild + fromChild + liveness); throw NativeSupervisorError.launchFailed
        }
        let instance = UUID().uuidString.lowercased()
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0, actions != nil else {
            closeAll(toChild + fromChild + liveness); throw NativeSupervisorError.launchFailed
        }
        defer { posix_spawn_file_actions_destroy(&actions) }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else {
            closeAll(toChild + fromChild + liveness); throw NativeSupervisorError.launchFailed
        }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0 else {
            closeAll(toChild + fromChild + liveness); throw NativeSupervisorError.launchFailed
        }
        let input = fcntl(toChild[0], F_DUPFD_CLOEXEC, 10)
        let output = fcntl(fromChild[1], F_DUPFD_CLOEXEC, 10)
        let live = fcntl(liveness[1], F_DUPFD_CLOEXEC, 10)
        guard input >= 0, output >= 0, live >= 0 else {
            closeAll(toChild + fromChild + liveness + [input, output, live]); throw NativeSupervisorError.launchFailed
        }
        defer { closeAll([input, output, live]) }
        for fd in toChild + fromChild + liveness {
            guard posix_spawn_file_actions_addclose(&actions, fd) == 0 else {
                closeAll(toChild + fromChild + liveness); throw NativeSupervisorError.launchFailed
            }
        }
        guard posix_spawn_file_actions_adddup2(&actions, input, STDIN_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, live, 3) == 0,
              posix_spawn_file_actions_addclose(&actions, input) == 0,
              posix_spawn_file_actions_addclose(&actions, output) == 0,
              posix_spawn_file_actions_addclose(&actions, live) == 0 else {
            closeAll(toChild + fromChild + liveness); throw NativeSupervisorError.launchFailed
        }
        let path = URL(fileURLWithPath: executable).standardizedFileURL.path
        let strings: [String] = [path, "native-input-watchdog", "--instance-id", instance, "--liveness-fd", "3"]
        let args = strings.map { strdup($0)! }
        defer { args.forEach { free($0) } }
        var argv: [UnsafeMutablePointer<CChar>?] = args.map(Optional.some); argv.append(nil)
        var child: pid_t = 0
        let spawned = path.withCString { executablePath in
            argv.withUnsafeMutableBufferPointer { buffer in posix_spawn(&child, executablePath, &actions, &attributes, buffer.baseAddress, environ) }
        }
        guard spawned == 0, child > 0, let start = NativeSupervisor.processStartIdentityFor(child), start != "unavailable" else {
            closeAll(toChild + fromChild + liveness); throw NativeSupervisorError.launchFailed
        }
        closeAll([toChild[0], fromChild[1], liveness[1]])
        let parent = NativeInputWatchdogProcess(instanceID: instance, pid: child, start: start,
            workFD: toChild[1], responseFD: fromChild[0], livenessFD: liveness[0])
        do {
            try setNonBlocking(parent.workFD); try setNonBlocking(parent.responseFD)
            let response = try parent.exchange(operation: "handshake", payload: Data(), timeout: startupTimeout)
            guard response.ready else { throw NativeSupervisorError.identityMismatch }
            return parent
        } catch {
            parent.closeChannels()
            if NativeSupervisor.processStartIdentityFor(child) == start { _ = kill(child, SIGTERM) }
            throw error
        }
    }

    func execute(_ sequence: NativeEventSequence, permit: NativeDispatchPermit,
                 timeout: TimeInterval,
                 authorizeUnit: (@Sendable (NativeEventUnit) -> Bool)? = nil) throws -> NativeWatchdogSequenceResult {
        executionLock.lock(); defer { executionLock.unlock() }
        try sequence.validate()
        actionLock.lock()
        guard actionGeneration < UInt64.max else { actionLock.unlock(); throw NativeSupervisorError.unavailable }
        actionGeneration += 1
        let generation = actionGeneration
        activeActionID = sequence.actionID
        actionLock.unlock()
        defer { actionLock.lock(); activeActionID = nil; actionLock.unlock() }
        let payload = try JSONEncoder().encode(NativeWatchdogExecutePayload(sequence: sequence,
            permit: permit, cancellationGeneration: generation))
        let response = try exchange(operation: "execute", payload: payload, timeout: timeout) { challenge in
            guard challenge.actionID == sequence.actionID, challenge.generation == generation,
                  sequence.units.indices.contains(challenge.ordinal), let authorizeUnit else { return false }
            return authorizeUnit(sequence.units[challenge.ordinal])
        }
        return try JSONDecoder().decode(NativeWatchdogSequenceResult.self, from: response.payload)
    }

    @discardableResult
    func cancel(actionID: String) -> Bool {
        actionLock.lock(); defer { actionLock.unlock() }
        guard !actionID.isEmpty, activeActionID == actionID else { return false }
        // Never acquire the work-exchange lock on this independent control lane.
        guard livenessFD >= 0,
              let data = try? JSONEncoder().encode(NativeWatchdogCancelMessage(instanceID: instanceID,
                  actionID: actionID, generation: actionGeneration)), data.count < 512 else { return false }
        let frame = data + Data([0x0a])
        return frame.withUnsafeBytes {
            Darwin.send(livenessFD, $0.baseAddress, $0.count, Int32(MSG_DONTWAIT | MSG_NOSIGNAL)) == $0.count
        }
    }

    func shutdown(timeout: TimeInterval = 2) throws -> NativeWatchdogSequenceResult {
        let response = try exchange(operation: "shutdown", payload: Data(), timeout: timeout)
        let result = try JSONDecoder().decode(NativeWatchdogSequenceResult.self, from: response.payload)
        try result.validateShutdown()
        guard result.cleanupComplete else { return result }
        close()
        let end = DispatchTime.now().uptimeNanoseconds &+ UInt64(max(0.1, timeout) * 1_000_000_000)
        while NativeSupervisor.processStartIdentityFor(pid) == processStartIdentity,
              DispatchTime.now().uptimeNanoseconds < end {
            var status: Int32 = 0
            if waitpid(pid, &status, WNOHANG) == pid { return result }
            Thread.sleep(forTimeInterval: 0.01)
        }
        guard NativeSupervisor.processStartIdentityFor(pid) != processStartIdentity else { throw NativeSupervisorError.timeout }
        return result
    }

    func close() {
        // Close liveness first, even when work IPC is blocked, to trigger independent cleanup.
        actionLock.lock()
        let live = livenessFD; livenessFD = -1
        if live >= 0 { _ = Darwin.close(live) }
        actionLock.unlock()
        lock.lock(); defer { lock.unlock() }
        let work = workFD, response = responseFD
        workFD = -1; responseFD = -1
        if work >= 0 { _ = Darwin.close(work) }
        if response >= 0 { _ = Darwin.close(response) }
    }

    deinit { close() }

    private func exchange(operation: String, payload: Data, timeout: TimeInterval,
                          authorize: ((NativeWatchdogGuardChallenge) -> Bool)? = nil) throws -> NativeWatchdogIPCResponse {
        lock.lock(); defer { lock.unlock() }
        guard workFD >= 0, responseFD >= 0, payload.count <= 1_000_000 else { throw NativeSupervisorError.closed }
        nextRequest &+= 1
        let request = NativeWatchdogIPCRequest(instanceID: instanceID, requestID: String(nextRequest), operation: operation, payload: payload)
        let data = try JSONEncoder().encode(request)
        guard data.count <= NativeIPC.maximumFrameSize else { throw NativeIPCError.oversizedFrame }
        try writeFrame(workFD, data, timeout: timeout)
        let end = DispatchTime.now().uptimeNanoseconds + UInt64(timeout * 1_000_000_000)
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < end else { throw NativeSupervisorError.timeout }
            let responseData = try readFrame(responseFD, timeout: Double(end - now) / 1_000_000_000)
            let response = try JSONDecoder().decode(NativeWatchdogIPCResponse.self, from: responseData)
            guard response.instanceID == instanceID, response.requestID == request.requestID else { throw NativeIPCError.handshakeMismatch }
            if response.error == "guard_required" {
                let challenge = try JSONDecoder().decode(NativeWatchdogGuardChallenge.self, from: response.payload)
                let authorization = NativeWatchdogGuardAuthorization(challenge: challenge, allowed: authorize?(challenge) == true)
                let reply = NativeWatchdogIPCRequest(instanceID: instanceID, requestID: request.requestID,
                    operation: "guard_response", payload: try JSONEncoder().encode(authorization))
                try writeFrame(workFD, JSONEncoder().encode(reply), timeout: 0.25)
                continue
            }
            if response.error != nil { throw NativeSupervisorError.unavailable }
            return response
        }
    }

    private func closeChannels() { close() }
}

enum NativeInputWatchdogMode {
    static func run(instanceID: String, livenessFD: Int32, directory: URL = RuntimePaths.inputWatchdogDirectory) throws {
        guard !instanceID.isEmpty, instanceID.utf8.count <= 128, livenessFD >= 3 else { throw NativeSupervisorError.identityMismatch }
        try RuntimePaths.ensurePrivateDirectory(directory)
        let lockPath = directory.appendingPathComponent("native-input-watchdog.lock").path
        let lockFD = open(lockPath, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lockFD >= 0 else { throw NativeHeldInputLedgerError.unsafeStorage }
        defer { _ = flock(lockFD, LOCK_UN); Darwin.close(lockFD) }
        var lockInfo = stat()
        guard fstat(lockFD, &lockInfo) == 0, lockInfo.st_mode & S_IFMT == S_IFREG,
              lockInfo.st_uid == getuid(), lockInfo.st_mode & 0o077 == 0 else {
            throw NativeHeldInputLedgerError.unsafeStorage
        }
        let waitUntil = DispatchTime.now().uptimeNanoseconds &+ 5_000_000_000
        while flock(lockFD, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EAGAIN,
                  DispatchTime.now().uptimeNanoseconds < waitUntil else { throw NativeSupervisorError.busy }
            Thread.sleep(forTimeInterval: 0.025)
        }
        guard fchmod(lockFD, 0o600) == 0 else { throw NativeHeldInputLedgerError.unsafeStorage }
        let records = FileNativeOwnedRecordStore(directory: directory, filename: "native-input-watchdog.owned")
        if let prior = try records.load(), prior.pid != getpid(),
           NativeSupervisor.processStartIdentityFor(prior.pid) == prior.processStartIdentity {
            throw NativeSupervisorError.busy
        }
        try records.save(NativeOwnedProcess(pid: getpid(), processStartIdentity: NativeSupervisor.processStartIdentity(),
            instanceID: instanceID, executableIdentity: NativeServiceLifecycle.executableDigest(CommandLine.arguments[0])))
        let watchdog = NativeInputWatchdog(ledger: try FileNativeHeldInputLedger(directory: directory))
        let recovery = watchdog.releaseOwnedInputs()
        guard recovery.stoppedBy == nil else { throw NativeHeldInputLedgerError.persistence }
        defer {
            if watchdog.releaseOwnedInputs().cleanupComplete { try? records.clear() }
            Darwin.close(livenessFD)
        }
        try setNonBlocking(STDIN_FILENO); try setNonBlocking(STDOUT_FILENO)
        let liveness = NativeWatchdogLiveness()
        let liveFD = livenessFD
        Thread.detachNewThread {
            NativeWatchdogControlMonitor.run(fd: liveFD, instanceID: instanceID, liveness: liveness)
        }
        while !liveness.isLost {
            let requestData: Data
            do { requestData = try readFrame(STDIN_FILENO, timeout: 86_400, parent: liveness) }
            catch NativeIPCError.eof { break }
            let request = try JSONDecoder().decode(NativeWatchdogIPCRequest.self, from: requestData)
            guard request.instanceID == instanceID, !request.requestID.isEmpty else { throw NativeIPCError.handshakeMismatch }
            let response: NativeWatchdogIPCResponse
            switch request.operation {
            case "handshake":
                response = NativeWatchdogIPCResponse(instanceID: instanceID, requestID: request.requestID, ready: CGPreflightPostEventAccess(), payload: Data(), error: nil)
            case "execute":
                do {
                    let value = try JSONDecoder().decode(NativeWatchdogExecutePayload.self, from: request.payload)
                    guard liveness.begin(actionID: value.sequence.actionID, generation: value.cancellationGeneration) else {
                        throw NativeSupervisorError.identityMismatch
                    }
                    let result = watchdog.execute(value.sequence, permit: value.permit, cancellation: liveness) { unit in
                        let challenge = NativeWatchdogGuardChallenge(actionID: value.sequence.actionID,
                            generation: value.cancellationGeneration, ordinal: unit.ordinal)
                        let message = NativeWatchdogIPCResponse(instanceID: instanceID, requestID: request.requestID,
                            ready: true, payload: try JSONEncoder().encode(challenge), error: "guard_required")
                        try writeFrame(STDOUT_FILENO, JSONEncoder().encode(message), timeout: 0.1)
                        let data = try readFrame(STDIN_FILENO, timeout: 0.25, parent: liveness)
                        let reply = try JSONDecoder().decode(NativeWatchdogIPCRequest.self, from: data)
                        let authorization = try JSONDecoder().decode(NativeWatchdogGuardAuthorization.self, from: reply.payload)
                        guard reply.instanceID == instanceID, reply.requestID == request.requestID,
                              reply.operation == "guard_response", authorization.allowed,
                              authorization.challenge.actionID == challenge.actionID,
                              authorization.challenge.generation == challenge.generation,
                              authorization.challenge.ordinal == challenge.ordinal else { throw NativeEmissionFailure.stalePermit }
                    }
                    liveness.finish(generation: value.cancellationGeneration)
                    response = NativeWatchdogIPCResponse(instanceID: instanceID, requestID: request.requestID,
                        ready: true, payload: try JSONEncoder().encode(result), error: nil)
                } catch {
                    response = NativeWatchdogIPCResponse(instanceID: instanceID, requestID: request.requestID,
                        ready: true, payload: Data(), error: "invalid_or_unavailable")
                }
            case "shutdown":
                let result = watchdog.releaseOwnedInputs()
                response = NativeWatchdogIPCResponse(instanceID: instanceID, requestID: request.requestID,
                    ready: true, payload: try JSONEncoder().encode(result), error: nil)
                try sendFrame(STDOUT_FILENO, JSONEncoder().encode(response))
                if result.cleanupComplete { return }
                continue
            default:
                response = NativeWatchdogIPCResponse(instanceID: instanceID, requestID: request.requestID,
                    ready: true, payload: Data(), error: "unsupported")
            }
            try sendFrame(STDOUT_FILENO, JSONEncoder().encode(response))
        }
    }
}

private func closeAll(_ descriptors: [Int32]) {
    for fd in Set(descriptors) where fd >= 0 { Darwin.close(fd) }
}

private func writeFrame(_ fd: Int32, _ data: Data, timeout: TimeInterval) throws {
    guard timeout.isFinite, timeout > 0, timeout <= 86_400 else { throw NativeIPCError.timeout }
    guard !data.isEmpty, data.count <= NativeIPC.maximumFrameSize else { throw NativeIPCError.oversizedFrame }
    var size = UInt32(data.count).bigEndian
    var frame = Data(); withUnsafeBytes(of: &size) { frame.append(contentsOf: $0) }; frame.append(data)
    try writeFully(fd, frame, timeout: timeout)
}

private func sendFrame(_ fd: Int32, _ data: Data) throws { try writeFrame(fd, data, timeout: 5) }

private func readFrame(_ fd: Int32, timeout: TimeInterval, parent: NativeWatchdogLiveness? = nil) throws -> Data {
    guard timeout.isFinite, timeout > 0, timeout <= 86_400 else { throw NativeIPCError.timeout }
    let end = DispatchTime.now().uptimeNanoseconds + UInt64(timeout * 1_000_000_000)
    let header = try readFully(fd, 4, end: end, parent: parent)
    let size = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    guard size > 0, size <= NativeIPC.maximumFrameSize else { throw NativeIPCError.oversizedFrame }
    return try readFully(fd, Int(size), end: end, parent: parent)
}

private func writeFully(_ fd: Int32, _ data: Data, timeout: TimeInterval) throws {
    guard fcntl(fd, F_SETNOSIGPIPE, 1) == 0 else { throw NativeIPCError.io("watchdog pipe configuration") }
    let end = DispatchTime.now().uptimeNanoseconds &+ UInt64(timeout * 1_000_000_000)
    try data.withUnsafeBytes { raw in
        var offset = 0
        while offset < raw.count {
            try waitFD(fd, Int16(POLLOUT), end)
            let count = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
            if count < 0 && errno == EINTR { continue }
            if count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) { continue }
            guard count > 0 else { throw NativeIPCError.io("watchdog write") }
            offset += count
        }
    }
}

private func readFully(_ fd: Int32, _ length: Int, end: UInt64, parent: NativeWatchdogLiveness?) throws -> Data {
    var bytes = Data(); bytes.reserveCapacity(length)
    while bytes.count < length {
        try waitFD(fd, Int16(POLLIN), end, parent: parent)
        var buffer = [UInt8](repeating: 0, count: length - bytes.count)
        let count = Darwin.read(fd, &buffer, buffer.count)
        if count < 0 && errno == EINTR { continue }
        if count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) { continue }
        guard count > 0 else { throw NativeIPCError.eof }
        bytes.append(contentsOf: buffer.prefix(count))
    }
    return bytes
}

private func waitFD(_ fd: Int32, _ events: Int16, _ end: UInt64, parent: NativeWatchdogLiveness? = nil) throws {
    while DispatchTime.now().uptimeNanoseconds < end {
        var descriptor = pollfd(fd: fd, events: events, revents: 0)
        if parent?.isLost == true { throw NativeIPCError.eof }
        let now = DispatchTime.now().uptimeNanoseconds
        guard now < end else { throw NativeIPCError.timeout }
        let waitMS = Int32(min(50, max(1, (end - now + 999_999) / 1_000_000)))
        let result = Darwin.poll(&descriptor, 1, waitMS)
        if result < 0 && errno == EINTR { continue }
        if result == 0 { continue }
        guard result > 0, descriptor.revents & Int16(POLLERR | POLLNVAL) == 0 else { throw NativeIPCError.io("watchdog poll") }
        return
    }
    throw NativeIPCError.timeout
}

private func setNonBlocking(_ fd: Int32) throws {
    let flags = fcntl(fd, F_GETFL, 0)
    guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else { throw NativeIPCError.io("watchdog nonblocking") }
}


/// Shared production EOF/malformed-control handling; tests use socketpairs and fake
/// emitters so loss can be proven without acquiring desktop input authority.
enum NativeWatchdogControlMonitor {
    static func run(fd: Int32, instanceID: String, liveness: NativeWatchdogLiveness) {
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN | POLLHUP), revents: 0)
        var pending = Data()
        while true {
            let result = Darwin.poll(&descriptor, 1, 250)
            if result < 0 && errno == EINTR { continue }
            if result > 0 {
                var buffer = [UInt8](repeating: 0, count: 512)
                let count = Darwin.recv(fd, &buffer, buffer.count, Int32(MSG_DONTWAIT))
                if count == 0 || descriptor.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 { liveness.markLost(); break }
                if count < 0 {
                    if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { continue }
                    liveness.markLost(); break
                }
                pending.append(contentsOf: buffer.prefix(count))
                while let newline = pending.firstIndex(of: 0x0a) {
                    let bytes = Data(pending[..<newline])
                    pending.removeSubrange(...newline)
                    guard bytes.count < 512,
                          let message = try? JSONDecoder().decode(NativeWatchdogCancelMessage.self, from: bytes),
                          message.instanceID == instanceID, !message.actionID.isEmpty,
                          message.actionID.utf8.count <= 128, message.generation > 0 else {
                        liveness.markLost(); return
                    }
                    liveness.cancel(actionID: message.actionID, generation: message.generation)
                }
                if pending.count >= 512 { liveness.markLost(); break }
            } else if result < 0 { liveness.markLost(); break }
        }
    }
}
