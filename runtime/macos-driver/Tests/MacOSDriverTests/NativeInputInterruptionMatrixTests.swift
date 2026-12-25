import Foundation
import XCTest
@testable import MacOSDriver

/// These tests use fake AX, physical state and emitters exclusively. They prove
/// state reduction and durable owned releases, not real IPC or desktop latency.
final class NativeInputInterruptionMatrixTests: XCTestCase {
    private func plans() throws -> [NativeEventSequence] {
        let f = try NativeInputPlanFixture()
        let point: [String: Any] = ["geometry": f.geometry, "ref": try JSONSerialization.jsonObject(with: JSONEncoder().encode(f.rig.ref))]
        let names = ["command", "shift", "option", "control"]
        var actions = try (0..<16).map { mask in
            try f.action("hotkey", ["key": "physical:90", "modifiers": names.enumerated().compactMap {
                mask & (1 << $0.offset) == 0 ? nil : $0.element
            }])
        }
        actions += try [f.action("click", ["geometry": f.geometry, "button": "left", "click_count": 2]),
                        f.action("drag", ["source": point, "destination": point])]
        return try actions.map {
            let original = try f.prepare($0).sequence
            return try NativeEventSequence(actionID: original.actionID, workerEpoch: original.workerEpoch,
                deadlineNanoseconds: 1_000, units: original.units)
        }
    }
    private func permit(_ plan: NativeEventSequence) -> NativeDispatchPermit {
        .init(permitID: UUID().uuidString, actionID: plan.actionID, requestFingerprint: String(repeating: "a", count: 64),
            leaseEpoch: "lease", workerEpoch: plan.workerEpoch, deadlineNanoseconds: plan.deadlineNanoseconds)
    }
    private func root() -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    private func held(_ units: ArraySlice<NativeEventUnit>) -> [NativeHeldInput] {
        var owned: [NativeHeldInput] = []
        for unit in units {
            switch unit.kind {
            case .keyDown: owned.append(.key(virtualKey: unit.virtualKey!))
            case .pointerDown: owned.append(.button(unit.button!))
            case .keyUp: owned.removeAll { $0 == .key(virtualKey: unit.virtualKey!) }
            case .pointerUp: owned.removeAll { $0 == .button(unit.button!) }
            default: break
            }
        }
        return owned
    }
    private func released(_ units: [NativeEventUnit]) -> [NativeHeldInput] {
        units.compactMap {
            switch $0.kind {
            case .keyUp: return .key(virtualKey: $0.virtualKey!)
            case .pointerUp: return .button($0.button!)
            default: XCTFail("cleanup emitted a non-release"); return nil
            }
        }
    }

    func testEveryModifierDoubleClickAndDragPrefixStopsForCancelDeadlineGuardAndControlLoss() throws {
        for plan in try plans() {
            for prefix in plan.units.indices {
                for cause in ["cancelled", "deadline", "guard_failure", "control_loss"] {
                    let directory = root(), clock = FakeNativeClock(now: 1)
                    let ledger = try FileNativeHeldInputLedger(directory: directory)
                    let emitter = NativeRecordingEventEmitter(clock: clock)
                    let token = NativeWatchdogLiveness()
                    XCTAssertTrue(token.begin(actionID: plan.actionID, generation: 1))
                    let watchdog = NativeInputWatchdog(ledger: ledger, clock: clock, physical: FakePhysicalUp(), emitter: emitter)
                    let result = watchdog.execute(plan, permit: permit(plan), cancellation: token) { unit in
                        guard unit.ordinal == prefix else { return }
                        switch cause {
                        case "cancelled": token.cancel(actionID: plan.actionID, generation: 1)
                        case "deadline": clock.nowNanoseconds = plan.deadlineNanoseconds
                        case "control_loss": token.markLost()
                        default: throw NativeEmissionFailure.stalePermit
                        }
                    }
                    XCTAssertEqual(result.emittedPrefix.map(\.ordinal), Array(0..<prefix), cause)
                    XCTAssertEqual(Array(emitter.units.prefix(prefix)), Array(plan.units.prefix(prefix)), cause)
                    let cleanup = Array(emitter.units.dropFirst(prefix))
                    XCTAssertEqual(released(cleanup), Array(held(plan.units.prefix(prefix)).reversed()), cause)
                    XCTAssertTrue(cleanup.allSatisfy { $0.ordinal == Int.max })
                    XCTAssertTrue(result.cleanupComplete, cause)
                    XCTAssertEqual(result.applicationEffect, "unknown")
                    XCTAssertNoThrow(try result.validateExecution(for: plan))
                    let reopened = try FileNativeHeldInputLedger(directory: directory).snapshot()
                    XCTAssertFalse(reopened.unresolved); XCTAssertTrue(reopened.entries.isEmpty)
                }
            }
        }
    }

