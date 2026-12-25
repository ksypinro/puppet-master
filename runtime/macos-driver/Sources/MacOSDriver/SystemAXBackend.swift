import ApplicationServices
import CoreFoundation
import CoreGraphics
import Foundation

/// Values crossing the injectable seam never contain CF objects. Native elements are
/// wrapped immediately in worker-local AXHandle instances.
enum AXShimValue {
    case cf(CFTypeRef)
    case elementHandle(AXHandle)
    case handleArray([AXHandle])
    case malformed
}

protocol SystemAXShim: AnyObject {
    func setTimeout(on handle: AXHandle, seconds: Float) -> AXError
    func copyAttribute(_ name: String, from handle: AXHandle) -> (AXError, AXShimValue?)
    func copyRawAttribute(_ name: String, from handle: AXHandle) -> (AXError, AXShimValue?)
    func copyAttributeNames(of handle: AXHandle) -> (AXError, [String]?)
    func copyActionNames(of handle: AXHandle) -> (AXError, [String]?)
    func attributeValueCount(_ name: String, of handle: AXHandle) -> (AXError, Int?)
    func copyAttributeValues(_ name: String, from handle: AXHandle, index: Int, count: Int) -> (AXError, [AXShimValue]?)
    func isAttributeSettable(_ name: String, on handle: AXHandle) -> (AXError, Bool?)
    func performAction(_ name: String, on handle: AXHandle) -> AXError
    func setAttribute(_ name: String, value: AXAttributeValue, on handle: AXHandle) -> AXError
    func owns(_ handle: AXHandle) -> Bool
    func isEqual(_ lhs: AXHandle, _ rhs: AXHandle) -> Bool
}

protocol SystemAXHitTestingShim: AnyObject {
    func element(atDesktopPoint point: NativeDesktopPoint, timeoutSeconds: Float) -> (AXError, AXHandle?)
}

final class SystemAXBackend: AXBackend {
    let documentEditorProcess: NativeTargetProcessIdentity?
    private let shim: SystemAXShim
    private let maxAttributeNameBytes = 1024
    private let maxStringBytes = 100 * 1024
    private let maxArrayCount = 1500

    init(shim: SystemAXShim = ApplicationServicesAXShim(), documentEditorProcess: NativeTargetProcessIdentity? = nil) {
        self.shim = shim; self.documentEditorProcess = documentEditorProcess
    }

    func copyAttribute(_ name: String, from handle: AXHandle, context: AXCallContext) -> AXRead<AXAttributeValue> {
        guard valid(name) else { return failure(.nativeFailure, nil, .attributeRead) }
        var valueRole: String?
        if name == (kAXValueAttribute as String) {
            if isNamedSystemDocument(handle, context: context), !isDocumentEditor(handle, context: context) {
                return failure(.unsupported, nil, .attributeRead)
            }
            if let error: AXRead<AXAttributeValue> = preparationFailure(handle, context, .attributeRead) { return error }
            let (roleError, roleValue) = shim.copyRawAttribute(kAXSubroleAttribute as String, from: handle)
            if roleError != .success && roleError != .attributeUnsupported && roleError != .noValue {
                return mapped(roleError, .attributeRead)
            }
            if roleError == .success, case .cf(let roleRaw)? = roleValue, CFGetTypeID(roleRaw) == CFStringGetTypeID() {
                if (roleRaw as! String) == (kAXSecureTextFieldSubrole as String) { return .absent }
            } else {
                let (error, raw) = shim.copyRawAttribute(kAXRoleAttribute as String, from: handle)
                guard error == .success else { return mapped(error, .attributeRead) }
                guard error == .success, case .cf(let value)? = raw, CFGetTypeID(value) == CFStringGetTypeID() else {
                    return failure(.unsupported, Int32(error.rawValue), .attributeRead)
                }
                valueRole = value as? String
                let nonTextRoles = [kAXSliderRole as String, kAXCheckBoxRole as String, kAXStaticTextRole as String,
                    kAXIncrementorRole as String, kAXRadioButtonRole as String, kAXProgressIndicatorRole as String,
                    kAXScrollBarRole as String, kAXButtonRole as String]
                guard let valueRole, nonTextRoles.contains(valueRole) || isDocumentEditor(handle, context: context) else {
                    return failure(.unsupported, nil, .attributeRead)
                }
            }
            if valueRole == nil {
                let (error, raw) = shim.copyRawAttribute(kAXRoleAttribute as String, from: handle)
                if error == .success, case .cf(let value)? = raw, CFGetTypeID(value) == CFStringGetTypeID() { valueRole = value as? String }
            }
        }
        if let error: AXRead<AXAttributeValue> = preparationFailure(handle, context, .attributeRead) { return error }
        let (error, value) = shim.copyAttribute(name, from: handle)
        guard error == .success else { return mapped(error, .attributeRead) }
        guard let value else { return failure(.nativeFailure, nil, .attributeRead) }
        switch decode(value) {
        case .success(let decoded):
            if valueRole == (kAXCheckBoxRole as String) || valueRole == (kAXRadioButtonRole as String) {
                switch decoded {
                case .integer(0): return .value(.boolean(false))
                case .integer(1): return .value(.boolean(true))
                default: break
                }
            }
            return .value(decoded)
        case .failure(let kind): return failure(kind, nil, .attributeRead)
        }
    }

