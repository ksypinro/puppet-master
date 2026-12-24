import CoreFoundation
import Foundation

struct Envelope<T: Encodable>: Encodable {
    let schema: String
    let schemaVersion: Int
    let result: T

    enum CodingKeys: String, CodingKey {
        case schema
        case schemaVersion = "schema_version"
        case result
    }
}

struct DriverError: Error, LocalizedError {
    let code: String
    let message: String
    /// Set when the browser worker knows whether input could have reached the page.
    var dispatch: String? = nil
    var errorDescription: String { message }
}

struct Capability: Codable {
    let operation: String
    let implementation: String
    let readiness: String
    let qualification: String
    let modelConsumption: String
    let hostPolicy: String

    enum CodingKeys: String, CodingKey {
        case operation, implementation, readiness, qualification
        case modelConsumption = "model_consumption"
        case hostPolicy = "host_policy"
    }
}

struct DoctorReport: Encodable {
    let product: String
    let version: String
    let osVersion: String
    let architecture: String
    let guiSession: String
    let accessibilityTrusted: Bool
    let capabilities: [Capability]
    let targetPolicy: TargetPolicyReport
    var nativeSession: NativeDesktopSessionDiagnostic? = nil
    var mutationAdmission: String? = nil

    enum CodingKeys: String, CodingKey {
        case product, version
        case osVersion = "os_version"
        case architecture
        case guiSession = "gui_session"
        case accessibilityTrusted = "accessibility_trusted"
        case capabilities
        case targetPolicy = "target_policy"
        case nativeSession = "native_session"
        case mutationAdmission = "mutation_admission"
    }
}

struct TargetPolicyReport: Encodable {
    let defaultDecision: String
    let explicitDenials: [String]

    enum CodingKeys: String, CodingKey {
        case defaultDecision = "default_decision"
        case explicitDenials = "explicit_denials"
    }
}

struct AppInfo: Encodable {
    let pid: Int32
    let bundleID: String?
    let name: String
    let active: Bool
    let startTimeNS: String?
    let startTimeClock: String
    let startTimeResolutionNS: String
    let generationToken: String?

    enum CodingKeys: String, CodingKey {
        case pid, name, active
        case bundleID = "bundle_id"
        case startTimeNS = "start_time_ns"
        case startTimeClock = "start_time_clock"
        case startTimeResolutionNS = "start_time_resolution_ns"
        case generationToken = "generation_token"
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(pid, forKey: .pid)
        try values.encode(bundleID, forKey: .bundleID)
        try values.encode(name, forKey: .name)
        try values.encode(active, forKey: .active)
        try values.encode(startTimeNS, forKey: .startTimeNS)
        try values.encode(startTimeClock, forKey: .startTimeClock)
        try values.encode(startTimeResolutionNS, forKey: .startTimeResolutionNS)
        try values.encode(generationToken, forKey: .generationToken)
    }
}

struct UIElement: Encodable {
    let ref: String
    let role: String?
    let subrole: String?
    let title: String?
    let identifier: String?
    let help: String?
    let value: String?
    let enabled: Bool?
    let focused: Bool?
    let frame: ElementFrame?
    let unknownReasons: [String: String]
    let actions: [String]
    let children: [UIElement]

    enum CodingKeys: String, CodingKey {
        case ref, role, subrole, title, identifier, help, value, enabled, focused, frame, actions, children
        case unknownReasons = "unknown_reasons"
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(ref, forKey: .ref)
        try values.encode(role, forKey: .role)
        try values.encode(subrole, forKey: .subrole)
        try values.encode(title, forKey: .title)
        try values.encode(identifier, forKey: .identifier)
        try values.encode(help, forKey: .help)
        try values.encode(value, forKey: .value)
        try values.encode(enabled, forKey: .enabled)
        try values.encode(focused, forKey: .focused)
        try values.encode(frame, forKey: .frame)
        try values.encode(unknownReasons, forKey: .unknownReasons)
        try values.encode(actions, forKey: .actions)
        try values.encode(children, forKey: .children)
    }
}

struct ElementFrame: Encodable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    let space: String
}

struct Observation: Encodable {
    let snapshotID: String
    let observedAt: String
    let process: AppInfo
    let windowTitle: String?
    let elements: [UIElement]
    let coverage: Coverage
    let coordinateSpace: String

    enum CodingKeys: String, CodingKey {
        case process, elements, coverage
        case snapshotID = "snapshot_id"
        case observedAt = "observed_at"
        case windowTitle = "window_title"
        case coordinateSpace = "coordinate_space"
    }
}

struct Coverage: Encodable {
    let maxNodes: Int
    let returnedNodes: Int
    let truncated: Bool
    let scope: String

    enum CodingKeys: String, CodingKey {
        case truncated, scope
        case maxNodes = "max_nodes"
        case returnedNodes = "returned_nodes"
    }
}

struct ActionRequest: Codable {
    let schema: String
    let schemaVersion: Int
    let requestID: String
    let idempotencyKey: String
    let target: Target
    let action: Action
    let timeoutMS: Int
    let allowForeground: Bool
    let episodeID: String?

