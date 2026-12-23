import Foundation
import XCTest
@testable import MacOSDriver

final class NativeRevealTests: XCTestCase {
    func testAdvertisedRevealMovesIntoNestedViewportAndVerifies() throws {
        let shim = SemanticActionShim(); shim.nested = true
        let rig = try NativeSemanticFixture(shim)
        let report = try rig.execute("reveal")
        XCTAssertEqual(report.dispatch, .dispatched); XCTAssertEqual(report.verification, .verified)
        XCTAssertEqual(shim.actions.count, 1); XCTAssertTrue(shim.writes.isEmpty)
        XCTAssertEqual(report.evidenceIDs.count, 1)
    }
    func testAXSuccessOutsideViewportRemainsUnverified() throws {
        let shim = SemanticActionShim(); shim.nested = true; shim.revealMoves = false
        let rig = try NativeSemanticFixture(shim)
        let report = try rig.execute("reveal")
        XCTAssertEqual(report.dispatch, .dispatched); XCTAssertEqual(report.verification, .unverified)
        XCTAssertEqual(shim.actions.count, 1)
    }
    func testUnsupportedOrStaleRowHasNoFallbackInput() throws {
        let rig = try NativeSemanticFixture(); rig.shim.supportsReveal = false
        XCTAssertEqual(try rig.execute("reveal").dispatch, .notDispatched)
        rig.shim.supportsReveal = true; _ = rig.registry.invalidateAll()
        XCTAssertEqual(try rig.execute("reveal").dispatch, .notDispatched)
        XCTAssertTrue(rig.shim.actions.isEmpty); XCTAssertTrue(rig.shim.writes.isEmpty)
    }
    func testMovedToUnrelatedContainerCannotRetainOldAuthority() throws {
        let rig = try NativeSemanticFixture()
        rig.shim.nested = true // Reparent without a new observation.
        XCTAssertEqual(try rig.execute("reveal").dispatch, .notDispatched)
        XCTAssertTrue(rig.shim.actions.isEmpty)
    }
    func testNativeFailureRemainsUnknownAndDoesNotRetry() throws {
        let rig = try NativeSemanticFixture(); rig.shim.nativeResult = .cannotComplete
        XCTAssertEqual(try rig.execute("reveal").dispatch, .unknown)
        XCTAssertEqual(rig.shim.actions.count, 1)
    }
}