    func attributeNames(of handle: AXHandle, context: AXCallContext) -> AXRead<[String]> {
        if let error: AXRead<[String]> = preparationFailure(handle, context, .attributeDiscovery) { return error }
        let (error, values) = shim.copyAttributeNames(of: handle)
        guard error == .success else { return mapped(error, .attributeDiscovery) }
        guard let values else { return failure(.nativeFailure, nil, .attributeDiscovery) }
        guard values.count <= maxArrayCount, values.allSatisfy(valid) else { return failure(.limitExceeded, nil, .attributeDiscovery) }
        return .value(values)
    }

    func actionNames(of handle: AXHandle, context: AXCallContext) -> AXRead<[String]> {
        if let error: AXRead<[String]> = preparationFailure(handle, context, .actionDiscovery) { return error }
        let (error, values) = shim.copyActionNames(of: handle)
        guard error == .success else { return mapped(error, .actionDiscovery) }
        guard let values else { return failure(.nativeFailure, nil, .actionDiscovery) }
        guard values.count <= maxArrayCount, values.allSatisfy(valid) else { return failure(.limitExceeded, nil, .actionDiscovery) }
        return .value(values)
    }

    func childCount(of handle: AXHandle, context: AXCallContext) -> AXRead<Int> {
        if let error: AXRead<Int> = preparationFailure(handle, context, .childCount) { return error }
        let (error, count) = shim.attributeValueCount(kAXChildrenAttribute as String, of: handle)
        guard error == .success else { return mapped(error, .childCount) }
        guard let count, count >= 0 else { return failure(.nativeFailure, nil, .childCount) }
        return .value(count)
    }

    func child(at index: Int, of handle: AXHandle, context: AXCallContext) -> AXRead<AXHandle> {
        guard index >= 0 else { return .absent }
        if let error: AXRead<AXHandle> = preparationFailure(handle, context, .childRead) { return error }
        let (error, values) = shim.copyAttributeValues(kAXChildrenAttribute as String, from: handle, index: index, count: 1)
        guard error == .success else { return mapped(error, .childRead) }
        guard let first = values?.first else { return .absent }
        guard case .success(.element(let child)) = decode(first) else { return failure(.nativeFailure, nil, .childRead) }
        return .value(child)
    }

    func isAttributeSettable(_ name: String, on handle: AXHandle, context: AXCallContext) -> AXRead<Bool> {
        guard valid(name) else { return failure(.nativeFailure, nil, .attributeDiscovery) }
        if let error: AXRead<Bool> = preparationFailure(handle, context, .attributeDiscovery) { return error }
        let (error, value) = shim.isAttributeSettable(name, on: handle)
        guard error == .success else { return mapped(error, .attributeDiscovery) }
        guard let value else { return failure(.nativeFailure, nil, .attributeDiscovery) }
        return .value(value)
    }

    func performAction(_ name: String, on handle: AXHandle, context: AXCallContext) -> AXRead<Void> {
        guard valid(name) else { return failure(.nativeFailure, nil, .actionInvoke) }
        if let error: AXRead<Void> = preparationFailure(handle, context, .actionInvoke) { return error }
        let error = shim.performAction(name, on: handle)
        return error == .success ? .value(()) : mapped(error, .actionInvoke)
    }

    func setAttribute(_ name: String, value: AXAttributeValue, on handle: AXHandle, context: AXCallContext) -> AXRead<Void> {
        guard valid(name) else { return failure(.nativeFailure, nil, .attributeWrite) }
        if let invalid = invalidWriteValue(value) { return failure(invalid, nil, .attributeWrite) }
        if let error: AXRead<Void> = preparationFailure(handle, context, .attributeWrite) { return error }
        let error = shim.setAttribute(name, value: value, on: handle)
        return error == .success ? .value(()) : mapped(error, .attributeWrite)
    }

