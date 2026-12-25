import AppKit
import Foundation
import XCTest
@testable import MacOSDriver

final class NativeScrollTests: XCTestCase {
    func testOnlyCompletedCleanWheelReportsPermitContinuation() {
        func report(_ outcome: NativeOutcome, _ cleanup: NativeCleanup = .complete, _ units: Int = 2) -> NativeAXActionReport {
            .init(dispatch: .dispatched, outcome: outcome, verification: .unverified, cleanup: cleanup, emittedUnits: units)
        }
        XCTAssertEqual(NativeScrollWorkflow.confirmedDispatch(report(.completed)), .dispatched)
        XCTAssertEqual(NativeScrollWorkflow.confirmedDispatch(report(.cancelled)), .unknown)
        XCTAssertEqual(NativeScrollWorkflow.confirmedDispatch(report(.unknown)), .unknown)
        XCTAssertEqual(NativeScrollWorkflow.confirmedDispatch(report(.completed, .unknown)), .unknown)
        XCTAssertEqual(NativeScrollWorkflow.confirmedDispatch(report(.completed, .complete, 0)), .unknown)
    }
    func testUnconfirmedSearchRemainsTerminalWithoutObservingAgain() throws {
        for dispatch: NativeDispatch in [.unknown, .notDispatched] {
            let f = try NativeInputPlanFixture()
            var search = try NativeRevealSearch(targetKey: "row173", container: f.rig.ref,
                processGeneration: "process", deadlineNanoseconds: UInt64.max, maximumSteps: 32)
            let driver = ScrollDriver(ref: f.rig.ref); driver.dispatch = dispatch
            let first = NativeScrollWorkflow.reveal(search: &search, cancellation: FakeCancellationToken(), driver: driver)
            let second = NativeScrollWorkflow.reveal(search: &search, cancellation: FakeCancellationToken(), driver: driver)
            XCTAssertEqual(first.outcome, .stepUnconfirmed)
            XCTAssertEqual(second.outcome, first.outcome)
            XCTAssertEqual(second.uncertainStep, first.uncertainStep)
            XCTAssertEqual(driver.indices, [1]); XCTAssertEqual(driver.observations, 1)
        }
    }
    func testWheelAxesUnitsAndPartialGuard() throws {
        for (axis, direction, sign) in [("vertical", "down", -1), ("horizontal", "right", 1)] {
            let f = try NativeInputPlanFixture(); f.rig.shim.role = "AXScrollArea"
            let action = try f.action("scroll", ["scroll_axis": axis, "scroll_direction": direction, "scroll_amount": 241, "scroll_units": "pixels"])
            let prepared = try f.prepare(action)
            XCTAssertEqual(prepared.sequence.units.map(\.kind), [.pointerMove, .wheel, .wheel, .wheel])
            XCTAssertEqual(prepared.sequence.units.compactMap(\.wheelDelta), [Int32(120 * sign), Int32(120 * sign), Int32(sign)])
            XCTAssertTrue(f.rig.service.validateInputUnit(.init(validationToken: prepared.validationToken, ordinal: 0), cancellation: FakeCancellationToken()))
            f.rig.shim.targetX += 1
            XCTAssertFalse(f.rig.service.validateInputUnit(.init(validationToken: prepared.validationToken, ordinal: 1), cancellation: FakeCancellationToken()))
        }
    }
    func testScrollRefusesWrongRoleAndUnitFallback() throws {
        let f = try NativeInputPlanFixture()
        let fields: [String: Any] = ["scroll_axis": "vertical", "scroll_direction": "down", "scroll_amount": 1, "scroll_units": "pixels"]
        XCTAssertThrowsError(try f.prepare(f.action("scroll", fields)))
        f.rig.shim.role = "AXScrollArea"
        XCTAssertThrowsError(try f.prepare(f.action("scroll", fields.merging(["scroll_units": "lines"]) { _, n in n })))
    }
    func testRevealFindsRow173AndDoesNotReuseTerminalSearch() throws {
        let f = try NativeInputPlanFixture()
        var search = try NativeRevealSearch(targetKey: "row173", container: f.rig.ref, processGeneration: "process", deadlineNanoseconds: UInt64.max, maximumSteps: 32)
        let driver = ScrollDriver(ref: f.rig.ref)
        let result = NativeScrollWorkflow.reveal(search: &search, cancellation: FakeCancellationToken(), driver: driver)
        XCTAssertEqual(result.outcome, .found); XCTAssertEqual(result.dispatchedSteps, 3)
        XCTAssertEqual(driver.indices, [1, 2, 3])
        let again = NativeScrollWorkflow.reveal(search: &search, cancellation: FakeCancellationToken(), driver: driver)
        XCTAssertEqual(again.dispatchedSteps, 0)
    }
    func testSearchStopsOnDuplicateNoProgressStaleBudgetAndUnknownStep() throws {
        let f = try NativeInputPlanFixture()
        func search(_ max: Int = 4) throws -> NativeRevealSearch {
            try NativeRevealSearch(targetKey: "row173", container: f.rig.ref, processGeneration: "process", deadlineNanoseconds: UInt64.max, maximumSteps: max)
        }
        func viewport(_ gen: UInt64, _ sig: String, _ keys: [String] = []) -> NativeViewportObservation {
            .init(container: f.rig.ref, processGeneration: "process", viewportGeneration: gen, viewportSignature: sig,
                visibleTargetKeys: keys, atStart: false, atEnd: false, searchTowardEnd: true)
        }
        var s = try search(); XCTAssertEqual(s.observe(viewport(1, "a", ["row173", "row173"]), nowNanoseconds: 1, cancelled: false).outcome, .ambiguous)
        s = try search(); _ = s.observe(viewport(1, "a"), nowNanoseconds: 1, cancelled: false)
        XCTAssertEqual(s.observe(viewport(2, "a"), nowNanoseconds: 1, cancelled: false).outcome, .stepRequired)
        XCTAssertEqual(s.observe(viewport(3, "a"), nowNanoseconds: 1, cancelled: false).outcome, .noProgress)
        s = try search(); _ = s.observe(viewport(1, "a"), nowNanoseconds: 1, cancelled: false)
        XCTAssertEqual(s.observe(viewport(1, "b"), nowNanoseconds: 1, cancelled: false).outcome, .staleContainer)
        s = try search(1); _ = s.observe(viewport(1, "a"), nowNanoseconds: 1, cancelled: false)
        XCTAssertEqual(s.observe(viewport(2, "b"), nowNanoseconds: 1, cancelled: false).outcome, .budgetExhausted)
        s = try search(); let d = ScrollDriver(ref: f.rig.ref); d.dispatch = .unknown
        let result = NativeScrollWorkflow.reveal(search: &s, cancellation: FakeCancellationToken(), driver: d)
        XCTAssertEqual(result.outcome, .stepUnconfirmed); XCTAssertTrue(result.uncertainStep); XCTAssertEqual(d.indices.count, 1)
    }
}
private final class ScrollDriver: NativeScrollWorkflowDriver {
    var observations = 0
    let ref: NativeTargetRef; var indices: [Int] = []; var dispatch: NativeDispatch = .dispatched
    init(ref: NativeTargetRef) { self.ref = ref }
    func observeViewport() throws -> NativeViewportObservation {
        observations += 1
        return .init(container: ref, processGeneration: ref.processGeneration, viewportGeneration: UInt64(indices.count + 1),
            viewportSignature: "viewport\(indices.count)", visibleTargetKeys: indices.count == 3 ? ["row173"] : [],
            atStart: false, atEnd: false, searchTowardEnd: true)
    }
    func scrollOnce(stepIndex: Int) throws -> NativeDispatch { indices.append(stepIndex); return dispatch }
}

