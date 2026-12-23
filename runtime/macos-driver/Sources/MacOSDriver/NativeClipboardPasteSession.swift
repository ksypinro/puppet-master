import Foundation

/// One action's in-memory restoration owner. Never stores pasteboard payload in durable state.
/// The declared preservation mode is best effort: NSPasteboard has no compare-and-swap restore.
final class NativeClipboardPasteSession: @unchecked Sendable {
    private let clipboard: NativeClipboard
    private var prepared: NativeClipboardLease?
    private var installed: NativeClipboardLease?
    private var attemptedWrite = false
    init(clipboard: NativeClipboard = NativeClipboard()) { self.clipboard = clipboard }

    func install(text: String, actionID: String, journal: Journal, deadlineNanoseconds: UInt64? = nil, commit: () throws -> Void) throws {
        let snapshot = try clipboard.capture()
        let lease = try clipboard.prepare(text, snapshot: snapshot)
        prepared = lease
        try journal.recordNativeClipboardOwnership(actionID: actionID, metadata: lease.metadata, stage: "prepared")
        if let deadlineNanoseconds, DispatchTime.now().uptimeNanoseconds >= deadlineNanoseconds { throw NativeDeadlineError.expired }
        try commit()
        attemptedWrite = true
        installed = try clipboard.installText(text, using: lease)
        try journal.recordNativeClipboardOwnership(actionID: actionID, metadata: installed!.metadata, stage: "written")
    }

    func authorize(_ unit: NativeEventUnit) -> Bool {
        guard let installed else { return false }
        return unit.ordinal > 1 || clipboard.stillOwns(installed)
    }

    func finish(actionID: String, journal: Journal, report: NativeAXActionReport) -> NativeAXActionReport {
        var cleanup = report.cleanup
        if let installed {
            do { try clipboard.restore(installed, actionID: actionID, journal: journal) }
            catch NativeClipboardError.ownershipChanged {
                // A newer observed owner is preserved. Our temporary value is no longer owned.
            } catch { cleanup = .unresolved }
        } else if attemptedWrite {
            cleanup = .unresolved
            if let prepared { try? journal.recordNativeClipboardOwnership(actionID: actionID, metadata: prepared.metadata, stage: "unresolved") }
        } else if let prepared {
            try? journal.recordNativeClipboardOwnership(actionID: actionID, metadata: prepared.metadata, stage: "abandoned_before_write")
        }
        return NativeAXActionReport(dispatch: cleanup == .unresolved ? .unknown : report.dispatch,
            outcome: cleanup == .unresolved ? .unknown : report.outcome, verification: report.verification,
            cleanup: cleanup, emittedUnits: report.emittedUnits, evidenceIDs: report.evidenceIDs,
            errorCode: report.errorCode, unavailableReason: report.unavailableReason,
            message: "Clipboard preservation is supported_best_effort; observed newer ownership is preserved. " + (report.message ?? ""),
            nativeErrorCode: report.nativeErrorCode)
    }
}
