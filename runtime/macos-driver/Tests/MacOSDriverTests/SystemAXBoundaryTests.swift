import ApplicationServices
import CoreFoundation
import CoreGraphics
import XCTest
@testable import MacOSDriver

final class SystemAXBoundaryTests: XCTestCase {
    func testValueSecurityPreflightRetainsNativeFailureAndNeverReadsValue() throws {
        for (error, kind) in [(AXError.cannotComplete, AXFailureKind.timeout),
                              (.invalidUIElement, .invalidTarget), (.apiDisabled, .permissionDenied)] {
            let shim = BoundaryShim(), handle = AXHandle()
            shim.rawAttributeResult = (error, nil)
            shim.attributeResult = (.success, .cf("must not read" as CFString))
            let result = SystemAXBackend(shim: shim).copyAttribute(kAXValueAttribute as String, from: handle, context: try context())
            guard case .failure(let failure) = result else { return XCTFail("preflight failure lost") }
            XCTAssertEqual(failure.kind, kind)
            XCTAssertEqual(failure.nativeCode, error.rawValue)
            XCTAssertEqual(shim.requestedCalls, 0)
        }
    }

    private func context(now: UInt64 = 0, duration: UInt64 = 2_000_000_000, cap: UInt64 = 250_000_000) throws -> AXCallContext {
        let clock = FakeNativeClock(now: now)
        let source = BoundaryGeneration()
        return AXCallContext(deadline: try NativeDeadline.after(nanoseconds: duration, clock: clock), cancellation: source, expectedGeneration: source.currentGeneration, token: nil, perCallCapNanoseconds: cap)
    }
    private func raw(_ string: String) -> AXShimValue { .cf(string as CFString) }

    func testTimeoutSetupFailurePreventsNativeCallAndUsesExactObject() throws {
        let shim = BoundaryShim(); let backend = SystemAXBackend(shim: shim)
        let handle = AXHandle(); let context = try context()
        shim.timeoutError = .cannotComplete
        guard case .failure(let failure) = backend.performAction("press", on: handle, context: context) else { return XCTFail("expected timeout setup failure") }
        XCTAssertEqual(failure.kind, .timeout); XCTAssertEqual(shim.requestedCalls, 0)
        XCTAssertTrue(shim.timeoutHandles.first === handle)
        XCTAssertGreaterThan(shim.timeouts[0], 0); XCTAssertLessThanOrEqual(shim.timeouts[0], 0.25)
        shim.timeoutError = .apiDisabled
        guard case .failure(let permissionFailure) = backend.performAction("press", on: handle, context: context) else { return XCTFail("expected timeout setup permission failure") }
        XCTAssertEqual(permissionFailure.kind, .permissionDenied)
        XCTAssertEqual(permissionFailure.nativeCode, Int32(AXError.apiDisabled.rawValue))
    }

    func testProductionShimRejectsUnboundHandleWithoutIssuingAXOperation() throws {
        let backend = SystemAXBackend()
        let handle = AXHandle()
        guard case .failure(let failure) = backend.performAction("press", on: handle, context: try context()) else {
            return XCTFail("unbound handle must fail closed")
        }
        XCTAssertEqual(failure.kind, .invalidTarget)
        XCTAssertEqual(failure.nativeCode, Int32(AXError.invalidUIElement.rawValue))
    }

    func testCancellationPreventsTimeoutSetupAndNativeCall() throws {
        let shim = BoundaryShim(); let backend = SystemAXBackend(shim: shim); let handle = AXHandle()
        let base = try context(); let token = FakeCancellationToken(); token.isCancelled = true
        let cancelled = AXCallContext(deadline: base.deadline, cancellation: base.cancellation, expectedGeneration: base.expectedGeneration, token: token, perCallCapNanoseconds: base.perCallCapNanoseconds)
        guard case .failure(let failure) = backend.performAction("press", on: handle, context: cancelled) else { return XCTFail("cancelled operation must fail") }
        XCTAssertEqual(failure.kind, .cancelled)
        XCTAssertTrue(shim.timeoutHandles.isEmpty)
        XCTAssertEqual(shim.requestedCalls, 0)
    }

