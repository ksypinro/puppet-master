import Darwin
import Foundation
import CoreFoundation

protocol NativeWorkerChannel: AnyObject {
    func submit(_ request: NativeWorkerRequest, timeout: TimeInterval, completion: @escaping @Sendable (Result<NativeWorkerReply, NativeWorkerError>) -> Void)
    func close()
}

protocol NativeWorkerChild {
    var pid: Int32 { get }
    var processStartIdentity: String { get }
    func terminate() throws
}

protocol NativeWorkerProcessAdapter {
    func launch(nonce: String, epoch: UInt64) throws -> (NativeWorkerChild, NativeWorkerChannel)
    func currentStartIdentity(pid: Int32) -> String?
}

private final class SystemWorkerChild: NativeWorkerChild {
    let pid: Int32; let processStartIdentity: String
    init(pid: Int32, processStartIdentity: String) { self.pid = pid; self.processStartIdentity = processStartIdentity }
    func terminate() throws { guard NativeSupervisor.processStartIdentityFor(pid) == processStartIdentity, kill(pid, SIGTERM) == 0 else { throw NativeWorkerError.fenced } }
}

final class SocketpairWorkerChannel: NativeWorkerChannel, @unchecked Sendable {
    private let workFD: Int32; private let controlFD: Int32
    private let workLock = NSLock(); private let controlLock = NSLock()
    private var workClosed = false; private var controlClosed = false
    init(workFD: Int32, controlFD: Int32) {
        self.workFD = workFD; self.controlFD = controlFD
        for fd in [workFD, controlFD] {
            let flags = fcntl(fd, F_GETFL)
            if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }
            var noSignal: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        }
    }
    func submit(_ request: NativeWorkerRequest, timeout: TimeInterval, completion: @escaping @Sendable (Result<NativeWorkerReply, NativeWorkerError>) -> Void) {
        let control = request.command == .cancel, fd = control ? controlFD : workFD
        let laneLock = control ? controlLock : workLock
        let deadline = request.deadlineNanoseconds ?? ((try? NativeIPC.deadline(timeout)) ?? 0)
        DispatchQueue.global(qos: .userInitiated).async {
            while !laneLock.try() {
                guard DispatchTime.now().uptimeNanoseconds < deadline else { completion(.failure(.timeout)); return }
                Thread.sleep(forTimeInterval: 0.001)
            }
            if control ? self.controlClosed : self.workClosed {
                laneLock.unlock(); completion(.failure(.workerLost)); return
            }
            let result: Result<NativeWorkerReply, NativeWorkerError>
            do {
                let data = try JSONEncoder().encode(request); guard data.count <= NativeWorkerProtocol.maximumFrame else { throw NativeWorkerError.overloaded }
                var length = UInt32(data.count).bigEndian; var frame = Data(); withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }; frame.append(data)
                try NativeIPC.writeAll(fd, data: frame, until: deadline)
                let header = try NativeIPC.readExactly(fd, count: 4, until: deadline); let size = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                guard size > 0, size <= NativeWorkerProtocol.maximumFrame else { throw NativeWorkerError.workerLost }
                let reply = try NativeWorkerProtocol.decode(NativeIPC.readExactly(fd, count: Int(size), until: deadline), nonce: request.nonce, epoch: request.epoch, requestID: request.id)
                result = .success(reply)
            } catch NativeIPCError.timeout { result = .failure(.timeout) }
            catch let error as NativeWorkerError { result = .failure(error) }
            catch { result = .failure(.workerLost) }
            laneLock.unlock()
            completion(result)
        }
    }
    func close() {
        _ = shutdown(workFD, SHUT_RDWR); _ = shutdown(controlFD, SHUT_RDWR)
        workLock.lock(); if !workClosed { workClosed = true; Darwin.close(workFD) }; workLock.unlock()
        controlLock.lock(); if !controlClosed { controlClosed = true; Darwin.close(controlFD) }; controlLock.unlock()
    }

}

