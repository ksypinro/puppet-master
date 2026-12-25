import XCTest
@testable import MacOSDriver

private final class GenerationSource: NativeCancellationGenerationSource {
    var currentGeneration = NativeCancellationGeneration(value: 0)
}

final class NativeDeadlineTests: XCTestCase {
    func testExactBoundaryAndAdjacentTicks() throws {
        let clock = FakeNativeClock(now: 100)
        let deadline = try NativeDeadline.after(nanoseconds: 10, clock: clock)
        let cancellation = GenerationSource()
        clock.nowNanoseconds = 109
        XCTAssertEqual(try deadline.checkpoint(cancellation: cancellation, expectedGeneration: cancellation.currentGeneration).remainingNanoseconds, 1)
        clock.nowNanoseconds = 110
        XCTAssertThrowsError(try deadline.checkpoint(cancellation: cancellation, expectedGeneration: cancellation.currentGeneration)) { XCTAssertEqual($0 as? NativeDeadlineError, .expired) }
        clock.nowNanoseconds = 111
        XCTAssertThrowsError(try deadline.checkpoint(cancellation: cancellation, expectedGeneration: cancellation.currentGeneration)) { XCTAssertEqual($0 as? NativeDeadlineError, .expired) }
    }

    func testCheckedOverflowInvalidAndHugeDurations() throws {
        let clock = FakeNativeClock(now: UInt64.max - 2)
        XCTAssertThrowsError(try NativeDeadline.after(nanoseconds: 3, clock: clock)) { XCTAssertEqual($0 as? NativeDeadlineError, .arithmeticOverflow) }
        XCTAssertThrowsError(try NativeDeadline.after(milliseconds: UInt64.max, clock: FakeNativeClock())) { XCTAssertEqual($0 as? NativeDeadlineError, .arithmeticOverflow) }
        XCTAssertThrowsError(try NativeDeadline.after(nanoseconds: 0, clock: FakeNativeClock())) { XCTAssertEqual($0 as? NativeDeadlineError, .invalidDuration) }
        let huge = try NativeDeadline.after(nanoseconds: UInt64.max, clock: FakeNativeClock())
        let cp = try huge.checkpoint(cancellation: GenerationSource(), expectedGeneration: NativeCancellationGeneration(value: 0))
        XCTAssertEqual(cp.remainingNanoseconds, UInt64.max)
        XCTAssertEqual(try cp.callTimeoutNanoseconds(capNanoseconds: 20), 20)
    }

    func testCheckpointSamplesClockOnceAndClampsBeforeFloatConversion() throws {
        let clock = CountingClock(now: 1_000_000_000)
        let deadline = try NativeDeadline.after(nanoseconds: 30_000_000, clock: clock)
        let cp = try deadline.checkpoint(cancellation: GenerationSource(), expectedGeneration: NativeCancellationGeneration(value: 0))
        XCTAssertEqual(clock.readCount, 2) // constructor plus one checkpoint sample
        XCTAssertEqual(cp.remainingNanoseconds, 30_000_000)
        XCTAssertEqual(try cp.callTimeoutNanoseconds(capNanoseconds: 7_000_000), 7_000_000)
        XCTAssertEqual(try cp.callTimeoutMilliseconds(capMilliseconds: 100), 30)
        XCTAssertEqual(try cp.callTimeoutSeconds(capNanoseconds: 5_000_000), 0.005, accuracy: 0.000001)
        XCTAssertThrowsError(try cp.callTimeoutSeconds(capNanoseconds: 0)) { XCTAssertEqual($0 as? NativeDeadlineError, .invalidTimeoutCap) }
        let fractional = NativeDeadlineCheckpoint(remainingNanoseconds: 250_000_001, sampledAtNanoseconds: 0)
        let timeout = try fractional.callTimeoutSeconds(capNanoseconds: UInt64.max)
        XCTAssertLessThanOrEqual(Double(timeout) * 1_000_000_000, 250_000_001)
    }

    func testMillisecondTimeoutRejectsSubMillisecondRemainingBudget() throws {
        let cp = NativeDeadlineCheckpoint(remainingNanoseconds: 999_999, sampledAtNanoseconds: 0)
        XCTAssertThrowsError(try cp.callTimeoutMilliseconds(capMilliseconds: 5)) { XCTAssertEqual($0 as? NativeDeadlineError, .timeoutNotRepresentable) }
        XCTAssertThrowsError(try NativeDeadlineCheckpoint(remainingNanoseconds: 1, sampledAtNanoseconds: 0).callTimeoutNanoseconds(capNanoseconds: 0)) { XCTAssertEqual($0 as? NativeDeadlineError, .invalidTimeoutCap) }
    }

    func testCancellationTokenAndGenerationInterruptIndependently() throws {
        let clock = FakeNativeClock()
        let deadline = try NativeDeadline.after(nanoseconds: 100, clock: clock)
        let source = GenerationSource()
        let token = FakeCancellationToken()
        XCTAssertNoThrow(try deadline.checkpoint(cancellation: source, expectedGeneration: source.currentGeneration, token: token))
        token.isCancelled = true
        XCTAssertThrowsError(try deadline.checkpoint(cancellation: source, expectedGeneration: NativeCancellationGeneration(value: 0), token: token)) { XCTAssertEqual($0 as? NativeDeadlineError, .cancelled) }
        token.isCancelled = false
        source.currentGeneration = NativeCancellationGeneration(value: 1)
        XCTAssertThrowsError(try deadline.checkpoint(cancellation: source, expectedGeneration: NativeCancellationGeneration(value: 0))) { XCTAssertEqual($0 as? NativeDeadlineError, .cancelled) }
        XCTAssertEqual(deadline.expiresAtNanoseconds, 100) // interruption did not reset budget
    }

    func testNestedBudgetsNeverOutliveParentAndKeepCancellationEpoch() throws {
        let clock = FakeNativeClock(now: 50)
        let parent = try NativeDeadline.after(nanoseconds: 100, clock: clock)
        let child = try parent.child(nanoseconds: 20)
        XCTAssertEqual(child.expiresAtNanoseconds, 70)
        let cappedChild = try child.child(nanoseconds: 80)
        XCTAssertEqual(cappedChild.expiresAtNanoseconds, 70)
        let hugeChild = try parent.child(milliseconds: UInt64.max)
        XCTAssertEqual(hugeChild.expiresAtNanoseconds, parent.expiresAtNanoseconds)
        clock.nowNanoseconds = 70
        XCTAssertThrowsError(try child.checkpoint(cancellation: GenerationSource(), expectedGeneration: NativeCancellationGeneration(value: 0))) { XCTAssertEqual($0 as? NativeDeadlineError, .expired) }
    }

    func testGenerationAdvanceCheckedAtControlLane() throws {
        let token = NativeCancellationGenerationToken()
        let original = token.currentGeneration
        XCTAssertEqual(try token.advance().value, original.value + 1)
        let maxToken = NativeCancellationGenerationToken(initialGeneration: NativeCancellationGeneration(value: UInt64.max))
        XCTAssertThrowsError(try maxToken.advance()) { XCTAssertEqual($0 as? NativeDeadlineError, .arithmeticOverflow) }
    }
}

private final class CountingClock: NativeMonotonicClock {
    private var value: UInt64
    private(set) var readCount = 0
    init(now: UInt64) { value = now }
    var nowNanoseconds: UInt64 { readCount += 1; return value }
}