    enum CodingKeys: String, CodingKey {
        case schema, target, action
        case schemaVersion = "schema_version"
        case requestID = "request_id"
        case idempotencyKey = "idempotency_key"
        case timeoutMS = "timeout_ms"
        case allowForeground = "allow_foreground"
        case episodeID = "episode_id"
    }
}

enum InteractionAdmission {
    static func validate(frontmost: Bool, enabled: Bool?) throws {
        guard frontmost else {
            throw DriverError(code: "FOREGROUND_CHANGED", message: "The target app is no longer frontmost; nothing was dispatched.")
        }
        guard enabled == true else {
            throw DriverError(code: "PRECONDITION_FAILED", message: "The target is disabled or its enabled state is unavailable.")
        }
    }
}

enum ActionRequestDecoder {
    static func decode(_ data: Data) throws -> ActionRequest {
        guard data.count <= 1_048_576 else {
            throw DriverError(code: "REQUEST_TOO_LARGE", message: "Action request exceeds 1 MiB.")
        }
        let raw: Any
        do {
            raw = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw DriverError(code: "INVALID_REQUEST", message: "Action request is not valid JSON.")
        }
        guard let root = raw as? [String: Any] else {
            throw DriverError(code: "INVALID_REQUEST", message: "Action request must be a JSON object.")
        }
        try requireKeys(root, required: ["schema", "schema_version", "request_id", "idempotency_key", "target", "action", "timeout_ms", "allow_foreground"], allowed: ["schema", "schema_version", "request_id", "idempotency_key", "target", "action", "timeout_ms", "allow_foreground", "episode_id"], field: "request")
        guard let target = root["target"] as? [String: Any] else {
            throw DriverError(code: "INVALID_REQUEST", message: "target must be an object.")
        }
        try requireKeys(target, required: ["bundle_id", "process_start_time_ns", "snapshot_id", "ref", "expected_role"], allowed: ["pid", "bundle_id", "process_start_time_ns", "window_title", "snapshot_id", "ref", "expected_role", "expected_title", "expected_identifier"], field: "target")
        guard let action = root["action"] as? [String: Any] else {
            throw DriverError(code: "INVALID_REQUEST", message: "action must be an object.")
        }
        try requireKeys(action, required: ["kind"], allowed: ["kind", "text", "expected_value"], field: "action")

        let request: ActionRequest
        do {
            request = try JSONDecoder().decode(ActionRequest.self, from: data)
        } catch {
            throw DriverError(code: "INVALID_REQUEST", message: "Action request fields have invalid types or are missing required values.")
        }
        guard request.schema == "macos.driver.action_request", request.schemaVersion == 1,
              let version = root["schema_version"] as? NSNumber, CFGetTypeID(version) != CFBooleanGetTypeID() else {
            throw DriverError(code: "PROTOCOL_MISMATCH", message: "Expected macos.driver.action_request version 1.")
        }
        guard (1...60_000).contains(request.timeoutMS) else {
            throw DriverError(code: "INVALID_REQUEST", message: "timeout_ms must be between 1 and 60000.")
        }
        guard bounded(request.requestID, max: 128), bounded(request.idempotencyKey, max: 128),
              bounded(request.target.bundleID, max: 256), bounded(request.target.processStartTimeNS, max: 32),
              bounded(request.target.snapshotID, max: 128), bounded(request.target.ref, max: 512),
              bounded(request.target.windowTitle, max: 1024), bounded(request.target.expectedRole, max: 256),
              bounded(request.target.expectedTitle, max: 1024), bounded(request.target.expectedIdentifier, max: 1024),
              bounded(request.action.text, max: 100_000), bounded(request.action.expectedValue, max: 100_000), bounded(request.episodeID, max: 128) else {
            throw DriverError(code: "INVALID_REQUEST", message: "An action request field is empty, oversized, or contains a NUL character.")
        }
        guard !request.requestID.isEmpty, !request.idempotencyKey.isEmpty, !request.target.bundleID.isEmpty,
              request.episodeID == nil || !request.episodeID!.isEmpty,
              let startTime = request.target.processStartTimeNS,
              !startTime.isEmpty, startTime.allSatisfy(\.isNumber),
              let snapshotID = request.target.snapshotID, !snapshotID.isEmpty,
              let ref = request.target.ref, ref.hasPrefix(snapshotID + ":"),
              let role = request.target.expectedRole, !role.isEmpty else {
            throw DriverError(code: "INVALID_REQUEST", message: "Request and target identity fields are required and must be well formed.")
        }
        guard request.target.pid == nil || request.target.pid! > 0 else {
            throw DriverError(code: "INVALID_REQUEST", message: "target.pid must be a positive process ID.")
        }
        switch request.action.kind {
        case "press":
            guard request.action.text == nil && request.action.expectedValue == nil else {
                throw DriverError(code: "INVALID_REQUEST", message: "press does not accept text or expected_value.")
            }
        case "replace_text":
            guard request.action.text != nil, request.action.expectedValue != nil else {
                throw DriverError(code: "INVALID_REQUEST", message: "replace_text requires text and expected_value.")
            }
        case "scroll_to_visible":
            guard request.action.text == nil && request.action.expectedValue == nil else {
                throw DriverError(code: "INVALID_REQUEST", message: "scroll_to_visible does not accept text or expected_value.")
            }
        default:
            throw DriverError(code: "UNSUPPORTED", message: "Supported actions are press, replace_text, and scroll_to_visible.")
        }
        return request
    }

