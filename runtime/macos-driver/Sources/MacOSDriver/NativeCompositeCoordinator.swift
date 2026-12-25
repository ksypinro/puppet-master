import Foundation

/// One in-memory workflow owner retains the canonical desktop lease through all child
/// actions. Child requests each have a durable identity. Reusing a context or resuming
/// it after an uncertain step never replays the workflow from its beginning.
final class NativeCompositeActionContext {
    let workflowID: String
    let deadlineNanoseconds: UInt64
    private let lease: any NativeInputLeaseAuthority
    private let coordinator: NativeActionCoordinator
    private let cancellation: NativeCancellationToken
    private var nextStep = 0
    private var stopped = false
    private let lock = NSLock()

    init(workflowID: String, deadlineNanoseconds: UInt64, lease: any NativeInputLeaseAuthority,
         cancellation: NativeCancellationToken, coordinator: NativeActionCoordinator) throws {
        guard !workflowID.isEmpty, workflowID.utf8.count <= 96, lease.canDispatch,
              deadlineNanoseconds > DispatchTime.now().uptimeNanoseconds else { throw NativeActionStateError.stalePermit }
        self.workflowID = workflowID; self.deadlineNanoseconds = deadlineNanoseconds
        self.lease = lease; self.cancellation = cancellation; self.coordinator = coordinator
    }

    func perform(action: NativeActionPayload) throws -> NativeAXActionReport {
        // This context is serial. Refuse overlapping children rather than acquire another lease.
        guard lock.try() else { throw NativeActionStateError.sideEffectAlreadyPossible }
        defer { lock.unlock() }
        let now = DispatchTime.now().uptimeNanoseconds
        guard !stopped, !cancellation.isCancelled, now < deadlineNanoseconds, deadlineNanoseconds - now >= 1_000_000, nextStep < 64 else {
            stopped = true; throw NativeActionStateError.stalePermit
        }
        nextStep += 1
        let key = workflowID + ":step:" + String(nextStep)
        var payload = try JSONSerialization.jsonObject(with: JSONEncoder.sorted.encode(action)) as! [String:Any]
        payload["idempotency_key"] = key
        payload["timeout_ms"] = max(1, min(action.timeoutMS, Int((deadlineNanoseconds - now) / 1_000_000)))
        let bytes = try JSONSerialization.data(withJSONObject: ["schema":"macos.driver.native_request", "schema_version":2,
            "request_id":key, "operation":"native.action", "payload":payload])
        let request = try NativeRequestDecoder.decode(bytes)
        guard case .action(let bounded) = request.payload else { throw NativeActionStateError.stalePermit }
        // Any admission/transport failure terminates this context. A fresh workflow must
        // explicitly re-observe and reconcile durable child history; it is never resumed here.
        do {
            let admitted = try coordinator.admit(request, lease: lease, timeoutMS: bounded.timeoutMS)
            guard admitted.permit.deadlineNanoseconds <= deadlineNanoseconds else {
                coordinator.cancel(actionID: admitted.actionID) { _ in }
                throw NativeActionStateError.stalePermit
            }
            let box = CompositeReportBox()
            coordinator.dispatch(request, actionID: admitted.actionID, permit: admitted.permit,
                timeout: Double(bounded.timeoutMS) / 1000) { box.finish($0) }
            let result = box.wait(timeout: Double(bounded.timeoutMS) / 1000 + 0.5, cancellation: cancellation)
            switch result {
            case .success(let report):
                if ![NativeDispatch.dispatched, .notDispatched].contains(report.dispatch) || report.outcome == .unknown ||
                    ![NativeCleanup.complete, .notRequired].contains(report.cleanup) { stopped = true }
                return report
            case .failure(let error):
                coordinator.cancel(actionID: admitted.actionID) { _ in }
                throw error
            }
        } catch { stopped = true; throw error }
    }
}

/// Application-specific menu observation is injected; native mutation always enters the
/// coordinator above. Observation callbacks must resolve the current chain and exact refs.
struct NativeCoordinatorMenuDriver: NativeMenuWorkflowDriver {
    let context: NativeCompositeActionContext
    let observeChain: () throws -> String?
    let resolve: (NativeMenuWorkflowStep) throws -> [NativeMenuItemEvidence]
    let makeAction: (NativeMenuItemEvidence) throws -> NativeActionPayload
    func currentMenuChain() throws -> String? { try observeChain() }
    func resolveUniqueItem(_ step: NativeMenuWorkflowStep) throws -> [NativeMenuItemEvidence] { try resolve(step) }
    func pressOnce(_ item: NativeMenuItemEvidence) throws -> NativeDispatch {
        let action = try makeAction(item)
        guard action.kind == .menu, action.ref == item.itemReference else { throw NativeActionStateError.stalePermit }
        return NativeMenuWorkflow.confirmedDispatch(try context.perform(action: action))
    }
}

struct NativeCoordinatorScrollDriver: NativeScrollWorkflowDriver {
    let context: NativeCompositeActionContext
    let observe: () throws -> NativeViewportObservation
    let makeAction: (Int) throws -> NativeActionPayload
    func observeViewport() throws -> NativeViewportObservation { try observe() }
    func scrollOnce(stepIndex: Int) throws -> NativeDispatch {
        let action = try makeAction(stepIndex)
        guard action.kind == .scroll else { throw NativeActionStateError.stalePermit }
        return NativeScrollWorkflow.confirmedDispatch(try context.perform(action: action))
    }
}

private final class CompositeReportBox: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var result: Result<NativeAXActionReport, DriverError>?
    func finish(_ result: Result<NativeAXActionReport, DriverError>) {
        lock.lock(); defer { lock.unlock() }
        guard self.result == nil else { return }
        self.result = result; semaphore.signal()
    }
    func wait(timeout: TimeInterval, cancellation: NativeCancellationToken) -> Result<NativeAXActionReport, DriverError> {
        let deadline = DispatchTime.now() + timeout
        while semaphore.wait(timeout: .now() + 0.01) != .success {
            if cancellation.isCancelled {
                return .failure(.init(code: "WORKFLOW_CANCELLED", message: "Stop requested; the coordinator retains child cleanup ownership."))
            }
            if DispatchTime.now() >= deadline {
                return .failure(.init(code: "WORKFLOW_TIMEOUT", message: "Child action remains owned by the coordinator; reconcile its durable status before continuing."))
            }
        }
        lock.lock(); defer { lock.unlock() }
        return result!
    }
}