struct SystemNativeWorkerProcessAdapter: NativeWorkerProcessAdapter {
    let executable: String
    func currentStartIdentity(pid: Int32) -> String? { NativeSupervisor.processStartIdentityFor(pid) }
    func launch(nonce: String, epoch: UInt64) throws -> (NativeWorkerChild, NativeWorkerChannel) {
        var workPair: [Int32] = [-1, -1], controlPair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &workPair) == 0,
              socketpair(AF_UNIX, SOCK_STREAM, 0, &controlPair) == 0 else {
            closeAll(workPair[0], workPair[1], controlPair[0], controlPair[1])
            throw NativeWorkerError.workerLost
        }
        let parentWork = workPair[0], childWork = workPair[1]
        let parentControl = controlPair[0], childControl = controlPair[1]
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0, actions != nil else { closeAll(parentWork, childWork, parentControl, childControl); throw NativeWorkerError.workerLost }
        defer { posix_spawn_file_actions_destroy(&actions) }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0, attributes != nil else { closeAll(parentWork, childWork, parentControl, childControl); throw NativeWorkerError.workerLost }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0 else {
            closeAll(parentWork, childWork, parentControl, childControl); throw NativeWorkerError.workerLost
        }
        // Duplicate child endpoints above the reserved descriptors, then close every original
        // socket in the spawned process before installing only work=3 and control=4.
        let highWork = fcntl(childWork, F_DUPFD_CLOEXEC, 10), highControl = fcntl(childControl, F_DUPFD_CLOEXEC, 10)
        guard highWork >= 0, highControl >= 0 else { closeAll(parentWork, childWork, parentControl, childControl); if highWork >= 0 { Darwin.close(highWork) }; throw NativeWorkerError.workerLost }
        for fd in [parentWork, childWork, parentControl, childControl] {
            guard posix_spawn_file_actions_addclose(&actions, fd) == 0 else { closeAll(parentWork, childWork, parentControl, childControl, highWork, highControl); throw NativeWorkerError.workerLost }
        }
        guard posix_spawn_file_actions_adddup2(&actions, highWork, 3) == 0,
              posix_spawn_file_actions_adddup2(&actions, highControl, 4) == 0,
              posix_spawn_file_actions_addclose(&actions, highWork) == 0,
              posix_spawn_file_actions_addclose(&actions, highControl) == 0 else { closeAll(parentWork, childWork, parentControl, childControl, highWork, highControl); throw NativeWorkerError.workerLost }
        let strings: [String] = [executable, "native-ax-worker", "--work-fd", "3", "--control-fd", "4", "--nonce", nonce, "--epoch", String(epoch)]
        let argv = strings.map { strdup($0)! }
        defer { argv.forEach { free($0) } }
        var argvPointers: [UnsafeMutablePointer<CChar>?] = argv.map(Optional.some); argvPointers.append(nil)
        var pid: pid_t = 0
        let status = argvPointers.withUnsafeBufferPointer { ptr in posix_spawn(&pid, executable, &actions, &attributes, UnsafeMutablePointer(mutating: ptr.baseAddress!), environ) }
        closeAll(childWork, childControl, highWork, highControl)
        guard status == 0, let start = NativeSupervisor.processStartIdentityFor(pid), start != "unavailable" else { closeAll(parentWork, parentControl); throw NativeWorkerError.workerLost }
        return (SystemWorkerChild(pid: pid, processStartIdentity: start), SocketpairWorkerChannel(workFD: parentWork, controlFD: parentControl))
    }
    private func closeAll(_ fds: Int32...) { for fd in Set(fds) where fd >= 0 { Darwin.close(fd) } }
}

enum NativeWorkerError: Error, Equatable { case overloaded, timeout, workerLost, staleEpoch, fenced, invalidState }
enum NativeWorkerState: Equatable { case stopped, starting, ready, uncertain, fenced }

private final class WorkerHandshakeResult: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Result<NativeWorkerReply, NativeWorkerError>?
    func set(_ result: Result<NativeWorkerReply, NativeWorkerError>) { lock.lock(); stored = result; lock.unlock() }
    var value: Result<NativeWorkerReply, NativeWorkerError>? { lock.lock(); defer { lock.unlock() }; return stored }
}

/// Supervisor-side bounded asynchronous router. A timed-out worker stays fenced/uncertain
/// until its owned process identity is verified dead; no replacement is launched meanwhile.
final class NativeAXWorker: @unchecked Sendable {
    static let queueLimit = 8
    static let watchdogGrace: TimeInterval = 0.25
    private let lock = NSLock()
    private let adapter: NativeWorkerProcessAdapter
    private let timeout: TimeInterval
    private let startupTimeout: TimeInterval
    private var child: NativeWorkerChild?
    private var channel: NativeWorkerChannel?
    private var nonce: String?
    private var epoch: UInt64 = 0
    private var pending = 0
    private var controlPending = 0
    private var state: NativeWorkerState = .stopped

