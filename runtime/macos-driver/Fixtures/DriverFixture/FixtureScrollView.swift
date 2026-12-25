import AppKit
import SwiftUI

/// A deliberately small native viewport with a 200-item model and recycled row
/// views. Only visible rows are materialized. Wheel events change the model;
/// harness commands configure faults but never stand in for a tested scroll.
struct FixtureScrollView: View {
    @State private var instanceID = UUID().uuidString.lowercased()
    var body: some View {
        VStack {
            Text("Nested virtual scroll fixture").accessibilityIdentifier("fixture.instance." + instanceID)
            ScrollSurface(instanceID: instanceID).frame(width: 580, height: 360)
        }.padding(20)
            .background(FixtureWindowIdentity(instanceID: instanceID).frame(width: 0, height: 0))
    }
}

private struct ScrollSurface: NSViewRepresentable {
    let instanceID: String
    func makeNSView(context: Context) -> ScrollFixtureRoot { ScrollFixtureRoot(instance: instanceID) }
    func updateNSView(_ view: ScrollFixtureRoot, context: Context) {}
}

private final class ScrollFixtureRoot: NSView {
    let instance: String
    let outer: FixtureScrollPane
    var inner: FixtureScrollPane
    var timer: Timer?
    init(instance: String) {
        self.instance = instance
        outer = FixtureScrollPane(axis: "horizontal", instance: instance, identifier: "fixture.scroll.outer")
        inner = FixtureScrollPane(axis: "vertical", instance: instance, identifier: "fixture.scroll.inner")
        super.init(frame: .zero)
        setAccessibilityElement(false)
        outer.frame = NSRect(x: 0, y: 0, width: 580, height: 340)
        addSubview(outer); outer.addSubview(inner)
        outer.didChange = { [weak self] in self?.positionInner() }
        positionInner()
        FixtureOracle.shared.record(instanceID: instance, controlID: "fixture.scroll", operation: "instance", value: instance)
        snapshot()
    }
    func startTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.025, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.consumeCommand() }
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { timer?.invalidate(); timer = nil } else { startTimer() }
    }
    func positionInner() {
        inner.frame = NSRect(x: 20 - outer.offset, y: 40, width: 480, height: 240)
        inner.refreshRows()
    }
    func snapshot() { outer.record("viewport"); inner.record("viewport") }
    func consumeCommand() {
        guard let command = FixtureFaultController.shared.nextCommand(instanceID: instance), let kind = command["kind"] else { return }
        switch kind {
        case "scroll_reset":
            outer.frozen = false; inner.frozen = false; inner.ambiguous = false
            outer.offset = 0; inner.offset = 0; positionInner(); inner.refreshRows()
        case "scroll_freeze": inner.frozen = true
        case "scroll_ambiguous": inner.ambiguous = true; inner.refreshRows()
        case "scroll_end": inner.offset = inner.maximumOffset; inner.refreshRows()
        case "scroll_replace":
            inner.removeFromSuperview()
            inner = FixtureScrollPane(axis: "vertical", instance: instance, identifier: "fixture.scroll.inner")
            outer.addSubview(inner); positionInner()
        case "scroll_snapshot": break
        default: return
        }
        snapshot()
        FixtureOracle.shared.record(instanceID: instance, controlID: "fixture.scroll", operation: "scroll_command",
            value: command["id"] ?? "")
    }
}

