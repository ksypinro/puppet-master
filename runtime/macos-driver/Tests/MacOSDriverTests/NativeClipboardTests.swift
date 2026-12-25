import AppKit
import Foundation
import XCTest
@testable import MacOSDriver

private final class FakePasteboard: NativePasteboardAccess {
    var changeCount = 1
    var pasteboardItems: [NSPasteboardItem]?
    var failWrite = false
    var afterClear: (() -> Void)?
    init(_ values: [String: Data] = [NSPasteboard.PasteboardType.string.rawValue: Data("original".utf8)]) {
        let item = NSPasteboardItem()
        for (type, data) in values { item.setData(data, forType: .init(type)) }
        pasteboardItems = [item]
    }
    func clearContents() -> Int {
        changeCount += 1; pasteboardItems = []
        let count = changeCount; afterClear?(); return count
    }
    func setString(_ string: String, forType type: NSPasteboard.PasteboardType) -> Bool {
        if failWrite { return false }
        let item = NSPasteboardItem(); item.setString(string, forType: type)
        pasteboardItems = [item]; changeCount += 1; return true
    }
    func writeObjects(_ objects: [NSPasteboardWriting]) -> Bool {
        if failWrite { return false }
        pasteboardItems = objects.compactMap { $0 as? NSPasteboardItem }; changeCount += 1; return true
    }
    var text: String? { pasteboardItems?.first?.string(forType: .string) }
}

