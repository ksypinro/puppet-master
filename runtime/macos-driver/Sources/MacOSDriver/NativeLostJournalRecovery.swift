import CryptoKit
import Darwin
import Foundation

/// Operator recovery for one indexed action whose whole journal directory no longer exists.
///
/// `NativeClosedTargetRecovery` needs the original receipt. Once the journal is gone that
/// receipt cannot be re-read, so this path accepts an inspection that `recovery-inspect`
/// emitted while the journal still existed. The inspection is not authenticated: its receipt
/// digest also covers the request and target, which only the lost journal held. The result is
/// administrative abandonment, never evidence that the action was accepted.
struct NativeLostJournalInspection: Encodable {
    let actionID: String
    let journalDirectory: String
    let nearestExistingAncestor: String
    let indexState: String
    let indexedAt: String
    let evidence: NativeClosedTargetRecoveryCandidate
    let evidenceSHA256: String
    let confirmationSHA256: String
    let targetProcessExited: Bool
    let recordedDisposition: NativeLostJournalDisposition?
    let unverifiable = NativeLostJournalRecovery.unverifiable
    let acknowledgementsRequired = ["unknown_outcome", "lost_journal"]
    let qualifiesAction = false
    enum CodingKeys: String, CodingKey {
        case evidence, unverifiable
        case actionID = "action_id", journalDirectory = "journal_directory"
        case nearestExistingAncestor = "nearest_existing_ancestor"
        case indexState = "index_state", indexedAt = "indexed_at"
        case evidenceSHA256 = "evidence_sha256", confirmationSHA256 = "confirmation_sha256"
        case targetProcessExited = "target_process_exited", recordedDisposition = "recorded_disposition"
        case acknowledgementsRequired = "acknowledgements_required", qualifiesAction = "qualifies_action"
    }
}

struct NativeLostJournalDisposition: Codable {
    let schema = "macos.driver.lost_journal_disposition"
    let version = 1
    let actionID: String
    let journalDirectory: String
    let leaseEpoch: String
    let evidence: NativeClosedTargetRecoveryCandidate
    let evidenceSHA256: String
    let confirmationSHA256: String
    let recordedAt: String
    let disposition = "operator_abandoned_unknown_journal_lost"
    let acceptance = "unknown"
    let receiptAuthenticated = false
    let replayPermitted = false
    enum CodingKeys: String, CodingKey {
        case schema, version, evidence, disposition, acceptance
        case actionID = "action_id", journalDirectory = "journal_directory", leaseEpoch = "lease_epoch"
        case evidenceSHA256 = "evidence_sha256", confirmationSHA256 = "confirmation_sha256"
        case recordedAt = "recorded_at", receiptAuthenticated = "receipt_authenticated", replayPermitted = "replay_permitted"
    }

    init(entry: NativeRecoveryIndexEntry, evidence: NativeLostJournalEvidence, confirmationSHA256: String, recordedAt: String) {
        actionID = entry.actionID; journalDirectory = entry.journalDirectory; leaseEpoch = entry.leaseEpoch
        self.evidence = evidence.candidate; evidenceSHA256 = evidence.sha256
        self.confirmationSHA256 = confirmationSHA256; self.recordedAt = recordedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        actionID = try c.decode(String.self, forKey: .actionID)
        journalDirectory = try c.decode(String.self, forKey: .journalDirectory)
        leaseEpoch = try c.decode(String.self, forKey: .leaseEpoch)
        evidence = try c.decode(NativeClosedTargetRecoveryCandidate.self, forKey: .evidence)
        evidenceSHA256 = try c.decode(String.self, forKey: .evidenceSHA256)
        confirmationSHA256 = try c.decode(String.self, forKey: .confirmationSHA256)
        recordedAt = try c.decode(String.self, forKey: .recordedAt)
        guard try c.decode(String.self, forKey: .schema) == schema,
              try c.decode(Int.self, forKey: .version) == version,
              try c.decode(String.self, forKey: .disposition) == disposition,
              try c.decode(String.self, forKey: .acceptance) == acceptance,
              try c.decode(Bool.self, forKey: .receiptAuthenticated) == false,
              try c.decode(Bool.self, forKey: .replayPermitted) == false else {
            throw NativeLostJournalRecovery.conflict
        }
    }
}

/// An inspection retained from before the journal was lost, plus the digest of its exact bytes.
struct NativeLostJournalEvidence {
    let candidate: NativeClosedTargetRecoveryCandidate
    let sha256: String

    private struct Envelope: Decodable {
        struct Result: Decodable {
            let candidate: NativeClosedTargetRecoveryCandidate
            let acknowledgementRequired: Bool
            let qualifiesAction: Bool
            enum CodingKeys: String, CodingKey {
                case candidate, acknowledgementRequired = "acknowledgement_required", qualifiesAction = "qualifies_action"
            }
        }
        let schema: String
        let schemaVersion: Int
        let result: Result
        enum CodingKeys: String, CodingKey { case schema, schemaVersion = "schema_version", result }
    }

