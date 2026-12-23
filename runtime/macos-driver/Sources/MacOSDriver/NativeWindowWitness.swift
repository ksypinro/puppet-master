import Foundation

/// Worker-local window continuity witnesses survive snapshot/ref expiry, but grant no
/// action authority. Equality is checked against a retained AX object, never a title,
/// geometry or process-only match. Unknown comparisons invalidate continuity.
final class NativeWindowWitnessRegistry {
    private struct Entry { let handle: AXHandle; let process: String; let token: String; let expires: UInt64 }
    private var entries: [Entry] = []
    func witness(window: AXHandle, process: String, now: UInt64,
                 equal: (AXHandle, AXHandle) -> Bool?) -> String {
        entries.removeAll { $0.expires <= now || $0.process != process }
        var match: String?
        entries.removeAll { entry in
            guard let same = equal(entry.handle, window) else { return true }
            if same { match = entry.token }
            return false
        }
        if let match { return match }
        if entries.count >= 64 { entries.removeFirst() }
        let token = UUID().uuidString.lowercased()
        entries.append(.init(handle: window, process: process, token: token, expires: now &+ 300_000_000_000))
        return token
    }
    func destroyed(_ window: AXHandle, equal: (AXHandle, AXHandle) -> Bool?) {
        entries.removeAll { equal($0.handle, window) != false }
    }
    func invalidateAll() { entries.removeAll() }
}