    init(adapter: NativeWorkerProcessAdapter, timeout: TimeInterval = 0.25, startupTimeout: TimeInterval? = nil) {
        self.adapter = adapter
        self.timeout = Self.bounded(timeout)
        self.startupTimeout = Self.bounded(startupTimeout ?? timeout)
    }
    private static func bounded(_ value: TimeInterval) -> TimeInterval { value.isFinite && value > 0 ? min(value, 60.5) : 0.25 }
    var currentState: NativeWorkerState { lock.lock(); defer { lock.unlock() }; return state }
    var currentEpoch: UInt64 { lock.lock(); defer { lock.unlock() }; return epoch }
    var pendingCount: Int { lock.lock(); defer { lock.unlock() }; return pending + controlPending }

    func start() throws {
        lock.lock()
        guard state == .stopped || state == .fenced else { lock.unlock(); throw NativeWorkerError.invalidState }
        if state == .fenced, let old = child {
            let current = adapter.currentStartIdentity(pid: old.pid)
            if current == old.processStartIdentity || current == "unavailable" { lock.unlock(); throw NativeWorkerError.fenced }
        }
        epoch &+= 1
        let nextEpoch = epoch
        let nextNonce = UUID().uuidString + UUID().uuidString
        state = .starting
        lock.unlock()
        do {
            let launched = try adapter.launch(nonce: nextNonce, epoch: nextEpoch)
            lock.lock(); child = launched.0; channel = launched.1; nonce = nextNonce; pending = 0; lock.unlock()
            guard adapter.currentStartIdentity(pid: launched.0.pid) == launched.0.processStartIdentity else {
                lock.lock(); state = .uncertain; lock.unlock(); throw NativeWorkerError.fenced
            }
            let request = NativeWorkerRequest(nonce: nextNonce, epoch: nextEpoch, id: UUID().uuidString, command: .ping)
            let semaphore = DispatchSemaphore(value: 0), result = WorkerHandshakeResult()
            launched.1.submit(request, timeout: startupTimeout) { value in result.set(value); semaphore.signal() }
            guard semaphore.wait(timeout: .now() + startupTimeout) == .success,
                  case .success(let reply)? = result.value,
                  reply.nonce == nextNonce, reply.epoch == nextEpoch, reply.id == request.id,
                  reply.outcome == .completed else {
                lock.lock(); state = .uncertain; lock.unlock()
                try? fenceOwnedWorker()
                throw NativeWorkerError.workerLost
            }
            lock.lock()
            guard state == .starting, epoch == nextEpoch else { lock.unlock(); throw NativeWorkerError.staleEpoch }
            state = .ready
            lock.unlock()
        } catch {
            lock.lock(); if state == .starting { state = .uncertain }; let shouldFence = state == .uncertain; lock.unlock()
            if shouldFence { try? fenceOwnedWorker() }
            throw error
        }
    }