    private static func requireKeys(_ object: [String: Any], required: Set<String>, allowed: Set<String>, field: String) throws {
        let keys = Set(object.keys)
        guard required.isSubset(of: keys), keys.isSubset(of: allowed) else {
            throw DriverError(code: "INVALID_REQUEST", message: "\(field) has missing or unknown fields.")
        }
    }

    private static func bounded(_ value: String?, max: Int) -> Bool {
        guard let value else { return true }
        return value.count <= max && !value.contains("\0")
    }
}

struct DriverRequest {
    let requestID: String
    let operation: String
    let payload: [String: Any]
}

enum DriverRequestDecoder {
    static func decode(_ data: Data) throws -> DriverRequest {
        guard data.count <= 1_048_576 else {
            throw DriverError(code: "REQUEST_TOO_LARGE", message: "Driver request exceeds 1 MiB.")
        }
        let raw: Any
        do { raw = try JSONSerialization.jsonObject(with: data) }
        catch { throw DriverError(code: "INVALID_REQUEST", message: "Driver request is not valid JSON.") }
        guard let root = raw as? [String: Any] else {
            throw DriverError(code: "INVALID_REQUEST", message: "Driver request must be a JSON object.")
        }
        if root["schema"] as? String == "macos.driver.native_request" {
            let native = try NativeRequestDecoder.decode(data)
            let payload = try JSONSerialization.jsonObject(with: native.payload.jsonValue.data) as? [String: Any] ?? [:]
            return DriverRequest(requestID: native.requestID, operation: native.operation.rawValue, payload: payload)
        }
        let rootKeys: Set<String> = ["schema", "schema_version", "request_id", "operation", "payload"]
        guard Set(root.keys) == rootKeys,
              root["schema"] as? String == "macos.driver.request",
              let version = root["schema_version"] as? NSNumber,
              CFGetTypeID(version) != CFBooleanGetTypeID(), version.intValue == 1,
              let requestID = root["request_id"] as? String, bounded(requestID, max: 128), !requestID.isEmpty,
              let operation = root["operation"] as? String, bounded(operation, max: 128), !operation.isEmpty,
              let payload = root["payload"] as? [String: Any] else {
            throw DriverError(code: "INVALID_REQUEST", message: "Driver request envelope is malformed or has unknown fields.")
        }
        try validate(operation: operation, requestID: requestID, payload: payload)
        return DriverRequest(requestID: requestID, operation: operation, payload: payload)
    }

