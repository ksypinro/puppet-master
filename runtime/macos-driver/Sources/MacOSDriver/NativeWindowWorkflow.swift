import Foundation

struct NativeOwnedWindow: Codable, Sendable, Equatable {
    let ownershipID: String
    let processID: Int32
    let processStartIdentity: String
    let processGeneration: String
    let windowReference: NativeTargetRef
    let registeredAtMonotonicNS: UInt64
    enum CodingKeys: String, CodingKey {
        case ownershipID = "ownership_id", processID = "process_id"
        case processStartIdentity = "process_start_identity", processGeneration = "process_generation"
        case windowReference = "window_reference", registeredAtMonotonicNS = "registered_at_monotonic_ns"
    }
}

/// In-memory ownership ledger for windows explicitly launched by one workflow. It cannot
/// grant app-wide quit authority, and stale/reused process identities cannot authorize close.
final class NativeOwnedWindowRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var windows: [String: NativeOwnedWindow] = [:]

    func register(_ window: NativeOwnedWindow) throws {
        guard !window.ownershipID.isEmpty, window.ownershipID.utf8.count <= 128,
              window.processID > 0, !window.processStartIdentity.isEmpty,
              !window.processGeneration.isEmpty, window.registeredAtMonotonicNS > 0,
              window.windowReference.processGeneration == window.processGeneration,
              window.windowReference.elementToken == window.windowReference.windowToken else { throw NativeSupervisorError.identityMismatch }
        lock.lock(); defer { lock.unlock() }
        guard windows[window.ownershipID] == nil else { throw NativeSupervisorError.identityMismatch }
        windows[window.ownershipID] = window
    }

    func ownedWindow(ownershipID: String, processStartIdentity: String,
                     processGeneration: String) -> NativeOwnedWindow? {
        lock.lock(); defer { lock.unlock() }
        guard let entry = windows[ownershipID], entry.processStartIdentity == processStartIdentity,
              entry.processGeneration == processGeneration else { return nil }
        return entry
    }

    @discardableResult func remove(ownershipID: String, windowReference: NativeTargetRef) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard windows[ownershipID]?.windowReference == windowReference else { return false }
        windows.removeValue(forKey: ownershipID)
        return true
    }
}

struct NativeModalObservation: Sendable, Equatable {
    let targetWindow: NativeTargetRef
    let ownerWindow: NativeTargetRef
    let processGeneration: String
    let visible: Bool
    let modalAction: NativeModalAction
}

protocol NativeModalWorkflowDriver {
    func observeModal(target: NativeTargetRef) throws -> NativeModalObservation
    func activateExplicitAction(_ observation: NativeModalObservation) throws -> NativeDispatch
}

enum NativeModalWorkflowResult: Sendable, Equatable {
    case refused(String)
    case mayHaveDispatched(String)
    case observedDismissal
}

enum NativeModalWorkflow {
    static func act(target: NativeTargetRef, owner: NativeTargetRef, processGeneration: String,
                    action: NativeModalAction, deadlineNanoseconds: UInt64,
                    cancellation: NativeCancellationToken, driver: NativeModalWorkflowDriver) -> NativeModalWorkflowResult {
        guard !cancellation.isCancelled, DispatchTime.now().uptimeNanoseconds < deadlineNanoseconds else { return .refused("cancelled_or_expired") }
        let observed: NativeModalObservation
        do { observed = try driver.observeModal(target: target) }
        catch { return .refused("modal_state_unknown") }
        guard observed.visible, observed.targetWindow == target, observed.ownerWindow == owner,
              observed.processGeneration == processGeneration, target.processGeneration == processGeneration,
              observed.modalAction == action else { return .refused("modal_identity_or_action_mismatch") }
        if cancellation.isCancelled || DispatchTime.now().uptimeNanoseconds >= deadlineNanoseconds { return .refused("cancelled_or_expired") }
        do {
            let dispatch = try driver.activateExplicitAction(observed)
            if dispatch == .notDispatched { return .refused("modal_action_not_dispatched") }
            guard dispatch == .dispatched else { return .mayHaveDispatched("modal_callback_result_unknown") }
        } catch { return .mayHaveDispatched("modal_callback_result_unknown") }
        // A returned AX action does not prove the dialog callback committed. Observe the
        // public window state once and preserve uncertainty if it remains or cannot be read.
        do {
            let after = try driver.observeModal(target: target)
            guard after.targetWindow == target, after.ownerWindow == owner,
                  after.processGeneration == processGeneration, after.modalAction == action else {
                return .mayHaveDispatched("modal_post_identity_changed")
            }
            return after.visible ? .mayHaveDispatched("modal_still_visible") : .observedDismissal
        } catch { return .mayHaveDispatched("modal_post_state_unknown") }
    }
}

