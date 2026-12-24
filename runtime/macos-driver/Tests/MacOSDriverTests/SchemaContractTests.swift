import CoreFoundation
import Foundation
import XCTest
@testable import MacOSDriver

final class SchemaContractTests: XCTestCase {
    func testEveryCurrentCommandEnvelopeConformsToPublicSchema() throws {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let schemaData = try Data(contentsOf: package.appendingPathComponent("Schemas/macos-driver.schema.json"))
        let schema = try XCTUnwrap(JSONSerialization.jsonObject(with: schemaData) as? [String: Any])
        let date = "2026-09-28T00:00:00Z"
        let app = AppInfo(pid: 42, bundleID: "com.example.fixture", name: "Fixture", active: true, startTimeNS: "1000000", startTimeClock: "unix_epoch", startTimeResolutionNS: "1000000", generationToken: "com.example.fixture:42:1000000")
        let capability = Capability(operation: "observe.ax", implementation: "implemented", readiness: "ready", qualification: "available_untested", modelConsumption: "structured_text", hostPolicy: "unknown")
        let element = UIElement(ref: "snapshot-1:0", role: "AXWindow", subrole: nil, title: "Fixture", identifier: nil, help: nil, value: nil, enabled: true, focused: true, frame: nil, unknownReasons: [:], actions: [], children: [])
        let observation = Observation(snapshotID: "snapshot-1", observedAt: date, process: app, windowTitle: "Fixture", elements: [element], coverage: Coverage(maxNodes: 1500, returnedNodes: 1, truncated: false, scope: "one_window"), coordinateSpace: "accessibility_screen_points")
        let receipt = CaptureReceipt(artifactID: "artifact-1", path: "/tmp/window.png", mimeType: "image/png", width: 800, height: 600, sha256: String(repeating: "a", count: 64), createdAt: date)
        let action = ActionResult(requestID: "request-1", actionID: "action-1", dispatch: "dispatched", outcome: "dispatched", verification: "dispatched_unverified", message: nil)
        let metrics = ProcessMetrics(sampledAt: date, process: app, cpu: CPUCounters(userNS: "20", systemNS: "5", clock: "mach_absolute_converted", cumulative: true), memory: ProcessMemory(residentBytes: "4096", virtualBytes: "8192", pageins: "1", source: "proc_pidinfo_PROC_PIDTASKINFO"))
        let event = JournalRecord(sequence: 1, eventID: "event-1", runID: "run-1", sessionID: "session-1", episodeID: "episode-1", attemptID: "attempt-1", actionID: "action-1", requestID: "request-1", eventType: "action.intent_committed", timestamp: date, monotonicNS: "1", clock: "dispatch_uptime", details: "{}")
        let summary = EpisodeSummary(episodeID: "episode-1", eventCount: 1, actionCount: 1, outcomeCounts: [:], eventTypes: ["action.intent_committed": 1], hasUncertainDispatch: false)
        let manifestEntry = ArtifactManifestRecord(artifactID: "artifact-1", requestID: "capture-1", path: "/tmp/a.png", mimeType: "image/png", width: 10, height: 10, sha256: String(repeating: "a", count: 64), createdAt: date)
        let doctor = DoctorReport(product: "macos-driver", version: "0.1.0", osVersion: "15.0", architecture: "arm64", guiSession: "unknown", accessibilityTrusted: false, capabilities: [capability], targetPolicy: TargetPolicyReport(defaultDecision: "unknown", explicitDenials: ["com.openai.codex"]))

        let outputs: [(String, Data)] = [
            ("macos.driver.doctor", try JSONEncoder.prettySorted.encode(Envelope(schema: "macos.driver.doctor", schemaVersion: 1, result: doctor))),
            ("macos.driver.app_list", try JSONEncoder.prettySorted.encode(Envelope(schema: "macos.driver.app_list", schemaVersion: 1, result: [app]))),
            ("macos.driver.observation", try JSONEncoder.prettySorted.encode(Envelope(schema: "macos.driver.observation", schemaVersion: 1, result: observation))),
            ("macos.driver.artifact", try JSONEncoder.prettySorted.encode(Envelope(schema: "macos.driver.artifact", schemaVersion: 1, result: receipt))),
            ("macos.driver.action_result", try JSONEncoder.prettySorted.encode(Envelope(schema: "macos.driver.action_result", schemaVersion: 1, result: action))),
            ("macos.driver.process_metrics", try JSONEncoder.prettySorted.encode(Envelope(schema: "macos.driver.process_metrics", schemaVersion: 1, result: metrics))),
            ("macos.driver.event_export", try JSONEncoder.prettySorted.encode(Envelope(schema: "macos.driver.event_export", schemaVersion: 1, result: [event]))),
            ("macos.driver.episode_summary", try JSONEncoder.prettySorted.encode(Envelope(schema: "macos.driver.episode_summary", schemaVersion: 1, result: summary))),
            ("macos.driver.artifact_manifest", try JSONEncoder.prettySorted.encode(Envelope(schema: "macos.driver.artifact_manifest", schemaVersion: 1, result: [manifestEntry]))),
            ("macos.driver.replay", try JSONEncoder.prettySorted.encode(Envelope(schema: "macos.driver.replay", schemaVersion: 1, result: ReplayOutput(mode: "evidence_playback", executor: "absent", events: [event])))),
            ("macos.driver.error", try JSONEncoder.prettySorted.encode(Envelope(schema: "macos.driver.error", schemaVersion: 1, result: ["code": "UNSUPPORTED", "message": "Not implemented."])) ),
            ("macos.driver.browser", try JSONSerialization.data(withJSONObject: ["schema": "macos.driver.browser", "schema_version": 1, "request_id": "browser-1", "result": ["open": false]], options: [.sortedKeys]))
        ]

        for (expectedName, data) in outputs {
            let instance = try JSONSerialization.jsonObject(with: data)
            try validate(instance: instance, against: schema, root: schema, path: expectedName)
        }
        for exampleName in ["request-doctor.json", "request-action.json"] {
            let example = try Data(contentsOf: package.appendingPathComponent("Examples").appendingPathComponent(exampleName))
            let instance = try JSONSerialization.jsonObject(with: example)
            try validate(instance: instance, against: schema, root: schema, path: exampleName)
            if exampleName == "request-action.json" {
                XCTAssertThrowsError(try DriverRequestDecoder.decode(example)) { error in
                    XCTAssertEqual((error as? DriverError)?.code, "MIGRATION_REQUIRED")
                }
            } else {
                _ = try DriverRequestDecoder.decode(example)
            }
        }

        let browserOpen = Data(#"{"schema":"macos.driver.request","schema_version":1,"request_id":"browser-open-1","operation":"browser.session.open","payload":{"endpoint":"http://127.0.0.1:9222","target_ids":["0123456789abcdef"]}}"#.utf8)
        try validate(instance: JSONSerialization.jsonObject(with: browserOpen), against: schema, root: schema, path: "browser-open")
        XCTAssertEqual(try DriverRequestDecoder.decode(browserOpen).operation, "browser.session.open")
        let browserUnknownField = Data(#"{"schema":"macos.driver.request","schema_version":1,"request_id":"browser-open-2","operation":"browser.session.open","payload":{"endpoint":"http://127.0.0.1:9222","target_ids":["0123456789abcdef"],"launch":true}}"#.utf8)
        XCTAssertThrowsError(try DriverRequestDecoder.decode(browserUnknownField))
    }

    func testPhaseSevenOperationContracts() throws {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let schema = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: package.appendingPathComponent("Schemas/macos-driver.schema.json"))) as? [String: Any])
        let operations: [(String, [String: Any])] = [
            ("browser.launch", ["sites": ["example.com"], "url": "https://example.com/", "profile": "work", "headless": true, "idempotency_key": "k"]),
            ("browser.sites.allow", ["sites": ["example.com", "localhost:3000"], "idempotency_key": "k"]),
            ("browser.snapshot", ["view": "controls", "query": "Search", "max_chars": 4000]),
            ("browser.text", ["offset": 100, "max_chars": 4000]),
            ("browser.screenshot", ["full_page": false]),
            ("browser.navigate", ["url": "https://example.com/", "idempotency_key": "k"]),
            ("browser.navigate", ["go": "back", "idempotency_key": "k"]),
            ("browser.tabs.create", ["url": "https://example.com/", "idempotency_key": "k"]),
            ("browser.tabs.close", ["target_id": "target-1", "idempotency_key": "k"]),
            ("browser.pointer", ["kind": "click", "ref": "e12", "idempotency_key": "k"]),
            ("browser.pointer", ["kind": "drag", "ref": "e12", "to_x": 10, "to_y": 20, "idempotency_key": "k"]),
            ("browser.pointer", ["kind": "wheel", "x": 10, "y": 20, "dy": -300, "idempotency_key": "k"]),
            ("browser.keys", ["ref": "f1e2", "text": "words", "press": "Enter", "idempotency_key": "k"]),
            ("browser.fill", ["ref": "e12", "value": "", "idempotency_key": "k"]),
            ("browser.wait", ["ref": "snapshot:1", "predicate": "visible", "timeout_ms": 100]),
            ("browser.cancel", ["request_id": "waiting-1"]),
            ("browser.popups.list", [:]),
            ("browser.popups.authorize", ["target_id": "target-2", "opener_target_id": "target-1"]),
            ("browser.files.upload", ["ref": "snapshot:1", "source_root": "/private/tmp/fixture", "path": "/private/tmp/fixture/file", "sha256": String(repeating: "a", count: 64), "idempotency_key": "upload-1"]),
            ("browser.downloads.save", ["download_id": "download-1", "output_dir": "/private/tmp/fixture", "filename": "file"]),
            ("browser.handoff.prepare", ["bundle_id": "com.google.Chrome"]),
            ("browser.handoff.complete", ["handoff_token": "handoff-1"]),
            ("profile.native.prepare", ["bundle_id": "com.example.fixture", "pid": 42, "window_title": "Fixture", "text": "draft", "destination": "Fixture inbox", "allow_foreground": true, "idempotency_key": "native-1"]),
            ("profile.native.submit", ["prepare_token": "native-1", "idempotency_key": "native-2", "allow_foreground": true]),
            ("profile.native.reconcile", ["prepare_token": "native-1"])
        ]
        for (operation, payload) in operations {
            let envelope: [String: Any] = ["schema": "macos.driver.request", "schema_version": 1, "request_id": "test", "operation": operation, "payload": payload]
            let data = try JSONSerialization.data(withJSONObject: envelope)
            XCTAssertEqual(try DriverRequestDecoder.decode(data).operation, operation)
            try validate(instance: envelope, against: schema, root: schema, path: operation)
            var unknown = envelope; var fields = payload; fields["unexpected"] = true; unknown["payload"] = fields
            XCTAssertThrowsError(try DriverRequestDecoder.decode(JSONSerialization.data(withJSONObject: unknown)))
        }
    }

    private func validate(instance: Any, against schema: [String: Any], root: [String: Any], path: String) throws {
        if let reference = schema["$ref"] as? String, reference.hasPrefix("#/$defs/") {
            let key = String(reference.dropFirst("#/$defs/".count))
            guard let definitions = root["$defs"] as? [String: Any], let target = definitions[key] as? [String: Any] else {
                throw XCTFailure(path + ": unresolved reference " + reference)
            }
            try validate(instance: instance, against: target, root: root, path: path)
        }
        if let branches = schema["oneOf"] as? [[String: Any]] {
            let successes = branches.filter { (try? validate(instance: instance, against: $0, root: root, path: path)) != nil }
            guard successes.count == 1 else { throw XCTFailure(path + ": expected exactly one matching schema, got \(successes.count)") }
        }
        if let branches = schema["anyOf"] as? [[String: Any]] {
            guard branches.contains(where: { (try? validate(instance: instance, against: $0, root: root, path: path)) != nil }) else {
                throw XCTFailure(path + ": no anyOf branch matched")
            }
        }
        if let branches = schema["allOf"] as? [[String: Any]] {
            for branch in branches { try validate(instance: instance, against: branch, root: root, path: path) }
        }
        if let expected = schema["const"], !equal(instance, expected) { throw XCTFailure(path + ": constant mismatch") }
        if let values = schema["enum"] as? [Any], !values.contains(where: { equal(instance, $0) }) { throw XCTFailure(path + ": enum mismatch") }
        if let types = schema["type"] as? [String] {
            guard types.contains(where: { matches(instance, type: $0) }) else { throw XCTFailure(path + ": type mismatch; expected \(types)") }
        } else if let type = schema["type"] as? String, !matches(instance, type: type) {
            throw XCTFailure(path + ": type mismatch; expected \(type)")
        }
        if let object = instance as? [String: Any] {
            if let maximum = schema["maxProperties"] as? Int, object.count > maximum { throw XCTFailure(path + ": object exceeds maxProperties") }
            for key in schema["required"] as? [String] ?? [] where object[key] == nil {
                throw XCTFailure(path + ": missing required property \(key)")
            }
            let properties = schema["properties"] as? [String: Any] ?? [:]
            for (key, value) in object {
                if let propertySchema = properties[key] as? [String: Any] {
                    try validate(instance: value, against: propertySchema, root: root, path: path + "." + key)
                } else if let additional = schema["additionalProperties"] as? [String: Any] {
                    try validate(instance: value, against: additional, root: root, path: path + "." + key)
                } else if schema["additionalProperties"] as? Bool == false {
                    throw XCTFailure(path + ": unexpected property " + key)
                }
            }
        }
        if let array = instance as? [Any] {
            if let maximum = schema["maxItems"] as? Int, array.count > maximum { throw XCTFailure(path + ": array exceeds maxItems") }
            if let items = schema["items"] as? [String: Any] {
                for (index, value) in array.enumerated() { try validate(instance: value, against: items, root: root, path: path + "[\(index)]") }
            }
        }
        if let string = instance as? String {
            if let maximum = schema["maxLength"] as? Int, string.count > maximum { throw XCTFailure(path + ": string exceeds maxLength") }
            if let minimum = schema["minLength"] as? Int, string.count < minimum { throw XCTFailure(path + ": string is shorter than minLength") }
            if let pattern = schema["pattern"] as? String,
               string.range(of: pattern, options: .regularExpression) == nil { throw XCTFailure(path + ": string pattern mismatch") }
        }
        if let number = instance as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            if let minimum = schema["minimum"] as? Double, number.doubleValue < minimum { throw XCTFailure(path + ": below minimum") }
            if let maximum = schema["maximum"] as? Double, number.doubleValue > maximum { throw XCTFailure(path + ": above maximum") }
        }
        if schema["format"] as? String == "date-time", let value = instance as? String,
           ISO8601DateFormatter().date(from: value) == nil { throw XCTFailure(path + ": invalid date-time") }
    }

    private func matches(_ value: Any, type: String) -> Bool {
        switch type {
        case "object": return value is [String: Any]
        case "array": return value is [Any]
        case "string": return value is String
        case "boolean": return value is Bool
        case "integer":
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return false }
            return number.doubleValue.rounded(.towardZero) == number.doubleValue
        case "number": return value is NSNumber && !(value is Bool)
        case "null": return value is NSNull
        default: return false
        }
    }

    private func equal(_ lhs: Any, _ rhs: Any) -> Bool {
        if let left = lhs as? NSNumber, let right = rhs as? NSNumber { return left == right }
        if let left = lhs as? String, let right = rhs as? String { return left == right }
        if lhs is NSNull, rhs is NSNull { return true }
        return false
    }
}

private struct XCTFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
