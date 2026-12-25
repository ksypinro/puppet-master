import Darwin
import Foundation
import CryptoKit

struct NativeLifecycleStatus: Codable, Sendable {
    let state: String; let sessionID: String?; let instanceID: String?; let processID: Int32?
    let executableIdentity: String?; let buildVersion: String; let protocolVersion: Int
    let ready: Bool; let closeRefused: Bool; let message: String?
    enum CodingKeys: String, CodingKey { case state, ready, message; case sessionID = "session_id"; case instanceID = "instance_id"; case processID = "process_id"; case executableIdentity = "executable_identity"; case buildVersion = "build_version"; case protocolVersion = "protocol_version"; case closeRefused = "close_refused" }
}

struct NativeServiceControl: Codable { let operation: String; let identity: NativeServiceIdentity }

protocol NativeLifecycleControlTransport {
    func request(operation: String, identity: NativeServiceIdentity) throws -> NativeLifecycleStatus
}

struct SocketNativeLifecycleControlTransport: NativeLifecycleControlTransport {
    let directory: URL
    func request(operation: String, identity: NativeServiceIdentity) throws -> NativeLifecycleStatus {
        let ipc = try NativeIPCIdentity(instanceID: identity.instanceID, processID: identity.processID,
                                        processStartIdentity: identity.processStartIdentity)
        let client = try NativeClient(workPath: directory.appendingPathComponent(NativeServiceLifecycle.workName).path,
                                      controlPath: directory.appendingPathComponent(NativeServiceLifecycle.controlName).path,
                                      identity: ipc)
        let control = NativeServiceControl(operation: operation, identity: identity)
        let bytes = try client.request(channel: .control, requestID: UUID().uuidString,
                                       payload: JSONEncoder().encode(control))
        return try JSONDecoder().decode(NativeLifecycleStatus.self, from: bytes)
    }
}

enum NativeServiceLifecycle {
    static let buildVersion = "0.1.0"
    static let protocolVersion = NativeIPC.protocolVersion
    static let workName = "native-work.sock"
    static let controlName = "native-control.sock"
    static let idleShutdownAfter: TimeInterval = 300

    /// Starts or reuses the private service without requesting permissions.
    static func ensureStarted(directory: URL = RuntimePaths.stateDirectory,
                              executablePath: String = CommandLine.arguments[0]) throws -> NativeServiceIdentity {
        let executable = URL(fileURLWithPath: executablePath).standardizedFileURL.path
        let identity = executableDigest(executable)
        guard identity != "unavailable" else { throw NativeSupervisorError.unavailable }
        let configuration = NativeSupervisorConfiguration(stateDirectory: directory, executablePath: executable,
            executableIdentity: identity, buildVersion: buildVersion, protocolVersion: protocolVersion,
            startupTimeout: 4, lockTimeout: 3, idleTimeout: idleShutdownAfter, maximumStartupTimeout: 5)
        return try NativeSupervisor(configuration: configuration, launcher: SystemNativeProcessLauncher(directory: directory),
            clock: SystemNativeClock(), records: FileNativeOwnedRecordStore(directory: directory)).start()
    }

    static func readResponseTimeout(_ request: NativeRequestEnvelope) -> TimeInterval {
        if case .wait(let payload) = request.payload { return Double(payload.timeoutMS) / 1000 + 0.5 }
        return 5.5
    }

    static func dispatchReadOnly(_ data: Data, directory: URL = RuntimePaths.stateDirectory) throws -> Data {
        guard data.count <= NativeIPC.maximumFrameSize else { throw NativeIPCError.oversizedFrame }
        let request = try NativeRequestDecoder.decode(data)
        guard request.operation == .observe || request.operation == .expand || request.operation == .wait else { throw NativeSupervisorError.unavailable }
        let identity = try ensureStarted(directory: directory)
        let ipcIdentity = try NativeIPCIdentity(instanceID: identity.instanceID, processID: identity.processID,
            processStartIdentity: identity.processStartIdentity)
        let client = try NativeClient(workPath: directory.appendingPathComponent(workName).path,
            controlPath: directory.appendingPathComponent(controlName).path, identity: ipcIdentity, timeout: readResponseTimeout(request))
        return try client.request(channel: .work, requestID: request.requestID, payload: data)
    }

