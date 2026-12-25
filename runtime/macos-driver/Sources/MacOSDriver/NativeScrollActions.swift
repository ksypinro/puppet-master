import Foundation

struct NativeScrollPreparation: Sendable {
    let container: NativeTargetRef
    let window: NativeTargetRef
    let processGeneration: String
    let geometryGeneration: Int
    let viewportPoint: NativeDesktopPoint
    let beforeViewportSignature: String
    let frontmost: Bool
    let enabled: Bool
    let hitValidated: Bool
    let supportedMechanisms: Set<String>
}

struct NativeScrollPlan: Sendable {
    let sequence: NativeEventSequence
    let container: NativeTargetRef
    let geometryGeneration: Int
    let beforeViewportSignature: String
    let mechanism: NativeScrollUnits
}

enum NativeScrollPlanError: Error, Equatable {
    case unsupportedAction, authorizationRequired, staleContainer, unsafeViewport
    case unsupportedMechanism, invalidAmount, unitMismatch
}

enum NativeScrollPlanner {
    static let maximumWheelUnits = 32
    static let maximumPixelsPerUnit = 120

    static func plan(action: NativeActionPayload, preparation: NativeScrollPreparation,
                     permit: NativeDispatchPermit, lease: NativeInputLeaseAuthority,
                     nowNanoseconds: UInt64) throws -> NativeScrollPlan {
        guard action.kind == .scroll, let axis = action.scrollAxis,
              let direction = action.scrollDirection, let amount = action.scrollAmount,
              let units = action.scrollUnits else { throw NativeScrollPlanError.unsupportedAction }
        guard lease.canDispatch, action.delivery.delivery == .foregroundInput,
              action.delivery.allowForeground else { throw NativeScrollPlanError.authorizationRequired }
        guard preparation.container == action.ref,
              preparation.processGeneration == action.ref.processGeneration,
              preparation.window.elementToken == action.ref.windowToken,
              preparation.window.processGeneration == preparation.processGeneration,
              preparation.geometryGeneration > 0, preparation.frontmost,
              preparation.enabled, preparation.hitValidated,
              !preparation.beforeViewportSignature.isEmpty,
              action.ref.expiresAtMonotonicNS > nowNanoseconds,
              !permit.actionID.isEmpty, permit.workerEpoch > 0,
              permit.leaseEpoch == lease.leaseEpoch,
              permit.requestFingerprint.utf8.count == 64,
              permit.deadlineNanoseconds > nowNanoseconds else {
            throw NativeScrollPlanError.staleContainer
        }
        guard units == .pixels, preparation.supportedMechanisms.contains("foreground_pixel_wheel") else {
            // Do not silently exchange lines/pages/numeric mechanisms for wheel deltas.
            throw NativeScrollPlanError.unsupportedMechanism
        }
        guard amount.isFinite, amount.rounded(.towardZero) == amount,
              amount >= 1, amount <= Double(maximumWheelUnits * maximumPixelsPerUnit) else {
            throw NativeScrollPlanError.invalidAmount
        }
        guard (axis == .vertical && (direction == .up || direction == .down))
                || (axis == .horizontal && (direction == .left || direction == .right)) else {
            throw NativeScrollPlanError.unitMismatch
        }
        let sign = (direction == .up || direction == .right) ? 1 : -1
        var remaining = Int(amount)
        var unitsList: [NativeEventUnit] = [NativeEventUnit(actionID: permit.actionID, ordinal: 0,
            kind: .pointerMove, point: preparation.viewportPoint, button: nil, virtualKey: nil,
            modifierFlags: 0, wheelDelta: nil, plan: .noStateChange)]
        while remaining > 0 {
            let delta = min(maximumPixelsPerUnit, remaining) * sign
            unitsList.append(NativeEventUnit(actionID: permit.actionID, ordinal: unitsList.count,
                kind: .wheel, point: preparation.viewportPoint, button: nil, virtualKey: nil,
                modifierFlags: 0, wheelDelta: Int32(delta), plan: .possibleScroll, wheelAxis: axis))
            remaining -= abs(delta)
        }
        let sequence = try NativeEventSequence(actionID: permit.actionID, workerEpoch: permit.workerEpoch,
            deadlineNanoseconds: permit.deadlineNanoseconds, units: unitsList,
            interUnitDelayNanoseconds: unitsList.count > 2 ? 8_000_000 : 0)
        return NativeScrollPlan(sequence: sequence, container: preparation.container,
            geometryGeneration: preparation.geometryGeneration,
            beforeViewportSignature: preparation.beforeViewportSignature, mechanism: units)
    }
}

