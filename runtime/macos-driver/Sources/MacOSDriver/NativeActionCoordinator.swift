import Foundation

enum NativeActionStage: String, Codable, Sendable {
    case received, admitted, intentCommitted = "intent_committed", ready
    case dispatchPossible = "dispatch_possible", dispatchReported = "dispatch_reported"
    case uncertain, refused, verified, unverified, cleanupPending = "cleanup_pending", complete
}

enum NativeActionEvent: String, Sendable {
    case admit, commitIntent, ready, markDispatchPossible, workerReport, workerUnknown
    case refuse, markVerified, markUnverified, beginCleanup, finishCleanup
}

enum NativeActionStateError: Error, Equatable { case invalidTransition, sideEffectAlreadyPossible, stalePermit, duplicatePermit, permitCapacity }

enum NativeActionStateReducer {
    static func reduce(_ stage: NativeActionStage, event: NativeActionEvent) throws -> NativeActionStage {
        switch (stage, event) {
        case (.received, .admit): return .admitted
        case (.received, .refuse), (.admitted, .refuse), (.intentCommitted, .refuse), (.ready, .refuse): return .refused
        case (.admitted, .commitIntent): return .intentCommitted
        case (.intentCommitted, .ready): return .ready
        case (.ready, .markDispatchPossible): return .dispatchPossible
        case (.dispatchPossible, .workerReport): return .dispatchReported
        case (.dispatchPossible, .workerUnknown): return .uncertain
        case (.dispatchReported, .markVerified): return .verified
        case (.dispatchReported, .markUnverified): return .unverified
        case (.verified, .beginCleanup), (.unverified, .beginCleanup), (.dispatchReported, .beginCleanup): return .cleanupPending
        case (.cleanupPending, .finishCleanup): return .complete
        default:
            if stage == .dispatchPossible || stage == .uncertain || stage == .dispatchReported || stage == .verified || stage == .unverified || stage == .cleanupPending || stage == .complete {
                throw NativeActionStateError.sideEffectAlreadyPossible
            }
            throw NativeActionStateError.invalidTransition
        }
    }
}

struct NativeDispatchPermit: Codable, Sendable, Equatable {
    let permitID: String
    let actionID: String
    let requestFingerprint: String
    let leaseEpoch: String
    let workerEpoch: UInt64
    let deadlineNanoseconds: UInt64

    enum CodingKeys: String, CodingKey {
        case permitID = "permit_id", actionID = "action_id", requestFingerprint = "request_fingerprint"
        case leaseEpoch = "lease_epoch", workerEpoch = "worker_epoch", deadlineNanoseconds = "deadline_ns"
    }
}

struct NativeAXActionCommand: Codable, Sendable {
    let permit: NativeDispatchPermit
    let action: NativeActionPayload
}

struct NativeAXActionReport: Codable, Sendable, Equatable {
    let dispatch: NativeDispatch
    let outcome: NativeOutcome
    let verification: NativeVerification
    let cleanup: NativeCleanup
    let emittedUnits: Int
    let evidenceIDs: [String]
    let errorCode: NativeErrorCode?
    let unavailableReason: NativeUnavailableReason?
    let message: String?
    let nativeErrorCode: Int32?

    enum CodingKeys: String, CodingKey {
        case nativeErrorCode = "native_error_code"
        case dispatch, outcome, verification, cleanup, emittedUnits = "emitted_units"
        case evidenceIDs = "evidence_ids", errorCode = "error_code"
        case unavailableReason = "unavailable_reason", message
    }

    init(dispatch: NativeDispatch, outcome: NativeOutcome, verification: NativeVerification,
         cleanup: NativeCleanup, emittedUnits: Int, evidenceIDs: [String] = [],
         errorCode: NativeErrorCode? = nil, unavailableReason: NativeUnavailableReason? = nil,
         message: String? = nil, nativeErrorCode: Int32? = nil) {
        self.nativeErrorCode = nativeErrorCode
        self.dispatch = dispatch; self.outcome = outcome; self.verification = verification; self.cleanup = cleanup
        self.emittedUnits = max(0, min(1_000_000, emittedUnits))
        self.evidenceIDs = Array(evidenceIDs.prefix(64).map { String($0.prefix(128)) })
        self.errorCode = errorCode; self.unavailableReason = unavailableReason
        self.message = message.map { String($0.prefix(1024)) }
    }
}

