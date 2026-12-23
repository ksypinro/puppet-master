import Foundation
import XCTest
@testable import MacOSDriver

final class NativeHeldInputTests: XCTestCase {
    private func ledger() throws -> FileNativeHeldInputLedger {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return try FileNativeHeldInputLedger(directory: root)
    }
    func testCancelAfterEveryModifierAndMainKeyDownReleasesOnlyOwnedPrefix() throws {
        let f = try NativeInputPlanFixture()
        let plan = try f.prepare(f.action("hotkey", ["key": "return", "modifiers": ["command", "shift", "option", "control"]])).sequence
        for stop in 1...5 {
            let ledger = try ledger(), emitter = NativeRecordingEventEmitter(), token = FakeCancellationToken()
            let watchdog = NativeInputWatchdog(ledger: ledger, physical: FakePhysicalUp(), emitter: emitter)
            let result = watchdog.execute(plan, permit: f.permit, cancellation: token) { unit in
                if unit.ordinal == stop { token.isCancelled = true }
            }
            XCTAssertEqual(result.emittedPrefix.count, stop)
            XCTAssertEqual(result.cleanupReceipts.count, stop)
            XCTAssertTrue(result.cleanupComplete)
            XCTAssertTrue(try ledger.snapshot().entries.isEmpty)
            XCTAssertEqual(emitter.units.dropFirst(stop).map(\.kind), Array(repeating: .keyUp, count: stop))
        }
    }
    func testTargetWorkerAndSupervisorLossAfterPointerDownStopAndRelease() throws {
        for failure in ["target_exit", "worker_lost", "parent_channel_lost"] {
            let f = try NativeInputPlanFixture()
            let plan = try f.prepare(f.action("click", ["geometry": f.geometry, "button": "left", "click_count": 2])).sequence
            let ledger = try ledger(), emitter = NativeRecordingEventEmitter()
            let watchdog = NativeInputWatchdog(ledger: ledger, physical: FakePhysicalUp(), emitter: emitter)
            let result = watchdog.execute(plan, permit: f.permit, cancellation: FakeCancellationToken()) { unit in
                if unit.ordinal == 2 { throw NSError(domain: failure, code: 1) }
            }
            XCTAssertEqual(result.emittedPrefix.count, 2)
            XCTAssertEqual(result.cleanupReceipts.map(\.kind), [.pointerUp])
            XCTAssertTrue(result.cleanupComplete); XCTAssertEqual(result.applicationEffect, "unknown")
        }
    }
    func testForeignOrUnknownPhysicalInputNeverAcquiresOwnership() throws {
        for unknown in [false, true] {
            let f = try NativeInputPlanFixture(), ledger = try ledger(), emitter = NativeRecordingEventEmitter()
            let plan = try f.prepare(f.action("key", ["key": "return"])).sequence
            let watchdog = NativeInputWatchdog(ledger: ledger, physical: ForeignPhysical(unknown: unknown), emitter: emitter)
            XCTAssertTrue(watchdog.execute(plan, permit: f.permit, cancellation: FakeCancellationToken()).emittedPrefix.isEmpty)
            XCTAssertTrue(emitter.units.isEmpty); XCTAssertTrue(try ledger.snapshot().entries.isEmpty)
        }
    }
}
private struct ForeignPhysical: NativePhysicalInputState {
    let unknown: Bool
    func isKeyDown(_ key: UInt16) -> Bool? { unknown ? nil : true }
    func isButtonDown(_ button: NativeEventButton) -> Bool? { false }
}
