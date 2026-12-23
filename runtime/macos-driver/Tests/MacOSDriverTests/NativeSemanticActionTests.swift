import ApplicationServices
import Foundation
import XCTest
@testable import MacOSDriver

final class NativeSemanticActionTests: XCTestCase {
    func testCancellationAtFinalNativeBoundaryProvesNoDispatch() throws {
        for kind in ["press", "replace", "set_numeric"] {
            let rig = try NativeSemanticFixture(), token = FakeCancellationToken()
            var fields: [String: Any] = [:]
            if kind == "replace" {
                fields["text"] = ["mode": "replace", "mechanism": "accessibility_value", "expected_current": "old", "text": "new"]
            } else if kind == "set_numeric" {
                rig.shim.role = kAXSliderRole as String; rig.shim.value = .cf(NSNumber(value: 25))
                fields = ["expected_number": 25, "number_value": 40]
            }
            let report = try rig.execute(kind, fields: fields, token: token, beforeNativeCall: { token.isCancelled = true })
            XCTAssertEqual(report.dispatch, .notDispatched)
            XCTAssertEqual(report.outcome, .cancelled)
            XCTAssertEqual(report.emittedUnits, 0)
            XCTAssertTrue(rig.shim.actions.isEmpty); XCTAssertTrue(rig.shim.writes.isEmpty)
        }
    }

    func testExpiredFinalNativeBoundaryProvesNoDispatch() throws {
        let rig = try NativeSemanticFixture()
        let report = try rig.execute("press", timeoutMS: 20, beforeNativeCall: { Thread.sleep(forTimeInterval: 0.03) })
        XCTAssertEqual(report.dispatch, .notDispatched)
        XCTAssertEqual(report.outcome, .timedOut)
        XCTAssertEqual(report.emittedUnits, 0)
        XCTAssertTrue(rig.shim.actions.isEmpty)
    }

