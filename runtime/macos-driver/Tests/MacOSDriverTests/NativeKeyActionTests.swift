import Foundation
import XCTest
@testable import MacOSDriver

final class NativeKeyActionTests: XCTestCase {
    func testNamedPhysicalKeysAndDeterministicModifierOrder() throws {
        let f = try NativeInputPlanFixture()
        let key = try f.prepare(f.action("key", ["key": "return"])).sequence
        XCTAssertEqual(key.units.map(\.virtualKey), [36, 36])
        let hotkey = try f.prepare(f.action("hotkey", ["key": "physical:9", "modifiers": ["control", "command", "shift"]])).sequence
        XCTAssertEqual(hotkey.units.map(\.virtualKey), [55, 56, 59, 9, 9, 59, 56, 55])
        XCTAssertEqual(hotkey.units.last?.modifierFlags, 0)
    }
    func testUnsupportedLogicalKeyWrongReceiverAndSecureTargetRefuse() throws {
        let f = try NativeInputPlanFixture()
        XCTAssertThrowsError(try f.prepare(f.action("key", ["key": "logical-v"])))
        f.rig.shim.receiver = f.rig.shim.other
        XCTAssertThrowsError(try f.prepare(f.action("key", ["key": "return"])))
        f.rig.shim.receiver = f.rig.shim.target; f.rig.shim.subrole = "AXSecureTextField"
        XCTAssertThrowsError(try f.prepare(f.action("key", ["key": "return"])))
    }
    func testFocusLossAfterModifierDownDeniesRemainingUnits() throws {
        let f = try NativeInputPlanFixture()
        let prepared = try f.prepare(f.action("hotkey", ["key": "return", "modifiers": ["command"]]))
        XCTAssertTrue(f.rig.service.validateInputUnit(.init(validationToken: prepared.validationToken, ordinal: 0), cancellation: FakeCancellationToken()))
        f.rig.shim.wrongWindow = true
        XCTAssertFalse(f.rig.service.validateInputUnit(.init(validationToken: prepared.validationToken, ordinal: 1), cancellation: FakeCancellationToken()))
    }
}

extension NativeKeyActionTests {
    func testDocumentShortcutFocusChangeAllowsOnlyRemainingOwnedReleases() throws {
        let f=try NativeInputPlanFixture()
        let prepared=try f.prepare(f.action("hotkey",["key":"physical:45","modifiers":["command"]]))
        for ordinal in 0..<2 {
            XCTAssertTrue(f.rig.service.validateInputUnit(.init(validationToken:prepared.validationToken,ordinal:ordinal),cancellation:FakeCancellationToken()))
        }
        f.rig.shim.wrongWindow=true;f.rig.shim.receiver=f.rig.shim.other
        for ordinal in 2..<4 {
            XCTAssertEqual(prepared.sequence.units[ordinal].kind,.keyUp)
            XCTAssertTrue(f.rig.service.validateInputUnit(.init(validationToken:prepared.validationToken,ordinal:ordinal),cancellation:FakeCancellationToken()))
        }
        XCTAssertFalse(f.rig.service.validateInputUnit(.init(validationToken:prepared.validationToken,ordinal:0),cancellation:FakeCancellationToken()))
    }
}
