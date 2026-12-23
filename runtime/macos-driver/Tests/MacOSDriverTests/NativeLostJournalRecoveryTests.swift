import Foundation
import XCTest
@testable import MacOSDriver

final class NativeLostJournalRecoveryTests: XCTestCase {
    private struct Case {
        let root: URL
        let index: NativeRecoveryIndex
        var recovery: NativeLostJournalRecovery
        let lease: MutationLease
        let evidence: URL
        var journal: URL { root.appendingPathComponent("journal") }

        func confirmation() throws -> String { try recovery.inspect(actionID: "action", evidencePath: evidence.path).confirmationSHA256 }
        @discardableResult
        func abandon(_ confirmation: String, unknown: Bool = true, lost: Bool = true) throws -> NativeLostJournalDisposition {
            try recovery.abandon(actionID: "action", evidencePath: evidence.path, confirmationSHA256: confirmation,
                acknowledgeUnknown: unknown, acknowledgeLostJournal: lost, lease: lease)
        }
        func records() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: recovery.dispositionDirectory.path)) ?? [] }
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    /// Same shape recovery-inspect emits. Only the outcome fields vary between cases.
    private func inspectionJSON(actionID: String = "action", dispatch: String = "dispatched", outcome: String = "unknown",
                                verification: String = "unverified", cleanup: String = "complete", units: Int = 2,
                                schema: String = "macos.driver.closed_target_recovery_inspection", qualifies: Bool = false) -> String {
        """
        {"schema":"\(schema)","schema_version":1,"result":{"acknowledgement_required":true,"qualifies_action":\(qualifies),
        "target_process_exited":true,"candidate":{"action_id":"\(actionID)","process_identity":"123:456",
        "receipt_sha256":"\(String(repeating: "a", count: 64))","historical_report":{"dispatch":"\(dispatch)","outcome":"\(outcome)",
        "verification":"\(verification)","cleanup":"\(cleanup)","emitted_units":\(units),"evidence_ids":[]}}}}
        """
    }

    private func write(_ text: String, to url: URL, mode: Int = 0o600) throws {
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    private func setup(evidence json: String? = nil) throws -> Case {
        let root = try makeRoot()
        let index = NativeRecoveryIndex(directory: root.appendingPathComponent("index"))
        // The journal is registered but never created, which is what a purged directory looks like.
        try index.register(actionID: "action", journalDirectory: root.appendingPathComponent("journal"), leaseEpoch: "lease")
        let evidence = root.appendingPathComponent("inspection.json")
        try write(json ?? inspectionJSON(), to: evidence)
        return Case(root: root, index: index,
            recovery: NativeLostJournalRecovery(index: index, dispositionDirectory: root.appendingPathComponent("dispositions"),
                processExited: { $0 == "123:456" }),
            lease: try MutationLease(directory: root.appendingPathComponent("lease")), evidence: evidence)
    }

    private func assertFenced(_ value: Case, recorded: Int = 0, line: UInt = #line) {
        XCTAssertThrowsError(try value.index.ensureMutationAdmission(), line: line)
        XCTAssertEqual(value.records().count, recorded, line: line)
        XCTAssertFalse(FileManager.default.fileExists(atPath: value.journal.path), line: line)
    }

    private func assertCode(_ code: String, line: UInt = #line, _ body: () throws -> Void) {
        XCTAssertThrowsError(try body(), line: line) { XCTAssertEqual(($0 as? DriverError)?.code, code, line: line) }
    }

    func testInspectionReportsGapsAndChangesNothing() throws {
        let value = try setup()
        let result = try value.recovery.inspect(actionID: "action", evidencePath: value.evidence.path)
        XCTAssertTrue(result.targetProcessExited); XCTAssertFalse(result.qualifiesAction)
        XCTAssertEqual(result.indexState, "unresolved"); XCTAssertNil(result.recordedDisposition)
        XCTAssertEqual(URL(fileURLWithPath: result.nearestExistingAncestor).lastPathComponent, value.root.lastPathComponent)
        XCTAssertTrue(result.unverifiable.contains("receipt_digest"))
        assertFenced(value)
    }

    func testAcknowledgedAbandonmentRecordsUnknownReleasesFenceAndIsIdempotent() throws {
        let value = try setup(), confirmation = try value.confirmation()
        let result = try value.abandon(confirmation)
        XCTAssertEqual(result.acceptance, "unknown"); XCTAssertFalse(result.replayPermitted); XCTAssertFalse(result.receiptAuthenticated)
        XCTAssertEqual(result.disposition, "operator_abandoned_unknown_journal_lost")
        XCTAssertEqual(result.evidence.historicalReport.outcome, .unknown)
        XCTAssertNoThrow(try value.index.ensureMutationAdmission())
        XCTAssertEqual(try JSONEncoder.sorted.encode(result), try JSONEncoder.sorted.encode(try value.abandon(confirmation)))
        XCTAssertEqual(value.records().count, 1)
        let inspected = try value.recovery.inspect(actionID: "action", evidencePath: value.evidence.path)
        XCTAssertEqual(inspected.indexState, "resolved"); XCTAssertNotNil(inspected.recordedDisposition)
        XCTAssertFalse(FileManager.default.fileExists(atPath: value.journal.path))
    }

    func testInterruptionKeepsFenceUntilExactRetry() throws {
        for (cut, recorded) in [(JournalFaultPoint.beforeNativeDispositionCommit, 0), (.afterNativeDispositionCommit, 1)] {
            var value = try setup()
            let confirmation = try value.confirmation()
            value.recovery.faultPoints = [cut]
            assertCode("JOURNAL_INJECTED_FAILURE") { try value.abandon(confirmation) }
            assertFenced(value, recorded: recorded)
            value.recovery.faultPoints = []
            try value.abandon(confirmation)
            XCTAssertNoThrow(try value.index.ensureMutationAdmission())
            XCTAssertEqual(value.records().count, 1)
        }
    }

    func testMissingAcknowledgementsWrongConfirmationAndLiveTargetKeepFence() throws {
        var value = try setup()
        let confirmation = try value.confirmation()
        assertCode("RECOVERY_ACKNOWLEDGEMENT_REQUIRED") { try value.abandon(confirmation, unknown: false) }
        assertCode("RECOVERY_ACKNOWLEDGEMENT_REQUIRED") { try value.abandon(confirmation, lost: false) }
        assertCode("RECOVERY_ACKNOWLEDGEMENT_REQUIRED") { try value.abandon("not-a-digest") }
        assertCode("RECOVERY_DISPOSITION_REFUSED") { try value.abandon(String(repeating: "0", count: 64)) }
        value.recovery.processExited = { _ in false }
        assertCode("RECOVERY_DISPOSITION_REFUSED") { try value.abandon(confirmation) }
        assertFenced(value)
    }

    func testEvidenceChangedAfterInspectionIsRefused() throws {
        let value = try setup(), confirmation = try value.confirmation()
        try write(inspectionJSON() + "\n", to: value.evidence)
        assertCode("RECOVERY_DISPOSITION_REFUSED") { try value.abandon(confirmation) }
        assertFenced(value)
    }

    func testIneligibleOutcomesAreRefused() throws {
        for json in [inspectionJSON(dispatch: "unknown"), inspectionJSON(outcome: "completed"), inspectionJSON(units: 0),
                     inspectionJSON(cleanup: "pending"), inspectionJSON(cleanup: "unresolved"), inspectionJSON(cleanup: "unknown"),
                     inspectionJSON(cleanup: "not_required")] {
            let value = try setup(evidence: json)
            assertCode("RECOVERY_DISPOSITION_UNAVAILABLE") { _ = try value.confirmation() }
            assertFenced(value)
        }
        XCTAssertNoThrow(try setup(evidence: inspectionJSON(verification: "unknown", cleanup: "not_required", units: 1)).confirmation())
    }

    func testForeignMalformedOrUnsafeEvidenceIsRefused() throws {
        for json in [inspectionJSON(actionID: "other"), inspectionJSON(schema: "macos.driver.error"), inspectionJSON(qualifies: true),
                     "{}", "not json", String(repeating: " ", count: 65_537)] {
            let value = try setup(evidence: json)
            assertCode("RECOVERY_EVIDENCE_INVALID") { _ = try value.confirmation() }
        }
        let value = try setup()
        try write(inspectionJSON(), to: value.evidence, mode: 0o666)
        assertCode("RECOVERY_EVIDENCE_INVALID") { _ = try value.confirmation() }
        let link = value.root.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: value.evidence)
        for path in [link.path, value.root.path, value.root.appendingPathComponent("absent.json").path, "inspection.json"] {
            assertCode("RECOVERY_EVIDENCE_INVALID") { _ = try value.recovery.inspect(actionID: "action", evidencePath: path) }
        }
        assertFenced(value)
    }

    func testJournalThatStillExistsOrReappearsIsRefused() throws {
        let value = try setup(), confirmation = try value.confirmation()
        try FileManager.default.createDirectory(at: value.journal, withIntermediateDirectories: false)
        assertCode("JOURNAL_NOT_LOST") { try value.abandon(confirmation) }
        assertCode("JOURNAL_NOT_LOST") { _ = try value.confirmation() }
        XCTAssertThrowsError(try value.index.ensureMutationAdmission())
        XCTAssertTrue(value.records().isEmpty)
    }

    func testAbsenceMustBeAffirmative() throws {
        let root = try makeRoot(), files = FileManager.default
        let missing = NativeLostJournalRecovery.nearestAncestorOfMissing
        XCTAssertEqual(missing(root.appendingPathComponent("a/b/c").path), root.path)
        XCTAssertNil(missing(root.path))
        XCTAssertNil(missing(root.path + "/a/../b")); XCTAssertNil(missing("relative/journal"))
        // Detached volume: the nearest ancestor is not owned by this user.
        XCTAssertNil(missing("/Volumes/\(UUID().uuidString)/journal"))
        try files.createSymbolicLink(atPath: root.appendingPathComponent("dangling").path, withDestinationPath: "/nonexistent-\(UUID().uuidString)")
        XCTAssertNil(missing(root.appendingPathComponent("dangling/journal").path))
        try write("file", to: root.appendingPathComponent("file"))
        XCTAssertNil(missing(root.appendingPathComponent("file/journal").path))
        let closed = root.appendingPathComponent("closed")
        try files.createDirectory(at: closed, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o000])
        defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: closed.path) }
        XCTAssertNil(missing(closed.appendingPathComponent("journal").path))
    }

    func testOnlyTheNamedEntryIsReleased() throws {
        let value = try setup()
        try value.index.register(actionID: "other", journalDirectory: value.root.appendingPathComponent("other"), leaseEpoch: "lease")
        try value.abandon(try value.confirmation())
        XCTAssertThrowsError(try value.index.ensureMutationAdmission())
        XCTAssertEqual(try value.index.lostJournalEntry(actionID: "other").0.state, "unresolved")
        assertCode("RECOVERY_INDEX_CONFLICT") { _ = try value.index.lostJournalEntry(actionID: "absent") }
    }

    func testTamperedRecordOrUnrecordedResolutionConflicts() throws {
        var value = try setup()
        let confirmation = try value.confirmation()
        value.recovery.faultPoints = [.afterNativeDispositionCommit]
        XCTAssertThrowsError(try value.abandon(confirmation))
        value.recovery.faultPoints = []
        let record = value.recovery.dispositionDirectory.appendingPathComponent(try XCTUnwrap(value.records().first))
        let text = try String(contentsOf: record, encoding: .utf8)
        try write(text.replacingOccurrences(of: "\"acceptance\":\"unknown\"", with: "\"acceptance\":\"accepted\""), to: record)
        assertCode("RECOVERY_DISPOSITION_CONFLICT") { try value.abandon(confirmation) }
        assertFenced(value, recorded: 1)

        let resolved = try setup(), token = try resolved.confirmation()
        try resolved.index.resolve(actionID: "action")
        assertCode("RECOVERY_DISPOSITION_CONFLICT") { try resolved.abandon(token) }
        XCTAssertTrue(resolved.records().isEmpty)
    }
}