final class NativeMenuWorkflowTests: XCTestCase {
    func testPublicMenuIsOneExactRoleGuardedActionAndNoFalseCompletion() throws {
        let f = try NativeSemanticFixture(); f.shim.role = "AXMenuItem"
        let result = try f.execute("menu", allowForeground: true)
        XCTAssertEqual(result.dispatch, .dispatched); XCTAssertEqual(result.verification, .unverified)
        XCTAssertEqual(f.shim.actions, ["AXPress"])
        f.shim.role = "AXButton"
        XCTAssertEqual(try f.execute("menu", allowForeground: true).dispatch, .notDispatched)
        XCTAssertEqual(f.shim.actions.count, 1)
    }
    func testMenuPrefixSurvivesLaterRefusalAndNeverRetries() throws {
        let f = try NativeSemanticFixture(); let d = MenuDriver(ref: f.ref)
        let steps = (0..<2).map { NativeMenuWorkflowStep(expectedMenuChain: "chain", itemReference: f.ref, commandIdentity: "command\($0)") }
        let r = NativeMenuWorkflow.execute(steps: steps, deadlineNanoseconds: UInt64.max, cancellation: FakeCancellationToken(), driver: d)
        XCTAssertEqual(r.dispatch, .mayHaveDispatched); XCTAssertEqual(r.completedSteps, 1); XCTAssertEqual(d.calls, 2)
    }
    func testMenuAmbiguityAndCancellationDuringResolutionPreventPress() throws {
        let f = try NativeSemanticFixture(); let d = MenuDriver(ref: f.ref); d.duplicate = true
        let step = NativeMenuWorkflowStep(expectedMenuChain: "chain", itemReference: f.ref, commandIdentity: "command")
        XCTAssertEqual(NativeMenuWorkflow.execute(steps: [step], deadlineNanoseconds: UInt64.max, cancellation: FakeCancellationToken(), driver: d).stoppedBy, "ambiguous_item")
        XCTAssertEqual(d.calls, 0)
        let token = FakeCancellationToken(); d.duplicate = false; d.onResolve = { token.isCancelled = true }
        XCTAssertEqual(NativeMenuWorkflow.execute(steps: [step], deadlineNanoseconds: UInt64.max, cancellation: token, driver: d).dispatch, .notDispatched)
        XCTAssertEqual(d.calls, 0)
    }
    func testModalPostObservationCannotSubstituteAnotherInstance() throws {
        let f = try NativeInputPlanFixture(); let d = ModalDriver(ref: f.rig.ref, owner: f.window)
        let r = NativeModalWorkflow.act(target: f.rig.ref, owner: f.window, processGeneration: "process", action: .dismiss,
            deadlineNanoseconds: UInt64.max, cancellation: FakeCancellationToken(), driver: d)
        XCTAssertEqual(r, .mayHaveDispatched("modal_post_identity_changed")); XCTAssertEqual(d.calls, 1)
    }
    func testOrdinaryWindowCannotBeDismissedAsModal() throws {
        let f = try NativeSemanticFixture(); f.shim.role = "AXWindow"
        XCTAssertEqual(try f.execute("modal", fields: ["modal_action": "dismiss"]).dispatch, .notDispatched)
        XCTAssertTrue(f.shim.actions.isEmpty)
    }
}
private final class MenuDriver: NativeMenuWorkflowDriver {
    let ref: NativeTargetRef; var calls = 0; var duplicate = false; var onResolve: (() -> Void)?
    init(ref: NativeTargetRef) { self.ref = ref }
    func currentMenuChain() throws -> String? { "chain" }
    func resolveUniqueItem(_ step: NativeMenuWorkflowStep) throws -> [NativeMenuItemEvidence] {
        onResolve?(); let item = NativeMenuItemEvidence(menuChain: "chain", itemReference: ref, commandIdentity: step.commandIdentity, enabled: true)
        return duplicate ? [item, item] : [item]
    }
    func pressOnce(_ item: NativeMenuItemEvidence) throws -> NativeDispatch { calls += 1; return calls == 1 ? .dispatched : .notDispatched }
}
private final class ModalDriver: NativeModalWorkflowDriver {
    let ref: NativeTargetRef; let owner: NativeTargetRef; var calls = 0
    init(ref: NativeTargetRef, owner: NativeTargetRef) { self.ref = ref; self.owner = owner }
    func observeModal(target: NativeTargetRef) throws -> NativeModalObservation {
        .init(targetWindow: calls == 0 ? ref : owner, ownerWindow: owner, processGeneration: "process", visible: calls == 0, modalAction: .dismiss)
    }
    func activateExplicitAction(_ observation: NativeModalObservation) throws -> NativeDispatch { calls += 1; return .dispatched }
}

