import Foundation
import XCTest
@testable import MacOSDriver

private struct NoPhysicalInput: NativePhysicalInputState {
    func isKeyDown(_ virtualKey: UInt16) -> Bool? { false }
    func isButtonDown(_ button: NativeEventButton) -> Bool? { false }
}
private struct UnconfirmedReleaseEmitter: NativeEventUnitEmitter {
    func emit(_ unit: NativeEventUnit) throws -> NativeEventEmissionReceipt {
        NativeEventEmissionReceipt(actionID: unit.actionID, ordinal: unit.ordinal, kind: unit.kind,
            emittedAtMonotonicNS: 1, emitted: unit.kind != .keyUp, applicationEffect: "unknown")
    }
}

final class NativeHeldInputSafetyTests: XCTestCase {
    private func directory() throws -> URL {
        let value = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: value, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: value) }
        return value
    }
    private func plan() throws -> (NativeEventSequence, NativeDispatchPermit) {
        let deadline = DispatchTime.now().uptimeNanoseconds + 5_000_000_000
        let sequence = try NativeEventSequence(actionID: "action", workerEpoch: 1, deadlineNanoseconds: deadline,
            units: [.init(actionID: "action", ordinal: 0, kind: .keyDown, point: nil, button: nil, virtualKey: 36,
                          modifierFlags: 0, wheelDelta: nil, plan: .possiblePress),
                    .init(actionID: "action", ordinal: 1, kind: .keyUp, point: nil, button: nil, virtualKey: 36,
                          modifierFlags: 0, wheelDelta: nil, plan: .possiblePress)])
        return (sequence, NativeDispatchPermit(permitID: "permit", actionID: "action",
            requestFingerprint: String(repeating: "a", count: 64), leaseEpoch: "lease", workerEpoch: 1, deadlineNanoseconds: deadline))
    }
    func testWorkerGuardFailureAfterDownReleasesOwnedInputAndStopsSuffix() throws {
        let ledger = try FileNativeHeldInputLedger(directory: directory())
        let emitter = NativeRecordingEventEmitter()
        let watchdog = NativeInputWatchdog(ledger: ledger, physical: NoPhysicalInput(), emitter: emitter)
        let (sequence, permit) = try plan()
        let result = watchdog.execute(sequence, permit: permit, cancellation: FakeCancellationToken()) { unit in
            if unit.ordinal == 1 { throw NativeEmissionFailure.stalePermit }
        }
        XCTAssertEqual(result.emittedPrefix.count, 1)
        XCTAssertEqual(result.cleanupReceipts.count, 1)
        XCTAssertTrue(result.cleanupComplete)
        XCTAssertEqual(emitter.units.map(\.kind), [.keyDown, .keyUp])
        XCTAssertEqual(emitter.units.last?.ordinal, Int.max, "release belongs to cleanup, not the cancelled suffix")
        XCTAssertTrue(try ledger.snapshot().entries.isEmpty)
    }
    func testUnconfirmedReleaseCannotClearOwnership() throws {
        let ledger = try FileNativeHeldInputLedger(directory: directory())
        let watchdog = NativeInputWatchdog(ledger: ledger, physical: NoPhysicalInput(), emitter: UnconfirmedReleaseEmitter())
        let (sequence, permit) = try plan()
        let result = watchdog.execute(sequence, permit: permit, cancellation: FakeCancellationToken())
        XCTAssertFalse(result.cleanupComplete)
        XCTAssertEqual(result.unresolvedOwnershipCount, 1)
        XCTAssertTrue(try ledger.snapshot().unresolved)
    }
    func testOneUsePermitCannotReplayInput() throws {
        let ledger = try FileNativeHeldInputLedger(directory: directory())
        let emitter = NativeRecordingEventEmitter()
        let watchdog = NativeInputWatchdog(ledger: ledger, physical: NoPhysicalInput(), emitter: emitter)
        let (sequence, permit) = try plan()
        XCTAssertNil(watchdog.execute(sequence, permit: permit, cancellation: FakeCancellationToken()).stoppedBy)
        let duplicate = watchdog.execute(sequence, permit: permit, cancellation: FakeCancellationToken())
        XCTAssertEqual(duplicate.stoppedBy, "duplicate_permit")
        XCTAssertEqual(emitter.units.count, 2)
    }
    func testRestartReadsDurableOwnershipAndRequiresRecoveryBeforeNewInput() throws {
        let root = try directory()
        let ledger = try FileNativeHeldInputLedger(directory: root)
        try ledger.prepare(.init(actionID: "old", workerEpoch: 1, input: .key(virtualKey: 36), pointerPosition: nil, preparedAtMonotonicNS: 1))
        let reopened = try FileNativeHeldInputLedger(directory: root)
        let emitter = NativeRecordingEventEmitter()
        let watchdog = NativeInputWatchdog(ledger: reopened, physical: NoPhysicalInput(), emitter: emitter)
        let (sequence, permit) = try plan()
        XCTAssertEqual(watchdog.execute(sequence, permit: permit, cancellation: FakeCancellationToken()).stoppedBy, "owned_input_recovery_required")
        XCTAssertTrue(emitter.units.isEmpty)
        XCTAssertTrue(watchdog.releaseOwnedInputs().cleanupComplete)
        XCTAssertEqual(emitter.units.map(\.kind), [.keyUp])
        XCTAssertFalse(try FileNativeHeldInputLedger(directory: root).snapshot().unresolved)
    }
}