enum NativeActionCancellationDisposition: String, Codable, Sendable {
    case revokedBeforeDispatch = "revoked_before_dispatch"
    case acknowledged, notAcknowledged = "not_acknowledged"
}

struct NativeActionCancellationResult: Codable, Sendable {
    let actionID: String
    let disposition: NativeActionCancellationDisposition
    let workerAcknowledged: Bool?
    let emitterAcknowledged: Bool?
    enum CodingKeys: String, CodingKey {
        case actionID = "action_id", disposition
        case workerAcknowledged = "worker_acknowledged", emitterAcknowledged = "emitter_acknowledged"
    }
    init(actionID: String, disposition: NativeActionCancellationDisposition,
         workerAcknowledged: Bool?, emitterAcknowledged: Bool? = nil) {
        self.actionID = actionID; self.disposition = disposition
        self.workerAcknowledged = workerAcknowledged; self.emitterAcknowledged = emitterAcknowledged
    }
}

struct NativeActionCancellationEnvelope: Codable, Sendable {
    let schema: String
    let schemaVersion: Int
    let requestID: String
    let result: NativeActionCancellationResult
    enum CodingKeys: String, CodingKey { case schema, schemaVersion = "schema_version", requestID = "request_id", result }
    init(requestID: String, result: NativeActionCancellationResult) {
        schema = "macos.driver.native_action_cancel"; schemaVersion = 1
        self.requestID = String(requestID.prefix(128)); self.result = result
    }
}

/// Receiver-side deduplication is worker-epoch scoped. A consumed permit is never accepted again,
/// including after a lost reply; a replacement worker has a different epoch and rejects it.
final class NativeWorkerPermitConsumer {
    private let workerEpoch: UInt64
    private let maximumPermits: Int
    private var consumed = Set<String>()

    init(workerEpoch: UInt64, maximumPermits: Int = 4096) {
        self.workerEpoch = workerEpoch
        self.maximumPermits = min(max(1, maximumPermits), 16_384)
    }

    func consume(_ permit: NativeDispatchPermit, nowNanoseconds: UInt64, cancelled: Bool) throws {
        guard permit.workerEpoch == workerEpoch, !permit.permitID.isEmpty, permit.permitID.utf8.count <= 128,
              !permit.actionID.isEmpty, permit.actionID.utf8.count <= 128,
              permit.requestFingerprint.utf8.count == 64, !permit.leaseEpoch.isEmpty,
              permit.deadlineNanoseconds > nowNanoseconds, !cancelled else { throw NativeActionStateError.stalePermit }
        guard !consumed.contains(permit.permitID) else { throw NativeActionStateError.duplicatePermit }
        guard consumed.count < maximumPermits else { throw NativeActionStateError.permitCapacity }
        consumed.insert(permit.permitID)
    }
}

/// Supervisor-side orchestration. The permit is committed before the single worker send. Any
/// lost acknowledgment is recorded as unknown and is never retried.
final class NativeActionCoordinator: @unchecked Sendable {
    private let worker: NativeAXWorker
    private let journal: Journal
    private let receiptStore: NativeReceiptStore
    private let clock: NativeMonotonicClock
    private let lock = NSRecursiveLock()
    private var pendingLeases: [String: any NativeInputLeaseAuthority] = [:]
    private var inputActionIDs = Set<String>()
    private let inputDispatcher = NativeInputDispatcher()

    init(worker: NativeAXWorker, journal: Journal, receiptStore: NativeReceiptStore,
         clock: NativeMonotonicClock = SystemNativeClock()) {
        self.worker = worker; self.journal = journal; self.receiptStore = receiptStore; self.clock = clock
    }

    var activeActionCount: Int {
        lock.lock(); defer { lock.unlock() }
        return pendingLeases.count
    }