private final class FixtureScrollPane: NSView {
    let axis: String
    let instance: String
    let identity = UUID().uuidString.lowercased()
    let controlID: String
    var offset: CGFloat = 0
    var frozen = false
    var ambiguous = false
    var revision = 0
    var didChange: (() -> Void)?
    private var rows: [FixtureVirtualRow] = []
    private var anchor: FixtureRevealAnchor?
    var maximumOffset: CGFloat { axis == "vertical" ? 200 * 24 - bounds.height : 960 }
    override var isFlipped: Bool { true }
    init(axis: String, instance: String, identifier: String) {
        self.axis = axis; self.instance = instance; self.controlID = identifier
        super.init(frame: .zero)
        clipsToBounds = true
        setAccessibilityIdentifier(identifier)
        if axis == "vertical" {
            for slot in 0..<12 {
                let row = FixtureVirtualRow()
                row.setAccessibilityIdentifier("fixture.scroll.slot.\(slot)")
                rows.append(row); addSubview(row)
            }
            let anchor = FixtureRevealAnchor()
            anchor.owner = self
            anchor.setAccessibilityIdentifier("fixture.scroll.reveal173")
            addSubview(anchor); self.anchor = anchor
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .scrollArea }
    override func isAccessibilityEnabled() -> Bool { true }
    override func accessibilityValue() -> Any? { stateJSON() }
    override func accessibilityChildren() -> [Any]? {
        if axis == "horizontal" { return subviews }
        return rows.filter { !$0.isHidden } + (anchor.map { [$0 as NSView] } ?? [])
    }
    func visibleKeys() -> [String] {
        rows.filter { !$0.isHidden && bounds.intersects($0.frame) }.map(\.key)
    }
    func stateJSON() -> String {
        let state: [String: Any] = ["axis": axis, "offset": Double(offset), "maximum": Double(maximumOffset),
            "container_identity": identity, "revision": revision, "visible_keys": visibleKeys(),
            "at_start": offset <= 0, "at_end": offset >= maximumOffset]
        return String(decoding: try! JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]), as: UTF8.self)
    }
    func record(_ operation: String) {
        FixtureOracle.shared.record(instanceID: instance, controlID: controlID, operation: operation, value: stateJSON())
    }
    func refreshRows() {
        guard axis == "vertical" else { needsDisplay = true; return }
        let first = Int(floor(offset / 24)) + 1
        for (slot, row) in rows.enumerated() {
            let number = first + slot
            row.key = ambiguous && slot < 2 ? "row173" : "row\(number)"
            row.frame = NSRect(x: 8, y: CGFloat(number - 1) * 24 - offset, width: 430, height: 24)
            row.isHidden = number > 200 || !bounds.intersects(row.frame)
            row.needsDisplay = true
        }
        anchor?.frame = NSRect(x: 444, y: 172 * 24 - offset, width: 28, height: 24)
        needsDisplay = true
        NSAccessibility.post(element: self, notification: .layoutChanged)
    }
    override func scrollWheel(with event: NSEvent) {
        if axis == "vertical", abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
            superview?.scrollWheel(with: event); return
        }
        let delta = axis == "vertical" ? -event.scrollingDeltaY : event.scrollingDeltaX
        if !frozen { offset = min(maximumOffset, max(0, offset + delta)) }
        revision += 1
        refreshRows(); didChange?()
        record("scroll_received")
        record("viewport")
    }
    func reveal173() {
        if !frozen { offset = min(maximumOffset, CGFloat(172 * 24)); revision += 1; refreshRows() }
        record("reveal_received"); record("viewport")
    }
    override func draw(_ dirtyRect: NSRect) {
        (axis == "horizontal" ? NSColor.windowBackgroundColor : NSColor.controlBackgroundColor).setFill()
        bounds.fill()
    }
}

private class FixtureVirtualRow: NSView {
    var key = ""
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func isAccessibilityEnabled() -> Bool { true }
    override func accessibilityValue() -> Any? { key }
    override func accessibilityLabel() -> String? { "Repeated row label" }
    override func draw(_ dirtyRect: NSRect) {
        (key as NSString).draw(at: NSPoint(x: 3, y: 4), withAttributes: [.foregroundColor: NSColor.labelColor])
    }
}

private final class FixtureRevealAnchor: FixtureVirtualRow {
    weak var owner: FixtureScrollPane?
    override func accessibilityActionNames() -> [NSAccessibility.Action] {
        if #available(macOS 26.0, *) { return [.scrollToVisibleAction] }
        return []
    }
    override func accessibilityPerformAction(_ action: NSAccessibility.Action) {
        if #available(macOS 26.0, *), action == .scrollToVisibleAction {
            if Thread.isMainThread { MainActor.assumeIsolated { owner?.reveal173() } }
            else { DispatchQueue.main.sync { MainActor.assumeIsolated { self.owner?.reveal173() } } }
        }
    }
    override func accessibilityLabel() -> String? { "Reveal row 173" }
}
