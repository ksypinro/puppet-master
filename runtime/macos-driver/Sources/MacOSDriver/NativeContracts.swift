import CoreFoundation
import Foundation

// Public, value-only wire contracts. Worker IPC deliberately has no Codable conformance here.
enum NativeOperation: String, Codable, Sendable, CaseIterable {
    case observe = "native.observe", expand = "native.expand", action = "native.action", wait = "native.wait"
    case actionStatus = "native.action.status", actionCancel = "native.action.cancel", actionReconcile = "native.action.reconcile"
    case sessionStatus = "native.session.status", sessionClose = "native.session.close"
}

enum NativeDispatch: String, Codable, Sendable { case notDispatched = "not_dispatched", mayHaveDispatched = "may_have_dispatched", dispatched, unknown }
enum NativeOutcome: String, Codable, Sendable { case completed, alreadySatisfied = "already_satisfied", refused, cancelled, timedOut = "timed_out", unknown, unavailable, notImplemented = "not_implemented" }
enum NativeVerification: String, Codable, Sendable { case verified, unverified, failed, unavailable, notApplicable = "not_applicable", unknown }
enum NativeCleanup: String, Codable, Sendable { case notRequired = "not_required", complete, pending, unresolved, failed, unknown }
enum NativeUnavailableReason: String, Codable, Sendable { case permission, unsupported, staleReference = "stale_reference", policyDenied = "policy_denied", notImplemented = "not_implemented", sessionClosed = "session_closed", unknown }
enum NativeErrorCode: String, Codable, Sendable { case invalidRequest = "INVALID_REQUEST", migrationRequired = "MIGRATION_REQUIRED", unavailable = "UNAVAILABLE", policyDenied = "POLICY_DENIED", staleReference = "STALE_REFERENCE", unknown }
enum NativeActionKind: String, Codable, Sendable, CaseIterable {
    case press, ensureBoolean = "ensure_boolean", setNumeric = "set_numeric", focus, selectRange = "select_range", selectItem = "select_item", replace, insert, append, key, hotkey
    case move, click, paste, scroll, reveal, menu, modal, drag
}
enum NativeDelivery: String, Codable, Sendable { case semanticAX = "semantic_ax", foregroundInput = "foreground_input", clipboard = "clipboard" }
enum NativeCoordinateSpace: String, Codable, Sendable {
    case accessibilityScreenPoints = "accessibility_screen_points"
    case cocoaScreenPoints = "cocoa_screen_points"
    case desktopPointsTopLeft = "desktop_points_top_left"
    case windowLocalPoints = "window_local_points"
    case imagePixels = "image_pixels"
}
enum NativeTextMode: String, Codable, Sendable { case replace, insert, append, paste }
enum NativeTextMechanism: String, Codable, Sendable { case accessibilityValue = "accessibility_value", selectedText = "selected_text", unicodeText = "unicode_text", clipboardPaste = "clipboard_paste" }
enum NativePredicate: String, Codable, Sendable { case exists, enabled, selected, focused, valueEquals = "value_equals", booleanEquals = "boolean_equals", numericEquals = "numeric_equals", expectedWindowPresent = "expected_window_present", visibleWithinContainer = "visible_within_container" }
enum NativeMouseButton: String, Codable, Sendable { case left, right }
enum NativeScrollAxis: String, Codable, Sendable { case horizontal, vertical }
enum NativeScrollDirection: String, Codable, Sendable { case up, down, left, right }
enum NativeScrollUnits: String, Codable, Sendable { case pixels, lines, pages }
enum NativeModalAction: String, Codable, Sendable { case accept, dismiss }