protocol NativeScrollWorkflowDriver {
    /// Must obtain fresh public viewport/visible-neighborhood evidence, never cached row refs.
    func observeViewport() throws -> NativeViewportObservation
    /// Must route exactly one separately keyed action through the coordinator under the workflow lease.
    func scrollOnce(stepIndex: Int) throws -> NativeDispatch
}

struct NativeScrollWorkflowResult: Sendable {
    let outcome: NativeRevealSearchOutcome
    let dispatchedSteps: Int
    let uncertainStep: Bool
    let viewport: NativeViewportObservation?
}

enum NativeScrollWorkflow {
    static func confirmedDispatch(_ report: NativeAXActionReport) -> NativeDispatch {
        if report.dispatch == .dispatched, report.outcome == .completed,
           report.cleanup == .complete, report.emittedUnits > 0 { return .dispatched }
        if report.dispatch == .notDispatched, report.emittedUnits == 0,
           report.outcome != .unknown, [.complete, .notRequired].contains(report.cleanup) { return .notDispatched }
        return .unknown
    }

    static func reveal(search: inout NativeRevealSearch, cancellation: NativeCancellationToken,
                       driver: NativeScrollWorkflowDriver,
                       clock: () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }) -> NativeScrollWorkflowResult {
        var dispatched = 0
        if let terminal = search.terminalOutcome {
            return .init(outcome: terminal, dispatchedSteps: 0, uncertainStep: search.terminalStepUncertain, viewport: nil)
        }
        while true {
            let viewport: NativeViewportObservation
            do { viewport = try driver.observeViewport() }
            catch {
                search.stop(.staleContainer)
                return .init(outcome: .staleContainer, dispatchedSteps: dispatched, uncertainStep: false, viewport: nil)
            }
            let decision = search.observe(viewport, nowNanoseconds: clock(), cancelled: cancellation.isCancelled)
            guard decision.outcome == .stepRequired else {
                return .init(outcome: decision.outcome, dispatchedSteps: dispatched, uncertainStep: false, viewport: viewport)
            }
            // Observation and resolution may block. Check authority again before allowing a step.
            guard !cancellation.isCancelled, clock() < search.deadlineNanoseconds else {
                search.stop(cancellation.isCancelled ? .cancelled : .deadline)
                return .init(outcome: cancellation.isCancelled ? .cancelled : .deadline,
                    dispatchedSteps: dispatched, uncertainStep: false, viewport: viewport)
            }
            do {
                let result = try driver.scrollOnce(stepIndex: decision.stepIndex)
                guard result == .dispatched else {
                    search.stop(.stepUnconfirmed, uncertainStep: result != .notDispatched)
                    return .init(outcome: .stepUnconfirmed, dispatchedSteps: dispatched,
                        uncertainStep: result != .notDispatched, viewport: viewport)
                }
                dispatched += 1
            } catch {
                search.stop(.stepUnconfirmed, uncertainStep: true)
                return .init(outcome: .stepUnconfirmed, dispatchedSteps: dispatched, uncertainStep: true, viewport: viewport)
            }
            // Always observe after a delivered step, including the final allowed step.
        }
    }
}
