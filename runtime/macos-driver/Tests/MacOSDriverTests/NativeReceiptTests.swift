import Foundation
import SQLite3
import XCTest
@testable import MacOSDriver

final class NativeReceiptTests: XCTestCase {
    private func root() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    private let canonical = Data("private new text and clipboard".utf8)
    private var receipt: NativeDispatchReceipt {
        .init(dispatch: .unknown, outcome: .unknown, verification: .unverified, cleanup: .notRequired,
              emittedUnits: 1, evidenceIDs: ["original"], errorCode: .unknown, unavailableReason: .unknown,
              message: "Original bounded diagnostic")
    }
    private func store(_ journal: Journal) throws {
        try journal.storeNativeReceipt(idempotencyKey: "secret-key", canonicalRequest: canonical, receipt: receipt,
                                       currentVerification: nil, currentEvidenceIDs: [])
    }
    private func lookup(_ journal: Journal) throws -> NativeReceiptReplayEnvelope? {
        try journal.lookupNativeReceipt(idempotencyKey: "secret-key", canonicalRequest: canonical, requestID: "replay")
    }
    func testReplayAfterRestartPreservesOriginalAndIndependentVerification() throws {
        let dir = try root()
        do {
            let journal = try Journal(directory: dir)
            try store(journal)
            try journal.updateNativeReceiptVerification(idempotencyKey: "secret-key", canonicalRequest: canonical,
                                                        currentVerification: .verified, currentEvidenceIDs: ["fresh"])
        }
        // No target/AX dependency exists on this replay API, including after helper restart.
        let replay = try XCTUnwrap(lookup(Journal(directory: dir)))
        XCTAssertEqual(replay.historicalDispatchReceipt?.dispatch, .unknown)
        XCTAssertEqual(replay.historicalDispatchReceipt?.verification, .unverified)
        XCTAssertEqual(replay.historicalDispatchReceipt?.message, receipt.message)
        XCTAssertEqual(replay.currentVerification, .verified); XCTAssertEqual(replay.currentEvidenceIDs, ["fresh"])
        XCTAssertFalse(replay.legacyIncomplete)
    }
    func testConflictAndOriginalReceiptImmutability() throws {
        let journal = try Journal(directory: root()); try store(journal)
        XCTAssertThrowsError(try journal.lookupNativeReceipt(idempotencyKey: "secret-key", canonicalRequest: Data("changed".utf8), requestID: "r"))
        var changed = receipt; changed.message = "replacement"
        XCTAssertThrowsError(try journal.storeNativeReceipt(idempotencyKey: "secret-key", canonicalRequest: canonical,
            receipt: changed, currentVerification: nil, currentEvidenceIDs: []))
        XCTAssertNoThrow(try store(journal))
    }
    func testLostResponseBeforeAndAfterReceiptCommit() throws {
        for point in [JournalFaultPoint.beforeNativeReceiptCommit, .afterNativeReceiptCommit] {
            let dir = try root()
            do { let journal = try Journal(directory: dir, faultPoints: [point]); XCTAssertThrowsError(try store(journal)) }
            let journal = try Journal(directory: dir)
            XCTAssertEqual(try lookup(journal) != nil, point == .afterNativeReceiptCommit)
        }
    }
    func testConcurrentSameKeyOnIndependentConnectionsAndRedactedStorage() throws {
        let dir = try root()
        let first = try Journal(directory: dir), second = try Journal(directory: dir)
        let done = expectation(description: "concurrent receipts"); done.expectedFulfillmentCount = 2
        let box = ReceiptConcurrencyBox()
        let expectedReceipt = receipt, input = canonical
        for journal in [first, second] {
            let connection = ReceiptConnection(journal)
            DispatchQueue.global().async {
                do { try connection.journal.storeNativeReceipt(idempotencyKey: "secret-key", canonicalRequest: input,
                    receipt: expectedReceipt, currentVerification: nil, currentEvidenceIDs: []) } catch { box.record(error) }
                done.fulfill()
            }
        }
        wait(for: [done], timeout: 5)
        XCTAssertTrue(box.errors.isEmpty, "\(box.errors)")
        XCTAssertNotNil(try lookup(first))
        let export = dir.appendingPathComponent("export")
        _ = try EvidenceReplay.export(journal: first, outputPath: export.path)
        for file in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) where file.pathExtension != "key" {
            if let data = try? Data(contentsOf: file) {
                let text = String(decoding: data, as: UTF8.self)
                XCTAssertFalse(text.contains("private new text and clipboard")); XCTAssertFalse(text.contains("secret-key"))
            }
        }
    }
    func testMigrationRollbackPreservesExistingKeyAndRows() throws {
        let dir = try root()
        do { let journal = try Journal(directory: dir); try store(journal) }
        let key = try Data(contentsOf: dir.appendingPathComponent("fingerprint.key"))
        XCTAssertThrowsError(try Journal(directory: dir, faultPoints: [.duringNativeReceiptMigration]))
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("fingerprint.key")), key)
        XCTAssertNotNil(try lookup(Journal(directory: dir)))
    }
    func testFailedLegacyMigrationRollsBackNewTables() throws {
        let dir = try root()
        do { _ = try Journal(directory: dir) }
        let key = try Data(contentsOf: dir.appendingPathComponent("fingerprint.key"))
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dir.appendingPathComponent("journal.sqlite").path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "DROP TABLE native_receipts; DROP TABLE native_receipt_migrations;", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db); db = nil
        XCTAssertThrowsError(try Journal(directory: dir, faultPoints: [.duringNativeReceiptMigration]))
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("fingerprint.key")), key)
        XCTAssertEqual(sqlite3_open(dir.appendingPathComponent("journal.sqlite").path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM sqlite_master WHERE name IN ('native_receipts','native_receipt_migrations')", -1, &statement, nil), SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW); XCTAssertEqual(sqlite3_column_int(statement, 0), 0)
    }

    func testMigrationFromLegacyDatabaseAndIncompleteReceipt() throws {
        let dir = try root(), input = Data("legacy canonical".utf8)
        do {
            let journal = try Journal(directory: dir)
            _ = try journal.beginBrowserAction(requestID: "legacy", idempotencyKey: "legacy-key", encodedRequest: input)
        }
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dir.appendingPathComponent("journal.sqlite").path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, "DROP TABLE native_receipts; DROP TABLE native_receipt_migrations;", nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        let journal = try Journal(directory: dir)
        let result = try XCTUnwrap(journal.lookupNativeReceipt(idempotencyKey: "legacy-key", canonicalRequest: input, requestID: "r"))
        XCTAssertTrue(result.legacyIncomplete); XCTAssertNil(result.historicalDispatchReceipt)
        XCTAssertNotNil(result.legacyRecord)
    }
}
private final class ReceiptConcurrencyBox: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var errors: [String] = []
    func record(_ error: Error) { lock.lock(); defer { lock.unlock() }; errors.append(String(describing: error)) }
}

// Journal serializes every instance call and SQLite uses FULLMUTEX; tests share it only through
// this explicit boundary to exercise independent database connections concurrently.
private final class ReceiptConnection: @unchecked Sendable {
    let journal: Journal
    init(_ journal: Journal) { self.journal = journal }
}