    func testKnownAbsenceAndNativeFailuresRemainDistinct() throws {
        let shim = BoundaryShim(); let backend = SystemAXBackend(shim: shim); let handle = AXHandle(); let context = try context()
        shim.attributeResult = (.noValue, nil)
        if case .absent = backend.copyAttribute("AXTitle", from: handle, context: context) {} else { XCTFail("no value must be known absence") }
        shim.attributeResult = (.attributeUnsupported, nil)
        if case .failure(let f) = backend.copyAttribute("AXTitle", from: handle, context: context) { XCTAssertEqual(f.kind, .unsupported) } else { XCTFail("unsupported lost") }
        shim.attributeResult = (.invalidUIElement, nil)
        if case .failure(let f) = backend.copyAttribute("AXTitle", from: handle, context: context) { XCTAssertEqual(f.kind, .invalidTarget) } else { XCTFail("invalid target lost") }
        shim.attributeResult = (.apiDisabled, nil)
        if case .failure(let f) = backend.copyAttribute("AXTitle", from: handle, context: context) { XCTAssertEqual(f.kind, .permissionDenied) } else { XCTFail("permission failure lost") }
        shim.attributeResult = (.cannotComplete, nil)
        if case .failure(let f) = backend.copyAttribute("AXTitle", from: handle, context: context) { XCTAssertEqual(f.kind, .timeout) } else { XCTFail("timeout failure lost") }
    }

    func testTypedCFDecodingAndMalformedAndNonfiniteValues() throws {
        let shim = BoundaryShim(); let backend = SystemAXBackend(shim: shim); let handle = AXHandle(); let context = try context()
        shim.attributeResult = (.success, (.cf(kCFBooleanTrue)))
        if case .value(.boolean(true)) = backend.copyAttribute("flag", from: handle, context: context) {} else { XCTFail("boolean") }
        var integer: Int64 = 12; shim.attributeResult = (.success, (.cf(CFNumberCreate(nil, .sInt64Type, &integer)!)))
        if case .value(.integer(12)) = backend.copyAttribute("n", from: handle, context: context) {} else { XCTFail("integer") }
        var floating = 2.5; shim.attributeResult = (.success, (.cf(CFNumberCreate(nil, .doubleType, &floating)!)))
        if case .value(.number(2.5)) = backend.copyAttribute("n", from: handle, context: context) {} else { XCTFail("float") }
        floating = .infinity; shim.attributeResult = (.success, (.cf(CFNumberCreate(nil, .doubleType, &floating)!)))
        if case .failure(let f) = backend.copyAttribute("n", from: handle, context: context) { XCTAssertEqual(f.kind, .nativeFailure) } else { XCTFail("nonfinite number accepted") }
        shim.attributeResult = (.success, .malformed)
        if case .failure(let f) = backend.copyAttribute("x", from: handle, context: context) { XCTAssertEqual(f.kind, .unsupported) } else { XCTFail("malformed value accepted") }
        var point = CGPoint(x: 1, y: 2); shim.attributeResult = (.success, .cf(AXValueCreate(.cgPoint, &point)!))
        if case .value(.point(x: 1, y: 2)) = backend.copyAttribute("p", from: handle, context: context) {} else { XCTFail("point") }
        var size = CGSize(width: 3, height: 4); shim.attributeResult = (.success, .cf(AXValueCreate(.cgSize, &size)!))
        if case .value(.size(width: 3, height: 4)) = backend.copyAttribute("s", from: handle, context: context) {} else { XCTFail("size") }
        var range = CFRange(location: 5, length: 6); shim.attributeResult = (.success, .cf(AXValueCreate(.cfRange, &range)!))
        if case .value(.range(location: 5, length: 6)) = backend.copyAttribute("r", from: handle, context: context) {} else { XCTFail("range") }
    }

    func testTruncationIndexedChildrenSettableActionAndOwnership() throws {
        let shim = BoundaryShim(); let backend = SystemAXBackend(shim: shim); let handle = AXHandle(); let child = AXHandle(); let context = try context()
        shim.attributesResult = (.success, (0..<1600).map { "a\($0)" })
        if case .failure(let f) = backend.attributeNames(of: handle, context: context) { XCTAssertEqual(f.kind, .limitExceeded) } else { XCTFail("oversized names must be explicit") }
        shim.countResult = (.success, 1_000_000)
        if case .value(1_000_000) = backend.childCount(of: handle, context: context) {} else { XCTFail("count") }
        shim.valuesResult = (.success, [.elementHandle(child)])
        if case .value(let found) = backend.child(at: 999_999, of: handle, context: context) { XCTAssertTrue(shim.isEqual(found, child)) } else { XCTFail("indexed child") }
        shim.attributeResult = (.success, .elementHandle(child))
        if case .value(.element(let found)) = backend.copyAttribute("child", from: handle, context: context) { XCTAssertTrue(shim.isEqual(found, child)) } else { XCTFail("element") }
        shim.attributeResult = (.success, .handleArray([child]))
        if case .value(.array(let found)) = backend.copyAttribute("children", from: handle, context: context) { XCTAssertEqual(found.count, 1) } else { XCTFail("array") }
        XCTAssertEqual(shim.lastIndex, 999_999); XCTAssertEqual(shim.lastCount, 1)
        shim.settableResult = (.success, true)
        if case .value(true) = backend.isAttributeSettable("AXValue", on: handle, context: context) {} else { XCTFail("settable") }
        shim.actionError = .success
        if case .value = backend.performAction("press", on: handle, context: context) {} else { XCTFail("action") }
        if case .value(true) = backend.owns(handle, context: context) {} else { XCTFail("owns") }
        if case .value(true) = backend.isEqual(handle, handle, context: context) {} else { XCTFail("equality") }
        XCTAssertTrue(shim.timeoutHandles.allSatisfy { $0 === handle || $0 === child })
    }

