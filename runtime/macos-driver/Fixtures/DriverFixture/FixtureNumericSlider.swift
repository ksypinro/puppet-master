import AppKit
import SwiftUI

struct FixtureNumericSlider: NSViewRepresentable {
    @Binding var value: Double
    final class Coordinator: NSObject {
        var changed: (Double) -> Void
        init(changed: @escaping (Double) -> Void) { self.changed = changed }
        @objc func update(_ sender: NSSlider) { changed(sender.doubleValue) }
    }
    func makeCoordinator() -> Coordinator { Coordinator { value = $0 } }
    func makeNSView(context: Context) -> NSSlider {
        let slider = AccessibleNumericSlider(value: value, minValue: 0, maxValue: 100,
            target: context.coordinator, action: #selector(Coordinator.update(_:)))
        slider.setAccessibilityIdentifier("fixture.slider")
        return slider
    }
    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.changed = { value = $0 }
        slider.doubleValue = value
    }
}

private final class AccessibleNumericSlider: NSSlider {
    override func setAccessibilityValue(_ value: Any?) {
        guard let number = value as? NSNumber, number.doubleValue.isFinite,
              number.doubleValue >= minValue, number.doubleValue <= maxValue else { return }
        doubleValue = number.doubleValue
        sendAction(action, to: target)
    }
}
