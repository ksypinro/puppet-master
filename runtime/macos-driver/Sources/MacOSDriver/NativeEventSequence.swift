import CoreGraphics
import Foundation

enum NativeEventKind: String, Codable, Sendable {
    case pointerMove, pointerDrag, pointerDown, pointerUp, keyDown, keyUp, wheel
}
enum NativeEventButton: String, Codable, Sendable, Hashable { case left, right, center }
enum NativeEventPlan: String, Codable, Sendable { case noStateChange, possiblePress, possibleFocus, possibleSelection, possibleText, possibleScroll }
enum NativeEmissionFailure: Error, Equatable { case invalidSequence, stalePermit, expired, cancelled, emitterUnavailable, partial }

struct NativeEventUnit: Codable, Sendable, Equatable {
    let actionID: String
    let ordinal: Int
    let kind: NativeEventKind
    let point: NativeDesktopPoint?
    let button: NativeEventButton?
    let virtualKey: UInt16?
    let modifierFlags: UInt64
    let wheelDelta: Int32?
    let plan: NativeEventPlan
    let wheelAxis: NativeScrollAxis?
    let clickState: Int?

    init(actionID: String, ordinal: Int, kind: NativeEventKind, point: NativeDesktopPoint?,
         button: NativeEventButton?, virtualKey: UInt16?, modifierFlags: UInt64,
         wheelDelta: Int32?, plan: NativeEventPlan, wheelAxis: NativeScrollAxis? = nil, clickState: Int? = nil) {
        self.actionID = actionID; self.ordinal = ordinal; self.kind = kind; self.point = point
        self.button = button; self.virtualKey = virtualKey; self.modifierFlags = modifierFlags
        self.wheelDelta = wheelDelta; self.plan = plan; self.wheelAxis = wheelAxis; self.clickState = clickState
    }
}

struct NativeEventSequence: Codable, Sendable, Equatable {
    let actionID: String
    let workerEpoch: UInt64
    let deadlineNanoseconds: UInt64
    let units: [NativeEventUnit]
    let interUnitDelayNanoseconds: UInt64

    init(actionID: String, workerEpoch: UInt64, deadlineNanoseconds: UInt64,
         units: [NativeEventUnit], interUnitDelayNanoseconds: UInt64 = 0) throws {
        guard !actionID.isEmpty, actionID.utf8.count <= 128, workerEpoch > 0,
              deadlineNanoseconds > 0, !units.isEmpty, units.count <= 64,
              interUnitDelayNanoseconds <= 1_000_000_000,
              interUnitDelayNanoseconds.multipliedReportingOverflow(by: UInt64(units.count)).overflow == false,
              interUnitDelayNanoseconds * UInt64(units.count) <= 5_000_000_000 else {
            throw NativeEmissionFailure.invalidSequence
        }
        var heldButtons = Set<NativeEventButton>()
        var heldKeys = Set<UInt16>()
        for (index, unit) in units.enumerated() {
            guard unit.actionID == actionID, unit.ordinal == index,
                  unit.modifierFlags & ~UInt64(0x001e_0000) == 0,
                  unit.point.map({ $0.x.isFinite && $0.y.isFinite }) ?? true,
                  unit.clickState.map({ (1...2).contains($0) && (unit.kind == .pointerDown || unit.kind == .pointerUp) }) ?? true else { throw NativeEmissionFailure.invalidSequence }
            switch unit.kind {
            case .pointerMove:
                guard unit.point != nil, unit.button == nil, unit.virtualKey == nil,
                      unit.wheelDelta == nil, unit.wheelAxis == nil else { throw NativeEmissionFailure.invalidSequence }
            case .pointerDrag:
                guard let button = unit.button, heldButtons.contains(button), unit.point != nil,
                      unit.virtualKey == nil, unit.wheelDelta == nil, unit.wheelAxis == nil else { throw NativeEmissionFailure.invalidSequence }
            case .pointerDown:
                guard let button = unit.button, unit.point != nil, unit.virtualKey == nil,
                      unit.wheelDelta == nil, unit.wheelAxis == nil,
                      heldButtons.insert(button).inserted else { throw NativeEmissionFailure.invalidSequence }
            case .pointerUp:
                guard let button = unit.button, unit.point != nil, unit.virtualKey == nil,
                      unit.wheelDelta == nil, unit.wheelAxis == nil,
                      heldButtons.remove(button) != nil else { throw NativeEmissionFailure.invalidSequence }
            case .keyDown:
                guard let key = unit.virtualKey, key <= 127, unit.point == nil, unit.button == nil,
                      unit.wheelDelta == nil, unit.wheelAxis == nil,
                      heldKeys.insert(key).inserted else { throw NativeEmissionFailure.invalidSequence }
            case .keyUp:
                guard let key = unit.virtualKey, unit.point == nil, unit.button == nil,
                      unit.wheelDelta == nil, unit.wheelAxis == nil,
                      heldKeys.remove(key) != nil else { throw NativeEmissionFailure.invalidSequence }
            case .wheel:
                guard unit.point != nil, let delta = unit.wheelDelta, delta != 0, abs(Int64(delta)) <= 120, unit.wheelAxis != nil,
                      unit.button == nil, unit.virtualKey == nil else { throw NativeEmissionFailure.invalidSequence }
            }
        }
        guard heldButtons.isEmpty, heldKeys.isEmpty else { throw NativeEmissionFailure.invalidSequence }
        self.actionID = actionID; self.workerEpoch = workerEpoch; self.deadlineNanoseconds = deadlineNanoseconds
        self.units = units; self.interUnitDelayNanoseconds = interUnitDelayNanoseconds
    }
    private enum CodingKeys: String, CodingKey {
        case actionID, workerEpoch, deadlineNanoseconds, units, interUnitDelayNanoseconds
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(actionID: values.decode(String.self, forKey: .actionID),
            workerEpoch: values.decode(UInt64.self, forKey: .workerEpoch),
            deadlineNanoseconds: values.decode(UInt64.self, forKey: .deadlineNanoseconds),
            units: values.decode([NativeEventUnit].self, forKey: .units),
            interUnitDelayNanoseconds: values.decode(UInt64.self, forKey: .interUnitDelayNanoseconds))
    }

