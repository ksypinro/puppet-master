import AppKit
import ApplicationServices
import CoreFoundation
import Foundation
@testable import MacOSDriver

/// All AX calls terminate in this in-memory shim; it never contacts an application or posts input.
final class SemanticActionShim: SystemAXShim, SystemAXHitTestingShim {
    var attributeOverrides: [String: (AXError, AXShimValue?)] = [:]
    var hitOverride: AXHandle?
    func element(atDesktopPoint point: NativeDesktopPoint, timeoutSeconds: Float) -> (AXError, AXHandle?) { (.success, hitOverride ?? target) }
    let application = AXHandle(), window = AXHandle(), container = AXHandle(), target = AXHandle(), other = AXHandle()
    var role = kAXTextFieldRole as String
    var subrole: String? = "AXStandardTextField"
    var value: AXShimValue = .cf("old" as CFString)
    var enabled: Bool? = true
    var containerEnabled: Bool? = true
    var containerX: Double = 0
    var writable = true
    var selected = false
    var focused = false
    var selection = (0, 0)
    var minimum: Double? = 0, maximum: Double? = 100
    var ignoreWrites = false
    var focusElsewhere = false
    var wrongWindow = false
    var supportsReveal = true
    var supportsPress = true
    var revealMoves = true
    var nativeResult: AXError = .success
    var writes: [(String, AXAttributeValue)] = []
    var actions: [String] = []
    var targetX: Double = 200
    var nested = false
    var parentRole = kAXTableRole as String
    var onSettable: (() -> Void)?
    var onAttribute: ((String) -> Void)?
    var valueReads = 0
    var postWriteReadErrors: [AXError] = []
    var onWrite: (() -> Void)?
    var receiver: AXHandle?
    func setTimeout(on handle: AXHandle, seconds: Float) -> AXError { .success }
    func copyAttribute(_ name: String, from handle: AXHandle) -> (AXError, AXShimValue?) {
        onAttribute?(name)
        if let override = attributeOverrides[name] { return override }
        switch name {
        case (kAXParentAttribute as String):
            if handle === target { return (.success, .elementHandle(nested ? container : window)) }
            if handle === container { return (.success, .elementHandle(window)) }
            return (.noValue, nil)
        case (kAXRoleAttribute as String): return (.success, .cf((handle === target ? role : handle === container ? parentRole : kAXWindowRole as String) as CFString))
        case (kAXSubroleAttribute as String): return subrole.map { (.success, .cf($0 as CFString)) } ?? (.attributeUnsupported, nil)
        case (kAXEnabledAttribute as String): return (handle === container ? containerEnabled : enabled).map { (.success, .cf($0 ? kCFBooleanTrue : kCFBooleanFalse)) } ?? (.noValue, nil)
        case (kAXValueAttribute as String):
            valueReads += 1
            if !writes.isEmpty, !postWriteReadErrors.isEmpty { return (postWriteReadErrors.removeFirst(), nil) }
            return (.success, value)
        case (kAXMinValueAttribute as String): return minimum.map { (.success, .cf(NSNumber(value: $0))) } ?? (.noValue, nil)
        case (kAXMaxValueAttribute as String): return maximum.map { (.success, .cf(NSNumber(value: $0))) } ?? (.noValue, nil)
        case (kAXFocusedAttribute as String): return (.success, .cf(focused ? kCFBooleanTrue : kCFBooleanFalse))
        case (kAXSelectedAttribute as String): return (.success, .cf(selected ? kCFBooleanTrue : kCFBooleanFalse))
        case (kAXFocusedWindowAttribute as String): return (.success, .elementHandle(wrongWindow ? other : window))
        case (kAXFocusedUIElementAttribute as String): return (.success, .elementHandle(receiver ?? other))
        case (kAXSelectedTextRangeAttribute as String):
            var range = CFRange(location: selection.0, length: selection.1)
            return (.success, .cf(AXValueCreate(.cfRange, &range)!))
        case (kAXPositionAttribute as String):
            var point = CGPoint(x: handle === target ? targetX : handle === container ? containerX : 0, y: 0)
            return (.success, .cf(AXValueCreate(.cgPoint, &point)!))
        case (kAXSizeAttribute as String):
            var size = CGSize(width: handle === target ? 20 : handle === container ? 100 : 500, height: 100)
            return (.success, .cf(AXValueCreate(.cgSize, &size)!))
        default: return (.noValue, nil)
        }
    }
    func copyRawAttribute(_ name: String, from handle: AXHandle) -> (AXError, AXShimValue?) { copyAttribute(name, from: handle) }
    func copyAttributeNames(of handle: AXHandle) -> (AXError, [String]?) { (.success, []) }
    func copyActionNames(of handle: AXHandle) -> (AXError, [String]?) {
        var names: [String] = []
        if supportsPress { names.append(kAXPressAction as String) }
        if #available(macOS 26.0, *), supportsReveal { names.append(NSAccessibility.Action.scrollToVisibleAction.rawValue) }
        return (.success, names)
    }
    func attributeValueCount(_ name: String, of handle: AXHandle) -> (AXError, Int?) { (.success, handle === window || (nested && handle === container) ? 1 : 0) }
    func copyAttributeValues(_ name: String, from handle: AXHandle, index: Int, count: Int) -> (AXError, [AXShimValue]?) {
        if handle === window { return (.success, [.elementHandle(nested ? container : target)]) }
        return (.success, handle === container ? [.elementHandle(target)] : [])
    }
    func isAttributeSettable(_ name: String, on handle: AXHandle) -> (AXError, Bool?) { onSettable?(); return (.success, writable) }
    func performAction(_ name: String, on handle: AXHandle) -> AXError {
        actions.append(name)
        if !ignoreWrites {
            if name == kAXPressAction as String, role == kAXCheckBoxRole as String,
               case .cf(let current) = value, let number = current as? NSNumber { value = .cf(NSNumber(value: !number.boolValue)) }
            if #available(macOS 26.0, *), name == NSAccessibility.Action.scrollToVisibleAction.rawValue, revealMoves { targetX = 20 }
        }
        return nativeResult
    }
    func setAttribute(_ name: String, value newValue: AXAttributeValue, on handle: AXHandle) -> AXError {
        writes.append((name, newValue))
        onWrite?()
        if !ignoreWrites {
            switch (name, newValue) {
            case (kAXValueAttribute as String, .string(let text)): value = .cf(text as CFString)
            case (kAXSelectedTextAttribute as String, .string(let text)):
                if case .cf(let current) = value, let string = current as? String {
                    value = .cf((string as NSString).replacingCharacters(in: NSRange(location: selection.0, length: selection.1), with: text) as CFString)
                    selection = (selection.0 + text.utf16.count, 0)
                }
            case (kAXValueAttribute as String, .integer(let number)): value = .cf(NSNumber(value: number))
            case (kAXValueAttribute as String, .number(let number)): value = .cf(NSNumber(value: number))
            case (kAXFocusedAttribute as String, .boolean(let flag)): focused = flag; receiver = focusElsewhere ? other : target
            case (kAXSelectedAttribute as String, .boolean(let flag)): selected = flag
            case (kAXSelectedTextRangeAttribute as String, .range(let start, let length)): selection = (start, length)
            default: break
            }
        }
        return nativeResult
    }
    func owns(_ handle: AXHandle) -> Bool { true }
    func isEqual(_ lhs: AXHandle, _ rhs: AXHandle) -> Bool { lhs === rhs }
}

