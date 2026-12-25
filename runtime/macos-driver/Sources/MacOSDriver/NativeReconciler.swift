import Foundation

enum NativeReconciliationState: String, Codable, Sendable {
    case unknown, satisfied, unsatisfied
}

enum NativeReconciliationAcceptance: String, Codable, Sendable {
    case pending, accepted, rejected
}

enum NativeReconciliationCleanup: String, Codable, Sendable {
    case unknown, complete, pending, failed
}

/// Produced only by the in-process verifier/emitter evidence provider. Public request payloads
/// contain evidence IDs, never this assertion-bearing structure.
struct NativeReconciliationEvidence: Codable, Sendable {
    enum Authority: String, Codable, Sendable { case verifier, fencedEmitter }

    let authority: Authority
    let actionID: String
    let requestFingerprint: String
    let targetIdentity: String
    let processIdentity: String
    let verifierVersion: String
    let workerEpoch: UInt64?
    let evidenceIDs: [String]
    let state: NativeReconciliationState
    let baselineCounter: UInt64?
    let observedCounter: UInt64?
    let receiptID: String?
    let cleanup: NativeReconciliationCleanup
    let provesNoDispatch: Bool
    enum CodingKeys: String, CodingKey {
        case authority, actionID = "action_id", requestFingerprint = "request_fingerprint"
        case targetIdentity = "target_identity", processIdentity = "process_identity"
        case verifierVersion = "verifier_version", evidenceIDs = "evidence_ids", state
        case workerEpoch = "worker_epoch"
        case baselineCounter = "baseline_counter", observedCounter = "observed_counter"
        case receiptID = "receipt_id", cleanup, provesNoDispatch = "proves_no_dispatch"
    }

    var causallyAccepted: Bool {
        guard authority == .verifier, state == .satisfied, let baselineCounter, let observedCounter,
              observedCounter > baselineCounter, let receiptID, !receiptID.isEmpty,
              !targetIdentity.isEmpty, !processIdentity.isEmpty else { return false }
        return true
    }
}

protocol NativeReconciliationEvidenceProvider: Sendable {
    func evidence(actionID: String, evidenceIDs: [String]) throws -> NativeReconciliationEvidence
}

struct NativeReconciliationResult: Codable, Sendable {
    let actionID: String
    let state: NativeReconciliationState
    let acceptance: NativeReconciliationAcceptance
    let cleanup: NativeReconciliationCleanup
    let recoveryFenceRemains: Bool
    let reason: String
    enum CodingKeys: String, CodingKey {
        case actionID = "action_id", state, acceptance, cleanup
        case recoveryFenceRemains = "recovery_fence_remains", reason
    }
}

struct NativeReconciliationJournalEntry: Codable, Sendable {
    let evidence: NativeReconciliationEvidence
    let result: NativeReconciliationResult
}

/// Reconciliation keeps state satisfaction, causal acceptance and cleanup as separate axes.
/// An equal observed value cannot prove that this action caused the state transition.
final class NativeReconciler {
    private let journal: Journal
    private let provider: NativeReconciliationEvidenceProvider

    init(journal: Journal, provider: NativeReconciliationEvidenceProvider) {
        self.journal = journal
        self.provider = provider
    }

    func reconcile(actionID: String, evidenceIDs: [String]) throws -> NativeReconciliationResult {
        guard !actionID.isEmpty, actionID.utf8.count <= 128,
              !evidenceIDs.isEmpty, evidenceIDs.count <= 64,
              evidenceIDs.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128 }) else {
            throw DriverError(code: "INVALID_REQUEST", message: "The reconciliation action and evidence IDs are invalid.")
        }
        let identity = try journal.nativeActionIdentity(actionID: actionID)
        let evidence = try provider.evidence(actionID: actionID, evidenceIDs: evidenceIDs)
        guard evidence.actionID == actionID,
              evidence.requestFingerprint == identity.requestFingerprint,
              !identity.targetIdentity.isEmpty, evidence.targetIdentity == identity.targetIdentity,
              !identity.processIdentity.isEmpty, evidence.processIdentity == identity.processIdentity,
              (evidence.authority != .fencedEmitter || evidence.workerEpoch == identity.workerEpoch),
              evidence.targetIdentity.utf8.count <= 512,
              evidence.processIdentity.utf8.count <= 512,
              !evidence.verifierVersion.isEmpty, evidence.verifierVersion.utf8.count <= 128,
              !evidence.evidenceIDs.isEmpty, evidence.evidenceIDs.count <= 64,
              Set(evidenceIDs).count == evidenceIDs.count,
              Set(evidence.evidenceIDs).count == evidence.evidenceIDs.count,
              Set(evidenceIDs) == Set(evidence.evidenceIDs) else {
            throw DriverError(code: "RECONCILIATION_EVIDENCE_MISMATCH", message: "Verifier evidence does not bind to the durable action and submitted evidence set.")
        }

        let freshAcceptance = evidence.causallyAccepted
        let authenticatedNoDispatch = evidence.authority == .fencedEmitter && evidence.provesNoDispatch && evidence.cleanup == .complete
        let fenceRemains = !(authenticatedNoDispatch || (freshAcceptance && evidence.cleanup == .complete))
        let acceptance: NativeReconciliationAcceptance = freshAcceptance ? .accepted : .pending
        let reason: String
        if authenticatedNoDispatch { reason = "fenced_emitter_proved_no_dispatch" }
        else if freshAcceptance && evidence.cleanup == .complete { reason = "fresh_causal_receipt_and_cleanup_complete" }
        else if freshAcceptance { reason = "fresh_causal_receipt_cleanup_pending" }
        else if evidence.state == .satisfied { reason = "state_satisfied_without_fresh_causal_receipt" }
        else { reason = "insufficient_evidence_to_resolve_recovery_fence" }

        let result = NativeReconciliationResult(actionID: actionID, state: evidence.state,
            acceptance: acceptance, cleanup: evidence.cleanup, recoveryFenceRemains: fenceRemains, reason: reason)
        try journal.appendNativeReconciliation(evidence: evidence, result: result)
        if !fenceRemains { try journal.resolveNativeRecoveryFence(actionID: actionID) }
        return result
    }
}

struct NativeReconciliationResponse: Codable, Sendable {
    let schema = "macos.driver.native_reconciliation_response"
    let schemaVersion = 2
    let requestID: String
    let result: NativeReconciliationResult
    enum CodingKeys: String, CodingKey { case schema, result; case schemaVersion = "schema_version", requestID = "request_id" }
}

/// Only evidence written by internal worker/emitter or public-receipt adapters is eligible.
/// Public requests supply identifiers; they cannot supply this structure or overwrite it.
final class NativeJournalEvidenceProvider: NativeReconciliationEvidenceProvider, @unchecked Sendable {
    private let journal: Journal
    init(journal: Journal) { self.journal = journal }
    func evidence(actionID: String, evidenceIDs: [String]) throws -> NativeReconciliationEvidence {
        try journal.nativeTrustedEvidence(actionID: actionID, evidenceIDs: evidenceIDs)
    }
}
