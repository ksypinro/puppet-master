import Foundation
import XCTest
@testable import MacOSDriver

final class NativeReconciliationSafetyTests: XCTestCase {
    private func setupAction() throws -> (Journal, NativeRecoveryIndex, NativeDispatchPermit) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let index = NativeRecoveryIndex(directory: root.appendingPathComponent("session"))
        let journal = try Journal(directory: root.appendingPathComponent("journal"), recoveryIndex: index)
        let deadline = DispatchTime.now().uptimeNanoseconds + 30_000_000_000
        let fingerprint = try journal.beginNativeAction(actionID: "action", idempotencyKey: "key", canonicalRequest: Data("request".utf8),
            leaseEpoch: "lease", workerEpoch: 1, deadlineNanoseconds: deadline)
        let ref = NativeTargetRef(producerID: "producer", sessionEpoch: "session", workerEpoch: "1", processGeneration: "process",
            windowToken: "window", elementToken: "target", snapshotGeneration: 1, subtreeGeneration: 0, expiresAtMonotonicNS: deadline)
        try journal.bindNativeActionTarget(actionID: "action", ref: ref)
        let permit = NativeDispatchPermit(permitID: "permit", actionID: "action", requestFingerprint: fingerprint,
            leaseEpoch: "lease", workerEpoch: 1, deadlineNanoseconds: deadline)
        try journal.commitNativeDispatchPermit(permit)
        try journal.recordNativeDispatchReport(actionID: "action", permit: permit,
            report: .init(dispatch: .unknown, outcome: .unknown, verification: .unknown, cleanup: .unknown, emittedUnits: 0))
        return (journal, index, permit)
    }
    private func evidence(_ permit: NativeDispatchPermit, process: String = "process", baseline: UInt64 = 10,
                          observed: UInt64 = 11, cleanup: NativeReconciliationCleanup = .complete) -> NativeReconciliationEvidence {
        .init(authority: .verifier, actionID: permit.actionID, requestFingerprint: permit.requestFingerprint,
            targetIdentity: "target", processIdentity: process, verifierVersion: "test-public-receipt",
            workerEpoch: permit.workerEpoch, evidenceIDs: ["public-receipt"], state: .satisfied,
            baselineCounter: baseline, observedCounter: observed, receiptID: "receipt", cleanup: cleanup, provesNoDispatch: false)
    }
    func testFreshTrustedEvidenceResolvesFenceAndPreservesHistoricalUnknownReceipt() throws {
        let (journal, index, permit) = try setupAction()
        XCTAssertThrowsError(try index.ensureMutationAdmission())
        try journal.storeNativeTrustedEvidence(evidence(permit))
        let reconciler = NativeReconciler(journal: journal, provider: NativeJournalEvidenceProvider(journal: journal))
        let result = try reconciler.reconcile(actionID: "action", evidenceIDs: ["public-receipt"])
        XCTAssertEqual(result.acceptance, .accepted)
        XCTAssertFalse(result.recoveryFenceRemains)
        XCTAssertNoThrow(try index.ensureMutationAdmission())
        XCTAssertNoThrow(try reconciler.reconcile(actionID: "action", evidenceIDs: ["public-receipt"]))
        XCTAssertEqual(try journal.nativeActionStatus(idempotencyKey: "key", requestID: "status").report?.dispatch, .unknown)
    }
    func testWrongProcessAndCallerInventedEvidenceCannotResolveFence() throws {
        let (journal, index, permit) = try setupAction()
        XCTAssertThrowsError(try journal.storeNativeTrustedEvidence(evidence(permit, process: "replacement")))
        let reconciler = NativeReconciler(journal: journal, provider: NativeJournalEvidenceProvider(journal: journal))
        XCTAssertThrowsError(try reconciler.reconcile(actionID: "action", evidenceIDs: ["forged"]))
        XCTAssertThrowsError(try index.ensureMutationAdmission())
    }
    func testUnchangedCounterCannotProveCausation() throws {
        let (journal, index, permit) = try setupAction()
        try journal.storeNativeTrustedEvidence(evidence(permit, observed: 10))
        let result = try NativeReconciler(journal: journal, provider: NativeJournalEvidenceProvider(journal: journal))
            .reconcile(actionID: "action", evidenceIDs: ["public-receipt"])
        XCTAssertEqual(result.acceptance, .pending)
        XCTAssertTrue(result.recoveryFenceRemains)
        XCTAssertThrowsError(try index.ensureMutationAdmission())
    }
    func testPreexistingReceiptAndWrongTargetActionOrConflictingEvidenceFailClosed() throws {
        let (journal, index, permit) = try setupAction()
        let identity = try journal.nativeActionIdentity(actionID: "action")
        for (action, target) in [("other", "target"), ("action", "other")] {
            let wrong = NativeReconciliationEvidence(authority: .verifier, actionID: action,
                requestFingerprint: permit.requestFingerprint, targetIdentity: target, processIdentity: "process",
                verifierVersion: "test", workerEpoch: 1, evidenceIDs: ["wrong"], state: .satisfied,
                baselineCounter: 10, observedCounter: 11, receiptID: "receipt", cleanup: .complete, provesNoDispatch: false)
            XCTAssertThrowsError(try journal.storeNativeTrustedEvidence(wrong))
        }
        XCTAssertEqual(identity.targetIdentity, "target")
        try journal.storeNativeTrustedEvidence(evidence(permit))
        let conflicting = NativeReconciliationEvidence(authority: .fencedEmitter, actionID: "action",
            requestFingerprint: permit.requestFingerprint, targetIdentity: "target", processIdentity: "process",
            verifierVersion: "test", workerEpoch: 1, evidenceIDs: ["conflict"], state: .unknown,
            baselineCounter: nil, observedCounter: nil, receiptID: nil, cleanup: .complete, provesNoDispatch: true)
        XCTAssertThrowsError(try journal.storeNativeTrustedEvidence(conflicting))
        XCTAssertThrowsError(try index.ensureMutationAdmission())
    }
    func testNoDispatchEvidenceCannotClearPendingInputCleanup() throws {
        let (journal, index, permit) = try setupAction()
        let proof = NativeReconciliationEvidence(authority: .fencedEmitter, actionID: "action",
            requestFingerprint: permit.requestFingerprint, targetIdentity: "target", processIdentity: "process",
            verifierVersion: "test", workerEpoch: 1, evidenceIDs: ["no-dispatch"], state: .unknown,
            baselineCounter: nil, observedCounter: nil, receiptID: nil, cleanup: .pending, provesNoDispatch: true)
        try journal.storeNativeTrustedEvidence(proof)
        let result = try NativeReconciler(journal: journal, provider: NativeJournalEvidenceProvider(journal: journal))
            .reconcile(actionID: "action", evidenceIDs: ["no-dispatch"])
        XCTAssertTrue(result.recoveryFenceRemains)
        XCTAssertThrowsError(try index.ensureMutationAdmission())
    }

    func testCausalAcceptanceWithPendingCleanupKeepsFenceAndAccurateReason() throws {
        let (journal, index, permit) = try setupAction()
        try journal.storeNativeTrustedEvidence(evidence(permit, cleanup: .pending))
        let result = try NativeReconciler(journal: journal, provider: NativeJournalEvidenceProvider(journal: journal))
            .reconcile(actionID: "action", evidenceIDs: ["public-receipt"])
        XCTAssertEqual(result.acceptance, .accepted)
        XCTAssertEqual(result.reason, "fresh_causal_receipt_cleanup_pending")
        XCTAssertTrue(result.recoveryFenceRemains)
        XCTAssertThrowsError(try index.ensureMutationAdmission())
        XCTAssertThrowsError(try NativeReconciler(journal: journal, provider: NativeJournalEvidenceProvider(journal: journal))
            .reconcile(actionID: "action", evidenceIDs: ["public-receipt", "public-receipt"]))
    }
}
