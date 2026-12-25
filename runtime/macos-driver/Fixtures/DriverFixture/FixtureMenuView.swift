import AppKit
import SwiftUI

/// Owned AppKit popup menus and sheets. Commands only configure a callback fault
/// or replace the owned window; all menu selections and sheet actions use AX/input.
struct FixtureMenuView: View {
    @State private var instance = UUID().uuidString.lowercased()
    var body: some View {
        VStack {
            Text("Menu and modal fixture").accessibilityIdentifier("fixture.instance." + instance)
            MenuSurface(instance: instance).frame(width: 580, height: 260)
        }.padding(20).background(FixtureWindowIdentity(instanceID: instance).frame(width: 0, height: 0))
    }
}
private struct MenuSurface: NSViewRepresentable {
    let instance: String
    func makeNSView(context: Context) -> MenuFixtureRoot { MenuFixtureRoot(instance: instance) }
    func updateNSView(_ view: MenuFixtureRoot, context: Context) {}
}

private final class FixtureContextPopup: NSPopUpButton {
    // A separately chosen right-button route opens this owned context menu.
    override func rightMouseDown(with event: NSEvent) { performClick(nil) }
}

private final class MenuFixtureRoot: NSView {
    let instance: String
    let windowIdentity = UUID().uuidString.lowercased()
    let stateField = NSTextField(labelWithString: "")
    var mode = "normal"
    var sheet: FixtureModalPanel?
    var sheetID = ""
    var callbackState = "idle"
    var lastCommand = ""
    var count = 0
    var timer: Timer?
    var replacement: NSWindow?
    init(instance: String) {
        self.instance = instance
        super.init(frame: .zero)
        stateField.frame = NSRect(x: 10, y: 10, width: 560, height: 70)
        stateField.setAccessibilityIdentifier("fixture.menu.state")
        addSubview(stateField)
        for (index, scope) in ["left", "right", "context"].enumerated() {
            let popup = FixtureContextPopup(frame: NSRect(x: 10 + index * 180, y: 170, width: 170, height: 32), pullsDown: true)
            popup.setAccessibilityIdentifier("fixture.menu." + scope)
            let menu = NSMenu(title: scope); menu.autoenablesItems = false
            menu.addItem(NSMenuItem(title: scope, action: nil, keyEquivalent: ""))
            let parent = item("Nested", id: scope + ".nested", chain: scope, command: "open_nested")
            let submenu = NSMenu(title: "Nested"); submenu.autoenablesItems = false
            submenu.addItem(item("Run", id: scope + ".run", chain: scope + "/nested", command: scope + ".run"))
            parent.submenu = submenu; menu.addItem(parent)
            menu.addItem(item("Duplicate", id: scope + ".duplicate", chain: scope, command: scope + ".duplicate"))
            let disabled = item("Disabled", id: scope + ".disabled", chain: scope, command: "forbidden")
            disabled.isEnabled = false; menu.addItem(disabled)
            menu.addItem(item("Open owned sheet", id: scope + ".sheet", chain: scope, command: "open_sheet"))
            popup.menu = menu; addSubview(popup)
        }
        publish()
        record("instance", instance)
    }
    required init?(coder: NSCoder) { fatalError("unavailable") }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate(); timer = nil
        guard window != nil else { return }
        let timer = Timer(timeInterval: 0.025, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.consumeCommand() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common) // Commands remain available during native menu tracking.
    }
    func item(_ title: String, id: String, chain: String, command: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(selected(_:)), keyEquivalent: "")
        item.target = self; item.representedObject = command
        item.setAccessibilityIdentifier("fixture.menu." + id)
        item.setAccessibilityHelp(json(["owner": instance, "chain": chain, "command": command]))
        return item
    }
    @objc func selected(_ sender: NSMenuItem) {
        guard sender.isEnabled, let command = sender.representedObject as? String else { return }
        count += 1; lastCommand = command
        record("menu_commit", command); publish()
        if command == "open_sheet" { openSheet() }
    }
    func openSheet() {
        guard sheet == nil, let owner = window else { return }
        sheetID = UUID().uuidString.lowercased(); callbackState = "visible"
        let panel = FixtureModalPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 150),
            styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "Owned menu sheet " + sheetID
        panel.setAccessibilityIdentifier("fixture.menu.sheet")
        panel.setAccessibilityHelp(json(["owner": instance, "sheet": sheetID]))
        let label = NSTextField(labelWithString: "Owned sheet: explicit accept or dismiss")
        label.frame = NSRect(x: 15, y: 50, width: 330, height: 40); panel.contentView?.addSubview(label)
        panel.callback = { [weak self, weak panel] action in
            guard let self, let panel, self.sheet === panel else { return }
            self.record("modal_received", self.json(["sheet": self.sheetID, "action": action]))
            guard self.callbackState == "visible" else { return }
            self.callbackState = "pending"
            self.publish()
            if self.mode == "unknown" { return } // Deliberately withhold app completion, not an AX receipt.
            let identity = self.sheetID
            DispatchQueue.main.asyncAfter(deadline: .now() + (self.mode == "delayed" ? 0.5 : 0.05)) { [weak self, weak panel] in
                guard let self, let panel, self.sheet === panel, self.sheetID == identity else { return }
                owner.endSheet(panel); panel.orderOut(nil); self.sheet = nil
                self.callbackState = "dismissed"
                self.record("modal_commit", self.json(["sheet": identity, "action": action])); self.publish()
            }
        }
        sheet = panel
        FixtureInputEventMonitor.shared.register(panel, instance: instance)
        owner.beginSheet(panel); publish(); record("sheet_open", sheetID)
    }
    func publish() {
        stateField.stringValue = json(["owner": instance, "sheet": sheetID, "state": callbackState,
            "command": lastCommand, "count": count, "window_generation": windowIdentity])
    }
    func consumeCommand() {
        guard let command = FixtureFaultController.shared.nextCommand(instanceID: instance), let kind = command["kind"] else { return }
        switch kind {
        case "menu_normal": mode = "normal"
        case "menu_delayed": mode = "delayed"
        case "menu_unknown": mode = "unknown"
        case "menu_replace_window":
            guard sheet == nil, let old = window else { return }
            let fresh = NSWindow(contentRect: old.frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            fresh.title = old.title; fresh.isReleasedWhenClosed = false
            let root = MenuFixtureRoot(instance: instance)
            fresh.contentView = root; replacement = fresh
            // Retain the replacement independently of this disappearing root.
            FixtureMenuWindows.shared.windows.append(fresh)
            FixtureInputEventMonitor.shared.register(fresh, instance: instance)
            fresh.makeKeyAndOrderFront(nil); old.orderOut(nil); old.close()
            record("window_replaced", json(["old": windowIdentity, "new": root.windowIdentity]))
        default: return
        }
        record("menu_command", command["id"] ?? "")
    }
    func json(_ value: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
    }
    func record(_ operation: String, _ value: String) {
        FixtureOracle.shared.record(instanceID: instance, controlID: "fixture.menu", operation: operation, value: value)
    }
}
@MainActor private final class FixtureMenuWindows {
    static let shared = FixtureMenuWindows()
    var windows: [NSWindow] = []
}
private final class FixtureModalPanel: NSPanel {
    var callback: ((String) -> Void)?
    override func accessibilityRole() -> NSAccessibility.Role? { .sheet }
    override func isAccessibilityEnabled() -> Bool { true }
    override func accessibilityActionNames() -> [NSAccessibility.Action] { [.confirm, .cancel] }
    override func accessibilityPerformAction(_ action: NSAccessibility.Action) {
        let name: String
        if action == .confirm { name = "accept" } else if action == .cancel { name = "dismiss" } else { return }
        if Thread.isMainThread { MainActor.assumeIsolated { callback?(name) } }
        else { DispatchQueue.main.sync { MainActor.assumeIsolated { self.callback?(name) } } }
    }
}