    func owns(_ handle: AXHandle, context: AXCallContext) -> AXRead<Bool> {
        if let error: AXRead<Bool> = preparationFailure(handle, context, .ownershipCheck) { return error }
        return .value(shim.owns(handle))
    }

    func isEqual(_ lhs: AXHandle, _ rhs: AXHandle, context: AXCallContext) -> AXRead<Bool> {
        if let error: AXRead<Bool> = preparationFailure(lhs, context, .identityComparison) { return error }
        if let error: AXRead<Bool> = preparationFailure(rhs, context, .identityComparison) { return error }
        return .value(shim.isEqual(lhs, rhs))
    }

    func hitTest(at point: NativeDesktopPoint, context: AXCallContext) -> AXRead<AXHandle> {
        guard let hitTester = shim as? SystemAXHitTestingShim else { return .absent }
        let timeout: Float
        do { timeout = try context.checkpoint() }
        catch let error as NativeDeadlineError { return .failure(AXFailure(kind: error == .cancelled ? .cancelled : .timeout, context: .identityComparison)) }
        catch { return .failure(AXFailure(kind: .nativeFailure, context: .identityComparison)) }
        let (error, handle) = hitTester.element(atDesktopPoint: point, timeoutSeconds: timeout)
        guard error == .success else { return mapped(error, .identityComparison) }
        guard let handle else { return .absent }
        return .value(handle)
    }

    private func decode(_ value: AXShimValue) -> Result<AXAttributeValue, AXFailureKind> {
        if case .elementHandle(let handle) = value { return .success(.element(handle)) }
        if case .handleArray(let handles) = value {
            guard handles.count <= maxArrayCount else { return .failure(.limitExceeded) }
            return .success(.array(handles))
        }
        guard case .cf(let raw) = value else { return .failure(.unsupported) }
        let type = CFGetTypeID(raw)
        if type == CFBooleanGetTypeID() { return .success(.boolean(CFBooleanGetValue((raw as! CFBoolean)))) }
        if type == CFNumberGetTypeID() {
            let number = raw as! CFNumber
            if CFNumberIsFloatType(number) {
                var double = Double.nan
                _ = CFNumberGetValue(number, .float64Type, &double)
                guard double.isFinite else { return .failure(.nativeFailure) }
                return .success(.number(double))
            }
            var integer: Int64 = 0
            guard CFNumberGetValue(number, .sInt64Type, &integer) else { return .failure(.nativeFailure) }
            return .success(.integer(integer))
        }
        if type == CFURLGetTypeID() {
            let string = CFURLGetString((raw as! CFURL)) as String
            guard string.utf8.count <= maxStringBytes else { return .failure(.limitExceeded) }
            return .success(.string(string))
        }
        if type == CFStringGetTypeID() {
            let string = raw as! String
            guard string.utf8.count <= maxStringBytes else { return .failure(.limitExceeded) }
            return .success(.string(string))
        }
        if type == AXUIElementGetTypeID() { return .success(.element(AXHandle(platformObject: raw as AnyObject))) }
        if type == CFArrayGetTypeID() {
            let array = raw as! CFArray
            guard CFArrayGetCount(array) <= maxArrayCount else { return .failure(.limitExceeded) }
            var elements: [AXHandle] = []
            for index in 0..<CFArrayGetCount(array) {
                let item = unsafeBitCast(CFArrayGetValueAtIndex(array, index), to: CFTypeRef.self)
                guard CFGetTypeID(item) == AXUIElementGetTypeID() else { return .failure(.unsupported) }
                elements.append(AXHandle(platformObject: item as AnyObject))
            }
            return .success(.array(elements))
        }
        if type == AXValueGetTypeID() {
            let ax = raw as! AXValue
            switch AXValueGetType(ax) {
            case .cgPoint:
                var p = CGPoint.zero; guard AXValueGetValue(ax, .cgPoint, &p), p.x.isFinite, p.y.isFinite else { return .failure(.nativeFailure) }
                return .success(.point(x: Double(p.x), y: Double(p.y)))
            case .cgSize:
                var s = CGSize.zero; guard AXValueGetValue(ax, .cgSize, &s), s.width.isFinite, s.height.isFinite else { return .failure(.nativeFailure) }
                return .success(.size(width: Double(s.width), height: Double(s.height)))
            case .cfRange:
                var r = CFRange(); guard AXValueGetValue(ax, .cfRange, &r), r.location >= 0, r.length >= 0,
                    r.location <= Int.max, r.length <= Int.max else { return .failure(.nativeFailure) }
                return .success(.range(location: r.location, length: r.length))
            default: return .failure(.unsupported)
            }
        }
        return .failure(.unsupported)
    }

