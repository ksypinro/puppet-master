import AppKit
import CryptoKit
import Foundation

enum NativeClipboardError: Error, Equatable {
    case unsupportedRepresentation, oversized, captureFailed, writeFailed, ownershipChanged, restoreFailed
}

struct NativeClipboardJournalMetadata: Codable, Sendable, Equatable {
    let ownershipID: String
    let originalChangeCount: Int
    let ownedChangeCount: Int?
    let originalRepresentationTypes: [String]
    let writtenRepresentationTypes: [String]
    let payloadIntentID: String
    enum CodingKeys: String, CodingKey {
        case ownershipID = "ownership_id", originalChangeCount = "original_change_count"
        case ownedChangeCount = "owned_change_count"
        case originalRepresentationTypes = "original_representation_types"
        case writtenRepresentationTypes = "written_representation_types"
        case payloadIntentID = "payload_intent_id"
    }
}

/// In-memory-only bounded copy of a supported pasteboard state. Never Codable and never
/// written to the journal or held-input recovery file.
struct NativeClipboardSnapshot {
    fileprivate let changeCount: Int
    fileprivate let items: [[String: Data]]
}

struct NativeClipboardLease {
    let snapshot: NativeClipboardSnapshot
    let metadata: NativeClipboardJournalMetadata
    fileprivate let payloadDigest: String
}

protocol NativePasteboardAccess: AnyObject {
    var changeCount: Int { get }
    var pasteboardItems: [NSPasteboardItem]? { get }
    func clearContents() -> Int
    func setString(_ string: String, forType: NSPasteboard.PasteboardType) -> Bool
    func writeObjects(_ objects: [NSPasteboardWriting]) -> Bool
}
extension NSPasteboard: NativePasteboardAccess {}

final class NativeClipboard {
    private let pasteboard: NativePasteboardAccess
    private let maximumBytes: Int
    private let lock = NSLock()

    init(pasteboard: NativePasteboardAccess = NSPasteboard.general, maximumBytes: Int = 1_048_576) {
        self.pasteboard = pasteboard; self.maximumBytes = max(0, min(maximumBytes, 1_048_576))
    }

