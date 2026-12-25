import AppKit
import ApplicationServices
import Foundation

/// A CDP window ID is never treated as a macOS window ID. Match the browser PID
/// and full AX window geometry, require one match, then retain process generation.
enum BrowserHandoff {
    static func prepare(_ request: DriverRequest) throws -> [String: Any] {
        let bundle = request.payload["bundle_id"] as! String
        try HostPolicy.requirePermitted(bundleID: bundle)
        guard AXIsProcessTrusted() else { throw DriverError(code: "PERMISSION_REQUIRED", message: "Native browser handoff requires Accessibility trust for this runtime.") }
        guard var record = try BrowserClient.request(request) as? [String: Any], let token = record["handoff_token"] as? String else {
            throw DriverError(code: "NATIVE_IDENTITY_UNAVAILABLE", message: "Browser did not provide a handoff identity.")
        }
        do {
            let observation = try observe(record, bundle: bundle, expectedStart: nil)
            let windowTitle = observation.windowTitle ?? ""
            let nativeV2 = try observeV2(bundle: bundle, pid: observation.process.pid, windowTitle: windowTitle)
            guard let windowNode = nativeV2.nodes.first(where: { $0.role == "AXWindow" }),
                  let windowRef = windowNode.ref else {
                throw DriverError(code: "NATIVE_IDENTITY_UNAVAILABLE", message: "The v2 observer did not issue an exact native window reference.")
            }
            guard let witness = nativeV2.windowWitness, nativeV2.selectedWindow == true else {
                throw DriverError(code: "NATIVE_WINDOW_NOT_FOCUSED", message: "The exact v2 window is not selected or lacks continuity evidence.")
            }
            let native: [String: Any] = ["identity_schema_version": 2, "window_witness": witness, "bundle_id": bundle,
                "process_start_time_ns": observation.process.startTimeNS!, "window_title": windowTitle,
                "process_generation": windowRef.processGeneration, "worker_epoch": windowRef.workerEpoch,
                "window_token": windowRef.windowToken,
                "target_ref": try JSONSerialization.jsonObject(with: JSONEncoder.sorted.encode(windowRef))]
            _ = try BrowserClient.request(DriverRequest(requestID: request.requestID, operation: "browser.handoff.bind", payload: ["handoff_token": token, "native_identity": native]))
            record["native_identity"] = native
            record["native_observation"] = try JSONSerialization.jsonObject(with: JSONEncoder.sorted.encode(nativeV2))
            record["lease"] = "released_use_native_action_scheduler"
            return record
        } catch {
            _ = try? BrowserClient.request(DriverRequest(requestID: request.requestID, operation: "browser.handoff.cancel", payload: ["handoff_token": token]))
            throw error
        }
    }

    static func complete(_ request: DriverRequest) throws -> [String: Any] {
        guard let record = try BrowserClient.request(DriverRequest(requestID: request.requestID, operation: "browser.handoff.status", payload: request.payload)) as? [String: Any],
              let native = record["native_identity"] as? [String: Any], let bundle = native["bundle_id"] as? String,
              let start = native["process_start_time_ns"] as? String else {
            throw DriverError(code: "HANDOFF_EXPIRED", message: "Native identity was not bound to this handoff.")
        }
        guard native["identity_schema_version"] as? Int == 2,
              let originalWitness = native["window_witness"] as? String, !originalWitness.isEmpty else {
            throw DriverError(code: "HANDOFF_EXPIRED", message: "This handoff lacks its original native window continuity witness.")
        }
        let legacy = try observe(record, bundle: bundle, expectedStart: start)
        let current = try observeV2(bundle: bundle, pid: legacy.process.pid, windowTitle: legacy.windowTitle ?? "")
        guard let processGeneration = native["process_generation"] as? String,
              let workerEpoch = native["worker_epoch"] as? String,
              current.windowWitness == originalWitness, current.selectedWindow == true,
              current.nodes.compactMap(\.ref).contains(where: { $0.processGeneration == processGeneration && $0.workerEpoch == workerEpoch }) else {
            throw DriverError(code: "HANDOFF_EXPIRED", message: "The native worker no longer observes the bound process generation.")
        }
        return try BrowserClient.request(request) as? [String: Any] ?? [:]
    }

