import AppKit
import Darwin
import Foundation
import SwiftUI

@main
struct DriverFixture: App {
    var body: some Scene {
        WindowGroup("macOS Driver Fixture", id: "main") {
            if ProcessInfo.processInfo.environment["MACOS_DRIVER_FIXTURE_CASE_ID"] == "A01-REAL-display_input_geometry_hardware" {
                FixtureCalibrationView()
            } else if ProcessInfo.processInfo.environment["MACOS_DRIVER_FIXTURE_CASE_ID"] == "A01-OP-scroll_reveal" {
                FixtureScrollView()
            } else if ProcessInfo.processInfo.environment["MACOS_DRIVER_FIXTURE_CASE_ID"] == "A01-OP-menu_modal" {
                FixtureMenuView()
            } else if ProcessInfo.processInfo.environment["MACOS_DRIVER_FIXTURE_CASE_ID"] == "A01-OP-standard_drag" {
                FixtureDragView()
            } else {
                FixtureView().frame(minWidth: 620, minHeight: 620)
            }
        }
        .windowResizability(.contentSize)
        WindowGroup("Secondary Fixture", id: "secondary") {
            FixtureView().frame(minWidth: 620, minHeight: 620)
        }
        .windowResizability(.contentSize)
    }
}

struct FixtureView: View {
    @Environment(\.openWindow) private var openWindow
    @State private var controlGeneration = UUID()
    @State private var noOp = false
    @State private var acceptedDrafts: [(id: String, text: String)] = []
    @State private var draft = "Fixture draft"
    @State private var plainAppKitText = "Plain AppKit field"
    @State private var richText = "Start 😀 and e\u{301} end"
    @State private var normalizationText = "normalize me "
    @State private var status = "Ready"
    @State private var counter = 0
    @State private var enabled = false
    @State private var slider = 25.0
    @State private var selectedRow = "Row 1"
    @State private var showModal = false
    @State private var geometryExpanded = false
    @State private var instanceID = UUID().uuidString.lowercased()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("macOS Driver Test Fixture").font(.title2).accessibilityIdentifier("fixture.instance.\(instanceID)")
            Text("Status: \(status)").accessibilityIdentifier("fixture.status")
            Text("Counter: \(counter)").accessibilityIdentifier("fixture.counter")
            Text("Read only fixture content").accessibilityIdentifier("fixture.read-only")
            TextField("Disabled fixture field", text: .constant("disabled"))
                .disabled(true).accessibilityIdentifier("fixture.disabled-field")
            HStack {
                Button("Apply") {
                    guard barrier("before_apply_commit"), !noOp else { return }
                    counter += 1
                    status = "Applied \(counter)"
                    record("apply", value: String(counter))
                    _ = barrier("after_apply_commit")
                }.accessibilityIdentifier("fixture.apply")
                    .onAppear {
                        FixtureOracle.shared.record(instanceID: instanceID, controlID: "fixture.apply",
                            operation: "control_ready", value: controlGeneration.uuidString)
                    }.id(controlGeneration)
                Button("Duplicate") { record("duplicate_a", value: "first") }
                Button("Duplicate") { record("duplicate_b", value: "second") }
            }
            HStack {
                Button("Open second window") { openWindow(id: "secondary") }.accessibilityIdentifier("fixture.open-window")
                Button("Show modal") { showModal = true }.accessibilityIdentifier("fixture.modal")
                Button("Delayed action") {
                    status = "Waiting"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        guard barrier("before_delayed_commit") else { return }
                        counter += 1
                        status = "Delayed \(counter)"
                        record("delayed", value: String(counter))
                        _ = barrier("after_delayed_commit")
                    }
                }.accessibilityIdentifier("fixture.delayed")
                Button("Change geometry") { geometryExpanded.toggle() }.accessibilityIdentifier("fixture.geometry")
                Button("Reset fixture state") {
                    counter = 0; status = "Ready"; enabled = false; slider = 25; selectedRow = "Row 1"
                    acceptedDrafts.removeAll(); draft = "Fixture draft"; plainAppKitText = "Plain AppKit field"
                    richText = "Start 😀 and e\u{301} end"; normalizationText = "normalize me "; noOp = false
                    record("case_reset", value: "fixture_state_only")
                }.accessibilityIdentifier("fixture.reset")
            }
            HStack {
                ForEach(1...8, id: \.self) { index in
                    Button("Wide \(index)") { record("wide_\(index)", value: String(index)) }
                        .accessibilityIdentifier("fixture.wide.\(index)")
                }
            }
            FixturePointerPad(instanceID: instanceID).frame(height: 44)
            FixtureInputControls(instanceID: instanceID) { control, operation, value in
                FixtureOracle.shared.record(instanceID: instanceID, controlID: control, operation: operation, value: value)
            }
            Toggle("Enabled", isOn: $enabled)
                .accessibilityIdentifier("fixture.enabled")
                .onChange(of: enabled) { _, value in record("toggle", value: String(value)) }
            FixtureNumericSlider(value: $slider).frame(height: 20)
                .onChange(of: slider) { _, value in record("slider", value: String(value)) }
            Text("Fixture inbox").accessibilityIdentifier("fixture.destination")
            AccessibleDraftField(text: $draft, identifier: "fixture.draft", instanceID: instanceID).frame(height: 24)
                .onChange(of: draft) { _, value in record("draft_changed", value: value) }
            AccessibleDraftField(text: $plainAppKitText, identifier: "fixture.plain-appkit-field", instanceID: instanceID).frame(height: 24)
                .onChange(of: plainAppKitText) { _, value in record("plain_text_changed", value: value) }
            FixtureTextView(text: $richText, instanceID: instanceID).frame(height: 80)
            TextField("Normalize on submit", text: $normalizationText)
                .accessibilityIdentifier("fixture.normalize-field")
                .onSubmit {
                    normalizationText = normalizationText.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                    record("normalization", value: normalizationText)
                }
            SecureField("Secure fixture value", text: .constant("do-not-observe"))
                .accessibilityIdentifier("fixture.secure")
            Button("Submit fixture draft") {
                guard barrier("before_submit_commit") else { return }
                let receipt = UUID().uuidString.lowercased()
                acceptedDrafts.append((receipt, draft))
                status = "Submitted"
                record("acceptance", value: receipt)
                record("submit", value: draft)
                _ = barrier("after_submit_commit")
            }.accessibilityIdentifier("fixture.submit")
            ForEach(acceptedDrafts, id: \.id) { receipt in
                Text("Fixture inbox|\(receipt.text)").accessibilityIdentifier("fixture.receipt.\(receipt.id)")
            }
            Picker("Virtualized target", selection: $selectedRow) {
                ForEach(1...200, id: \.self) { index in Text("Row \(index)").tag("Row \(index)") }
            }.accessibilityIdentifier("fixture.rows")
                .onChange(of: selectedRow) { _, value in record("selection", value: value) }
            DeepFixtureBranch(depth: 8, instanceID: instanceID)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(1...40, id: \.self) { index in
                        Text("Scroll target \(index)")
                            .frame(maxWidth: geometryExpanded ? 520 : 320, alignment: .leading)
                            .padding(.vertical, 4)
                            .accessibilityIdentifier("fixture.scroll.\(index)")
                    }
                }
            }
            .frame(height: 120)
            .accessibilityIdentifier("fixture.scroll-area")
            Text("Oracle output is private test evidence controlled by MACOS_DRIVER_FIXTURE_ORACLE_PATH.")
                .font(.footnote)
        }
        .onReceive(Timer.publish(every: 0.025, on: .main, in: .common).autoconnect()) { _ in
            guard let command = FixtureFaultController.shared.nextCommand(instanceID: instanceID) else { return }
            switch command["kind"] {
            case "replace_control":
                controlGeneration = UUID()
                FixtureOracle.shared.record(instanceID: instanceID, controlID: "fixture.apply", operation: "control_replaced", value: controlGeneration.uuidString)
            case "replace_window":
                let previous = NSApp.keyWindow; openWindow(id: "main"); previous?.close()
            case "focus_other": NSApp.keyWindow?.makeFirstResponder(nil)
            case "edit_draft": draft = "Harness edited draft"
            case "move_geometry": NSApp.keyWindow?.setFrameOrigin(NSPoint(x: 70, y: 70))
            case "noop": noOp = true
            case "resource_idle", "resource_cpu_one", "resource_cpu_two", "resource_memory":
                FixtureResourceWorkload.shared.start(String((command["kind"] ?? "").dropFirst(9)), instance: instanceID, command: command["id"] ?? "")
            case "ime_snapshot": NotificationCenter.default.post(name: Notification.Name("fixture.ime.snapshot"), object: nil, userInfo: command)
            case "snapshot_clipboard": FixtureClipboardOracle.record(instanceID: instanceID, commandID: command["id"] ?? "")
            default: break
            }
            record("interference", value: command["kind"] ?? "unknown")
        }
        .padding(24)
        .background(FixtureWindowIdentity(instanceID: instanceID).frame(width: 0, height: 0))
        .sheet(isPresented: $showModal) {
            VStack(spacing: 16) {
                Text("Fixture modal").accessibilityIdentifier("fixture.modal.title")
                Button("Commit modal action") {
                    record("modal", value: "committed")
                    showModal = false
                }.accessibilityIdentifier("fixture.modal.commit")
                Button("Cancel") { showModal = false }
            }
            .padding(32)
            .frame(minWidth: 320, minHeight: 180)
        }
    }

    private func record(_ operation: String, value: String) {
        FixtureOracle.shared.record(instanceID: instanceID, controlID: "fixture.\(operation)",
            operation: operation, value: value)
    }

    private func barrier(_ point: String) -> Bool {
        let reached = FixtureFaultController.shared.pause(at: point)
        if !reached { record("barrier_timeout", value: point) }
        return reached
    }
}