    private static func validate(operation: String, requestID: String, payload: [String: Any]) throws {
        switch operation {
        case "system.doctor", "apps.list":
            try keys(payload, required: [], allowed: [])
        case "ui.observe":
            try keys(payload, required: ["bundle_id"], allowed: ["bundle_id", "pid", "window_title", "include_values"])
            _ = try string(payload, "bundle_id", max: 256)
            try optionalPID(payload)
            try optionalString(payload, "window_title", max: 1024)
            if let include = payload["include_values"],
               !((include as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false) {
                throw DriverError(code: "INVALID_REQUEST", message: "include_values must be a boolean.")
            }
        case "capture.screenshot":
            try keys(payload, required: ["bundle_id", "output_path"], allowed: ["bundle_id", "output_path", "pid", "window_title"])
            _ = try string(payload, "bundle_id", max: 256)
            _ = try string(payload, "output_path", max: 4096)
            try optionalPID(payload)
            try optionalString(payload, "window_title", max: 1024)
        case "capture.recording":
            try keys(payload, required: ["bundle_id", "output_path", "duration_ms"], allowed: ["bundle_id", "pid", "window_title", "output_path", "duration_ms"])
            _ = try string(payload, "bundle_id", max: 256)
            _ = try string(payload, "output_path", max: 4096)
            try optionalPID(payload)
            try optionalString(payload, "window_title", max: 1024)
            guard let duration = payload["duration_ms"] as? NSNumber, CFGetTypeID(duration) != CFBooleanGetTypeID(), (250...60_000).contains(duration.intValue), duration.doubleValue == Double(duration.intValue) else {
                throw DriverError(code: "INVALID_REQUEST", message: "duration_ms must be an integer from 250 to 60000.")
            }
        case "system.sample":
            try keys(payload, required: [], allowed: ["interval_ms"])
            if let interval = payload["interval_ms"] {
                guard let number = interval as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), (0...5000).contains(number.intValue), number.doubleValue == Double(number.intValue) else {
                    throw DriverError(code: "INVALID_REQUEST", message: "interval_ms must be an integer from 0 to 5000.")
                }
            }
        case "evidence.export":
            try keys(payload, required: ["output_dir"], allowed: ["output_dir"])
            _ = try string(payload, "output_dir", max: 4096)
        case "evidence.replay":
            try keys(payload, required: ["bundle_dir"], allowed: ["bundle_dir"])
            _ = try string(payload, "bundle_dir", max: 4096)
        case "ui.action":
            let actionData = try JSONSerialization.data(withJSONObject: payload)
            let action = try ActionRequestDecoder.decode(actionData)
            guard action.requestID == requestID else {
                throw DriverError(code: "INVALID_REQUEST", message: "Envelope request_id must match the action request_id.")
            }
            throw DriverError(code: "MIGRATION_REQUIRED", message: "Legacy path-based native references are no longer accepted; observe and resolve a fresh native v2 reference.")
        case "process.sample":
            try keys(payload, required: ["bundle_id", "pid", "process_start_time_ns"], allowed: ["bundle_id", "pid", "process_start_time_ns"])
            _ = try string(payload, "bundle_id", max: 256)
            _ = try positivePID(payload["pid"])
            let start = try string(payload, "process_start_time_ns", max: 32)
            guard !start.isEmpty, start.allSatisfy(\.isNumber) else {
                throw DriverError(code: "INVALID_REQUEST", message: "process_start_time_ns must contain decimal digits.")
            }
        case "journal.list", "journal.replay", "journal.artifacts":
            try keys(payload, required: [], allowed: ["limit"])
            if let limit = payload["limit"] {
                guard let integer = limit as? NSNumber, CFGetTypeID(integer) != CFBooleanGetTypeID(), (1...500).contains(integer.intValue), integer.doubleValue == Double(integer.intValue) else {
                    throw DriverError(code: "INVALID_REQUEST", message: "limit must be an integer from 1 to 500.")
                }
            }
        case "journal.summary":
            try keys(payload, required: ["episode_id"], allowed: ["episode_id", "limit"])
            _ = try string(payload, "episode_id", max: 128)
            if let limit = payload["limit"] {
                guard let integer = limit as? NSNumber, CFGetTypeID(integer) != CFBooleanGetTypeID(), (1...500).contains(integer.intValue), integer.doubleValue == Double(integer.intValue) else {
                    throw DriverError(code: "INVALID_REQUEST", message: "limit must be an integer from 1 to 500.")
                }
            }
        case "browser.session.open":
            try keys(payload, required: ["endpoint", "target_ids"], allowed: ["endpoint", "target_ids", "download_dir", "download_scope", "prior_download_behavior"])
            _ = try string(payload, "endpoint", max: 2048)
            if payload["download_dir"] != nil {
                _ = try string(payload, "download_dir", max: 4096)
                guard payload["download_scope"] as? String == "default_context", payload["prior_download_behavior"] as? String == "default" else { throw DriverError(code: "INVALID_REQUEST", message: "Download capture requires explicit default_context scope and prior default behavior.") }
            } else if payload["download_scope"] != nil || payload["prior_download_behavior"] != nil { throw DriverError(code: "INVALID_REQUEST", message: "Download settings require download_dir.") }
            guard let ids = payload["target_ids"] as? [String], (1...32).contains(ids.count), ids.allSatisfy({ bounded($0, max: 128) && !$0.isEmpty }), Set(ids).count == ids.count else {
                throw DriverError(code: "INVALID_REQUEST", message: "target_ids must contain 1 to 32 distinct bounded target identifiers.")
            }
        case "browser.session.status", "browser.session.close", "browser.tabs.list", "browser.frames.list", "browser.dialog.list", "browser.popups.list", "browser.downloads.list", "profile.inspect":
            try keys(payload, required: [], allowed: [])
        case "browser.observe":
            try keys(payload, required: [], allowed: ["include_values", "frame_id"])
            if let include = payload["include_values"], !((include as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false) { throw DriverError(code: "INVALID_REQUEST", message: "include_values must be a boolean.") }
            try optionalString(payload, "frame_id", max: 128)
        case "browser.tabs.select":
            try keys(payload, required: ["target_id"], allowed: ["target_id"])
            _ = try string(payload, "target_id", max: 128)
        case "browser.tabs.activate":
            try keys(payload, required: ["target_id", "allow_foreground", "idempotency_key"], allowed: ["target_id", "allow_foreground", "idempotency_key"])
            _ = try string(payload, "target_id", max: 128)
            _ = try string(payload, "idempotency_key", max: 256)
            guard let flag = payload["allow_foreground"] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue else { throw DriverError(code: "FOREGROUND_NOT_AUTHORIZED", message: "Tab activation requires allow_foreground=true.") }
        case "browser.popups.authorize":
            try keys(payload, required: ["target_id", "opener_target_id"], allowed: ["target_id", "opener_target_id"])
            _ = try string(payload, "target_id", max: 128)
            _ = try string(payload, "opener_target_id", max: 128)
        case "browser.cancel":
            try keys(payload, required: ["request_id"], allowed: ["request_id"])
            _ = try string(payload, "request_id", max: 128)
        case "browser.wait":
            try keys(payload, required: ["ref", "predicate", "timeout_ms"], allowed: ["ref", "predicate", "timeout_ms", "value"])
            _ = try string(payload, "ref", max: 256)
            let predicate = try string(payload, "predicate", max: 32)
            guard ["visible", "enabled", "value_equals"].contains(predicate), let duration = payload["timeout_ms"] as? NSNumber,
                  CFGetTypeID(duration) != CFBooleanGetTypeID(), (1...5000).contains(duration.intValue), duration.doubleValue == Double(duration.intValue) else { throw DriverError(code: "INVALID_REQUEST", message: "Wait requires a supported predicate and integer timeout from 1 to 5000 ms.") }
            if predicate == "value_equals" { _ = try string(payload, "value", max: 10000) }
            else if payload["value"] != nil { throw DriverError(code: "INVALID_REQUEST", message: "value is only accepted for value_equals.") }
        case "browser.files.upload":
            try keys(payload, required: ["ref", "source_root", "path", "sha256", "idempotency_key"], allowed: ["ref", "source_root", "path", "sha256", "idempotency_key"])
            _ = try string(payload, "ref", max: 256)
            _ = try string(payload, "source_root", max: 4096)
            _ = try string(payload, "path", max: 4096)
            let hash = try string(payload, "sha256", max: 64)
            guard hash.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else { throw DriverError(code: "INVALID_REQUEST", message: "sha256 must be a lowercase SHA-256 digest.") }
            _ = try string(payload, "idempotency_key", max: 256)
        case "browser.downloads.save":
            try keys(payload, required: ["download_id", "output_dir", "filename"], allowed: ["download_id", "output_dir", "filename"])
            _ = try string(payload, "download_id", max: 128)
            _ = try string(payload, "output_dir", max: 4096)
            _ = try string(payload, "filename", max: 255)
        case "browser.handoff.prepare":
            try keys(payload, required: ["bundle_id"], allowed: ["bundle_id"])
            _ = try string(payload, "bundle_id", max: 256)
        case "browser.handoff.complete", "browser.handoff.cancel":
            try keys(payload, required: ["handoff_token"], allowed: ["handoff_token"])
            _ = try string(payload, "handoff_token", max: 128)
        case "browser.launch":
            try keys(payload, required: ["sites", "idempotency_key"], allowed: ["sites", "url", "profile", "headless", "idempotency_key"])
            try sites(payload)
            try optionalString(payload, "url", max: 2048)
            if payload["profile"] != nil {
                let profile = try string(payload, "profile", max: 32)
                guard profile.range(of: "^[a-z0-9][a-z0-9-]*$", options: .regularExpression) != nil else { throw DriverError(code: "INVALID_REQUEST", message: "profile must use lowercase letters, digits and hyphens.") }
            }
            try optionalBoolean(payload, "headless")
            _ = try string(payload, "idempotency_key", max: 256)
        case "browser.sites.allow":
            try keys(payload, required: ["sites", "idempotency_key"], allowed: ["sites", "idempotency_key"])
            try sites(payload)
            _ = try string(payload, "idempotency_key", max: 256)
        case "browser.snapshot":
            try keys(payload, required: [], allowed: ["view", "query", "max_chars"])
            if payload["view"] != nil, !["screen", "controls", "page"].contains(try string(payload, "view", max: 16)) { throw DriverError(code: "INVALID_REQUEST", message: "view must be screen, controls or page.") }
            try optionalString(payload, "query", max: 200)
            try optionalInteger(payload, "max_chars", 500...200_000)
        case "browser.text":
            try keys(payload, required: [], allowed: ["offset", "max_chars"])
            try optionalInteger(payload, "offset", 0...50_000_000)
            try optionalInteger(payload, "max_chars", 500...200_000)
        case "browser.screenshot":
            try keys(payload, required: [], allowed: ["full_page"])
            try optionalBoolean(payload, "full_page")
        case "browser.navigate":
            try keys(payload, required: ["idempotency_key"], allowed: ["url", "go", "idempotency_key"])
            guard (payload["url"] == nil) != (payload["go"] == nil) else { throw DriverError(code: "INVALID_REQUEST", message: "Give either url or go.") }
            if payload["url"] != nil { _ = try string(payload, "url", max: 2048) }
            else if !["back", "forward", "reload"].contains(try string(payload, "go", max: 16)) { throw DriverError(code: "INVALID_REQUEST", message: "go must be back, forward or reload.") }
            _ = try string(payload, "idempotency_key", max: 256)
        case "browser.tabs.create":
            try keys(payload, required: ["url", "idempotency_key"], allowed: ["url", "idempotency_key"])
            _ = try string(payload, "url", max: 2048)
            _ = try string(payload, "idempotency_key", max: 256)
        case "browser.tabs.close":
            try keys(payload, required: ["target_id", "idempotency_key"], allowed: ["target_id", "idempotency_key"])
            _ = try string(payload, "target_id", max: 128)
            _ = try string(payload, "idempotency_key", max: 256)
        case "browser.pointer":
            try keys(payload, required: ["kind", "idempotency_key"], allowed: ["kind", "ref", "x", "y", "to_ref", "to_x", "to_y", "dx", "dy", "idempotency_key"])
            let kind = try string(payload, "kind", max: 16)
            guard ["click", "double", "right", "hover", "drag", "wheel"].contains(kind) else { throw DriverError(code: "INVALID_REQUEST", message: "Pointer kind is unsupported.") }
            try point(payload, ref: "ref", x: "x", y: "y")
            if kind == "drag" { try point(payload, ref: "to_ref", x: "to_x", y: "to_y") }
            else if payload["to_ref"] != nil || payload["to_x"] != nil || payload["to_y"] != nil { throw DriverError(code: "INVALID_REQUEST", message: "A destination is only valid for drag.") }
            if kind == "wheel" {
                guard payload["dx"] != nil || payload["dy"] != nil else { throw DriverError(code: "INVALID_REQUEST", message: "wheel needs dx or dy.") }
                try optionalInteger(payload, "dx", -20_000...20_000)
                try optionalInteger(payload, "dy", -20_000...20_000)
            } else if payload["dx"] != nil || payload["dy"] != nil { throw DriverError(code: "INVALID_REQUEST", message: "dx and dy are only valid for wheel.") }
            _ = try string(payload, "idempotency_key", max: 256)
        case "browser.keys":
            try keys(payload, required: ["idempotency_key"], allowed: ["ref", "text", "press", "idempotency_key"])
            guard payload["text"] != nil || payload["press"] != nil else { throw DriverError(code: "INVALID_REQUEST", message: "Give text, press or both.") }
            try optionalString(payload, "ref", max: 64)
            // Typed key by key, so it is shorter than browser.fill allows.
            try optionalString(payload, "text", max: 2000)
            try optionalString(payload, "press", max: 64)
            _ = try string(payload, "idempotency_key", max: 256)
        case "browser.fill":
            try keys(payload, required: ["ref", "value", "idempotency_key"], allowed: ["ref", "value", "idempotency_key"])
            _ = try string(payload, "ref", max: 64)
            // An empty value clears the field.
            guard let value = payload["value"] as? String, value.count <= 10_000 else { throw DriverError(code: "INVALID_REQUEST", message: "value must be text of at most 10000 characters.") }
            _ = try string(payload, "idempotency_key", max: 256)
        case "browser.action":
            try keys(payload, required: ["kind", "ref", "idempotency_key"], allowed: ["kind", "ref", "text", "idempotency_key"])
            let kind = try string(payload, "kind", max: 32)
            guard ["fill", "click", "scroll", "select"].contains(kind) else { throw DriverError(code: "INVALID_REQUEST", message: "Browser action kind is unsupported.") }
            _ = try string(payload, "ref", max: 256)
            _ = try string(payload, "idempotency_key", max: 256)
            if kind == "fill" || kind == "select" { _ = try string(payload, "text", max: 10_000) }
            else if payload["text"] != nil { throw DriverError(code: "INVALID_REQUEST", message: "text is only valid for fill or select actions.") }
        case "profile.native.prepare":
            try keys(payload, required: ["bundle_id", "pid", "window_title", "text", "destination", "allow_foreground", "idempotency_key"], allowed: ["bundle_id", "pid", "window_title", "text", "destination", "allow_foreground", "allow_replace", "idempotency_key"])
            _ = try string(payload, "bundle_id", max: 256)
            _ = try positivePID(payload["pid"])
            _ = try string(payload, "window_title", max: 512)
            _ = try string(payload, "text", max: 10000)
            _ = try string(payload, "destination", max: 512)
            _ = try string(payload, "idempotency_key", max: 256)
            guard let flag = payload["allow_foreground"] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue else { throw DriverError(code: "FOREGROUND_NOT_AUTHORIZED", message: "Native profile preparation requires allow_foreground=true.") }
            if let flag = payload["allow_replace"] { guard let value = flag as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { throw DriverError(code: "INVALID_REQUEST", message: "allow_replace must be boolean.") } }
        case "profile.native.submit":
            try keys(payload, required: ["prepare_token", "idempotency_key", "allow_foreground"], allowed: ["prepare_token", "idempotency_key", "allow_foreground"])
            _ = try string(payload, "prepare_token", max: 128)
            _ = try string(payload, "idempotency_key", max: 256)
            guard let flag = payload["allow_foreground"] as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID(), flag.boolValue else { throw DriverError(code: "FOREGROUND_NOT_AUTHORIZED", message: "Native profile submission requires allow_foreground=true.") }
        case "profile.native.reconcile":
            try keys(payload, required: ["prepare_token"], allowed: ["prepare_token"])
            _ = try string(payload, "prepare_token", max: 128)
        case "profile.prepare":
            try keys(payload, required: ["ref", "text", "destination", "submit_mode", "profile", "idempotency_key"], allowed: ["ref", "text", "destination", "submit_mode", "profile", "allow_replace", "idempotency_key"])
            _ = try string(payload, "ref", max: 256)
            _ = try string(payload, "text", max: 10_000)
            _ = try string(payload, "destination", max: 512)
            guard try string(payload, "submit_mode", max: 32) == "button" else { throw DriverError(code: "INVALID_REQUEST", message: "submit_mode must be button.") }
            guard ["native-form@1", "rich-composer@1"].contains(try string(payload, "profile", max: 64)) else { throw DriverError(code: "INVALID_REQUEST", message: "profile must be native-form@1 or rich-composer@1.") }
            _ = try string(payload, "idempotency_key", max: 256)
            if let value = payload["allow_replace"], !((value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false) { throw DriverError(code: "INVALID_REQUEST", message: "allow_replace must be a boolean.") }
        case "profile.submit":
            try keys(payload, required: ["prepare_token", "idempotency_key"], allowed: ["prepare_token", "idempotency_key"])
            _ = try string(payload, "prepare_token", max: 128)
            _ = try string(payload, "idempotency_key", max: 256)
        case "profile.reconcile":
            try keys(payload, required: ["prepare_token"], allowed: ["prepare_token"])
            _ = try string(payload, "prepare_token", max: 128)
        case "browser.dialog.handle":
            try keys(payload, required: ["dialog_id", "decision", "idempotency_key"], allowed: ["dialog_id", "decision", "prompt_text", "idempotency_key"])
            _ = try string(payload, "dialog_id", max: 128)
            guard ["accept", "dismiss"].contains(try string(payload, "decision", max: 16)) else { throw DriverError(code: "INVALID_REQUEST", message: "Dialog decision must be accept or dismiss.") }
            _ = try string(payload, "idempotency_key", max: 256)
            try optionalString(payload, "prompt_text", max: 4096)
        default:
            throw DriverError(code: "UNSUPPORTED", message: "The requested operation is not implemented by this runtime.")
        }
    }

    private static func sites(_ payload: [String: Any]) throws {
        guard let list = payload["sites"] as? [String], (1...50).contains(list.count), Set(list).count == list.count,
              list.allSatisfy({ bounded($0, max: 300) && !$0.isEmpty }) else {
            throw DriverError(code: "INVALID_REQUEST", message: "sites must contain 1 to 50 distinct site names.")
        }
    }

    private static func point(_ payload: [String: Any], ref: String, x: String, y: String) throws {
        if payload[ref] != nil {
            _ = try string(payload, ref, max: 64)
            guard payload[x] == nil, payload[y] == nil else { throw DriverError(code: "INVALID_REQUEST", message: "Give either \(ref) or a position, not both.") }
        } else {
            guard payload[x] != nil, payload[y] != nil else { throw DriverError(code: "INVALID_REQUEST", message: "Give \(ref), or both \(x) and \(y).") }
            try optionalInteger(payload, x, 0...20_000)
            try optionalInteger(payload, y, 0...20_000)
        }
    }

    private static func optionalInteger(_ payload: [String: Any], _ key: String, _ range: ClosedRange<Int>) throws {
        guard let value = payload[key] else { return }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), range.contains(number.intValue), number.doubleValue == Double(number.intValue) else {
            throw DriverError(code: "INVALID_REQUEST", message: "\(key) must be an integer from \(range.lowerBound) to \(range.upperBound).")
        }
    }

    private static func optionalBoolean(_ payload: [String: Any], _ key: String) throws {
        guard let value = payload[key] else { return }
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { throw DriverError(code: "INVALID_REQUEST", message: "\(key) must be a boolean.") }
    }

    private static func keys(_ object: [String: Any], required: Set<String>, allowed: Set<String>) throws {
        let actual = Set(object.keys)
        guard required.isSubset(of: actual), actual.isSubset(of: allowed) else {
            throw DriverError(code: "INVALID_REQUEST", message: "Operation payload has missing or unknown fields.")
        }
    }

    private static func string(_ object: [String: Any], _ key: String, max: Int) throws -> String {
        guard let value = object[key] as? String, bounded(value, max: max), !value.isEmpty else {
            throw DriverError(code: "INVALID_REQUEST", message: "\(key) must be a non-empty bounded string.")
        }
        return value
    }

    private static func optionalString(_ object: [String: Any], _ key: String, max: Int) throws {
        if object[key] != nil { _ = try string(object, key, max: max) }
    }

    private static func optionalPID(_ object: [String: Any]) throws {
        if let value = object["pid"] { _ = try positivePID(value) }
    }

    private static func positivePID(_ value: Any?) throws -> Int32 {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue == Double(number.int32Value), number.int32Value > 0 else {
            throw DriverError(code: "INVALID_REQUEST", message: "pid must be a positive 32-bit process ID.")
        }
        return number.int32Value
    }

    private static func bounded(_ value: String, max: Int) -> Bool {
        value.count <= max && !value.contains("\0")
    }
}

struct Target: Codable {
    let pid: Int32?
    let bundleID: String
    let processStartTimeNS: String?
    let windowTitle: String?
    let ref: String?
    let snapshotID: String?
    let expectedRole: String?
    let expectedTitle: String?
    let expectedIdentifier: String?

