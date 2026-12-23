import Foundation
import XCTest
@testable import MacOSDriver

final class NativeEventSequenceTests: XCTestCase {
    func testAllocationFailurePrefixTimeoutAndWrongEpoch() throws {
        let f = try NativeInputPlanFixture(), plan = try f.prepare(f.action("key", ["key": "return"])).sequence
        let emitter = NativeRecordingEventEmitter()
        let wrong = NativeDispatchPermit(permitID: "p", actionID: "action", requestFingerprint: String(repeating: "a", count: 64),
            leaseEpoch: "lease", workerEpoch: 2, deadlineNanoseconds: plan.deadlineNanoseconds)
        XCTAssertTrue(NativeEventSequenceExecutor().execute(plan, permit: wrong, emitter: emitter, cancellation: FakeCancellationToken()).emittedPrefix.isEmpty)
        let result = NativeEventSequenceExecutor().execute(plan, permit: f.permit, emitter: AllocationFailure(), cancellation: FakeCancellationToken())
        XCTAssertEqual(result.stoppedBy, "emitter_failure"); XCTAssertTrue(result.emittedPrefix.isEmpty)
        XCTAssertEqual(result.applicationEffect, "unknown")
    }
    func testNoSuffixAfterCancellationAndPermitCannotReplay() throws {
        let f = try NativeInputPlanFixture(), plan = try f.prepare(f.action("key", ["key": "return"])).sequence
        let token = FakeCancellationToken(), emitter = CancellingEmitter(token)
        let executor = NativeEventSequenceExecutor()
        let result = executor.execute(plan, permit: f.permit, emitter: emitter, cancellation: token)
        XCTAssertEqual(result.emittedPrefix.count, 1); XCTAssertEqual(result.stoppedBy, "cancelled")
        token.isCancelled = false
        XCTAssertEqual(executor.execute(plan, permit: f.permit, emitter: emitter, cancellation: token).stoppedBy, "invalid_or_consumed_permit")
    }
}
private struct AllocationFailure: NativeEventUnitEmitter {
    func emit(_ unit: NativeEventUnit) throws -> NativeEventEmissionReceipt { throw NativeEmissionFailure.emitterUnavailable }
}
private final class CancellingEmitter: NativeEventUnitEmitter, @unchecked Sendable {
    let token: FakeCancellationToken
    init(_ token: FakeCancellationToken) { self.token = token }
    func emit(_ unit: NativeEventUnit) throws -> NativeEventEmissionReceipt {
        token.isCancelled = true
        return .init(actionID: unit.actionID, ordinal: unit.ordinal, kind: unit.kind, emittedAtMonotonicNS: 1, emitted: true, applicationEffect: "unknown")
    }
}
