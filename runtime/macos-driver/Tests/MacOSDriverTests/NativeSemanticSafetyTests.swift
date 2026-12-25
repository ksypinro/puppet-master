import ApplicationServices
import CoreFoundation
import Foundation
import XCTest
@testable import MacOSDriver

private final class SemanticShim: SystemAXShim {
    let window = AXHandle(), target = AXHandle()
    var role: String = kAXSliderRole as String
    var current: Int64 = 25
    var writes: [AXAttributeValue] = []
    var presses = 0
    var writable = true
    func setTimeout(on handle: AXHandle, seconds: Float) -> AXError { .success }
    func copyAttribute(_ name: String, from handle: AXHandle) -> (AXError, AXShimValue?) {
        switch name {
        case (kAXParentAttribute as String): return (.success, .elementHandle(window))
        case (kAXRoleAttribute as String): return (.success, .cf(role as CFString))
        case (kAXSubroleAttribute as String): return (.attributeUnsupported, nil)
        case (kAXEnabledAttribute as String): return (.success, .cf(kCFBooleanTrue))
        case (kAXValueAttribute as String): return (.success, .cf(NSNumber(value: current)))
        case (kAXMinValueAttribute as String): return (.success, .cf(NSNumber(value: 0)))
        case (kAXMaxValueAttribute as String): return (.success, .cf(NSNumber(value: 100)))
        default: return (.noValue, nil)
        }
    }
    func copyRawAttribute(_ name: String, from handle: AXHandle) -> (AXError, AXShimValue?) { copyAttribute(name, from: handle) }
    func copyAttributeNames(of handle: AXHandle) -> (AXError, [String]?) { (.success, []) }
    func copyActionNames(of handle: AXHandle) -> (AXError, [String]?) { (.success, [kAXPressAction as String]) }
    func attributeValueCount(_ name: String, of handle: AXHandle) -> (AXError, Int?) { (.success, handle === window ? 1 : 0) }
    func copyAttributeValues(_ name: String, from handle: AXHandle, index: Int, count: Int) -> (AXError, [AXShimValue]?) { (.success, handle === window ? [.elementHandle(target)] : []) }
    func isAttributeSettable(_ name: String, on handle: AXHandle) -> (AXError, Bool?) { (.success, writable) }
    func performAction(_ name: String, on handle: AXHandle) -> AXError { presses += 1; current = current == 0 ? 1 : 0; return .success }
    func setAttribute(_ name: String, value: AXAttributeValue, on handle: AXHandle) -> AXError {
        writes.append(value)
        if case .integer(let value) = value { current = value }
        return .success
    }
    func owns(_ handle: AXHandle) -> Bool { true }
    func isEqual(_ lhs: AXHandle, _ rhs: AXHandle) -> Bool { lhs === rhs }
}

final class NativeSemanticSafetyTests: XCTestCase {
    private func execute(shim: SemanticShim, kind: String, fields: [String: Any]) throws -> NativeAXActionReport {
        let backend = SystemAXBackend(shim: shim)
        let process = NativeTargetProcessIdentity(bundleID: "test.owned-fixture", pid: 44, processStartIdentity: "start", executableIdentity: "fake")
        let authority = NativeTargetRegistryAuthority(producerID: "test", sessionEpoch: "session", workerEpoch: "1", processGeneration: "process", process: process)
        let registry = NativeTargetRegistry(clock: { DispatchTime.now().uptimeNanoseconds }, processIdentityProvider: { process })
        let context = try NativeAXReadOnlyService.context(timeoutNanoseconds: 1_000_000_000, cancellation: nil)
        let window = try registry.registerWindow(shim.window, backend: backend, authority: authority,
            snapshotGeneration: 1, subtreeGeneration: 0, ttlNanoseconds: 5_000_000_000, context: context)
        let token = try registry.registerElement(shim.target, backend: backend, authority: authority,
            ancestry: .init(windowToken: window, parentToken: window), verifiedWindow: shim.window,
            verifiedParent: shim.window, snapshotGeneration: 1, subtreeGeneration: 0,
            ttlNanoseconds: 5_000_000_000, context: context)
        let ref = try registry.reference(for: token, authority: authority)
        let payload: [String: Any] = ["kind": kind, "ref": try JSONSerialization.jsonObject(with: JSONEncoder().encode(ref)),
            "idempotency_key": "key", "timeout_ms": 1000,
            "delivery": ["delivery": "semantic_ax", "allow_foreground": false]].merging(fields) { _, new in new }
        let action = try JSONDecoder().decode(NativeActionPayload.self, from: JSONSerialization.data(withJSONObject: payload))
        let permit = NativeDispatchPermit(permitID: "permit", actionID: "action", requestFingerprint: String(repeating: "a", count: 64),
            leaseEpoch: "lease", workerEpoch: 1, deadlineNanoseconds: DispatchTime.now().uptimeNanoseconds + 1_000_000_000)
        let service = NativeAXReadOnlyService(nonce: "session", epoch: 1)
        service.backend = backend; service.registry = registry; service.authority = authority
        return service.performSemanticAction(.init(permit: permit, action: action), cancellation: FakeCancellationToken())
    }
    func testOutOfRangeAndReadOnlyNumericTargetsHaveZeroSetters() throws {
        let shim = SemanticShim()
        XCTAssertEqual(try execute(shim: shim, kind: "set_numeric", fields: ["number_value": 101, "expected_number": 25]).dispatch, .notDispatched)
        XCTAssertTrue(shim.writes.isEmpty)
        shim.writable = false
        XCTAssertEqual(try execute(shim: shim, kind: "set_numeric", fields: ["number_value": 40, "expected_number": 25]).dispatch, .notDispatched)
        XCTAssertTrue(shim.writes.isEmpty)
    }
    func testNumericFortyPreservesIntegerTypeAndWritesOnce() throws {
        let shim = SemanticShim()
        let result = try execute(shim: shim, kind: "set_numeric", fields: ["number_value": 40, "expected_number": 25])
        XCTAssertEqual(result.dispatch, .dispatched); XCTAssertEqual(result.verification, .verified)
        XCTAssertEqual(shim.writes.count, 1)
        if case .integer(40)? = shim.writes.first {} else { XCTFail("native integer type was lost") }
    }
    func testCheckboxCFNumberStateIsRoleTypedAndEnsuredOnlyOnce() throws {
        let shim = SemanticShim(); shim.role = kAXCheckBoxRole as String; shim.current = 0
        let first = try execute(shim: shim, kind: "ensure_boolean", fields: ["boolean_value": true, "expected_boolean": false])
        XCTAssertEqual(first.verification, .verified); XCTAssertEqual(shim.presses, 1)
        let second = try execute(shim: shim, kind: "ensure_boolean", fields: ["boolean_value": true, "expected_boolean": true])
        XCTAssertEqual(second.outcome, .alreadySatisfied); XCTAssertEqual(second.dispatch, .notDispatched)
        XCTAssertEqual(shim.presses, 1)
    }
}