    func stillOwns(_ lease: NativeClipboardLease) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return lease.metadata.ownedChangeCount == pasteboard.changeCount
    }

    func capture() throws -> NativeClipboardSnapshot {
        lock.lock(); defer { lock.unlock() }
        let startingCount = pasteboard.changeCount
        let supported = Set([NSPasteboard.PasteboardType.string, .rtf, .html, .tiff, .png, .pdf])
        guard let sourceItems = pasteboard.pasteboardItems else { throw NativeClipboardError.captureFailed }
        guard sourceItems.count <= 64 else { throw NativeClipboardError.oversized }
        var total = 0
        var captured: [[String: Data]] = []
        for item in sourceItems {
            let types = Set(item.types)
            guard !types.isEmpty, item.types.count <= 32, types.isSubset(of: supported) else { throw NativeClipboardError.unsupportedRepresentation }
            var values: [String: Data] = [:]
            for type in item.types {
                guard let data = item.data(forType: type) else { throw NativeClipboardError.captureFailed }
                let (next, overflow) = total.addingReportingOverflow(data.count)
                guard !overflow, next <= maximumBytes else { throw NativeClipboardError.oversized }
                total = next
                values[type.rawValue] = data
            }
            captured.append(values)
        }
        guard pasteboard.changeCount == startingCount else { throw NativeClipboardError.ownershipChanged }
        return NativeClipboardSnapshot(changeCount: startingCount, items: captured)
    }

    func installText(_ text: String, from snapshot: NativeClipboardSnapshot) throws -> NativeClipboardLease {
        let prepared = try prepare(text, snapshot: snapshot)
        return try installText(text, using: prepared)
    }

    func installText(_ text: String, snapshot: NativeClipboardSnapshot,
                     actionID: String, journal: Journal) throws -> NativeClipboardLease {
        let prepared = try prepare(text, snapshot: snapshot)
        try journal.recordNativeClipboardOwnership(actionID: actionID, metadata: prepared.metadata, stage: "prepared")
        do {
            let installed = try installText(text, using: prepared)
            try journal.recordNativeClipboardOwnership(actionID: actionID, metadata: installed.metadata, stage: "written")
            return installed
        } catch {
            // The prepared row survives a journal/pasteboard crash window without storing
            // clipboard contents. It remains an unresolved ownership fence for recovery.
            try? journal.recordNativeClipboardOwnership(actionID: actionID, metadata: prepared.metadata, stage: "unresolved")
            throw error
        }
    }

    func prepare(_ text: String, snapshot: NativeClipboardSnapshot) throws -> NativeClipboardLease {
        guard text.utf8.count <= maximumBytes else { throw NativeClipboardError.oversized }
        let originals = Array(Set(snapshot.items.flatMap { $0.keys })).sorted()
        let payloadDigest = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        let metadata = NativeClipboardJournalMetadata(ownershipID: UUID().uuidString.lowercased(),
            originalChangeCount: snapshot.changeCount, ownedChangeCount: nil,
            originalRepresentationTypes: originals,
            writtenRepresentationTypes: [NSPasteboard.PasteboardType.string.rawValue], payloadIntentID: UUID().uuidString.lowercased())
        return NativeClipboardLease(snapshot: snapshot, metadata: metadata, payloadDigest: payloadDigest)
    }

    func installText(_ text: String, using lease: NativeClipboardLease) throws -> NativeClipboardLease {
        lock.lock(); defer { lock.unlock() }
        guard pasteboard.changeCount == lease.snapshot.changeCount,
              lease.metadata.ownedChangeCount == nil else { throw NativeClipboardError.ownershipChanged }
        guard text.utf8.count <= maximumBytes else { throw NativeClipboardError.oversized }
        let digest = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        guard digest == lease.payloadDigest else { throw NativeClipboardError.ownershipChanged }
        let cleared = pasteboard.clearContents()
        guard pasteboard.changeCount == cleared else { throw NativeClipboardError.ownershipChanged }
        guard pasteboard.setString(text, forType: .string) else {
            throw NativeClipboardError.writeFailed
        }
        let ownedCount = pasteboard.changeCount
        guard ownedCount != lease.snapshot.changeCount else { throw NativeClipboardError.writeFailed }
        let metadata = NativeClipboardJournalMetadata(ownershipID: lease.metadata.ownershipID,
            originalChangeCount: lease.metadata.originalChangeCount, ownedChangeCount: ownedCount,
            originalRepresentationTypes: lease.metadata.originalRepresentationTypes,
            writtenRepresentationTypes: lease.metadata.writtenRepresentationTypes,
            payloadIntentID: lease.metadata.payloadIntentID)
        return NativeClipboardLease(snapshot: lease.snapshot, metadata: metadata, payloadDigest: lease.payloadDigest)
    }

    /// Restores only while the exact generation written by this lease remains current.
    /// NSPasteboard changeCount is not an atomic compare-and-swap; this reports a race rather
    /// than claiming restoration if another owner writes around this check.
    func restore(_ lease: NativeClipboardLease) throws {
        lock.lock(); defer { lock.unlock() }
        guard let ownedCount = lease.metadata.ownedChangeCount,
              pasteboard.changeCount == ownedCount else { throw NativeClipboardError.ownershipChanged }
        let items = lease.snapshot.items.map { representations -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (rawType, data) in representations {
                item.setData(data, forType: NSPasteboard.PasteboardType(rawValue: rawType))
            }
            return item
        }
        guard pasteboard.changeCount == ownedCount else { throw NativeClipboardError.ownershipChanged }
        let cleared = pasteboard.clearContents()
        guard pasteboard.changeCount == cleared else { throw NativeClipboardError.ownershipChanged }
        if !items.isEmpty {
            guard pasteboard.writeObjects(items) else { throw NativeClipboardError.restoreFailed }
        }
        guard pasteboard.changeCount != ownedCount else { throw NativeClipboardError.restoreFailed }
    }

    func restore(_ lease: NativeClipboardLease, actionID: String, journal: Journal) throws {
        do {
            try restore(lease)
            try journal.recordNativeClipboardOwnership(actionID: actionID, metadata: lease.metadata, stage: "restored")
        } catch NativeClipboardError.ownershipChanged {
            try journal.recordNativeClipboardOwnership(actionID: actionID, metadata: lease.metadata, stage: "ownership_changed")
            throw NativeClipboardError.ownershipChanged
        } catch {
            try? journal.recordNativeClipboardOwnership(actionID: actionID, metadata: lease.metadata, stage: "restore_failed")
            throw error
        }
    }
}