    func validate() throws {
        _ = try Self(actionID: actionID, workerEpoch: workerEpoch, deadlineNanoseconds: deadlineNanoseconds,
            units: units, interUnitDelayNanoseconds: interUnitDelayNanoseconds)
    }
}

struct NativeEventEmissionReceipt: Codable, Sendable, Equatable {
    let actionID: String
    let ordinal: Int
    let kind: NativeEventKind
    let emittedAtMonotonicNS: UInt64
    let emitted: Bool
    let applicationEffect: String
    enum CodingKeys: String, CodingKey {
        case actionID = "action_id", ordinal, kind
        case emittedAtMonotonicNS = "emitted_at_monotonic_ns"
        case emitted, applicationEffect = "application_effect"
    }
}

protocol NativeEventUnitEmitter: Sendable {
    func emit(_ unit: NativeEventUnit) throws -> NativeEventEmissionReceipt
}

final class NativeRecordingEventEmitter: NativeEventUnitEmitter, @unchecked Sendable {
    private let lock = NSLock()
    private let clock: NativeMonotonicClock
    private var recorded: [NativeEventUnit] = []
    init(clock: NativeMonotonicClock = SystemNativeClock()) { self.clock = clock }
    func emit(_ unit: NativeEventUnit) throws -> NativeEventEmissionReceipt {
        lock.lock(); recorded.append(unit); lock.unlock()
        return NativeEventEmissionReceipt(actionID: unit.actionID, ordinal: unit.ordinal, kind: unit.kind,
            emittedAtMonotonicNS: clock.nowNanoseconds, emitted: true, applicationEffect: "unknown")
    }
    var units: [NativeEventUnit] { lock.lock(); defer { lock.unlock() }; return recorded }
}

/// Real CoreGraphics emitter. G03 will move the only production instance into the independent
/// input watchdog; this type is not connected to any public route in this module.
final class CGEventEmitter: NativeEventUnitEmitter, @unchecked Sendable {
    private let clock: NativeMonotonicClock
    init(clock: NativeMonotonicClock = SystemNativeClock()) { self.clock = clock }

    func emit(_ unit: NativeEventUnit) throws -> NativeEventEmissionReceipt {
        guard CGPreflightPostEventAccess() else { throw NativeEmissionFailure.emitterUnavailable }
        let event = try Self.makeEvent(unit)
        event.post(tap: .cghidEventTap)
        return NativeEventEmissionReceipt(actionID: unit.actionID, ordinal: unit.ordinal, kind: unit.kind,
            emittedAtMonotonicNS: clock.nowNanoseconds, emitted: true, applicationEffect: "unknown")
    }

    /// Event construction is inspectable without posting input to the desktop.
    static func makeEvent(_ unit: NativeEventUnit) throws -> CGEvent {
        let event: CGEvent?
        switch unit.kind {
        case .pointerMove, .pointerDrag, .pointerDown, .pointerUp:
            guard let point = unit.point else { throw NativeEmissionFailure.invalidSequence }
            let position = CGPoint(x: point.x, y: point.y)
            let type: CGEventType
            let button: CGMouseButton
            switch (unit.kind, unit.button) {
            case (.pointerMove, _): type = .mouseMoved; button = .left
            case (.pointerDrag, .left): type = .leftMouseDragged; button = .left
            case (.pointerDrag, .right): type = .rightMouseDragged; button = .right
            case (.pointerDrag, .center): type = .otherMouseDragged; button = .center
            case (.pointerDown, .left): type = .leftMouseDown; button = .left
            case (.pointerUp, .left): type = .leftMouseUp; button = .left
            case (.pointerDown, .right): type = .rightMouseDown; button = .right
            case (.pointerUp, .right): type = .rightMouseUp; button = .right
            case (.pointerDown, .center): type = .otherMouseDown; button = .center
            case (.pointerUp, .center): type = .otherMouseUp; button = .center
            default: throw NativeEmissionFailure.invalidSequence
            }
            event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: position, mouseButton: button)
        case .keyDown, .keyUp:
            guard let key = unit.virtualKey else { throw NativeEmissionFailure.invalidSequence }
            event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: unit.kind == .keyDown)
        case .wheel:
            guard let delta = unit.wheelDelta, let axis = unit.wheelAxis else { throw NativeEmissionFailure.invalidSequence }
            event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: axis == .vertical ? 1 : 2,
                wheel1: axis == .vertical ? delta : 0, wheel2: axis == .horizontal ? delta : 0, wheel3: 0)
        }
        guard let event else { throw NativeEmissionFailure.emitterUnavailable }
        event.flags = CGEventFlags(rawValue: unit.modifierFlags)
        if unit.kind == .pointerDown || unit.kind == .pointerUp {
            event.setIntegerValueField(.mouseEventClickState, value: Int64(unit.clickState ?? 1))
        }
        return event
    }
}