final class NativeDragTests: XCTestCase {
    func testBoundedBalancedPathAndDestinationIdentityRefusal() throws {
        let f = try NativeInputPlanFixture()
        let point: [String: Any] = ["geometry": f.geometry, "ref": try JSONSerialization.jsonObject(with: JSONEncoder().encode(f.rig.ref))]
        let prepared = try f.prepare(f.action("drag", ["source": point, "destination": point]))
        let units = prepared.sequence.units
        XCTAssertEqual(units.first?.kind, .pointerMove); XCTAssertEqual(units[1].kind, .pointerDown)
        XCTAssertEqual(units.last?.kind, .pointerUp); XCTAssertTrue(units.count <= 19)
        XCTAssertTrue(units.dropFirst(2).dropLast().allSatisfy { $0.kind == .pointerDrag })
        XCTAssertTrue(f.rig.service.validateInputUnit(.init(validationToken: prepared.validationToken, ordinal: 0), cancellation: FakeCancellationToken()))
        f.rig.shim.wrongWindow = true
        XCTAssertFalse(f.rig.service.validateInputUnit(.init(validationToken: prepared.validationToken, ordinal: 1), cancellation: FakeCancellationToken()))
    }
}

final class NativeOwnedWindowTests: XCTestCase {
    func testOwnedLaunchSelectCloseAndUnsavedSheetNeverQuitsApp() throws {
        let f = try NativeInputPlanFixture(); let registry = NativeOwnedWindowRegistry()
        let owned = NativeOwnedWindow(ownershipID: "owned", processID: 44, processStartIdentity: "start", processGeneration: "process",
            windowReference: f.window, registeredAtMonotonicNS: 1)
        let d = OwnedWindowDriver(owned)
        let window = try NativeOwnedWindowWorkflow.launch(deadlineNanoseconds: UInt64.max,
            cancellation: FakeCancellationToken(), registry: registry, driver: d)
        XCTAssertEqual(window, owned); XCTAssertEqual(d.launches, 1)
        func act(_ close: Bool, _ start: String = "start") -> NativeOwnedWindowWorkflowResult {
            NativeOwnedWindowWorkflow.act(ownershipID: "owned", processStartIdentity: start, processGeneration: "process",
                close: close, deadlineNanoseconds: UInt64.max, cancellation: FakeCancellationToken(), registry: registry, driver: d)
        }
        XCTAssertEqual(act(false), .observedSelection)
        XCTAssertEqual(act(true, "replacement"), .refused("window_not_owned_or_expired")); XCTAssertEqual(d.closes, 0)
        d.closed = false
        XCTAssertEqual(act(true), .mayHaveDispatched("window_still_present_or_sheet_pending"))
        XCTAssertNotNil(registry.ownedWindow(ownershipID: "owned", processStartIdentity: "start", processGeneration: "process"))
        d.closed = true
        XCTAssertEqual(act(true), .observedClosure)
        XCTAssertEqual(act(true), .refused("window_not_owned_or_expired")); XCTAssertEqual(d.closes, 2)
    }
    func testElementReferenceCannotGrantWindowCloseOwnership() throws {
        let f = try NativeInputPlanFixture()
        let bad = NativeOwnedWindow(ownershipID: "bad", processID: 44, processStartIdentity: "start", processGeneration: "process",
            windowReference: f.rig.ref, registeredAtMonotonicNS: 1)
        XCTAssertThrowsError(try NativeOwnedWindowRegistry().register(bad))
    }
}
private final class OwnedWindowDriver: NativeOwnedWindowDriver {
    let window: NativeOwnedWindow; var launches = 0; var closes = 0; var closed = false
    init(_ window: NativeOwnedWindow) { self.window = window }
    func launchOnce() throws -> String { launches += 1; return "launch" }
    func waitForOwnedWindow(launchIdentity: String, deadlineNanoseconds: UInt64) throws -> NativeOwnedWindow { window }
    func selectOnce(_ window: NativeOwnedWindow) throws -> NativeDispatch { .dispatched }
    func observeSelected(_ window: NativeOwnedWindow) throws -> Bool { true }
    func closeOnce(_ window: NativeOwnedWindow) throws -> NativeDispatch { closes += 1; return .dispatched }
    func observeClosed(_ window: NativeOwnedWindow) throws -> Bool { closed }
}

