import Foundation

/// Fresh exact receiver proof from the worker. Layout identity is included for audit even
/// though the supported names below map to physical macOS virtual key codes.
struct NativeKeyboardPreparation: Sendable {
    let target: NativeTargetRef
    let window: NativeTargetRef
    let processGeneration: String
    let focusedReceiver: NativeTargetRef
    let frontmost: Bool
    let preparedAtMonotonicNS: UInt64
    let keyboardLayoutID: String?
}

enum NativeKeyActionError: Error, Equatable {
    case unsupportedKey, unsupportedModifier, focusMismatch, stalePreparation, authorizationRequired
}

enum NativeKeyActionPlanner {
    private struct KeySpec { let code: UInt16; let logicalText: Bool }
    private static let keyCodes: [String: KeySpec] = [
        "return": KeySpec(code: 36, logicalText: false),
        "escape": KeySpec(code: 53, logicalText: false),
        "tab": KeySpec(code: 48, logicalText: false),
        "left": KeySpec(code: 123, logicalText: false),
        "right": KeySpec(code: 124, logicalText: false),
        "down": KeySpec(code: 125, logicalText: false),
        "up": KeySpec(code: 126, logicalText: false),
        "delete": KeySpec(code: 117, logicalText: false),
        "backspace": KeySpec(code: 51, logicalText: false),
        "space": KeySpec(code: 49, logicalText: false)
    ]
    private static let modifierOrder: [(name: String, code: UInt16, flag: UInt64)] = [
        ("command", 55, 0x0010_0000), ("shift", 56, 0x0002_0000),
        ("option", 58, 0x0008_0000), ("control", 59, 0x0004_0000)
    ]

    private static func keySpec(_ name: String) -> KeySpec? {
        if let named = keyCodes[name] { return named }
        if name.hasPrefix("physical:"), let code = UInt16(name.dropFirst(9)), code <= 127 {
            return KeySpec(code: code, logicalText: false)
        }
        return nil
    }

    static func sequence(action: NativeActionPayload, preparation: NativeKeyboardPreparation,
                         permit: NativeDispatchPermit, lease: NativeInputLeaseAuthority,
                         nowNanoseconds: UInt64) throws -> NativeEventSequence {
        guard action.kind == .key || action.kind == .hotkey, let keyName = action.key?.lowercased(),
              let key = keySpec(keyName) else { throw NativeKeyActionError.unsupportedKey }
        guard lease.canDispatch, action.delivery.delivery == .foregroundInput,
              action.delivery.allowForeground else { throw NativeKeyActionError.authorizationRequired }
        guard preparation.frontmost, preparation.target == action.ref,
              preparation.focusedReceiver == preparation.target,
              preparation.window.elementToken == action.ref.windowToken,
              preparation.window.processGeneration == preparation.processGeneration,
              preparation.processGeneration == action.ref.processGeneration,
              preparation.preparedAtMonotonicNS <= nowNanoseconds,
              nowNanoseconds - preparation.preparedAtMonotonicNS <= 100_000_000,
              action.ref.expiresAtMonotonicNS > nowNanoseconds,
              !permit.actionID.isEmpty, permit.workerEpoch > 0,
              permit.leaseEpoch == lease.leaseEpoch,
              permit.requestFingerprint.utf8.count == 64,
              permit.deadlineNanoseconds > nowNanoseconds else { throw NativeKeyActionError.focusMismatch }
        let requested = action.kind == .hotkey ? (action.modifiers ?? []) : []
        guard Set(requested).count == requested.count,
              requested.allSatisfy({ name in modifierOrder.contains(where: { $0.name == name }) }) else {
            throw NativeKeyActionError.unsupportedModifier
        }
        if key.logicalText && preparation.keyboardLayoutID == nil { throw NativeKeyActionError.stalePreparation }
        let modifiers = modifierOrder.filter { requested.contains($0.name) }
        let flags = modifiers.reduce(UInt64(0)) { $0 | $1.flag }
        var units: [NativeEventUnit] = []
        func append(_ kind: NativeEventKind, _ code: UInt16, _ currentFlags: UInt64) {
            units.append(NativeEventUnit(actionID: permit.actionID, ordinal: units.count, kind: kind,
                point: nil, button: nil, virtualKey: code, modifierFlags: currentFlags,
                wheelDelta: nil, plan: .possiblePress))
        }
        var heldFlags: UInt64 = 0
        for modifier in modifiers {
            heldFlags |= modifier.flag
            append(.keyDown, modifier.code, heldFlags)
        }
        append(.keyDown, key.code, flags)
        append(.keyUp, key.code, flags)
        for modifier in modifiers.reversed() {
            heldFlags &= ~modifier.flag
            append(.keyUp, modifier.code, heldFlags)
        }
        return try NativeEventSequence(actionID: permit.actionID, workerEpoch: permit.workerEpoch,
            deadlineNanoseconds: permit.deadlineNanoseconds, units: units)
    }
}
