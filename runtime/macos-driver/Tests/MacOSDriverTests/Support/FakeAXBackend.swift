import Foundation
@testable import MacOSDriver

final class FakeAXBackend: AXBackend {
    struct Node {
        var attributes: [String: AXAttributeValue] = [:]
        var settable: Set<String> = []
        var actions: [String] = []
        var children: [String] = []
        var identity: UUID = UUID()
    }
    enum Call: Hashable { case attribute(String,String), attributes(String), actions(String), count(String), child(String,Int), settable(String,String), action(String,String), write(String,String) }
    private(set) var calls: [Call] = []
    private var nodes: [String: Node] = [:]
    private var handles: [ObjectIdentifier: (String, UUID)] = [:]
    private var faults: [Call: AXFailure] = [:]
    private var equalityFailure: AXFailure?
    var onCall: ((Call) -> Void)?
    private let poison: Bool
    private(set) var barrierReached = false
    var barrier: (() -> Void)?

    init(nodes: [String: Node] = [:], poisonUnexpectedCalls: Bool = false) { self.nodes = nodes; poison = poisonUnexpectedCalls }
    func addNode(_ id: String, node: Node = Node()) { nodes[id] = node }
    func handle(_ id: String) -> AXHandle { precondition(nodes[id] != nil); let h = AXHandle(); handles[ObjectIdentifier(h)] = (id, nodes[id]!.identity); return h }
    func updateAttribute(_ name: String, value: AXAttributeValue, node: String) { nodes[node]?.attributes[name] = value }
    func replaceIdentity(of id: String) { nodes[id]?.identity = UUID() }
    func inject(_ failure: AXFailure, for call: Call) { faults[call] = failure }
    func injectEqualityFailure(_ failure: AXFailure?) { equalityFailure = failure }
    private func id(_ handle: AXHandle) -> String { guard let entry = handles[ObjectIdentifier(handle)] else { preconditionFailure("Unexpected foreign AX handle") }; return entry.0 }
    private func enter(_ call: Call) -> AXFailure? {
        calls.append(call); onCall?(call); if let barrier { barrierReached = true; barrier() }
        if let failure = faults[call] { return failure }
        if poison { preconditionFailure("Poison backend received unexpected call: \(call)") }
        return nil
    }
    func copyAttribute(_ name: String, from handle: AXHandle, context: AXCallContext) -> AXRead<AXAttributeValue> { let n=id(handle), c=Call.attribute(n,name); if let f=enter(c){return .failure(f)}; return nodes[n]?.attributes[name].map(AXRead.value) ?? .absent }
    func attributeNames(of handle: AXHandle, context: AXCallContext) -> AXRead<[String]> { let n=id(handle); if let f=enter(.attributes(n)){return .failure(f)}; return .value(Array((nodes[n]?.attributes.keys ?? Dictionary<String,AXAttributeValue>().keys)).sorted()) }
    func actionNames(of handle: AXHandle, context: AXCallContext) -> AXRead<[String]> { let n=id(handle); if let f=enter(.actions(n)){return .failure(f)}; return .value(nodes[n]?.actions ?? []) }
    func childCount(of handle: AXHandle, context: AXCallContext) -> AXRead<Int> { let n=id(handle); if let f=enter(.count(n)){return .failure(f)}; return .value(nodes[n]?.children.count ?? 0) }
    func child(at index: Int, of parent: AXHandle, context: AXCallContext) -> AXRead<AXHandle> { let n=id(parent); if let f=enter(.child(n,index)){return .failure(f)}; guard let children=nodes[n]?.children, children.indices.contains(index) else{return .absent}; return .value(self.handle(children[index])) }
    func isAttributeSettable(_ name: String, on handle: AXHandle, context: AXCallContext) -> AXRead<Bool> { let n=id(handle); if let f=enter(.settable(n,name)){return .failure(f)}; return .value(nodes[n]?.settable.contains(name) ?? false) }
    func performAction(_ name: String, on handle: AXHandle, context: AXCallContext) -> AXRead<Void> { let n=id(handle); if let f=enter(.action(n,name)){return .failure(f)}; return .value(()) }
    func setAttribute(_ name: String, value: AXAttributeValue, on handle: AXHandle, context: AXCallContext) -> AXRead<Void> { let n=id(handle); if let f=enter(.write(n,name)){return .failure(f)}; nodes[n]?.attributes[name]=value; return .value(()) }
    func owns(_ handle: AXHandle, context: AXCallContext) -> AXRead<Bool> { guard let (id,identity)=handles[ObjectIdentifier(handle)] else{return .value(false)}; return .value(nodes[id]?.identity == identity) }
    func isEqual(_ lhs: AXHandle, _ rhs: AXHandle, context: AXCallContext) -> AXRead<Bool> { if let equalityFailure { return .failure(equalityFailure) }; guard let (l,li)=handles[ObjectIdentifier(lhs)],let (r,ri)=handles[ObjectIdentifier(rhs)] else{return .value(false)}; return .value(l == r && li == ri && nodes[l]?.identity == li) }
}