struct NativeTargetRef: Codable, Sendable, Equatable {
    let producerID: String; let sessionEpoch: String; let workerEpoch: String; let processGeneration: String
    let windowToken: String; let elementToken: String; let snapshotGeneration: Int; let subtreeGeneration: Int; let expiresAtMonotonicNS: UInt64
    enum CodingKeys: String, CodingKey { case producerID="producer_id", sessionEpoch="session_epoch", workerEpoch="worker_epoch", processGeneration="process_generation", windowToken="window_token", elementToken="element_token", snapshotGeneration="snapshot_generation", subtreeGeneration="subtree_generation", expiresAtMonotonicNS="expires_at_monotonic_ns" }
}
struct NativeDeliveryConstraints: Codable, Sendable, Equatable {
    let delivery: NativeDelivery; let allowForeground: Bool
    enum CodingKeys: String, CodingKey { case delivery; case allowForeground="allow_foreground" }
}
struct NativeGeometry: Codable, Sendable, Equatable { let coordinateSpace: NativeCoordinateSpace; let geometryGeneration: Int; let x: Double; let y: Double
    enum CodingKeys: String, CodingKey { case coordinateSpace="coordinate_space", geometryGeneration="geometry_generation", x, y }
}
struct NativePoint: Codable, Sendable, Equatable { let geometry: NativeGeometry; let ref: NativeTargetRef? }
struct NativeTextSpec: Codable, Sendable, Equatable { let mode: NativeTextMode; let mechanism: NativeTextMechanism; let text: String; let expectedCurrent: String?
    var clipboardPreservation: String? = nil
    enum CodingKeys: String, CodingKey { case mode, mechanism, text; case clipboardPreservation="clipboard_preservation"; case expectedCurrent="expected_current" }
}
struct NativeActionPayload: Codable, Sendable, Equatable {
    let kind: NativeActionKind; let ref: NativeTargetRef; let idempotencyKey: String; let timeoutMS: Int
    let delivery: NativeDeliveryConstraints; let expectedValue: String?; let booleanValue: Bool?; let numberValue: Double?
    let expectedBoolean: Bool?; let expectedNumber: Double?
    let rangeStart: Int?; let rangeLength: Int?; let key: String?; let modifiers: [String]?; let text: NativeTextSpec?; let geometry: NativeGeometry?
    let button: NativeMouseButton?; let clickCount: Int?; let scrollAxis: NativeScrollAxis?; let scrollDirection: NativeScrollDirection?; let scrollAmount: Double?; let scrollUnits: NativeScrollUnits?
    let source: NativePoint?; let destination: NativePoint?; let modalAction: NativeModalAction?
    enum CodingKeys: String, CodingKey { case kind, ref; case idempotencyKey="idempotency_key"; case timeoutMS="timeout_ms"; case delivery; case expectedValue="expected_value"; case booleanValue="boolean_value"; case numberValue="number_value"; case expectedBoolean="expected_boolean"; case expectedNumber="expected_number"; case rangeStart="range_start"; case rangeLength="range_length"; case key, modifiers, text, geometry; case button; case clickCount="click_count"; case scrollAxis="scroll_axis"; case scrollDirection="scroll_direction"; case scrollAmount="scroll_amount"; case scrollUnits="scroll_units"; case source, destination; case modalAction="modal_action" }
}
struct NativeObservePayload: Codable, Sendable { let bundleID: String; let pid: Int?; let windowTitle: String?; let includeValues: Bool; let maxNodes: Int; let maxDepth: Int
    enum CodingKeys: String, CodingKey { case bundleID="bundle_id", pid; case windowTitle="window_title"; case includeValues="include_values"; case maxNodes="max_nodes"; case maxDepth="max_depth" }
}
struct NativeExpandPayload: Codable, Sendable { let continuationToken: String; let limit: Int
    enum CodingKeys:String,CodingKey { case continuationToken="continuation_token"; case limit }
}
struct NativeWaitPayload: Codable, Sendable { let ref: NativeTargetRef; let predicate: NativePredicate; let value: String?; let timeoutMS: Int
    enum CodingKeys: String, CodingKey { case ref, predicate, value; case timeoutMS="timeout_ms" }
}
struct NativeKeyPayload: Codable, Sendable { let idempotencyKey: String; let timeoutMS: Int
    enum CodingKeys: String, CodingKey { case idempotencyKey="idempotency_key", timeoutMS="timeout_ms" }
}
struct NativeActionStatusPayload: Codable, Sendable { let idempotencyKey: String
    enum CodingKeys: String, CodingKey { case idempotencyKey="idempotency_key" }
}
struct NativeActionCancelPayload: Codable, Sendable { let actionID: String
    enum CodingKeys: String, CodingKey { case actionID="action_id" }
}
struct NativeActionReconcilePayload: Codable, Sendable { let idempotencyKey: String; let evidenceIDs: [String]
    enum CodingKeys: String, CodingKey { case idempotencyKey="idempotency_key"; case evidenceIDs="evidence_ids" }
}
struct NativeSessionPayload: Codable, Sendable { let sessionID: String?
    enum CodingKeys:String,CodingKey { case sessionID="session_id" }
}
indirect enum NativeJSONValue: Codable, Sendable {
    case object([String:NativeJSONValue]), array([NativeJSONValue]), string(String), integer(Int64), unsigned(UInt64), number(Double), bool(Bool), null
    init(from decoder:Decoder)throws {
        let c=try decoder.singleValueContainer()
        if c.decodeNil(){self = .null}
        else if let b=try? c.decode(Bool.self){self = .bool(b)}
        else if let n=try? c.decode(Int64.self){self = .integer(n)}
        else if let n=try? c.decode(UInt64.self){self = .unsigned(n)}
        else if let n=try? c.decode(Double.self){self = .number(n)}
        else if let s=try? c.decode(String.self){self = .string(s)}
        else if let a=try? c.decode([NativeJSONValue].self){self = .array(a)}
        else { self = .object(try c.decode([String:NativeJSONValue].self)) }
    }
    func encode(to encoder:Encoder)throws {
        var c=encoder.singleValueContainer()
        switch self { case .object(let v): try c.encode(v); case .array(let v): try c.encode(v); case .string(let v): try c.encode(v); case .integer(let v): try c.encode(v); case .unsigned(let v): try c.encode(v); case .number(let v): try c.encode(v); case .bool(let v): try c.encode(v); case .null: try c.encodeNil() }
    }
    static func from(_ data:Data)throws->Self { try JSONDecoder().decode(Self.self,from:data) }
    var data:Data { get throws { try JSONEncoder().encode(self) } }
}
enum NativeRequestPayload: Sendable {
    case observe(NativeObservePayload), expand(NativeExpandPayload), action(NativeActionPayload), wait(NativeWaitPayload)
    case actionStatus(NativeActionStatusPayload), actionCancel(NativeActionCancelPayload), actionReconcile(NativeActionReconcilePayload), sessionStatus(NativeSessionPayload), sessionClose(NativeSessionPayload)
    static func decode(_ data: Data, operation: NativeOperation) throws -> Self { let d = JSONDecoder(); switch operation { case .observe: return .observe(try d.decode(NativeObservePayload.self,from:data)); case .expand: return .expand(try d.decode(NativeExpandPayload.self,from:data)); case .action: return .action(try d.decode(NativeActionPayload.self,from:data)); case .wait: return .wait(try d.decode(NativeWaitPayload.self,from:data)); case .actionStatus: return .actionStatus(try d.decode(NativeActionStatusPayload.self,from:data)); case .actionCancel: return .actionCancel(try d.decode(NativeActionCancelPayload.self,from:data)); case .actionReconcile: return .actionReconcile(try d.decode(NativeActionReconcilePayload.self,from:data)); case .sessionStatus: return .sessionStatus(try d.decode(NativeSessionPayload.self,from:data)); case .sessionClose: return .sessionClose(try d.decode(NativeSessionPayload.self,from:data)) } }
    var jsonValue: NativeJSONValue { get throws { switch self { case .observe(let v): return try NativeJSONValue.from(JSONEncoder().encode(v)); case .expand(let v): return try NativeJSONValue.from(JSONEncoder().encode(v)); case .action(let v): return try NativeJSONValue.from(JSONEncoder().encode(v)); case .wait(let v): return try NativeJSONValue.from(JSONEncoder().encode(v)); case .actionStatus(let v): return try NativeJSONValue.from(JSONEncoder().encode(v)); case .actionCancel(let v): return try NativeJSONValue.from(JSONEncoder().encode(v)); case .actionReconcile(let v): return try NativeJSONValue.from(JSONEncoder().encode(v)); case .sessionStatus(let v), .sessionClose(let v): return try NativeJSONValue.from(JSONEncoder().encode(v)) } } }
}
struct NativeRequestEnvelope: Codable, Sendable {
    let schema: String; let schemaVersion: Int; let requestID: String; let operation: NativeOperation; let payload: NativeRequestPayload
    enum CodingKeys: String, CodingKey { case schema; case schemaVersion="schema_version"; case requestID="request_id"; case operation, payload }
    init(schema:String,schemaVersion:Int,requestID:String,operation:NativeOperation,payload:NativeRequestPayload) { self.schema=schema; self.schemaVersion=schemaVersion; self.requestID=requestID; self.operation=operation; self.payload=payload }
    init(from decoder:Decoder) throws { let c=try decoder.container(keyedBy:CodingKeys.self); schema=try c.decode(String.self,forKey:.schema); schemaVersion=try c.decode(Int.self,forKey:.schemaVersion); requestID=try c.decode(String.self,forKey:.requestID); operation=try c.decode(NativeOperation.self,forKey:.operation); let value=try c.decode(NativeJSONValue.self,forKey:.payload); payload=try NativeRequestPayload.decode(value.data,operation:operation) }
    func encode(to encoder:Encoder) throws { var c=encoder.container(keyedBy:CodingKeys.self); try c.encode(schema,forKey:.schema); try c.encode(schemaVersion,forKey:.schemaVersion); try c.encode(requestID,forKey:.requestID); try c.encode(operation,forKey:.operation); try c.encode(try payload.jsonValue,forKey:.payload) }
}
struct NativeRequestFingerprintInput: Codable, Sendable {
    let schemaVersion: Int; let operation: NativeOperation; let semanticPayload: Data; let authorization: NativeDeliveryConstraints?
    enum CodingKeys: String, CodingKey { case schemaVersion="schema_version"; case operation; case semanticPayload="semantic_payload"; case authorization }
}
struct NativeDispatchReceipt: Codable, Sendable {
    let dispatch: NativeDispatch; let outcome: NativeOutcome; let verification: NativeVerification; let cleanup: NativeCleanup
    let emittedUnits: Int; let evidenceIDs: [String]; let errorCode: NativeErrorCode?; let unavailableReason: NativeUnavailableReason?
    var message: String? = nil
    var nativeErrorCode: Int32? = nil
    enum CodingKeys: String, CodingKey { case nativeErrorCode = "native_error_code", message, dispatch, outcome, verification, cleanup; case emittedUnits="emitted_units"; case evidenceIDs="evidence_ids"; case errorCode="error_code"; case unavailableReason="unavailable_reason" }
}
struct NativeResponseEnvelope: Codable, Sendable {
    let schema: String
    let schemaVersion: Int
    let requestID: String
    let result: NativeDispatchReceipt
    enum CodingKeys: String, CodingKey { case schema, result; case schemaVersion="schema_version"; case requestID="request_id" }
}

