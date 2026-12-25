import Foundation

/// An opaque reference meaningful only on the serial AX worker that created it.
/// It intentionally has no Codable or Sendable conformance and must never cross IPC.
final class AXHandle {
    let platformObject: AnyObject?
    init() { platformObject = nil }
    init(platformObject: AnyObject) { self.platformObject = platformObject }
}

enum AXAttributeValue: Equatable {
    case string(String), boolean(Bool), integer(Int64), number(Double)
    case point(x: Double, y: Double), size(width: Double, height: Double), range(location: Int, length: Int)
    case element(AXHandle), array([AXHandle])

    static func == (lhs: AXAttributeValue, rhs: AXAttributeValue) -> Bool {
        switch (lhs, rhs) {
        case let (.string(a), .string(b)): return a.utf16.elementsEqual(b.utf16)
        case let (.boolean(a), .boolean(b)): return a == b
        case let (.integer(a), .integer(b)): return a == b
        case let (.number(a), .number(b)): return a == b
        case let (.point(x1,y1), .point(x2,y2)): return x1 == x2 && y1 == y2
        case let (.size(w1,h1), .size(w2,h2)): return w1 == w2 && h1 == h2
        case let (.range(l1,n1), .range(l2,n2)): return l1 == l2 && n1 == n2
        case let (.element(a), .element(b)): return a === b
        case let (.array(a), .array(b)): return a.count == b.count && zip(a,b).allSatisfy { $0 === $1 }
        default: return false
        }
    }
}

enum AXRead<Value> {
    case value(Value)
    case absent
    case failure(AXFailure)
}

enum AXFailureKind: String, Equatable, Error { case unsupported, invalidTarget, permissionDenied, timeout, cancelled, limitExceeded, nativeFailure }
enum AXFailureContext: String, Equatable {
    case attributeRead = "attribute_read", attributeWrite = "attribute_write"
    case attributeDiscovery = "attribute_discovery", actionDiscovery = "action_discovery"
    case childCount = "child_count", childRead = "child_read", actionInvoke = "action_invoke"
    case ownershipCheck = "ownership_check", identityComparison = "identity_comparison"
}

/// Per-operation budget and cancellation epoch. AX work remains worker confined.
struct AXCallContext {
    let deadline: NativeDeadline
    let cancellation: NativeCancellationGenerationSource
    let expectedGeneration: NativeCancellationGeneration
    let token: NativeCancellationToken?
    let perCallCapNanoseconds: UInt64

    func checkpoint() throws -> Float {
        try deadline.checkpoint(cancellation: cancellation, expectedGeneration: expectedGeneration, token: token)
            .callTimeoutSeconds(capNanoseconds: perCallCapNanoseconds)
    }
}

/// Context is a fixed safe operation label, never caller-supplied text or an attribute value.
struct AXFailure: Equatable {
    let kind: AXFailureKind
    let nativeCode: Int32?
    let context: AXFailureContext
    init(kind: AXFailureKind, nativeCode: Int32? = nil, context: AXFailureContext) {
        self.kind = kind; self.nativeCode = nativeCode
        self.context = context
    }
}

protocol AXBackend: AnyObject {
    /// Every call and every AXHandle use is confined to one serial worker executor.
    func copyAttribute(_ name: String, from handle: AXHandle, context: AXCallContext) -> AXRead<AXAttributeValue>
    func attributeNames(of handle: AXHandle, context: AXCallContext) -> AXRead<[String]>
    func actionNames(of handle: AXHandle, context: AXCallContext) -> AXRead<[String]>
    func childCount(of handle: AXHandle, context: AXCallContext) -> AXRead<Int>
    func child(at index: Int, of handle: AXHandle, context: AXCallContext) -> AXRead<AXHandle>
    func isAttributeSettable(_ name: String, on handle: AXHandle, context: AXCallContext) -> AXRead<Bool>
    func performAction(_ name: String, on handle: AXHandle, context: AXCallContext) -> AXRead<Void>
    func setAttribute(_ name: String, value: AXAttributeValue, on handle: AXHandle, context: AXCallContext) -> AXRead<Void>
    func owns(_ handle: AXHandle, context: AXCallContext) -> AXRead<Bool>
    func isEqual(_ lhs: AXHandle, _ rhs: AXHandle, context: AXCallContext) -> AXRead<Bool>
}
