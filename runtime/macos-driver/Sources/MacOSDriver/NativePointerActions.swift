import Foundation

/// Created by the worker only after it has acquired the mutation lease, confirmed the
/// target process is frontmost, and completed fresh geometry/AX hit validation.
struct NativePointerPreparation: Sendable {
    let target: NativeTargetRef
    let window: NativeTargetRef
    let processID: Int32
    let processGeneration: String
    let geometryGeneration: Int
    let point: NativeDesktopPoint
    let preparedAtMonotonicNS: UInt64
    let foregroundConfirmed: Bool
    let enabled: Bool
}

enum NativePointerActionError: Error, Equatable {
    case unsupportedAction, authorizationRequired, leaseUnavailable, stalePreparation
}

enum NativePointerActionPlanner {
    static func sequence(action: NativeActionPayload, preparation: NativePointerPreparation,
                         permit: NativeDispatchPermit, lease: NativeInputLeaseAuthority,
                         nowNanoseconds: UInt64) throws -> NativeEventSequence {
        guard action.kind == .move || action.kind == .click else { throw NativePointerActionError.unsupportedAction }
        guard action.delivery.delivery == .foregroundInput, action.delivery.allowForeground else {
            throw NativePointerActionError.authorizationRequired
        }
        guard lease.canDispatch else { throw NativePointerActionError.leaseUnavailable }
        guard preparation.foregroundConfirmed else { throw NativePointerActionError.stalePreparation }
        guard preparation.enabled else { throw NativePointerActionError.stalePreparation }
        guard preparation.processID > 0,
              preparation.target == action.ref, preparation.processGeneration == action.ref.processGeneration,
              preparation.window.processGeneration == preparation.processGeneration,
              preparation.window.elementToken == action.ref.windowToken,
              preparation.geometryGeneration > 0,
              preparation.preparedAtMonotonicNS <= nowNanoseconds,
              nowNanoseconds - preparation.preparedAtMonotonicNS <= 100_000_000,
              action.ref.expiresAtMonotonicNS > nowNanoseconds,
              !permit.actionID.isEmpty, permit.workerEpoch > 0,
              permit.leaseEpoch == lease.leaseEpoch,
              permit.requestFingerprint.utf8.count == 64,
              permit.deadlineNanoseconds > nowNanoseconds else {
            throw NativePointerActionError.stalePreparation
        }

        if action.kind == .move {
            return try NativeEventSequence(actionID: permit.actionID, workerEpoch: permit.workerEpoch,
                deadlineNanoseconds: permit.deadlineNanoseconds,
                units: [unit(actionID: permit.actionID, ordinal: 0, kind: .pointerMove,
                    point: preparation.point, button: nil, plan: .noStateChange)])
        }

        guard let rawButton = action.button, let count = action.clickCount, (1...2).contains(count) else {
            throw NativePointerActionError.unsupportedAction
        }
        let button: NativeEventButton
        switch rawButton {
        case .left: button = .left
        case .right: button = .right
        }
        var units: [NativeEventUnit] = [unit(actionID: permit.actionID, ordinal: 0,
            kind: .pointerMove, point: preparation.point, button: nil, plan: .noStateChange)]
        for click in 0..<count {
            let base = units.count
            units.append(unit(actionID: permit.actionID, ordinal: base, kind: .pointerDown,
                point: preparation.point, button: button, plan: .possiblePress, clickState: click + 1))
            units.append(unit(actionID: permit.actionID, ordinal: base + 1, kind: .pointerUp,
                point: preparation.point, button: button, plan: .possiblePress, clickState: click + 1))
            if click + 1 < count {
                // Keep double click bounded and deterministic. Timing is supervisor-owned.
                units.append(unit(actionID: permit.actionID, ordinal: units.count, kind: .pointerMove,
                    point: preparation.point, button: nil, plan: .noStateChange))
            }
        }
        return try NativeEventSequence(actionID: permit.actionID, workerEpoch: permit.workerEpoch,
            deadlineNanoseconds: permit.deadlineNanoseconds, units: units,
            interUnitDelayNanoseconds: count == 2 ? 100_000_000 : 0)
    }

    private static func unit(actionID: String, ordinal: Int, kind: NativeEventKind,
                             point: NativeDesktopPoint, button: NativeEventButton?,
                             plan: NativeEventPlan, clickState: Int? = nil) -> NativeEventUnit {
        NativeEventUnit(actionID: actionID, ordinal: ordinal, kind: kind, point: point,
            button: button, virtualKey: nil, modifierFlags: 0, wheelDelta: nil, plan: plan, clickState: clickState)
    }
}