    private static func observeV2(bundle: String, pid: Int32, windowTitle: String) throws -> NativeObservation {
        let payload = NativeObservePayload(bundleID: bundle, pid: Int(pid), windowTitle: windowTitle,
            includeValues: false, maxNodes: 1500, maxDepth: 24)
        let envelope = NativeRequestEnvelope(schema: "macos.driver.native_request", schemaVersion: 2,
            requestID: UUID().uuidString.lowercased(), operation: .observe, payload: .observe(payload))
        let data = try JSONEncoder.sorted.encode(envelope)
        let response = try NativeServiceLifecycle.dispatchReadOnly(data)
        if let error = try? JSONSerialization.jsonObject(with: response) as? [String: Any],
           let code = error["error_code"] as? String, let message = error["message"] as? String {
            throw DriverError(code: code, message: message)
        }
        let observation = try JSONDecoder().decode(NativeObservation.self, from: response)
        guard observation.coverage.verdict == .unique, observation.coverage.truncationReasons.isEmpty else {
            throw DriverError(code: "OBSERVATION_INCOMPLETE", message: "Browser handoff requires a complete unique v2 native observation.")
        }
        return observation
    }

    private static func observe(_ record: [String: Any], bundle: String, expectedStart: String?) throws -> Observation {
        try HostPolicy.requirePermitted(bundleID: bundle)
        guard AXIsProcessTrusted() else { throw DriverError(code: "PERMISSION_REQUIRED", message: "Accessibility permission is unavailable.") }
        if let pid = (record["browser_pid"] as? NSNumber)?.int32Value,
           NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
            throw DriverError(code: "NATIVE_BROWSER_NOT_FRONTMOST", message: "The authorized browser process is not the native foreground application.")
        }
        guard let pid = (record["browser_pid"] as? NSNumber)?.int32Value,
              let app = NSRunningApplication(processIdentifier: pid) else {
            throw DriverError(code: "NATIVE_IDENTITY_UNAVAILABLE", message: "The CDP browser PID has no native application identity.")
        }
        guard app.bundleIdentifier == bundle else {
            throw DriverError(code: "NATIVE_IDENTITY_UNAVAILABLE", message: "The requested bundle does not match the CDP browser process.")
        }
        guard let start = processStartTimeNS(app), expectedStart == nil || start == expectedStart else {
            throw DriverError(code: "NATIVE_IDENTITY_UNAVAILABLE", message: "The browser process start time is unavailable or changed.")
        }
        guard let bounds = record["bounds"] as? [String: Any],
              let x = (bounds["left"] as? NSNumber)?.doubleValue, let y = (bounds["top"] as? NSNumber)?.doubleValue,
              let w = (bounds["width"] as? NSNumber)?.doubleValue, let h = (bounds["height"] as? NSNumber)?.doubleValue else {
            throw DriverError(code: "NATIVE_IDENTITY_UNAVAILABLE", message: "CDP did not return complete native window bounds.")
        }
        func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var result: CFTypeRef?; return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
        }
        let application = AXUIElementCreateApplication(pid)
        let windows = attribute(application, kAXWindowsAttribute) as? [AXUIElement] ?? []
        let matches = windows.filter { window in
            guard let position = attribute(window, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
                  let size = attribute(window, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return false }
            var p = CGPoint.zero; var s = CGSize.zero
            guard AXValueGetValue(position as! AXValue, .cgPoint, &p), AXValueGetValue(size as! AXValue, .cgSize, &s) else { return false }
            return abs(p.x-x) <= 2 && abs(p.y-y) <= 2 && abs(s.width-w) <= 2 && abs(s.height-h) <= 2
        }
        guard matches.count == 1, let window = matches.first, let title = attribute(window, kAXTitleAttribute) as? String, !title.isEmpty else {
            throw DriverError(code: "AMBIGUOUS_NATIVE_WINDOW", message: "Browser geometry did not identify exactly one titled Accessibility window.")
        }
        guard let focused = attribute(application, kAXFocusedWindowAttribute), CFEqual(focused, window) else {
            throw DriverError(code: "NATIVE_WINDOW_NOT_FOCUSED", message: "The matched browser window is not the focused native window.")
        }
        return try AccessibilityReader().observe(bundleID: bundle, pid: pid, windowTitle: title)
    }
}
