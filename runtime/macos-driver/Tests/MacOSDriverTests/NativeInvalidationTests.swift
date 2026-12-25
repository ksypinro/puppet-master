import XCTest
@testable import MacOSDriver

final class NativeInvalidationTests: XCTestCase {
    func testDroppedNotificationIsDetectedByBoundedFreshReadPolling() throws {
        let clock = FakeNativeClock(now: 10)
        var changed = false
        var polls = 0
        let result = NativeAXFreshReadPoller.wait(until: 40, interval: 10, clock: clock,
            isCancelled: { false }, readChanged: { polls += 1; return changed },
            sleep: { duration in clock.advance(by: duration); if clock.nowNanoseconds >= 30 { changed = true } })
        XCTAssertEqual(result, .changed)
        XCTAssertEqual(polls, 3)
        XCTAssertEqual(clock.nowNanoseconds, 30)
    }

    func testPollingHonorsDeadlineAndCancellation() throws {
        let clock = FakeNativeClock(now: 100)
        var sleeps: [UInt64] = []
        let deadline = NativeAXFreshReadPoller.wait(until: 117, interval: 10, clock: clock,
            isCancelled: { false }, readChanged: { false },
            sleep: { duration in sleeps.append(duration); clock.advance(by: duration) })
        XCTAssertEqual(deadline, .deadline)
        XCTAssertEqual(sleeps, [10, 7])
        let cancelled = NativeAXFreshReadPoller.wait(until: 200, interval: 10, clock: clock,
            isCancelled: { true }, readChanged: { XCTFail("cancelled polling must not read"); return false },
            sleep: { _ in XCTFail("cancelled polling must not sleep") })
        XCTAssertEqual(cancelled, .cancelled)
    }

    func testLateRegistrationEventsAreIgnoredAndCurrentWaitersWake() {
        let ledger = NativeAXInvalidationLedger(registrationEpoch: 7)
        var seen: [NativeAXInvalidation] = []
        let waiter = ledger.wait(after: 0) { seen.append($0) }
        XCTAssertNotNil(waiter)
        XCTAssertNil(ledger.publish(kind: .layoutChanged, targetToken: "old", registrationEpoch: 6))
        XCTAssertEqual(ledger.sequence, 0)
        let event = ledger.publish(kind: .valueChanged, targetToken: "button", registrationEpoch: 7)
        XCTAssertEqual(event?.sequence, 1)
        XCTAssertEqual(seen, [event!])
        XCTAssertEqual(ledger.generation(forValue: "button"), 1)
        XCTAssertEqual(ledger.generation(forSubtree: "button"), 0)
    }

    func testCoalescedEventsWakeFreshReadWithoutTreatingPayloadAsState() {
        let ledger = NativeAXInvalidationLedger(registrationEpoch: 3)
        _ = ledger.publish(kind: .valueChanged, targetToken: "field", registrationEpoch: 3)
        _ = ledger.publish(kind: .valueChanged, targetToken: "field", registrationEpoch: 3)
        var wake: NativeAXInvalidation?
        _ = ledger.wait(after: 0) { wake = $0 }
        XCTAssertEqual(wake?.sequence, 2)
        XCTAssertEqual(ledger.generation(forValue: "field"), 2)
    }

    func testWorkerRestartAdvancesEpochAndInvalidatesOldEvents() {
        let ledger = NativeAXInvalidationLedger(registrationEpoch: 4)
        ledger.replaceRegistration(epoch: 5)
        XCTAssertEqual(ledger.registrationEpoch, 5)
        XCTAssertNil(ledger.publish(kind: .valueChanged, targetToken: "stale", registrationEpoch: 4))
        XCTAssertEqual(ledger.sequence, 1)
    }

    func testObserverSessionOwnsIdempotentTeardown() {
        let lease = FakeLease()
        let session = NativeAXObserverSession(ledger: NativeAXInvalidationLedger(registrationEpoch: 1), lease: lease)
        session.stop(); session.stop()
        XCTAssertEqual(lease.stopCount, 1)
    }

