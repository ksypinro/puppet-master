import AppKit
import SwiftUI

/// An owned board with an ordinary left-button drag gesture. Only actual mouse
/// handlers transfer card A; harness commands configure interference and reset.
struct FixtureDragView: View {
    @State private var instance = UUID().uuidString.lowercased()
    var body: some View {
        VStack {
            Text("Owned drag board").accessibilityIdentifier("fixture.instance." + instance)
            DragSurface(instance: instance).frame(width: 620, height: 300)
        }.padding(20).background(FixtureWindowIdentity(instanceID: instance).frame(width: 0, height: 0))
    }
}
private struct DragSurface: NSViewRepresentable {
    let instance: String
    func makeNSView(context: Context) -> DragBoard { DragBoard(instance: instance) }
    func updateNSView(_ view: DragBoard, context: Context) {}
}
private final class DragBoard: NSView {
    let instance: String
    let source = DragCard()
    let destination = DragRegion()
    let overlay = DragRegion()
    let status = NSTextField(labelWithString: "")
    var timer: Timer?
    var active = false
    var acceptsDrop = true
    var location = "A"
    var effects = 0
    var downs = 0
    var releases = 0
    var moves = 0
    var attempt = 0
    init(instance: String) {
        self.instance = instance
        super.init(frame: .zero)
        source.board = self
        source.setAccessibilityIdentifier("fixture.drag.source")
        destination.setAccessibilityIdentifier("fixture.drag.destination")
        overlay.setAccessibilityIdentifier("fixture.drag.occluder")
        destination.label = "Column B"; source.label = "Card A"; overlay.label = "Owned occluder"
        status.setAccessibilityIdentifier("fixture.drag.state")
        status.frame = NSRect(x: 10, y: 10, width: 600, height: 60)
        addSubview(destination); addSubview(source); addSubview(overlay); addSubview(status)
        reset()
        record("instance", instance)
    }
    required init?(coder: NSCoder) { fatalError("unavailable") }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow(); timer?.invalidate(); timer = nil
        guard window != nil else { return }
        let timer = Timer(timeInterval: 0.025, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.consumeCommand() }
        }
        self.timer = timer; RunLoop.main.add(timer, forMode: .common)
    }
    func reset() {
        guard !active else { return }
        source.frame = NSRect(x: 30, y: 125, width: 110, height: 70)
        destination.frame = NSRect(x: 440, y: 100, width: 150, height: 120)
        overlay.frame = source.frame; overlay.isHidden = true
        acceptsDrop = true; location = "A"; effects = 0; downs = 0; releases = 0; moves = 0; attempt += 1
        publish()
    }
    func down(_ event: NSEvent) {
        guard !active, location == "A" else { return }
        active = true; downs += 1
        record("drag_down", json(["card": "A", "attempt": attempt])); publish()
    }
    func drag(_ event: NSEvent) {
        guard active else { return }
        moves += 1; publish()
        // Source geometry stays fixed until release; the drag preview is not the source.
        record("drag_move", json(["attempt": attempt, "moves": moves]))
    }
    func up(_ event: NSEvent) {
        guard active else { return }
        active = false; releases += 1
        let point = convert(event.locationInWindow, from: nil)
        let inside = destination.frame.contains(point)
        if inside && acceptsDrop && moves > 0 && effects == 0 {
            location = "B"; effects += 1
            source.frame.origin = NSPoint(x: destination.frame.minX + 20, y: destination.frame.minY + 25)
            record("drop_commit", json(["card": "A", "destination": "B", "attempt": attempt]))
        } else {
            record("drop_rejected", json(["card": "A", "attempt": attempt]))
        }
        record("drag_release", json(["attempt": attempt, "inside_destination": inside]))
        publish(); record("drag_model", state())
    }
    func state() -> String {
        json(["card": "A", "location": location, "effects": effects, "active": active,
              "downs": downs, "releases": releases, "moves": moves, "attempt": attempt, "accepts_drop": acceptsDrop])
    }
    func publish() { status.stringValue = state(); source.needsDisplay = true; destination.needsDisplay = true }
    func consumeCommand() {
        guard let command = FixtureFaultController.shared.nextCommand(instanceID: instance), let kind = command["kind"] else { return }
        switch kind {
        case "drag_reset": reset()
        case "drag_reject": acceptsDrop = false
        case "drag_occlude": overlay.frame = source.frame; overlay.isHidden = false
        case "drag_move_source": source.frame.origin.x += 180
        case "drag_move_destination": destination.frame.origin.y += 35
        case "drag_snapshot": break
        default: return
        }
        publish(); record("drag_model", state()); record("drag_command", command["id"] ?? "")
    }
    func json(_ value: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
    }
    func record(_ operation: String, _ value: String) {
        FixtureOracle.shared.record(instanceID: instance, controlID: "fixture.drag", operation: operation, value: value)
    }
}
private class DragRegion: NSView {
    var label = ""
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { label }
    override func isAccessibilityEnabled() -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill(); bounds.fill()
        (label as NSString).draw(at: NSPoint(x: 8, y: 25), withAttributes: [.foregroundColor: NSColor.labelColor])
    }
}
private final class DragCard: DragRegion {
    weak var board: DragBoard?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { board?.down(event) }
    override func mouseDragged(with event: NSEvent) { board?.drag(event) }
    override func mouseUp(with event: NSEvent) { board?.up(event) }
}
