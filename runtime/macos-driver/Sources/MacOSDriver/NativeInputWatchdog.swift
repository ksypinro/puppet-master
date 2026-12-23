import CoreGraphics
import Foundation

protocol NativePhysicalInputState: Sendable {
    func isKeyDown(_ virtualKey: UInt16) -> Bool?
    func isButtonDown(_ button: NativeEventButton) -> Bool?
}

struct SystemNativePhysicalInputState: NativePhysicalInputState {
    func isKeyDown(_ virtualKey: UInt16) -> Bool? {
        CGEventSource.keyState(.hidSystemState, key: CGKeyCode(virtualKey))
    }

    func isButtonDown(_ button: NativeEventButton) -> Bool? {
        let cgButton: CGMouseButton
        switch button {
        case .left: cgButton = .left
        case .right: cgButton = .right
        case .center: cgButton = .center
        }
        return CGEventSource.buttonState(.hidSystemState, button: cgButton)
    }
}

enum NativeWatchdogError: Error, Equatable {
    case physicalInputHeld, physicalStateUnknown, ledgerUnavailable, stalePermit
}

struct NativeWatchdogSequenceResult: Codable, Sendable, Equatable {
    let actionID: String
    let emittedPrefix: [NativeEventEmissionReceipt]
    let cleanupReceipts: [NativeEventEmissionReceipt]
    let stoppedBy: String?
    let cleanupComplete: Bool
    let unresolvedOwnershipCount: Int
    let applicationEffect: String
    enum CodingKeys: String, CodingKey {
        case actionID = "action_id", emittedPrefix = "emitted_prefix", cleanupReceipts = "cleanup_receipts"
        case stoppedBy = "stopped_by", cleanupComplete = "cleanup_complete"
        case unresolvedOwnershipCount = "unresolved_ownership_count", applicationEffect = "application_effect"
    }

    /// Validate the independent process reply before treating any prefix as known.
    /// Event emission never establishes application acceptance.
    func validateExecution(for sequence: NativeEventSequence) throws {
        guard actionID == sequence.actionID, applicationEffect == "unknown",
              emittedPrefix.count <= sequence.units.count,
              zip(emittedPrefix, sequence.units).allSatisfy({ receipt, unit in
                  receipt.emitted && receipt.actionID == actionID && receipt.ordinal == unit.ordinal
                      && receipt.kind == unit.kind && receipt.emittedAtMonotonicNS > 0
                      && receipt.applicationEffect == "unknown"
              }), validCleanupReceipts,
              stoppedBy != "emission_acknowledgement_lost" || emittedPrefix.count < sequence.units.count,
              stoppedBy != nil || (emittedPrefix.count == sequence.units.count && cleanupComplete) else {
            throw NativeEmissionFailure.partial
        }
    }

    func validateShutdown() throws {
        guard actionID == "recovery", applicationEffect == "unknown", emittedPrefix.isEmpty,
              validCleanupReceipts, (stoppedBy == nil) == cleanupComplete else {
            throw NativeEmissionFailure.partial
        }
    }

    private var validCleanupReceipts: Bool {
        (0...64).contains(unresolvedOwnershipCount) && (!cleanupComplete || unresolvedOwnershipCount == 0)
            && cleanupReceipts.count <= 64 && cleanupReceipts.allSatisfy {
                $0.emitted && !$0.actionID.isEmpty && $0.actionID.utf8.count <= 128 && $0.ordinal == Int.max
                    && ($0.kind == .keyUp || $0.kind == .pointerUp) && $0.emittedAtMonotonicNS > 0
                    && $0.applicationEffect == "unknown"
            }
    }
}