    func testValueChangeWakesVerifierWithoutInvalidatingUnrelatedRefsThenLayoutInvalidatesSubtree() throws {
        let fixture = InvalidationFixture()
        let windowToken = try fixture.registry.registerWindow(fixture.backend.handle("window"), backend: fixture.backend,
            authority: fixture.authority, snapshotGeneration: 1, subtreeGeneration: 0, ttlNanoseconds: 10_000_000,
            context: fixture.context())
        let window = fixture.backend.handle("window")
        let button = fixture.backend.handle("button")
        let field = fixture.backend.handle("field")
        let buttonToken = try fixture.registry.registerElement(button, backend: fixture.backend, authority: fixture.authority,
            ancestry: .init(windowToken: windowToken, parentToken: nil), verifiedWindow: window, verifiedParent: nil,
            snapshotGeneration: 1, subtreeGeneration: 0, ttlNanoseconds: 10_000_000, context: fixture.context())
        let fieldToken = try fixture.registry.registerElement(field, backend: fixture.backend, authority: fixture.authority,
            ancestry: .init(windowToken: windowToken, parentToken: nil), verifiedWindow: window, verifiedParent: nil,
            snapshotGeneration: 1, subtreeGeneration: 0, ttlNanoseconds: 10_000_000, context: fixture.context())
        let ledger = NativeAXInvalidationLedger(registrationEpoch: 1)
        let coordinator = NativeAXInvalidationCoordinator(ledger: ledger, registry: fixture.registry, backend: fixture.backend,
            context: { try fixture.context() })
        coordinator.receive(element: button, notification: kAXValueChangedNotification as String)
        XCTAssertEqual(ledger.generation(forValue: buttonToken), 1)
        XCTAssertNoThrow(try fixture.registry.reference(for: fieldToken, authority: fixture.authority))
        coordinator.receive(element: window, notification: kAXLayoutChangedNotification as String)
        XCTAssertThrowsError(try fixture.registry.reference(for: fieldToken, authority: fixture.authority))
        XCTAssertThrowsError(try fixture.registry.reference(for: buttonToken, authority: fixture.authority))
    }

    func testSupportedButDroppedNotificationsStillPollAndRespectReadDeadline() throws {
        let fixture = InvalidationFixture()
        let coordinator = NativeAXInvalidationCoordinator(ledger: NativeAXInvalidationLedger(registrationEpoch: 1),
            registry: fixture.registry, backend: fixture.backend, context: { try fixture.context() })
        let clock = FakeNativeClock(now: 0)
        var reads = 0
        let result = coordinator.waitForFreshChange(after: 0, until: 40, interval: 10,
            notificationSupported: true, clock: clock, isCancelled: { false },
            readChanged: { reads += 1; return clock.nowNanoseconds >= 20 },
            pumpRunLoop: { clock.advance(by: UInt64(($0 * 1_000_000_000).rounded())) })
        XCTAssertEqual(result, .changed); XCTAssertEqual(reads, 3)
        let late = coordinator.waitForFreshChange(after: 0, until: 30, interval: 10,
            notificationSupported: true, clock: clock, isCancelled: { false },
            readChanged: { clock.advance(by: 10); return true }, pumpRunLoop: { _ in XCTFail() })
        XCTAssertEqual(late, .deadline)
    }

    func testRepeatedObserverLifetimesReleaseExactlyOnce() {
        let lease = FakeLease()
        for epoch in 1...100 {
            let session = NativeAXObserverSession(ledger: NativeAXInvalidationLedger(registrationEpoch: UInt64(epoch)), lease: lease)
            session.stop()
        }
        XCTAssertEqual(lease.stopCount, 100)
    }