    private func preparationFailure<T>(_ handle: AXHandle, _ context: AXCallContext, _ operation: AXFailureContext) -> AXRead<T>? {
        let timeout: Float
        do {
            timeout = try context.checkpoint()
        } catch let error as NativeDeadlineError {
            let kind: AXFailureKind
            switch error {
            case .cancelled: kind = .cancelled
            case .expired, .timeoutNotRepresentable: kind = .timeout
            case .invalidDuration, .arithmeticOverflow, .invalidTimeoutCap: kind = .nativeFailure
            }
            return failure(kind, nil, operation)
        } catch {
            return failure(.nativeFailure, nil, operation)
        }
        let error = shim.setTimeout(on: handle, seconds: timeout)
        return error == .success ? nil : .failure(failureFor(error, operation))
    }
    private func valid(_ string: String) -> Bool { !string.isEmpty && string.utf8.count <= maxAttributeNameBytes }
    private func invalidWriteValue(_ value: AXAttributeValue) -> AXFailureKind? {
        switch value {
        case .string(let value): return value.utf8.count <= maxStringBytes ? nil : .limitExceeded
        case .number(let value): return value.isFinite ? nil : .nativeFailure
        case .point(let x, let y): return x.isFinite && y.isFinite ? nil : .nativeFailure
        case .size(let width, let height): return width.isFinite && height.isFinite ? nil : .nativeFailure
        case .range(let location, let length): return location >= 0 && length >= 0 ? nil : .nativeFailure
        case .array(let handles): return handles.count <= maxArrayCount ? nil : .limitExceeded
        case .boolean, .integer, .element: return nil
        }
    }
    private func failure<T>(_ kind: AXFailureKind, _ code: Int32?, _ context: AXFailureContext) -> AXRead<T> {
        .failure(AXFailure(kind: kind, nativeCode: code, context: context))
    }
    private func mapped<T>(_ error: AXError, _ context: AXFailureContext) -> AXRead<T> {
        if error == .noValue { return .absent }
        return .failure(failureFor(error, context))
    }
    private func failureFor(_ error: AXError, _ context: AXFailureContext) -> AXFailure {
        let kind: AXFailureKind
        switch error {
        case .attributeUnsupported, .actionUnsupported, .parameterizedAttributeUnsupported: kind = .unsupported
        case .invalidUIElement: kind = .invalidTarget
        case .apiDisabled: kind = .permissionDenied
        case .cannotComplete: kind = .timeout
        case .noValue: kind = .nativeFailure
        default: kind = .nativeFailure
        }
        return AXFailure(kind: kind, nativeCode: Int32(error.rawValue), context: context)
    }
}

private final class ApplicationServicesAXShim: SystemAXShim, SystemAXHitTestingShim {
    private func element(_ handle: AXHandle) -> AXUIElement? {
        guard let object = handle.platformObject,
              CFGetTypeID(object as CFTypeRef) == AXUIElementGetTypeID() else { return nil }
        return (object as! AXUIElement) // guarded by the Core Foundation type ID above
    }

