import CoreFoundation
import Foundation
import XCTest
@testable import MacOSDriver

final class NativeContractTests: XCTestCase {
    private var package: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }

    func testStrictExamplesDecodeAndMatchSchemaBranches() throws {
        let schemaData = try Data(contentsOf: package.appendingPathComponent("Schemas/native-control-v2.schema.json"))
        let schema = try XCTUnwrap(JSONSerialization.jsonObject(with: schemaData) as? [String: Any])
        for name in ["native-v2-observe.json", "native-v2-expand.json", "native-v2-action.json", "native-v2-select-item.json", "native-v2-paste.json", "native-v2-menu.json", "native-v2-modal.json", "native-v2-reveal.json", "native-v2-focus.json", "native-v2-select-range.json", "native-v2-replace.json", "native-v2-reconcile.json", "native-v2-status.json", "native-v2-response.json", "native-v2-observation-response.json"] {
            let data = try Data(contentsOf: package.appendingPathComponent("Examples").appendingPathComponent(name))
            let instance = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            try schemaValidate(instance, schema: schema, root: schema, path: name)
            if name == "native-v2-response.json" { XCTAssertNoThrow(try JSONDecoder().decode(NativeResponseEnvelope.self, from: data)); continue }; if name == "native-v2-observation-response.json" { XCTAssertNoThrow(try JSONDecoder().decode(NativeObservationResponseEnvelope.self, from: data)); continue }
            let op = try XCTUnwrap(instance["operation"] as? String)
            let defs = try XCTUnwrap(schema["$defs"] as? [String: Any])
            let requestSchema = try XCTUnwrap(defs["requestEnvelope"] as? [String: Any])
            let branches = try XCTUnwrap(requestSchema["oneOf"] as? [[String: Any]])
            XCTAssertTrue(branches.contains { branch in
                guard let props = branch["properties"] as? [String: Any], let operation = props["operation"] as? [String: Any] else { return false }
                return operation["const"] as? String == op
            }, "No schema branch for \(op)")
            let properties = try XCTUnwrap(requestSchema["properties"] as? [String: Any])
            XCTAssertEqual((properties["schema"] as? [String: Any])?["const"] as? String, instance["schema"] as? String)
            XCTAssertEqual((properties["schema_version"] as? [String: Any])?["const"] as? Int, instance["schema_version"] as? Int)
            XCTAssertNotNil(defs["action"]); XCTAssertNotNil(defs["observe"])
            XCTAssertNoThrow(try NativeRequestDecoder.decode(data))
        }
        let responseData = try Data(contentsOf: package.appendingPathComponent("Examples/native-v2-response.json"))
        let responseObject = try XCTUnwrap(JSONSerialization.jsonObject(with: responseData) as? [String: Any])
        XCTAssertEqual(responseObject["schema"] as? String, "macos.driver.native_response")
        XCTAssertNoThrow(try JSONDecoder().decode(NativeResponseEnvelope.self, from: responseData))
        XCTAssertNotNil((schema["$defs"] as? [String: Any])?["responseEnvelope"])
    }

    func testTypedRequestEnvelopeRoundTripsObjectPayload() throws {
        let data = try Data(contentsOf: package.appendingPathComponent("Examples/native-v2-observe.json"))
        let request = try NativeRequestDecoder.decode(data)
        let encoded = try JSONEncoder().encode(request)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertTrue(object["payload"] is [String: Any], "payload must stay a JSON object")
        XCTAssertFalse(object["payload"] is String, "payload must not be base64")
        let decoded = try JSONDecoder().decode(NativeRequestEnvelope.self, from: encoded)
        XCTAssertEqual(decoded.operation, .observe)
        guard case .observe(let payload) = decoded.payload else { return XCTFail("operation must select observe DTO") }
        XCTAssertEqual(payload.bundleID, "com.example.fixture")
    }

    func testJSONValuePreservesWideIntegerPrecision() throws {
        let source = Data(#"{"signed":-9007199254740993,"unsigned":18446744073709551615,"fraction":1.25}"#.utf8)
        let decoded = try JSONDecoder().decode(NativeJSONValue.self, from: source)
        let encoded = try JSONEncoder().encode(decoded)
        let originalObject = try XCTUnwrap(JSONSerialization.jsonObject(with: source) as? [String: NSNumber])
        let roundTripObject = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: NSNumber])
        XCTAssertEqual(originalObject["signed"]?.stringValue, roundTripObject["signed"]?.stringValue)
        XCTAssertEqual(originalObject["unsigned"]?.stringValue, roundTripObject["unsigned"]?.stringValue)
        XCTAssertEqual(originalObject["fraction"]?.stringValue, roundTripObject["fraction"]?.stringValue)
    }

    func testNativeActionCrossFieldFailuresMatchSchemaAndDecoder() throws {
        let schemaData = try Data(contentsOf: package.appendingPathComponent("Schemas/native-control-v2.schema.json"))
        let schema = try XCTUnwrap(JSONSerialization.jsonObject(with: schemaData) as? [String: Any])
        let base = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: package.appendingPathComponent("Examples/native-v2-action.json"))) as? [String: Any])
        let invalids: [([String:Any], String)] = [
            ({ var x=base; var p=x["payload"] as! [String:Any]; p["kind"]="paste"; p["text"]=["mode":"paste","mechanism":"clipboard_paste","text":"x"]; x["payload"]=p; return x }(), "paste wrong delivery"),
            ({ var x=base; var p=x["payload"] as! [String:Any]; p["kind"]="click"; p["geometry"]=["coordinate_space":"cocoa_screen_points","geometry_generation":1,"x":1,"y":2]; p["button"]="left"; p["click_count"]=1; x["payload"]=p; return x }(), "click missing foreground delivery"),
            ({ var x=base; var p=x["payload"] as! [String:Any]; p["kind"]="set_numeric"; p["number_value"]=3; p["expected_value"]="2"; x["payload"]=p; return x }(), "numeric string precondition"),
            ({ var x=base; var p=x["payload"] as! [String:Any]; p["kind"]="drag"; p["geometry"]=["coordinate_space":"cocoa_screen_points","geometry_generation":1,"x":1,"y":2]; x["payload"]=p; return x }(), "single point drag"),
            ({ var x=base; var p=x["payload"] as! [String:Any]; p["kind"]="press"; p["geometry"]=["coordinate_space":"cocoa_screen_points","geometry_generation":1,"x":1,"y":2]; x["payload"]=p; return x }(), "press with irrelevant geometry"),
            ({ var x=base; var p=x["payload"] as! [String:Any]; p["kind"]="scroll"; p["scroll_axis"]="vertical"; p["scroll_direction"]="down"; p["scroll_amount"]=1; p["scroll_units"]="lines"; x["payload"]=p; return x }(), "scroll requires authorized foreground delivery")
        ]
        for (value,label) in invalids {
            let data = try JSONSerialization.data(withJSONObject:value,options:[.sortedKeys])
            XCTAssertThrowsError(try NativeRequestDecoder.decode(data), label)
            XCTAssertThrowsError(try schemaValidate(value,schema:schema,root:schema,path:label), label)
        }
    }

    private func schemaValidate(_ instance: Any, schema: [String:Any], root: [String:Any], path: String) throws {
        if let ref=schema["$ref"] as? String, ref.hasPrefix("#/$defs/") { let key=String(ref.dropFirst("#/$defs/".count)); try schemaValidate(instance, schema: try XCTUnwrap((root["$defs"] as? [String:Any])?[key] as? [String:Any]), root:root,path:path) }
        if let branches=schema["oneOf"] as? [[String:Any]] { let hits=branches.filter{(try? schemaValidate(instance,schema:$0,root:root,path:path)) != nil}; guard hits.count == 1 else { throw NSError(domain:"NativeSchema",code:1,userInfo:[NSLocalizedDescriptionKey:"\(path): oneOf matched \(hits.count)"]) } }
        if let type=schema["type"] as? String { let ok:Bool; switch type { case "object":ok=instance is [String:Any];case "array":ok=instance is [Any];case "string":ok=instance is String;case "boolean":ok=(instance as? NSNumber).map{CFGetTypeID($0)==CFBooleanGetTypeID()} ?? false;case "number":ok=(instance as? NSNumber).map{CFGetTypeID($0) != CFBooleanGetTypeID()} ?? false;case "integer":ok=(instance as? NSNumber).map{CFGetTypeID($0) != CFBooleanGetTypeID() && $0.doubleValue.rounded(.towardZero)==$0.doubleValue} ?? false;default:ok=true }; guard ok else { throw NSError(domain:"NativeSchema",code:13) } }
        if let branches=schema["allOf"] as? [[String:Any]] { for b in branches { try schemaValidate(instance,schema:b,root:root,path:path) } }
        if let branches=schema["anyOf"] as? [[String:Any]], !branches.contains(where:{(try? schemaValidate(instance,schema:$0,root:root,path:path)) != nil}) { throw NSError(domain:"NativeSchema",code:2) }
        if let expected=schema["const"], !jsonEqual(instance,expected) { throw NSError(domain:"NativeSchema",code:3) }
        if let values=schema["enum"] as? [Any], !values.contains(where:{jsonEqual(instance,$0)}) { throw NSError(domain:"NativeSchema",code:4) }
        if let object=instance as? [String:Any] {
            for key in schema["required"] as? [String] ?? [] where object[key] == nil { throw NSError(domain:"NativeSchema",code:5) }
            if let forbidden=schema["not"] as? [String:Any], (try? schemaValidate(instance,schema:forbidden,root:root,path:path)) != nil { throw NSError(domain:"NativeSchema",code:6) }
            let props=schema["properties"] as? [String:Any] ?? [:]
            for (key,value) in object { if let child=props[key] as? [String:Any] { try schemaValidate(value,schema:child,root:root,path:path+"."+key) } else if schema["additionalProperties"] as? Bool == false { throw NSError(domain:"NativeSchema",code:7) } }
        }
        if let number=instance as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { if let n=schema["minimum"] as? Double,number.doubleValue<n { throw NSError(domain:"NativeSchema",code:8) }; if let n=schema["maximum"] as? Double,number.doubleValue>n { throw NSError(domain:"NativeSchema",code:9) }; if let n=schema["exclusiveMinimum"] as? Double,number.doubleValue<=n { throw NSError(domain:"NativeSchema",code:10) } }
        if let string=instance as? String { if let n=schema["minLength"] as? Int,string.count<n { throw NSError(domain:"NativeSchema",code:11) }; if let n=schema["maxLength"] as? Int,string.count>n { throw NSError(domain:"NativeSchema",code:12) } }
        if let array=instance as? [Any], let items=schema["items"] as? [String:Any] { for item in array { try schemaValidate(item,schema:items,root:root,path:path) } }
    }
    private func jsonEqual(_ a:Any,_ b:Any)->Bool { if let x=a as? NSNumber,let y=b as? NSNumber { return x==y }; if let x=a as? String,let y=b as? String{return x==y}; return (a is NSNull)&&(b is NSNull) }

    func testUnknownKeysBooleansAsIntegersRangesAndCombinationsFailBeforeRoute() throws {
        let base = try JSONSerialization.jsonObject(with: Data(contentsOf: package.appendingPathComponent("Examples/native-v2-action.json"))) as! [String: Any]
        var cases: [[String: Any]] = []
        var unknown = base; var payload = unknown["payload"] as! [String: Any]; payload["surprise"] = true; unknown["payload"] = payload; cases.append(unknown)
        var boolNumber = base; payload = boolNumber["payload"] as! [String: Any]; payload["timeout_ms"] = true; boolNumber["payload"] = payload; cases.append(boolNumber)
        var outOfRange = base; payload = outOfRange["payload"] as! [String: Any]; payload["timeout_ms"] = 60001; outOfRange["payload"] = payload; cases.append(outOfRange)
        var invalidCombo = base; payload = invalidCombo["payload"] as! [String: Any]; payload["text"] = ["mode":"replace","mechanism":"accessibility_value","text":"x","expected_current":"old"]; invalidCombo["payload"] = payload; cases.append(invalidCombo)
        for value in cases {
            let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
            XCTAssertThrowsError(try NativeRequestDecoder.decode(data))
            // Public router also rejects before returning an operation that can reach a handler.
            XCTAssertThrowsError(try DriverRequestDecoder.decode(data))
        }
        let nonfinite = Data(#"{"schema":"macos.driver.native_request","schema_version":2,"request_id":"bad","operation":"native.action","payload":{"kind":"set_numeric","ref":{"producer_id":"p","session_epoch":"s","worker_epoch":"w","process_generation":"g","window_token":"win","element_token":"el","snapshot_generation":0,"subtree_generation":0,"expires_at_monotonic_ns":1},"idempotency_key":"k","timeout_ms":5,"delivery":{"delivery":"semantic_ax","allow_foreground":false},"expected_value":"0","number_value":1e999}}"#.utf8)
        XCTAssertThrowsError(try NativeRequestDecoder.decode(nonfinite))
    }

    func testV2ValidRequestIsRecognizedButNeverDispatched() throws {
        let data = try Data(contentsOf: package.appendingPathComponent("Examples/native-v2-action.json"))
        let request = try DriverRequestDecoder.decode(data)
        XCTAssertEqual(request.operation, NativeOperation.action.rawValue)
        XCTAssertFalse(request.payload.isEmpty)
    }

    func testExpansionRequiresOpaqueContinuationInsteadOfClientOffset() throws {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: package.appendingPathComponent("Examples/native-v2-expand.json"))
        guard case .expand(let payload) = try NativeRequestDecoder.decode(data).payload else { return XCTFail("expected expansion payload") }
        XCTAssertEqual(payload.continuationToken, "opaque-server-issued-token")
        XCTAssertEqual(payload.limit, 32)
        let forgedPath = Data(#"{"schema":"macos.driver.native_request","schema_version":2,"request_id":"expand-forged","operation":"native.expand","payload":{"ref":{"producer_id":"p","session_epoch":"s","worker_epoch":"w","process_generation":"g","window_token":"w","element_token":"e","snapshot_generation":1,"subtree_generation":1,"expires_at_monotonic_ns":99},"offset":100000,"limit":32}}"#.utf8)
        XCTAssertThrowsError(try NativeRequestDecoder.decode(forgedPath))
    }

    func testV1NonNativeAndLegacyMutationMigrationRegression() throws {
        let doctor = Data(#"{"schema":"macos.driver.request","schema_version":1,"request_id":"doctor-1","operation":"system.doctor","payload":{}}"#.utf8)
        XCTAssertEqual(try DriverRequestDecoder.decode(doctor).operation, "system.doctor")
        let legacy = Data(#"{"schema":"macos.driver.request","schema_version":1,"request_id":"legacy-1","operation":"ui.action","payload":{"schema":"macos.driver.action_request","schema_version":1,"request_id":"legacy-1","idempotency_key":"key-1","target":{"bundle_id":"com.example.fixture","process_start_time_ns":"1000","snapshot_id":"snap-1","ref":"snap-1:0","expected_role":"AXButton"},"action":{"kind":"press"},"timeout_ms":1000,"allow_foreground":false}}"#.utf8)
        XCTAssertThrowsError(try DriverRequestDecoder.decode(legacy)) { error in
            XCTAssertEqual((error as? DriverError)?.code, "MIGRATION_REQUIRED")
        }
    }

    func testFingerprintIgnoresRequestIDAndIsCanonical() throws {
        let first = try Data(contentsOf: package.appendingPathComponent("Examples/native-v2-action.json"))
        var obj = try JSONSerialization.jsonObject(with: first) as! [String: Any]; obj["request_id"] = "different-id"
        let second = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
        let a = try NativeRequestDecoder.canonicalFingerprintInput(NativeRequestDecoder.decode(first))
        let b = try NativeRequestDecoder.canonicalFingerprintInput(NativeRequestDecoder.decode(second))
        XCTAssertEqual(a, b)
    }
}