    func testUnsupportedNotificationsUseFreshPollingWithinOriginalBudget() throws {
        let fixture = InvalidationFixture(), clock = FakeNativeClock(now: 0)
        let coordinator = NativeAXInvalidationCoordinator(ledger: NativeAXInvalidationLedger(registrationEpoch: 1),
            registry: fixture.registry, backend: fixture.backend, context: { try fixture.context() })
        var polls = 0
        let result = coordinator.waitForFreshChange(after: 0, until: 25, interval: 10, notificationSupported: false,
            clock: clock, isCancelled: { false }, readChanged: { polls += 1; return false },
            pumpRunLoop: { clock.advance(by: UInt64(($0 * 1_000_000_000).rounded())) })
        XCTAssertEqual(result, .deadline); XCTAssertEqual(clock.nowNanoseconds, 25); XCTAssertEqual(polls, 3)
    }

    func testLateTerminationCannotInvalidateReplacementObservationOrReusedPID() {
        func matches(_ start: String?, _ generation: Int?) -> Bool {
            NativeAXTerminationScope.matches(expectedPID: 42, expectedStart: "new", registeredGeneration: 2,
                currentGeneration: generation, notificationPID: 42, notificationStart: start)
        }
        XCTAssertTrue(matches("new", 2))
        XCTAssertFalse(matches("old", 2)); XCTAssertFalse(matches("new", 3))
        XCTAssertFalse(matches(nil, 2)); XCTAssertFalse(matches("new", nil))
    }

    func testProcessExitInvalidatesEveryRetainedReference() throws {
        let fixture = InvalidationFixture()
        let window = try fixture.registry.registerWindow(fixture.backend.handle("window"), backend: fixture.backend,
            authority: fixture.authority, snapshotGeneration: 1, subtreeGeneration: 0, ttlNanoseconds: 10_000_000,
            context: fixture.context())
        let element = try fixture.registry.registerElement(fixture.backend.handle("button"), backend: fixture.backend,
            authority: fixture.authority, ancestry: .init(windowToken: window, parentToken: nil),
            verifiedWindow: fixture.backend.handle("window"), verifiedParent: nil, snapshotGeneration: 1,
            subtreeGeneration: 0, ttlNanoseconds: 10_000_000, context: fixture.context())
        let coordinator = NativeAXInvalidationCoordinator(ledger: NativeAXInvalidationLedger(registrationEpoch: 1),
            registry: fixture.registry, backend: fixture.backend, context: { try fixture.context() })
        coordinator.processExited()
        XCTAssertThrowsError(try fixture.registry.reference(for: window, authority: fixture.authority))
        XCTAssertThrowsError(try fixture.registry.reference(for: element, authority: fixture.authority))
    }
}

private final class InvalidationFixture {
    let backend: FakeAXBackend
    let clock = FakeNativeClock(now: 100)
    let authority = NativeTargetRegistryAuthority(producerID: "p", sessionEpoch: "s", workerEpoch: "w", processGeneration: "g",
        process: NativeTargetProcessIdentity(bundleID: "test.app", pid: 3, processStartIdentity: "start", executableIdentity: "exe"))
    let registry: NativeTargetRegistry
    init() {
        var root = FakeAXBackend.Node(); root.children = ["button", "field"]
        backend = FakeAXBackend(nodes: ["window": root, "button": FakeAXBackend.Node(), "field": FakeAXBackend.Node()])
        let identity = authority.process
        registry = NativeTargetRegistry(clock: { [clock] in clock.nowNanoseconds },
            tokenSource: { UUID().uuidString.replacingOccurrences(of: "-", with: "") + UUID().uuidString },
            processIdentityProvider: { identity })
    }
    func context() throws -> AXCallContext {
        let generation = NativeCancellationGeneration(value: 0)
        return AXCallContext(deadline: try NativeDeadline.after(nanoseconds: 1_000_000, clock: clock),
            cancellation: FixedGeneration(), expectedGeneration: generation, token: nil, perCallCapNanoseconds: 100_000)
    }
}

private final class FakeLease: NativeAXObserverLease {
    private(set) var stopCount = 0
    func stop() { stopCount += 1 }
}

private final class FixedGeneration: NativeCancellationGenerationSource {
    let currentGeneration = NativeCancellationGeneration(value: 0)
}