extension NativeDragTests {
    func testCancellationAfterEveryDragPrefixReleasesOnlyOwnedDownAndNeverProvesDrop() throws {
        let f = try NativeInputPlanFixture()
        let point: [String: Any] = ["geometry": f.geometry, "ref": try JSONSerialization.jsonObject(with: JSONEncoder().encode(f.rig.ref))]
        let plan = try f.prepare(f.action("drag", ["source": point, "destination": point])).sequence
        for prefix in 0..<plan.units.count {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let ledger = try FileNativeHeldInputLedger(directory: root)
            let emitter = NativeRecordingEventEmitter(); let cancellation = FakeCancellationToken()
            let watchdog = NativeInputWatchdog(ledger: ledger, physical: FakePhysicalUp(), emitter: emitter)
            let result = watchdog.execute(plan, permit: f.permit, cancellation: cancellation) { unit in
                if unit.ordinal == prefix { cancellation.isCancelled = true }
            }
            XCTAssertEqual(result.emittedPrefix.count, prefix)
            XCTAssertEqual(result.cleanupReceipts.count, prefix >= 2 ? 1 : 0)
            XCTAssertTrue(try ledger.snapshot().entries.isEmpty)
            XCTAssertTrue(result.cleanupComplete); XCTAssertEqual(result.applicationEffect, "unknown")
        }
    }
    func testNewOverlayBeforeDropDeniesFinalUnit() throws {
        let f = try NativeInputPlanFixture()
        let point: [String: Any] = ["geometry": f.geometry, "ref": try JSONSerialization.jsonObject(with: JSONEncoder().encode(f.rig.ref))]
        let p = try f.prepare(f.action("drag", ["source": point, "destination": point]))
        for i in 0..<(p.sequence.units.count - 1) {
            XCTAssertTrue(f.rig.service.validateInputUnit(.init(validationToken: p.validationToken, ordinal: i), cancellation: FakeCancellationToken()))
        }
        f.rig.shim.hitOverride = f.rig.shim.other
        XCTAssertFalse(f.rig.service.validateInputUnit(.init(validationToken: p.validationToken, ordinal: p.sequence.units.count - 1), cancellation: FakeCancellationToken()))
    }
}