    func testOversizedWriteIsRejectedBeforeAnyAXTimeoutOrWrite() throws {
        let shim = BoundaryShim(); let backend = SystemAXBackend(shim: shim); let handle = AXHandle(); let context = try context()
        guard case .failure(let failure) = backend.setAttribute("AXValue", value: .string(String(repeating: "x", count: 102_401)), on: handle, context: context) else { return XCTFail("oversized write must fail") }
        XCTAssertEqual(failure.kind, .limitExceeded)
        XCTAssertTrue(shim.timeoutHandles.isEmpty)
        XCTAssertEqual(shim.requestedCalls, 0)
    }

    func testBoundedStringsAndSecureValuesAreNotReturned() throws {
        let shim = BoundaryShim(); let backend = SystemAXBackend(shim: shim); let handle = AXHandle(); let context = try context()
        shim.attributeResult = (.success, raw(String(repeating: "x", count: 102_401)))
        if case .failure(let f) = backend.copyAttribute("label", from: handle, context: context) { XCTAssertEqual(f.kind, .limitExceeded) } else { XCTFail("oversize string accepted") }
        let readsBeforeSecureCheck = shim.requestedCalls
        shim.rawAttributeResult = (.success, raw(kAXSecureTextFieldSubrole as String))
        shim.attributeResult = (.success, raw("secret"))
        if case .absent = backend.copyAttribute(kAXValueAttribute as String, from: handle, context: context) {} else { XCTFail("secure value exposed") }
        XCTAssertEqual(shim.requestedCalls, readsBeforeSecureCheck, "secure preflight must stop before fetching value")
    }
}

private final class BoundaryGeneration: NativeCancellationGenerationSource { let currentGeneration = NativeCancellationGeneration(value: 0) }

private final class BoundaryShim: SystemAXShim {
    var timeoutError: AXError = .success
    var attributeResult: (AXError, AXShimValue?) = (.noValue, nil)
    var rawAttributeResult: (AXError, AXShimValue?) = (.noValue, nil)
    var attributesResult: (AXError, [String]?) = (.success, [])
    var actionsResult: (AXError, [String]?) = (.success, [])
    var countResult: (AXError, Int?) = (.success, 0)
    var valuesResult: (AXError, [AXShimValue]?) = (.success, [])
    var settableResult: (AXError, Bool?) = (.success, false)
    var actionError: AXError = .success
    private(set) var timeoutHandles: [AXHandle] = []
    private(set) var timeouts: [Float] = []
    private(set) var requestedCalls = 0
    private(set) var lastIndex = -1
    private(set) var lastCount = -1
    func setTimeout(on handle: AXHandle, seconds: Float) -> AXError { timeoutHandles.append(handle); timeouts.append(seconds); return timeoutError }
    func copyAttribute(_ name: String, from handle: AXHandle) -> (AXError, AXShimValue?) { requestedCalls += 1; return attributeResult }
    func copyRawAttribute(_ name: String, from handle: AXHandle) -> (AXError, AXShimValue?) { rawAttributeResult }
    func copyAttributeNames(of handle: AXHandle) -> (AXError, [String]?) { (attributesResult.0, attributesResult.1) }
    func copyActionNames(of handle: AXHandle) -> (AXError, [String]?) { (actionsResult.0, actionsResult.1) }
    func attributeValueCount(_ name: String, of handle: AXHandle) -> (AXError, Int?) { countResult }
    func copyAttributeValues(_ name: String, from handle: AXHandle, index: Int, count: Int) -> (AXError, [AXShimValue]?) { lastIndex=index; lastCount=count; return valuesResult }
    func isAttributeSettable(_ name: String, on handle: AXHandle) -> (AXError, Bool?) { settableResult }
    func performAction(_ name: String, on handle: AXHandle) -> AXError { requestedCalls += 1; return actionError }
    func setAttribute(_ name: String, value: AXAttributeValue, on handle: AXHandle) -> AXError { .success }
    func owns(_ handle: AXHandle) -> Bool { true }
    func isEqual(_ lhs: AXHandle, _ rhs: AXHandle) -> Bool { lhs === rhs }
}
