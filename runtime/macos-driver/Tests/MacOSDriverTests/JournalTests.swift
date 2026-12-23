import Darwin
import Foundation
import SQLite3
import XCTest
@testable import MacOSDriver

final class JournalTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("macos-driver-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        _ = chmod(url.path, 0o700)
        return url
    }

    private func request(text: String? = nil) -> ActionRequest {
        ActionRequest(
            schema: "macos.driver.action_request",
            schemaVersion: 1,
            requestID: "request-1",
            idempotencyKey: "key-1",
            target: Target(
                pid: 42,
                bundleID: "com.example.fixture",
                processStartTimeNS: "1000000",
                windowTitle: "Fixture",
                ref: "snapshot-1:0",
                snapshotID: "snapshot-1",
                expectedRole: "AXWindow",
                expectedTitle: "Fixture",
                expectedIdentifier: nil
            ),
            action: Action(kind: text == nil ? "press" : "replace_text", text: text, expectedValue: text == nil ? nil : ""),
            timeoutMS: 5000,
            allowForeground: true,
            episodeID: "episode-1"
        )
    }

    func testEvidenceReplayKeepsUnknownOutcomeAndHasNoExecutor() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = try Journal(directory: directory)
        let source = request()
        let (actionID, _) = try journal.begin(request: source, encodedRequest: Data("synthetic-action".utf8))
        try journal.markDispatchPossible(actionID: actionID, requestID: source.requestID)
        try journal.finish(actionID: actionID, requestID: source.requestID, dispatch: "may_have_dispatched", outcome: "outcome_unknown", verification: "unknown", message: nil)
        let bundle = directory.appendingPathComponent("export", isDirectory: true)
        _ = try EvidenceReplay.export(journal: journal, outputPath: bundle.path)
        let replay = try EvidenceReplay.replay(bundlePath: bundle.path)
        XCTAssertEqual(replay.executor, "absent")
        XCTAssertFalse(replay.complete)
        XCTAssertTrue(replay.gaps.contains { $0.hasPrefix("action_outcome_unknown:") })
        XCTAssertEqual(replay.actions.first?.outcome, "outcome_unknown")
    }

    func testEvidenceReplayRejectsChangedEventBytes() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = try Journal(directory: directory)
        let source = request()
        let (actionID, _) = try journal.begin(request: source, encodedRequest: Data("synthetic-action".utf8))
        try journal.markDispatchPossible(actionID: actionID, requestID: source.requestID)
        try journal.finish(actionID: actionID, requestID: source.requestID, dispatch: "may_have_dispatched", outcome: "outcome_unknown", verification: "unknown", message: nil)
        let bundle = directory.appendingPathComponent("export", isDirectory: true)
        _ = try EvidenceReplay.export(journal: journal, outputPath: bundle.path)
        let eventFile = bundle.appendingPathComponent("events.json")
        try Data("{}".utf8).write(to: eventFile)
        XCTAssertThrowsError(try EvidenceReplay.replay(bundlePath: bundle.path))
    }

    func testEvidenceReplayRejectsManifestPathTraversal() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = try Journal(directory: directory)
        let bundle = directory.appendingPathComponent("export", isDirectory: true)
        _ = try EvidenceReplay.export(journal: journal, outputPath: bundle.path)
        let manifestURL = bundle.appendingPathComponent("manifest.json")
        var manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
        manifest["events_path"] = "../outside.json"
        try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)
        XCTAssertThrowsError(try EvidenceReplay.replay(bundlePath: bundle.path))
    }

    func testNativeProfilePendingAdmissionAndAtomicReceiptRecovery() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = try Journal(directory: directory)
        var record = NativeProfileRecord(token: "native-token", bundle: "com.example.fixture", pid: 42, processStart: "123", window: "Fixture", destination: "Fixture inbox", digest: journal.profileDigest("private draft"), baseline: ["old-receipt"], state: "dispatch_possible", expires: 9999999999, submitKeyDigest: journal.profileKeyDigest("native-key"))
        try journal.saveNativeProfile(record)
        XCTAssertThrowsError(try journal.ensureMutationAdmission())
        XCTAssertNoThrow(try journal.ensureMutationAdmission(excludingNativeProfile: record.token))
        XCTAssertNotEqual(record.digest, "private draft")
        let (actionID, _) = try journal.beginBrowserAction(requestID: "native-test", idempotencyKey: "native-key", encodedRequest: Data("fixture".utf8))
        try journal.markDispatchPossible(actionID: actionID, requestID: "native-test")
        try journal.finish(actionID: actionID, requestID: "native-test", dispatch: "may_have_dispatched", outcome: "outcome_unknown", verification: "unknown", message: nil)
        try journal.acceptNativeProfile(record, requestID: "native-test", receipt: "new-receipt")
        record = try journal.nativeProfile(token: record.token)
        XCTAssertEqual(record.state, "accepted")
        XCTAssertNoThrow(try journal.ensureMutationAdmission())
        try journal.acceptNativeProfile(record, requestID: "native-test", receipt: "new-receipt")
        XCTAssertEqual(try journal.recent(limit: 20).filter { $0.eventType == "native.profile.reconciled" }.count, 1)
        XCTAssertThrowsError(try journal.requireUnusedProfileKey("native-key"))
    }

    func testIntentBlocksNewMutationsUntilTerminalOutcome() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = try Journal(directory: directory)
        let item = request()
        let data = try JSONEncoder.sorted.encode(item)
        let (actionID, existing) = try journal.begin(request: item, encodedRequest: data)
        XCTAssertFalse(existing)
        XCTAssertThrowsError(try journal.ensureMutationAdmission())
        try journal.finish(actionID: actionID, requestID: item.requestID, dispatch: "dispatched", outcome: "verified", verification: "satisfied", message: nil)
        XCTAssertNoThrow(try journal.ensureMutationAdmission())
    }

    func testTerminalReceiptCannotBeOverwrittenByLaterErrorHandling() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = try Journal(directory: directory)
        let item = request()
        let (actionID, _) = try journal.begin(request: item, encodedRequest: JSONEncoder.sorted.encode(item))
        try journal.finish(actionID: actionID, requestID: item.requestID, dispatch: "not_dispatched", outcome: "foreground_changed", verification: "not_requested", message: nil)
        try journal.finish(actionID: actionID, requestID: item.requestID, dispatch: "not_dispatched", outcome: "rejected", verification: "not_requested", message: "catch cleanup")
        let records = try journal.recent(limit: 10)
        let outcome = try XCTUnwrap(records.first { $0.eventType == "action.outcome_committed" })
        XCTAssertTrue(outcome.details.contains("foreground_changed"))
        XCTAssertFalse(outcome.details.contains("catch cleanup"))
    }

    func testBrowserReceiptReconciliationIsIdempotent() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = try Journal(directory: directory)
        let encoded = Data("{\"operation\":\"browser.action\"}".utf8)
        let (actionID, existing) = try journal.beginBrowserAction(requestID: "browser-request", idempotencyKey: "browser-key", encodedRequest: encoded)
        XCTAssertFalse(existing)
        try journal.markDispatchPossible(actionID: actionID, requestID: "browser-request")
        try journal.finish(actionID: actionID, requestID: "browser-request", dispatch: "may_have_dispatched", outcome: "outcome_unknown", verification: "pending_reconciliation", message: nil)
        try journal.resolveBrowserAction(actionID: actionID, requestID: "browser-request", acceptanceID: "receipt-1", destination: "fixture")
        try journal.resolveBrowserAction(actionID: actionID, requestID: "browser-request", acceptanceID: "receipt-1", destination: "fixture")
        let records = try journal.recent(limit: 20)
        XCTAssertEqual(records.filter { $0.eventType == "browser.action.reconciled" }.count, 1)
    }

    func testUnresolvedIntentRemainsBlockedAfterJournalReopen() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            let journal = try Journal(directory: directory)
            let item = request()
            _ = try journal.begin(request: item, encodedRequest: JSONEncoder.sorted.encode(item))
        }
        let reopened = try Journal(directory: directory)
        XCTAssertThrowsError(try reopened.ensureMutationAdmission())
    }

    func testDispatchPossibleIsDurableBeforeInputAndNeverLooksUnsentAfterCrash() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            let journal = try Journal(directory: directory)
            let item = request()
            let (actionID, _) = try journal.begin(request: item, encodedRequest: JSONEncoder.sorted.encode(item))
            try journal.markDispatchPossible(actionID: actionID, requestID: item.requestID)
        }
        let reopened = try Journal(directory: directory)
        XCTAssertThrowsError(try reopened.ensureMutationAdmission())
        let records = try reopened.recent(limit: 20)
        let marker = try XCTUnwrap(records.first { $0.eventType == "action.dispatch_possible" })
        XCTAssertEqual(marker.episodeID, "episode-1")
        XCTAssertEqual(marker.clock, "dispatch_uptime")
        XCTAssertFalse(records.map(\.details).joined().contains("not_dispatched"))
    }

    func testInjectedIntentCommitFailureLeavesRecoverableDurableIntent() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let item = request()
        XCTAssertThrowsError(try Journal(directory: directory, faultPoints: [.afterIntentCommit])
            .begin(request: item, encodedRequest: JSONEncoder.sorted.encode(item)))
        let reopened = try Journal(directory: directory)
        XCTAssertThrowsError(try reopened.ensureMutationAdmission())
        XCTAssertEqual(try reopened.recent(limit: 10).first?.eventType, "action.intent_committed")
    }

    func testFailedOutcomeCommitRetainsPossibleDispatchAndEpisodeSummaryIsRedacted() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let item = request(text: "synthetic secret")
        let encoded = try JSONEncoder.sorted.encode(item)
        let journal = try Journal(directory: directory, faultPoints: [.beforeFinishCommit])
        let (actionID, _) = try journal.begin(request: item, encodedRequest: encoded)
        try journal.markDispatchPossible(actionID: actionID, requestID: item.requestID)
        XCTAssertThrowsError(try journal.finish(actionID: actionID, requestID: item.requestID, dispatch: "dispatched", outcome: "verified", verification: "satisfied", message: nil))
        let summary = try journal.episodeSummary(episodeID: "episode-1")
        XCTAssertTrue(summary.hasUncertainDispatch)
        XCTAssertEqual(summary.eventCount, 2)
        XCTAssertFalse(String(decoding: try JSONEncoder.sorted.encode(summary), as: UTF8.self).contains("synthetic secret"))
        XCTAssertThrowsError(try journal.ensureMutationAdmission())
    }

    func testRetentionRemovesOldResolvedHistoryButKeepsUnresolvedIntent() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = try Journal(directory: directory)
        let completed = request()
        let (completedID, _) = try journal.begin(request: completed, encodedRequest: JSONEncoder.sorted.encode(completed))
        try journal.finish(actionID: completedID, requestID: completed.requestID, dispatch: "not_dispatched", outcome: "rejected", verification: "not_requested", message: nil)
        let pending = ActionRequest(schema: completed.schema, schemaVersion: 1, requestID: "request-pending", idempotencyKey: "key-pending", target: completed.target, action: completed.action, timeoutMS: 5000, allowForeground: true, episodeID: "episode-pending")
        _ = try journal.begin(request: pending, encodedRequest: JSONEncoder.sorted.encode(pending))
        let receipt = CaptureReceipt(artifactID: "old-artifact", path: "/tmp/old.png", mimeType: "image/png", width: 10, height: 10, sha256: String(repeating: "b", count: 64), createdAt: "2000-01-01T00:00:00Z")
        try journal.recordArtifact(receipt, requestID: "capture-old")

        var database: OpaquePointer?
        let path = directory.appendingPathComponent("journal.sqlite").path
        XCTAssertEqual(sqlite3_open(path, &database), SQLITE_OK)
        defer { sqlite3_close(database) }
        XCTAssertEqual(sqlite3_exec(database, "UPDATE actions SET created_at='2000-01-01T00:00:00Z'", nil, nil, nil), SQLITE_OK)
        try journal.prune(now: Date())
        let records = try journal.recent(limit: 20)
        XCTAssertTrue(records.allSatisfy { $0.actionID != completedID })
        XCTAssertTrue(records.contains { $0.eventType == "action.intent_committed" && $0.requestID == "request-pending" })
        XCTAssertTrue(try journal.artifactManifest().isEmpty)
        XCTAssertThrowsError(try journal.ensureMutationAdmission())
    }

    func testCaptureArtifactManifestPersistsChecksumAndRequestCorrelation() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = try Journal(directory: directory)
        let receipt = CaptureReceipt(artifactID: "artifact-1", path: "/tmp/capture.png", mimeType: "image/png", width: 20, height: 10, sha256: String(repeating: "a", count: 64), createdAt: ISO8601DateFormatter().string(from: Date()))
        try journal.recordArtifact(receipt, requestID: "capture-request")
        let manifest = try journal.artifactManifest(limit: 500)
        XCTAssertEqual(manifest.count, 1)
        XCTAssertEqual(manifest[0].sha256, receipt.sha256)
        XCTAssertEqual(manifest[0].requestID, "capture-request")
    }

    func testPermissiveJournalDirectoryIsRefusedWithoutChangingItsMode() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = chmod(directory.path, 0o755)
        XCTAssertThrowsError(try Journal(directory: directory)) { error in
            XCTAssertEqual((error as? DriverError)?.code, "JOURNAL_PERMISSION_REQUIRED")
        }
        var info = stat()
        XCTAssertEqual(lstat(directory.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o755)
    }

    func testMissingFingerprintKeyDoesNotSilentlyInitializeASecondStore() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        do { _ = try Journal(directory: directory) }
        try FileManager.default.removeItem(at: directory.appendingPathComponent("fingerprint.key"))
        XCTAssertThrowsError(try Journal(directory: directory)) { error in
            XCTAssertEqual((error as? DriverError)?.code, "JOURNAL_INCOMPLETE")
        }
    }

    func testUnknownJournalMarkerIsPreservedAndRejected() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        do { _ = try Journal(directory: directory) }
        let marker = directory.appendingPathComponent("store.marker")
        try Data("unknown-version\n".utf8).write(to: marker)
        XCTAssertThrowsError(try Journal(directory: directory)) { error in
            XCTAssertEqual((error as? DriverError)?.code, "JOURNAL_VERSION_UNSUPPORTED")
        }
        XCTAssertEqual(try String(contentsOf: marker, encoding: .utf8), "unknown-version\n")
    }

    func testSameIdempotencyKeyNeverDispatchesAgainAndChangedPayloadConflicts() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = try Journal(directory: directory)
        let first = request(text: "synthetic secret")
        let encoded = try JSONEncoder.sorted.encode(first)
        let (actionID, _) = try journal.begin(request: first, encodedRequest: encoded)
        try journal.finish(actionID: actionID, requestID: first.requestID, dispatch: "dispatched", outcome: "verified", verification: "satisfied", message: nil)
        let replay = try XCTUnwrap(journal.existingResult(request: first, encodedRequest: encoded))
        XCTAssertEqual(replay.actionID, actionID)
        XCTAssertEqual(replay.outcome, "verified")

        let changed = request(text: "different synthetic secret")
        XCTAssertThrowsError(try journal.existingResult(request: changed, encodedRequest: JSONEncoder.sorted.encode(changed))) { error in
            XCTAssertEqual((error as? DriverError)?.code, "IDEMPOTENCY_CONFLICT")
        }
        let records = try journal.recent(limit: 20)
        XCTAssertFalse(records.map(\.details).joined().contains("synthetic secret"))
    }

    func testHostPolicyDeniesCodexBeforeBackendUse() {
        XCTAssertEqual(HostPolicy.decision(bundleID: "com.openai.codex"), "denied")
        XCTAssertThrowsError(try HostPolicy.requirePermitted(bundleID: "com.openai.codex")) { error in
            XCTAssertEqual((error as? DriverError)?.code, "POLICY_DENIED")
        }
        XCTAssertEqual(HostPolicy.decision(bundleID: "com.example.fixture"), "unknown")
    }

    func testSnapshotReferencesAreBoundToTarget() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = try Journal(directory: directory)
        let element = UIElement(ref: "snapshot-1:0", role: "AXWindow", subrole: nil, title: "Fixture", identifier: nil, help: nil, value: nil, enabled: true, focused: true, frame: nil, unknownReasons: [:], actions: [], children: [])
        let app = AppInfo(pid: 42, bundleID: "com.example.fixture", name: "Fixture", active: true, startTimeNS: "1000000", startTimeClock: "unix_epoch", startTimeResolutionNS: "1000000", generationToken: "fixture:42:1000000")
        let observation = Observation(snapshotID: "snapshot-1", observedAt: ISO8601DateFormatter().string(from: Date()), process: app, windowTitle: "Fixture", elements: [element], coverage: Coverage(maxNodes: 1500, returnedNodes: 1, truncated: false, scope: "one_window"), coordinateSpace: "accessibility_screen_points")
        try journal.save(observation)
        XCTAssertTrue(try journal.validate(ref: "snapshot-1:0", snapshotID: "snapshot-1", target: request().target))
        XCTAssertFalse(try journal.validate(ref: "snapshot-1:0", snapshotID: "snapshot-1", target: Target(pid: 99, bundleID: "com.example.fixture", processStartTimeNS: "1000000", windowTitle: "Fixture", ref: "snapshot-1:0", snapshotID: "snapshot-1", expectedRole: "AXWindow", expectedTitle: "Fixture", expectedIdentifier: nil)))
    }

    func testActionRequestDecoderRejectsUnknownFieldsBeforeExecution() throws {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder.sorted.encode(request()))) as! [String: Any]
        object["unexpected"] = true
        let data = try JSONSerialization.data(withJSONObject: object)
        XCTAssertThrowsError(try ActionRequestDecoder.decode(data)) { error in
            XCTAssertEqual((error as? DriverError)?.code, "INVALID_REQUEST")
        }
    }

    func testActionRequestDecoderRejectsProtocolMismatchAndUnsupportedActions() throws {
        var versioned = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder.sorted.encode(request()))) as! [String: Any]
        versioned["schema_version"] = 2
        XCTAssertThrowsError(try ActionRequestDecoder.decode(JSONSerialization.data(withJSONObject: versioned))) { error in
            XCTAssertEqual((error as? DriverError)?.code, "PROTOCOL_MISMATCH")
        }

        var unsupported = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder.sorted.encode(request()))) as! [String: Any]
        unsupported["action"] = ["kind": "scroll"]
        XCTAssertThrowsError(try ActionRequestDecoder.decode(JSONSerialization.data(withJSONObject: unsupported))) { error in
            XCTAssertEqual((error as? DriverError)?.code, "UNSUPPORTED")
        }
    }

    func testScrollToVisibleRequestIsExplicitAndRejectsTextPayload() throws {
        var supported = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder.sorted.encode(request()))) as! [String: Any]
        supported["action"] = ["kind": "scroll_to_visible"]
        XCTAssertEqual(try ActionRequestDecoder.decode(JSONSerialization.data(withJSONObject: supported)).action.kind, "scroll_to_visible")
        supported["action"] = ["kind": "scroll_to_visible", "text": "unexpected"]
        XCTAssertThrowsError(try ActionRequestDecoder.decode(JSONSerialization.data(withJSONObject: supported)))
    }

    func testInteractionAdmissionRejectsFocusLossAndUnknownDisabledState() throws {
        XCTAssertThrowsError(try InteractionAdmission.validate(frontmost: false, enabled: true)) { error in
            XCTAssertEqual((error as? DriverError)?.code, "FOREGROUND_CHANGED")
        }
        XCTAssertThrowsError(try InteractionAdmission.validate(frontmost: true, enabled: nil)) { error in
            XCTAssertEqual((error as? DriverError)?.code, "PRECONDITION_FAILED")
        }
        XCTAssertThrowsError(try InteractionAdmission.validate(frontmost: true, enabled: false)) { error in
            XCTAssertEqual((error as? DriverError)?.code, "PRECONDITION_FAILED")
        }
        XCTAssertNoThrow(try InteractionAdmission.validate(frontmost: true, enabled: true))
    }

    func testMutationLeaseSerializesOwnedInputAndReleasesOnCleanup() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            let first = try MutationLease(directory: directory)
            XCTAssertThrowsError(try MutationLease(directory: directory)) { error in
                XCTAssertEqual((error as? DriverError)?.code, "LEASE_BUSY")
            }
            withExtendedLifetime(first) {}
        }
        XCTAssertNoThrow(try MutationLease(directory: directory))
    }

    func testActionRequestDecoderEnforcesTheInputByteLimit() {
        let data = Data(repeating: 0x20, count: 1_048_577)
        XCTAssertThrowsError(try ActionRequestDecoder.decode(data)) { error in
            XCTAssertEqual((error as? DriverError)?.code, "REQUEST_TOO_LARGE")
        }
    }

    func testCanonicalRequestRoutesAreValidatedBeforeDispatch() throws {
        let doctor = Data(#"{"schema":"macos.driver.request","schema_version":1,"request_id":"doctor-1","operation":"system.doctor","payload":{}}"#.utf8)
        XCTAssertEqual(try DriverRequestDecoder.decode(doctor).operation, "system.doctor")
        let artifacts = Data(#"{"schema":"macos.driver.request","schema_version":1,"request_id":"artifact-list-1","operation":"journal.artifacts","payload":{"limit":10}}"#.utf8)
        XCTAssertEqual(try DriverRequestDecoder.decode(artifacts).operation, "journal.artifacts")

        let unsupported = Data(#"{"schema":"macos.driver.request","schema_version":1,"request_id":"browser-1","operation":"browser.attach","payload":{}}"#.utf8)
        XCTAssertThrowsError(try DriverRequestDecoder.decode(unsupported)) { error in
            XCTAssertEqual((error as? DriverError)?.code, "UNSUPPORTED")
        }

        let unknownField = Data(#"{"schema":"macos.driver.request","schema_version":1,"request_id":"doctor-1","operation":"system.doctor","payload":{},"shell":"no"}"#.utf8)
        XCTAssertThrowsError(try DriverRequestDecoder.decode(unknownField)) { error in
            XCTAssertEqual((error as? DriverError)?.code, "INVALID_REQUEST")
        }
    }

    func testProtocolSchemaReferencesResolveAndExampleMatchesRuntimeDecoder() throws {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let schemaURL = package.appendingPathComponent("Schemas/macos-driver.schema.json")
        let schemaData = try Data(contentsOf: schemaURL)
        let schema = try XCTUnwrap(JSONSerialization.jsonObject(with: schemaData) as? [String: Any])
        let definitions = try XCTUnwrap(schema["$defs"] as? [String: Any])
        XCTAssertNotNil(schema["oneOf"] as? [Any])
        XCTAssertTrue(definitions.keys.contains("actionRequest"))
        XCTAssertTrue(definitions.keys.contains("doctorEnvelope"))
        for reference in localReferences(in: schema) {
            let name = String(reference.dropFirst("#/$defs/".count))
            XCTAssertNotNil(definitions[name], "Unresolved schema reference: \(reference)")
        }

        let exampleURL = package.appendingPathComponent("Examples/action-press.json")
        let example = try Data(contentsOf: exampleURL)
        XCTAssertEqual(try ActionRequestDecoder.decode(example).action.kind, "press")
    }

    private func localReferences(in value: Any) -> [String] {
        if let object = value as? [String: Any] {
            return object.flatMap { key, child in
                (key == "$ref" ? [child as? String].compactMap { $0 } : []) + localReferences(in: child)
            }.filter { $0.hasPrefix("#/$defs/") }
        }
        if let array = value as? [Any] {
            return array.flatMap(localReferences(in:))
        }
        return []
    }
}
