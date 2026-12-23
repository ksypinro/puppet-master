import Foundation
import XCTest
@testable import MacOSDriver

final class NativePointerActionTests: XCTestCase {
    func testMoveOnlyAndClickVariantsHaveExactSequencing() throws {
        for (kind, button, count, expected) in [("move", "left", 1, 1), ("click", "left", 1, 3), ("click", "left", 2, 6), ("click", "right", 1, 3)] {
            let f = try NativeInputPlanFixture()
            var fields: [String: Any] = ["geometry": f.geometry]
            if kind == "click" { fields["button"] = button; fields["click_count"] = count }
            let sequence = try f.prepare(f.action(kind, fields)).sequence
            XCTAssertEqual(sequence.units.count, expected)
            XCTAssertEqual(sequence.units.filter { $0.kind == .pointerDown }.count, kind == "move" ? 0 : count)
            if count == 2 { XCTAssertEqual(sequence.units.filter { $0.kind == .pointerDown }.map(\.clickState), [1, 2]) }
        }
    }
    func testUnsupportedCountAndSemanticOnlyDoNotPlanEvents() throws {
        let f = try NativeInputPlanFixture()
        XCTAssertThrowsError(try f.prepare(f.action("click", ["geometry": f.geometry, "button": "left", "click_count": 3])))
        XCTAssertThrowsError(try f.prepare(f.action("click", ["geometry": f.geometry, "button": "left", "click_count": 1,
            "delivery": ["delivery": "semantic_ax", "allow_foreground": false]])))
    }
}