    static func dispatchNativeAction(_ data: Data, directory: URL = RuntimePaths.stateDirectory) throws -> Data {
        guard data.count <= NativeIPC.maximumFrameSize else { throw NativeIPCError.oversizedFrame }
        let request = try NativeRequestDecoder.decode(data)
        guard request.operation == .action || request.operation == .actionCancel || request.operation == .actionReconcile else { throw NativeSupervisorError.unavailable }
        let identity = try ensureStarted(directory: directory)
        let ipcIdentity = try NativeIPCIdentity(instanceID: identity.instanceID, processID: identity.processID,
            processStartIdentity: identity.processStartIdentity)
        let clientTimeout: TimeInterval
        if case .action(let action) = request.payload { clientTimeout = min(65, Double(action.timeoutMS) / 1000 + 2) }
        else { clientTimeout = 5 }
        let client = try NativeClient(workPath: directory.appendingPathComponent(workName).path,
            controlPath: directory.appendingPathComponent(controlName).path, identity: ipcIdentity,
            timeout: clientTimeout)
        return try client.request(channel: .work, requestID: request.requestID, payload: data)
    }

    static func dispatchNativeProfile(_ data: Data, directory: URL = RuntimePaths.stateDirectory) throws -> Data {
        guard data.count <= NativeIPC.maximumFrameSize else { throw NativeIPCError.oversizedFrame }
        let request = try DriverRequestDecoder.decode(data)
        guard ["profile.native.prepare", "profile.native.submit", "profile.native.reconcile"].contains(request.operation) else {
            throw NativeSupervisorError.unavailable
        }
        let identity = try ensureStarted(directory: directory)
        let ipcIdentity = try NativeIPCIdentity(instanceID: identity.instanceID, processID: identity.processID,
            processStartIdentity: identity.processStartIdentity)
        let client = try NativeClient(workPath: directory.appendingPathComponent(workName).path,
            controlPath: directory.appendingPathComponent(controlName).path, identity: ipcIdentity, timeout: 30)
        return try client.request(channel: .work, requestID: request.requestID, payload: data)
    }

    static func handlePublic(_ request: NativeRequestEnvelope,
                             directory: URL = RuntimePaths.stateDirectory,
                             records suppliedRecords: NativeOwnedRecordStore? = nil,
                             launcher suppliedLauncher: NativeProcessLauncher? = nil,
                             transport suppliedTransport: NativeLifecycleControlTransport? = nil) throws -> NativeLifecycleStatus {
        guard request.operation == .sessionStatus || request.operation == .sessionClose else {
            throw NativeSupervisorError.unavailable
        }
        let dir = directory
        let store: NativeOwnedRecordStore = suppliedRecords ?? FileNativeOwnedRecordStore(directory: dir)
        guard let record = try store.load() else { return stopped(message: "Native service is stopped.") }
        let launcher: NativeProcessLauncher = suppliedLauncher ?? SystemNativeProcessLauncher()
        guard let currentIdentity = launcher.currentStartIdentity(pid: record.pid) else {
            // An absent PID cannot refer to a reused process; clear only this stale ownership record.
            try store.clear()
            return stopped(message: "Native service is no longer running.")
        }
        guard currentIdentity == record.processStartIdentity else {
            // A reused PID is never treated as an owned service and its record is retained for safe diagnosis.
            return stopped(message: "Native service identity no longer matches.")
        }
        let identity = NativeServiceIdentity(executablePath: CommandLine.arguments[0], executableIdentity: record.executableIdentity,
            buildVersion: buildVersion, protocolVersion: protocolVersion, instanceID: record.instanceID,
            processID: record.pid, processStartIdentity: record.processStartIdentity)
        let transport: NativeLifecycleControlTransport = suppliedTransport ?? SocketNativeLifecycleControlTransport(directory: dir)
        let operation = request.operation == .sessionStatus ? "status" : "close"
        let status = try transport.request(operation: operation, identity: identity)
        guard status.instanceID == record.instanceID, status.processID == record.pid,
              status.executableIdentity == record.executableIdentity, status.buildVersion == buildVersion,
              status.protocolVersion == protocolVersion else { throw NativeSupervisorError.identityMismatch }
        if operation == "close" {
            guard status.state == "stopped", !status.closeRefused else { return status }
            let deadline = DispatchTime.now().uptimeNanoseconds &+ 2_000_000_000
            while launcher.currentStartIdentity(pid: record.pid) == record.processStartIdentity,
                  DispatchTime.now().uptimeNanoseconds < deadline {
                Thread.sleep(forTimeInterval: 0.01)
            }
            guard launcher.currentStartIdentity(pid: record.pid) == nil else {
                throw NativeSupervisorError.identityMismatch
            }
            try store.clear()
        }
        return status
    }

