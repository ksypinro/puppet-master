import Foundation

protocol NativeInputProcess: AnyObject, Sendable {
    func execute(_ sequence: NativeEventSequence, permit: NativeDispatchPermit, timeout: TimeInterval,
                 authorizeUnit: (@Sendable (NativeEventUnit) -> Bool)?) throws -> NativeWatchdogSequenceResult
    func cancel(actionID: String) -> Bool
    func shutdown(timeout: TimeInterval) throws -> NativeWatchdogSequenceResult
    func close()
}
extension NativeInputWatchdogProcess: NativeInputProcess {}

/// Supervisor-side lifecycle owner. All AX checks stay on the worker; only the independent
/// watchdog posts events. One desktop lease covers preparation, emission, and confirmed cleanup.
final class NativeInputDispatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "native-input-dispatch")
    private let lock = NSLock()
    private var active: [String: any NativeInputProcess] = [:]
    private let factory: @Sendable () throws -> any NativeInputProcess

    init(factory: @escaping @Sendable () throws -> any NativeInputProcess = { try NativeInputWatchdogProcess.start() }) {
        self.factory = factory
    }
    private var cancelled = Set<String>()

    var activeCount: Int { lock.lock(); defer { lock.unlock() }; return active.count }

    static func recoverIfNeeded(journalDirectory: URL) throws {
        let legacyURL = journalDirectory.appendingPathComponent("native-held-input.json")
        if FileManager.default.fileExists(atPath: legacyURL.path) {
            let legacy = try FileNativeHeldInputLedger(directory: journalDirectory).snapshot()
            guard !legacy.unresolved, legacy.entries.isEmpty else {
                throw DriverError(code: "LEGACY_INPUT_RECOVERY_REQUIRED", message: "A prior per-journal input ledger remains unresolved; retain it and fence its prior owned emitter before migration.")
            }
        }
        let state = try FileNativeHeldInputLedger().snapshot()
        if state.unresolved || !state.entries.isEmpty {
            let process = try NativeInputWatchdogProcess.start()
            defer { process.close() }
            let shutdown = try process.shutdown()
            try shutdown.validateShutdown()
            guard shutdown.cleanupComplete else { throw NativeHeldInputLedgerError.persistence }
        }
    }

    @discardableResult
    func cancel(actionID: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        cancelled.insert(actionID)
        // An enqueue receipt describes stop admission, never completed cleanup.
        return active[actionID]?.cancel(actionID: actionID) ?? true
    }

    func forget(actionID: String) {
        lock.lock(); cancelled.remove(actionID); lock.unlock()
    }

    func execute(_ prepared: NativePreparedInput, permit: NativeDispatchPermit,
                 worker: NativeAXWorker, additionalGuard: (@Sendable (NativeEventUnit) -> Bool)? = nil,
                 commit: @escaping @Sendable () throws -> Void,
                 completion: @escaping @Sendable (NativeAXActionReport, Bool) -> Void) {
        queue.async { [self] in
            let actionID = permit.actionID
            var process: (any NativeInputProcess)?
            var committed = false
            var executeAttempted = false
            var knownResult: NativeWatchdogSequenceResult?
            defer {
                process?.close()
                lock.lock(); active.removeValue(forKey: actionID); cancelled.remove(actionID); lock.unlock()
            }
            do {
                try NativeFaultHooks.pause("input_prepared", actionID: actionID)
                let owner = try factory()
                process = owner
                lock.lock(); active[actionID] = owner; let wasCancelled = cancelled.contains(actionID); lock.unlock()
                if wasCancelled { throw NativeDeadlineError.cancelled }
                try commit()
                committed = true
                lock.lock(); let cancelledAfterCommit = cancelled.contains(actionID); lock.unlock()
                if cancelledAfterCommit { throw NativeDeadlineError.cancelled }
                let now = DispatchTime.now().uptimeNanoseconds
                guard permit.deadlineNanoseconds > now else { throw NativeDeadlineError.expired }
                executeAttempted = true
                let result = try owner.execute(prepared.sequence, permit: permit,
                    timeout: Double(permit.deadlineNanoseconds - now) / 1_000_000_000 + 0.5) { unit in
                    guard additionalGuard?(unit) ?? true else { return false }
                    let done = DispatchSemaphore(value: 0)
                    let answer = NativeInputGuardAnswer()
                    let request = NativeInputGuardRequest(validationToken: prepared.validationToken, ordinal: unit.ordinal)
                    guard let data = try? JSONEncoder.sorted.encode(request) else { return false }
                    worker.submit(.nativeInputGuard, payload: data, requestID: actionID, timeout: 0.1) { response in
                        if case .success(let reply) = response, reply.outcome == .completed,
                           let guardResponse = try? JSONDecoder().decode(NativeInputGuardResponse.self, from: reply.payload) {
                            answer.set(guardResponse.allowed)
                        }
                        done.signal()
                    }
                    guard done.wait(timeout: .now() + 0.15) == .success else { return false }
                    return answer.value && (additionalGuard?(unit) ?? true)
                }
                try result.validateExecution(for: prepared.sequence)
                guard result.cleanupReceipts.allSatisfy({ $0.actionID == actionID }) else { throw NativeEmissionFailure.partial }
                knownResult = result
                let shutdown = try owner.shutdown(timeout: 2)
                try shutdown.validateShutdown()
                let cleanup = result.cleanupComplete && shutdown.cleanupComplete
                let full = result.stoppedBy == nil && result.emittedPrefix.count == prepared.sequence.units.count
                let outcome: NativeOutcome = full ? .completed :
                    result.stoppedBy == "cancelled" ? .cancelled :
                    result.stoppedBy == "deadline" ? .timedOut :
                    result.emittedPrefix.isEmpty && result.stoppedBy != "emission_acknowledgement_lost" ? .refused : .unknown
                let stopReasons: Set<String> = ["cancelled", "deadline", "guard_failed", "input_state_unavailable",
                    "emitter_or_ledger_failure", "emission_acknowledgement_lost", "unreleased_owned_input", "ledger_unavailable",
                    "stale_or_expired_permit", "owned_input_recovery_required", "duplicate_permit",
                    "permit_capacity_exhausted", "invalid_sequence"]
                let stopReason = result.stoppedBy.flatMap { stopReasons.contains($0) ? $0 : nil } ?? "unspecified"
                completion(NativeAXActionReport(dispatch: result.emittedPrefix.isEmpty ?
                        (result.stoppedBy == "emission_acknowledgement_lost" ? .unknown : .notDispatched) : .dispatched,
                    outcome: outcome,
                    verification: .unverified, cleanup: cleanup ? .complete : .unresolved,
                    emittedUnits: result.emittedPrefix.count,
                    message: full ? "All planned input units were emitted; application acceptance remains unverified." :
                        "Input stopped at its recorded prefix (\(stopReason)) and attempted owned releases."
                        + (result.stoppedBy == "emission_acknowledgement_lost" ? " The next unit may also have emitted without a valid acknowledgement." : "")), committed)
            } catch {
                // A durable permit is not an emitted event. Cancellation between commit
                // and execute has authoritative zero-dispatch evidence. Once execute was
                // entered, a lost exchange can conceal any prefix and must remain unknown.
                let cleanup: NativeCleanup
                if executeAttempted {
                    cleanup = .unknown
                } else if let process {
                    do {
                        let shutdown = try process.shutdown(timeout: 2)
                        try shutdown.validateShutdown()
                        cleanup = shutdown.cleanupComplete ? .complete : .unresolved
                    } catch { cleanup = .unresolved }
                } else {
                    cleanup = .notRequired
                }
                // Once a well-formed execute reply arrived, a later shutdown failure
                // cannot erase its affirmative emitted prefix. Cleanup remains unknown.
                let knownPrefix = knownResult?.emittedPrefix.count
                completion(NativeAXActionReport(dispatch: knownPrefix.map { $0 == 0 ?
                        (knownResult?.stoppedBy == "emission_acknowledgement_lost" ? .unknown : .notDispatched) : .dispatched }
                        ?? (executeAttempted ? .unknown : .notDispatched),
                    outcome: executeAttempted ? .unknown : (error is NativeDeadlineError ? .cancelled : .refused),
                    verification: .unknown, cleanup: cleanup,
                    emittedUnits: knownPrefix ?? 0, errorCode: executeAttempted ? .unknown : .unavailable,
                    message: knownResult != nil ? "The watchdog confirmed this emitted prefix, but shutdown cleanup could not be confirmed; do not replay this action." :
                        executeAttempted ? "Input acknowledgment or cleanup was lost; do not replay this action." :
                        "Input stopped before the watchdog execute call; no sequence was submitted."), committed)
            }
        }
    }
}

private final class NativeInputGuardAnswer: @unchecked Sendable {
    private let lock = NSLock()
    private var allowed = false
    func set(_ value: Bool) { lock.lock(); allowed = value; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return allowed }
}