    func element(atDesktopPoint point: NativeDesktopPoint, timeoutSeconds: Float) -> (AXError, AXHandle?) {
        let system = AXUIElementCreateSystemWide()
        let timeoutError = AXUIElementSetMessagingTimeout(system, timeoutSeconds)
        guard timeoutError == .success else { return (timeoutError, nil) }
        var hit: AXUIElement?
        let error = AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &hit)
        guard error == .success, let hit else { return (error, nil) }
        return (.success, AXHandle(platformObject: hit as AnyObject))
    }
    func setTimeout(on handle: AXHandle, seconds: Float) -> AXError {
        guard let element = element(handle) else { return .invalidUIElement }
        return AXUIElementSetMessagingTimeout(element, seconds)
    }
    func copyAttribute(_ name: String, from handle: AXHandle) -> (AXError, AXShimValue?) {
        guard let element = element(handle) else { return (.invalidUIElement, nil) }
        var value: CFTypeRef?; let result = AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return (result, value.map(AXShimValue.cf))
    }
    func copyRawAttribute(_ name: String, from handle: AXHandle) -> (AXError, AXShimValue?) { copyAttribute(name, from: handle) }
    func copyAttributeNames(of handle: AXHandle) -> (AXError, [String]?) {
        guard let element = element(handle) else { return (.invalidUIElement, nil) }
        var values: CFArray?; let result = AXUIElementCopyAttributeNames(element, &values)
        return (result, values.map { array in (0..<CFArrayGetCount(array)).compactMap { i in
            let item = unsafeBitCast(CFArrayGetValueAtIndex(array, i), to: CFTypeRef.self)
            return CFGetTypeID(item) == CFStringGetTypeID() ? (item as! String) : nil
        } })
    }
    func copyActionNames(of handle: AXHandle) -> (AXError, [String]?) {
        guard let element = element(handle) else { return (.invalidUIElement, nil) }
        var values: CFArray?; let result = AXUIElementCopyActionNames(element, &values)
        return (result, values.map { array in (0..<CFArrayGetCount(array)).compactMap { i in
            let item = unsafeBitCast(CFArrayGetValueAtIndex(array, i), to: CFTypeRef.self)
            return CFGetTypeID(item) == CFStringGetTypeID() ? (item as! String) : nil
        } })
    }
    func attributeValueCount(_ name: String, of handle: AXHandle) -> (AXError, Int?) {
        guard let element = element(handle) else { return (.invalidUIElement, nil) }
        var count: CFIndex = 0; let result = AXUIElementGetAttributeValueCount(element, name as CFString, &count)
        return (result, result == .success ? Int(count) : nil)
    }
    func copyAttributeValues(_ name: String, from handle: AXHandle, index: Int, count: Int) -> (AXError, [AXShimValue]?) {
        guard let element = element(handle) else { return (.invalidUIElement, nil) }
        var values: CFArray?; let result = AXUIElementCopyAttributeValues(element, name as CFString, index, count, &values)
        return (result, values.map { array in (0..<CFArrayGetCount(array)).map { i in .cf(unsafeBitCast(CFArrayGetValueAtIndex(array, i), to: CFTypeRef.self)) } })
    }
    func isAttributeSettable(_ name: String, on handle: AXHandle) -> (AXError, Bool?) {
        guard let element = element(handle) else { return (.invalidUIElement, nil) }
        var value: DarwinBoolean = false; let result = AXUIElementIsAttributeSettable(element, name as CFString, &value)
        return (result, result == .success ? value.boolValue : nil)
    }
    func performAction(_ name: String, on handle: AXHandle) -> AXError {
        guard let element = element(handle) else { return .invalidUIElement }
        return AXUIElementPerformAction(element, name as CFString)
    }
    func setAttribute(_ name: String, value: AXAttributeValue, on handle: AXHandle) -> AXError {
        guard let target = element(handle) else { return .invalidUIElement }
        let native: CFTypeRef
        switch value {
        case .string(let v): native = v as CFString
        case .boolean(let v): native = (v ? kCFBooleanTrue : kCFBooleanFalse)
        case .integer(let v): native = CFNumberCreate(nil, .sInt64Type, [v])!
        case .number(let v): guard v.isFinite, let number = CFNumberCreate(nil, .doubleType, [v]) else { return .illegalArgument }; native = number
        case .point(let x, let y): var p = CGPoint(x: x, y: y); guard x.isFinite, y.isFinite, let ax = AXValueCreate(.cgPoint, &p) else { return .illegalArgument }; native = ax
        case .size(let w, let h): var s = CGSize(width: w, height: h); guard w.isFinite, h.isFinite, let ax = AXValueCreate(.cgSize, &s) else { return .illegalArgument }; native = ax
        case .range(let location, let length): var r = CFRange(location: location, length: length); guard location >= 0, length >= 0, let ax = AXValueCreate(.cfRange, &r) else { return .illegalArgument }; native = ax
        case .element(let h): guard let value = element(h) else { return .invalidUIElement }; native = value
        case .array(let handles):
            var values: [AXUIElement] = []
            for handle in handles { guard let value = element(handle) else { return .invalidUIElement }; values.append(value) }
            native = values as CFArray
        }
        return AXUIElementSetAttributeValue(target, name as CFString, native)
    }
    func owns(_ handle: AXHandle) -> Bool { element(handle) != nil }
    func isEqual(_ lhs: AXHandle, _ rhs: AXHandle) -> Bool {
        guard let lhs = element(lhs), let rhs = element(rhs) else { return false }
        return CFEqual(lhs, rhs)
    }
}