    private static func stopped(message: String) -> NativeLifecycleStatus {
        NativeLifecycleStatus(state: "stopped", sessionID: nil, instanceID: nil, processID: nil,
            executableIdentity: nil, buildVersion: buildVersion, protocolVersion: protocolVersion,
            ready: false, closeRefused: false, message: message)
    }

    private static func supportsSemanticRoute(_ action: NativeActionPayload) -> Bool {
        guard action.delivery.delivery == .semanticAX else { return false }
        switch action.kind {
        case .press, .ensureBoolean, .setNumeric, .selectRange, .selectItem, .reveal, .menu, .modal:
            return true
        case .focus:
            return action.delivery.allowForeground
        case .replace:
            return action.text?.mechanism == .accessibilityValue
        case .insert, .append:
            return action.text?.mechanism == .selectedText && action.delivery.allowForeground
        default:
            return false
        }
    }

    static func ensurePrivateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if chmod(url.path, 0o700) != 0 { throw NativeIPCError.invalidDirectory }
        try NativeIPC.validateDirectory(url)
    }

    static func runInternalMode(instanceID: String, directory: URL = RuntimePaths.stateDirectory,
                                expectedExecutable: String? = nil,
                                idleTimeout: TimeInterval = idleShutdownAfter) throws {
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
        guard !instanceID.isEmpty, instanceID.utf8.count <= 128,
              idleTimeout.isFinite, idleTimeout > 0, idleTimeout <= 3600,
              expectedExecutable == nil || expectedExecutable == executable else { throw NativeSupervisorError.identityMismatch }
        try ensurePrivateDirectory(directory)
        let pid = getpid(), start = NativeSupervisor.processStartIdentity()
        guard start != "unavailable" else { throw NativeSupervisorError.unavailable }
        let identity = try NativeIPCIdentity(instanceID: instanceID, processID: pid, processStartIdentity: start)
        let workPath = directory.appendingPathComponent(workName).path
        let controlPath = directory.appendingPathComponent(controlName).path
        let work = try NativeIPC.listen(path: workPath, directory: directory)
        let control: Int32
        do { control = try NativeIPC.listen(path: controlPath, directory: directory) }
        catch { Darwin.close(work); _ = unlink(workPath); throw error }
        let worker = NativeAXWorker(adapter: SystemNativeWorkerProcessAdapter(executable: executable), timeout: 0.25, startupTimeout: 2)
        do { try worker.start() }
        catch { Darwin.close(work); Darwin.close(control); _ = unlink(workPath); _ = unlink(controlPath); throw error }
        do { try NativeInputDispatcher.recoverIfNeeded(journalDirectory: directory) }
        catch {
            try? worker.fenceOwnedWorker()
            Darwin.close(work); Darwin.close(control); _ = unlink(workPath); _ = unlink(controlPath)
            throw error
        }
        let journal: Journal
        do { journal = try Journal(directory: directory, recoveryIndex: .production) }
        catch {
            try? worker.fenceOwnedWorker()
            Darwin.close(work); Darwin.close(control); _ = unlink(workPath); _ = unlink(controlPath)
            throw error
        }
        let actionCoordinator = NativeActionCoordinator(worker: worker, journal: journal,
            receiptStore: NativeReceiptStore(journal: journal))
        let nativeProfiles = NativeFormProfileV2Service(worker: worker, coordinator: actionCoordinator, journal: journal)
        defer { try? worker.fenceOwnedWorker(); Darwin.close(work); Darwin.close(control); _ = unlink(workPath); _ = unlink(controlPath) }
        let profileQueue = DispatchQueue(label: "native-profile-workflows")
        let profileWork = NativeServiceWorkCount()
        var lastActivity = DispatchTime.now().uptimeNanoseconds
        while true {
            var descriptors = [pollfd(fd: work, events: Int16(POLLIN), revents: 0), pollfd(fd: control, events: Int16(POLLIN), revents: 0)]
            let idleNS = UInt64(idleTimeout * 1_000_000_000)
            let elapsed = DispatchTime.now().uptimeNanoseconds &- lastActivity
            let profileLeases = nativeProfiles.activeLeaseCount
            if elapsed >= idleNS, worker.pendingCount == 0, worker.currentState == .ready,
               actionCoordinator.activeActionCount == 0, profileLeases == 0, profileWork.value == 0 { return }
            let remaining = elapsed >= idleNS ? 1_000_000 : idleNS - elapsed
            let waitMS = Int32(min(1000, max(1, (remaining + 999_999) / 1_000_000)))
            let ready = Darwin.poll(&descriptors, 2, waitMS)
            if ready == 0 { continue }
            guard ready > 0 else { if errno == EINTR { continue }; throw NativeIPCError.io("service poll") }
            let isWork = descriptors[0].revents & Int16(POLLIN) != 0
            let fd = try NativeIPC.accept(isWork ? work : control, timeout: NativeIPC.defaultTimeout)
            do {
                let req = try NativeIPC.receiveRequest(fd, identity: identity)
                lastActivity = DispatchTime.now().uptimeNanoseconds
                if isWork || req.channel != .control {
                    if let driver = try? DriverRequestDecoder.decode(req.payload), driver.operation.hasPrefix("profile.native.") {
                        let profilePayload = req.payload
                        profileWork.begin()
                        profileQueue.async {
                        defer { profileWork.end(); Darwin.close(fd) }
                        do {
                            let driver = try DriverRequestDecoder.decode(profilePayload)
                            let result = try nativeProfiles.handle(driver)
                            let response = try JSONSerialization.data(withJSONObject: ["schema": "macos.driver.browser",
                                "schema_version": 1, "request_id": driver.requestID, "result": result], options: [.sortedKeys])
                            try NativeIPC.send(fd, value: NativeIPCReply(protocolVersion: protocolVersion,
                                instanceID: instanceID, requestID: req.requestID, payload: response))
                        } catch let error as DriverError {
                            let failure = (try? JSONSerialization.data(withJSONObject: ["error_code": error.code, "message": error.message])) ?? Data()
                            try? NativeIPC.send(fd, value: NativeIPCReply(protocolVersion: protocolVersion,
                                instanceID: instanceID, requestID: req.requestID, payload: failure))
                        } catch {
                            let failure = (try? JSONSerialization.data(withJSONObject: ["error_code": "PROFILE_UNAVAILABLE",
                                "message": "The native profile workflow could not be completed safely."])) ?? Data()
                            try? NativeIPC.send(fd, value: NativeIPCReply(protocolVersion: protocolVersion,
                                instanceID: instanceID, requestID: req.requestID, payload: failure))
                        }
                        }
                        continue
                    }
                    if let native = try? NativeRequestDecoder.decode(req.payload), native.operation == .action,
                       case .action(let action) = native.payload {
                        // A second client may have completed between the CLI lookup and this
                        // receive. Replay precedes worker/lease/target validation here as well.
                        let replay: NativeReceiptReplayEnvelope?
                        do { replay = try NativeReceiptStore(journal: journal).lookup(request: native) }
                        catch {
                            let failure = (error as? DriverError) ?? DriverError(code: "NATIVE_RECEIPT_UNAVAILABLE", message: "The original receipt could not be read safely.")
                            try NativeIPC.send(fd, value: NativeIPCReply(protocolVersion: protocolVersion,
                                instanceID: instanceID, requestID: req.requestID,
                                payload: JSONSerialization.data(withJSONObject: ["error_code": failure.code, "message": failure.message])))
                            Darwin.close(fd)
                            continue
                        }
                        if let replay {
                            try NativeIPC.send(fd, value: NativeIPCReply(protocolVersion: protocolVersion,
                                instanceID: instanceID, requestID: req.requestID, payload: JSONEncoder.sorted.encode(replay)))
                            Darwin.close(fd)
                            continue
                        }
                        guard supportsSemanticRoute(action) || (action.kind == .paste && action.delivery.delivery == .clipboard && action.delivery.allowForeground) || (action.delivery.delivery == .foregroundInput &&
                            action.delivery.allowForeground && [.move, .click, .key, .hotkey, .scroll, .drag].contains(action.kind)) else {
                            let receipt = NativeDispatchReceipt(dispatch: .notDispatched, outcome: .notImplemented,
                                verification: .unavailable, cleanup: .notRequired, emittedUnits: 0, evidenceIDs: [],
                                errorCode: .unavailable, unavailableReason: .notImplemented)
                            let response = NativeResponseEnvelope(schema: "macos.driver.native_response", schemaVersion: 2,
                                requestID: native.requestID, result: receipt)
                            try NativeIPC.send(fd, value: NativeIPCReply(protocolVersion: protocolVersion,
                                instanceID: instanceID, requestID: req.requestID, payload: JSONEncoder.sorted.encode(response)))
                            Darwin.close(fd)
                            continue
                        }
                        do {
                            let lease = try MutationLease()
                            let admitted = try actionCoordinator.admit(native, lease: lease, timeoutMS: action.timeoutMS)
                            let disconnect = NativeClientDisconnectMonitor(fd: fd) {
                                actionCoordinator.handleClientInterruption(actionID: admitted.actionID) { _ in }
                            }
                            actionCoordinator.dispatch(native, actionID: admitted.actionID, permit: admitted.permit,
                                timeout: Double(action.timeoutMS) / 1000) { result in
                                    disconnect.stop()
                                    let responseData: Data
                                    switch result {
                                    case .success(let report):
                                        let receipt = NativeDispatchReceipt(dispatch: report.dispatch, outcome: report.outcome,
                                            verification: report.verification, cleanup: report.cleanup,
                                            emittedUnits: report.emittedUnits, evidenceIDs: report.evidenceIDs,
                                            errorCode: report.errorCode, unavailableReason: report.unavailableReason, message: report.message, nativeErrorCode: report.nativeErrorCode)
                                        responseData = (try? JSONEncoder.sorted.encode(NativeResponseEnvelope(
                                            schema: "macos.driver.native_response", schemaVersion: 2,
                                            requestID: native.requestID, result: receipt))) ?? Data()
                                    case .failure(let error):
                                        responseData = (try? JSONSerialization.data(withJSONObject: ["error_code": error.code, "message": error.message])) ?? Data()
                                    }
                                    try? NativeIPC.send(fd, value: NativeIPCReply(protocolVersion: protocolVersion,
                                        instanceID: instanceID, requestID: req.requestID, payload: responseData))
                                    Darwin.close(fd)
                                }
                        } catch let error as DriverError {
                            let failure = (try? JSONSerialization.data(withJSONObject: ["error_code": error.code, "message": error.message])) ?? Data()
                            try NativeIPC.send(fd, value: NativeIPCReply(protocolVersion: protocolVersion,
                                instanceID: instanceID, requestID: req.requestID, payload: failure))
                            Darwin.close(fd)
                        } catch {
                            let failure = (try? JSONSerialization.data(withJSONObject: ["error_code": "ACTION_UNAVAILABLE", "message": "The native action could not acquire a safe mutation lease."])) ?? Data()
                            try NativeIPC.send(fd, value: NativeIPCReply(protocolVersion: protocolVersion,
                                instanceID: instanceID, requestID: req.requestID, payload: failure))
                            Darwin.close(fd)
                        }
                        continue
                    }
                    if let native = try? NativeRequestDecoder.decode(req.payload), native.operation == .actionReconcile,
                       case .actionReconcile(let reconciliation) = native.payload {
                        do {
                            let action = try journal.nativeActionStatus(idempotencyKey: reconciliation.idempotencyKey, requestID: native.requestID)
                            let result = try NativeReconciler(journal: journal, provider: NativeJournalEvidenceProvider(journal: journal))
                                .reconcile(actionID: action.actionID, evidenceIDs: reconciliation.evidenceIDs)
                            let response = try JSONEncoder.sorted.encode(NativeReconciliationResponse(requestID: native.requestID, result: result))
                            try NativeIPC.send(fd, value: NativeIPCReply(protocolVersion: protocolVersion,
                                instanceID: instanceID, requestID: req.requestID, payload: response))
                        } catch {
                            let failure = (error as? DriverError) ?? DriverError(code: "RECONCILIATION_UNAVAILABLE", message: "Trusted reconciliation evidence could not be loaded.")
                            try NativeIPC.send(fd, value: NativeIPCReply(protocolVersion: protocolVersion, instanceID: instanceID,
                                requestID: req.requestID, payload: JSONSerialization.data(withJSONObject: ["error_code": failure.code, "message": failure.message])))
                        }
                        Darwin.close(fd)
                        continue
                    }
                    if let native = try? NativeRequestDecoder.decode(req.payload), native.operation == .actionCancel,
                       case .actionCancel(let cancel) = native.payload {
                        actionCoordinator.cancel(actionID: cancel.actionID) { result in
                            let responseData: Data
                            switch result {
                            case .success(let value): responseData = (try? JSONEncoder.sorted.encode(value)) ?? Data()
                            case .failure(let error): responseData = (try? JSONSerialization.data(withJSONObject: ["error_code": error.code, "message": error.message])) ?? Data()
                            }
                            try? NativeIPC.send(fd, value: NativeIPCReply(protocolVersion: protocolVersion,
                                instanceID: instanceID, requestID: req.requestID, payload: responseData))
                            Darwin.close(fd)
                        }
                        continue
                    }
                    if let native = try? NativeRequestDecoder.decode(req.payload),
                       native.operation == .observe || native.operation == .expand || native.operation == .wait {
                        worker.submit(.nativeRequest, payload: req.payload, timeout: readResponseTimeout(native)) { result in
                            let response: Data
                            switch result {
                            case .success(let reply) where reply.outcome == .completed: response = reply.payload
                            case .success(let reply): response = (try? JSONSerialization.data(withJSONObject: ["error": reply.outcome.rawValue])) ?? Data()
                            case .failure(let error): response = (try? JSONSerialization.data(withJSONObject: ["error": String(describing: error)])) ?? Data()
                            }
                            try? NativeIPC.send(fd, value: NativeIPCReply(protocolVersion: protocolVersion,
                                instanceID: instanceID, requestID: req.requestID, payload: response))
                            Darwin.close(fd)
                        }
                        continue
                    }
                    guard req.payload.count <= NativeWorkerProtocol.maximumFrame,
                          let command = try? JSONDecoder().decode(NativeWorkerCommand.self, from: req.payload) else {
                        let unavailable = try JSONSerialization.data(withJSONObject: ["state": "not_implemented", "instance_id": instanceID])
                        try NativeIPC.send(fd, value: NativeIPCReply(protocolVersion: protocolVersion, instanceID: instanceID, requestID: req.requestID, payload: unavailable))
                        Darwin.close(fd)
                        continue
                    }
                    worker.submit(command) { result in
                        let outcome: String
                        switch result { case .success(let reply): outcome = reply.outcome.rawValue
                        case .failure(let error): outcome = String(describing: error) }
                        let payload = (try? JSONSerialization.data(withJSONObject: ["state": outcome, "instance_id": instanceID, "worker_epoch": worker.currentEpoch])) ?? Data()
                        try? NativeIPC.send(fd, value: NativeIPCReply(protocolVersion: protocolVersion, instanceID: instanceID, requestID: req.requestID, payload: payload))
                        Darwin.close(fd)
                    }
                    continue
                }
                let op = try JSONDecoder().decode(NativeServiceControl.self, from: req.payload)
                guard op.identity.instanceID == instanceID, op.identity.processID == pid,
                      op.identity.processStartIdentity == start,
                      op.identity.executableIdentity == executableDigest(executable),
                      op.identity.buildVersion == buildVersion, op.identity.protocolVersion == protocolVersion else {
                    let mismatch = NativeLifecycleStatus(state: "failed", sessionID: instanceID, instanceID: instanceID,
                        processID: pid, executableIdentity: executableDigest(executable), buildVersion: buildVersion,
                        protocolVersion: protocolVersion, ready: false, closeRefused: false, message: "identity_mismatch")
                    try NativeIPC.send(fd, value: NativeIPCReply(protocolVersion: protocolVersion, instanceID: instanceID,
                        requestID: req.requestID, payload: JSONEncoder().encode(mismatch)))
                    Darwin.close(fd)
                    continue
                }
                let status = NativeLifecycleStatus(state: "ready", sessionID: instanceID, instanceID: instanceID,
                    processID: pid, executableIdentity: executableDigest(executable), buildVersion: buildVersion,
                    protocolVersion: protocolVersion, ready: true, closeRefused: false,
                    message: "Native observations, semantic actions and guarded foreground input are implemented; live qualification is pending.")
                let canClose = worker.pendingCount == 0 && worker.currentState == .ready
                    && actionCoordinator.activeActionCount == 0 && nativeProfiles.activeLeaseCount == 0 && profileWork.value == 0
                let payload: Data
                if op.operation == "close", !canClose {
                    payload = try JSONEncoder().encode(NativeLifecycleStatus(state: "ready", sessionID: instanceID, instanceID: instanceID, processID: pid, executableIdentity: status.executableIdentity, buildVersion: buildVersion, protocolVersion: protocolVersion, ready: true, closeRefused: true, message: "worker_or_input_watchdog_work_unresolved"))
                }
                else if op.operation == "close" { payload = try JSONEncoder().encode(NativeLifecycleStatus(state: "stopped", sessionID: instanceID, instanceID: instanceID, processID: pid, executableIdentity: status.executableIdentity, buildVersion: buildVersion, protocolVersion: protocolVersion, ready: false, closeRefused: false, message: nil)) }
                else if op.operation == "handshake" || op.operation == "status" { payload = try JSONEncoder().encode(status) }
                else { payload = try JSONEncoder().encode(NativeLifecycleStatus(state: "unavailable", sessionID: instanceID, instanceID: instanceID, processID: pid, executableIdentity: status.executableIdentity, buildVersion: buildVersion, protocolVersion: protocolVersion, ready: false, closeRefused: false, message: "not_implemented")) }
                try NativeIPC.send(fd, value: NativeIPCReply(protocolVersion: protocolVersion, instanceID: instanceID, requestID: req.requestID, payload: payload))
                Darwin.close(fd)
                if op.operation == "close", canClose { return }
            } catch { Darwin.close(fd) }
        }
    }

    static func executableDigest(_ path: String) -> String {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), data.count <= 256 * 1024 * 1024 else { return "unavailable" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private final class NativeServiceWorkCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func begin() { lock.lock(); count += 1; lock.unlock() }
    func end() { lock.lock(); count -= 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}
