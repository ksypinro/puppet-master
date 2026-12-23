import AppKit
import CryptoKit
import Foundation

/// Harness-only read-only snapshot. No clipboard payload or source text is written to
/// the oracle; unsupported/provider/racing snapshots remain explicitly inconclusive.
@MainActor
enum FixtureClipboardOracle {
    static func record(instanceID: String, commandID: String) {
        let board = NSPasteboard.general
        let before = board.changeCount
        let supported = Set(["public.utf8-plain-text", "public.rtf", "public.html", "public.tiff", "public.png", "com.adobe.pdf"])
        var inventory: [[String:Any]] = []
        var complete = true
        var total = 0
        if let items = board.pasteboardItems {
            if items.count > 32 { complete = false }
            for item in items.prefix(32) {
                var hashes: [String:String] = [:]
                let types = item.types.map(\.rawValue).sorted()
                if types.isEmpty { complete = false }
                for type in types {
                    guard supported.contains(type) else { complete = false; continue }
                    guard let data = item.data(forType: .init(type)), data.count <= 2_097_152,
                          total <= 2_097_152 - data.count else { complete = false; continue }
                    total += data.count
                    hashes[type] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                }
                inventory.append(["types": types, "hashes": hashes])
            }
        } else { complete = false }
        let after = board.changeCount
        let value: [String:Any] = ["command_id":commandID,"complete":complete && before == after,
            "change_count_before":before,"change_count_after":after,"items":inventory]
        guard let bytes = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
              let text = String(data: bytes, encoding: .utf8) else { return }
        FixtureOracle.shared.record(instanceID: instanceID, controlID: "fixture.clipboard",
            operation: "clipboard_snapshot", value: text)
    }
}