    func admit(_ request: NativeRequestEnvelope, lease: any NativeInputLeaseAuthority, timeoutMS: Int, excludingNativeProfile: String? = nil) throws -> (actionID: String, permit: NativeDispatchPermit) {
        guard request.operation == .action, case .action(let action) = request.payload,
              lease.canDispatch, (1...60_000).contains(timeoutMS), worker.currentState == .ready else {
            throw DriverError(code: "ACTION_NOT_READY", message: "The native action is not admitted by the current worker and desktop lease.")
        }
        let (deadline, overflow) = clock.nowNanoseconds.addingReportingOverflow(UInt64(timeoutMS) * 1_000_000)
        guard !overflow, deadline > clock.nowNanoseconds else { throw DriverError(code: "TIMEOUT", message: "The native action deadline is invalid.") }
        if case .some = try receiptStore.lookup(request: request) {
            throw DriverError(code: "NATIVE_ACTION_REPLAY", message: "A stored native receipt owns this idempotency key; return that receipt without creating new work.")
        }
        let actionID = UUID().uuidString.lowercased()
        lock.lock(); defer { lock.unlock() }
        try journal.ensureMutationAdmission(excludingNativeProfile: excludingNativeProfile)
        let fingerprint = try journal.beginNativeAction(actionID: actionID, idempotencyKey: action.idempotencyKey,
            canonicalRequest: NativeRequestDecoder.canonicalFingerprintInput(request),
            leaseEpoch: lease.leaseEpoch, workerEpoch: worker.currentEpoch, deadlineNanoseconds: deadline)
        try journal.bindNativeActionTarget(actionID: actionID, ref: action.ref)
        let permit = NativeDispatchPermit(permitID: UUID().uuidString.lowercased() + UUID().uuidString.lowercased(),
            actionID: actionID, requestFingerprint: fingerprint, leaseEpoch: lease.leaseEpoch,
            workerEpoch: worker.currentEpoch, deadlineNanoseconds: deadline)
        pendingLeases[actionID] = lease
        if (action.delivery.delivery == .foregroundInput || action.kind == .paste) { inputActionIDs.insert(actionID) }
        return (actionID, permit)
    }

    func dispatch(_ request: NativeRequestEnvelope, actionID: String, permit: NativeDispatchPermit,
                  timeout: TimeInterval, completion: @escaping @Sendable (Result<NativeAXActionReport, DriverError>) -> Void) {
        guard case .action(let action) = request.payload, request.operation == .action,
              actionID == permit.actionID else {
            completion(.failure(DriverError(code: "INVALID_REQUEST", message: "The native dispatch permit does not match its action.")))
            return
        }
        guard worker.currentState == .ready, worker.currentEpoch == permit.workerEpoch,
              clock.nowNanoseconds < permit.deadlineNanoseconds else {
            lock.lock()
            try? journal.refuseNativeAction(actionID: actionID, reason: "worker_epoch_or_deadline_changed_before_permit")
            pendingLeases.removeValue(forKey: actionID)
            lock.unlock()
            completion(.failure(DriverError(code: "DISPATCH_PERMIT_STALE", message: "The worker epoch or action deadline changed before dispatch authority was committed.")))
            return
        }
        if (action.delivery.delivery == .foregroundInput || action.kind == .paste) {
            dispatchInput(request, actionID: actionID, permit: permit, completion: completion)
            return
        }
        let command = NativeAXActionCommand(permit: permit, action: action)
        let payload: Data
        do { payload = try JSONEncoder.sorted.encode(command) }
        catch {
            lock.lock()
            try? journal.refuseNativeAction(actionID: actionID, reason: "worker_command_encoding_failed_before_permit")
            pendingLeases.removeValue(forKey: actionID)
            lock.unlock()
            completion(.failure(DriverError(code: "INVALID_REQUEST", message: "Could not encode the bounded native worker command.")))
            return
        }
        guard payload.count <= NativeWorkerProtocol.maximumRequestPayload else {
            lock.lock()
            try? journal.refuseNativeAction(actionID: actionID, reason: "worker_command_exceeded_payload_bound")
            pendingLeases.removeValue(forKey: actionID)
            lock.unlock()
            completion(.failure(DriverError(code: "INVALID_REQUEST", message: "The native worker command exceeds its bound.")))
            return
        }
        lock.lock()
        guard let lease = pendingLeases[actionID], lease.leaseEpoch == permit.leaseEpoch else {
            lock.unlock()
            completion(.failure(DriverError(code: "DISPATCH_PERMIT_STALE", message: "The action's desktop lease expired before permit commitment.")))
            return
        }
        do { try journal.commitNativeDispatchPermit(permit) }
        catch {
            lock.unlock()
            completion(.failure((error as? DriverError) ?? DriverError(code: "JOURNAL_WRITE_FAILED", message: "Could not commit native dispatch authority.")))
            return
        }
        lock.unlock()
        let deadlineNow = clock.nowNanoseconds
        let remainingNanoseconds = permit.deadlineNanoseconds > deadlineNow ? permit.deadlineNanoseconds - deadlineNow : 0
        let remainingSeconds = TimeInterval(remainingNanoseconds) / 1_000_000_000
        guard remainingSeconds > 0 else {
            lock.lock()
            try? journal.refuseNativeAction(actionID: actionID, reason: "deadline_expired_before_worker_send")
            pendingLeases.removeValue(forKey: actionID)
            lock.unlock()
            completion(.failure(DriverError(code: "DISPATCH_PERMIT_STALE", message: "The action deadline expired before the worker send.")))
            return
        }
        worker.submit(.nativeAction, payload: payload, requestID: actionID, timeout: min(timeout, remainingSeconds)) { [weak self] result in
            guard let self else {
                completion(.failure(DriverError(code: "WORKER_LOST", message: "The native action coordinator is no longer available.")))
                return
            }
            let report: NativeAXActionReport
            switch result {
            case .success(let reply) where reply.outcome == .completed:
                guard let decoded = try? JSONDecoder().decode(NativeAXActionReport.self, from: reply.payload) else {
                    report = Self.unknownReport("The worker returned a malformed action report after permit commitment.")
                    break
                }
                report = decoded
            case .success:
                report = Self.unknownReport("The worker did not return an affirmative dispatch report.")
            case .failure(let error):
                report = Self.unknownReport("Worker acknowledgment was lost after dispatch authority was committed: \(error).")
            }
            if case .failure = result { self.requestCancellation(actionID: actionID) }
            self.lock.lock()
            let finalResult: Result<NativeAXActionReport, DriverError>
            do {
                let report = try self.reportWithNoDispatchEvidence(report, action: action, permit: permit)
                try self.journal.recordNativeDispatchReport(actionID: actionID, permit: permit, report: report)
                try self.receiptStore.store(request: request, receipt: NativeDispatchReceipt(dispatch: report.dispatch,
                    outcome: report.outcome, verification: report.verification, cleanup: report.cleanup,
                    emittedUnits: report.emittedUnits, evidenceIDs: report.evidenceIDs, errorCode: report.errorCode,
                    unavailableReason: report.unavailableReason, message: report.message, nativeErrorCode: report.nativeErrorCode), currentVerification: report.verification,
                    currentEvidenceIDs: report.evidenceIDs)
                finalResult = .success(report)
            } catch {
                finalResult = .failure((error as? DriverError) ?? DriverError(code: "JOURNAL_WRITE_FAILED", message: "The native action report could not be made durable."))
            }
            self.pendingLeases.removeValue(forKey: actionID)
            self.lock.unlock()
            completion(finalResult)
        }
    }