    func testPressOnceAndNoAutomaticVerificationOrFallback() throws {
        let rig = try NativeSemanticFixture()
        let report = try rig.execute("press")
        XCTAssertEqual(report.dispatch, .dispatched); XCTAssertEqual(report.verification, .unverified)
        XCTAssertEqual(rig.shim.actions, [kAXPressAction as String]); XCTAssertTrue(rig.shim.writes.isEmpty)
    }
    func testUnsupportedDisabledAndUnknownEnabledHaveZeroCalls() throws {
        for mode in 0..<3 {
            let rig = try NativeSemanticFixture()
            if mode == 0 { rig.shim.supportsPress = false }
            if mode == 1 { rig.shim.enabled = false }
            if mode == 2 { rig.shim.enabled = nil }
            XCTAssertEqual(try rig.execute("press").dispatch, .notDispatched)
            XCTAssertTrue(rig.shim.actions.isEmpty); XCTAssertTrue(rig.shim.writes.isEmpty)
        }
    }
    func testCancelledOrStaleReferenceHasZeroCalls() throws {
        let rig = try NativeSemanticFixture(), token = FakeCancellationToken(); token.isCancelled = true
        XCTAssertEqual(try rig.execute("press", token: token).dispatch, .notDispatched)
        _ = rig.registry.invalidateAll()
        XCTAssertEqual(try rig.execute("press").dispatch, .notDispatched)
        XCTAssertTrue(rig.shim.actions.isEmpty)
    }
    func testNativeCallbackErrorAfterPossibleCommitStaysUnknownWithNoRetry() throws {
        let rig = try NativeSemanticFixture(); rig.shim.nativeResult = .cannotComplete
        let report = try rig.execute("press")
        XCTAssertEqual(report.dispatch, .unknown); XCTAssertEqual(report.outcome, .unknown)
        XCTAssertEqual(report.nativeErrorCode, Int32(AXError.cannotComplete.rawValue))
        XCTAssertEqual(rig.shim.actions.count, 1)
    }
    func testNumericFortyAndChangedPreconditionImmediatelyBeforeSetter() throws {
        let rig = try NativeSemanticFixture(); rig.shim.role = kAXSliderRole as String; rig.shim.value = .cf(NSNumber(value: 25))
        let report = try rig.execute("set_numeric", fields: ["number_value": 40, "expected_number": 25])
        XCTAssertEqual(report.verification, .verified); XCTAssertEqual(rig.shim.writes.count, 1)
        XCTAssertEqual(rig.shim.writes[0].1, .integer(40))
        let changed = try NativeSemanticFixture(); changed.shim.role = kAXSliderRole as String; changed.shim.value = .cf(NSNumber(value: 25))
        changed.shim.onSettable = { changed.shim.value = .cf(NSNumber(value: 30)) }
        XCTAssertEqual(try changed.execute("set_numeric", fields: ["number_value": 40, "expected_number": 25]).dispatch, .notDispatched)
        XCTAssertTrue(changed.shim.writes.isEmpty)
    }
    func testNumericTypeRangeReadOnlyAndNonfiniteLimitsRefuse() throws {
        for mode in 0..<6 {
            let rig = try NativeSemanticFixture(); rig.shim.role = kAXSliderRole as String; rig.shim.value = .cf(NSNumber(value: 25))
            var desired = 40.0
            switch mode {
            case 0: rig.shim.writable = false
            case 1: desired = 101
            case 2: desired = 40.5 // An integer-valued control cannot accept a fractional native value.
            case 3: rig.shim.value = .cf("25" as CFString)
            case 4: rig.shim.minimum = nil
            default: rig.shim.maximum = .infinity
            }
            XCTAssertEqual(try rig.execute("set_numeric", fields: ["number_value": desired, "expected_number": 25]).dispatch, .notDispatched)
            XCTAssertTrue(rig.shim.writes.isEmpty)
        }
    }
    func testEnsureAlreadySatisfiedAndOneTransitionWithoutSecondPress() throws {
        let rig = try NativeSemanticFixture(); rig.shim.role = kAXCheckBoxRole as String; rig.shim.value = .cf(NSNumber(value: 0))
        XCTAssertEqual(try rig.execute("ensure_boolean", fields: ["boolean_value": true, "expected_boolean": false]).verification, .verified)
        XCTAssertEqual(rig.shim.actions.count, 1)
        XCTAssertEqual(try rig.execute("ensure_boolean", fields: ["boolean_value": true, "expected_boolean": true]).outcome, .alreadySatisfied)
        XCTAssertEqual(rig.shim.actions.count, 1)
        rig.shim.value = .cf(NSNumber(value: 0)); rig.shim.ignoreWrites = true
        XCTAssertEqual(try rig.execute("ensure_boolean", fields: ["boolean_value": true, "expected_boolean": false]).verification, .failed)
        XCTAssertEqual(rig.shim.actions.count, 2)
    }
    func testSemanticOnlyActionRefusesForegroundDelivery() throws {
        let rig = try NativeSemanticFixture()
        XCTAssertEqual(try rig.execute("press", fields: ["delivery": ["delivery": "foreground_input", "allow_foreground": true]]).dispatch, .notDispatched)
        XCTAssertTrue(rig.shim.actions.isEmpty)
    }

    func testEnsureChangedExpectedAndUnsupportedRoleRefuse() throws {
        let rig = try NativeSemanticFixture(); rig.shim.role = kAXCheckBoxRole as String; rig.shim.value = .cf(NSNumber(value: 0))
        XCTAssertEqual(try rig.execute("ensure_boolean", fields: ["boolean_value": true, "expected_boolean": true]).dispatch, .notDispatched)
        rig.shim.role = kAXButtonRole as String
        XCTAssertEqual(try rig.execute("ensure_boolean", fields: ["boolean_value": true, "expected_boolean": false]).dispatch, .notDispatched)
        XCTAssertTrue(rig.shim.actions.isEmpty)
    }
}