    func testThrowOrMalformedAcknowledgementAfterPossibleEmissionRetainsUncertaintyAtEveryPrefix() throws {
        for plan in try plans() {
            for prefix in plan.units.indices {
                for malformed in [false, true] {
                    let directory = root(), clock = FakeNativeClock(now: 1)
                    let ledger = try FileNativeHeldInputLedger(directory: directory)
                    let emitter = LostEmissionEmitter(at: prefix, malformed: malformed)
                    let watchdog = NativeInputWatchdog(ledger: ledger, clock: clock, physical: FakePhysicalUp(), emitter: emitter)
                    let authority = permit(plan)
                    let result = watchdog.execute(plan, permit: authority, cancellation: FakeCancellationToken())
                    XCTAssertEqual(result.emittedPrefix.map(\.ordinal), Array(0..<prefix))
                    XCTAssertEqual(result.stoppedBy, "emission_acknowledgement_lost")
                    XCTAssertEqual(Array(emitter.units.prefix(prefix + 1)), Array(plan.units.prefix(prefix + 1)))
                    var expected = held(plan.units.prefix(prefix))
                    let attempted = plan.units[prefix]
                    if attempted.kind == .keyDown { expected.append(.key(virtualKey: attempted.virtualKey!)) }
                    if attempted.kind == .pointerDown { expected.append(.button(attempted.button!)) }
                    XCTAssertEqual(released(Array(emitter.units.dropFirst(prefix + 1))), Array(expected.reversed()))
                    XCTAssertTrue(result.cleanupComplete); XCTAssertEqual(result.applicationEffect, "unknown")
                    XCTAssertNoThrow(try result.validateExecution(for: plan))
                    let beforeReplay = emitter.units
                    XCTAssertEqual(watchdog.execute(plan, permit: authority, cancellation: FakeCancellationToken()).stoppedBy, "duplicate_permit")
                    XCTAssertEqual(emitter.units, beforeReplay, "uncertain emission must never replay")
                    let reopened = try FileNativeHeldInputLedger(directory: directory).snapshot()
                    XCTAssertFalse(reopened.unresolved); XCTAssertTrue(reopened.entries.isEmpty)
                }
            }
        }
    }

    func testRestartRecoveryReleasesDurableOwnedPrefixWithoutReplayingAnyGesture() throws {
        for plan in try plans() {
            for prefix in plan.units.indices {
                let directory = root()
                let owned = held(plan.units.prefix(prefix))
                let original = try FileNativeHeldInputLedger(directory: directory)
                for input in owned {
                    try original.prepare(.init(actionID: plan.actionID, workerEpoch: plan.workerEpoch, input: input,
                        pointerPosition: input == .button(.left) ? NativeDesktopPoint(x: 210, y: 20) : nil,
                        preparedAtMonotonicNS: 1))
                }
                let emitter = NativeRecordingEventEmitter()
                let restarted = NativeInputWatchdog(ledger: try FileNativeHeldInputLedger(directory: directory),
                    physical: FakePhysicalUp(), emitter: emitter)
                let result = restarted.releaseOwnedInputs()
                XCTAssertEqual(released(emitter.units), Array(owned.reversed()))
                XCTAssertTrue(emitter.units.allSatisfy { $0.ordinal == Int.max })
                XCTAssertTrue(result.cleanupComplete); XCTAssertEqual(result.applicationEffect, "unknown")
                XCTAssertNoThrow(try result.validateShutdown())
                XCTAssertTrue(restarted.releaseOwnedInputs().cleanupReceipts.isEmpty)
            }
        }
    }
}

private final class LostEmissionEmitter: NativeEventUnitEmitter, @unchecked Sendable {
    let failAt: Int
    let malformed: Bool
    private(set) var units: [NativeEventUnit] = []
    init(at: Int, malformed: Bool) { failAt = at; self.malformed = malformed }
    func emit(_ unit: NativeEventUnit) throws -> NativeEventEmissionReceipt {
        units.append(unit) // Fake post happens before the simulated response failure.
        if unit.ordinal == failAt && !malformed { throw NativeEmissionFailure.partial }
        return .init(actionID: unit.actionID, ordinal: unit.ordinal, kind: unit.kind,
            emittedAtMonotonicNS: 1, emitted: true,
            applicationEffect: unit.ordinal == failAt ? "invalid_receipt" : "unknown")
    }
}
