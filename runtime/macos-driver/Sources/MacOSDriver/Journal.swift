import CryptoKit
import Darwin
import Foundation
import SQLite3

struct JournalRecord: Codable {
    let sequence: Int64
    let eventID: String
    let runID: String
    let sessionID: String
    let episodeID: String
    let attemptID: String
    let actionID: String
    let requestID: String
    let eventType: String
    let timestamp: String
    let monotonicNS: String
    let clock: String
    let details: String

    init(sequence: Int64, eventID: String, runID: String, sessionID: String, episodeID: String, attemptID: String,
         actionID: String, requestID: String, eventType: String, timestamp: String, monotonicNS: String, clock: String, details: String) {
        self.sequence = sequence
        self.eventID = eventID
        self.runID = runID
        self.sessionID = sessionID
        self.episodeID = episodeID
        self.attemptID = attemptID
        self.actionID = actionID
        self.requestID = requestID
        self.eventType = eventType
        self.timestamp = timestamp
        self.monotonicNS = monotonicNS
        self.clock = clock
        self.details = details
    }

    private enum EventCodingKeys: String, CodingKey {
        case sequence, details, clock
        case eventID = "event_id"
        case runID = "run_id"
        case sessionID = "session_id"
        case episodeID = "episode_id"
        case attemptID = "attempt_id"
        case actionID = "action_id"
        case requestID = "request_id"
        case eventType = "event_type"
        case timestamp
        case monotonicNS = "monotonic_ns"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: EventCodingKeys.self)
        sequence = try container.decode(Int64.self, forKey: .sequence)
        eventID = try container.decode(String.self, forKey: .eventID)
        runID = try container.decode(String.self, forKey: .runID)
        sessionID = try container.decode(String.self, forKey: .sessionID)
        episodeID = try container.decode(String.self, forKey: .episodeID)
        attemptID = try container.decode(String.self, forKey: .attemptID)
        actionID = try container.decode(String.self, forKey: .actionID)
        requestID = try container.decode(String.self, forKey: .requestID)
        eventType = try container.decode(String.self, forKey: .eventType)
        timestamp = try container.decode(String.self, forKey: .timestamp)
        monotonicNS = try container.decode(String.self, forKey: .monotonicNS)
        clock = try container.decode(String.self, forKey: .clock)
        details = try container.decode(String.self, forKey: .details)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: EventCodingKeys.self)
        try container.encode(sequence, forKey: .sequence)
        try container.encode(eventID, forKey: .eventID)
        try container.encode(runID, forKey: .runID)
        try container.encode(sessionID, forKey: .sessionID)
        try container.encode(episodeID, forKey: .episodeID)
        try container.encode(attemptID, forKey: .attemptID)
        try container.encode(actionID, forKey: .actionID)
        try container.encode(requestID, forKey: .requestID)
        try container.encode(eventType, forKey: .eventType)
        try container.encode(timestamp, forKey: .timestamp)
        try container.encode(monotonicNS, forKey: .monotonicNS)
        try container.encode(clock, forKey: .clock)
        try container.encode(details, forKey: .details)
    }
}

enum JournalFaultPoint: Hashable {
    case afterIntentCommit, beforeFinishCommit
    case beforeNativeIntentCommit, afterNativeIntentCommit
    case beforeNativePermitCommit, afterNativePermitCommit
    case beforeNativeReportCommit, afterNativeReportCommit
    case beforeNativeReceiptCommit, afterNativeReceiptCommit, duringNativeReceiptMigration
    case beforeNativeDispositionCommit, afterNativeDispositionCommit
}

private enum RuntimeCorrelation {
    static let runID = UUID().uuidString.lowercased()
    static let sessionID = UUID().uuidString.lowercased()
}

struct ExistingAction {
    let actionID: String
    let fingerprint: String
    let state: String
    let dispatch: String
    let outcome: String?
}

struct EpisodeSummary: Encodable {
    let episodeID: String
    let eventCount: Int
    let actionCount: Int
    let outcomeCounts: [String: Int]
    let eventTypes: [String: Int]
    let hasUncertainDispatch: Bool

    enum CodingKeys: String, CodingKey {
        case episodeID = "episode_id"
        case eventCount = "event_count"
        case actionCount = "action_count"
        case outcomeCounts = "outcome_counts"
        case eventTypes = "event_types"
        case hasUncertainDispatch = "has_uncertain_dispatch"
    }
}

struct ArtifactManifestRecord: Encodable {
    let artifactID: String
    let requestID: String
    let path: String
    let mimeType: String
    let width: Int
    let height: Int
    let sha256: String
    let createdAt: String
    let provenanceJSON: String

    init(artifactID: String, requestID: String, path: String, mimeType: String, width: Int, height: Int, sha256: String, createdAt: String, provenanceJSON: String = "{}") {
        self.artifactID = artifactID
        self.requestID = requestID
        self.path = path
        self.mimeType = mimeType
        self.width = width
        self.height = height
        self.sha256 = sha256
        self.createdAt = createdAt
        self.provenanceJSON = provenanceJSON
    }

    enum CodingKeys: String, CodingKey {
        case path, width, height, sha256
        case artifactID = "artifact_id"
        case requestID = "request_id"
        case mimeType = "mime_type"
        case createdAt = "created_at"
        case provenanceJSON = "provenance_json"
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(artifactID, forKey: .artifactID); try c.encode(requestID, forKey: .requestID)
        try c.encode(path, forKey: .path); try c.encode(mimeType, forKey: .mimeType)
        if mimeType == "application/octet-stream" { try c.encodeNil(forKey: .width); try c.encodeNil(forKey: .height) }
        else { try c.encode(width, forKey: .width); try c.encode(height, forKey: .height) }
        try c.encode(sha256, forKey: .sha256); try c.encode(createdAt, forKey: .createdAt); try c.encode(provenanceJSON, forKey: .provenanceJSON)
    }

}

final class Journal {
    private var database: OpaquePointer?
    private let journalLock = NSRecursiveLock()
    let directory: URL
    private let key: SymmetricKey
    private let faultPoints: Set<JournalFaultPoint>
    private let recoveryIndex: NativeRecoveryIndex?
    private let leaseEpoch: String?

