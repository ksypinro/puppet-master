import Foundation
@testable import MacOSDriver

struct FakeInputLease: NativeInputLeaseAuthority { let leaseEpoch = "lease"; let canDispatch = true }
struct FakePhysicalUp: NativePhysicalInputState {
    func isKeyDown(_ key: UInt16) -> Bool? { false }
    func isButtonDown(_ button: NativeEventButton) -> Bool? { false }
}
final class NativeInputPlanFixture {
    let rig: NativeSemanticFixture
    let window: NativeTargetRef
    let permit: NativeDispatchPermit
    init(_ shim: SemanticActionShim = SemanticActionShim()) throws {
        rig = try NativeSemanticFixture(shim)
        rig.service.generation = 1
        rig.shim.focused = true; rig.shim.receiver = rig.shim.target
        rig.service.inputDisplayFramesProvider = { [NativeRect(x: 0, y: 0, width: 500, height: 100)!] }
        window = try rig.registry.reference(for: rig.ref.windowToken, authority: rig.authority)
        permit = .init(permitID: UUID().uuidString, actionID: "action", requestFingerprint: String(repeating: "a", count: 64),
            leaseEpoch: "lease", workerEpoch: 1, deadlineNanoseconds: DispatchTime.now().uptimeNanoseconds + 5_000_000_000)
    }
    func action(_ kind: String, _ fields: [String: Any] = [:]) throws -> NativeActionPayload {
        let payload: [String: Any] = ["kind": kind, "ref": try JSONSerialization.jsonObject(with: JSONEncoder().encode(rig.ref)),
            "idempotency_key": "key", "timeout_ms": 1000, "delivery": ["delivery": "foreground_input", "allow_foreground": true]].merging(fields) { _, new in new }
        return try JSONDecoder().decode(NativeActionPayload.self, from: JSONSerialization.data(withJSONObject: payload))
    }
    var geometry: [String: Any] { ["coordinate_space": "desktop_points_top_left", "x": 210, "y": 20, "geometry_generation": 1] }
    func prepare(_ action: NativeActionPayload) throws -> NativePreparedInput {
        try rig.service.prepareInput(.init(permit: permit, action: action), cancellation: FakeCancellationToken())
    }
}
