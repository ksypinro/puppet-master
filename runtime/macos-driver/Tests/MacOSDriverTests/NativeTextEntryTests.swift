import Foundation
import XCTest
@testable import MacOSDriver

final class NativeTextEntryTests: XCTestCase {
    private func execute(_ text: String, insertion: String, start: Int, length: Int, append: Bool = false, ignored: Bool = false) throws -> (NativeAXActionReport, SemanticActionShim) {
        let rig = try NativeSemanticFixture(); rig.shim.value = .cf(text as CFString)
        rig.shim.focused = true; rig.shim.receiver = rig.shim.target; rig.shim.selection = (start, length); rig.shim.ignoreWrites = ignored
        let report = try rig.execute(append ? "append" : "insert", fields: ["text": ["mode": append ? "append" : "insert",
            "mechanism": "selected_text", "text": insertion, "expected_current": text], "range_start": start, "range_length": length], allowForeground: true)
        return (report, rig.shim)
    }
    func testSelectionInsertionPreservesDraftEmojiCombiningRTLAndIndentation() throws {
        for (text, insert, start, length, expected) in [("Draft text", "X", 6, 0, "Draft Xtext"),
            ("A😀Z", "🙂", 1, 2, "A🙂Z"), ("e\u{301} end", "שלום\n    code", 2, 0, "e\u{301}שלום\n    code end")] {
            let (report, shim) = try execute(text, insertion: insert, start: start, length: length)
            XCTAssertEqual(report.verification, .verified); XCTAssertEqual(shim.writes.count, 1)
            if case .cf(let value) = shim.value { XCTAssertEqual(value as? String, expected) } else { XCTFail() }
        }
    }
    func testAppendRequiresEndCaretAndNeverReplacesWholeValue() throws {
        let (success, shim) = try execute("Draft", insertion: " tail", start: 5, length: 0, append: true)
        XCTAssertEqual(success.verification, .verified); XCTAssertEqual(shim.writes.first?.0, "AXSelectedText")
        let (refused, untouched) = try execute("Draft", insertion: " tail", start: 0, length: 0, append: true)
        XCTAssertEqual(refused.dispatch, .notDispatched); XCTAssertTrue(untouched.writes.isEmpty)
    }
    func testInvalidSurrogateIgnoredSetterAndCompositionModeStayHonest() throws {
        let (invalid, shim) = try execute("A😀Z", insertion: "X", start: 2, length: 0)
        XCTAssertEqual(invalid.dispatch, .notDispatched); XCTAssertTrue(shim.writes.isEmpty)
        let (ignored, _) = try execute("Draft", insertion: "X", start: 1, length: 0, ignored: true)
        XCTAssertEqual(ignored.dispatch, .dispatched); XCTAssertEqual(ignored.verification, .failed)
        let rig = try NativeSemanticFixture()
        XCTAssertEqual(try rig.execute("insert", fields: ["text": ["mode":"insert", "mechanism":"unicode_text", "text":"X", "expected_current":"old"], "range_start":0, "range_length":0], allowForeground:true).dispatch, .notDispatched)
    }
    func testChangedSelectionAfterCapabilityDiscoveryRefusesBeforeSetter() throws {
        let rig = try NativeSemanticFixture(); rig.shim.focused = true; rig.shim.receiver = rig.shim.target
        rig.shim.onSettable = { rig.shim.selection = (1, 0) }
        let result = try rig.execute("insert", fields: ["text": ["mode":"insert", "mechanism":"selected_text", "text":"X", "expected_current":"old"], "range_start":0, "range_length":0], allowForeground:true)
        XCTAssertEqual(result.dispatch, .notDispatched); XCTAssertTrue(rig.shim.writes.isEmpty)
    }
    func testCompositionRouteRefusesWithoutAnySemanticMutationAcrossUnicodeSelections() throws {
        for (text, start, length) in [("候補", 0, 2), ("A😀Z", 1, 2), ("e\u{301}", 0, 2), ("שלום", 0, 4)] {
            let rig = try NativeSemanticFixture()
            rig.shim.value = .cf(text as CFString); rig.shim.selection = (start, length)
            rig.shim.focused = true; rig.shim.receiver = rig.shim.target
            let result = try rig.execute("insert", fields: ["text": ["mode":"insert", "mechanism":"unicode_text",
                "text":"MUST-NOT-INSERT", "expected_current":text], "range_start":start,"range_length":length], allowForeground:true)
            XCTAssertEqual(result.dispatch, .notDispatched); XCTAssertEqual(result.outcome, .refused)
            XCTAssertEqual(result.emittedUnits, 0); XCTAssertTrue(rig.shim.writes.isEmpty); XCTAssertTrue(rig.shim.actions.isEmpty)
        }
    }

}