/// Owns the production emitter, the durable held-input ledger, and cleanup attempts.
/// A future process/IPC adapter must keep this object exclusively inside its watchdog
/// process; the AX worker and public CLI must never instantiate its real emitter.
final class NativeInputWatchdog: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private let maximumConsumedPermits = 4_096
    private var consumedPermitIDs = Set<String>()
    private let clock: NativeMonotonicClock
    private let ledger: NativeHeldInputLedger
    private let physical: NativePhysicalInputState
    private let emitter: NativeEventUnitEmitter

    init(ledger: NativeHeldInputLedger, clock: NativeMonotonicClock = SystemNativeClock(),
         physical: NativePhysicalInputState = SystemNativePhysicalInputState(),
         emitter: NativeEventUnitEmitter = CGEventEmitter()) {
        self.ledger = ledger; self.clock = clock; self.physical = physical; self.emitter = emitter
    }

    func execute(_ sequence: NativeEventSequence, permit: NativeDispatchPermit,
                 cancellation: NativeCancellationToken,
                 beforeUnit: ((NativeEventUnit) throws -> Void)? = nil) -> NativeWatchdogSequenceResult {
        lock.lock(); defer { lock.unlock() }
        guard (try? sequence.validate()) != nil else { return result(sequence.actionID, [], [], "invalid_sequence") }
        guard sequence.actionID == permit.actionID, sequence.workerEpoch == permit.workerEpoch,
              sequence.deadlineNanoseconds == permit.deadlineNanoseconds,
              sequence.deadlineNanoseconds > clock.nowNanoseconds,
              !permit.permitID.isEmpty, permit.permitID.utf8.count <= 128,
              !permit.leaseEpoch.isEmpty, permit.leaseEpoch.utf8.count <= 128,
              permit.workerEpoch > 0,
              permit.requestFingerprint.utf8.count == 64,
              permit.requestFingerprint.utf8.allSatisfy({
                  ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102)
              }) else {
            return result(sequence.actionID, [], [], "stale_or_expired_permit")
        }
        guard let previous = try? ledger.snapshot(), !previous.unresolved, previous.entries.isEmpty else {
            return result(sequence.actionID, [], [], "owned_input_recovery_required")
        }
        guard !consumedPermitIDs.contains(permit.permitID) else {
            return result(sequence.actionID, [], [], "duplicate_permit")
        }
        guard consumedPermitIDs.count < maximumConsumedPermits else {
            return result(sequence.actionID, [], [], "permit_capacity_exhausted")
        }
        // Burn before the first possible side effect; a failed or lost response cannot replay it.
        consumedPermitIDs.insert(permit.permitID)
        var emitted: [NativeEventEmissionReceipt] = []
        for (index, unit) in sequence.units.enumerated() {
            if cancellation.isCancelled { return stopAndCleanup(sequence, emitted, "cancelled") }
            if clock.nowNanoseconds >= sequence.deadlineNanoseconds { return stopAndCleanup(sequence, emitted, "deadline") }

            var emissionAttempted = false
            do {
                try beforeUnit?(unit)
                try ensureNoForeignHeldInput()
                if cancellation.isCancelled { return stopAndCleanup(sequence, emitted, "cancelled") }
                if clock.nowNanoseconds >= sequence.deadlineNanoseconds { return stopAndCleanup(sequence, emitted, "deadline") }
                if let down = heldInput(forDown: unit) {
                    try ensurePhysicallyUp(down)
                    try ledger.prepare(NativeHeldInputRecord(actionID: sequence.actionID,
                        workerEpoch: sequence.workerEpoch, input: down,
                        pointerPosition: unit.point, preparedAtMonotonicNS: clock.nowNanoseconds))
                }
                if cancellation.isCancelled { return stopAndCleanup(sequence, emitted, "cancelled") }
                if clock.nowNanoseconds >= sequence.deadlineNanoseconds { return stopAndCleanup(sequence, emitted, "deadline") }
                emissionAttempted = true
                let receipt = try emitter.emit(unit)
                guard receipt.emitted, receipt.actionID == unit.actionID,
                      receipt.ordinal == unit.ordinal, receipt.kind == unit.kind, receipt.applicationEffect == "unknown" else {
                    throw NativeEmissionFailure.partial
                }
                emitted.append(receipt)
                emissionAttempted = false
                if let released = heldInput(forUp: unit) {
                    try ledger.confirmReleased(actionID: sequence.actionID, workerEpoch: sequence.workerEpoch, input: released)
                }
                try NativeFaultHooks.pause("after_unit_\(unit.ordinal)", actionID: sequence.actionID)
            } catch {
                return stopAndCleanup(sequence, emitted, emissionAttempted ? "emission_acknowledgement_lost" :
                    error is NativeWatchdogError ? "input_state_unavailable" : "emitter_or_ledger_failure")
            }

            if index + 1 < sequence.units.count, sequence.interUnitDelayNanoseconds > 0 {
                let remaining = sequence.deadlineNanoseconds > clock.nowNanoseconds ? sequence.deadlineNanoseconds - clock.nowNanoseconds : 0
                guard remaining > 0 else { return stopAndCleanup(sequence, emitted, "deadline") }
                let end = clock.nowNanoseconds + min(remaining, sequence.interUnitDelayNanoseconds)
                while clock.nowNanoseconds < end {
                    if cancellation.isCancelled { return stopAndCleanup(sequence, emitted, "cancelled") }
                    let now = clock.nowNanoseconds
                    if now >= end { break }
                    Thread.sleep(forTimeInterval: Double(min(10_000_000, end - now)) / 1_000_000_000)
                }
            }
        }
        do {
            let remaining = try ledger.snapshot().entries.filter { $0.actionID == sequence.actionID }
            guard remaining.isEmpty else { return stopAndCleanup(sequence, emitted, "unreleased_owned_input") }
            try ledger.markResolved()
        } catch { return stopAndCleanup(sequence, emitted, "ledger_unavailable") }
        return result(sequence.actionID, emitted, [], nil)
    }

    /// Called by the independent process after its parent channel closes or startup finds
    /// previous ownership. It never clears an entry unless a matching up was emitted.
    func releaseOwnedInputs() -> NativeWatchdogSequenceResult {
        lock.lock(); defer { lock.unlock() }
        let snapshot: NativeHeldInputLedgerSnapshot
        do { snapshot = try ledger.snapshot() }
        catch { return result("recovery", [], [], "ledger_unavailable") }
        var receipts: [NativeEventEmissionReceipt] = []
        var releaseFailed = false
        for record in snapshot.entries.reversed() {
            let unit = releaseUnit(record)
            do {
                let receipt = try emitter.emit(unit)
                guard receipt.emitted, receipt.actionID == unit.actionID,
                      receipt.ordinal == unit.ordinal, receipt.kind == unit.kind, receipt.applicationEffect == "unknown" else { throw NativeEmissionFailure.partial }
                receipts.append(receipt)
                try ledger.confirmReleased(actionID: record.actionID, workerEpoch: record.workerEpoch, input: record.input)
            } catch {
                releaseFailed = true
                try? ledger.markUnresolved()
                // Attempt every known owned release even if a previous ledger write failed.
                continue
            }
        }
        if releaseFailed { return result("recovery", [], receipts, "release_failed") }
        do { try ledger.markResolved() }
        catch { return result("recovery", [], receipts, "resolution_persist_failed") }
        return result("recovery", [], receipts, nil)
    }

    private func stopAndCleanup(_ sequence: NativeEventSequence, _ emitted: [NativeEventEmissionReceipt], _ reason: String) -> NativeWatchdogSequenceResult {
        let cleanup = releaseOwnedInputs()
        let unresolved = (try? ledger.snapshot().entries.count) ?? Int.max
        return NativeWatchdogSequenceResult(actionID: sequence.actionID, emittedPrefix: emitted,
            cleanupReceipts: cleanup.cleanupReceipts, stoppedBy: reason,
            cleanupComplete: cleanup.stoppedBy == nil && unresolved == 0,
            unresolvedOwnershipCount: unresolved, applicationEffect: "unknown")
    }

    private func result(_ actionID: String, _ emitted: [NativeEventEmissionReceipt], _ cleanup: [NativeEventEmissionReceipt], _ stoppedBy: String?) -> NativeWatchdogSequenceResult {
        let count = (try? ledger.snapshot().entries.count) ?? Int.max
        return NativeWatchdogSequenceResult(actionID: actionID, emittedPrefix: emitted, cleanupReceipts: cleanup,
            stoppedBy: stoppedBy, cleanupComplete: stoppedBy == nil && count == 0,
            unresolvedOwnershipCount: count, applicationEffect: "unknown")
    }

    private func ensureNoForeignHeldInput() throws {
        let owned = Set(try ledger.snapshot().entries.map(\.input))
        for key: UInt16 in [54, 55, 56, 60, 58, 61, 59, 62] {
            guard let down = physical.isKeyDown(key) else { throw NativeWatchdogError.physicalStateUnknown }
            if down && !owned.contains(.key(virtualKey: key)) { throw NativeWatchdogError.physicalInputHeld }
        }
        for button: NativeEventButton in [.left, .right, .center] {
            guard let down = physical.isButtonDown(button) else { throw NativeWatchdogError.physicalStateUnknown }
            if down && !owned.contains(.button(button)) { throw NativeWatchdogError.physicalInputHeld }
        }
    }

    private func ensurePhysicallyUp(_ input: NativeHeldInput) throws {
        let down: Bool?
        switch input {
        case .key(let key): down = physical.isKeyDown(key)
        case .button(let button): down = physical.isButtonDown(button)
        }
        guard let down else { throw NativeWatchdogError.physicalStateUnknown }
        guard !down else { throw NativeWatchdogError.physicalInputHeld }
    }

    private func heldInput(forDown unit: NativeEventUnit) -> NativeHeldInput? {
        switch unit.kind {
        case .keyDown: return unit.virtualKey.map { .key(virtualKey: $0) }
        case .pointerDown: return unit.button.map(NativeHeldInput.button)
        default: return nil
        }
    }

    private func heldInput(forUp unit: NativeEventUnit) -> NativeHeldInput? {
        switch unit.kind {
        case .keyUp: return unit.virtualKey.map { .key(virtualKey: $0) }
        case .pointerUp: return unit.button.map(NativeHeldInput.button)
        default: return nil
        }
    }

    private func releaseUnit(_ record: NativeHeldInputRecord) -> NativeEventUnit {
        switch record.input {
        case .key(let key):
            return NativeEventUnit(actionID: record.actionID, ordinal: Int.max, kind: .keyUp,
                point: nil, button: nil, virtualKey: key, modifierFlags: 0, wheelDelta: nil, plan: .noStateChange)
        case .button(let button):
            return NativeEventUnit(actionID: record.actionID, ordinal: Int.max, kind: .pointerUp,
                point: record.pointerPosition, button: button, virtualKey: nil,
                modifierFlags: 0, wheelDelta: nil, plan: .noStateChange)
        }
    }
}
