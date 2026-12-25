import Foundation

/// Stable, redacted representation of an action's original durable dispatch facts.
/// The request body and text payload are never stored here.
struct NativeStoredReceipt: Codable, Sendable {
    let schema: String
    let schemaVersion: Int
    let historicalDispatchReceipt: NativeDispatchReceipt
    let currentVerification: NativeVerification
    let currentEvidenceIDs: [String]
    let createdAt: String
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case schema, schemaVersion = "schema_version"
        case historicalDispatchReceipt = "historical_dispatch_receipt"
        case currentVerification = "current_verification"
        case currentEvidenceIDs = "current_evidence_ids"
        case createdAt = "created_at", updatedAt = "updated_at"
    }

    init(historicalDispatchReceipt: NativeDispatchReceipt, currentVerification: NativeVerification? = nil,
         currentEvidenceIDs: [String] = [], createdAt: String, updatedAt: String) {
        schema = "macos.driver.native_receipt"
        schemaVersion = 1
        self.historicalDispatchReceipt = historicalDispatchReceipt
        self.currentVerification = currentVerification ?? historicalDispatchReceipt.verification
        self.currentEvidenceIDs = Array(currentEvidenceIDs.prefix(64).map { String($0.prefix(128)) })
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let schema = try c.decode(String.self, forKey: .schema)
        let version = try c.decode(Int.self, forKey: .schemaVersion)
        guard schema == "macos.driver.native_receipt", version == 1 else {
            throw DecodingError.dataCorruptedError(forKey: .schema, in: c, debugDescription: "Unsupported native receipt version")
        }
        self.schema = schema
        schemaVersion = version
        historicalDispatchReceipt = try c.decode(NativeDispatchReceipt.self, forKey: .historicalDispatchReceipt)
        currentVerification = try c.decode(NativeVerification.self, forKey: .currentVerification)
        currentEvidenceIDs = try c.decode([String].self, forKey: .currentEvidenceIDs)
        createdAt = try c.decode(String.self, forKey: .createdAt)
        updatedAt = try c.decode(String.self, forKey: .updatedAt)
        guard currentEvidenceIDs.count <= 64, currentEvidenceIDs.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128 }),
              createdAt.utf8.count <= 64, updatedAt.utf8.count <= 64 else {
            throw DecodingError.dataCorruptedError(forKey: .currentEvidenceIDs, in: c, debugDescription: "Native receipt exceeds its bounds")
        }
    }
}

/// A legacy row may lack fields needed to reconstruct a v2 receipt. Preserve only fields that
/// actually exist and mark the record incomplete; never synthesize a dispatch receipt.
struct NativeLegacyReceiptSummary: Codable, Sendable, Equatable {
    let state: String
    let dispatch: String
    let outcome: String?
}

struct NativeActionStatusResponse: Codable, Sendable {
    let schema: String
    let schemaVersion: Int
    let requestID: String
    let actionID: String
    let stage: String
    let dispatchPermitCommitted: Bool
    let report: NativeAXActionReport?
    enum CodingKeys: String, CodingKey {
        case schema, schemaVersion = "schema_version", requestID = "request_id"
        case actionID = "action_id", stage
        case dispatchPermitCommitted = "dispatch_permit_committed", report
    }
    init(requestID: String, actionID: String, stage: String, permitID: String, report: NativeAXActionReport?) {
        schema = "macos.driver.native_action_status"; schemaVersion = 1
        self.requestID = String(requestID.prefix(128)); self.actionID = actionID
        self.stage = stage; dispatchPermitCommitted = !permitID.isEmpty; self.report = report
    }
}

struct NativeReceiptReplayEnvelope: Codable, Sendable {
    let schema: String
    let schemaVersion: Int
    let requestID: String
    let historicalDispatchReceipt: NativeDispatchReceipt?
    let currentVerification: NativeVerification
    let currentEvidenceIDs: [String]
    let legacyIncomplete: Bool
    let legacyRecord: NativeLegacyReceiptSummary?

    enum CodingKeys: String, CodingKey {
        case schema, schemaVersion = "schema_version", requestID = "request_id"
        case historicalDispatchReceipt = "historical_dispatch_receipt"
        case currentVerification = "current_verification", currentEvidenceIDs = "current_evidence_ids"
        case legacyIncomplete = "legacy_incomplete", legacyRecord = "legacy_record"
    }

    init(requestID: String, receipt: NativeStoredReceipt) {
        schema = "macos.driver.native_receipt_replay"
        schemaVersion = 1
        self.requestID = String(requestID.prefix(128))
        historicalDispatchReceipt = receipt.historicalDispatchReceipt
        currentVerification = receipt.currentVerification
        currentEvidenceIDs = receipt.currentEvidenceIDs
        legacyIncomplete = false
        legacyRecord = nil
    }

    init(requestID: String, legacy: NativeLegacyReceiptSummary) {
        schema = "macos.driver.native_receipt_replay"
        schemaVersion = 1
        self.requestID = String(requestID.prefix(128))
        historicalDispatchReceipt = nil
        currentVerification = .unknown
        currentEvidenceIDs = []
        legacyIncomplete = true
        legacyRecord = legacy
    }
}

/// Journal-backed native receipt API. Fingerprints are keyed hashes of canonical semantic
/// request bytes, so text and other request data cannot be recovered from the database.
final class NativeReceiptStore {
    private let journal: Journal

    init(journal: Journal) { self.journal = journal }

    func lookup(request: NativeRequestEnvelope) throws -> NativeReceiptReplayEnvelope? {
        guard case .action(let action) = request.payload, request.operation == .action else { return nil }
        return try journal.lookupNativeReceipt(idempotencyKey: action.idempotencyKey,
            canonicalRequest: NativeRequestDecoder.canonicalFingerprintInput(request), requestID: request.requestID)
    }

    func store(request: NativeRequestEnvelope, receipt: NativeDispatchReceipt,
               currentVerification: NativeVerification? = nil, currentEvidenceIDs: [String] = []) throws {
        guard case .action(let action) = request.payload, request.operation == .action else {
            throw DriverError(code: "INVALID_REQUEST", message: "A native receipt requires a native action request.")
        }
        try journal.storeNativeReceipt(idempotencyKey: action.idempotencyKey,
            canonicalRequest: NativeRequestDecoder.canonicalFingerprintInput(request), receipt: receipt,
            currentVerification: currentVerification, currentEvidenceIDs: currentEvidenceIDs)
    }

    func updateCurrentVerification(request: NativeRequestEnvelope, status: NativeVerification,
                                   evidenceIDs: [String]) throws {
        guard case .action(let action) = request.payload, request.operation == .action else {
            throw DriverError(code: "INVALID_REQUEST", message: "A native receipt verification update requires a native action request.")
        }
        try journal.updateNativeReceiptVerification(idempotencyKey: action.idempotencyKey,
            canonicalRequest: NativeRequestDecoder.canonicalFingerprintInput(request),
            currentVerification: status, currentEvidenceIDs: evidenceIDs)
    }
}