    func submit(_ command: NativeWorkerCommand, payload: Data = Data(), requestID requestedRequestID: String? = nil,
                timeout requestedTimeout: TimeInterval? = nil,
                completion: @escaping @Sendable (Result<NativeWorkerReply, NativeWorkerError>) -> Void) {
        lock.lock()
        let isControlCancel = command == .cancel
        guard (state == .ready || (isControlCancel && state == .uncertain)), let channel, let nonce else {
            let failure: NativeWorkerError = state == .uncertain || state == .fenced ? .fenced : .workerLost
            lock.unlock(); DispatchQueue.global().async { completion(.failure(failure)) }; return
        }
        guard isControlCancel ? controlPending < Self.queueLimit : pending < Self.queueLimit else { lock.unlock(); DispatchQueue.global().async { completion(.failure(.overloaded)) }; return }
        if isControlCancel { controlPending += 1 } else { pending += 1 }
        let requestID = requestedRequestID ?? UUID().uuidString
        guard !requestID.isEmpty, requestID.utf8.count <= 128 else {
            if isControlCancel { controlPending -= 1 } else { pending -= 1 }
            lock.unlock(); DispatchQueue.global().async { completion(.failure(.invalidState)) }; return
        }
        let budget = Self.bounded(requestedTimeout ?? timeout)
        let deadline = (try? NativeIPC.deadline(budget)) ?? DispatchTime.now().uptimeNanoseconds
        let request = NativeWorkerRequest(nonce: nonce, epoch: epoch, id: requestID, command: command, payload: payload,
            deadlineNanoseconds: deadline)
        let capturedEpoch = epoch
        lock.unlock()
        channel.submit(request, timeout: Self.bounded(requestedTimeout ?? timeout)) { [weak self] result in
            guard let self else { completion(.failure(.workerLost)); return }
            self.lock.lock()
            if isControlCancel { self.controlPending = max(0, self.controlPending - 1) }
            else { self.pending = max(0, self.pending - 1) }
            let stillUsable = self.state == .ready || (isControlCancel && self.state == .uncertain)
            guard self.epoch == capturedEpoch, self.nonce == nonce, stillUsable else { self.lock.unlock(); completion(.failure(.staleEpoch)); return }
            switch result {
            case .success(let reply):
                guard reply.nonce == nonce, reply.epoch == capturedEpoch, reply.id == request.id else { self.lock.unlock(); completion(.failure(.staleEpoch)); return }
                self.lock.unlock(); completion(.success(reply))
            case .failure(let error):
                let needsWatchdog = error == .timeout || error == .workerLost
                if needsWatchdog { self.state = .uncertain }
                self.lock.unlock()
                completion(.failure(error))
                if needsWatchdog {
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.watchdogGrace) { [weak self] in
                        guard let self else { return }
                        self.lock.lock(); let stillUncertain = self.state == .uncertain && self.epoch == capturedEpoch; self.lock.unlock()
                        if stillUncertain { try? self.fenceOwnedWorker() }
                    }
                }
            }
        }
    }

    func cancel(targetRequestID: String, controlRequestID: String = UUID().uuidString, timeout: TimeInterval = 0.25,
                completion: @escaping @Sendable (Result<NativeWorkerCancelAck, NativeWorkerError>) -> Void) {
        guard !targetRequestID.isEmpty, targetRequestID.utf8.count <= 128,
              !controlRequestID.isEmpty, controlRequestID.utf8.count <= 128,
              let payload = try? JSONEncoder.sorted.encode(NativeWorkerCancelPayload(targetRequestID: targetRequestID)) else {
            completion(.failure(.invalidState)); return
        }
        submit(.cancel, payload: payload, requestID: controlRequestID, timeout: timeout) { result in
            switch result {
            case .success(let reply) where reply.outcome == .cancelled:
                guard let ack = try? JSONDecoder().decode(NativeWorkerCancelAck.self, from: reply.payload),
                      ack.targetRequestID == targetRequestID, ack.controlRequestID == controlRequestID else {
                    completion(.failure(.workerLost)); return
                }
                completion(.success(ack))
            case .success:
                completion(.failure(.workerLost))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    /// Called only after the supervisor's deadline/grace. Signaling is guarded by both PID and OS start identity.
    func fenceOwnedWorker() throws {
        lock.lock()
        guard let child else { state = .fenced; lock.unlock(); return }
        guard state == .ready || state == .uncertain else { lock.unlock(); throw NativeWorkerError.invalidState }
        state = .uncertain; epoch &+= 1; pending = 0; controlPending = 0
        let ownedChannel = channel
        lock.unlock()
        let current = adapter.currentStartIdentity(pid: child.pid)
        if current == child.processStartIdentity {
            try child.terminate()
        } else if current == "unavailable" {
            throw NativeWorkerError.fenced
        }
        ownedChannel?.close()
        lock.lock(); state = .fenced; channel = nil; nonce = nil; lock.unlock()
    }
}

/// Worker command loop used by the private inherited socket endpoint. AX and permit state remain
/// confined to this serial worker run loop.
enum NativeAXWorkerMode {
    private final class CancellationFlag: NativeCancellationToken, @unchecked Sendable {
        private let lock = NSLock(); private var cancelled = false
        func signal() { lock.lock(); cancelled = true; lock.unlock() }
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    }

    private final class CancellationRegistry: @unchecked Sendable {
        private let lock = NSLock()
        private var active: [String: CancellationFlag] = [:]
        private var cancelledBeforeStart = Set<String>()
        private let maximumPendingCancellations = 4096
        func begin(_ requestID: String) -> CancellationFlag {
            let flag = CancellationFlag()
            lock.lock()
            if cancelledBeforeStart.remove(requestID) != nil { flag.signal() }
            active[requestID] = flag
            lock.unlock()
            return flag
        }
        func finish(_ requestID: String) { lock.lock(); active.removeValue(forKey: requestID); lock.unlock() }
        func cancel(_ requestID: String) -> Bool {
            lock.lock()
            if let flag = active[requestID] {
                lock.unlock(); flag.signal(); return true
            }
            // The independent control lane may overtake the work frame. Keep a bounded
            // tombstone so a subsequently received request cannot begin dispatch.
            let inserted = cancelledBeforeStart.insert(requestID).inserted
            let accepted = inserted && cancelledBeforeStart.count <= maximumPendingCancellations
            if !accepted { cancelledBeforeStart.remove(requestID) }
            lock.unlock()
            return accepted
        }
        func cancelAll() {
            lock.lock(); let flags = Array(active.values); cancelledBeforeStart.removeAll(); lock.unlock()
            flags.forEach { $0.signal() }
        }
    }

    static func run(workFD: Int32, controlFD: Int32, nonce: String, epoch: UInt64) throws {
        guard nonce.utf8.count >= 32, epoch > 0, fcntl(workFD, F_GETFD) >= 0, fcntl(controlFD, F_GETFD) >= 0 else { throw NativeWorkerProtocolError.invalidIdentity }
        let cancellations = CancellationRegistry()
        let readOnlyService = NativeAXReadOnlyService(nonce: nonce, epoch: epoch)
        let permitConsumer = NativeWorkerPermitConsumer(workerEpoch: epoch)
        DispatchQueue.global(qos: .userInitiated).async { controlLoop(controlFD, nonce: nonce, epoch: epoch, cancellations: cancellations) }
        defer { readOnlyService.stop(); _ = shutdown(controlFD, SHUT_RDWR); Darwin.close(workFD); Darwin.close(controlFD) }
        while true {
            let frame: Data
            do { frame = try readFrame(workFD, pumpRunLoop: true) } catch { return }
            guard frame.count <= NativeWorkerProtocol.maximumFrame,
                  let request = try? JSONDecoder().decode(NativeWorkerRequest.self, from: frame) else { throw NativeWorkerProtocolError.malformed }
            try NativeWorkerProtocol.validate(request, nonce: nonce, epoch: epoch)
            let outcome: NativeWorkerOutcome
            var payload = Data()
            let cancellation: CancellationFlag? = request.command == .ping ? nil : cancellations.begin(request.id)
            if request.command == .fakeHang {
                while cancellation?.isCancelled == false { Thread.sleep(forTimeInterval: 0.005) }
                outcome = .cancelled
            } else if request.command == .ping { outcome = .completed }
            else if request.command == .nativeRequest {
                payload = readOnlyService.handle(request.payload, cancellation: cancellation!, parentDeadline: request.deadlineNanoseconds)
                if cancellation?.isCancelled == true { outcome = .cancelled }
                else { outcome = .completed }
            } else if request.command == .nativeInputPrepare {
                do {
                    let command = try JSONDecoder().decode(NativeAXActionCommand.self, from: request.payload)
                    guard command.permit.actionID == request.id else { throw NativeEmissionFailure.stalePermit }
                    let prepared = try readOnlyService.prepareInput(command, cancellation: cancellation!)
                    payload = try JSONEncoder.sorted.encode(prepared)
                    outcome = .completed
                } catch { outcome = .fenced }
            } else if request.command == .nativeInputGuard {
                let guardRequest = try JSONDecoder().decode(NativeInputGuardRequest.self, from: request.payload)
                payload = try JSONEncoder.sorted.encode(NativeInputGuardResponse(
                    allowed: readOnlyService.validateInputUnit(guardRequest, cancellation: cancellation!)))
                outcome = .completed
            } else if request.command == .nativeAction {
                let report: NativeAXActionReport
                if let command = try? JSONDecoder().decode(NativeAXActionCommand.self, from: request.payload) {
                    if command.permit.actionID != request.id {
                        report = NativeAXActionReport(dispatch: .unknown, outcome: .unknown,
                            verification: .unknown, cleanup: .unknown, emittedUnits: 0,
                            errorCode: .unknown, unavailableReason: .unknown,
                            message: "The worker action and one-use permit identities differ.")
                    } else if cancellation?.isCancelled == true {
                        report = NativeAXActionReport(dispatch: .notDispatched, outcome: .cancelled,
                            verification: .unavailable, cleanup: .notRequired, emittedUnits: 0,
                            message: "Cancellation was received before this action could dispatch.")
                    } else {
                        do {
                            try permitConsumer.consume(command.permit, nowNanoseconds: DispatchTime.now().uptimeNanoseconds,
                                cancelled: cancellation?.isCancelled == true)
                            report = readOnlyService.performSemanticAction(command, cancellation: cancellation!)
                        } catch {
                            report = NativeAXActionReport(dispatch: .unknown, outcome: .unknown,
                                verification: .unknown, cleanup: .unknown, emittedUnits: 0,
                                errorCode: .unknown, unavailableReason: .unknown,
                                message: "The one-use dispatch permit was rejected; no retry is permitted.")
                        }
                    }
                } else {
                    report = NativeAXActionReport(dispatch: .notDispatched, outcome: .refused,
                        verification: .unavailable, cleanup: .notRequired, emittedUnits: 0,
                        errorCode: .invalidRequest, unavailableReason: .unknown,
                        message: "The worker action command was malformed.")
                }
                payload = try JSONEncoder.sorted.encode(report)
                outcome = .completed
            }
            else { throw NativeWorkerProtocolError.invalidIdentity }
            if request.command != .ping { cancellations.finish(request.id) }
            try writeFrame(workFD, NativeWorkerProtocol.encode(NativeWorkerReply(nonce: nonce, epoch: epoch, id: request.id, outcome: outcome, payload: payload)))
        }
    }

    private static func controlLoop(_ fd: Int32, nonce: String, epoch: UInt64, cancellations: CancellationRegistry) {
        while true {
            do {
                let frame = try readFrame(fd)
                guard frame.count <= NativeWorkerProtocol.maximumFrame,
                      let request = try? JSONDecoder().decode(NativeWorkerRequest.self, from: frame) else { cancellations.cancelAll(); return }
                do { try NativeWorkerProtocol.validate(request, nonce: nonce, epoch: epoch) }
                catch { cancellations.cancelAll(); return }
                guard request.command == .cancel,
                      let cancel = try? JSONDecoder().decode(NativeWorkerCancelPayload.self, from: request.payload) else { cancellations.cancelAll(); return }
                let ack = NativeWorkerCancelAck(targetRequestID: cancel.targetRequestID, controlRequestID: request.id,
                    acknowledged: cancellations.cancel(cancel.targetRequestID))
                let payload = try JSONEncoder.sorted.encode(ack)
                try writeFrame(fd, NativeWorkerProtocol.encode(NativeWorkerReply(nonce: nonce, epoch: epoch,
                    id: request.id, outcome: .cancelled, payload: payload)))
            } catch { cancellations.cancelAll(); return }
        }
    }
    private static func readFrame(_ fd: Int32, pumpRunLoop: Bool = false) throws -> Data {
        func exact(_ count: Int) throws -> Data { var result = Data(); while result.count < count {
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&descriptor, 1, pumpRunLoop ? 25 : -1)
            if ready == 0 { _ = CFRunLoopRunInMode(CFRunLoopMode.defaultMode, 0.01, true); continue }
            guard ready > 0 else { if errno == EINTR { continue }; throw NativeWorkerProtocolError.channelLost }
            var bytes = [UInt8](repeating: 0, count: count-result.count); let n = Darwin.read(fd, &bytes, bytes.count); guard n > 0 else { throw NativeWorkerProtocolError.channelLost }; result.append(contentsOf: bytes.prefix(n))
        }; return result }
        let header = try exact(4); let size = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }; guard size > 0, size <= NativeWorkerProtocol.maximumFrame else { throw NativeWorkerProtocolError.oversized }; return try exact(Int(size))
    }
    private static func writeFrame(_ fd: Int32, _ data: Data) throws {
        var size = UInt32(data.count).bigEndian; var frame = Data(); withUnsafeBytes(of: &size) { frame.append(contentsOf: $0) }; frame.append(data)
        try frame.withUnsafeBytes { raw in var offset = 0; while offset < raw.count { let n = Darwin.write(fd, raw.baseAddress!.advanced(by: offset), raw.count-offset); guard n > 0 else { throw NativeWorkerProtocolError.channelLost }; offset += n } }
    }
}