    init(directory: URL, faultPoints: Set<JournalFaultPoint> = [],
         recoveryIndex: NativeRecoveryIndex? = nil, leaseEpoch: String? = nil) throws {
        self.directory = directory
        self.faultPoints = faultPoints
        self.recoveryIndex = recoveryIndex
        self.leaseEpoch = leaseEpoch
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        _ = try Self.validatePrivatePath(directory, isDirectory: true)
        let keyURL = directory.appendingPathComponent("fingerprint.key")
        let dbURL = directory.appendingPathComponent("journal.sqlite")
        let markerURL = directory.appendingPathComponent("store.marker")
        let markerExists = try Self.validatePrivatePath(markerURL, isDirectory: false)
        let keyExists = try Self.validatePrivatePath(keyURL, isDirectory: false)
        let databaseExists = try Self.validatePrivatePath(dbURL, isDirectory: false)
        if markerExists && (!keyExists || !databaseExists) {
            throw DriverError(code: "JOURNAL_INCOMPLETE", message: "The journal marker exists but the database or fingerprint key is missing. Preserve the directory; automatic reinitialization is disabled.")
        }
        if !markerExists && (keyExists || databaseExists) {
            throw DriverError(code: "JOURNAL_INCOMPLETE", message: "Journal files exist without their initialization marker. Preserve the directory; automatic repair is disabled.")
        }
        if markerExists {
            let marker = try Data(contentsOf: markerURL)
            guard marker == Data("macos.driver.sqlite.store.v1\n".utf8) else {
                throw DriverError(code: "JOURNAL_VERSION_UNSUPPORTED", message: "The journal marker has an unknown format. Preserve the directory; automatic migration is disabled.")
            }
        }
        if !keyExists {
            var bytes = [UInt8](repeating: 0, count: 32)
            for index in bytes.indices { bytes[index] = UInt8.random(in: .min ... .max) }
            let descriptor = open(keyURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            if descriptor >= 0 {
                let written = bytes.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
                _ = fsync(descriptor)
                close(descriptor)
                guard written == bytes.count else { throw DriverError(code: "JOURNAL_KEY_WRITE_FAILED", message: "Could not persist the journal fingerprint key.") }
                try Self.syncDirectory(directory)
            } else if errno != EEXIST {
                throw DriverError(code: "JOURNAL_KEY_WRITE_FAILED", message: "Could not create the journal fingerprint key.")
            }
        }
        _ = try Self.validatePrivatePath(keyURL, isDirectory: false)
        let keyData = try Data(contentsOf: keyURL)
        guard keyData.count == 32 else { throw DriverError(code: "JOURNAL_KEY_INVALID", message: "The journal fingerprint key is invalid.") }
        self.key = SymmetricKey(data: keyData)

        var initializationSucceeded = false
        defer {
            if !initializationSucceeded, let database {
                sqlite3_close(database)
                self.database = nil
            }
        }
        guard sqlite3_open_v2(dbURL.path, &database, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw failure("JOURNAL_OPEN_FAILED")
        }
        if !databaseExists { _ = chmod(dbURL.path, 0o600) }
        sqlite3_busy_timeout(database, 1500)
        try execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON;")
        try execute("""
            CREATE TABLE IF NOT EXISTS actions (
                action_id TEXT PRIMARY KEY,
                request_id TEXT NOT NULL,
                idempotency_key TEXT NOT NULL UNIQUE,
                request_fingerprint TEXT NOT NULL,
                state TEXT NOT NULL,
                dispatch TEXT NOT NULL,
                created_at TEXT NOT NULL,
                outcome TEXT,
                run_id TEXT NOT NULL DEFAULT 'legacy',
                session_id TEXT NOT NULL DEFAULT 'legacy',
                episode_id TEXT NOT NULL DEFAULT 'legacy',
                attempt_id TEXT NOT NULL DEFAULT 'legacy'
            );
            CREATE TABLE IF NOT EXISTS events (
                sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                action_id TEXT NOT NULL,
                request_id TEXT NOT NULL,
                event_type TEXT NOT NULL,
                timestamp TEXT NOT NULL,
                details TEXT NOT NULL,
                event_id TEXT NOT NULL DEFAULT '',
                run_id TEXT NOT NULL DEFAULT 'legacy',
                session_id TEXT NOT NULL DEFAULT 'legacy',
                episode_id TEXT NOT NULL DEFAULT 'legacy',
                attempt_id TEXT NOT NULL DEFAULT 'legacy',
                monotonic_ns TEXT NOT NULL DEFAULT '0',
                clock TEXT NOT NULL DEFAULT 'dispatch_uptime',
                FOREIGN KEY(action_id) REFERENCES actions(action_id)
            );
            CREATE TABLE IF NOT EXISTS snapshots (
                snapshot_id TEXT PRIMARY KEY,
                bundle_id TEXT NOT NULL,
                pid INTEGER NOT NULL,
                process_start_time_ns TEXT,
                window_title TEXT,
                created_at TEXT NOT NULL,
                elements_json TEXT NOT NULL
            );
            CREATE TABLE IF NOT EXISTS artifacts (
                artifact_id TEXT PRIMARY KEY,
                request_id TEXT NOT NULL,
                path TEXT NOT NULL,
                mime_type TEXT NOT NULL,
                width INTEGER NOT NULL,
                height INTEGER NOT NULL,
                sha256 TEXT NOT NULL,
                created_at TEXT NOT NULL,
                provenance_json TEXT NOT NULL DEFAULT '{}'
            );
            """)
        try execute("CREATE TABLE IF NOT EXISTS native_profiles (token TEXT PRIMARY KEY, state TEXT NOT NULL, record_json TEXT NOT NULL)")
        try migrateCorrelationColumns()
        try migrateNativeReceipts()
        try migrateNativeActions()
        try migrateNativeCancellations()
        try migrateNativeClipboard()
        if !markerExists {
            let markerData = Data("macos.driver.sqlite.store.v1\n".utf8)
            let descriptor = open(markerURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            if descriptor >= 0 {
                let written = markerData.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
                _ = fsync(descriptor)
                close(descriptor)
                guard written == markerData.count else {
                    throw DriverError(code: "JOURNAL_INIT_FAILED", message: "Could not persist the journal initialization marker.")
                }
                try Self.syncDirectory(directory)
            } else if errno != EEXIST {
                throw DriverError(code: "JOURNAL_INIT_FAILED", message: "Could not create the journal initialization marker.")
            }
            _ = try Self.validatePrivatePath(markerURL, isDirectory: false)
        }
        try prune()
        initializationSucceeded = true
    }

    deinit {
        if let database { sqlite3_close(database) }
    }

    func begin(request: ActionRequest, encodedRequest: Data) throws -> (String, Bool) {
        journalLock.lock(); defer { journalLock.unlock() }
        let fingerprint = HMAC<SHA256>.authenticationCode(for: encodedRequest, using: key)
            .map { String(format: "%02x", $0) }.joined()
        let actionID = UUID().uuidString.lowercased()
        try execute("BEGIN IMMEDIATE")
        do {
            if let existing = try lookup(key: request.idempotencyKey) {
                guard existing.fingerprint == fingerprint else {
                    try execute("ROLLBACK")
                    throw DriverError(code: "IDEMPOTENCY_CONFLICT", message: "The idempotency key was already used for a different request.")
                }
                try execute("COMMIT")
                return (existing.actionID, true)
            }
            let timestamp = ISO8601DateFormatter().string(from: Date())
            let episodeID = request.episodeID ?? UUID().uuidString.lowercased()
            let attemptID = UUID().uuidString.lowercased()
            try run(
                "INSERT INTO actions(action_id,request_id,idempotency_key,request_fingerprint,state,dispatch,created_at,run_id,session_id,episode_id,attempt_id) VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                values: [actionID, request.requestID, keyedFingerprint(request.idempotencyKey), fingerprint, "intent_committed", "not_yet_attempted", timestamp, RuntimeCorrelation.runID, RuntimeCorrelation.sessionID, episodeID, attemptID]
            )
            try insertEvent(actionID: actionID, requestID: request.requestID, episodeID: episodeID, attemptID: attemptID, type: "action.intent_committed", details: "{\"dispatch\":\"not_yet_attempted\"}", timestamp: timestamp)
            try execute("COMMIT")
            if let recoveryIndex {
                guard let leaseEpoch else { throw DriverError(code: "LEASE_UNAVAILABLE", message: "A durable desktop lease epoch is required before indexing a mutation.") }
                try recoveryIndex.register(actionID: actionID, journalDirectory: directory, leaseEpoch: leaseEpoch)
            }
            if faultPoints.contains(.afterIntentCommit) { throw DriverError(code: "JOURNAL_INJECTED_FAILURE", message: "Injected failure after durable action intent.") }
            return (actionID, false)
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    /// `settled` records the action from the start as "may have been sent, not verified". Use it only
    /// for steps that later work may follow without recovery; a crash then leaves a true record and no fence.
    func beginBrowserAction(requestID: String, idempotencyKey: String, encodedRequest: Data, settled: Bool = false) throws -> (String, Bool) {
        journalLock.lock(); defer { journalLock.unlock() }
        guard !requestID.isEmpty, requestID.count <= 128, !idempotencyKey.isEmpty, idempotencyKey.count <= 256 else {
            throw DriverError(code: "INVALID_REQUEST", message: "Browser mutation requires bounded request and idempotency identifiers.")
        }
        let fingerprint = HMAC<SHA256>.authenticationCode(for: encodedRequest, using: key)
            .map { String(format: "%02x", $0) }.joined()
        let actionID = UUID().uuidString.lowercased()
        try execute("BEGIN IMMEDIATE")
        do {
            if let existing = try lookup(key: idempotencyKey) {
                guard existing.fingerprint == fingerprint else {
                    try execute("ROLLBACK")
                    throw DriverError(code: "IDEMPOTENCY_CONFLICT", message: "The idempotency key was already used for a different browser request.")
                }
                try execute("COMMIT")
                return (existing.actionID, true)
            }
            let timestamp = ISO8601DateFormatter().string(from: Date())
            let episodeID = UUID().uuidString.lowercased()
            let attemptID = UUID().uuidString.lowercased()
            try run(
                "INSERT INTO actions(action_id,request_id,idempotency_key,request_fingerprint,state,dispatch,created_at,run_id,session_id,episode_id,attempt_id) VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                values: [actionID, requestID, keyedFingerprint(idempotencyKey), fingerprint, settled ? CoreBrowsing.unverified : "intent_committed", settled ? "may_have_dispatched" : "not_yet_attempted", timestamp, RuntimeCorrelation.runID, RuntimeCorrelation.sessionID, episodeID, attemptID]
            )
            if settled { try run("UPDATE actions SET outcome=? WHERE action_id=?", values: [CoreBrowsing.unverified, actionID]) }
            try insertEvent(actionID: actionID, requestID: requestID, episodeID: episodeID, attemptID: attemptID, type: "browser.action.intent_committed", details: settled ? "{\"dispatch\":\"may_have_dispatched\"}" : "{\"dispatch\":\"not_yet_attempted\"}", timestamp: timestamp)
            try execute("COMMIT")
            if let recoveryIndex, !settled {
                guard let leaseEpoch else { throw DriverError(code: "LEASE_UNAVAILABLE", message: "A durable desktop lease epoch is required before indexing a browser mutation.") }
                try recoveryIndex.register(actionID: actionID, journalDirectory: directory, leaseEpoch: leaseEpoch)
            }
            if faultPoints.contains(.afterIntentCommit) { throw DriverError(code: "JOURNAL_INJECTED_FAILURE", message: "Injected failure after durable browser action intent.") }
            return (actionID, false)
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    /// Adds the result of a step begun with `settled`. If this never runs, the first record still holds.
    func recordSettledOutcome(actionID: String, requestID: String, dispatch: String, outcome: String, code: String?) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        let details = try JSONSerialization.data(withJSONObject: ["dispatch": dispatch, "outcome": outcome, "verification": "not_verified", "message": code as Any? ?? NSNull()], options: [.sortedKeys])
        try execute("BEGIN IMMEDIATE")
        do {
            let correlation = try actionCorrelation(actionID: actionID)
            try run("UPDATE actions SET state=?,dispatch=?,outcome=? WHERE action_id=? AND outcome=?", values: [outcome, dispatch, outcome, actionID, CoreBrowsing.unverified])
            try insertEvent(actionID: actionID, requestID: requestID, episodeID: correlation.episodeID, attemptID: correlation.attemptID, type: "action.outcome_committed", details: String(decoding: details, as: UTF8.self), timestamp: ISO8601DateFormatter().string(from: Date()))
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func checkBrowserReplay(idempotencyKey: String, encodedRequest: Data) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        let fingerprint = HMAC<SHA256>.authenticationCode(for: encodedRequest, using: key)
            .map { String(format: "%02x", $0) }.joined()
        guard let existing = try lookup(key: idempotencyKey) else { return }
        guard existing.fingerprint == fingerprint else {
            throw DriverError(code: "IDEMPOTENCY_CONFLICT", message: "The idempotency key was already used for a different browser request.")
        }
        throw DriverError(code: "BROWSER_REPLAY_REFUSED", message: "This browser mutation request was already admitted; observe and reconcile its prior result instead of replaying it.")
    }

    func markDispatchPossible(actionID: String, requestID: String) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        let correlation = try actionCorrelation(actionID: actionID)
        let timestamp = ISO8601DateFormatter().string(from: Date())
        try execute("BEGIN IMMEDIATE")
        do {
            try run("UPDATE actions SET state='dispatch_possible',dispatch='may_have_dispatched' WHERE action_id=? AND outcome IS NULL", values: [actionID])
            try insertEvent(actionID: actionID, requestID: requestID, episodeID: correlation.episodeID, attemptID: correlation.attemptID, type: "action.dispatch_possible", details: "{\"dispatch\":\"may_have_dispatched\"}", timestamp: timestamp)
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func finish(actionID: String, requestID: String, dispatch: String, outcome: String, verification: String, message: String?) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let details = try JSONSerialization.data(withJSONObject: [
            "dispatch": dispatch,
            "outcome": outcome,
            "verification": verification,
            "message": message as Any? ?? NSNull()
        ], options: [.sortedKeys])
        let detailString = String(decoding: details, as: UTF8.self)
        try execute("BEGIN IMMEDIATE")
        do {
            let correlation = try actionCorrelation(actionID: actionID)
            var stateStatement: OpaquePointer?
            guard sqlite3_prepare_v2(database, "SELECT outcome,dispatch FROM actions WHERE action_id=?", -1, &stateStatement, nil) == SQLITE_OK else { throw failure("JOURNAL_READ_FAILED") }
            bind(actionID, at: 1, to: stateStatement)
            let alreadyFinished = sqlite3_step(stateStatement) == SQLITE_ROW && sqlite3_column_type(stateStatement, 0) != SQLITE_NULL
            let previousOutcome = column(stateStatement, 0)
            let previousDispatch = column(stateStatement, 1)
            sqlite3_finalize(stateStatement)
            if alreadyFinished {
                try execute("COMMIT")
                if isConclusive(dispatch: previousDispatch, outcome: previousOutcome) { try recoveryIndex?.resolve(actionID: actionID) }
                return
            }
            try run("UPDATE actions SET state=?,dispatch=?,outcome=? WHERE action_id=?", values: [outcome, dispatch, outcome, actionID])
            try insertEvent(actionID: actionID, requestID: requestID, episodeID: correlation.episodeID, attemptID: correlation.attemptID, type: "action.outcome_committed", details: detailString, timestamp: timestamp)
            if faultPoints.contains(.beforeFinishCommit) { throw DriverError(code: "JOURNAL_INJECTED_FAILURE", message: "Injected failure before durable outcome commit.") }
            try execute("COMMIT")
            if isConclusive(dispatch: dispatch, outcome: outcome) { try recoveryIndex?.resolve(actionID: actionID) }
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func resolveBrowserAction(actionID: String, requestID: String, acceptanceID: String, destination: String) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        guard !acceptanceID.isEmpty, acceptanceID.count <= 256, !destination.isEmpty, destination.count <= 512 else {
            throw DriverError(code: "INVALID_EVIDENCE", message: "Browser reconciliation requires a bounded public acceptance receipt and destination.")
        }
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let details = try JSONSerialization.data(withJSONObject: ["verification": "public_acceptance_receipt", "acceptance_id": acceptanceID, "destination": destination], options: [.sortedKeys])
        try execute("BEGIN IMMEDIATE")
        do {
            let correlation = try actionCorrelation(actionID: actionID)
            var stateStatement: OpaquePointer?
            guard sqlite3_prepare_v2(database, "SELECT outcome,dispatch FROM actions WHERE action_id=?", -1, &stateStatement, nil) == SQLITE_OK else { throw failure("JOURNAL_READ_FAILED") }
            bind(actionID, at: 1, to: stateStatement)
            let state = sqlite3_step(stateStatement) == SQLITE_ROW ? column(stateStatement, 0) : ""
            let dispatch = column(stateStatement, 1)
            sqlite3_finalize(stateStatement)
            if state == "reconciled_accepted" {
                try execute("COMMIT")
                try recoveryIndex?.resolve(actionID: actionID)
                return
            }
            guard state == "outcome_unknown" || (state.isEmpty && dispatch == "may_have_dispatched") else { throw DriverError(code: "JOURNAL_OUTCOME_NOT_UNKNOWN", message: "Only an unresolved browser action can be reconciled as accepted.") }
            try run("UPDATE actions SET state='reconciled_accepted',outcome='reconciled_accepted' WHERE action_id=?", values: [actionID])
            try insertEvent(actionID: actionID, requestID: requestID, episodeID: correlation.episodeID, attemptID: correlation.attemptID, type: "browser.action.reconciled", details: String(decoding: details, as: UTF8.self), timestamp: timestamp)
            try execute("COMMIT")
            try recoveryIndex?.resolve(actionID: actionID)
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func recent(limit: Int) throws -> [JournalRecord] {
        journalLock.lock(); defer { journalLock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT sequence,action_id,request_id,event_type,timestamp,details,event_id,run_id,session_id,episode_id,attempt_id,monotonic_ns,clock FROM events ORDER BY sequence DESC LIMIT ?", -1, &statement, nil) == SQLITE_OK else {
            throw failure("JOURNAL_READ_FAILED")
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int(statement, 1, Int32(max(1, min(limit, 500))))
        var records: [JournalRecord] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            records.append(JournalRecord(
                sequence: sqlite3_column_int64(statement, 0),
                eventID: column(statement, 6),
                runID: column(statement, 7),
                sessionID: column(statement, 8),
                episodeID: column(statement, 9),
                attemptID: column(statement, 10),
                actionID: column(statement, 1),
                requestID: column(statement, 2),
                eventType: column(statement, 3),
                timestamp: column(statement, 4),
                monotonicNS: column(statement, 11),
                clock: column(statement, 12),
                details: column(statement, 5)
            ))
        }
        return records
    }

    func episodeSummary(episodeID: String, limit: Int = 500) throws -> EpisodeSummary {
        journalLock.lock(); defer { journalLock.unlock() }
        let records = try recent(limit: min(500, max(1, limit))).filter { $0.episodeID == episodeID }
        var eventTypes: [String: Int] = [:]
        var outcomes: [String: Int] = [:]
        var actionIDs = Set<String>()
        var possibleDispatchIDs = Set<String>()
        var terminalOutcomes: [String: String] = [:]
        for record in records {
            eventTypes[record.eventType, default: 0] += 1
            actionIDs.insert(record.actionID)
            if record.eventType == "action.dispatch_possible" { possibleDispatchIDs.insert(record.actionID) }
            if record.eventType == "action.outcome_committed",
               let data = record.details.data(using: .utf8),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let outcome = object["outcome"] as? String {
                outcomes[outcome, default: 0] += 1
                terminalOutcomes[record.actionID] = outcome
            }
        }
        let uncertain = possibleDispatchIDs.contains { terminalOutcomes[$0] == nil || terminalOutcomes[$0] == "outcome_unknown" }
        return EpisodeSummary(episodeID: episodeID, eventCount: records.count, actionCount: actionIDs.count,
                              outcomeCounts: outcomes, eventTypes: eventTypes, hasUncertainDispatch: uncertain)
    }

    func recordArtifact(_ receipt: CaptureReceipt, requestID: String) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        let encoded = try JSONEncoder.sorted.encode(receipt)
        let object = (try JSONSerialization.jsonObject(with: encoded) as? [String: Any]) ?? [:]
        let provenanceKeys = ["kind", "bundle_id", "pid", "process_start_time_ns", "window_id", "window_frame", "display_topology", "capture_started_uptime_ns", "capture_finished_uptime_ns", "duration_ms"]
        let provenance = object.filter { provenanceKeys.contains($0.key) }
        let provenanceData = try JSONSerialization.data(withJSONObject: provenance, options: [.sortedKeys])
        try run("INSERT INTO artifacts(artifact_id,request_id,path,mime_type,width,height,sha256,created_at,provenance_json) VALUES(?,?,?,?,?,?,?,?,?)", values: [receipt.artifactID, requestID, receipt.path, receipt.mimeType, String(receipt.width), String(receipt.height), receipt.sha256, receipt.createdAt, String(decoding: provenanceData, as: UTF8.self)])
    }

    func recordBrowserDownload(_ receipt: [String: Any], requestID: String) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        guard let id = receipt["artifact_id"] as? String, let path = receipt["path"] as? String,
              let hash = receipt["sha256"] as? String, let target = receipt["target_id"] as? String,
              let size = receipt["size_bytes"] as? NSNumber else { throw failure("ARTIFACT_RECEIPT_INVALID") }
        let provenance = try JSONSerialization.data(withJSONObject: ["kind": "browser_download", "target_id": target, "size_bytes": size.stringValue, "ownership": "created_output", "redaction": "none"], options: [.sortedKeys])
        try run("INSERT INTO artifacts(artifact_id,request_id,path,mime_type,width,height,sha256,created_at,provenance_json) VALUES(?,?,?,?,?,?,?,?,?)", values: [id, requestID, path, "application/octet-stream", "0", "0", hash, ISO8601DateFormatter().string(from: Date()), String(decoding: provenance, as: UTF8.self)])
    }

    func artifactManifest(limit: Int = 100) throws -> [ArtifactManifestRecord] {
        journalLock.lock(); defer { journalLock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT artifact_id,request_id,path,mime_type,width,height,sha256,created_at,provenance_json FROM artifacts ORDER BY created_at DESC LIMIT ?", -1, &statement, nil) == SQLITE_OK else { throw failure("JOURNAL_READ_FAILED") }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int(statement, 1, Int32(max(1, min(limit, 500))))
        var records: [ArtifactManifestRecord] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            records.append(ArtifactManifestRecord(artifactID: column(statement, 0), requestID: column(statement, 1), path: column(statement, 2), mimeType: column(statement, 3), width: Int(column(statement, 4)) ?? 0, height: Int(column(statement, 5)) ?? 0, sha256: column(statement, 6), createdAt: column(statement, 7), provenanceJSON: column(statement, 8)))
        }
        return records
    }

    func save(_ observation: Observation) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        let flattened = flatten(observation.elements)
        let data = try JSONEncoder.sorted.encode(flattened)
        let json = String(decoding: data, as: UTF8.self)
        let timestamp = ISO8601DateFormatter().string(from: Date())
        try run(
            "INSERT OR REPLACE INTO snapshots(snapshot_id,bundle_id,pid,process_start_time_ns,window_title,created_at,elements_json) VALUES(?,?,?,?,?,?,?)",
            values: [observation.snapshotID, observation.process.bundleID ?? "", String(observation.process.pid), observation.process.startTimeNS ?? "", observation.windowTitle.map(keyedFingerprint) ?? "", timestamp, json]
        )
        try prune()
    }

    func validate(ref: String, snapshotID: String, target: Target) throws -> Bool {
        journalLock.lock(); defer { journalLock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT bundle_id,pid,process_start_time_ns,window_title,created_at,elements_json FROM snapshots WHERE snapshot_id=?", -1, &statement, nil) == SQLITE_OK else {
            throw failure("JOURNAL_READ_FAILED")
        }
        defer { sqlite3_finalize(statement) }
        bind(snapshotID, at: 1, to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else { return false }
        guard column(statement, 0) == target.bundleID,
              target.pid == nil || Int32(column(statement, 1)) == target.pid,
              target.processStartTimeNS == column(statement, 2),
              target.windowTitle == nil || column(statement, 3) == keyedFingerprint(target.windowTitle!) else { return false }
        let date = ISO8601DateFormatter().date(from: column(statement, 4)) ?? .distantPast
        guard Date().timeIntervalSince(date) <= 30 else { return false }
        guard ref.hasPrefix(snapshotID + ":") else { return false }
        let path = String(ref.dropFirst(snapshotID.count + 1))
        let data = Data(column(statement, 5).utf8)
        let elements = try JSONDecoder().decode([SnapshotElement].self, from: data)
        guard let element = elements.first(where: { $0.path == path }) else { return false }
        return (target.expectedRole == nil || element.role == target.expectedRole)
            && element.titleFingerprint == target.expectedTitle.map { keyedFingerprint($0) }
            && element.identifierFingerprint == target.expectedIdentifier.map { keyedFingerprint($0) }
    }

    private func insertEvent(actionID: String, requestID: String, episodeID: String, attemptID: String, type: String, details: String, timestamp: String) throws {
        let monotonic = String(DispatchTime.now().uptimeNanoseconds)
        try run("INSERT INTO events(action_id,request_id,event_type,timestamp,details,event_id,run_id,session_id,episode_id,attempt_id,monotonic_ns,clock) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)", values: [actionID, requestID, type, timestamp, details, UUID().uuidString.lowercased(), RuntimeCorrelation.runID, RuntimeCorrelation.sessionID, episodeID, attemptID, monotonic, "dispatch_uptime"])
    }

    private func actionCorrelation(actionID: String) throws -> (episodeID: String, attemptID: String) {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT episode_id,attempt_id FROM actions WHERE action_id=?", -1, &statement, nil) == SQLITE_OK else { throw failure("JOURNAL_READ_FAILED") }
        defer { sqlite3_finalize(statement) }
        bind(actionID, at: 1, to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else { throw DriverError(code: "JOURNAL_ACTION_MISSING", message: "The action intent is missing from the journal.") }
        return (column(statement, 0), column(statement, 1))
    }

    private func migrateCorrelationColumns() throws {
        let columns: [(String, String)] = [
            ("actions", "run_id TEXT NOT NULL DEFAULT 'legacy'"), ("actions", "session_id TEXT NOT NULL DEFAULT 'legacy'"),
            ("actions", "episode_id TEXT NOT NULL DEFAULT 'legacy'"), ("actions", "attempt_id TEXT NOT NULL DEFAULT 'legacy'"),
            ("events", "event_id TEXT NOT NULL DEFAULT ''"), ("events", "run_id TEXT NOT NULL DEFAULT 'legacy'"),
            ("events", "session_id TEXT NOT NULL DEFAULT 'legacy'"), ("events", "episode_id TEXT NOT NULL DEFAULT 'legacy'"),
            ("events", "attempt_id TEXT NOT NULL DEFAULT 'legacy'"), ("events", "monotonic_ns TEXT NOT NULL DEFAULT '0'"),
            ("events", "clock TEXT NOT NULL DEFAULT 'dispatch_uptime'"), ("artifacts", "provenance_json TEXT NOT NULL DEFAULT '{}'")
        ]
        for (table, definition) in columns {
            let name = definition.split(separator: " ").first.map(String.init) ?? ""
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, "PRAGMA table_info(\(table))", -1, &statement, nil) == SQLITE_OK else { throw failure("JOURNAL_MIGRATION_FAILED") }
            var found = false
            while sqlite3_step(statement) == SQLITE_ROW { if column(statement, 1) == name { found = true; break } }
            sqlite3_finalize(statement)
            if !found { try execute("ALTER TABLE \(table) ADD COLUMN \(definition)") }
        }
    }

    func existingResult(request: ActionRequest, encodedRequest: Data) throws -> ActionResult? {
        journalLock.lock(); defer { journalLock.unlock() }
        guard let existing = try lookup(key: request.idempotencyKey) else { return nil }
        let fingerprint = keyedFingerprint(encodedRequest)
        guard existing.fingerprint == fingerprint else {
            throw DriverError(code: "IDEMPOTENCY_CONFLICT", message: "The idempotency key was already used for a different request.")
        }
        return ActionResult(
            requestID: request.requestID,
            actionID: existing.actionID,
            dispatch: existing.dispatch,
            outcome: existing.outcome ?? "outcome_unknown",
            verification: existing.state == "verified" ? "satisfied" : "unknown",
            message: "This request key already exists. The action was not dispatched again."
        )
    }

    func lookupNativeReceipt(idempotencyKey: String, canonicalRequest: Data,
                             requestID: String) throws -> NativeReceiptReplayEnvelope? {
        journalLock.lock(); defer { journalLock.unlock() }
        guard !idempotencyKey.isEmpty, idempotencyKey.utf8.count <= 256,
              !requestID.isEmpty, requestID.utf8.count <= 128,
              !canonicalRequest.isEmpty, canonicalRequest.count <= 1_048_576 else {
            throw DriverError(code: "INVALID_REQUEST", message: "The native receipt lookup identity is invalid.")
        }
        let keyHash = keyedFingerprint("native-v2-idempotency:" + idempotencyKey)
        let fingerprint = keyedFingerprint(canonicalRequest)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database,
            "SELECT request_fingerprint,receipt_schema_version,receipt_json FROM native_receipts WHERE idempotency_key_hash=?",
            -1, &statement, nil) == SQLITE_OK else { throw failure("NATIVE_RECEIPT_READ_FAILED") }
        bind(keyHash, at: 1, to: statement)
        let step = sqlite3_step(statement)
        if step == SQLITE_ROW {
            let savedFingerprint = column(statement, 0)
            let version = sqlite3_column_int(statement, 1)
            let encoded = Data(column(statement, 2).utf8)
            sqlite3_finalize(statement)
            guard savedFingerprint == fingerprint else {
                throw DriverError(code: "IDEMPOTENCY_CONFLICT", message: "The native idempotency key was used for a different semantic request.")
            }
            guard version == 1, let receipt = try? JSONDecoder().decode(NativeStoredReceipt.self, from: encoded) else {
                throw DriverError(code: "NATIVE_RECEIPT_VERSION_UNSUPPORTED", message: "The saved native receipt cannot be read safely.")
            }
            return NativeReceiptReplayEnvelope(requestID: requestID, receipt: receipt)
        }
        sqlite3_finalize(statement)
        guard step == SQLITE_DONE else { throw failure("NATIVE_RECEIPT_READ_FAILED") }

        // Older action rows may contain only the dispatch/outcome strings. Return those facts
        // explicitly as incomplete when their semantic fingerprint matches; never synthesize a
        // v2 receipt from fields that were not persisted.
        if let legacy = try lookup(key: idempotencyKey) {
            guard legacy.fingerprint == fingerprint else {
                throw DriverError(code: "IDEMPOTENCY_CONFLICT", message: "The native idempotency key was used by a legacy request with a different fingerprint.")
            }
            let summary = NativeLegacyReceiptSummary(state: legacy.state, dispatch: legacy.dispatch, outcome: legacy.outcome)
            return NativeReceiptReplayEnvelope(requestID: requestID, legacy: summary)
        }
        return nil
    }

    func storeNativeReceipt(idempotencyKey: String, canonicalRequest: Data, receipt: NativeDispatchReceipt,
                            currentVerification: NativeVerification?, currentEvidenceIDs: [String]) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        guard !idempotencyKey.isEmpty, idempotencyKey.utf8.count <= 256,
              !canonicalRequest.isEmpty, canonicalRequest.count <= 1_048_576,
              currentEvidenceIDs.count <= 64, currentEvidenceIDs.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128 }) else {
            throw DriverError(code: "INVALID_REQUEST", message: "The native receipt fields exceed their bounds.")
        }
        let keyHash = keyedFingerprint("native-v2-idempotency:" + idempotencyKey)
        let fingerprint = keyedFingerprint(canonicalRequest)
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let value = NativeStoredReceipt(historicalDispatchReceipt: receipt,
            currentVerification: currentVerification, currentEvidenceIDs: currentEvidenceIDs,
            createdAt: timestamp, updatedAt: timestamp)
        let encoded = try JSONEncoder.sorted.encode(value)
        guard encoded.count <= 65_536 else { throw DriverError(code: "NATIVE_RECEIPT_TOO_LARGE", message: "The native receipt exceeds its storage bound.") }
        let legacy = try lookup(key: idempotencyKey)
        if let legacy {
            guard legacy.fingerprint == fingerprint else {
                throw DriverError(code: "IDEMPOTENCY_CONFLICT", message: "The native idempotency key was used by a different legacy request.")
            }
            throw DriverError(code: "NATIVE_RECEIPT_LEGACY_INCOMPLETE", message: "A legacy action already owns this key; its incomplete receipt cannot be replaced.")
        }
        if faultPoints.contains(.beforeNativeReceiptCommit) { throw DriverError(code: "JOURNAL_INJECTED_FAILURE", message: "Injected failure before native receipt transaction.") }
        try execute("BEGIN IMMEDIATE")
        do {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, "SELECT request_fingerprint,receipt_json FROM native_receipts WHERE idempotency_key_hash=?", -1, &statement, nil) == SQLITE_OK else {
                throw failure("NATIVE_RECEIPT_READ_FAILED")
            }
            bind(keyHash, at: 1, to: statement)
            let step = sqlite3_step(statement)
            if step == SQLITE_ROW {
                let existingFingerprint = column(statement, 0)
                let existingReceipt = column(statement, 1)
                sqlite3_finalize(statement)
                guard existingFingerprint == fingerprint else {
                    throw DriverError(code: "IDEMPOTENCY_CONFLICT", message: "The native idempotency key was used for a different semantic request.")
                }
                let sameHistoricalReceipt: Bool
                if let stored = try? JSONDecoder().decode(NativeStoredReceipt.self, from: Data(existingReceipt.utf8)),
                   let storedBytes = try? JSONEncoder.sorted.encode(stored.historicalDispatchReceipt),
                   let requestedBytes = try? JSONEncoder.sorted.encode(receipt) {
                    sameHistoricalReceipt = storedBytes == requestedBytes
                } else { sameHistoricalReceipt = false }
                guard sameHistoricalReceipt else {
                    throw DriverError(code: "NATIVE_RECEIPT_IMMUTABLE", message: "An original native dispatch receipt cannot be replaced.")
                }
                try execute("COMMIT")
                return
            }
            sqlite3_finalize(statement)
            guard step == SQLITE_DONE else { throw failure("NATIVE_RECEIPT_READ_FAILED") }
            try run("INSERT INTO native_receipts(idempotency_key_hash,request_fingerprint,receipt_schema_version,receipt_json,created_at,updated_at) VALUES(?,?,?,?,?,?)",
                values: [keyHash, fingerprint, "1", String(decoding: encoded, as: UTF8.self), timestamp, timestamp])
            try execute("COMMIT")
            if faultPoints.contains(.afterNativeReceiptCommit) { throw DriverError(code: "JOURNAL_INJECTED_FAILURE", message: "Injected failure after native receipt commit.") }
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func updateNativeReceiptVerification(idempotencyKey: String, canonicalRequest: Data,
                                         currentVerification: NativeVerification,
                                         currentEvidenceIDs: [String]) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        guard !idempotencyKey.isEmpty, idempotencyKey.utf8.count <= 256,
              !canonicalRequest.isEmpty, canonicalRequest.count <= 1_048_576,
              currentEvidenceIDs.count <= 64, currentEvidenceIDs.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128 }) else {
            throw DriverError(code: "INVALID_REQUEST", message: "The native verification fields exceed their bounds.")
        }
        let keyHash = keyedFingerprint("native-v2-idempotency:" + idempotencyKey)
        let fingerprint = keyedFingerprint(canonicalRequest)
        try execute("BEGIN IMMEDIATE")
        do {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, "SELECT request_fingerprint,receipt_schema_version,receipt_json FROM native_receipts WHERE idempotency_key_hash=?", -1, &statement, nil) == SQLITE_OK else {
                throw failure("NATIVE_RECEIPT_READ_FAILED")
            }
            bind(keyHash, at: 1, to: statement)
            let step = sqlite3_step(statement)
            guard step == SQLITE_ROW else {
                sqlite3_finalize(statement)
                throw DriverError(code: "NATIVE_RECEIPT_MISSING", message: "No stored native dispatch receipt exists for this request.")
            }
            let savedFingerprint = column(statement, 0)
            let version = sqlite3_column_int(statement, 1)
            let bytes = Data(column(statement, 2).utf8)
            sqlite3_finalize(statement)
            guard savedFingerprint == fingerprint else {
                throw DriverError(code: "IDEMPOTENCY_CONFLICT", message: "The native idempotency key was used for a different semantic request.")
            }
            guard version == 1, let old = try? JSONDecoder().decode(NativeStoredReceipt.self, from: bytes) else {
                throw DriverError(code: "NATIVE_RECEIPT_VERSION_UNSUPPORTED", message: "The saved native receipt cannot be updated safely.")
            }
            let now = ISO8601DateFormatter().string(from: Date())
            let updated = NativeStoredReceipt(historicalDispatchReceipt: old.historicalDispatchReceipt,
                currentVerification: currentVerification, currentEvidenceIDs: currentEvidenceIDs,
                createdAt: old.createdAt, updatedAt: now)
            let encoded = try JSONEncoder.sorted.encode(updated)
            guard encoded.count <= 65_536 else { throw DriverError(code: "NATIVE_RECEIPT_TOO_LARGE", message: "The native receipt exceeds its storage bound.") }
            try run("UPDATE native_receipts SET receipt_json=?,updated_at=? WHERE idempotency_key_hash=? AND request_fingerprint=?",
                values: [String(decoding: encoded, as: UTF8.self), now, keyHash, fingerprint])
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func migrateNativeReceipts() throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try execute("""
                CREATE TABLE IF NOT EXISTS native_receipts (
                    idempotency_key_hash TEXT PRIMARY KEY,
                    request_fingerprint TEXT NOT NULL,
                    receipt_schema_version INTEGER NOT NULL,
                    receipt_json TEXT NOT NULL,
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS native_receipt_migrations (
                    version INTEGER PRIMARY KEY,
                    applied_at TEXT NOT NULL
                );
                INSERT OR IGNORE INTO native_receipt_migrations(version,applied_at) VALUES(1,'2026-10-16');
                """)
            if faultPoints.contains(.duringNativeReceiptMigration) {
                throw DriverError(code: "JOURNAL_INJECTED_FAILURE", message: "Injected transactional migration failure.")
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw DriverError(code: "NATIVE_RECEIPT_MIGRATION_FAILED", message: "The transactional native receipt migration failed; existing journal records and keys were preserved.")
        }
    }

    func beginNativeAction(actionID: String, idempotencyKey: String, canonicalRequest: Data,
                           leaseEpoch: String, workerEpoch: UInt64, deadlineNanoseconds: UInt64) throws -> String {
        try NativeFaultHooks.pause("before_intent", actionID: actionID)
        let fingerprint = try beginNativeActionLocked(actionID: actionID, idempotencyKey: idempotencyKey,
            canonicalRequest: canonicalRequest, leaseEpoch: leaseEpoch, workerEpoch: workerEpoch,
            deadlineNanoseconds: deadlineNanoseconds)
        try NativeFaultHooks.pause("after_intent", actionID: actionID)
        return fingerprint
    }

    private func beginNativeActionLocked(actionID: String, idempotencyKey: String, canonicalRequest: Data,
                           leaseEpoch: String, workerEpoch: UInt64, deadlineNanoseconds: UInt64) throws -> String {
        journalLock.lock(); defer { journalLock.unlock() }
        guard !actionID.isEmpty, actionID.utf8.count <= 128, !idempotencyKey.isEmpty, idempotencyKey.utf8.count <= 256,
              !canonicalRequest.isEmpty, canonicalRequest.count <= 1_048_576,
              !leaseEpoch.isEmpty, (self.leaseEpoch == nil || leaseEpoch == self.leaseEpoch), workerEpoch > 0,
              deadlineNanoseconds > DispatchTime.now().uptimeNanoseconds,
              let recoveryIndex else {
            throw DriverError(code: "ACTION_NOT_READY", message: "The native action lacks a current durable desktop lease and recovery index.")
        }
        let fingerprint = keyedFingerprint(canonicalRequest)
        let idempotencyKeyHash = keyedFingerprint("native-v2-idempotency:" + idempotencyKey)
        let timestamp = ISO8601DateFormatter().string(from: Date())
        var stage = NativeActionStage.received
        var transitions: [NativeActionStage] = [stage]
        for event in [NativeActionEvent.admit, .commitIntent, .ready] {
            stage = try NativeActionStateReducer.reduce(stage, event: event)
            transitions.append(stage)
        }
        if faultPoints.contains(.beforeNativeIntentCommit) { throw failure("JOURNAL_INJECTED_FAILURE") }
        try execute("BEGIN IMMEDIATE")
        do {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, "SELECT request_fingerprint FROM native_action_runs WHERE idempotency_key_hash=?", -1, &statement, nil) == SQLITE_OK else {
                throw failure("NATIVE_ACTION_READ_FAILED")
            }
            bind(idempotencyKeyHash, at: 1, to: statement)
            let previous = sqlite3_step(statement)
            let previousFingerprint = previous == SQLITE_ROW ? column(statement, 0) : ""
            sqlite3_finalize(statement)
            if previous == SQLITE_ROW {
                guard previousFingerprint == fingerprint else {
                    throw DriverError(code: "IDEMPOTENCY_CONFLICT", message: "The native action key was used for a different request.")
                }
                throw DriverError(code: "NATIVE_ACTION_RECOVERY_REQUIRED", message: "This native action already has a durable dispatch history and cannot be admitted again.")
            }
            guard previous == SQLITE_DONE else { throw failure("NATIVE_ACTION_READ_FAILED") }
            try run("INSERT INTO native_action_runs(action_id,idempotency_key_hash,request_fingerprint,lease_epoch,worker_epoch,deadline_ns,stage,created_at,updated_at) VALUES(?,?,?,?,?,?,?,?,?)",
                values: [actionID, idempotencyKeyHash, fingerprint, leaseEpoch, String(workerEpoch), String(deadlineNanoseconds), stage.rawValue, timestamp, timestamp])
            for item in transitions {
                try run("INSERT INTO native_action_events(action_id,stage,created_at,details_json) VALUES(?,?,?,?)",
                    values: [actionID, item.rawValue, timestamp, "{}"])
            }
            try execute("COMMIT")
            try recoveryIndex.register(actionID: actionID, journalDirectory: directory, leaseEpoch: leaseEpoch)
            if faultPoints.contains(.afterNativeIntentCommit) { throw failure("JOURNAL_INJECTED_FAILURE") }
            return fingerprint
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func commitNativeDispatchPermit(_ permit: NativeDispatchPermit) throws {
        try NativeFaultHooks.pause("before_permit", actionID: permit.actionID)
        try commitNativeDispatchPermitLocked(permit)
        try NativeFaultHooks.pause("after_permit", actionID: permit.actionID)
    }

    private func commitNativeDispatchPermitLocked(_ permit: NativeDispatchPermit) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        guard !permit.permitID.isEmpty, permit.permitID.utf8.count <= 128,
              !permit.actionID.isEmpty, permit.actionID.utf8.count <= 128,
              permit.requestFingerprint.utf8.count == 64, !permit.leaseEpoch.isEmpty,
              permit.workerEpoch > 0, permit.deadlineNanoseconds > DispatchTime.now().uptimeNanoseconds else {
            throw DriverError(code: "DISPATCH_PERMIT_INVALID", message: "The native one-use dispatch permit is invalid or expired.")
        }
        if faultPoints.contains(.beforeNativePermitCommit) { throw DriverError(code: "JOURNAL_INJECTED_FAILURE", message: "Injected failure before native permit transaction.") }
        let now = ISO8601DateFormatter().string(from: Date())
        try execute("BEGIN IMMEDIATE")
        do {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, "SELECT request_fingerprint,lease_epoch,worker_epoch,deadline_ns,stage,permit_id FROM native_action_runs WHERE action_id=?", -1, &statement, nil) == SQLITE_OK else {
                throw failure("NATIVE_ACTION_READ_FAILED")
            }
            bind(permit.actionID, at: 1, to: statement)
            guard sqlite3_step(statement) == SQLITE_ROW else {
                sqlite3_finalize(statement)
                throw DriverError(code: "NATIVE_ACTION_MISSING", message: "The native action intent is missing.")
            }
            let fingerprint = column(statement, 0), lease = column(statement, 1), worker = column(statement, 2)
            let deadline = column(statement, 3), stage = column(statement, 4), existingPermit = column(statement, 5)
            sqlite3_finalize(statement)
            guard fingerprint == permit.requestFingerprint, lease == permit.leaseEpoch,
                  worker == String(permit.workerEpoch), deadline == String(permit.deadlineNanoseconds) else {
                throw DriverError(code: "DISPATCH_PERMIT_STALE", message: "The native one-use permit does not match its committed intent.")
            }
            guard stage == NativeActionStage.ready.rawValue, existingPermit.isEmpty else {
                throw DriverError(code: "DISPATCH_PERMIT_REUSED", message: "A native action permit can be committed only once.")
            }
            let nextStage = try NativeActionStateReducer.reduce(.ready, event: .markDispatchPossible)
            try run("INSERT INTO native_dispatch_permits(permit_id,action_id,lease_epoch,worker_epoch,deadline_ns,committed_at) VALUES(?,?,?,?,?,?)",
                values: [permit.permitID, permit.actionID, permit.leaseEpoch, String(permit.workerEpoch), String(permit.deadlineNanoseconds), now])
            try run("UPDATE native_action_runs SET stage=?,permit_id=?,updated_at=? WHERE action_id=?",
                values: [nextStage.rawValue, permit.permitID, now, permit.actionID])
            try run("INSERT INTO native_action_events(action_id,stage,created_at,details_json) VALUES(?,?,?,?)",
                values: [permit.actionID, nextStage.rawValue, now,
                    try String(decoding: JSONEncoder.sorted.encode(permit), as: UTF8.self)])
            try execute("COMMIT")
            if faultPoints.contains(.afterNativePermitCommit) { throw DriverError(code: "JOURNAL_INJECTED_FAILURE", message: "Injected failure after durable native permit commitment.") }
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func recordNativeDispatchReport(actionID: String, permit: NativeDispatchPermit,
                                    report: NativeAXActionReport) throws {
        try NativeFaultHooks.pause("before_receipt", actionID: actionID)
        try recordNativeDispatchReportLocked(actionID: actionID, permit: permit, report: report)
        try NativeFaultHooks.pause("after_receipt", actionID: actionID)
    }

    private func recordNativeDispatchReportLocked(actionID: String, permit: NativeDispatchPermit,
                                    report: NativeAXActionReport) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        guard actionID == permit.actionID, (0...64).contains(report.emittedUnits),
              report.evidenceIDs.count <= 64,
              report.evidenceIDs.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128 }),
              (report.message?.count ?? 0) <= 1024,
              (report.dispatch != .notDispatched || report.emittedUnits == 0),
              (report.dispatch != .dispatched || report.emittedUnits > 0),
              (report.outcome != .alreadySatisfied || (report.dispatch == .notDispatched && report.verification == .verified)) else {
            throw DriverError(code: "DISPATCH_REPORT_INVALID", message: "The worker report has inconsistent dispatch facts or exceeds its bounds.")
        }
        let encoded = try JSONEncoder.sorted.encode(report)
        guard encoded.count <= 16_384 else { throw DriverError(code: "DISPATCH_REPORT_INVALID", message: "The worker report exceeds its bound.") }
        let reportJSON = String(decoding: encoded, as: UTF8.self)
        let timestamp = ISO8601DateFormatter().string(from: Date())
        if faultPoints.contains(.beforeNativeReportCommit) { throw DriverError(code: "JOURNAL_INJECTED_FAILURE", message: "Injected failure before native report transaction.") }
        try execute("BEGIN IMMEDIATE")
        do {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, "SELECT stage,permit_id,worker_epoch,lease_epoch,report_json,request_fingerprint,deadline_ns FROM native_action_runs WHERE action_id=?", -1, &statement, nil) == SQLITE_OK else {
                throw failure("NATIVE_ACTION_READ_FAILED")
            }
            bind(actionID, at: 1, to: statement)
            guard sqlite3_step(statement) == SQLITE_ROW else {
                sqlite3_finalize(statement)
                throw DriverError(code: "NATIVE_ACTION_MISSING", message: "The native action intent is missing.")
            }
            let stage = column(statement, 0), permitID = column(statement, 1), worker = column(statement, 2)
            let lease = column(statement, 3), priorReport = column(statement, 4)
            let fingerprint = column(statement, 5), deadline = column(statement, 6)
            sqlite3_finalize(statement)
            guard permitID == permit.permitID, worker == String(permit.workerEpoch), lease == permit.leaseEpoch,
                  fingerprint == permit.requestFingerprint, deadline == String(permit.deadlineNanoseconds) else {
                throw DriverError(code: "DISPATCH_REPORT_INVALID", message: "The worker report is not bound to the committed permit.")
            }
            if !priorReport.isEmpty {
                guard priorReport == reportJSON else { throw DriverError(code: "DISPATCH_REPORT_CONFLICT", message: "A conflicting terminal worker report cannot replace the first report.") }
                try execute("COMMIT")
                return
            }
            guard stage == NativeActionStage.dispatchPossible.rawValue else {
                throw DriverError(code: "DISPATCH_REPORT_INVALID", message: "The action is not awaiting a worker dispatch report.")
            }
            let nextStage = try NativeActionStateReducer.reduce(.dispatchPossible,
                event: report.dispatch == .unknown || report.outcome == .unknown ? .workerUnknown : .workerReport)
            try run("UPDATE native_action_runs SET stage=?,report_json=?,updated_at=? WHERE action_id=?",
                values: [nextStage.rawValue,
                    reportJSON, timestamp, actionID])
            try run("INSERT INTO native_action_events(action_id,stage,created_at,details_json) VALUES(?,?,?,?)",
                values: [actionID, nextStage.rawValue, timestamp, reportJSON])
            try execute("COMMIT")
            if faultPoints.contains(.afterNativeReportCommit) { throw DriverError(code: "JOURNAL_INJECTED_FAILURE", message: "Injected failure after native report commit.") }
            if (report.dispatch == .notDispatched || report.dispatch == .dispatched), report.outcome != .unknown,
               report.cleanup == .complete || report.cleanup == .notRequired { try recoveryIndex?.resolve(actionID: actionID) }
        } catch {
            try? execute("ROLLBACK")
            if (error as? DriverError)?.code == "DISPATCH_REPORT_CONFLICT" {
                try? run("INSERT INTO native_action_events(action_id,stage,created_at,details_json) VALUES(?,?,?,?)",
                    values: [actionID, "conflicting_report_rejected", timestamp, reportJSON])
            }
            throw error
        }
    }

    func recordNativeInputCancellationEnqueued(actionID: String, controlRequestID: String) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        let details = try JSONEncoder.sorted.encode(["control_request_id": controlRequestID, "acknowledgement": "emitter_stop_enqueued"])
        try run("INSERT INTO native_action_events(action_id,stage,created_at,details_json) VALUES(?,?,?,?)",
            values: [actionID, "input_cancel_enqueued", ISO8601DateFormatter().string(from: Date()), String(decoding: details, as: UTF8.self)])
    }

    func refuseNativeAction(actionID: String, reason: String) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        guard !actionID.isEmpty, actionID.utf8.count <= 128 else { throw DriverError(code: "INVALID_REQUEST", message: "The native action ID is invalid.") }
        let timestamp = ISO8601DateFormatter().string(from: Date())
        try execute("BEGIN IMMEDIATE")
        do {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, "SELECT stage,permit_id FROM native_action_runs WHERE action_id=?", -1, &statement, nil) == SQLITE_OK else {
                throw failure("NATIVE_ACTION_READ_FAILED")
            }
            bind(actionID, at: 1, to: statement)
            guard sqlite3_step(statement) == SQLITE_ROW else {
                sqlite3_finalize(statement)
                throw DriverError(code: "NATIVE_ACTION_MISSING", message: "The native action intent is missing.")
            }
            let current = NativeActionStage(rawValue: column(statement, 0))
            let permitID = column(statement, 1)
            sqlite3_finalize(statement)
            guard permitID.isEmpty, let current else {
                throw NativeActionStateError.sideEffectAlreadyPossible
            }
            let next = try NativeActionStateReducer.reduce(current, event: .refuse)
            let details = try JSONEncoder.sorted.encode(["reason": String(reason.prefix(256))])
            try run("UPDATE native_action_runs SET stage=?,updated_at=? WHERE action_id=?",
                values: [next.rawValue, timestamp, actionID])
            try run("INSERT INTO native_action_events(action_id,stage,created_at,details_json) VALUES(?,?,?,?)",
                values: [actionID, next.rawValue, timestamp, String(decoding: details, as: UTF8.self)])
            try execute("COMMIT")
            try recoveryIndex?.resolve(actionID: actionID)
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    /// Returns true when cancellation revoked the action before a permit could reach the worker.
    /// False means dispatch was already possible and a control-lane cancellation is required.
    func revokeNativeActionBeforeDispatch(actionID: String) throws -> Bool {
        journalLock.lock(); defer { journalLock.unlock() }
        let timestamp = ISO8601DateFormatter().string(from: Date())
        try execute("BEGIN IMMEDIATE")
        do {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, "SELECT stage,permit_id FROM native_action_runs WHERE action_id=?", -1, &statement, nil) == SQLITE_OK else {
                throw failure("NATIVE_ACTION_READ_FAILED")
            }
            bind(actionID, at: 1, to: statement)
            guard sqlite3_step(statement) == SQLITE_ROW else {
                sqlite3_finalize(statement)
                throw DriverError(code: "NATIVE_ACTION_MISSING", message: "The native action intent is missing.")
            }
            let stage = NativeActionStage(rawValue: column(statement, 0))
            let permitID = column(statement, 1)
            sqlite3_finalize(statement)
            guard let stage else { throw DriverError(code: "NATIVE_ACTION_STATE_INVALID", message: "The native action state is unknown.") }
            if stage == .ready && permitID.isEmpty {
                let next = try NativeActionStateReducer.reduce(stage, event: .refuse)
                try run("UPDATE native_action_runs SET stage=?,updated_at=? WHERE action_id=?",
                    values: [next.rawValue, timestamp, actionID])
                try run("INSERT INTO native_action_events(action_id,stage,created_at,details_json) VALUES(?,?,?,?)",
                    values: [actionID, next.rawValue, timestamp, "{\"reason\":\"cancelled_before_permit\"}"])
                try execute("COMMIT")
                try recoveryIndex?.resolve(actionID: actionID)
                return true
            }
            try execute("COMMIT")
            return false
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func recordNativeCancellationRequested(actionID: String, targetRequestID: String,
                                           controlRequestID: String) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        guard !actionID.isEmpty, actionID.utf8.count <= 128, !targetRequestID.isEmpty,
              targetRequestID.utf8.count <= 128, !controlRequestID.isEmpty, controlRequestID.utf8.count <= 128 else {
            throw DriverError(code: "INVALID_REQUEST", message: "The native cancellation identity is invalid.")
        }
        let timestamp = ISO8601DateFormatter().string(from: Date())
        try execute("BEGIN IMMEDIATE")
        do {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, "SELECT stage,permit_id FROM native_action_runs WHERE action_id=?", -1, &statement, nil) == SQLITE_OK else {
                throw failure("NATIVE_ACTION_READ_FAILED")
            }
            bind(actionID, at: 1, to: statement)
            guard sqlite3_step(statement) == SQLITE_ROW else {
                sqlite3_finalize(statement)
                throw DriverError(code: "NATIVE_ACTION_MISSING", message: "The native action intent is missing.")
            }
            let stage = column(statement, 0), permitID = column(statement, 1)
            sqlite3_finalize(statement)
            guard !permitID.isEmpty, stage == NativeActionStage.dispatchPossible.rawValue || stage == NativeActionStage.uncertain.rawValue else {
                throw DriverError(code: "CANCEL_NOT_APPLICABLE", message: "The action has no active dispatch permit to cancel.")
            }
            try run("INSERT INTO native_action_cancellations(control_request_id,action_id,target_request_id,requested_at,acknowledged,acknowledged_at) VALUES(?,?,?,?,NULL,NULL)",
                values: [controlRequestID, actionID, targetRequestID, timestamp])
            try run("INSERT INTO native_action_events(action_id,stage,created_at,details_json) VALUES(?,?,?,?)",
                values: [actionID, "cancellation_requested", timestamp,
                    try String(decoding: JSONEncoder.sorted.encode(NativeWorkerCancelPayload(targetRequestID: targetRequestID)), as: UTF8.self)])
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func recordNativeCancellationAcknowledgement(_ acknowledgement: NativeWorkerCancelAck) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        let timestamp = ISO8601DateFormatter().string(from: Date())
        try execute("BEGIN IMMEDIATE")
        do {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, "SELECT action_id,target_request_id,acknowledged FROM native_action_cancellations WHERE control_request_id=?", -1, &statement, nil) == SQLITE_OK else {
                throw failure("NATIVE_ACTION_READ_FAILED")
            }
            bind(acknowledgement.controlRequestID, at: 1, to: statement)
            guard sqlite3_step(statement) == SQLITE_ROW else {
                sqlite3_finalize(statement)
                throw DriverError(code: "CANCEL_REQUEST_MISSING", message: "The cancellation request was not durably recorded.")
            }
            let actionID = column(statement, 0), targetRequestID = column(statement, 1)
            let acknowledgementRecorded = sqlite3_column_type(statement, 2) != SQLITE_NULL
            let previousAcknowledgement = sqlite3_column_int(statement, 2) != 0
            sqlite3_finalize(statement)
            guard targetRequestID == acknowledgement.targetRequestID else {
                throw DriverError(code: "CANCEL_ACK_MISMATCH", message: "The cancellation acknowledgment does not match its request.")
            }
            if acknowledgementRecorded {
                guard previousAcknowledgement == acknowledgement.acknowledged else {
                    throw DriverError(code: "CANCEL_ACK_CONFLICT", message: "A conflicting cancellation acknowledgment cannot replace the first result.")
                }
            } else {
                try run("UPDATE native_action_cancellations SET acknowledged=?,acknowledged_at=? WHERE control_request_id=?",
                    values: [acknowledgement.acknowledged ? "1" : "0", timestamp, acknowledgement.controlRequestID])
                try run("INSERT INTO native_action_events(action_id,stage,created_at,details_json) VALUES(?,?,?,?)",
                    values: [actionID, acknowledgement.acknowledged ? "cancellation_acknowledged" : "cancellation_not_acknowledged",
                        timestamp, try String(decoding: JSONEncoder.sorted.encode(acknowledgement), as: UTF8.self)])
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func migrateNativeActions() throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try execute("""
                CREATE TABLE IF NOT EXISTS native_action_runs (
                    action_id TEXT PRIMARY KEY,
                    idempotency_key_hash TEXT NOT NULL UNIQUE,
                    request_fingerprint TEXT NOT NULL,
                    lease_epoch TEXT NOT NULL,
                    worker_epoch TEXT NOT NULL,
                    deadline_ns TEXT NOT NULL,
                    stage TEXT NOT NULL,
                    permit_id TEXT UNIQUE,
                    report_json TEXT,
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS native_dispatch_permits (
                    permit_id TEXT PRIMARY KEY,
                    action_id TEXT NOT NULL UNIQUE,
                    lease_epoch TEXT NOT NULL,
                    worker_epoch TEXT NOT NULL,
                    deadline_ns TEXT NOT NULL,
                    committed_at TEXT NOT NULL,
                    FOREIGN KEY(action_id) REFERENCES native_action_runs(action_id)
                );
                CREATE TABLE IF NOT EXISTS native_action_events (
                    sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                    action_id TEXT NOT NULL,
                    stage TEXT NOT NULL,
                    created_at TEXT NOT NULL,
                    details_json TEXT NOT NULL,
                    FOREIGN KEY(action_id) REFERENCES native_action_runs(action_id)
                );
                """)
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw DriverError(code: "NATIVE_ACTION_MIGRATION_FAILED", message: "The transactional native action-state migration failed; existing journal records and keys were preserved.")
        }
    }

    func recordNativeClipboardOwnership(actionID: String, metadata: NativeClipboardJournalMetadata,
                                        stage: String) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        let allowed = Set(["prepared", "written", "restored", "ownership_changed", "restore_failed", "unresolved", "abandoned_before_write"])
        guard !actionID.isEmpty, actionID.utf8.count <= 128,
              !metadata.ownershipID.isEmpty, metadata.ownershipID.utf8.count <= 128,
              !metadata.payloadIntentID.isEmpty, metadata.payloadIntentID.utf8.count <= 128, allowed.contains(stage),
              metadata.originalRepresentationTypes.count <= 32,
              metadata.writtenRepresentationTypes.count <= 8,
              (stage == "prepared" || stage == "abandoned_before_write" || (stage == "unresolved" && metadata.ownedChangeCount == nil)) == (metadata.ownedChangeCount == nil) else {
            throw DriverError(code: "CLIPBOARD_OWNERSHIP_INVALID", message: "Clipboard ownership metadata is invalid or contains an invalid stage.")
        }
        let encoded = try String(decoding: JSONEncoder.sorted.encode(metadata), as: UTF8.self)
        let timestamp = ISO8601DateFormatter().string(from: Date())
        try execute("BEGIN IMMEDIATE")
        do {
            var actionStatement: OpaquePointer?
            guard sqlite3_prepare_v2(database, "SELECT 1 FROM native_action_runs WHERE action_id=?", -1, &actionStatement, nil) == SQLITE_OK else {
                throw failure("CLIPBOARD_OWNERSHIP_READ_FAILED")
            }
            bind(actionID, at: 1, to: actionStatement)
            let actionExists = sqlite3_step(actionStatement) == SQLITE_ROW
            sqlite3_finalize(actionStatement)
            guard actionExists else { throw DriverError(code: "CLIPBOARD_OWNERSHIP_INVALID", message: "Clipboard ownership must refer to a durable native action.") }

            var priorStatement: OpaquePointer?
            guard sqlite3_prepare_v2(database, "SELECT stage,action_id,metadata_json FROM native_clipboard_events WHERE ownership_id=? ORDER BY sequence DESC LIMIT 1", -1, &priorStatement, nil) == SQLITE_OK else {
                throw failure("CLIPBOARD_OWNERSHIP_READ_FAILED")
            }
            bind(metadata.ownershipID, at: 1, to: priorStatement)
            let priorStep = sqlite3_step(priorStatement)
            let prior = priorStep == SQLITE_ROW ? column(priorStatement, 0) : nil
            let priorAction = priorStep == SQLITE_ROW ? column(priorStatement, 1) : nil
            let priorMetadataJSON = priorStep == SQLITE_ROW ? column(priorStatement, 2) : nil
            sqlite3_finalize(priorStatement)
            if let priorMetadataJSON,
               let priorMetadata = try? JSONDecoder().decode(NativeClipboardJournalMetadata.self, from: Data(priorMetadataJSON.utf8)) {
                guard priorAction == actionID, priorMetadata.ownershipID == metadata.ownershipID,
                      priorMetadata.originalChangeCount == metadata.originalChangeCount,
                      priorMetadata.originalRepresentationTypes == metadata.originalRepresentationTypes,
                      priorMetadata.writtenRepresentationTypes == metadata.writtenRepresentationTypes,
                      priorMetadata.payloadIntentID == metadata.payloadIntentID else {
                    throw DriverError(code: "CLIPBOARD_OWNERSHIP_CONFLICT", message: "Clipboard ownership metadata changed across its journal stages.")
                }
            } else if prior != nil {
                throw DriverError(code: "CLIPBOARD_OWNERSHIP_INVALID", message: "Prior clipboard ownership metadata is malformed.")
            }
            let validTransition: Bool
            switch (prior, stage) {
            case (nil, "prepared"), ("prepared", "written"), ("prepared", "unresolved"), ("prepared", "abandoned_before_write"),
                 ("written", "restored"), ("written", "ownership_changed"),
                 ("written", "restore_failed"), ("written", "unresolved"): validTransition = true
            default: validTransition = false
            }
            guard validTransition else { throw DriverError(code: "CLIPBOARD_OWNERSHIP_CONFLICT", message: "Clipboard ownership stage cannot replace or skip prior evidence.") }
            try run("INSERT INTO native_clipboard_events(action_id,ownership_id,stage,metadata_json,created_at) VALUES(?,?,?,?,?)",
                values: [actionID, metadata.ownershipID, stage, encoded, timestamp])
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func migrateNativeClipboard() throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try execute("""
                CREATE TABLE IF NOT EXISTS native_clipboard_events (
                    sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                    action_id TEXT NOT NULL,
                    ownership_id TEXT NOT NULL,
                    stage TEXT NOT NULL,
                    metadata_json TEXT NOT NULL,
                    created_at TEXT NOT NULL,
                    FOREIGN KEY(action_id) REFERENCES native_action_runs(action_id)
                );
                CREATE INDEX IF NOT EXISTS native_clipboard_ownership_index
                    ON native_clipboard_events(ownership_id, sequence);
                """)
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw DriverError(code: "CLIPBOARD_OWNERSHIP_MIGRATION_FAILED", message: "The clipboard ownership migration failed; existing journal records were preserved.")
        }
    }

    private func migrateNativeCancellations() throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try execute("""
                CREATE TABLE IF NOT EXISTS native_action_cancellations (
                    control_request_id TEXT PRIMARY KEY,
                    action_id TEXT NOT NULL,
                    target_request_id TEXT NOT NULL,
                    requested_at TEXT NOT NULL,
                    acknowledged INTEGER,
                    acknowledged_at TEXT,
                    FOREIGN KEY(action_id) REFERENCES native_action_runs(action_id)
                );
                CREATE TABLE IF NOT EXISTS native_action_targets (
                    action_id TEXT PRIMARY KEY REFERENCES native_action_runs(action_id),
                    target_identity TEXT NOT NULL,
                    process_identity TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS native_trusted_evidence (
                    action_id TEXT NOT NULL REFERENCES native_action_runs(action_id),
                    evidence_ids TEXT NOT NULL,
                    evidence_json TEXT NOT NULL,
                    PRIMARY KEY(action_id,evidence_ids)
                );
                CREATE TABLE IF NOT EXISTS native_reconciliations (
                    sequence INTEGER PRIMARY KEY AUTOINCREMENT,
                    action_id TEXT NOT NULL,
                    evidence_digest TEXT NOT NULL,
                    entry_json TEXT NOT NULL,
                    created_at TEXT NOT NULL,
                    UNIQUE(action_id,evidence_digest),
                    FOREIGN KEY(action_id) REFERENCES native_action_runs(action_id)
                );
                """)
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw DriverError(code: "NATIVE_CANCELLATION_MIGRATION_FAILED", message: "The transactional native cancellation migration failed; existing journal records and keys were preserved.")
        }
    }

    struct NativeActionReconciliationIdentity {
        let actionID: String
        let requestFingerprint: String
        let stage: String
        let permitID: String
        let workerEpoch: UInt64
        let targetIdentity: String
        let processIdentity: String
    }

    func nativeActionIdentity(actionID: String) throws -> NativeActionReconciliationIdentity {
        journalLock.lock(); defer { journalLock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, """
            SELECT request_fingerprint,stage,permit_id,worker_epoch,
            COALESCE((SELECT target_identity FROM native_action_targets WHERE action_id=native_action_runs.action_id),''),
            COALESCE((SELECT process_identity FROM native_action_targets WHERE action_id=native_action_runs.action_id),'')
            FROM native_action_runs WHERE action_id=?
            """, -1, &statement, nil) == SQLITE_OK else {
            throw failure("NATIVE_ACTION_READ_FAILED")
        }
        bind(actionID, at: 1, to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else {
            sqlite3_finalize(statement)
            throw DriverError(code: "NATIVE_ACTION_MISSING", message: "The native action intent is missing.")
        }
        let fingerprint = column(statement, 0), stage = column(statement, 1)
        let permitID = column(statement, 2), epochString = column(statement, 3)
        let targetIdentity = column(statement, 4), processIdentity = column(statement, 5)
        sqlite3_finalize(statement)
        guard fingerprint.utf8.count == 64, let epoch = UInt64(epochString) else {
            throw DriverError(code: "NATIVE_ACTION_STATE_INVALID", message: "The durable action identity is malformed.")
        }
        return NativeActionReconciliationIdentity(actionID: actionID, requestFingerprint: fingerprint,
            stage: stage, permitID: permitID, workerEpoch: epoch, targetIdentity: targetIdentity, processIdentity: processIdentity)
    }

    func bindNativeActionTarget(actionID: String, ref: NativeTargetRef) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        try run("INSERT INTO native_action_targets(action_id,target_identity,process_identity) VALUES(?,?,?)",
            values: [actionID, ref.elementToken, ref.processGeneration])
    }

    func storeNativeTrustedEvidence(_ evidence: NativeReconciliationEvidence) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        let identity = try nativeActionIdentity(actionID: evidence.actionID)
        guard evidence.requestFingerprint == identity.requestFingerprint,
              evidence.targetIdentity == identity.targetIdentity, evidence.processIdentity == identity.processIdentity,
              evidence.workerEpoch == identity.workerEpoch, !evidence.evidenceIDs.isEmpty,
              evidence.evidenceIDs.count <= 64, Set(evidence.evidenceIDs).count == evidence.evidenceIDs.count else {
            throw DriverError(code: "RECONCILIATION_EVIDENCE_MISMATCH", message: "Internal evidence does not match the durable action target and process.")
        }
        let key = String(decoding: try JSONEncoder.sorted.encode(evidence.evidenceIDs.sorted()), as: UTF8.self)
        let bytes = try JSONEncoder.sorted.encode(evidence)
        var prior: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT evidence_json FROM native_trusted_evidence WHERE action_id=?", -1, &prior, nil) == SQLITE_OK else { throw failure("NATIVE_EVIDENCE_READ_FAILED") }
        defer { sqlite3_finalize(prior) }
        bind(evidence.actionID, at: 1, to: prior)
        var count = 0
        var priorStep = sqlite3_step(prior)
        while priorStep == SQLITE_ROW {
            count += 1
            let previous = try JSONDecoder().decode(NativeReconciliationEvidence.self, from: Data(column(prior, 0).utf8))
            guard !(previous.provesNoDispatch && evidence.causallyAccepted),
                  !(evidence.provesNoDispatch && previous.causallyAccepted),
                  !(previous.causallyAccepted && evidence.causallyAccepted && previous.receiptID != evidence.receiptID) else {
                throw DriverError(code: "RECONCILIATION_CONFLICT", message: "Incompatible trusted facts cannot replace the action's recorded evidence.")
            }
            priorStep = sqlite3_step(prior)
        }
        guard priorStep == SQLITE_DONE else { throw failure("NATIVE_EVIDENCE_READ_FAILED") }
        guard bytes.count <= 32_768 else { throw DriverError(code: "RECONCILIATION_EVIDENCE_TOO_LARGE", message: "Evidence exceeds its bound.") }
        if let existing = try? nativeTrustedEvidence(actionID: evidence.actionID, evidenceIDs: evidence.evidenceIDs) {
            guard try JSONEncoder.sorted.encode(existing) == bytes else {
                throw DriverError(code: "RECONCILIATION_CONFLICT", message: "Trusted evidence cannot be overwritten.")
            }
            return
        }
        guard count < 64 else { throw DriverError(code: "RECONCILIATION_LIMIT", message: "The action's trusted evidence inventory is full.") }
        try run("INSERT INTO native_trusted_evidence(action_id,evidence_ids,evidence_json) VALUES(?,?,?)",
            values: [evidence.actionID, key, String(decoding: bytes, as: UTF8.self)])
    }

    func nativeTrustedEvidence(actionID: String, evidenceIDs: [String]) throws -> NativeReconciliationEvidence {
        journalLock.lock(); defer { journalLock.unlock() }
        let key = String(decoding: try JSONEncoder.sorted.encode(evidenceIDs.sorted()), as: UTF8.self)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT evidence_json FROM native_trusted_evidence WHERE action_id=? AND evidence_ids=?", -1, &statement, nil) == SQLITE_OK else { throw failure("NATIVE_EVIDENCE_READ_FAILED") }
        defer { sqlite3_finalize(statement) }
        bind(actionID, at: 1, to: statement); bind(key, at: 2, to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw DriverError(code: "RECONCILIATION_EVIDENCE_UNAVAILABLE", message: "These identifiers do not select trusted evidence for this action; its admission fence remains.")
        }
        return try JSONDecoder().decode(NativeReconciliationEvidence.self, from: Data(column(statement, 0).utf8))
    }

    func nativeActionStatus(idempotencyKey: String, requestID: String) throws -> NativeActionStatusResponse {
        journalLock.lock(); defer { journalLock.unlock() }
        guard !idempotencyKey.isEmpty, idempotencyKey.utf8.count <= 256,
              !requestID.isEmpty, requestID.utf8.count <= 128 else {
            throw DriverError(code: "INVALID_REQUEST", message: "The native action status identity is invalid.")
        }
        let keyHash = keyedFingerprint("native-v2-idempotency:" + idempotencyKey)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database,
            "SELECT action_id,stage,permit_id,report_json FROM native_action_runs WHERE idempotency_key_hash=?",
            -1, &statement, nil) == SQLITE_OK else { throw failure("NATIVE_ACTION_READ_FAILED") }
        bind(keyHash, at: 1, to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else {
            sqlite3_finalize(statement)
            throw DriverError(code: "NATIVE_ACTION_MISSING", message: "No durable native action matches this idempotency key.")
        }
        let actionID = column(statement, 0), stage = column(statement, 1)
        let permitID = column(statement, 2), reportJSON = column(statement, 3)
        sqlite3_finalize(statement)
        let report = reportJSON.isEmpty ? nil : try? JSONDecoder().decode(NativeAXActionReport.self, from: Data(reportJSON.utf8))
        guard reportJSON.isEmpty || report != nil else {
            throw DriverError(code: "NATIVE_ACTION_STATE_INVALID", message: "The saved native action report cannot be decoded safely.")
        }
        return NativeActionStatusResponse(requestID: requestID, actionID: actionID,
            stage: stage, permitID: permitID, report: report)
    }

    func appendNativeReconciliation(evidence: NativeReconciliationEvidence,
                                    result: NativeReconciliationResult) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        guard evidence.actionID == result.actionID else {
            throw DriverError(code: "RECONCILIATION_EVIDENCE_MISMATCH", message: "The reconciliation result does not match its evidence action.")
        }
        let entry = NativeReconciliationJournalEntry(evidence: evidence, result: result)
        let bytes = try JSONEncoder.sorted.encode(entry)
        guard bytes.count <= 32_768 else {
            throw DriverError(code: "RECONCILIATION_EVIDENCE_TOO_LARGE", message: "The bounded reconciliation evidence record is too large.")
        }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let timestamp = ISO8601DateFormatter().string(from: Date())
        try execute("BEGIN IMMEDIATE")
        do {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, "SELECT entry_json FROM native_reconciliations WHERE action_id=? AND evidence_digest=?", -1, &statement, nil) == SQLITE_OK else {
                throw failure("NATIVE_RECONCILIATION_READ_FAILED")
            }
            bind(evidence.actionID, at: 1, to: statement); bind(digest, at: 2, to: statement)
            let found = sqlite3_step(statement)
            let existing = found == SQLITE_ROW ? column(statement, 0) : nil
            sqlite3_finalize(statement)
            if let existing {
                guard existing == String(decoding: bytes, as: UTF8.self) else {
                    throw DriverError(code: "RECONCILIATION_CONFLICT", message: "A conflicting record cannot replace prior reconciliation evidence.")
                }
                try execute("COMMIT")
                return
            }
            guard found == SQLITE_DONE else { throw failure("NATIVE_RECONCILIATION_READ_FAILED") }
            try run("INSERT INTO native_reconciliations(action_id,evidence_digest,entry_json,created_at) VALUES(?,?,?,?)",
                values: [evidence.actionID, digest, String(decoding: bytes, as: UTF8.self), timestamp])
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func resolveNativeRecoveryFence(actionID: String) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        guard let recoveryIndex else { return }
        try recoveryIndex.resolve(actionID: actionID)
    }

    func closedTargetRecoveryCandidate(actionID: String, now: UInt64 = DispatchTime.now().uptimeNanoseconds) throws -> NativeClosedTargetRecoveryCandidate {
        journalLock.lock(); defer { journalLock.unlock() }
        guard !actionID.isEmpty, actionID.utf8.count <= 128 else { throw failure("INVALID_REQUEST") }
        let identity = try nativeActionIdentity(actionID: actionID)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT report_json,deadline_ns FROM native_action_runs WHERE action_id=?", -1, &statement, nil) == SQLITE_OK else { throw failure("NATIVE_ACTION_READ_FAILED") }
        defer { sqlite3_finalize(statement) }
        bind(actionID, at: 1, to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW, let deadline = UInt64(column(statement, 1)) else { throw failure("NATIVE_ACTION_STATE_INVALID") }
        let saved = column(statement, 0)
        let report = try JSONDecoder().decode(NativeAXActionReport.self, from: Data(saved.utf8))
        try NativeClosedTargetRecovery.requireEligible(report: report, stage: identity.stage, deadline: deadline, now: now)
        guard !identity.targetIdentity.isEmpty, !identity.processIdentity.isEmpty else { throw failure("NATIVE_ACTION_STATE_INVALID") }
        return NativeClosedTargetRecoveryCandidate(actionID: actionID, processIdentity: identity.processIdentity,
            receiptSHA256: try NativeClosedTargetRecovery.digest(actionID: actionID, fingerprint: identity.requestFingerprint,
                target: identity.targetIdentity, process: identity.processIdentity, report: saved), historicalReport: report)
    }

    func closedTargetDisposition(actionID: String) throws -> NativeClosedTargetDisposition? {
        journalLock.lock(); defer { journalLock.unlock() }
        var table: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT 1 FROM sqlite_master WHERE type='table' AND name='native_operator_dispositions'", -1, &table, nil) == SQLITE_OK else { throw failure("JOURNAL_READ_FAILED") }
        let exists = sqlite3_step(table); sqlite3_finalize(table)
        if exists == SQLITE_DONE { return nil }
        guard exists == SQLITE_ROW else { throw failure("JOURNAL_READ_FAILED") }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT record_json FROM native_operator_dispositions WHERE action_id=?", -1, &statement, nil) == SQLITE_OK else { throw failure("JOURNAL_READ_FAILED") }
        defer { sqlite3_finalize(statement) }
        bind(actionID, at: 1, to: statement)
        let step = sqlite3_step(statement)
        if step == SQLITE_DONE { return nil }
        guard step == SQLITE_ROW else { throw failure("JOURNAL_READ_FAILED") }
        let result = try JSONDecoder().decode(NativeClosedTargetDisposition.self, from: Data(column(statement, 0).utf8))
        let candidate = try closedTargetRecoveryCandidate(actionID: actionID)
        guard result.actionID == actionID, result.receiptSHA256 == candidate.receiptSHA256,
              result.processIdentity == candidate.processIdentity else { throw failure("RECOVERY_DISPOSITION_CONFLICT") }
        return result
    }

    /// Caller holds the canonical desktop lease (including its held-input check).
    /// No action, receipt, trusted evidence or acceptance record is modified here.
    func abandonClosedTarget(actionID: String, expectedReceiptSHA256: String, acknowledgeUnknown: Bool,
                             lease: MutationLease,
                             processExited: (String) -> Bool = NativeClosedTargetRecovery.processHasExited) throws -> NativeClosedTargetDisposition {
        journalLock.lock(); defer { journalLock.unlock() }
        // Test leases are scoped away from the real desktop; production uses the
        // canonical lease. Possession of the lease object keeps it held through commit.
        return try withExtendedLifetime(lease) {
            guard acknowledgeUnknown, expectedReceiptSHA256.count == 64, let recoveryIndex else {
                throw DriverError(code: "RECOVERY_ACKNOWLEDGEMENT_REQUIRED", message: "Explicit acknowledgement of the exact unknown receipt is required.")
            }
            let candidate = try closedTargetRecoveryCandidate(actionID: actionID)
            guard candidate.receiptSHA256 == expectedReceiptSHA256, processExited(candidate.processIdentity) else {
                throw DriverError(code: "RECOVERY_DISPOSITION_REFUSED", message: "The receipt changed or target process exit is not proven.")
            }
            // Clipboard and consequential profile state require their own recovery.
            var pending: OpaquePointer?
            guard sqlite3_prepare_v2(database, """
                SELECT (SELECT COUNT(*) FROM native_profiles WHERE state IN ('dispatch_possible','submitted_unknown')) +
                (SELECT COUNT(*) FROM native_clipboard_events e WHERE e.sequence=(SELECT MAX(x.sequence) FROM native_clipboard_events x WHERE x.ownership_id=e.ownership_id) AND e.stage NOT IN ('restored','ownership_changed','abandoned_before_write'))
                """, -1, &pending, nil) == SQLITE_OK else { throw failure("JOURNAL_READ_FAILED") }
            let clear = sqlite3_step(pending) == SQLITE_ROW && sqlite3_column_int64(pending, 0) == 0
            sqlite3_finalize(pending)
            guard clear else { throw DriverError(code: "RECOVERY_DISPOSITION_REFUSED", message: "Profile or clipboard recovery remains pending.") }
            let indexedState = try recoveryIndex.recordedState(actionID: actionID, journalDirectory: directory)
            try execute("BEGIN IMMEDIATE")
            let result: NativeClosedTargetDisposition
            do {
                try execute("CREATE TABLE IF NOT EXISTS native_operator_dispositions(action_id TEXT PRIMARY KEY REFERENCES native_action_runs(action_id), receipt_sha256 TEXT NOT NULL, record_json TEXT NOT NULL)")
                var previous: OpaquePointer?
                guard sqlite3_prepare_v2(database, "SELECT receipt_sha256,record_json FROM native_operator_dispositions WHERE action_id=?", -1, &previous, nil) == SQLITE_OK else { throw failure("JOURNAL_READ_FAILED") }
                bind(actionID, at: 1, to: previous)
                let step = sqlite3_step(previous), digest = column(previous, 0), record = column(previous, 1)
                sqlite3_finalize(previous)
                if step == SQLITE_ROW {
                    guard digest == expectedReceiptSHA256 else { throw failure("RECOVERY_DISPOSITION_CONFLICT") }
                    result = try JSONDecoder().decode(NativeClosedTargetDisposition.self, from: Data(record.utf8))
                    guard result.actionID == actionID, result.receiptSHA256 == candidate.receiptSHA256,
                          result.processIdentity == candidate.processIdentity else { throw failure("RECOVERY_DISPOSITION_CONFLICT") }
                } else {
                    guard step == SQLITE_DONE, indexedState == "unresolved" else { throw failure("RECOVERY_DISPOSITION_CONFLICT") }
                    result = NativeClosedTargetDisposition(actionID: actionID, receiptSHA256: expectedReceiptSHA256,
                        processIdentity: candidate.processIdentity, recordedAt: ISO8601DateFormatter().string(from: Date()))
                    try run("INSERT INTO native_operator_dispositions(action_id,receipt_sha256,record_json) VALUES(?,?,?)",
                        values: [actionID, expectedReceiptSHA256, String(decoding: try JSONEncoder.sorted.encode(result), as: UTF8.self)])
                }
                if faultPoints.contains(.beforeNativeDispositionCommit) { throw failure("JOURNAL_INJECTED_FAILURE") }
                try execute("COMMIT")
            } catch { try? execute("ROLLBACK"); throw error }
            // Journal audit must be durable before releasing this one index entry.
            // Failure here leaves the fence; an exact retry resumes this final step.
            if faultPoints.contains(.afterNativeDispositionCommit) { throw failure("JOURNAL_INJECTED_FAILURE") }
            try recoveryIndex.resolve(actionID: actionID)
            return result
        }
    }

    func ensureMutationAdmission(excludingNativeProfile: String? = nil, excludingBrowserAction: String? = nil) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        try recoveryIndex?.ensureMutationAdmission(excludingActionID: excludingBrowserAction)
        var clipboard: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT COUNT(*) FROM native_clipboard_events e WHERE e.sequence=(SELECT MAX(x.sequence) FROM native_clipboard_events x WHERE x.ownership_id=e.ownership_id) AND e.stage IN ('prepared','written','unresolved','restore_failed')", -1, &clipboard, nil) == SQLITE_OK else { throw failure("JOURNAL_READ_FAILED") }
        let clipboardClear = sqlite3_step(clipboard) == SQLITE_ROW && sqlite3_column_int64(clipboard, 0) == 0
        sqlite3_finalize(clipboard)
        guard clipboardClear else { throw DriverError(code: "CLIPBOARD_RECOVERY_REQUIRED", message: "Prior clipboard cleanup cannot be proved from an absent in-memory snapshot.") }
        var native: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT COUNT(*) FROM native_profiles WHERE state IN ('dispatch_possible','submitted_unknown') AND token != ?", -1, &native, nil) == SQLITE_OK else { throw failure("JOURNAL_READ_FAILED") }
        bind(excludingNativeProfile ?? "", at: 1, to: native)
        let clear = sqlite3_step(native) == SQLITE_ROW && sqlite3_column_int64(native, 0) == 0
        sqlite3_finalize(native)
        guard clear else { throw DriverError(code: "JOURNAL_RECOVERY_REQUIRED", message: "A native profile submission requires public receipt reconciliation.") }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT COUNT(*) FROM actions WHERE (outcome IS NULL OR state IN ('outcome_unknown','intent_committed')) AND action_id != ?", -1, &statement, nil) == SQLITE_OK else {
            throw failure("JOURNAL_RECOVERY_REQUIRED")
        }
        defer { sqlite3_finalize(statement) }
        bind(excludingBrowserAction ?? "", at: 1, to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW, sqlite3_column_int64(statement, 0) == 0 else {
            throw DriverError(code: "JOURNAL_RECOVERY_REQUIRED", message: "An earlier action has no conclusive durable outcome. Observe and reconcile it before new mutations.")
        }
    }

    func profileDigest(_ text: String) -> String { keyedFingerprint("native-profile-draft:" + text) }
    func profileKeyDigest(_ text: String) -> String { keyedFingerprint(text) }
    func requireUnusedProfileKey(_ key: String) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        guard try lookup(key: key) == nil else { throw DriverError(code: "PROFILE_REPLAY_REFUSED", message: "The native profile request key has already been admitted.") }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT 1 FROM native_action_runs WHERE idempotency_key_hash=? UNION ALL SELECT 1 FROM native_receipts WHERE idempotency_key_hash=? LIMIT 1", -1, &statement, nil) == SQLITE_OK else { throw failure("NATIVE_ACTION_READ_FAILED") }
        defer { sqlite3_finalize(statement) }
        let hash = keyedFingerprint("native-v2-idempotency:" + key)
        bind(hash, at: 1, to: statement); bind(hash, at: 2, to: statement)
        let step = sqlite3_step(statement)
        guard step == SQLITE_DONE else {
            if step == SQLITE_ROW { throw DriverError(code: "PROFILE_REPLAY_REFUSED", message: "The native profile request key already has durable v2 history.") }
            throw failure("NATIVE_ACTION_READ_FAILED")
        }
    }
    func saveNativeProfile(_ record: NativeProfileRecord) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        let bytes = try JSONEncoder.sorted.encode(record)
        guard bytes.count <= 262144 else { throw failure("PROFILE_STATE_LIMIT") }
        try run("INSERT INTO native_profiles(token,state,record_json) VALUES(?,?,?) ON CONFLICT(token) DO UPDATE SET state=excluded.state,record_json=excluded.record_json", values: [record.token, record.state, String(decoding: bytes, as: UTF8.self)])
    }
    func nativeProfile(token: String) throws -> NativeProfileRecord {
        journalLock.lock(); defer { journalLock.unlock() }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT record_json FROM native_profiles WHERE token=?", -1, &statement, nil) == SQLITE_OK else { throw failure("JOURNAL_READ_FAILED") }
        defer { sqlite3_finalize(statement) }
        bind(token, at: 1, to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else { throw DriverError(code: "PREPARE_EXPIRED", message: "Native profile token was not found.") }
        return try JSONDecoder().decode(NativeProfileRecord.self, from: Data(column(statement, 0).utf8))
    }
    func acceptNativeProfile(_ record: NativeProfileRecord, requestID: String, receipt: String) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        guard record.state != "accepted", let key = record.submitKeyDigest else { return }
        if record.schemaVersion == 2 {
            guard let actionID = record.submitActionID, let ref = record.submitRef,
                  record.windowInstanceID != nil, !record.baseline.contains(receipt) else {
                throw DriverError(code: "RECONCILIATION_EVIDENCE_MISMATCH", message: "The v2 profile receipt has no durable action or original window baseline.")
            }
            let identity = try nativeActionIdentity(actionID: actionID)
            let held = try FileNativeHeldInputLedger().snapshot()
            guard !held.unresolved, held.entries.isEmpty else {
                throw DriverError(code: "INPUT_RECOVERY_REQUIRED", message: "Public acceptance cannot clear unresolved input cleanup.")
            }
            let evidenceID = "profile-receipt:" + actionID
            let evidence = try NativePublicReceiptVerifier.evidence(actionID: actionID,
                fingerprint: identity.requestFingerprint, targetIdentity: ref.elementToken,
                processIdentity: record.processStart, workerEpoch: identity.workerEpoch, evidenceID: evidenceID,
                baseline: record.baseline, observed: record.baseline + [receipt], cleanup: .complete)
            try storeNativeTrustedEvidence(evidence)
            let reconciliation = try NativeReconciler(journal: self, provider: NativeJournalEvidenceProvider(journal: self))
                .reconcile(actionID: actionID, evidenceIDs: [evidenceID])
            guard reconciliation.acceptance == .accepted, !reconciliation.recoveryFenceRemains else {
                throw DriverError(code: "RECONCILIATION_EVIDENCE_MISMATCH", message: "Public acceptance did not resolve the causal/cleanup predicates.")
            }
            var accepted = record; accepted.state = "accepted"; try saveNativeProfile(accepted)
            return
        }
        try execute("BEGIN IMMEDIATE")
        do {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, "SELECT action_id FROM actions WHERE idempotency_key=?", -1, &statement, nil) == SQLITE_OK else { throw failure("JOURNAL_READ_FAILED") }
            bind(key, at: 1, to: statement)
            let id = sqlite3_step(statement) == SQLITE_ROW ? column(statement, 0) : ""
            sqlite3_finalize(statement)
            guard !id.isEmpty else { throw failure("JOURNAL_ACTION_MISSING") }
            let correlation = try actionCorrelation(actionID: id)
            try run("UPDATE actions SET state='reconciled_accepted',outcome='reconciled_accepted' WHERE action_id=?", values: [id])
            var accepted = record; accepted.state = "accepted"; try saveNativeProfile(accepted)
            let details = try JSONSerialization.data(withJSONObject: ["acceptance_id": receipt, "verification": "public_acceptance_receipt"], options: [.sortedKeys])
            try insertEvent(actionID: id, requestID: requestID, episodeID: correlation.episodeID, attemptID: correlation.attemptID, type: "native.profile.reconciled", details: String(decoding: details, as: UTF8.self), timestamp: ISO8601DateFormatter().string(from: Date()))
            try execute("COMMIT")
            try recoveryIndex?.resolve(actionID: id)
        } catch { try? execute("ROLLBACK"); throw error }
    }

    private func lookup(key: String) throws -> ExistingAction? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT action_id,request_fingerprint,state,dispatch,outcome FROM actions WHERE idempotency_key=?", -1, &statement, nil) == SQLITE_OK else {
            throw failure("JOURNAL_READ_FAILED")
        }
        defer { sqlite3_finalize(statement) }
        bind(keyedFingerprint(key), at: 1, to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        let outcome = sqlite3_column_text(statement, 4).map { String(cString: $0) }
        return ExistingAction(actionID: column(statement, 0), fingerprint: column(statement, 1), state: column(statement, 2), dispatch: column(statement, 3), outcome: outcome)
    }

    private func isConclusive(dispatch: String, outcome: String) -> Bool {
        outcome != "outcome_unknown" && outcome != "dispatch_possible" && dispatch != "unknown"
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw failure("JOURNAL_WRITE_FAILED") }
    }

    private func run(_ sql: String, values: [String]) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { throw failure("JOURNAL_WRITE_FAILED") }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() { bind(value, at: Int32(index + 1), to: statement) }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw failure("JOURNAL_WRITE_FAILED") }
    }

    private func bind(_ value: String, at index: Int32, to statement: OpaquePointer?) {
        sqlite3_bind_text(statement, index, value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }

    private func column(_ statement: OpaquePointer?, _ index: Int32) -> String {
        guard let value = sqlite3_column_text(statement, index) else { return "" }
        return String(cString: value)
    }

    private func flatten(_ elements: [UIElement]) -> [SnapshotElement] {
        elements.flatMap { element in
            let path = element.ref.split(separator: ":", maxSplits: 1).last.map(String.init) ?? ""
            return [SnapshotElement(path: path, role: element.role, titleFingerprint: element.title.map(keyedFingerprint), identifierFingerprint: element.identifier.map(keyedFingerprint))] + flatten(element.children)
        }
    }

    private func failure(_ code: String) -> DriverError {
        let message = database.map { String(cString: sqlite3_errmsg($0)) } ?? "No database handle."
        return DriverError(code: code, message: message)
    }

    private static func validatePrivatePath(_ url: URL, isDirectory: Bool) throws -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return false }
            throw DriverError(code: "JOURNAL_PATH_INVALID", message: "Could not safely inspect a journal path.")
        }
        let expectedType = isDirectory ? S_IFDIR : S_IFREG
        guard info.st_mode & S_IFMT == expectedType else {
            throw DriverError(code: "JOURNAL_PATH_INVALID", message: "Journal paths must be regular files inside a real directory; symbolic links are refused.")
        }
        guard info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            throw DriverError(code: "JOURNAL_PERMISSION_REQUIRED", message: "Journal files must belong to the current user and be inaccessible to group/other users. The runtime will not change existing permissions.")
        }
        return true
    }

    private static func syncDirectory(_ url: URL) throws {
        let descriptor = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard descriptor >= 0 else {
            throw DriverError(code: "JOURNAL_SYNC_FAILED", message: "Could not open the journal directory for a durability sync.")
        }
        defer { close(descriptor) }
        guard fsync(descriptor) == 0 else {
            throw DriverError(code: "JOURNAL_SYNC_FAILED", message: "Could not sync the journal directory entry.")
        }
    }

    private func keyedFingerprint(_ value: String) -> String {
        keyedFingerprint(Data(value.utf8))
    }

    private func keyedFingerprint(_ data: Data) -> String {
        HMAC<SHA256>.authenticationCode(for: data, using: key)
            .map { String(format: "%02x", $0) }.joined()
    }

    func prune(now: Date = Date()) throws {
        journalLock.lock(); defer { journalLock.unlock() }
        let cutoff = ISO8601DateFormatter().string(from: now.addingTimeInterval(-30 * 24 * 60 * 60))
        try execute("BEGIN IMMEDIATE")
        do {
            try run("DELETE FROM snapshots WHERE created_at < ?", values: [ISO8601DateFormatter().string(from: now.addingTimeInterval(-120))])
            try run("DELETE FROM artifacts WHERE created_at < ?", values: [cutoff])
            try run("DELETE FROM events WHERE action_id IN (SELECT action_id FROM actions WHERE outcome IS NOT NULL AND state NOT IN ('outcome_unknown','intent_committed') AND created_at < ?)", values: [cutoff])
            try run("DELETE FROM actions WHERE outcome IS NOT NULL AND state NOT IN ('outcome_unknown','intent_committed') AND created_at < ?", values: [cutoff])
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}

private struct SnapshotElement: Codable {
    let path: String
    let role: String?
    let titleFingerprint: String?
    let identifierFingerprint: String?
}

extension JSONEncoder {
    static var sorted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}