final class NativeClipboardTests: XCTestCase {
    private func action() throws -> (Journal, NativeDispatchPermit) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let journal = try Journal(directory: root.appendingPathComponent("journal"), recoveryIndex: NativeRecoveryIndex(directory: root.appendingPathComponent("session")))
        let deadline = DispatchTime.now().uptimeNanoseconds + 5_000_000_000
        let fingerprint = try journal.beginNativeAction(actionID: "a", idempotencyKey: "key", canonicalRequest: Data("secret-request".utf8), leaseEpoch: "lease", workerEpoch: 1, deadlineNanoseconds: deadline)
        return (journal, .init(permitID: "permit", actionID: "a", requestFingerprint: fingerprint, leaseEpoch: "lease", workerEpoch: 1, deadlineNanoseconds: deadline))
    }
    func testPlainRichRepresentationsRestoreExactlyWithoutGeneralPasteboard() throws {
        let board = FakePasteboard([NSPasteboard.PasteboardType.string.rawValue: Data("original".utf8), NSPasteboard.PasteboardType.rtf.rawValue: Data("{rtf}".utf8)])
        let clipboard = NativeClipboard(pasteboard: board)
        let snapshot = try clipboard.capture(), lease = try clipboard.installText("synthetic", from: snapshot)
        XCTAssertEqual(board.text, "synthetic")
        try clipboard.restore(lease)
        XCTAssertEqual(board.text, "original")
        XCTAssertEqual(board.pasteboardItems?.first?.data(forType: .rtf), Data("{rtf}".utf8))
    }
    func testUnsupportedOversizedAndUnreadableRepresentationRefuseBeforeWrite() throws {
        let unsupported = FakePasteboard(["private.lazy": Data()])
        XCTAssertThrowsError(try NativeClipboard(pasteboard: unsupported).capture())
        XCTAssertEqual(unsupported.changeCount, 1)
        XCTAssertThrowsError(try NativeClipboard(pasteboard: FakePasteboard(), maximumBytes: 2).capture())
        let unreadable = FakePasteboard(); unreadable.pasteboardItems = [UnreadablePasteboardItem()]
        XCTAssertThrowsError(try NativeClipboard(pasteboard: unreadable).capture())
        unreadable.pasteboardItems = nil
        XCTAssertThrowsError(try NativeClipboard(pasteboard: unreadable).capture())
    }
    func testNewerOwnerBeforeInstallOrRestoreIsPreserved() throws {
        let board = FakePasteboard(), clipboard = NativeClipboard(pasteboard: board)
        let snapshot = try clipboard.capture()
        _ = board.setString("newer", forType: .string)
        XCTAssertThrowsError(try clipboard.installText("synthetic", from: snapshot)); XCTAssertEqual(board.text, "newer")
        let lease = try clipboard.installText("synthetic", from: clipboard.capture())
        _ = board.setString("newest", forType: .string)
        XCTAssertThrowsError(try clipboard.restore(lease)); XCTAssertEqual(board.text, "newest")
    }
    func testWriterObservedBetweenClearAndWriteIsNotOverwritten() throws {
        let board = FakePasteboard(), clipboard = NativeClipboard(pasteboard: board)
        let snapshot = try clipboard.capture()
        board.afterClear = { _ = board.setString("concurrent", forType: .string) }
        XCTAssertThrowsError(try clipboard.installText("synthetic", from: snapshot))
        XCTAssertEqual(board.text, "concurrent")
        board.afterClear = nil
        let lease = try clipboard.installText("synthetic", from: clipboard.capture())
        board.afterClear = { _ = board.setString("newer-during-restore", forType: .string) }
        XCTAssertThrowsError(try clipboard.restore(lease))
        XCTAssertEqual(board.text, "newer-during-restore")
    }
    func testFailedPasteStillRestoresAndJournalContainsMetadataOnly() throws {
        let (journal, permit) = try action(), board = FakePasteboard()
        let session = NativeClipboardPasteSession(clipboard: NativeClipboard(pasteboard: board))
        try session.install(text: "secret clipboard payload", actionID: "a", journal: journal) { try journal.commitNativeDispatchPermit(permit) }
        let report = session.finish(actionID: "a", journal: journal,
            report: .init(dispatch: .unknown, outcome: .unknown, verification: .unknown, cleanup: .complete, emittedUnits: 2))
        XCTAssertEqual(report.dispatch, .unknown); XCTAssertEqual(board.text, "original")
        let database = try Data(contentsOf: journal.directory.appendingPathComponent("journal.sqlite"))
        XCTAssertFalse(String(decoding: database, as: UTF8.self).contains("secret clipboard payload"))
    }
    func testFailedInstallAfterDestructiveClearRetainsRecoveryFence() throws {
        let (journal, permit) = try action(), board = FakePasteboard(); board.failWrite = true
        let session = NativeClipboardPasteSession(clipboard: NativeClipboard(pasteboard: board))
        XCTAssertThrowsError(try session.install(text: "payload", actionID: "a", journal: journal) { try journal.commitNativeDispatchPermit(permit) })
        let report = session.finish(actionID: "a", journal: journal,
            report: .init(dispatch: .notDispatched, outcome: .refused, verification: .unknown, cleanup: .notRequired, emittedUnits: 0))
        XCTAssertEqual(report.cleanup, .unresolved); XCTAssertEqual(report.dispatch, .unknown)
        XCTAssertThrowsError(try journal.ensureMutationAdmission())
    }
    func testCrashWithWrittenMetadataHasNoImaginaryRestorationCache() throws {
        let (journal, permit) = try action(), board = FakePasteboard()
        do {
            let session = NativeClipboardPasteSession(clipboard: NativeClipboard(pasteboard: board))
            try session.install(text: "synthetic", actionID: "a", journal: journal) { try journal.commitNativeDispatchPermit(permit) }
        }
        XCTAssertEqual(board.text, "synthetic")
        XCTAssertThrowsError(try journal.ensureMutationAdmission())
    }
    func testExpiredPasteDeadlineCannotWriteClipboardOrCommitPermit() throws {
        let (journal, permit) = try action(), board = FakePasteboard()
        let session = NativeClipboardPasteSession(clipboard: NativeClipboard(pasteboard: board))
        XCTAssertThrowsError(try session.install(text: "synthetic", actionID: "a", journal: journal, deadlineNanoseconds: 1) {
            try journal.commitNativeDispatchPermit(permit)
            XCTFail("expired paste must not reach permission commit")
        })
        XCTAssertEqual(board.changeCount, 1); XCTAssertEqual(board.text, "original")
        let result = session.finish(actionID: "a", journal: journal, report: .init(dispatch: .notDispatched, outcome: .timedOut,
            verification: .unknown, cleanup: .notRequired, emittedUnits: 0))
        XCTAssertEqual(result.dispatch, .notDispatched)
        try journal.refuseNativeAction(actionID: "a", reason: "deadline")
        XCTAssertNoThrow(try journal.ensureMutationAdmission())
    }

    func testPasteRequiresExactSelectionAndDeclaredLayoutAndChecksLayoutEachUnit() throws {
        let f = try NativeInputPlanFixture(); f.rig.service.inputSourceIDProvider = { "com.apple.keylayout.US" }
        let fields: [String: Any] = ["range_start": 0, "range_length": 0, "delivery": ["delivery": "clipboard", "allow_foreground": true],
            "text": ["mode":"paste", "mechanism":"clipboard_paste", "text":"synthetic", "expected_current":"old", "clipboard_preservation":"supported_best_effort"]]
        let prepared = try f.prepare(f.action("paste", fields))
        XCTAssertEqual(prepared.sequence.units.map(\.virtualKey), [55, 9, 9, 55])
        f.rig.service.inputSourceIDProvider = { "unqualified-ime" }
        XCTAssertFalse(f.rig.service.validateInputUnit(.init(validationToken: prepared.validationToken, ordinal: 0), cancellation: FakeCancellationToken()))
        XCTAssertThrowsError(try f.prepare(f.action("paste", fields)))
    }

    func testPasteOwnedReleasesDoNotDependOnPostTriggerAXLayoutOrFocus() throws {
        let f = try NativeInputPlanFixture(); f.rig.service.inputSourceIDProvider = { "com.apple.keylayout.US" }
        let fields: [String: Any] = ["range_start": 0, "range_length": 0, "delivery": ["delivery": "clipboard", "allow_foreground": true],
            "text": ["mode":"paste", "mechanism":"clipboard_paste", "text":"synthetic", "expected_current":"old", "clipboard_preservation":"supported_best_effort"]]
        let prepared = try f.prepare(f.action("paste", fields))
        func allowed(_ ordinal: Int) -> Bool {
            f.rig.service.validateInputUnit(.init(validationToken: prepared.validationToken, ordinal: ordinal), cancellation: FakeCancellationToken())
        }
        XCTAssertFalse(allowed(2), "release cannot skip the triggering authorizations")
        XCTAssertTrue(allowed(0)); XCTAssertTrue(allowed(1))
        f.rig.shim.targetX = 300; f.rig.shim.receiver = f.rig.shim.other
        f.rig.shim.value = .cf("pasted value" as CFString)
        f.rig.shim.onAttribute = { _ in XCTFail("owned paste releases must not perform AX reads") }
        XCTAssertTrue(allowed(2)); XCTAssertTrue(allowed(3))
        XCTAssertFalse(allowed(3), "release authorization cannot be replayed")
    }
}
private final class UnreadablePasteboardItem: NSPasteboardItem {
    override var types: [NSPasteboard.PasteboardType] { [.string] }
    override func data(forType type: NSPasteboard.PasteboardType) -> Data? { nil }
}
