import CoreGraphics
import Foundation

// Independent read-only sampler for explicitly authorized live fixture campaigns.
// No event posting, global event tap, journal access or Accessibility prompt.
let keys = Dictionary(uniqueKeysWithValues: [54,55,56,60,58,61,59,62,90].map { key in
    (String(key), ["combined": CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(key)),
                   "hid": CGEventSource.keyState(.hidSystemState, key: CGKeyCode(key))])
})
let record: [String: Any] = ["schema": "macos.driver.fixture_input_sample", "schema_version": 1,
    "monotonic_ns": DispatchTime.now().uptimeNanoseconds,
    "combined_left_down": CGEventSource.buttonState(.combinedSessionState, button: .left),
    "hid_left_down": CGEventSource.buttonState(.hidSystemState, button: .left),
    "combined_right_down": CGEventSource.buttonState(.combinedSessionState, button: .right),
    "hid_right_down": CGEventSource.buttonState(.hidSystemState, button: .right), "keys": keys]
let bytes = try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys])
FileHandle.standardOutput.write(bytes + Data([10]))
