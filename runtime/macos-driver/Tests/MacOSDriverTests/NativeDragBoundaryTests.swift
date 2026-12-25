import Foundation
import XCTest
@testable import MacOSDriver

final class NativeDragBoundaryTests: XCTestCase {
    private func nested() throws -> (NativeInputPlanFixture, NativeActionPayload) {
        let shim = SemanticActionShim(); shim.nested = true; shim.targetX = 20
        let f = try NativeInputPlanFixture(shim)
        let parent = try XCTUnwrap(f.rig.registry.parentToken(for: f.rig.ref.elementToken))
        let destination = try f.rig.registry.reference(for: parent, authority: f.rig.authority)
        func endpoint(_ ref: NativeTargetRef, _ x: Int) throws -> [String: Any] {
            ["ref": try JSONSerialization.jsonObject(with: JSONEncoder().encode(ref)),
             "geometry": ["coordinate_space": "desktop_points_top_left", "geometry_generation": 1, "x": x, "y": 20]]
        }
        return (f, try f.action("drag", ["source": endpoint(f.rig.ref, 30), "destination": endpoint(destination, 60)]))
    }
    func testPlannerRejectsMismatchedActionSourceAndCrossWindowDestination() throws {
        let (f, action) = try nested()
        let now = DispatchTime.now().uptimeNanoseconds
        let destination = try XCTUnwrap(action.destination?.ref)
        let other = NativeTargetRef(producerID: destination.producerID, sessionEpoch: destination.sessionEpoch,
            workerEpoch: destination.workerEpoch, processGeneration: destination.processGeneration,
            windowToken: "another-window", elementToken: destination.elementToken, snapshotGeneration: 1,
            subtreeGeneration: 0, expiresAtMonotonicNS: destination.expiresAtMonotonicNS)
        for mismatchSource in [true, false] {
            let source = mismatchSource ? destination : f.rig.ref
            let end = mismatchSource ? destination : other
            let encodedSource = try JSONSerialization.jsonObject(with: JSONEncoder().encode(source))
            let encodedEnd = try JSONSerialization.jsonObject(with: JSONEncoder().encode(end))
            let changed = try f.action("drag", ["source": ["ref": encodedSource, "geometry": f.geometry],
                "destination": ["ref": encodedEnd, "geometry": f.geometry]])
            let preparation = NativeDragPreparation(source: source, destination: end,
                sourcePoint: NativeDesktopPoint(x: 30, y: 20)!, destinationPoint: NativeDesktopPoint(x: 60, y: 20)!,
                processGeneration: "process", geometryGeneration: 1, preparedAtMonotonicNS: now,
                frontmost: true, sourceEnabled: true, sourceHitValidated: true, destinationHitValidated: true)
            XCTAssertThrowsError(try NativeDragPlanner.plan(action: changed, preparation: preparation,
                permit: f.permit, lease: FakeInputLease(), nowNanoseconds: now))
        }
    }
    func testDurationAndPathBounds() throws {
        let (f, action) = try nested(); let now = DispatchTime.now().uptimeNanoseconds
        let preparation = NativeDragPreparation(source: f.rig.ref, destination: action.destination!.ref!,
            sourcePoint: NativeDesktopPoint(x: 30, y: 20)!, destinationPoint: NativeDesktopPoint(x: 60, y: 20)!,
            processGeneration: "process", geometryGeneration: 1, preparedAtMonotonicNS: now,
            frontmost: true, sourceEnabled: true, sourceHitValidated: true, destinationHitValidated: true)
        for duration in [0, 2001] {
            XCTAssertThrowsError(try NativeDragPlanner.plan(action: action, preparation: preparation,
                permit: f.permit, lease: FakeInputLease(), nowNanoseconds: now, durationMS: duration))
        }
        for duration in [1, 2000] {
            let plan = try NativeDragPlanner.plan(action: action, preparation: preparation,
                permit: f.permit, lease: FakeInputLease(), nowNanoseconds: now, durationMS: duration)
            XCTAssertLessThanOrEqual(plan.sequence.units.count, 19)
            XCTAssertEqual(plan.sequence.units.last?.point, preparation.destinationPoint)
        }
    }
    func testDefaultPlanMatchesSixUnitQualificationContract() throws {
        let (f, action) = try nested(); let plan = try f.prepare(action).sequence
        XCTAssertEqual(plan.units.map(\.kind), [.pointerMove, .pointerDown, .pointerDrag, .pointerDrag, .pointerDrag, .pointerUp])
        XCTAssertEqual(plan.units.compactMap { $0.point?.x }, [30, 30, 40, 50, 60, 60])
        XCTAssertEqual(plan.interUnitDelayNanoseconds, 60_000_000)
        XCTAssertTrue(plan.units.filter { $0.kind != .pointerMove }.allSatisfy { $0.button == .left })
    }
    func testDisabledOrUnknownDestinationRefusesBeforeInput() throws {
        for enabled: Bool? in [false, nil] {
            let (f, action) = try nested(); f.rig.shim.containerEnabled = enabled
            XCTAssertThrowsError(try f.prepare(action))
            XCTAssertTrue(f.rig.shim.enabled == true)
        }
    }
    func testDestinationEnablementAndGeometryAreRecheckedAtEveryPrefix() throws {
        for prefix in 0..<6 {
            for geometry in [false, true] {
                let (f, action) = try nested(); let plan = try f.prepare(action)
                for ordinal in 0..<prefix {
                    XCTAssertTrue(f.rig.service.validateInputUnit(.init(validationToken: plan.validationToken, ordinal: ordinal), cancellation: FakeCancellationToken()))
                }
                if geometry { f.rig.shim.containerX = 10 } else { f.rig.shim.containerEnabled = false }
                XCTAssertFalse(f.rig.service.validateInputUnit(.init(validationToken: plan.validationToken, ordinal: prefix), cancellation: FakeCancellationToken()))
            }
        }
    }
    func testOccludedOrMovedSourceCannotStart() throws {
        for occluded in [true, false] {
            let (f, action) = try nested(); let plan = try f.prepare(action)
            if occluded { f.rig.shim.hitOverride = f.rig.shim.other } else { f.rig.shim.targetX = 50 }
            XCTAssertFalse(f.rig.service.validateInputUnit(.init(validationToken: plan.validationToken, ordinal: 0), cancellation: FakeCancellationToken()))
        }
    }
    func testTargetLossAfterDownDoesNotAuthorizeAnotherUnit() throws {
        let (f, action) = try nested(); let plan = try f.prepare(action)
        for ordinal in 0..<2 {
            XCTAssertTrue(f.rig.service.validateInputUnit(.init(validationToken: plan.validationToken, ordinal: ordinal), cancellation: FakeCancellationToken()))
        }
        _ = f.rig.registry.invalidate(windowToken: f.window.elementToken)
        XCTAssertFalse(f.rig.service.validateInputUnit(.init(validationToken: plan.validationToken, ordinal: 2), cancellation: FakeCancellationToken()))
    }
    func testAllPrefixesReleaseOnlyOwnedInputAndNeverReplay() throws {
        for prefix in 0...6 {
            let (f, action) = try nested(); let original = try f.prepare(action).sequence
            let plan = try NativeEventSequence(actionID: original.actionID, workerEpoch: original.workerEpoch,
                deadlineNanoseconds: 1_000, units: original.units)
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let ledger = try FileNativeHeldInputLedger(directory: root)
            let clock = FakeNativeClock(now: 1); let emitter = NativeRecordingEventEmitter(clock: clock)
            let token = FakeCancellationToken()
            let watchdog = NativeInputWatchdog(ledger: ledger, clock: clock, physical: FakePhysicalUp(), emitter: emitter)
            let permit = NativeDispatchPermit(permitID: UUID().uuidString, actionID: plan.actionID,
                requestFingerprint: String(repeating: "a", count: 64), leaseEpoch: "lease", workerEpoch: plan.workerEpoch,
                deadlineNanoseconds: plan.deadlineNanoseconds)
            let result = watchdog.execute(plan, permit: permit, cancellation: token) { unit in
                if unit.ordinal == prefix { token.isCancelled = true }
            }
            XCTAssertEqual(result.emittedPrefix.count, prefix)
            XCTAssertEqual(result.cleanupReceipts.count, (2...5).contains(prefix) ? 1 : 0)
            XCTAssertTrue(result.cleanupComplete); XCTAssertEqual(result.applicationEffect, "unknown")
            XCTAssertEqual(result.stoppedBy, prefix == 6 ? nil : "cancelled")
            let delivered = emitter.units
            XCTAssertEqual(watchdog.execute(plan, permit: permit, cancellation: FakeCancellationToken()).stoppedBy, "duplicate_permit")
            XCTAssertEqual(emitter.units, delivered)
            XCTAssertTrue(try ledger.snapshot().entries.isEmpty)
        }
    }
}
