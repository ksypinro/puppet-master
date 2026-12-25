import Foundation

enum HostPolicy {
    // The active Codex desktop host denied computer-use access to Codex itself.
    // Keep this denial ahead of every AX, capture and input backend. Do not add
    // a CLI, AppleScript or browser fallback for this target.
    static let protectedBundleIDs: Set<String> = ["com.openai.codex"]

    static func decision(bundleID: String) -> String {
        protectedBundleIDs.contains(bundleID) ? "denied" : "unknown"
    }

    static func requirePermitted(bundleID: String) throws {
        if try decision(bundleID: bundleID) == "denied" || NativeFaultHooks.deniesFixture(bundleID: bundleID) {
            throw DriverError(code: "POLICY_DENIED", message: "The active host policy denies access to this application.")
        }
    }
}
