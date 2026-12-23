import AppKit
import SwiftUI

struct FixturePointerPad: NSViewRepresentable {
    let instanceID: String
    final class Pad: NSView {
        var instanceID = ""
        private var pendingSingle: DispatchWorkItem?
        override func isAccessibilityElement() -> Bool { true }
        override func accessibilityRole() -> NSAccessibility.Role? { .button }
        override func isAccessibilityEnabled() -> Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.controlBackgroundColor.setFill(); bounds.fill()
            ("Pointer qualification surface" as NSString).draw(at: NSPoint(x: 8, y: 12), withAttributes: [.foregroundColor:NSColor.labelColor])
        }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount >= 2 { pendingSingle?.cancel(); pendingSingle = nil }
        }
        override func mouseUp(with event: NSEvent) {
            if event.clickCount == 2 { record("pointer_double"); return }
            guard event.clickCount == 1 else { return }
            let work = DispatchWorkItem { [weak self] in self?.record("pointer_single") }
            pendingSingle = work
            DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval + 0.05, execute: work)
        }
        override func rightMouseDown(with event: NSEvent) {}
        override func rightMouseUp(with event: NSEvent) { record("pointer_right") }
        private func record(_ operation: String) {
            FixtureOracle.shared.record(instanceID: instanceID, controlID: "fixture.pointer-pad", operation: operation, value: "accepted")
        }
    }
    func makeNSView(context: Context) -> Pad {
        let view = Pad(); view.instanceID = instanceID; view.setAccessibilityIdentifier("fixture.pointer-pad"); return view
    }
    func updateNSView(_ view: Pad, context: Context) { view.instanceID = instanceID }
}