final class NativeSemanticFixture {
    let shim: SemanticActionShim
    let backend: SystemAXBackend
    let service: NativeAXReadOnlyService
    let registry: NativeTargetRegistry
    let authority: NativeTargetRegistryAuthority
    let ref: NativeTargetRef
    init(_ shim: SemanticActionShim = SemanticActionShim(), process customProcess: NativeTargetProcessIdentity? = nil) throws {
        self.shim = shim; backend = SystemAXBackend(shim: shim, documentEditorProcess: customProcess)
        let process = customProcess ?? NativeTargetProcessIdentity(bundleID: "test.owned-fixture", pid: 44, processStartIdentity: "start", executableIdentity: "fake")
        authority = .init(producerID: "test", sessionEpoch: "session", workerEpoch: "1", processGeneration: "process", process: process)
        registry = NativeTargetRegistry(clock: { DispatchTime.now().uptimeNanoseconds }, processIdentityProvider: { process })
        let context = try NativeAXReadOnlyService.context(timeoutNanoseconds: 1_000_000_000, cancellation: nil)
        let window = try registry.registerWindow(shim.window, backend: backend, authority: authority,
            snapshotGeneration: 1, subtreeGeneration: 0, ttlNanoseconds: 5_000_000_000, context: context)
        var parent = window
        if shim.nested {
            parent = try registry.registerElement(shim.container, backend: backend, authority: authority,
                ancestry: .init(windowToken: window, parentToken: window), verifiedWindow: shim.window, verifiedParent: shim.window,
                snapshotGeneration: 1, subtreeGeneration: 0, ttlNanoseconds: 5_000_000_000, context: context)
        }
        let token = try registry.registerElement(shim.target, backend: backend, authority: authority,
            ancestry: .init(windowToken: window, parentToken: parent), verifiedWindow: shim.window,
            verifiedParent: shim.nested ? shim.container : shim.window, snapshotGeneration: 1, subtreeGeneration: 0,
            ttlNanoseconds: 5_000_000_000, context: context)
        ref = try registry.reference(for: token, authority: authority)
        service = NativeAXReadOnlyService(nonce: "session", epoch: 1)
        service.backend = backend; service.registry = registry; service.authority = authority
        service.applicationHandle = shim.application; service.frontmostProcessID = { 44 }
    }
    func execute(_ kind: String, fields: [String: Any] = [:], allowForeground: Bool = false,
                 token: FakeCancellationToken = FakeCancellationToken(), timeoutMS: Int = 30, beforeNativeCall: () throws -> Void = {}) throws -> NativeAXActionReport {
        let payload: [String: Any] = ["kind": kind, "ref": try JSONSerialization.jsonObject(with: JSONEncoder().encode(ref)),
            "idempotency_key": "key", "timeout_ms": timeoutMS,
            "delivery": ["delivery": "semantic_ax", "allow_foreground": allowForeground]].merging(fields) { _, new in new }
        let action = try JSONDecoder().decode(NativeActionPayload.self, from: JSONSerialization.data(withJSONObject: payload))
        let permit = NativeDispatchPermit(permitID: UUID().uuidString, actionID: "action", requestFingerprint: String(repeating: "a", count: 64),
            leaseEpoch: "lease", workerEpoch: 1, deadlineNanoseconds: DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMS) * 1_000_000)
        return service.performSemanticAction(.init(permit: permit, action: action), cancellation: token, beforeNativeCall: beforeNativeCall)
    }
}
