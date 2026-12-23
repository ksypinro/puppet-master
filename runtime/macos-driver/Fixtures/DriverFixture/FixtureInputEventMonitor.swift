import AppKit
import SwiftUI

/// App-local event evidence. No global input monitor and no key characters are recorded.
@MainActor
final class FixtureInputEventMonitor {
    static let shared = FixtureInputEventMonitor()
    private final class OwnedWindow {
        weak var window: NSWindow?
        let instance: String
        init(_ window: NSWindow, _ instance: String) { self.window = window; self.instance = instance }
    }
    private var windows: [ObjectIdentifier: OwnedWindow] = [:]
    func register(_ window: NSWindow, instance: String) {
        windows = windows.filter { $0.value.window != nil }
        windows[ObjectIdentifier(window)] = OwnedWindow(window, instance)
    }
    private var monitor: Any?
    private var focusTimer: Timer?
    private var focusedControls: [String:String] = [:]
    private var lastFocusSample: [String:TimeInterval] = [:]
    func install() {
        guard monitor == nil else { return }
        focusTimer = Timer.scheduledTimer(withTimeInterval: 0.025, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.recordFocus() }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp,
            .rightMouseDown, .rightMouseUp, .mouseMoved, .leftMouseDragged, .rightMouseDragged,
            .keyDown, .keyUp, .flagsChanged, .scrollWheel]) { event in
            guard let window = event.window,
                  let owned = self.windows[ObjectIdentifier(window)], owned.window === window else { return event }
            if [.keyDown, .keyUp, .flagsChanged].contains(event.type),
               let editor = event.window?.firstResponder as? NSTextView,
               editor.delegate is NSSecureTextField { return event }
            var payload: [String: Any] = ["type": event.type.rawValue, "flags": event.modifierFlags.rawValue]
            if let cgEvent = event.cgEvent {
                payload["source_pid"] = cgEvent.getIntegerValueField(.eventSourceUnixProcessID)
            }
            switch event.type {
            case .keyDown, .keyUp, .flagsChanged:
                payload["key_code"] = event.keyCode
            case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp:
                payload["button"] = event.buttonNumber
                payload["click_count"] = event.clickCount
                payload["x"] = event.locationInWindow.x; payload["y"] = event.locationInWindow.y
            case .scrollWheel:
                payload["delta_x"] = event.scrollingDeltaX; payload["delta_y"] = event.scrollingDeltaY
            default:
                payload["x"] = event.locationInWindow.x; payload["y"] = event.locationInWindow.y
            }
            if let bytes = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
               let value = String(data: bytes, encoding: .utf8) {
                FixtureOracle.shared.record(instanceID: owned.instance,
                    controlID: "fixture.input-events", operation: "input_event", value: value)
            }
            return event
        }
    }
    private func recordFocus() {
        guard NSApp.isActive else { return }
        for window in NSApp.windows where window.isKeyWindow {
            guard let owned = windows[ObjectIdentifier(window)], owned.window === window else { continue }
            let windowID = owned.instance
            let identifier: String?
            if let editor = window.firstResponder as? NSTextView, let field = editor.delegate as? NSTextField {
                guard !(field is NSSecureTextField) else { continue }
                identifier = field.accessibilityIdentifier()
            } else { identifier = (window.firstResponder as? NSView)?.accessibilityIdentifier() }
            guard let identifier, !identifier.isEmpty else { continue }
            let now = ProcessInfo.processInfo.systemUptime
            guard focusedControls[windowID] != identifier || now - (lastFocusSample[windowID] ?? 0) >= 0.25 else { continue }
            lastFocusSample[windowID] = now
            focusedControls[windowID] = identifier
            FixtureOracle.shared.record(instanceID: owned.instance,
                controlID: identifier, operation: "focus", value: "focused")
        }
    }
}

struct FixtureWindowIdentity: NSViewRepresentable {
    let instanceID: String
    final class IdentityView: NSView {
        var instanceID = ""
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.identifier = NSUserInterfaceItemIdentifier("fixture.window." + instanceID)
            window?.acceptsMouseMovedEvents = true
            if let window { FixtureInputEventMonitor.shared.register(window, instance: instanceID) }
            FixtureInputEventMonitor.shared.install()
        }
    }
    func makeNSView(context: Context) -> IdentityView {
        let view = IdentityView(); view.instanceID = instanceID; return view
    }
    func updateNSView(_ view: IdentityView, context: Context) {
        view.instanceID = instanceID
        if let window = view.window { FixtureInputEventMonitor.shared.register(window, instance: instanceID) }
    }
}