    private func dispatchInput(_ request: NativeRequestEnvelope, actionID: String, permit: NativeDispatchPermit,
                               completion: @escaping @Sendable (Result<NativeAXActionReport, DriverError>) -> Void) {
        guard case .action(let action) = request.payload,
              let data = try? JSONEncoder.sorted.encode(NativeAXActionCommand(permit: permit, action: action)) else {
            completion(.failure(DriverError(code: "INVALID_REQUEST", message: "Input preparation could not be encoded.")))
            return
        }
        let now = clock.nowNanoseconds
        guard permit.deadlineNanoseconds > now else {
            finishInput(request, actionID: actionID, permit: permit, report: Self.inputRefusal(), committed: false, completion: completion)
            return
        }
        worker.submit(.nativeInputPrepare, payload: data, requestID: actionID,
            timeout: min(1, Double(permit.deadlineNanoseconds - now) / 1_000_000_000)) { [self] result in
            guard case .success(let reply) = result, reply.outcome == .completed,
                  let prepared = try? JSONDecoder().decode(NativePreparedInput.self, from: reply.payload),
                  prepared.sequence.actionID == actionID, prepared.sequence.workerEpoch == permit.workerEpoch,
                  prepared.sequence.deadlineNanoseconds == permit.deadlineNanoseconds else {
                finishInput(request, actionID: actionID, permit: permit, report: Self.inputRefusal(), committed: false, completion: completion)
                return
            }
            let clipboard = action.kind == .paste ? NativeClipboardPasteSession() : nil
            inputDispatcher.execute(prepared, permit: permit, worker: worker,
                additionalGuard: { unit in clipboard?.authorize(unit) ?? true }, commit: { [self] in
                let commitPermit = { [self] in
                    lock.lock(); defer { lock.unlock() }
                    guard let lease = pendingLeases[actionID], lease.canDispatch, lease.leaseEpoch == permit.leaseEpoch,
                          worker.currentEpoch == permit.workerEpoch, worker.currentState == .ready,
                          clock.nowNanoseconds < permit.deadlineNanoseconds else { throw NativeEmissionFailure.stalePermit }
                    try journal.commitNativeDispatchPermit(permit)
                }
                // Pasteboard providers can be external processes. Never hold the coordinator's
                // control/cancel lock while contacting one; the durable permit remains its fence.
                if let clipboard {
                    try clipboard.install(text: action.text!.text, actionID: actionID, journal: journal,
                        deadlineNanoseconds: permit.deadlineNanoseconds, commit: commitPermit)
                } else { try commitPermit() }
            }) { [self] report, committed in
                let final = clipboard?.finish(actionID: actionID, journal: journal, report: report) ?? report
                let durableCommitted = committed || ((try? journal.nativeActionIdentity(actionID: actionID).permitID.isEmpty) == false)
                finishInput(request, actionID: actionID, permit: permit, report: final, committed: durableCommitted, completion: completion)
            }
        }
    }