protocol NativeOwnedWindowDriver {
    /// Launch acknowledgement grants no window ownership. Return a unique launch correlation.
    func launchOnce() throws -> String
    func waitForOwnedWindow(launchIdentity: String, deadlineNanoseconds: UInt64) throws -> NativeOwnedWindow
    func selectOnce(_ window: NativeOwnedWindow) throws -> NativeDispatch
    func observeSelected(_ window: NativeOwnedWindow) throws -> Bool
    func closeOnce(_ window: NativeOwnedWindow) throws -> NativeDispatch
    /// Must prove this exact instance is absent; a pending unsaved sheet is not closed.
    func observeClosed(_ window: NativeOwnedWindow) throws -> Bool
}

enum NativeOwnedWindowWorkflowResult: Equatable {
    case refused(String), mayHaveDispatched(String), observedSelection, observedClosure
}

enum NativeOwnedWindowWorkflow {
    static func launch(deadlineNanoseconds: UInt64, cancellation: NativeCancellationToken,
                       registry: NativeOwnedWindowRegistry, driver: NativeOwnedWindowDriver) throws -> NativeOwnedWindow {
        guard !cancellation.isCancelled, DispatchTime.now().uptimeNanoseconds < deadlineNanoseconds else { throw NativeSupervisorError.identityMismatch }
        let launch = try driver.launchOnce()
        guard !launch.isEmpty else { throw NativeSupervisorError.identityMismatch }
        let window = try driver.waitForOwnedWindow(launchIdentity: launch, deadlineNanoseconds: deadlineNanoseconds)
        guard !cancellation.isCancelled, DispatchTime.now().uptimeNanoseconds < deadlineNanoseconds else { throw NativeSupervisorError.identityMismatch }
        try registry.register(window)
        return window
    }

    static func act(ownershipID: String, processStartIdentity: String, processGeneration: String,
                    close: Bool, deadlineNanoseconds: UInt64, cancellation: NativeCancellationToken,
                    registry: NativeOwnedWindowRegistry, driver: NativeOwnedWindowDriver) -> NativeOwnedWindowWorkflowResult {
        guard !cancellation.isCancelled, DispatchTime.now().uptimeNanoseconds < deadlineNanoseconds,
              let window = registry.ownedWindow(ownershipID: ownershipID, processStartIdentity: processStartIdentity,
                  processGeneration: processGeneration) else { return .refused("window_not_owned_or_expired") }
        do {
            let dispatch = try close ? driver.closeOnce(window) : driver.selectOnce(window)
            guard dispatch == .dispatched else {
                return dispatch == .notDispatched ? .refused("window_action_not_dispatched") : .mayHaveDispatched("window_callback_unknown")
            }
            let observed = try close ? driver.observeClosed(window) : driver.observeSelected(window)
            guard observed else { return .mayHaveDispatched(close ? "window_still_present_or_sheet_pending" : "window_selection_unverified") }
            if close { _ = registry.remove(ownershipID: ownershipID, windowReference: window.windowReference) }
            return close ? .observedClosure : .observedSelection
        } catch { return .mayHaveDispatched("window_callback_or_observation_unknown") }
    }
}