    init(path: String, actionID: String) throws {
        guard path.hasPrefix("/"), let bytes = try NativeLostJournalRecovery.readOwnedFile(path) else {
            throw DriverError(code: "RECOVERY_EVIDENCE_INVALID", message: "Lost-journal recovery needs the absolute path of an existing retained recovery-inspect result.")
        }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: bytes),
              envelope.schema == "macos.driver.closed_target_recovery_inspection", envelope.schemaVersion == 1,
              envelope.result.acknowledgementRequired, !envelope.result.qualifiesAction,
              envelope.result.candidate.actionID == actionID,
              NativeLostJournalRecovery.isDigest(envelope.result.candidate.receiptSHA256) else {
            throw DriverError(code: "RECOVERY_EVIDENCE_INVALID", message: "The retained evidence is not a recovery-inspect result for this exact action.")
        }
        // recovery-inspect only emits a candidate after proving a terminal, expired action.
        // Recheck the outcome here so edited or older evidence cannot widen eligibility.
        try NativeClosedTargetRecovery.requireEligibleOutcome(envelope.result.candidate.historicalReport)
        candidate = envelope.result.candidate
        sha256 = NativeLostJournalRecovery.sha256(bytes)
    }
}

struct NativeLostJournalRecovery {
    /// Facts only the lost journal could establish. The operator must accept these gaps.
    static let unverifiable = ["receipt_digest", "clipboard_ownership", "pending_profile_submission", "idempotency_history"]
    static let conflict = DriverError(code: "RECOVERY_DISPOSITION_CONFLICT",
        message: "The recorded lost-journal disposition is malformed or does not match this action; recovery remains fenced.")

    let index: NativeRecoveryIndex
    /// Beside the canonical index, so it is neither temporary nor inside the lost journal root.
    let dispositionDirectory: URL
    var faultPoints: Set<JournalFaultPoint> = []
    var processExited: (String) -> Bool = NativeClosedTargetRecovery.processHasExited

    static var production: NativeLostJournalRecovery {
        NativeLostJournalRecovery(index: .production,
            dispositionDirectory: RuntimePaths.desktopSessionDirectory.appendingPathComponent("lost-journal-dispositions", isDirectory: true))
    }

    func inspect(actionID: String, evidencePath: String) throws -> NativeLostJournalInspection {
        let evidence = try NativeLostJournalEvidence(path: evidencePath, actionID: actionID)
        let (entry, ancestor) = try index.lostJournalEntry(actionID: actionID)
        let confirmation = try Self.confirmation(entry: entry, evidence: evidence)
        return NativeLostJournalInspection(actionID: actionID, journalDirectory: entry.journalDirectory,
            nearestExistingAncestor: ancestor, indexState: entry.state, indexedAt: entry.createdAt,
            evidence: evidence.candidate, evidenceSHA256: evidence.sha256, confirmationSHA256: confirmation,
            targetProcessExited: processExited(evidence.candidate.processIdentity),
            recordedDisposition: try recorded(entry: entry, evidence: evidence, confirmation: confirmation))
    }

    /// Caller holds the canonical desktop lease, including its held-input check. The
    /// disposition is durable before the index entry is released; an interruption between
    /// the two leaves the fence in place and an exact retry finishes the release.
    func abandon(actionID: String, evidencePath: String, confirmationSHA256: String, acknowledgeUnknown: Bool,
                 acknowledgeLostJournal: Bool, lease: MutationLease) throws -> NativeLostJournalDisposition {
        try withExtendedLifetime(lease) {
            guard acknowledgeUnknown, acknowledgeLostJournal, Self.isDigest(confirmationSHA256) else {
                throw DriverError(code: "RECOVERY_ACKNOWLEDGEMENT_REQUIRED", message: "Explicit acknowledgement of the unknown outcome and the lost journal is required.")
            }
            let evidence = try NativeLostJournalEvidence(path: evidencePath, actionID: actionID)
            return try index.releaseLostJournalEntry(actionID: actionID) { entry in
                guard try Self.confirmation(entry: entry, evidence: evidence) == confirmationSHA256,
                      processExited(evidence.candidate.processIdentity) else {
                    throw DriverError(code: "RECOVERY_DISPOSITION_REFUSED", message: "The inspected entry or evidence changed, or target process exit is not proven.")
                }
                if let previous = try recorded(entry: entry, evidence: evidence, confirmation: confirmationSHA256) { return previous }
                // A resolved entry without our record was released by some other route.
                guard entry.state == "unresolved" else { throw Self.conflict }
                let result = NativeLostJournalDisposition(entry: entry, evidence: evidence,
                    confirmationSHA256: confirmationSHA256, recordedAt: ISO8601DateFormatter().string(from: Date()))
                try persist(result)
                if faultPoints.contains(.afterNativeDispositionCommit) { throw Self.injected }
                return result
            }
        }
    }