    private func reportWithNoDispatchEvidence(_ report: NativeAXActionReport, action: NativeActionPayload,
                                              permit: NativeDispatchPermit) throws -> NativeAXActionReport {
        guard report.dispatch == .notDispatched, report.emittedUnits == 0,
              report.cleanup == .complete || report.cleanup == .notRequired else { return report }
        let evidenceID = "no-dispatch:" + permit.permitID
        try journal.storeNativeTrustedEvidence(NativeReconciliationEvidence(authority: .fencedEmitter,
            actionID: permit.actionID, requestFingerprint: permit.requestFingerprint,
            targetIdentity: action.ref.elementToken, processIdentity: action.ref.processGeneration,
            verifierVersion: "owned-emitter-no-dispatch-v2", workerEpoch: permit.workerEpoch,
            evidenceIDs: [evidenceID], state: .unknown, baselineCounter: nil, observedCounter: nil,
            receiptID: nil, cleanup: .complete, provesNoDispatch: true))
        return NativeAXActionReport(dispatch: report.dispatch, outcome: report.outcome,
            verification: report.verification, cleanup: report.cleanup, emittedUnits: report.emittedUnits,
            evidenceIDs: report.evidenceIDs + [evidenceID], errorCode: report.errorCode,
            unavailableReason: report.unavailableReason, message: report.message, nativeErrorCode: report.nativeErrorCode)
    }

    private static func inputRefusal() -> NativeAXActionReport {
        NativeAXActionReport(dispatch: .notDispatched, outcome: .refused, verification: .unavailable,
            cleanup: .notRequired, emittedUnits: 0, errorCode: .unavailable,
            message: "Fresh input identity, geometry, focus or worker preparation was unavailable before dispatch.")
    }

    private func finishInput(_ request: NativeRequestEnvelope, actionID: String, permit: NativeDispatchPermit,
                             report: NativeAXActionReport, committed: Bool,
                             completion: @escaping @Sendable (Result<NativeAXActionReport, DriverError>) -> Void) {
        lock.lock()
        let result: Result<NativeAXActionReport, DriverError>
        do {
            guard case .action(let action) = request.payload else { throw NativeEmissionFailure.invalidSequence }
            let report = committed ? try reportWithNoDispatchEvidence(report, action: action, permit: permit) : report
            if committed { try journal.recordNativeDispatchReport(actionID: actionID, permit: permit, report: report) }
            else if pendingLeases[actionID] != nil { try journal.refuseNativeAction(actionID: actionID, reason: "input_refused_before_emission_permit") }
            try receiptStore.store(request: request, receipt: NativeDispatchReceipt(dispatch: report.dispatch,
                outcome: report.outcome, verification: report.verification, cleanup: report.cleanup,
                emittedUnits: report.emittedUnits, evidenceIDs: report.evidenceIDs,
                errorCode: report.errorCode, unavailableReason: report.unavailableReason, message: report.message, nativeErrorCode: report.nativeErrorCode),
                currentVerification: report.verification, currentEvidenceIDs: report.evidenceIDs)
            result = .success(report)
        } catch {
            result = .failure((error as? DriverError) ?? DriverError(code: "JOURNAL_WRITE_FAILED",
                message: "Input receipt could not be made durable; preserve its recovery fence."))
        }
        inputActionIDs.remove(actionID); pendingLeases.removeValue(forKey: actionID)
        inputDispatcher.forget(actionID: actionID)
        lock.unlock()
        completion(result)
    }