    enum CodingKeys: String, CodingKey {
        case pid, ref
        case snapshotID = "snapshot_id"
        case bundleID = "bundle_id"
        case processStartTimeNS = "process_start_time_ns"
        case windowTitle = "window_title"
        case expectedRole = "expected_role"
        case expectedTitle = "expected_title"
        case expectedIdentifier = "expected_identifier"
    }
}

struct Action: Codable {
    let kind: String
    let text: String?
    let expectedValue: String?

    enum CodingKeys: String, CodingKey {
        case kind, text
        case expectedValue = "expected_value"
    }
}

struct ActionResult: Encodable {
    let requestID: String
    let actionID: String
    let dispatch: String
    let outcome: String
    let verification: String
    let message: String?

    enum CodingKeys: String, CodingKey {
        case dispatch, outcome, verification, message
        case requestID = "request_id"
        case actionID = "action_id"
    }
}

struct ReplayOutput: Encodable {
    let mode: String
    let executor: String
    let events: [JournalRecord]
}

struct CPUCounters: Encodable {
    let userNS: String
    let systemNS: String
    let clock: String
    let cumulative: Bool
    enum CodingKeys: String, CodingKey {
        case clock, cumulative
        case userNS = "user_ns"
        case systemNS = "system_ns"
    }
}

struct ProcessMemory: Encodable {
    let residentBytes: String
    let virtualBytes: String
    let pageins: String
    let source: String
    let pageSizeBytes: String
    let residentSemantics: String
    let virtualSemantics: String
    let pageinsSemantics: String

