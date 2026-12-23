import Foundation
import XCTest
@testable import MacOSDriver

final class NativeLegacyMigrationTests: XCTestCase {
    func testLegacyMutationRefusesBeforeLiveAXLookupAndHistoricalResultStillReplays() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let previous = ProcessInfo.processInfo.environment["MACOS_DRIVER_STATE_DIR"]
        setenv("MACOS_DRIVER_STATE_DIR", root.path, 1)
        defer {
            if let previous { setenv("MACOS_DRIVER_STATE_DIR", previous, 1) } else { unsetenv("MACOS_DRIVER_STATE_DIR") }
            try? FileManager.default.removeItem(at: root)
        }
        let request = ActionRequest(schema: "macos.driver.action_request", schemaVersion: 1,
            requestID: "legacy", idempotencyKey: "key",
            target: Target(pid: 999999, bundleID: "test.owned-fixture", processStartTimeNS: "missing", windowTitle: "missing",
                ref: "old:0", snapshotID: "old", expectedRole: "AXButton", expectedTitle: "same label", expectedIdentifier: nil),
            action: Action(kind: "press", text: nil, expectedValue: nil), timeoutMS: 5000, allowForeground: true, episodeID: "test")
        XCTAssertThrowsError(try AccessibilityReader().perform(request)) {
            XCTAssertEqual(($0 as? DriverError)?.code, "MIGRATION_REQUIRED")
        }
        let journal = try Journal(directory: root)
        let (id, _) = try journal.begin(request: request, encodedRequest: JSONEncoder.sorted.encode(request))
        try journal.finish(actionID: id, requestID: request.requestID, dispatch: "not_dispatched", outcome: "rejected", verification: "not_requested", message: "original")
        let result = try AccessibilityReader().perform(request)
        XCTAssertEqual(result.actionID, id); XCTAssertEqual(result.dispatch, "not_dispatched")
    }
}
