import Foundation
import XCTest
@testable import MacOSDriver

final class NativeDispatchTests: XCTestCase {
    private func fixture(_ faults: Set<JournalFaultPoint> = []) throws -> (Journal, NativeRecoveryIndex) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let index = NativeRecoveryIndex(directory: root.appendingPathComponent("session"))
        return (try Journal(directory: root.appendingPathComponent("journal"), faultPoints: faults, recoveryIndex: index), index)
    }
    private func intent(_ journal: Journal) throws -> NativeDispatchPermit {
        let deadline = DispatchTime.now().uptimeNanoseconds + 20_000_000_000
        let fingerprint = try journal.beginNativeAction(actionID: "action", idempotencyKey: "key", canonicalRequest: Data("request".utf8),
            leaseEpoch: "lease", workerEpoch: 1, deadlineNanoseconds: deadline)
        return .init(permitID: "permit", actionID: "action", requestFingerprint: fingerprint, leaseEpoch: "lease",
                     workerEpoch: 1, deadlineNanoseconds: deadline)
    }
    func testReducerRejectsReplayAndRollbackAfterPossibleDispatch() throws {
        var stage: NativeActionStage = .received
        for event in [NativeActionEvent.admit, .commitIntent, .ready, .markDispatchPossible] {
            stage = try NativeActionStateReducer.reduce(stage, event: event)
        }
        XCTAssertEqual(stage, .dispatchPossible)
        XCTAssertThrowsError(try NativeActionStateReducer.reduce(stage, event: .refuse))
        XCTAssertThrowsError(try NativeActionStateReducer.reduce(stage, event: .markDispatchPossible))
        XCTAssertEqual(try NativeActionStateReducer.reduce(stage, event: .workerUnknown), .uncertain)
    }
    func testPermitDeduplicationEpochExpiryCancellationAndCapacity() throws {
        let (journal, _) = try fixture(); let permit = try intent(journal)
        let consumer = NativeWorkerPermitConsumer(workerEpoch: 1, maximumPermits: 1)
        XCTAssertThrowsError(try consumer.consume(permit, nowNanoseconds: permit.deadlineNanoseconds, cancelled: false))
        XCTAssertThrowsError(try consumer.consume(permit, nowNanoseconds: 1, cancelled: true))
        XCTAssertNoThrow(try consumer.consume(permit, nowNanoseconds: 1, cancelled: false))
        XCTAssertThrowsError(try consumer.consume(permit, nowNanoseconds: 1, cancelled: false))
        XCTAssertThrowsError(try NativeWorkerPermitConsumer(workerEpoch: 2).consume(permit, nowNanoseconds: 1, cancelled: false))
        let next = NativeDispatchPermit(permitID: "other", actionID: permit.actionID, requestFingerprint: permit.requestFingerprint,
            leaseEpoch: permit.leaseEpoch, workerEpoch: 1, deadlineNanoseconds: permit.deadlineNanoseconds)
        XCTAssertThrowsError(try consumer.consume(next, nowNanoseconds: 1, cancelled: false))
    }
    func testIntentAndMarkerCutPointsPreserveDispatchBoundary() throws {
        for fault in [JournalFaultPoint.beforeNativeIntentCommit, .afterNativeIntentCommit, .beforeNativePermitCommit, .afterNativePermitCommit] {
            let (journal, index) = try fixture([fault])
            var oracle = 0
            do {
                let permit = try intent(journal)
                try journal.commitNativeDispatchPermit(permit)
                oracle += 1 // Simulated worker/app commit only reachable after durable marker returns.
            } catch {}
            XCTAssertEqual(oracle, 0)
            let status = try? journal.nativeActionStatus(idempotencyKey: "key", requestID: "status")
            XCTAssertEqual(status?.dispatchPermitCommitted ?? false, fault == .afterNativePermitCommit)
            if fault == .beforeNativeIntentCommit { XCTAssertNoThrow(try index.ensureMutationAdmission()) }
            else { XCTAssertThrowsError(try index.ensureMutationAdmission()) }
        }
    }
    func testApplicationCommitAndReportCommitCutsNeverReplay() throws {
        for fault in [JournalFaultPoint.beforeNativeReportCommit, .afterNativeReportCommit] {
            let (journal, index) = try fixture([fault]), permit = try intent(journal)
            try journal.commitNativeDispatchPermit(permit)
            let consumer = NativeWorkerPermitConsumer(workerEpoch: 1)
            try consumer.consume(permit, nowNanoseconds: DispatchTime.now().uptimeNanoseconds, cancelled: false)
            var oracle = 0; oracle += 1
            let report = NativeAXActionReport(dispatch: .dispatched, outcome: .completed, verification: .unverified,
                                              cleanup: .notRequired, emittedUnits: 1)
            XCTAssertThrowsError(try journal.recordNativeDispatchReport(actionID: "action", permit: permit, report: report))
            XCTAssertThrowsError(try consumer.consume(permit, nowNanoseconds: 1, cancelled: false))
            XCTAssertThrowsError(try intent(journal))
            XCTAssertEqual(oracle, 1)
            XCTAssertThrowsError(try index.ensureMutationAdmission()) // Failure requires explicit reconciliation.
            let status = try journal.nativeActionStatus(idempotencyKey: "key", requestID: "status")
            XCTAssertEqual(status.report != nil, fault == .afterNativeReportCommit)
        }
    }
    func testContradictoryWorkerReportCannotClearFence() throws {
        let (journal, index) = try fixture(), permit = try intent(journal)
        try journal.commitNativeDispatchPermit(permit)
        for report in [NativeAXActionReport(dispatch: .notDispatched, outcome: .refused, verification: .unavailable, cleanup: .notRequired, emittedUnits: 1),
                       .init(dispatch: .dispatched, outcome: .completed, verification: .verified, cleanup: .notRequired, emittedUnits: 0)] {
            XCTAssertThrowsError(try journal.recordNativeDispatchReport(actionID: "action", permit: permit, report: report))
        }
        XCTAssertNil(try journal.nativeActionStatus(idempotencyKey: "key", requestID: "s").report)
        XCTAssertThrowsError(try index.ensureMutationAdmission())
    }

    func testReportCannotSubstituteFingerprintOrDeadlineUnderSamePermitID() throws {
        let (journal, _) = try fixture(), permit = try intent(journal)
        try journal.commitNativeDispatchPermit(permit)
        let forged = NativeDispatchPermit(permitID: permit.permitID, actionID: permit.actionID,
            requestFingerprint: String(repeating: "0", count: 64), leaseEpoch: permit.leaseEpoch,
            workerEpoch: permit.workerEpoch, deadlineNanoseconds: permit.deadlineNanoseconds)
        XCTAssertThrowsError(try journal.recordNativeDispatchReport(actionID: "action", permit: forged,
            report: .init(dispatch: .notDispatched, outcome: .refused, verification: .unavailable, cleanup: .notRequired, emittedUnits: 0)))
        XCTAssertNil(try journal.nativeActionStatus(idempotencyKey: "key", requestID: "s").report)
    }

    func testIdenticalLateReportsAreIdempotentAndConflictsRetainFirst() throws {
        let (journal, _) = try fixture(), permit = try intent(journal)
        try journal.commitNativeDispatchPermit(permit)
        let report = NativeAXActionReport(dispatch: .unknown, outcome: .unknown, verification: .unknown, cleanup: .unknown, emittedUnits: 0)
        try journal.recordNativeDispatchReport(actionID: "action", permit: permit, report: report)
        XCTAssertNoThrow(try journal.recordNativeDispatchReport(actionID: "action", permit: permit, report: report))
        XCTAssertThrowsError(try journal.recordNativeDispatchReport(actionID: "action", permit: permit,
            report: .init(dispatch: .dispatched, outcome: .completed, verification: .verified, cleanup: .complete, emittedUnits: 1)))
        XCTAssertEqual(try journal.nativeActionStatus(idempotencyKey: "key", requestID: "status").report, report)
    }

    func testUncertainEmissionOrShutdownRetainsFenceAndKnownFactsAcrossJournalRestart() throws {
        for report in [NativeAXActionReport(dispatch: .unknown, outcome: .unknown, verification: .unverified,
                            cleanup: .complete, emittedUnits: 0),
                       .init(dispatch: .dispatched, outcome: .unknown, verification: .unknown, cleanup: .unknown, emittedUnits: 1),
                       .init(dispatch: .notDispatched, outcome: .unknown, verification: .unknown, cleanup: .unknown, emittedUnits: 0)] {
            let (journal,index) = try fixture(), permit = try intent(journal)
            try journal.commitNativeDispatchPermit(permit)
            try journal.recordNativeDispatchReport(actionID: "action", permit: permit, report: report)
            let reopened = try Journal(directory: journal.directory, recoveryIndex: index)
            let status = try reopened.nativeActionStatus(idempotencyKey: "key", requestID: "status")
            XCTAssertEqual(status.report, report)
            XCTAssertThrowsError(try index.ensureMutationAdmission())
            XCTAssertThrowsError(try intent(reopened), "neither uncertain emission nor unknown cleanup permits replay")
            XCTAssertNoThrow(try reopened.recordNativeDispatchReport(actionID: "action", permit: permit, report: report))
            XCTAssertThrowsError(try reopened.recordNativeDispatchReport(actionID: "action", permit: permit,
                report: .init(dispatch: .notDispatched, outcome: .refused, verification: .unavailable, cleanup: .notRequired, emittedUnits: 0)))
            XCTAssertEqual(try reopened.nativeActionStatus(idempotencyKey: "key", requestID: "after-conflict").report, report)
            XCTAssertThrowsError(try index.ensureMutationAdmission())
        }
    }
}
