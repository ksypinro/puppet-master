import Foundation

/// Identifies one cancellation epoch. A caller advances the generation to interrupt
/// work admitted under an earlier generation; the token itself is sampled separately
/// from the monotonic clock.
struct NativeCancellationGeneration: Equatable, Sendable {
    let value: UInt64
}

protocol NativeCancellationGenerationSource {
    var currentGeneration: NativeCancellationGeneration { get }
}

enum NativeDeadlineError: Error, Equatable {
    case invalidDuration
    case arithmeticOverflow
    case expired
    case cancelled
    case invalidTimeoutCap
    case timeoutNotRepresentable
}

/// Immutable monotonic end time. It retains its clock so children and checkpoints
/// can be evaluated against the same time domain.
struct NativeDeadline {
    let expiresAtNanoseconds: UInt64
    let clock: NativeMonotonicClock

    private init(expiresAtNanoseconds: UInt64, clock: NativeMonotonicClock) {
        self.expiresAtNanoseconds = expiresAtNanoseconds
        self.clock = clock
    }

    static func after(nanoseconds: UInt64, clock: NativeMonotonicClock) throws -> NativeDeadline {
        guard nanoseconds > 0 else { throw NativeDeadlineError.invalidDuration }
        let (expiry, overflow) = clock.nowNanoseconds.addingReportingOverflow(nanoseconds)
        guard !overflow else { throw NativeDeadlineError.arithmeticOverflow }
        return NativeDeadline(expiresAtNanoseconds: expiry, clock: clock)
    }

    static func after(milliseconds: UInt64, clock: NativeMonotonicClock) throws -> NativeDeadline {
        guard milliseconds > 0 else { throw NativeDeadlineError.invalidDuration }
        let (nanoseconds, overflow) = milliseconds.multipliedReportingOverflow(by: 1_000_000)
        guard !overflow else { throw NativeDeadlineError.arithmeticOverflow }
        return try after(nanoseconds: nanoseconds, clock: clock)
    }

    /// Forms a child capped by parent expiry. The requested duration starts at the
    /// current monotonic instant, while cancellation continues to be checked by the
    /// checkpoint's original source/generation.
    func child(nanoseconds: UInt64) throws -> NativeDeadline {
        guard nanoseconds > 0 else { throw NativeDeadlineError.invalidDuration }
        let now = clock.nowNanoseconds
        guard now < expiresAtNanoseconds else { throw NativeDeadlineError.expired }
        let (requestedExpiry, overflow) = now.addingReportingOverflow(nanoseconds)
        let childExpiry = overflow ? expiresAtNanoseconds : min(expiresAtNanoseconds, requestedExpiry)
        guard childExpiry > now else { throw NativeDeadlineError.expired }
        return NativeDeadline(expiresAtNanoseconds: childExpiry, clock: clock)
    }

    func child(milliseconds: UInt64) throws -> NativeDeadline {
        guard milliseconds > 0 else { throw NativeDeadlineError.invalidDuration }
        let (nanos, overflow) = milliseconds.multipliedReportingOverflow(by: 1_000_000)
        guard !overflow else {
            // A duration beyond UInt64 nanoseconds cannot exceed the parent's
            // representable remaining budget, so cap directly to the parent.
            let now = clock.nowNanoseconds
            guard now < expiresAtNanoseconds else { throw NativeDeadlineError.expired }
            return NativeDeadline(expiresAtNanoseconds: expiresAtNanoseconds, clock: clock)
        }
        return try child(nanoseconds: nanos)
    }

    func checkpoint(
        cancellation: NativeCancellationGenerationSource,
        expectedGeneration: NativeCancellationGeneration,
        token: NativeCancellationToken? = nil
    ) throws -> NativeDeadlineCheckpoint {
        // Read the clock exactly once and derive every budget value from that sample.
        let now = clock.nowNanoseconds
        let remaining = now < expiresAtNanoseconds ? expiresAtNanoseconds - now : 0
        if let token, token.isCancelled { throw NativeDeadlineError.cancelled }
        if cancellation.currentGeneration != expectedGeneration { throw NativeDeadlineError.cancelled }
        guard remaining > 0 else { throw NativeDeadlineError.expired }
        return NativeDeadlineCheckpoint(remainingNanoseconds: remaining, sampledAtNanoseconds: now)
    }
}

/// A single clock sample's immutable budget. Use it to derive all native timeout
/// values for that checkpoint; another checkpoint deliberately takes a new sample.
struct NativeDeadlineCheckpoint: Equatable, Sendable {
    let remainingNanoseconds: UInt64
    let sampledAtNanoseconds: UInt64

    func callTimeoutSeconds(capNanoseconds: UInt64) throws -> Float {
        guard capNanoseconds > 0 else { throw NativeDeadlineError.invalidTimeoutCap }
        let budget = min(remainingNanoseconds, capNanoseconds)
        guard budget > 0 else { throw NativeDeadlineError.expired }
        let exactSeconds = Double(budget) / 1_000_000_000
        var seconds = Float(exactSeconds)
        // Float rounding must never extend the native call past this checkpoint's
        // budget. Round down by one representable Float when conversion rounded up.
        if Double(seconds) > exactSeconds { seconds = seconds.nextDown }
        guard seconds.isFinite, seconds > 0 else { throw NativeDeadlineError.timeoutNotRepresentable }
        return seconds
    }

    func callTimeoutMilliseconds(capMilliseconds: UInt64) throws -> UInt64 {
        guard capMilliseconds > 0 else { throw NativeDeadlineError.invalidTimeoutCap }
        // Multiplication overflow means the cap exceeds all representable nanosecond budgets.
        let capProduct = capMilliseconds.multipliedReportingOverflow(by: 1_000_000)
        let boundedNS = capProduct.overflow ? remainingNanoseconds : min(remainingNanoseconds, capProduct.partialValue)
        let milliseconds = boundedNS / 1_000_000
        guard milliseconds > 0 else { throw NativeDeadlineError.timeoutNotRepresentable }
        return milliseconds
    }

    func callTimeoutNanoseconds(capNanoseconds: UInt64) throws -> UInt64 {
        guard capNanoseconds > 0 else { throw NativeDeadlineError.invalidTimeoutCap }
        let bounded = min(remainingNanoseconds, capNanoseconds)
        guard bounded > 0 else { throw NativeDeadlineError.expired }
        return bounded
    }
}

/// Mutable cancellation state intended for the supervisor/control lane. AX worker
/// calls only inspect it at checkpoints; changing it cannot abort a blocked native call.
final class NativeCancellationGenerationToken: NativeCancellationGenerationSource {
    private let lock = NSLock()
    private var generation = NativeCancellationGeneration(value: 0)

    init(initialGeneration: NativeCancellationGeneration = NativeCancellationGeneration(value: 0)) {
        generation = initialGeneration
    }

    var currentGeneration: NativeCancellationGeneration {
        lock.lock(); defer { lock.unlock() }
        return generation
    }

    @discardableResult
    func advance() throws -> NativeCancellationGeneration {
        lock.lock(); defer { lock.unlock() }
        let (next, overflow) = generation.value.addingReportingOverflow(1)
        guard !overflow else { throw NativeDeadlineError.arithmeticOverflow }
        generation = NativeCancellationGeneration(value: next)
        return generation
    }
}