/// Strict public-v2 decoder. It validates the envelope and operation payload before any runtime service is started.
enum NativeRequestDecoder {
    static func decode(_ data: Data) throws -> NativeRequestEnvelope {
        guard data.count <= 1_048_576 else { throw bad("Request exceeds 1 MiB.") }
        let object = try jsonObject(data)
        try exact(object, required: ["schema","schema_version","request_id","operation","payload"])
        guard object["schema"] as? String == "macos.driver.native_request",
              integer(object["schema_version"]) == 2,
              let requestID = object["request_id"] as? String, validString(requestID, max: 128),
              let rawOperation = object["operation"] as? String, let operation = NativeOperation(rawValue: rawOperation),
              let payload = object["payload"] as? [String: Any] else { throw bad("Malformed native v2 envelope.") }
        try validate(operation, payload)
        let payloadData = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys, .fragmentsAllowed])
        let typedPayload = try NativeRequestPayload.decode(payloadData, operation: operation)
        return NativeRequestEnvelope(schema: "macos.driver.native_request", schemaVersion: 2, requestID: requestID, operation: operation, payload: typedPayload)
    }
    static func canonicalFingerprintInput(_ request: NativeRequestEnvelope) throws -> Data {
        let semantic = try JSONSerialization.jsonObject(with: request.payload.jsonValue.data)
        let input: [String: Any] = ["schema_version": 2, "operation": request.operation.rawValue, "semantic_payload": semantic]
        return try JSONSerialization.data(withJSONObject: input, options: [.sortedKeys, .fragmentsAllowed])
    }
    private static func validate(_ op: NativeOperation, _ p: [String: Any]) throws {
        switch op {
        case .observe:
            try exact(p, required:["bundle_id","include_values","max_nodes","max_depth"], optional:["pid","window_title"])
            try string(p,"bundle_id",256); try bool(p,"include_values"); try intRange(p,"max_nodes",1...1500); try intRange(p,"max_depth",1...24)
            if p["pid"] != nil { try intRange(p,"pid",1...Int.max) }; if p["window_title"] != nil { try string(p,"window_title",1024) }
        case .expand:
            try exact(p, required:["continuation_token","limit"]); try string(p,"continuation_token",256); try intRange(p,"limit",1...128)
        case .action:
            try exact(p, required:["kind","ref","idempotency_key","timeout_ms","delivery"], optional:["expected_value","boolean_value","number_value","expected_boolean","expected_number","range_start","range_length","key","modifiers","text","geometry","button","click_count","scroll_axis","scroll_direction","scroll_amount","scroll_units","source","destination","modal_action"])
            guard let kind=(p["kind"] as? String).flatMap(NativeActionKind.init(rawValue:)) else { throw bad("Unknown action kind.") }
            try ref(p["ref"]); try string(p,"idempotency_key",256); try intRange(p,"timeout_ms",1...60_000); try delivery(p["delivery"])
            if p["expected_value"] != nil { try string(p,"expected_value",102_400,allowEmpty:true) }
            if p["boolean_value"] != nil { try bool(p,"boolean_value") }; if p["number_value"] != nil { try finiteNumber(p,"number_value") }
            if p["expected_boolean"] != nil { try bool(p,"expected_boolean") }; if p["expected_number"] != nil { try finiteNumber(p,"expected_number") }
            if p["range_start"] != nil { try intRange(p,"range_start",0...1_000_000) }; if p["range_length"] != nil { try intRange(p,"range_length",0...1_000_000) }
            if p["key"] != nil { try string(p,"key",64) }; if p["modifiers"] != nil { try stringArray(p,"modifiers",maxCount:4,maxLength:32,allowed:["command","shift","option","control"]) }
            if p["text"] != nil { try text(p["text"]) }; if p["geometry"] != nil { try geometry(p["geometry"]) }
            if p["source"] != nil { try point(p["source"]) }; if p["destination"] != nil { try point(p["destination"]) }
            if p["click_count"] != nil { try intRange(p,"click_count",1...2) }; if p["scroll_amount"] != nil { try finiteNumber(p,"scroll_amount",range:0.000001...1_000_000) }
            try actionFields(kind,p)
        case .wait:
            try exact(p, required:["ref","predicate","timeout_ms"], optional:["value"]); try ref(p["ref"])
            guard let s=p["predicate"] as? String, NativePredicate(rawValue:s) != nil else { throw bad("Unknown wait predicate.") }; try intRange(p,"timeout_ms",1...5000)
            if p["value"] != nil { try string(p,"value",102_400,allowEmpty:true) }
            let predicate = NativePredicate(rawValue: s)!
            if [.valueEquals, .booleanEquals, .numericEquals, .expectedWindowPresent].contains(predicate), p["value"] == nil { throw bad("This predicate requires a typed value.") }
            if ![.valueEquals, .booleanEquals, .numericEquals, .expectedWindowPresent].contains(predicate), p["value"] != nil { throw bad("value does not apply to this predicate.") }
            if predicate == .booleanEquals, let value = p["value"] as? String, value != "true" && value != "false" { throw bad("boolean_equals requires the literal true or false.") }
            if predicate == .numericEquals, let value = p["value"] as? String, let number = Double(value), number.isFinite == false { throw bad("numeric_equals requires a finite numeric value.") }
            if predicate == .numericEquals, let value = p["value"] as? String, Double(value) == nil { throw bad("numeric_equals requires a finite numeric value.") }
        case .actionStatus: try exact(p,required:["idempotency_key"]); try string(p,"idempotency_key",256)
        case .actionCancel: try exact(p,required:["action_id"]); try string(p,"action_id",128)
        case .actionReconcile: try exact(p,required:["idempotency_key","evidence_ids"]); try string(p,"idempotency_key",256); try stringArray(p,"evidence_ids",maxCount:64,maxLength:128)
        case .sessionStatus: try exact(p,required:[],optional:["session_id"]); if p["session_id"] != nil { try string(p,"session_id",128) }
        case .sessionClose: try exact(p,required:["session_id"]); try string(p,"session_id",128)
        }
    }
    private static func actionFields(_ k: NativeActionKind,_ p:[String:Any]) throws {
        let has: (String)->Bool = { p[$0] != nil }
        let delivery = (p["delivery"] as? [String:Any])?["delivery"] as? String
        func only(_ allowed:Set<String>) throws { let fields=Set(p.keys).subtracting(["kind","ref","idempotency_key","timeout_ms","delivery"]); guard fields.isSubset(of:allowed) else { throw bad("Fields do not apply to this action.") } }
        switch k {
        case .press,.focus,.reveal,.menu: try only([])
        case .move: try only(["geometry"]); guard has("geometry") else { throw bad("move requires geometry.") }
        case .ensureBoolean: try only(["boolean_value","expected_boolean"]); guard has("boolean_value"),has("expected_boolean") else { throw bad("ensure_boolean requires typed current and desired boolean values.") }
        case .setNumeric: try only(["number_value","expected_number"]); guard has("number_value"),has("expected_number") else { throw bad("set_numeric requires typed current and desired numeric values.") }
        case .selectItem: try only(["expected_boolean"]); guard has("expected_boolean") else { throw bad("select_item requires the expected selected state.") }
        case .selectRange: try only(["range_start","range_length"]); guard has("range_start"),has("range_length") else { throw bad("select_range requires a complete range.") }
        case .replace,.insert,.append:
            try only(["text","range_start","range_length"]); guard let t=p["text"] as? [String:Any],t["mode"] as? String == k.rawValue else { throw bad("Text mode must match action kind.") }
            if k == .replace { guard t["expected_current"] != nil else { throw bad("replace requires exact expected_current text.") } }
            if k == .insert { guard ["unicode_text", "selected_text"].contains(t["mechanism"] as? String ?? ""), has("range_start"),has("range_length"),t["expected_current"] != nil else { throw bad("insert requires an explicit selection range and expected_current text.") } }
            if k == .append { guard ["unicode_text", "selected_text"].contains(t["mechanism"] as? String ?? ""), t["expected_current"] != nil else { throw bad("append requires a supported text mechanism and expected_current text.") } }
        case .key: try only(["key"]); guard has("key") else { throw bad("key requires key.") }
        case .hotkey: try only(["key","modifiers"]); guard has("key"),has("modifiers") else { throw bad("hotkey requires key and modifiers.") }
        case .click: try only(["geometry","button","click_count"]); guard has("geometry"),has("button"),has("click_count"), let b=p["button"] as? String,NativeMouseButton(rawValue:b) != nil else { throw bad("click requires geometry, button, and click_count.") }
        case .drag: try only(["source","destination"]); guard has("source"),has("destination") else { throw bad("drag requires source and destination points.") }
        case .paste:
            try only(["text", "range_start", "range_length"]); guard has("range_start"), has("range_length"), let t=p["text"] as? [String:Any], t["mode"] as? String == "paste",t["mechanism"] as? String == "clipboard_paste", t["clipboard_preservation"] as? String == "supported_best_effort", t["expected_current"] != nil,
                (p["delivery"] as? [String:Any])?["allow_foreground"] as? Bool == true, delivery == "clipboard" else { throw bad("paste requires clipboard text and clipboard delivery.") }
        case .scroll:
            try only(["scroll_axis","scroll_direction","scroll_amount","scroll_units"]); guard has("scroll_axis"),has("scroll_direction"),has("scroll_amount"),has("scroll_units"),["horizontal","vertical"].contains(p["scroll_axis"] as? String ?? ""),["up","down","left","right"].contains(p["scroll_direction"] as? String ?? ""),["pixels","lines","pages"].contains(p["scroll_units"] as? String ?? "") else { throw bad("scroll requires axis, direction, positive amount, and units.") }
        case .modal: try only(["modal_action"]); guard let a=p["modal_action"] as? String,NativeModalAction(rawValue:a) != nil else { throw bad("modal requires accept or dismiss.") }
        }
        if [.press,.ensureBoolean,.setNumeric,.focus,.selectRange,.selectItem,.replace,.insert,.append,.reveal,.menu,.modal].contains(k), delivery != "semantic_ax" { throw bad("This action requires semantic_ax delivery.") }
        if [.move,.click,.drag,.scroll,.key,.hotkey].contains(k), delivery != "foreground_input" { throw bad("This action requires foreground_input delivery.") }
        if delivery == "foreground_input", (p["delivery"] as? [String:Any])?["allow_foreground"] as? Bool != true { throw bad("Foreground input requires authorization.") }
    }
    private static func delivery(_ v:Any?) throws { guard let d=v as? [String:Any] else { throw bad("delivery must be object.") }; try exact(d,required:["delivery","allow_foreground"]); guard let s=d["delivery"] as? String, NativeDelivery(rawValue:s) != nil else { throw bad("Unknown delivery.") }; try bool(d,"allow_foreground"); if s == "foreground_input" && (d["allow_foreground"] as? Bool) != true { throw bad("Foreground delivery requires authorization.") } }
    private static func ref(_ v:Any?) throws { guard let r=v as? [String:Any] else { throw bad("ref must be object.") }; try exact(r,required:["producer_id","session_epoch","worker_epoch","process_generation","window_token","element_token","snapshot_generation","subtree_generation","expires_at_monotonic_ns"]); for k in ["producer_id","session_epoch","worker_epoch","process_generation","window_token","element_token"] { try string(r,k,256) }; try intRange(r,"snapshot_generation",0...Int.max); try intRange(r,"subtree_generation",0...Int.max); guard let n=unsignedInteger(r["expires_at_monotonic_ns"]),n>0 else { throw bad("Invalid ref expiry.") } }
    private static func text(_ v:Any?) throws { guard let t=v as? [String:Any] else { throw bad("text must be object.") }; try exact(t,required:["mode","mechanism","text"],optional:["expected_current", "clipboard_preservation"]); guard let m=t["mode"] as? String,NativeTextMode(rawValue:m) != nil, let mechanism=t["mechanism"] as? String,NativeTextMechanism(rawValue:mechanism) != nil else { throw bad("Unknown text mode or mechanism.") }; if let preservation = t["clipboard_preservation"] { guard preservation as? String == "supported_best_effort", mechanism == "clipboard_paste" else { throw bad("Invalid clipboard preservation mode.") } }; try string(t,"text",102_400,allowEmpty:true); if t["expected_current"] != nil { try string(t,"expected_current",102_400,allowEmpty:true) }; if m == "replace" && t["expected_current"] == nil { throw bad("replace text requires expected_current.") } }
    private static func geometry(_ v:Any?) throws { guard let g=v as? [String:Any] else { throw bad("geometry must be object.") }; try exact(g,required:["coordinate_space","geometry_generation","x","y"]); guard let s=g["coordinate_space"] as? String,NativeCoordinateSpace(rawValue:s) != nil else { throw bad("Unknown coordinate space.") }; try intRange(g,"geometry_generation",0...Int.max); try finiteNumber(g,"x",range:-1_000_000...1_000_000); try finiteNumber(g,"y",range:-1_000_000...1_000_000) }
    private static func point(_ v:Any?) throws { guard let p=v as? [String:Any] else { throw bad("point must be object.") }; try exact(p,required:["geometry"],optional:["ref"]); try geometry(p["geometry"]); if p["ref"] != nil { try ref(p["ref"]) } }
    private static func jsonObject(_ d:Data)throws->[String:Any] { let raw:Any; do { raw=try JSONSerialization.jsonObject(with:d,options:[.fragmentsAllowed]) } catch { throw bad("Invalid JSON.") }; guard let o=raw as? [String:Any] else { throw bad("Expected JSON object.") }; return o }
    private static func exact(_ o:[String:Any],required:[String],optional:[String]=[])throws { let keys=Set(o.keys); guard Set(required).isSubset(of:keys),keys.isSubset(of:Set(required+optional)) else { throw bad("Missing or unknown object keys.") } }
    private static func integer(_ v:Any?)->Int? { guard let n=v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else{return nil}; return Int(n.stringValue) }
    private static func unsignedInteger(_ v:Any?)->UInt64? { guard let n=v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else{return nil}; return UInt64(n.stringValue) }
    private static func intRange(_ o:[String:Any],_ k:String,_ r:ClosedRange<Int>)throws { guard let n=integer(o[k]),r.contains(n) else { throw bad("\(k) is outside its integer range.") } }
    private static func finiteNumber(_ o:[String:Any],_ k:String,range:ClosedRange<Double> = -1e12...1e12)throws { guard let n=o[k] as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID(),n.doubleValue.isFinite,range.contains(n.doubleValue) else { throw bad("\(k) must be a finite in-range number.") } }
    private static func bool(_ o:[String:Any],_ k:String)throws { guard let n=o[k] as? NSNumber,CFGetTypeID(n)==CFBooleanGetTypeID() else { throw bad("\(k) must be boolean.") } }
    private static func string(_ o:[String:Any],_ k:String,_ max:Int,allowEmpty:Bool=false)throws { guard let s=o[k] as? String,validString(s,max:max),allowEmpty || !s.isEmpty else { throw bad("\(k) must be a bounded string.") } }
    private static func validString(_ s:String,max:Int)->Bool { s.utf8.count<=max && !s.contains("\0") }
    private static func stringArray(_ o:[String:Any],_ k:String,maxCount:Int,maxLength:Int,allowed:Set<String>?=nil)throws { guard let a=o[k] as? [String],a.count<=maxCount,a.allSatisfy({validString($0,max:maxLength) && !$0.isEmpty && (allowed == nil || allowed!.contains($0))}),Set(a).count==a.count else { throw bad("\(k) must be a bounded distinct string array.") } }
    private static func bad(_ s:String)->DriverError { DriverError(code:"INVALID_REQUEST",message:s) }
}