    /// Cancellation acknowledgment is recorded separately from the action's historical result.
    /// Acknowledging the stop request never proves rollback or application rejection.
    func cancel(actionID: String, completion: @escaping @Sendable (Result<NativeActionCancellationResult, DriverError>) -> Void) {
        guard !actionID.isEmpty, actionID.utf8.count <= 128 else {
            completion(.failure(DriverError(code: "INVALID_REQUEST", message: "The native action ID is invalid.")))
            return
        }
        lock.lock()
        guard pendingLeases[actionID] != nil else {
            lock.unlock()
            completion(.failure(DriverError(code: "CANCEL_NOT_APPLICABLE", message: "The native action is not owned by this coordinator.")))
            return
        }
        do {
            if try journal.revokeNativeActionBeforeDispatch(actionID: actionID) {
                pendingLeases.removeValue(forKey: actionID)
                if inputActionIDs.contains(actionID) { _ = inputDispatcher.cancel(actionID: actionID) }
                lock.unlock()
                completion(.success(NativeActionCancellationResult(actionID: actionID,
                    disposition: .revokedBeforeDispatch, workerAcknowledged: nil)))
                return
            }
        } catch {
            lock.unlock()
            completion(.failure((error as? DriverError) ?? DriverError(code: "CANCEL_UNAVAILABLE", message: "Could not record the native cancellation request.")))
            return
        }
        let controlRequestID = UUID().uuidString
        do { try journal.recordNativeCancellationRequested(actionID: actionID, targetRequestID: actionID, controlRequestID: controlRequestID) }
        catch {
            lock.unlock()
            completion(.failure((error as? DriverError) ?? DriverError(code: "CANCEL_UNAVAILABLE", message: "Could not durably record the native cancellation request.")))
            return
        }
        let emitterAcknowledged = inputActionIDs.contains(actionID) ? inputDispatcher.cancel(actionID: actionID) : false
        if emitterAcknowledged { try? journal.recordNativeInputCancellationEnqueued(actionID: actionID, controlRequestID: controlRequestID) }
        lock.unlock()
        worker.cancel(targetRequestID: actionID, controlRequestID: controlRequestID) { [weak self] result in
            guard let self else {
                completion(.failure(DriverError(code: "CANCEL_UNAVAILABLE", message: "The native action coordinator is no longer available.")))
                return
            }
            let acknowledgement: NativeWorkerCancelAck
            switch result {
            case .success(let ack): acknowledgement = ack
            case .failure: acknowledgement = NativeWorkerCancelAck(targetRequestID: actionID,
                controlRequestID: controlRequestID, acknowledged: false)
            }
            self.lock.lock()
            do {
                try self.journal.recordNativeCancellationAcknowledgement(acknowledgement)
                self.lock.unlock()
                completion(.success(NativeActionCancellationResult(actionID: actionID,
                    disposition: acknowledgement.acknowledged || emitterAcknowledged ? .acknowledged : .notAcknowledged,
                    workerAcknowledged: acknowledgement.acknowledged, emitterAcknowledged: emitterAcknowledged)))
            } catch {
                self.lock.unlock()
                completion(.failure((error as? DriverError) ?? DriverError(code: "CANCEL_UNAVAILABLE", message: "Could not persist the worker cancellation acknowledgment.")))
            }
        }
    }

    private func requestCancellation(actionID: String) {
        cancel(actionID: actionID) { _ in }
    }

    /// Interruption policy for CLI SIGINT and client-channel loss: request that the worker stop
    /// future units, retain the durable action identity, and let the normal report/receipt path
    /// settle independently of whether the original client is still connected.
    func handleClientInterruption(actionID: String,
                                  completion: @escaping @Sendable (Result<NativeActionCancellationResult, DriverError>) -> Void) {
        cancel(actionID: actionID, completion: completion)
    }

    private static func unknownReport(_ message: String) -> NativeAXActionReport {
        NativeAXActionReport(dispatch: .unknown, outcome: .unknown, verification: .unknown,
            cleanup: .unknown, emittedUnits: 0, errorCode: .unknown, unavailableReason: .unknown, message: message)
    }
}