    init(residentBytes: String, virtualBytes: String, pageins: String, source: String, pageSizeBytes: String = "4096",
         residentSemantics: String = "instantaneous", virtualSemantics: String = "instantaneous", pageinsSemantics: String = "cumulative_since_process_start") {
        self.residentBytes = residentBytes
        self.virtualBytes = virtualBytes
        self.pageins = pageins
        self.source = source
        self.pageSizeBytes = pageSizeBytes
        self.residentSemantics = residentSemantics
        self.virtualSemantics = virtualSemantics
        self.pageinsSemantics = pageinsSemantics
    }
    enum CodingKeys: String, CodingKey {
        case source, pageins
        case residentBytes = "resident_bytes"
        case virtualBytes = "virtual_bytes"
        case pageSizeBytes = "page_size_bytes"
        case residentSemantics = "resident_semantics"
        case virtualSemantics = "virtual_semantics"
        case pageinsSemantics = "pageins_semantics"
    }
}

struct ProcessMetrics: Encodable {
    let sampledAt: String
    let process: AppInfo
    let cpu: CPUCounters
    let memory: ProcessMemory
    enum CodingKeys: String, CodingKey {
        case process, cpu, memory
        case sampledAt = "sampled_at"
    }
}

struct UnavailableMetric: Encodable {
    let value: String?
    let reason: String
    let source: String
}

struct HostMetrics: Encodable {
    let sampledAt: String
    let sampleStartedUptimeNS: String
    let sampleFinishedUptimeNS: String
    let intervalMS: Int
    let host: String
    let osVersion: String
    let pageSizeBytes: String
    let cpuTicks: [String: String]
    let cpuTickUnit: String
    let cpuSemantics: String
    let cpuPercent: Double?
    let memoryBytes: [String: String]
    let memorySemantics: String
    let disk: UnavailableMetric
    let network: UnavailableMetric
    let energy: UnavailableMetric
    let driverProcessID: Int32
    let captureOverheadIncluded: Bool

