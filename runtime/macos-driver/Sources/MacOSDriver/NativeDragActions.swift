import Foundation

struct NativeDragPreparation: Sendable {
    let source: NativeTargetRef
    let destination: NativeTargetRef
    let sourcePoint: NativeDesktopPoint
    let destinationPoint: NativeDesktopPoint
    let processGeneration: String
    let geometryGeneration: Int
    let preparedAtMonotonicNS: UInt64
    let frontmost: Bool
    let sourceEnabled: Bool
    let sourceHitValidated: Bool
    let destinationHitValidated: Bool
}

struct NativeDragPlan: Sendable {
    let sequence: NativeEventSequence
    let source: NativeTargetRef
    let destination: NativeTargetRef
    let geometryGeneration: Int
}

enum NativeDragPlanError: Error, Equatable {
    case unsupportedAction, authorizationRequired, staleTarget, invalidDuration
}

enum NativeDragPlanner {
    static func plan(action: NativeActionPayload, preparation: NativeDragPreparation,
                     permit: NativeDispatchPermit, lease: NativeInputLeaseAuthority,
                     nowNanoseconds: UInt64, durationMS: Int = 300) throws -> NativeDragPlan {
        guard action.kind == .drag else { throw NativeDragPlanError.unsupportedAction }
        guard lease.canDispatch, action.delivery.delivery == .foregroundInput,
              action.delivery.allowForeground else { throw NativeDragPlanError.authorizationRequired }
        guard let sourceRef = action.source?.ref, let destinationRef = action.destination?.ref,
              sourceRef == action.ref, sourceRef.windowToken == destinationRef.windowToken,
              preparation.source == sourceRef, preparation.destination == destinationRef,
              preparation.processGeneration == action.ref.processGeneration,
              sourceRef.processGeneration == preparation.processGeneration,
              destinationRef.processGeneration == preparation.processGeneration,
              preparation.geometryGeneration > 0, preparation.frontmost, preparation.sourceEnabled,
              preparation.sourceHitValidated, preparation.destinationHitValidated,
              preparation.preparedAtMonotonicNS <= nowNanoseconds,
              nowNanoseconds - preparation.preparedAtMonotonicNS <= 100_000_000,
              sourceRef.expiresAtMonotonicNS > nowNanoseconds,
              destinationRef.expiresAtMonotonicNS > nowNanoseconds,
              !permit.actionID.isEmpty, permit.workerEpoch > 0,
              permit.leaseEpoch == lease.leaseEpoch,
              permit.requestFingerprint.utf8.count == 64,
              permit.deadlineNanoseconds > nowNanoseconds else {
            throw NativeDragPlanError.staleTarget
        }
        guard (1...2_000).contains(durationMS) else { throw NativeDragPlanError.invalidDuration }
        let pointCount = min(16, max(2, Int(ceil(Double(durationMS) / 100.0))))
        var units: [NativeEventUnit] = [NativeEventUnit(actionID: permit.actionID, ordinal: 0,
            kind: .pointerMove, point: preparation.sourcePoint, button: nil, virtualKey: nil,
            modifierFlags: 0, wheelDelta: nil, plan: .noStateChange),
            NativeEventUnit(actionID: permit.actionID, ordinal: 1, kind: .pointerDown,
                point: preparation.sourcePoint, button: .left, virtualKey: nil,
                modifierFlags: 0, wheelDelta: nil, plan: .possiblePress)]
        for index in 1...pointCount {
            let fraction = Double(index) / Double(pointCount)
            guard let point = NativeDesktopPoint(
                x: preparation.sourcePoint.x + (preparation.destinationPoint.x - preparation.sourcePoint.x) * fraction,
                y: preparation.sourcePoint.y + (preparation.destinationPoint.y - preparation.sourcePoint.y) * fraction) else {
                throw NativeDragPlanError.staleTarget
            }
            units.append(NativeEventUnit(actionID: permit.actionID, ordinal: units.count,
                kind: .pointerDrag, point: point, button: .left, virtualKey: nil,
                modifierFlags: 0, wheelDelta: nil, plan: .possibleSelection))
        }
        units.append(NativeEventUnit(actionID: permit.actionID, ordinal: units.count,
            kind: .pointerUp, point: preparation.destinationPoint, button: .left,
            virtualKey: nil, modifierFlags: 0, wheelDelta: nil, plan: .possibleSelection))
        let delay = UInt64((Double(durationMS) * 1_000_000) / Double(max(1, units.count - 1)))
        let sequence = try NativeEventSequence(actionID: permit.actionID, workerEpoch: permit.workerEpoch,
            deadlineNanoseconds: permit.deadlineNanoseconds, units: units,
            interUnitDelayNanoseconds: delay)
        return NativeDragPlan(sequence: sequence, source: sourceRef, destination: destinationRef,
            geometryGeneration: preparation.geometryGeneration)
    }
}
