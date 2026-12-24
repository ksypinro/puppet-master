import XCTest
@testable import MacOSDriver

final class BrowserCoreTests: XCTestCase {
    private func decode(_ operation: String, _ payload: [String: Any]) throws -> DriverRequest {
        try DriverRequestDecoder.decode(JSONSerialization.data(withJSONObject: ["schema": "macos.driver.request", "schema_version": 1, "request_id": "test", "operation": operation, "payload": payload]))
    }

    func testCoreRequestsRejectAmbiguousOrUnboundedInput() {
        let rejected: [(String, [String: Any])] = [
            ("browser.launch", ["idempotency_key": "k"]),
            ("browser.launch", ["sites": [String](), "idempotency_key": "k"]),
            ("browser.launch", ["sites": ["example.com"], "profile": "../other", "idempotency_key": "k"]),
            ("browser.navigate", ["idempotency_key": "k"]),
            ("browser.navigate", ["url": "https://example.com/", "go": "back", "idempotency_key": "k"]),
            ("browser.navigate", ["url": "https://example.com/"]),
            ("browser.snapshot", ["view": "everything"]),
            ("browser.snapshot", ["max_chars": 10_000_000]),
            ("browser.pointer", ["kind": "click", "idempotency_key": "k"]),
            ("browser.pointer", ["kind": "click", "x": 4, "idempotency_key": "k"]),
            ("browser.pointer", ["kind": "click", "ref": "e1", "x": 4, "y": 4, "idempotency_key": "k"]),
            ("browser.pointer", ["kind": "click", "ref": "e1", "to_ref": "e2", "idempotency_key": "k"]),
            ("browser.pointer", ["kind": "drag", "ref": "e1", "idempotency_key": "k"]),
            ("browser.pointer", ["kind": "wheel", "ref": "e1", "idempotency_key": "k"]),
            ("browser.keys", ["ref": "e1", "idempotency_key": "k"])
        ]
        for (operation, payload) in rejected { XCTAssertThrowsError(try decode(operation, payload), "\(operation) \(payload)") }
    }

    /// The request must have no field through which an assistant could approve its own step.
    func testApprovalCannotBeRequested() {
        for field in ["_user_confirmed", "confirmed", "_phase", "_preflight_token"] {
            XCTAssertThrowsError(try decode("browser.pointer", ["kind": "click", "ref": "e1", "idempotency_key": "k", field: "yes"]), field)
        }
    }

    func testApprovalFollowsTheUsersAnswer() throws {
        var asked: [String] = []
        XCTAssertNoThrow(try BrowserConsent.require("Press Delete", environment: [:]) { asked.append($0); return true })
        XCTAssertThrowsError(try BrowserConsent.require("Press Delete", environment: [:]) { _ in false }) { XCTAssertEqual(($0 as? DriverError)?.code, "USER_DECLINED") }
        XCTAssertThrowsError(try BrowserConsent.require("Press Delete", environment: ["MACOS_DRIVER_BROWSER_CONSENT": "deny"]) { asked.append($0); return true }) {
            XCTAssertEqual(($0 as? DriverError)?.code, "USER_APPROVAL_UNAVAILABLE")
        }
        // No value of the setting approves: anything other than "deny" still asks.
        XCTAssertThrowsError(try BrowserConsent.require("Press Delete", environment: ["MACOS_DRIVER_BROWSER_CONSENT": "allow"]) { _ in false })
        XCTAssertEqual(asked, ["Press Delete"])
    }

    func testOnlyTheAllowButtonApproves() {
        XCTAssertTrue(BrowserConsent.approved(status: 0, response: CFOptionFlags(kCFUserNotificationAlternateResponse)))
        XCTAssertFalse(BrowserConsent.approved(status: 0, response: CFOptionFlags(kCFUserNotificationDefaultResponse)))
        XCTAssertFalse(BrowserConsent.approved(status: 0, response: CFOptionFlags(kCFUserNotificationCancelResponse)))
        XCTAssertFalse(BrowserConsent.approved(status: -1, response: CFOptionFlags(kCFUserNotificationAlternateResponse)))
    }

    func testNoBrowsingFailureOrCrashBlocksLaterWork() throws {
        XCTAssertEqual(CoreBrowsing.failure(DriverError(code: "STALE_REF", message: "m", dispatch: "not_dispatched")).outcome, "failed_before_dispatch")
        let lost = CoreBrowsing.failure(DriverError(code: "BROWSER_WORKER_IO", message: "No reply."))
        XCTAssertEqual(lost.dispatch, "may_have_dispatched")
        XCTAssertTrue((lost.reported as? DriverError)?.message.contains("look at it before trying again") == true)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let index = NativeRecoveryIndex(directory: directory.appendingPathComponent("index", isDirectory: true))
        try RuntimePaths.ensurePrivateDirectory(directory.appendingPathComponent("index", isDirectory: true))
        let journal = try Journal(directory: directory.appendingPathComponent("state", isDirectory: true), recoveryIndex: index, leaseEpoch: "epoch")
        func begin(_ key: String, settled: Bool) throws -> String {
            try journal.beginBrowserAction(requestID: key, idempotencyKey: key, encodedRequest: Data(key.utf8), settled: settled).0
        }
        // The process ends here in a crash: no outcome is ever recorded.
        _ = try begin("crashed-click", settled: true)
        XCTAssertNoThrow(try journal.ensureMutationAdmission())
        let done = try begin("slow-page", settled: true)
        try journal.recordSettledOutcome(actionID: done, requestID: "slow-page", dispatch: lost.dispatch, outcome: lost.outcome, code: "BROWSER_WORKER_IO")
        XCTAssertNoThrow(try journal.ensureMutationAdmission())
        // The same key is still refused, so nothing is sent twice.
        XCTAssertThrowsError(try journal.checkBrowserReplay(idempotencyKey: "crashed-click", encodedRequest: Data("crashed-click".utf8)))
        XCTAssertTrue(try journal.recent(limit: 20).contains { $0.eventType == "action.outcome_committed" })
        // Submissions through profiles keep their fence.
        _ = try begin("profile-submit", settled: false)
        XCTAssertThrowsError(try journal.ensureMutationAdmission()) { XCTAssertEqual(($0 as? DriverError)?.code, "JOURNAL_RECOVERY_REQUIRED") }
    }
}
