import ApplicationServices
import Foundation
import XCTest
@testable import MacOSDriver

final class NativeFocusSelectionTests: XCTestCase {
    func testFocusRequiresAuthorizationAndExactSelectedWindow() throws {
        let rig = try NativeSemanticFixture()
        XCTAssertEqual(try rig.execute("focus").dispatch, .notDispatched)
        rig.shim.wrongWindow = true
        XCTAssertEqual(try rig.execute("focus", allowForeground: true).dispatch, .notDispatched)
        rig.shim.wrongWindow = false; rig.service.frontmostProcessID = { 999 }
        XCTAssertEqual(try rig.execute("focus", allowForeground: true).dispatch, .notDispatched)
        XCTAssertTrue(rig.shim.writes.isEmpty)
    }
    func testFocusChecksActualReceiverAndDoesNotTrustFocusedFlagAlone() throws {
        let rig = try NativeSemanticFixture(); rig.shim.focusElsewhere = true
        let wrong = try rig.execute("focus", allowForeground: true)
        XCTAssertEqual(wrong.dispatch, .dispatched); XCTAssertEqual(wrong.verification, .failed)
        XCTAssertEqual(rig.shim.writes.count, 1)
        rig.shim.focusElsewhere = false
        XCTAssertEqual(try rig.execute("focus", allowForeground: true).verification, .verified)
        XCTAssertEqual(rig.shim.writes.count, 2)
        XCTAssertEqual(try rig.execute("focus", allowForeground: true).outcome, .alreadySatisfied)
        XCTAssertEqual(rig.shim.writes.count, 2)
    }
    func testUTF16SelectionHandlesEmojiAndCombiningSequencesExactly() throws {
        let rig = try NativeSemanticFixture(); rig.shim.value = .cf("A😀e\u{301}Z" as CFString)
        XCTAssertEqual(try rig.execute("select_range", fields: ["range_start": 1, "range_length": 4]).verification, .verified)
        XCTAssertEqual(rig.shim.writes.count, 1)
        XCTAssertEqual(rig.shim.writes[0].1, .range(location: 1, length: 4))
        XCTAssertEqual(try rig.execute("select_range", fields: ["range_start": 6, "range_length": 0]).verification, .verified)
    }
    func testNegativeOutOfBoundsAndIgnoredSelection() throws {
        let rig = try NativeSemanticFixture()
        for range in [(-1, 1), (0, -1), (4, 0), (2, 2)] {
            XCTAssertEqual(try rig.execute("select_range", fields: ["range_start": range.0, "range_length": range.1]).dispatch, .notDispatched)
        }
        XCTAssertTrue(rig.shim.writes.isEmpty)
        rig.shim.ignoreWrites = true
        let report = try rig.execute("select_range", fields: ["range_start": 1, "range_length": 1])
        XCTAssertEqual(report.dispatch, .dispatched); XCTAssertEqual(report.verification, .failed)
        XCTAssertEqual(rig.shim.writes.count, 1)
    }
    func testItemSelectionUsesSupportedContainerOneSetterAndReadback() throws {
        let shim = SemanticActionShim(); shim.nested = true; shim.role = kAXRowRole as String
        let rig = try NativeSemanticFixture(shim)
        XCTAssertEqual(try rig.execute("select_item", fields: ["expected_boolean": false]).verification, .verified)
        XCTAssertEqual(shim.writes.count, 1); XCTAssertTrue(shim.actions.isEmpty)
        XCTAssertEqual(try rig.execute("select_item", fields: ["expected_boolean": true]).outcome, .alreadySatisfied)
        XCTAssertEqual(shim.writes.count, 1)
    }
    func testUnsupportedItemContainerReadOnlyAndIgnoredSetterRemainHonest() throws {
        for mode in 0..<3 {
            let shim = SemanticActionShim(); shim.nested = true; shim.role = kAXRowRole as String
            if mode == 0 { shim.parentRole = kAXGroupRole as String }
            if mode == 1 { shim.writable = false }
            if mode == 2 { shim.ignoreWrites = true }
            let rig = try NativeSemanticFixture(shim)
            let report = try rig.execute("select_item", fields: ["expected_boolean": false])
            XCTAssertEqual(report.dispatch, mode == 2 ? .dispatched : .notDispatched)
            XCTAssertNotEqual(report.verification, .verified)
            XCTAssertEqual(shim.writes.count, mode == 2 ? 1 : 0)
        }
    }

    func testSelectionRequiresNonsecureWritableTargetAndStableText() throws {
        for mode in 0..<3 {
            let rig = try NativeSemanticFixture()
            if mode == 0 { rig.shim.subrole = nil }
            if mode == 1 { rig.shim.writable = false }
            if mode == 2 { rig.shim.onSettable = { rig.shim.value = .cf("edited" as CFString) } }
            XCTAssertEqual(try rig.execute("select_range", fields: ["range_start": 0, "range_length": 1]).dispatch, .notDispatched)
            XCTAssertTrue(rig.shim.writes.isEmpty)
        }
    }
}
