import Foundation
import XCTest
@testable import MacOSDriver

final class NativeHitValidatorTests: XCTestCase {
    func testWorkerRejectsOverlayWrongWindowStaleGeometryAndDisabledTarget() throws {
        for mode in 0..<4 {
            let f = try NativeInputPlanFixture()
            if mode == 0 { f.rig.shim.hitOverride = f.rig.shim.other }
            if mode == 1 { f.rig.shim.wrongWindow = true }
            if mode == 2 { f.rig.service.generation = 2 }
            if mode == 3 { f.rig.shim.enabled = false }
            XCTAssertThrowsError(try f.prepare(f.action("click", ["geometry": f.geometry, "button": "left", "click_count": 1])))
        }
    }
    func testUnitGuardRechecksFocusGeometryAndTokenAndNeverRegrantsOrdinal() throws {
        let f = try NativeInputPlanFixture()
        let prepared = try f.prepare(f.action("click", ["geometry": f.geometry, "button": "left", "click_count": 1]))
        let token = FakeCancellationToken()
        XCTAssertFalse(f.rig.service.validateInputUnit(.init(validationToken: "forged", ordinal: 0), cancellation: token))
        XCTAssertTrue(f.rig.service.validateInputUnit(.init(validationToken: prepared.validationToken, ordinal: 0), cancellation: token))
        XCTAssertFalse(f.rig.service.validateInputUnit(.init(validationToken: prepared.validationToken, ordinal: 0), cancellation: token))
        f.rig.shim.targetX = 201
        XCTAssertFalse(f.rig.service.validateInputUnit(.init(validationToken: prepared.validationToken, ordinal: 1), cancellation: token))
    }
}