struct NativeEventSequenceResult: Codable, Sendable, Equatable {
    let actionID: String
    let emittedPrefix: [NativeEventEmissionReceipt]
    let stoppedBy: String?
    let applicationEffect: String
}

final class NativeEventSequenceExecutor {
    private let laneLock = NSLock()
    private var consumedPermits = Set<String>()
    private let clock: NativeMonotonicClock
    private let sleep: (UInt64) -> Void
    init(clock: NativeMonotonicClock = SystemNativeClock(), sleep: @escaping (UInt64) -> Void = { ns in
        Thread.sleep(forTimeInterval: Double(ns) / 1_000_000_000)
    }) { self.clock = clock; self.sleep = sleep }

    func execute(_ sequence: NativeEventSequence, permit: NativeDispatchPermit,
                 emitter: NativeEventUnitEmitter, cancellation: NativeCancellationToken) -> NativeEventSequenceResult {
        laneLock.lock(); defer { laneLock.unlock() }
        guard (try? sequence.validate()) != nil else {
            return NativeEventSequenceResult(actionID: sequence.actionID, emittedPrefix: [], stoppedBy: "invalid_sequence", applicationEffect: "unknown")
        }
        guard sequence.actionID == permit.actionID, sequence.workerEpoch == permit.workerEpoch,
              sequence.deadlineNanoseconds == permit.deadlineNanoseconds else {
            return NativeEventSequenceResult(actionID: sequence.actionID, emittedPrefix: [], stoppedBy: "stale_permit", applicationEffect: "unknown")
        }
        guard !permit.permitID.isEmpty, !permit.leaseEpoch.isEmpty, permit.requestFingerprint.count == 64,
              consumedPermits.count < 4096, consumedPermits.insert(permit.permitID).inserted else {
            return NativeEventSequenceResult(actionID: sequence.actionID, emittedPrefix: [], stoppedBy: "invalid_or_consumed_permit", applicationEffect: "unknown")
        }
        var prefix: [NativeEventEmissionReceipt] = []
        for (index, unit) in sequence.units.enumerated() {
            if cancellation.isCancelled { return NativeEventSequenceResult(actionID: sequence.actionID, emittedPrefix: prefix, stoppedBy: "cancelled", applicationEffect: "unknown") }
            if clock.nowNanoseconds >= sequence.deadlineNanoseconds { return NativeEventSequenceResult(actionID: sequence.actionID, emittedPrefix: prefix, stoppedBy: "deadline", applicationEffect: "unknown") }
            do {
                let receipt = try emitter.emit(unit)
                guard receipt.emitted, receipt.actionID == unit.actionID, receipt.ordinal == unit.ordinal,
                      receipt.kind == unit.kind, receipt.applicationEffect == "unknown" else { throw NativeEmissionFailure.partial }
                prefix.append(receipt)
            }
            catch { return NativeEventSequenceResult(actionID: sequence.actionID, emittedPrefix: prefix, stoppedBy: "emitter_failure", applicationEffect: "unknown") }
            if index + 1 < sequence.units.count, sequence.interUnitDelayNanoseconds > 0 {
                if cancellation.isCancelled { return NativeEventSequenceResult(actionID: sequence.actionID, emittedPrefix: prefix, stoppedBy: "cancelled", applicationEffect: "unknown") }
                let remaining = sequence.deadlineNanoseconds > clock.nowNanoseconds ? sequence.deadlineNanoseconds - clock.nowNanoseconds : 0
                guard remaining > 0 else { return NativeEventSequenceResult(actionID: sequence.actionID, emittedPrefix: prefix, stoppedBy: "deadline", applicationEffect: "unknown") }
                sleep(min(remaining, sequence.interUnitDelayNanoseconds))
            }
        }
        return NativeEventSequenceResult(actionID: sequence.actionID, emittedPrefix: prefix, stoppedBy: nil, applicationEffect: "unknown")
    }
}
