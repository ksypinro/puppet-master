import ApplicationServices
import Foundation
import XCTest
@testable import MacOSDriver

final class NativeTextActionTests: XCTestCase {
    func testTransientReadbackRetriesReadsAndNeverRepeatsSetter() throws {
        let rig = try NativeSemanticFixture()
        rig.shim.postWriteReadErrors = [.cannotComplete, .cannotComplete]
        let report = try rig.execute("replace", fields: fields(), timeoutMS: 1000)
        XCTAssertEqual(report.verification, .verified)
        XCTAssertEqual(rig.shim.writes.count, 1)
        XCTAssertTrue(rig.shim.postWriteReadErrors.isEmpty)
    }

    func testReadbackRetriesAreBoundedAndRetainNativeDiagnostic() throws {
        let rig = try NativeSemanticFixture()
        rig.shim.postWriteReadErrors = Array(repeating: .cannotComplete, count: 4)
        let report = try rig.execute("replace", fields: fields(), timeoutMS: 1000)
        XCTAssertEqual(report.outcome, .unknown)
        XCTAssertEqual(report.dispatch, .dispatched)
        XCTAssertEqual(report.emittedUnits, 1)
        XCTAssertEqual(report.nativeErrorCode, AXError.cannotComplete.rawValue)
        XCTAssertEqual(rig.shim.postWriteReadErrors.count, 1)
        XCTAssertEqual(rig.shim.writes.count, 1)
        XCTAssertTrue(report.message?.contains("timeout/attribute_read") == true)
    }

    func testPermanentReadbackFailureIsNotRetried() throws {
        for error in [AXError.invalidUIElement, .apiDisabled, .attributeUnsupported] {
            let rig = try NativeSemanticFixture()
            rig.shim.postWriteReadErrors = [error, .cannotComplete]
            let report = try rig.execute("replace", fields: fields(), timeoutMS: 1000)
            XCTAssertEqual(report.outcome, .unknown)
            XCTAssertEqual(report.nativeErrorCode, error.rawValue)
            XCTAssertEqual(rig.shim.postWriteReadErrors.count, 1)
            XCTAssertEqual(rig.shim.writes.count, 1)
        }
    }

    func testCancellationDeadlineAndReplacedAuthorityStopReadbackRetries() throws {
        for mode in 0..<3 {
            let rig = try NativeSemanticFixture(), token = FakeCancellationToken()
            rig.shim.postWriteReadErrors = [.cannotComplete, .cannotComplete]
            rig.shim.onWrite = {
                if mode == 0 { token.isCancelled = true }
                if mode == 1 { Thread.sleep(forTimeInterval: 0.04) }
                if mode == 2 { _ = rig.registry.invalidateAll() }
            }
            let report = try rig.execute("replace", fields: fields(), token: token, timeoutMS: 30)
            XCTAssertEqual(report.outcome, .unknown)
            XCTAssertEqual(rig.shim.writes.count, 1)
            XCTAssertGreaterThanOrEqual(rig.shim.postWriteReadErrors.count, 1)
        }
    }

    private func fields(_ expected: String = "old", _ new: String = "new 😀 e\u{301}") -> [String: Any] {
        ["text": ["mode": "replace", "mechanism": "accessibility_value", "text": new, "expected_current": expected]]
    }
    func testExactUnicodeReplacementUsesOneSetterAndReadback() throws {
        let rig = try NativeSemanticFixture()
        XCTAssertEqual(try rig.execute("replace", fields: fields()).verification, .verified)
        XCTAssertEqual(rig.shim.writes.count, 1); XCTAssertEqual(rig.shim.writes[0].1, .string("new 😀 e\u{301}"))
        XCTAssertTrue(rig.shim.actions.isEmpty)
    }
    func testReadOnlyStaticSecureAndUnknownFieldsNeverSetOrLeak() throws {
        for mode in 0..<4 {
            let rig = try NativeSemanticFixture()
            switch mode {
            case 0: rig.shim.writable = false
            case 1: rig.shim.role = kAXStaticTextRole as String
            case 2: rig.shim.subrole = kAXSecureTextFieldSubrole as String
            default: rig.shim.subrole = nil
            }
            let report = try rig.execute("replace", fields: fields("old", "private-new"))
            XCTAssertEqual(report.dispatch, .notDispatched); XCTAssertTrue(rig.shim.writes.isEmpty)
            if mode >= 2 { XCTAssertEqual(rig.shim.valueReads, 0) }
            let encoded = String(decoding: try JSONEncoder().encode(report), as: UTF8.self)
            XCTAssertFalse(encoded.contains("private-new")); XCTAssertFalse(encoded.contains("old"))
        }
    }
    func testStaleDraftAndChangeDuringCapabilityDiscoveryPreventSetter() throws {
        let stale = try NativeSemanticFixture()
        XCTAssertEqual(try stale.execute("replace", fields: fields("different")).dispatch, .notDispatched)
        XCTAssertTrue(stale.shim.writes.isEmpty)
        let changed = try NativeSemanticFixture()
        changed.shim.onSettable = { changed.shim.value = .cf("user edit" as CFString) }
        XCTAssertEqual(try changed.execute("replace", fields: fields()).dispatch, .notDispatched)
        XCTAssertTrue(changed.shim.writes.isEmpty)
    }
    func testCanonicalUnicodeEquivalenceDoesNotBypassExactTextPreconditionsOrReadback() throws {
        let rig = try NativeSemanticFixture(); rig.shim.value = .cf("e\u{301}" as CFString)
        XCTAssertEqual(try rig.execute("replace", fields: fields("é", "new")).dispatch, .notDispatched)
        XCTAssertTrue(rig.shim.writes.isEmpty)
        rig.shim.ignoreWrites = true
        let result = try rig.execute("replace", fields: fields("e\u{301}", "é"))
        XCTAssertEqual(result.dispatch, .dispatched); XCTAssertEqual(result.verification, .failed)
        XCTAssertEqual(rig.shim.writes.count, 1)
    }

    func testReplacementDoesNotSilentlyChangeSelectedMechanism() throws {
        let rig = try NativeSemanticFixture()
        XCTAssertEqual(try rig.execute("replace", fields: ["text": ["mode": "replace", "mechanism": "unicode_text", "text": "new", "expected_current": "old"]]).dispatch, .notDispatched)
        XCTAssertTrue(rig.shim.writes.isEmpty)
    }

    func testIgnoredSetterAndPostCommitNativeErrorNeverRetry() throws {
        let ignored = try NativeSemanticFixture(); ignored.shim.ignoreWrites = true
        let report = try ignored.execute("replace", fields: fields())
        XCTAssertEqual(report.dispatch, .dispatched); XCTAssertEqual(report.verification, .failed)
        XCTAssertEqual(ignored.shim.writes.count, 1)
        let uncertain = try NativeSemanticFixture(); uncertain.shim.nativeResult = .cannotComplete
        XCTAssertEqual(try uncertain.execute("replace", fields: fields()).dispatch, .unknown)
        XCTAssertEqual(uncertain.shim.writes.count, 1)
    }
}