extension NativeScrollTests {
    func testFreshSnapshotReferencesNeedTheOriginalContainerWitness() throws {
        let f = try NativeInputPlanFixture()
        var search = try NativeRevealSearch(targetKey: "row173", container: f.rig.ref, processGeneration: "process",
            deadlineNanoseconds: UInt64.max, maximumSteps: 4, containerWitness: "retained-container")
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(f.rig.ref)) as! [String: Any]
        json["element_token"] = "fresh-container-ref"; json["window_token"] = "fresh-window-ref"; json["snapshot_generation"] = 2
        let renewed = try JSONDecoder().decode(NativeTargetRef.self, from: JSONSerialization.data(withJSONObject: json))
        let viewport = NativeViewportObservation(container: renewed, processGeneration: "process", viewportGeneration: 2,
            viewportSignature: "new-neighborhood", visibleTargetKeys: ["row173"], atStart: false, atEnd: false,
            searchTowardEnd: true, containerWitness: "retained-container")
        XCTAssertEqual(search.observe(viewport, nowNanoseconds: 1, cancelled: false).outcome, .found)
        search = try NativeRevealSearch(targetKey: "row173", container: f.rig.ref, processGeneration: "process",
            deadlineNanoseconds: UInt64.max, maximumSteps: 4, containerWitness: "different-container")
        XCTAssertEqual(search.observe(viewport, nowNanoseconds: 1, cancelled: false).outcome, .staleContainer)
    }
}

extension NativeMenuWorkflowTests {
    func testNestedMenuResolvesFutureReferenceOnlyAfterItsParentOpens() throws {
        let f = try NativeSemanticFixture(); let d = NestedMenuDriver(ref: f.ref)
        let result = NativeMenuWorkflow.execute(steps: [
            .init(expectedMenuChain: "root", commandIdentity: "open-submenu"),
            .init(expectedMenuChain: "submenu", commandIdentity: "duplicate-label-scoped-command")],
            deadlineNanoseconds: UInt64.max, cancellation: FakeCancellationToken(), driver: d)
        XCTAssertNil(result.stoppedBy); XCTAssertEqual(result.completedSteps, 2)
        XCTAssertEqual(d.commands, ["open-submenu", "duplicate-label-scoped-command"])
    }
    func testDisabledMenuAndUnknownNativeCallbackNeverFallbackOrRepeat() throws {
        let f = try NativeSemanticFixture(); f.shim.role = "AXMenuItem"; f.shim.enabled = false
        XCTAssertEqual(try f.execute("menu", allowForeground: true).dispatch, .notDispatched)
        XCTAssertTrue(f.shim.actions.isEmpty)
        f.shim.enabled = true; f.shim.nativeResult = .cannotComplete
        XCTAssertEqual(try f.execute("menu", allowForeground: true).dispatch, .unknown)
        XCTAssertEqual(f.shim.actions, ["AXPress"])
    }
}
private final class NestedMenuDriver: NativeMenuWorkflowDriver {
    let ref: NativeTargetRef; var chain = "root"; var commands: [String] = []
    init(ref: NativeTargetRef) { self.ref = ref }
    func currentMenuChain() throws -> String? { chain }
    func resolveUniqueItem(_ step: NativeMenuWorkflowStep) throws -> [NativeMenuItemEvidence] {
        // The submenu's issued ref is deliberately unavailable until the opener commits.
        guard step.expectedMenuChain == chain else { return [] }
        return [.init(menuChain: chain, itemReference: ref, commandIdentity: step.commandIdentity, enabled: true)]
    }
    func pressOnce(_ item: NativeMenuItemEvidence) throws -> NativeDispatch {
        commands.append(item.commandIdentity); chain = commands.count == 1 ? "submenu" : "closed"
        return .dispatched
    }
}