private final class FailingReleaseLedger: NativeHeldInputLedger {
    var entries: [NativeHeldInputRecord] = []
    func snapshot() throws -> NativeHeldInputLedgerSnapshot { .init(version: 1, generation: 1, unresolved: !entries.isEmpty, entries: entries) }
    func prepare(_ record: NativeHeldInputRecord) throws { entries.append(record) }
    func confirmReleased(actionID: String, workerEpoch: UInt64, input: NativeHeldInput) throws { throw NativeHeldInputLedgerError.persistence }
    func markUnresolved() throws {}
    func markResolved() throws { if !entries.isEmpty { throw NativeHeldInputLedgerError.persistence } }
}

extension NativeHeldInputSafetyTests {
    func testBrokenReleasePersistenceStillAttemptsEveryKnownOwnedUp() throws {
        let ledger = FailingReleaseLedger()
        let emitter = NativeRecordingEventEmitter()
        let watchdog = NativeInputWatchdog(ledger: ledger, physical: NoPhysicalInput(), emitter: emitter)
        let deadline = DispatchTime.now().uptimeNanoseconds + 5_000_000_000
        let kinds: [NativeEventKind] = [.keyDown, .keyDown, .keyUp, .keyUp]
        let keys: [UInt16] = [55, 56, 56, 55]
        let units = kinds.enumerated().map { ordinal, kind in
            NativeEventUnit(actionID: "action", ordinal: ordinal, kind: kind, point: nil, button: nil,
                virtualKey: keys[ordinal], modifierFlags: 0, wheelDelta: nil, plan: .possiblePress)
        }
        let sequence = try NativeEventSequence(actionID: "action", workerEpoch: 1, deadlineNanoseconds: deadline, units: units)
        let permit = NativeDispatchPermit(permitID: "permit", actionID: "action", requestFingerprint: String(repeating: "a", count: 64),
            leaseEpoch: "lease", workerEpoch: 1, deadlineNanoseconds: deadline)
        let result = watchdog.execute(sequence, permit: permit, cancellation: FakeCancellationToken()) { unit in
            if unit.ordinal == 2 { throw NativeEmissionFailure.stalePermit }
        }
        XCTAssertEqual(result.emittedPrefix.count, 2)
        XCTAssertEqual(result.cleanupReceipts.count, 2)
        XCTAssertEqual(emitter.units.suffix(2).map(\.virtualKey), [56, 55])
        XCTAssertFalse(result.cleanupComplete)
        XCTAssertEqual(result.unresolvedOwnershipCount, 2)
    }
}
