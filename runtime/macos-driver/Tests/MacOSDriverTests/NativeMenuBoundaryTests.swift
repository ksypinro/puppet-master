import Foundation
import XCTest
@testable import MacOSDriver

final class NativeMenuBoundaryTests: XCTestCase {
    func testObservationParentTokenRoundTripAndInvalidBounds() throws {
        let node = NativeObservedNode(token: "child", attributes: [], parentToken: "parent")
        let bytes = try JSONEncoder().encode(node)
        XCTAssertEqual(try JSONDecoder().decode(NativeObservedNode.self, from: bytes).parentToken, "parent")
        for parent in ["", "child", String(repeating: "x", count: 129)] {
            let data = try JSONSerialization.data(withJSONObject: ["token": "child", "attributes": [], "actions": [], "parent_token": parent])
            XCTAssertThrowsError(try JSONDecoder().decode(NativeObservedNode.self, from: data))
        }
    }
    func testFinalChainReadCannotOutliveCancellationOrDeadline() throws {
        for cancel in [true, false] {
            let fixture = try NativeInputPlanFixture()
            let driver = BoundaryMenuDriver(fixture.rig.ref)
            let token = FakeCancellationToken()
            var now: UInt64 = 1
            driver.onChain = { count in
                if count == 2 { if cancel { token.isCancelled = true } else { now = 10 } }
            }
            let result = NativeMenuWorkflow.execute(steps: [driver.step], deadlineNanoseconds: 10,
                cancellation: token, driver: driver, clock: { now })
            XCTAssertEqual(result.dispatch, .notDispatched)
            XCTAssertEqual(result.stoppedBy, "cancelled_or_expired")
            XCTAssertEqual(driver.presses, 0)
        }
    }

    func testThrownPressIsNotCountedAsCompletedAndNeverRetries() throws {
        let fixture = try NativeInputPlanFixture(); let driver = BoundaryMenuDriver(fixture.rig.ref)
        driver.throwPress = true
        let result = NativeMenuWorkflow.execute(steps: [driver.step, driver.step], deadlineNanoseconds: 10,
            cancellation: FakeCancellationToken(), driver: driver, clock: { 1 })
        XCTAssertEqual(result.dispatch, .unknown); XCTAssertEqual(result.completedSteps, 0)
        XCTAssertEqual(driver.presses, 1)
    }

    func testDisabledAndChangedChainCannotPress() throws {
        let fixture = try NativeInputPlanFixture()
        for changed in [true, false] {
            let driver = BoundaryMenuDriver(fixture.rig.ref)
            if changed { driver.onChain = { if $0 == 2 { driver.chain = "replacement" } } }
            else { driver.enabled = false }
            let result = NativeMenuWorkflow.execute(steps: [driver.step], deadlineNanoseconds: 10,
                cancellation: FakeCancellationToken(), driver: driver, clock: { 1 })
            XCTAssertEqual(result.dispatch, .notDispatched); XCTAssertEqual(driver.presses, 0)
        }
    }

    func testPartialOrUncertainMenuReportCannotContinue() {
        let complete = NativeAXActionReport(dispatch: .dispatched, outcome: .completed,
            verification: .unverified, cleanup: .notRequired, emittedUnits: 1)
        XCTAssertEqual(NativeMenuWorkflow.confirmedDispatch(complete), .dispatched)
        for outcome: NativeOutcome in [.unknown, .cancelled, .timedOut] {
            let report = NativeAXActionReport(dispatch: .dispatched, outcome: outcome,
                verification: .unverified, cleanup: .notRequired, emittedUnits: 1)
            XCTAssertEqual(NativeMenuWorkflow.confirmedDispatch(report), .unknown)
        }
    }

    func testUnknownModalCallbackIsOneInvocationAndNotDismissed() throws {
        let fixture = try NativeInputPlanFixture()
        let driver = BoundaryModalDriver(fixture.rig.ref, owner: fixture.window)
        let result = NativeModalWorkflow.act(target: fixture.rig.ref, owner: fixture.window,
            processGeneration: "process", action: .dismiss, deadlineNanoseconds: UInt64.max,
            cancellation: FakeCancellationToken(), driver: driver)
        XCTAssertEqual(result, .mayHaveDispatched("modal_still_visible"))
        XCTAssertEqual(driver.presses, 1); XCTAssertEqual(driver.observations, 2)
    }

    func testDefinitelyRefusedModalDoesNotClaimPossibleCallback() throws {
        let fixture = try NativeInputPlanFixture()
        let driver = BoundaryModalDriver(fixture.rig.ref, owner: fixture.window); driver.dispatch = .notDispatched
        let result = NativeModalWorkflow.act(target: fixture.rig.ref, owner: fixture.window,
            processGeneration: "process", action: .dismiss, deadlineNanoseconds: UInt64.max,
            cancellation: FakeCancellationToken(), driver: driver)
        XCTAssertEqual(result, .refused("modal_action_not_dispatched"))
        XCTAssertEqual(driver.observations, 1)
    }
}

private final class BoundaryMenuDriver: NativeMenuWorkflowDriver {
    let ref: NativeTargetRef
    var chain = "owned/nested"
    var enabled = true
    var reads = 0
    var presses = 0
    var throwPress = false
    var onChain: ((Int) -> Void)?
    var step: NativeMenuWorkflowStep { .init(expectedMenuChain: "owned/nested", itemReference: ref, commandIdentity: "run") }
    init(_ ref: NativeTargetRef) { self.ref = ref }
    func currentMenuChain() throws -> String? { reads += 1; onChain?(reads); return chain }
    func resolveUniqueItem(_ step: NativeMenuWorkflowStep) throws -> [NativeMenuItemEvidence] {
        [.init(menuChain: chain, itemReference: ref, commandIdentity: "run", enabled: enabled)]
    }
    func pressOnce(_ item: NativeMenuItemEvidence) throws -> NativeDispatch {
        presses += 1
        if throwPress { throw NativeActionStateError.stalePermit }
        return .dispatched
    }
}
private final class BoundaryModalDriver: NativeModalWorkflowDriver {
    let ref: NativeTargetRef
    let owner: NativeTargetRef
    var presses = 0
    var observations = 0
    var dispatch: NativeDispatch = .dispatched
    init(_ ref: NativeTargetRef, owner: NativeTargetRef) { self.ref = ref; self.owner = owner }
    func observeModal(target: NativeTargetRef) throws -> NativeModalObservation {
        observations += 1
        return .init(targetWindow: ref, ownerWindow: owner, processGeneration: "process", visible: true, modalAction: .dismiss)
    }
    func activateExplicitAction(_ observation: NativeModalObservation) throws -> NativeDispatch { presses += 1; return dispatch }
}