    private static let injected = DriverError(code: "JOURNAL_INJECTED_FAILURE", message: "Injected disposition failure.")

    private func recordURL(_ actionID: String) -> URL {
        // Action IDs are caller-chosen strings, so never use one as a path component.
        dispositionDirectory.appendingPathComponent(Self.sha256(Data(actionID.utf8)) + ".json")
    }

    private func recorded(entry: NativeRecoveryIndexEntry, evidence: NativeLostJournalEvidence,
                          confirmation: String) throws -> NativeLostJournalDisposition? {
        guard let bytes = try Self.readOwnedFile(recordURL(entry.actionID).path) else { return nil }
        guard let record = try? JSONDecoder().decode(NativeLostJournalDisposition.self, from: bytes),
              record.actionID == entry.actionID, record.journalDirectory == entry.journalDirectory,
              record.leaseEpoch == entry.leaseEpoch, record.evidenceSHA256 == evidence.sha256,
              record.confirmationSHA256 == confirmation,
              record.evidence.receiptSHA256 == evidence.candidate.receiptSHA256,
              record.evidence.processIdentity == evidence.candidate.processIdentity else { throw Self.conflict }
        return record
    }

    private func persist(_ record: NativeLostJournalDisposition) throws {
        let failure = DriverError(code: "RECOVERY_DISPOSITION_WRITE_FAILED", message: "Could not durably record the disposition; recovery remains fenced.")
        try RuntimePaths.ensurePrivateDirectory(dispositionDirectory)
        let bytes = try JSONEncoder.sorted.encode(record)
        let temporary = dispositionDirectory.appendingPathComponent("\(UUID().uuidString).tmp").path
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw failure }
        defer { close(descriptor); _ = unlink(temporary) }
        var offset = 0
        let written = bytes.withUnsafeBytes { raw -> Bool in
            while offset < raw.count {
                let count = Darwin.write(descriptor, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        guard written, fsync(descriptor) == 0 else { throw failure }
        if faultPoints.contains(.beforeNativeDispositionCommit) { throw Self.injected }
        // Exclusive rename: an existing record is never replaced.
        guard renamex_np(temporary, recordURL(record.actionID).path, UInt32(RENAME_EXCL)) == 0 else { throw failure }
        // Sync the new record's directory and the parent that may have just gained it.
        for directory in [dispositionDirectory, dispositionDirectory.deletingLastPathComponent()] {
            let directoryFD = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard directoryFD >= 0 else { throw failure }
            let synced = fsync(directoryFD) == 0
            close(directoryFD)
            guard synced else { throw failure }
        }
    }

    /// Binds the operator's approval to one index entry and one exact evidence file.
    static func confirmation(entry: NativeRecoveryIndexEntry, evidence: NativeLostJournalEvidence) throws -> String {
        sha256(try JSONEncoder.sorted.encode(["lost-journal-v1", entry.actionID, entry.journalDirectory, entry.leaseEpoch,
            entry.createdAt, evidence.sha256, evidence.candidate.receiptSHA256, evidence.candidate.processIdentity]))
    }

    static func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    static func isDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// Returns nil only when the file does not exist. Anything unsafe or unreadable throws.
    static func readOwnedFile(_ path: String) throws -> Data? {
        let unsafe = DriverError(code: "RECOVERY_EVIDENCE_INVALID", message: "A recovery record must be a small regular file owned by, and writable only by, the current user.")
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw unsafe
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_mode & 0o022 == 0, info.st_size > 0, info.st_size <= 65_536,
              let bytes = try? handle.read(upToCount: 65_537), bytes.count == Int(info.st_size) else { throw unsafe }
        return bytes
    }

    /// Affirmative absence only. Returns the nearest existing ancestor when `path` and every
    /// component below that ancestor report ENOENT, else nil. Requiring a real directory owned
    /// by this user refuses dangling links and detached volumes under /Volumes.
    static func nearestAncestorOfMissing(_ path: String) -> String? {
        guard path.hasPrefix("/"), path.utf8.count < 4096,
              !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else { return nil }
        var current = URL(fileURLWithPath: path, isDirectory: true).path
        var info = stat()
        guard lstat(current, &info) != 0 else { return nil }
        while true {
            guard errno == ENOENT, current != "/" else { return nil }
            current = (current as NSString).deletingLastPathComponent
            if lstat(current, &info) == 0 {
                return info.st_mode & S_IFMT == S_IFDIR && info.st_uid == getuid() ? current : nil
            }
        }
    }
}
