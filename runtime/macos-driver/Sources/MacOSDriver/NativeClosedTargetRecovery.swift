import CryptoKit
import Darwin
import Foundation

struct NativeClosedTargetInspection: Encodable {
    let candidate: NativeClosedTargetRecoveryCandidate
    let targetProcessExited: Bool
    let recordedDisposition: NativeClosedTargetDisposition?
    let acknowledgementRequired = true
    let qualifiesAction = false
    enum CodingKeys: String, CodingKey {
        case candidate, targetProcessExited = "target_process_exited"
        case acknowledgementRequired = "acknowledgement_required", qualifiesAction = "qualifies_action"
        case recordedDisposition = "recorded_disposition"
    }
}

/// Operator disposition is separate from causal reconciliation. An abandoned
/// action remains unknown forever in its original receipt and is never replayed.
struct NativeClosedTargetRecoveryCandidate: Codable {
    let actionID: String
    let processIdentity: String
    let receiptSHA256: String
    let historicalReport: NativeAXActionReport
    enum CodingKeys: String, CodingKey {
        case actionID = "action_id", processIdentity = "process_identity"
        case receiptSHA256 = "receipt_sha256", historicalReport = "historical_report"
    }
}

struct NativeClosedTargetDisposition: Codable {
    let schema = "macos.driver.closed_target_disposition"
    let version = 1
    let actionID: String
    let receiptSHA256: String
    let processIdentity: String
    let recordedAt: String
    let disposition = "operator_abandoned_unknown"
    let acceptance = "unknown"
    let replayPermitted = false
    enum CodingKeys: String, CodingKey {
        case schema, version, disposition, acceptance
        case actionID = "action_id", receiptSHA256 = "receipt_sha256"
        case processIdentity = "process_identity", recordedAt = "recorded_at", replayPermitted = "replay_permitted"
    }

    init(actionID: String, receiptSHA256: String, processIdentity: String, recordedAt: String) {
        self.actionID = actionID; self.receiptSHA256 = receiptSHA256
        self.processIdentity = processIdentity; self.recordedAt = recordedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(actionID: try c.decode(String.self, forKey: .actionID),
            receiptSHA256: try c.decode(String.self, forKey: .receiptSHA256),
            processIdentity: try c.decode(String.self, forKey: .processIdentity),
            recordedAt: try c.decode(String.self, forKey: .recordedAt))
        guard try c.decode(String.self, forKey: .schema) == schema,
              try c.decode(Int.self, forKey: .version) == version,
              try c.decode(String.self, forKey: .disposition) == disposition,
              try c.decode(String.self, forKey: .acceptance) == acceptance,
              try c.decode(Bool.self, forKey: .replayPermitted) == false else {
            throw DriverError(code: "RECOVERY_DISPOSITION_CONFLICT", message: "The recorded operator disposition is malformed; recovery remains fenced.")
        }
    }
}

enum NativeClosedTargetRecovery {
    /// Only ESRCH is affirmative exit evidence. A reused PID, EPERM, zombies,
    /// malformed identities and unavailable process probes all refuse.
    static func processHasExited(_ identity: String) -> Bool {
        let parts = identity.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let pid = Int32(parts[0]), pid > 0,
              let start = UInt64(parts[1]), start > 0 else { return false }
        return kill(pid, 0) == -1 && errno == ESRCH
    }

    static func requireEligible(report: NativeAXActionReport, stage: String, deadline: UInt64, now: UInt64) throws {
        guard stage == "uncertain", deadline < now else { throw ineligible }
        try requireEligibleOutcome(report)
    }

    static func requireEligibleOutcome(_ report: NativeAXActionReport) throws {
        let semanticCall = report.verification == .unknown && report.cleanup == .notRequired && report.emittedUnits == 1
        // A terminal watchdog report can prove release of its owned inputs without
        // proving the UI effect. This is administrative abandonment, never success.
        let cleanedInputPrefix = report.verification == .unverified && report.cleanup == .complete
            && (1...1_000_000).contains(report.emittedUnits)
        guard report.dispatch == .dispatched, report.outcome == .unknown,
              semanticCall || cleanedInputPrefix else { throw ineligible }
    }

    private static let ineligible = DriverError(code: "RECOVERY_DISPOSITION_UNAVAILABLE",
        message: "Only an expired, terminal unknown outcome from a single semantic call without input cleanup, or a known input prefix with complete cleanup, is eligible. Missing or unknown dispatch/cleanup remains fenced.")

    static func digest(actionID: String, fingerprint: String, target: String, process: String, report: String) throws -> String {
        let data = try JSONEncoder.sorted.encode([actionID, fingerprint, target, process, report])
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