    enum CodingKeys: String, CodingKey {
        case host, intervalMS = "interval_ms", hostOSVersion = "os_version", sampledAt = "sampled_at"
        case sampleStartedUptimeNS = "sample_started_uptime_ns", sampleFinishedUptimeNS = "sample_finished_uptime_ns"
        case pageSizeBytes = "page_size_bytes", cpuTicks = "cpu_ticks", cpuTickUnit = "cpu_tick_unit", cpuSemantics = "cpu_semantics", cpuPercent = "cpu_percent"
        case memoryBytes = "memory_bytes", memorySemantics = "memory_semantics", disk, network, energy
        case driverProcessID = "driver_process_id", captureOverheadIncluded = "capture_overhead_included"
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(sampledAt, forKey: .sampledAt)
        try values.encode(sampleStartedUptimeNS, forKey: .sampleStartedUptimeNS)
        try values.encode(sampleFinishedUptimeNS, forKey: .sampleFinishedUptimeNS)
        try values.encode(intervalMS, forKey: .intervalMS)
        try values.encode(host, forKey: .host)
        try values.encode(osVersion, forKey: .hostOSVersion)
        try values.encode(pageSizeBytes, forKey: .pageSizeBytes)
        try values.encode(cpuTicks, forKey: .cpuTicks)
        try values.encode(cpuTickUnit, forKey: .cpuTickUnit)
        try values.encode(cpuSemantics, forKey: .cpuSemantics)
        try values.encodeIfPresent(cpuPercent, forKey: .cpuPercent)
        try values.encode(memoryBytes, forKey: .memoryBytes)
        try values.encode(memorySemantics, forKey: .memorySemantics)
        try values.encode(disk, forKey: .disk)
        try values.encode(network, forKey: .network)
        try values.encode(energy, forKey: .energy)
        try values.encode(driverProcessID, forKey: .driverProcessID)
        try values.encode(captureOverheadIncluded, forKey: .captureOverheadIncluded)
    }
}

extension JournalRecord {
    enum CodingKeys: String, CodingKey {
        case sequence, details, timestamp
        case actionID = "action_id"
        case requestID = "request_id"
        case eventType = "event_type"
    }
}

func emit<T: Encodable>(_ value: T, schema: String) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(Envelope(schema: schema, schemaVersion: 1, result: value))
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data([0x0a]))
}
