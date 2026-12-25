import Foundation
import SQLite3
import XCTest
@testable import MacOSDriver

final class NativeClosedTargetRecoveryTests: XCTestCase {
    private func setup(report: NativeAXActionReport = .init(dispatch: .dispatched, outcome: .unknown, verification: .unknown,
        cleanup: .notRequired, emittedUnits: 1)) throws -> (Journal, NativeRecoveryIndex, MutationLease) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let index = NativeRecoveryIndex(directory: root.appendingPathComponent("index"))
        let journal = try Journal(directory: root.appendingPathComponent("journal"), recoveryIndex: index)
        let deadline = DispatchTime.now().uptimeNanoseconds + 100_000_000
        let fingerprint = try journal.beginNativeAction(actionID: "action", idempotencyKey: "key", canonicalRequest: Data("request".utf8),
            leaseEpoch: "lease", workerEpoch: 1, deadlineNanoseconds: deadline)
        let ref = NativeTargetRef(producerID: "producer", sessionEpoch: "session", workerEpoch: "1", processGeneration: "123:456",
            windowToken: "window", elementToken: "target", snapshotGeneration: 1, subtreeGeneration: 0, expiresAtMonotonicNS: deadline)
        try journal.bindNativeActionTarget(actionID: "action", ref: ref)
        let permit = NativeDispatchPermit(permitID: "permit", actionID: "action", requestFingerprint: fingerprint,
            leaseEpoch: "lease", workerEpoch: 1, deadlineNanoseconds: deadline)
        try journal.commitNativeDispatchPermit(permit)
        try journal.recordNativeDispatchReport(actionID: "action", permit: permit, report: report)
        let lease = try MutationLease(directory: root.appendingPathComponent("lease"))
        Thread.sleep(forTimeInterval: 0.11)
        return (journal, index, lease)
    }

    func testAcknowledgedClosedTargetDispositionPreservesUnknownAndIsIdempotent() throws {
        let (journal,index,lease) = try setup()
        let before = try journal.nativeActionStatus(idempotencyKey: "key", requestID: "same")
        let candidate = try journal.closedTargetRecoveryCandidate(actionID: "action")
        XCTAssertThrowsError(try index.ensureMutationAdmission())
        let result = try journal.abandonClosedTarget(actionID: "action", expectedReceiptSHA256: candidate.receiptSHA256,
            acknowledgeUnknown: true, lease: lease, processExited: { $0 == "123:456" })
        XCTAssertEqual(result.acceptance, "unknown"); XCTAssertFalse(result.replayPermitted)
        XCTAssertEqual(result.disposition, "operator_abandoned_unknown")
        XCTAssertNoThrow(try index.ensureMutationAdmission())
        let after = try journal.nativeActionStatus(idempotencyKey: "key", requestID: "same")
        XCTAssertEqual(try JSONEncoder.sorted.encode(before), try JSONEncoder.sorted.encode(after))
        let again = try journal.abandonClosedTarget(actionID: "action", expectedReceiptSHA256: candidate.receiptSHA256,
            acknowledgeUnknown: true, lease: lease, processExited: { _ in true })
        XCTAssertEqual(try JSONEncoder.sorted.encode(result), try JSONEncoder.sorted.encode(again))
        XCTAssertThrowsError(try journal.beginNativeAction(actionID: "retry", idempotencyKey: "key", canonicalRequest: Data("request".utf8),
            leaseEpoch: "another-lease", workerEpoch: 2, deadlineNanoseconds: DispatchTime.now().uptimeNanoseconds + 1_000_000_000))
        XCTAssertEqual(try journal.closedTargetDisposition(actionID: "action")?.receiptSHA256, candidate.receiptSHA256)
    }

    func testAuditCommitFailureAndIndexReleaseInterruptionRemainFencedUntilExactRetry() throws {
        for cut in [JournalFaultPoint.beforeNativeDispositionCommit, .afterNativeDispositionCommit] {
            let (journal,index,lease) = try setup()
            let candidate = try journal.closedTargetRecoveryCandidate(actionID: "action")
            let interrupted = try Journal(directory: journal.directory, faultPoints: [cut], recoveryIndex: index)
            XCTAssertThrowsError(try interrupted.abandonClosedTarget(actionID: "action", expectedReceiptSHA256: candidate.receiptSHA256,
                acknowledgeUnknown: true, lease: lease, processExited: { _ in true }))
            XCTAssertThrowsError(try index.ensureMutationAdmission())
            XCTAssertEqual(try journal.closedTargetDisposition(actionID: "action") != nil, cut == .afterNativeDispositionCommit)
            _ = try journal.abandonClosedTarget(actionID: "action", expectedReceiptSHA256: candidate.receiptSHA256,
                acknowledgeUnknown: true, lease: lease, processExited: { _ in true })
            XCTAssertNoThrow(try index.ensureMutationAdmission())
        }
    }

    func testPendingProfileOrClipboardStateKeepsFence() throws {
        for sql in ["INSERT INTO native_profiles VALUES ('token','submitted_unknown','{}')",
                    "INSERT INTO native_clipboard_events(action_id,ownership_id,stage,metadata_json,created_at) VALUES ('action','owner','unresolved','{}','now')"] {
            let (journal,index,lease) = try setup()
            // Synthetic journal only: seed pending recovery without touching UI.
            var db: OpaquePointer?
            XCTAssertEqual(sqlite3_open(journal.directory.appendingPathComponent("journal.sqlite").path, &db), SQLITE_OK)
            XCTAssertEqual(sqlite3_exec(db,sql,nil,nil,nil),SQLITE_OK); sqlite3_close(db)
            let candidate = try journal.closedTargetRecoveryCandidate(actionID: "action")
            XCTAssertThrowsError(try journal.abandonClosedTarget(actionID: "action", expectedReceiptSHA256: candidate.receiptSHA256,
                acknowledgeUnknown: true, lease: lease, processExited: { _ in true }))
            XCTAssertThrowsError(try index.ensureMutationAdmission())
        }
    }

    func testMissingAcknowledgementWrongReceiptAndLiveTargetKeepFence() throws {
        let (journal,index,lease) = try setup()
        let candidate = try journal.closedTargetRecoveryCandidate(actionID: "action")
        for (ack,digest,exited) in [(false,candidate.receiptSHA256,true), (true,String(repeating:"0",count:64),true), (true,candidate.receiptSHA256,false)] {
            XCTAssertThrowsError(try journal.abandonClosedTarget(actionID: "action", expectedReceiptSHA256: digest,
                acknowledgeUnknown: ack, lease: lease, processExited: { _ in exited }))
            XCTAssertThrowsError(try index.ensureMutationAdmission())
        }
    }

    func testUnknownDispatchOrCleanupNeverEligible() throws {
        for report in [NativeAXActionReport(dispatch: .unknown, outcome: .unknown, verification: .unknown, cleanup: .unknown, emittedUnits: 0),
                       .init(dispatch: .dispatched, outcome: .unknown, verification: .unknown, cleanup: .pending, emittedUnits: 1),
                       .init(dispatch: .dispatched, outcome: .unknown, verification: .unknown, cleanup: .complete, emittedUnits: 2)] {
            let (journal,index,_) = try setup(report: report)
            XCTAssertThrowsError(try journal.closedTargetRecoveryCandidate(actionID: "action"))
            XCTAssertThrowsError(try index.ensureMutationAdmission())
        }
    }

    func testCleanedInputPrefixRequiresExactAcknowledgementAndPreservesUnknownHistory() throws {
        let report = NativeAXActionReport(dispatch: .dispatched, outcome: .unknown, verification: .unverified,
            cleanup: .complete, emittedUnits: 2)
        let (journal,index,lease) = try setup(report: report)
        let before = try journal.nativeActionStatus(idempotencyKey: "key", requestID: "same")
        let candidate = try journal.closedTargetRecoveryCandidate(actionID: "action")
        for (ack,digest,exited) in [(false,candidate.receiptSHA256,true), (true,String(repeating:"0",count:64),true),
                                   (true,candidate.receiptSHA256,false)] {
            XCTAssertThrowsError(try journal.abandonClosedTarget(actionID: "action", expectedReceiptSHA256: digest,
                acknowledgeUnknown: ack, lease: lease, processExited: { _ in exited }))
            XCTAssertThrowsError(try index.ensureMutationAdmission())
        }
        let result = try journal.abandonClosedTarget(actionID: "action", expectedReceiptSHA256: candidate.receiptSHA256,
            acknowledgeUnknown: true, lease: lease, processExited: { _ in true })
        XCTAssertEqual(result.acceptance, "unknown"); XCTAssertFalse(result.replayPermitted)
        XCTAssertNoThrow(try index.ensureMutationAdmission())
        let after = try journal.nativeActionStatus(idempotencyKey: "key", requestID: "same")
        XCTAssertEqual(try JSONEncoder.sorted.encode(before), try JSONEncoder.sorted.encode(after))
        XCTAssertThrowsError(try journal.beginNativeAction(actionID: "retry", idempotencyKey: "key", canonicalRequest: Data("request".utf8),
            leaseEpoch: "new", workerEpoch: 2, deadlineNanoseconds: DispatchTime.now().uptimeNanoseconds + 1_000_000_000))
    }

    func testInputPrefixRefusesIncompleteCleanupZeroPrefixAndNonterminalOutcome() throws {
        for cleanup in [NativeCleanup.notRequired, .pending, .unresolved, .failed, .unknown] {
            let (journal,index,_) = try setup(report: .init(dispatch: .dispatched, outcome: .unknown,
                verification: .unverified, cleanup: cleanup, emittedUnits: 2))
            XCTAssertThrowsError(try journal.closedTargetRecoveryCandidate(actionID: "action"))
            XCTAssertThrowsError(try index.ensureMutationAdmission())
        }
        for report in [NativeAXActionReport(dispatch: .dispatched, outcome: .unknown, verification: .unverified, cleanup: .complete, emittedUnits: 0),
                       .init(dispatch: .unknown, outcome: .unknown, verification: .unverified, cleanup: .complete, emittedUnits: 2),
                       .init(dispatch: .dispatched, outcome: .completed, verification: .unverified, cleanup: .complete, emittedUnits: 2)] {
            XCTAssertThrowsError(try NativeClosedTargetRecovery.requireEligible(report: report, stage: "uncertain", deadline: 1, now: 2))
        }
        let report = NativeAXActionReport(dispatch: .dispatched, outcome: .unknown, verification: .unverified, cleanup: .complete, emittedUnits: 2)
        XCTAssertThrowsError(try NativeClosedTargetRecovery.requireEligible(report: report, stage: "permitted", deadline: 1, now: 2))
        XCTAssertThrowsError(try NativeClosedTargetRecovery.requireEligible(report: report, stage: "uncertain", deadline: 2, now: 2))
    }

    func testCleanedInputStillRequiresTerminalClipboardOwnership() throws {
        for stage in ["prepared", "written", "unresolved", "restore_failed", "malformed", "restored", "ownership_changed", "abandoned_before_write"] {
            let (journal,index,lease) = try setup(report: .init(dispatch: .dispatched, outcome: .unknown,
                verification: .unverified, cleanup: .complete, emittedUnits: 2))
            // Synthetic journal only: test disposition's latest-stage boundary.
            var db: OpaquePointer?
            XCTAssertEqual(sqlite3_open(journal.directory.appendingPathComponent("journal.sqlite").path, &db), SQLITE_OK)
            let sql = "INSERT INTO native_clipboard_events(action_id,ownership_id,stage,metadata_json,created_at) VALUES ('action','owner','\(stage)','{}','now')"
            XCTAssertEqual(sqlite3_exec(db,sql,nil,nil,nil),SQLITE_OK); sqlite3_close(db)
            let candidate = try journal.closedTargetRecoveryCandidate(actionID: "action")
            if ["restored", "ownership_changed", "abandoned_before_write"].contains(stage) {
                XCTAssertNoThrow(try journal.abandonClosedTarget(actionID: "action", expectedReceiptSHA256: candidate.receiptSHA256,
                    acknowledgeUnknown: true, lease: lease, processExited: { _ in true }))
                XCTAssertNoThrow(try index.ensureMutationAdmission())
            } else {
                XCTAssertThrowsError(try journal.abandonClosedTarget(actionID: "action", expectedReceiptSHA256: candidate.receiptSHA256,
                    acknowledgeUnknown: true, lease: lease, processExited: { _ in true }))
                XCTAssertThrowsError(try index.ensureMutationAdmission())
            }
        }
    }

    func testUnexpiredPermitAndMalformedOrLiveProcessAreRejected() throws {
        XCTAssertThrowsError(try NativeClosedTargetRecovery.requireEligible(report: .init(dispatch: .dispatched, outcome: .unknown,
            verification: .unknown, cleanup: .notRequired, emittedUnits: 1), stage: "uncertain", deadline: 100, now: 99))
        for identity in ["", "0:1", "-1:1", "123:bad", "123:0", "1:2:3", "\(ProcessInfo.processInfo.processIdentifier):1"] {
            XCTAssertFalse(NativeClosedTargetRecovery.processHasExited(identity))
        }
    }

    func testDispositionCannotResolveAnotherJournalEntry() throws {
        let (journal,index,lease) = try setup()
        let other = journal.directory.deletingLastPathComponent().appendingPathComponent("other")
        let otherJournal = try Journal(directory: other, recoveryIndex: index)
        XCTAssertThrowsError(try index.recordedState(actionID: "action", journalDirectory: otherJournal.directory))
        let candidate = try journal.closedTargetRecoveryCandidate(actionID: "action")
        _ = try journal.abandonClosedTarget(actionID: "action", expectedReceiptSHA256: candidate.receiptSHA256,
            acknowledgeUnknown: true, lease: lease, processExited: { _ in true })
        XCTAssertEqual(try index.recordedState(actionID: "action", journalDirectory: journal.directory), "resolved")
    }

    func testOtherOutstandingActionRemainsFenced() throws {
        let (journal,index,lease) = try setup()
        try index.register(actionID: "other", journalDirectory: journal.directory, leaseEpoch: "another")
        let candidate = try journal.closedTargetRecoveryCandidate(actionID: "action")
        _ = try journal.abandonClosedTarget(actionID: "action", expectedReceiptSHA256: candidate.receiptSHA256,
            acknowledgeUnknown: true, lease: lease, processExited: { _ in true })
        XCTAssertThrowsError(try index.ensureMutationAdmission())
        XCTAssertEqual(try index.recordedState(actionID: "other", journalDirectory: journal.directory), "unresolved")
    }

    func testMalformedCommittedDispositionCannotReleaseFenceOnRetry() throws {
        let (journal,index,lease) = try setup()
        let candidate = try journal.closedTargetRecoveryCandidate(actionID: "action")
        let interrupted = try Journal(directory: journal.directory, faultPoints: [.afterNativeDispositionCommit], recoveryIndex: index)
        XCTAssertThrowsError(try interrupted.abandonClosedTarget(actionID: "action", expectedReceiptSHA256: candidate.receiptSHA256,
            acknowledgeUnknown: true, lease: lease, processExited: { _ in true }))
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(journal.directory.appendingPathComponent("journal.sqlite").path,&db),SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db,"UPDATE native_operator_dispositions SET record_json=replace(record_json,'unknown','accepted')",nil,nil,nil),SQLITE_OK)
        sqlite3_close(db)
        XCTAssertThrowsError(try journal.closedTargetDisposition(actionID: "action"))
        XCTAssertThrowsError(try journal.abandonClosedTarget(actionID: "action", expectedReceiptSHA256: candidate.receiptSHA256,
            acknowledgeUnknown: true, lease: lease, processExited: { _ in true }))
        XCTAssertThrowsError(try index.ensureMutationAdmission())
    }
}
