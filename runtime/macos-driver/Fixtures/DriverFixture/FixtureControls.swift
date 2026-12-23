import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct FixtureInputControls: View {
    let instanceID: String
    var record: (String, String, String) -> Void
    @State private var keyboardText = "Keyboard surface"
    @State private var dropHighlighted = false

    var body: some View {
        HStack(spacing: 12) {
            FixtureKeyboardField(instanceID: instanceID).frame(height: 24)
            Text("Drag fixture item")
                .accessibilityIdentifier("fixture.drag-source")
                .onDrag { NSItemProvider(object: "fixture-item" as NSString) }
            Text(dropHighlighted ? "Drop target active" : "Drop target")
                .frame(minWidth: 100, minHeight: 36)
                .background(dropHighlighted ? Color.green.opacity(0.2) : Color.gray.opacity(0.12))
                .accessibilityIdentifier("fixture.drop-target")
                .onDrop(of: [UTType.plainText], isTargeted: $dropHighlighted) { providers in
                    guard !providers.isEmpty else { return false }
                    guard providers.count == 1 else { return false }
                    providers[0].loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, error in
                        let text = (item as? String) ?? (item as? Data).flatMap { String(data: $0, encoding: .utf8) }
                        guard error == nil, text == "fixture-item" else { return }
                        DispatchQueue.main.async { record("fixture.drop-target", "drop", "accepted") }
                    }
                    return true
                }
        }
        .onAppear { record("fixture.input-controls", "instance", instanceID) }
    }
}

struct DeepFixtureBranch: View {
    let depth: Int
    let instanceID: String

    var body: some View {
        DisclosureGroup("Deep tree \(depth)") {
            if depth > 1 {
                DeepFixtureBranch(depth: depth - 1, instanceID: instanceID)
            } else {
                Button("Deep leaf") {
                    FixtureOracle.shared.record(instanceID: instanceID, controlID: "fixture.deep.leaf",
                        operation: "deep_leaf", value: "activated")
                }.accessibilityIdentifier("fixture.deep.leaf")
            }
        }
        .accessibilityIdentifier("fixture.deep.\(depth)")
    }
}

struct FixtureKeyboardField: NSViewRepresentable {
    let instanceID: String
    final class Coordinator: NSObject, NSTextFieldDelegate {
        let instanceID: String
        init(_ instanceID: String) { self.instanceID = instanceID }
        @objc func submit(_ sender: NSTextField) {
            FixtureOracle.shared.record(instanceID: instanceID, controlID: "fixture.keyboard-input",
                operation: "keyboard_submit", value: sender.stringValue)
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(instanceID) }
    func makeNSView(context: Context) -> NSTextField {
        let field = FixtureKeyboardTextField(string: "Keyboard surface")
        field.setAccessibilityIdentifier("fixture.keyboard-input")
        field.target = context.coordinator
        field.action = #selector(Coordinator.submit(_:))
        field.delegate = context.coordinator
        return field
    }
    func updateNSView(_ field: NSTextField, context: Context) {}
}

private final class FixtureKeyboardTextField: NSTextField {
    override func accessibilitySubrole() -> NSAccessibility.Subrole? {
        NSAccessibility.Subrole(rawValue: "AXStandardTextField")
    }
}