// Keep the native model and accessibility value in sync for both semantic edits
// and keyboard editing. SwiftUI TextField may expose an AX value without
// propagating AXSetValue to its Binding until editing is committed.
private final class DraftTextField: NSTextField {
    var valueChanged: ((String) -> Void)?
    var fixtureInstanceID = ""
    var fixtureControlID = ""
    override func accessibilitySubrole() -> NSAccessibility.Subrole? { NSAccessibility.Subrole(rawValue: "AXStandardTextField") }
    override func setAccessibilityValue(_ value: Any?) {
        super.setAccessibilityValue(value)
        if FixtureFaultController.shared.modelRejectionEnabled {
            FixtureOracle.shared.record(instanceID: fixtureInstanceID, controlID: fixtureControlID, operation: "model_rejected", value: "AX value is not application acceptance")
            return
        }
        if let text = value as? String {
            stringValue = text
            valueChanged?(text)
        }
    }
}

private struct AccessibleDraftField: NSViewRepresentable {
    @Binding var text: String
    var identifier: String = "fixture.draft"
    let instanceID: String
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var changed: (String) -> Void
        let instanceID: String
        let identifier: String
        init(changed: @escaping (String) -> Void, instanceID: String, identifier: String) {
            self.changed = changed; self.instanceID = instanceID; self.identifier = identifier
        }
        func controlTextDidBeginEditing(_ notification: Notification) {
            FixtureOracle.shared.record(instanceID: instanceID, controlID: identifier, operation: "focus", value: "focused")
        }
        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { changed(field.stringValue) }
        }
    }
    func makeCoordinator() -> Coordinator {
        Coordinator(changed: { text = $0 }, instanceID: instanceID, identifier: identifier)
    }
    func makeNSView(context: Context) -> DraftTextField {
        let field = DraftTextField()
        field.fixtureInstanceID = instanceID; field.fixtureControlID = identifier
        field.placeholderString = "Draft"
        field.setAccessibilityIdentifier(identifier)
        field.delegate = context.coordinator
        field.valueChanged = context.coordinator.changed
        return field
    }
    func updateNSView(_ field: DraftTextField, context: Context) {
        context.coordinator.changed = { text = $0 }
        field.valueChanged = context.coordinator.changed
        if field.stringValue != text { field.stringValue = text }
    }
}
