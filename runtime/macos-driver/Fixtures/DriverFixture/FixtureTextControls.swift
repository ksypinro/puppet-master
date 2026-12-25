import AppKit
import Carbon
import SwiftUI

struct FixtureTextView: NSViewRepresentable {
    @Binding var text: String
    let instanceID: String

    final class Coordinator: NSObject, NSTextViewDelegate {
        var changed: (String) -> Void
        let instanceID: String
        init(changed: @escaping (String) -> Void, instanceID: String) { self.changed = changed; self.instanceID = instanceID }
        @objc func viewportChanged(_ notification: Notification) {
            guard let clip = notification.object as? NSClipView else { return }
            let rect = clip.bounds
            FixtureOracle.shared.record(instanceID: instanceID, controlID: "fixture.text-view", operation: "viewport",
                value: "\(rect.minX):\(rect.minY):\(rect.width):\(rect.height)")
        }
        deinit { NotificationCenter.default.removeObserver(self) }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            let range = view.selectedRange()
            FixtureOracle.shared.record(instanceID: instanceID, controlID: "fixture.text-view", operation: "text_selection",
                value: "\(range.location):\(range.length)")
        }
        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            changed(view.string)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(changed: { value in text = value; FixtureOracle.shared.record(instanceID: instanceID, controlID: "fixture.text-view", operation: "model_text_changed", value: value) }, instanceID: instanceID) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let editor = FixtureEditableTextView()
        editor.oracleInstanceID = instanceID
        editor.minSize = NSSize(width: 0, height: 64)
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.setAccessibilityIdentifier("fixture.text-view")
        editor.delegate = context.coordinator
        editor.string = text
        scroll.documentView = editor
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.viewportChanged(_:)),
            name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.changed = { value in
            text = value
            FixtureOracle.shared.record(instanceID: instanceID, controlID: "fixture.text-view",
                operation: "model_text_changed", value: value)
        }
        guard let editor = scroll.documentView as? NSTextView, !editor.hasMarkedText(), editor.string != text else { return }
        editor.string = text
    }
}

/// The fixture's actual AppKit editor implements its declared semantic editing behavior.
/// Model/delegate updates are independent of driver AX readback.
private final class FixtureEditableTextView: NSTextView {
    var oracleInstanceID = ""
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: Notification.Name("fixture.ime.snapshot"), object: nil)
        if window != nil {
            NotificationCenter.default.addObserver(self, selector: #selector(imeSnapshot(_:)), name: Notification.Name("fixture.ime.snapshot"), object: nil)
        }
    }
    @objc private func imeSnapshot(_ notification: Notification) {
        guard notification.userInfo?["instance_id"] as? String == oracleInstanceID else { return }
        compositionRecord("snapshot", command: notification.userInfo?["id"] as? String ?? "")
    }
    private func compositionRecord(_ event: String, command: String = "") {
        guard ProcessInfo.processInfo.environment["MACOS_DRIVER_FIXTURE_CASE_ID"] == "A01-DEFER-ime_layout_composition" else { return }
        let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
        let raw = source.flatMap { TISGetInputSourceProperty($0, kTISPropertyInputSourceID) }
        let sourceID = raw.map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String }
        let selection = selectedRange(), marked = markedRange()
        let state: [String: Any] = ["event":event,"command_id":command,"text":string,
            "input_source":sourceID as Any? ?? NSNull(),"has_marked":hasMarkedText(),
            "selection":["location":selection.location,"length":selection.length],
            "marked":marked.location == NSNotFound ? NSNull() : ["location":marked.location,"length":marked.length] as Any,
            "focused":window?.firstResponder === self]
        if let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]), let value = String(data:data,encoding:.utf8) {
            FixtureOracle.shared.record(instanceID:oracleInstanceID,controlID:"fixture.text-view",operation:"composition",value:value)
        }
    }
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange:selectedRange,replacementRange:replacementRange)
        compositionRecord("marked")
    }
    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string,replacementRange:replacementRange)
        compositionRecord("insert")
    }
    override func unmarkText() { super.unmarkText(); compositionRecord("unmark") }
    override func doCommand(by selector: Selector) {
        super.doCommand(by:selector)
        compositionRecord(NSStringFromSelector(selector))
    }

    override func isAccessibilityEnabled() -> Bool { isEditable }
    override func accessibilityLabel() -> String? { "Fixture rich text editor" }
    override func accessibilitySubrole() -> NSAccessibility.Subrole? { NSAccessibility.Subrole(rawValue: "AXStandardTextArea") }
    override func setAccessibilityValue(_ value: Any?) {
        guard let text = value as? String else { return }
        string = text
        if !FixtureFaultController.shared.modelRejectionEnabled { didChangeText() }
    }
    override func setAccessibilitySelectedText(_ selectedText: String?) {
        guard let selectedText else { return }
        let range = selectedRange()
        guard shouldChangeText(in: range, replacementString: selectedText) else { return }
        replaceCharacters(in: range, with: selectedText)
        setSelectedRange(NSRange(location: range.location + selectedText.utf16.count, length: 0))
        if !FixtureFaultController.shared.modelRejectionEnabled { didChangeText() }
    }
}
