import ApplicationServices
import Foundation
import XCTest
@testable import MacOSDriver

final class NativeVerifierTests: XCTestCase {
    private let authority = NativeTargetRegistryAuthority(producerID: "p", sessionEpoch: "s", workerEpoch: "w", processGeneration: "g",
        process: .init(bundleID: "test.fixture", pid: 42, processStartIdentity: "start", executableIdentity: "fake"))
    private func context(_ clock: FakeNativeClock, duration: UInt64 = 5_000_000, token: NativeCancellationToken? = nil) throws -> AXCallContext {
        .init(deadline: try .after(nanoseconds: duration, clock: clock), cancellation: VerifierGeneration(),
              expectedGeneration: .init(value: 0), token: token, perCallCapNanoseconds: 1_000_000)
    }
    private func backend(_ attributes: [String: AXAttributeValue]) -> FakeAXBackend {
        var node = FakeAXBackend.Node(); node.attributes = attributes
        return FakeAXBackend(nodes: ["target": node])
    }
    func testImmediateTypedPredicatesAndRedactedEvidenceNeverMutate() throws {
        let clock = FakeNativeClock(now: 10), context = try context(clock)
        let cases: [(NativeVerificationPredicate, String, AXAttributeValue)] = [
            (.enabled, kAXEnabledAttribute as String, .boolean(true)),
            (.selected, kAXSelectedAttribute as String, .boolean(true)),
            (.focused, kAXFocusedAttribute as String, .boolean(true)),
            (.valueEquals("private field"), kAXValueAttribute as String, .string("private field")),
            (.booleanEquals(true), kAXValueAttribute as String, .boolean(true)),
            (.numericEquals(40), kAXValueAttribute as String, .integer(40))]
        for (predicate, attribute, value) in cases {
            let backend = backend([attribute: value]), handle = backend.handle("target")
            let result = NativeVerifier(clock: clock).wait(for: predicate, target: handle, backend: backend, authority: authority, context: context)
            XCTAssertEqual(result.result, .satisfied)
            XCTAssertEqual(result.evidence.workerEpoch, "w"); XCTAssertEqual(result.evidence.processGeneration, "g")
            XCTAssertFalse(String(decoding: try JSONEncoder().encode(result), as: UTF8.self).contains("private field"))
            XCTAssertFalse(backend.calls.contains { if case .write = $0 { return true }; if case .action = $0 { return true }; return false })
        }
    }
    func testDelayedSuccessAndPersistentFalseUseParentDeadlineDespiteUnrelatedWakes() throws {
        for delayed in [true, false] {
            let clock = FakeNativeClock(now: 0), backend = backend([kAXEnabledAttribute as String: .boolean(false)])
            let context = try context(clock)
            var polls = 0
            let verifier = NativeVerifier(clock: clock, pollIntervalNanoseconds: 1_000_000, wait: { ns in
                polls += 1; clock.advance(by: ns)
                if delayed && polls == 2 {
                    // Preserve backend identity: writes are not used by the verifier.
                    backend.updateAttribute(kAXEnabledAttribute as String, value: .boolean(true), node: "target")
                }
            })
            let result = verifier.wait(for: .enabled, target: backend.handle("target"), backend: backend, authority: authority, context: context)
            XCTAssertEqual(result.result, delayed ? .satisfied : .timedOut)
            XCTAssertEqual(polls, delayed ? 2 : 5)
            XCTAssertLessThanOrEqual(clock.nowNanoseconds, 5_000_000)
        }
    }
    func testUnreadableWrongTypeAndStaleTargetRemainUnknown() throws {
        for attributes: [String: AXAttributeValue] in [[:], [kAXEnabledAttribute as String: .string("true")]] {
            let clock = FakeNativeClock(now: 0), backend = backend(attributes)
            let result = NativeVerifier(clock: clock).wait(for: .enabled, target: backend.handle("target"), backend: backend,
                authority: authority, context: try context(clock))
            XCTAssertEqual(result.result, .unknown)
        }
        let clock = FakeNativeClock(now: 0), backend = backend([kAXEnabledAttribute as String: .boolean(false)])
        let handle = backend.handle("target")
        let verifier = NativeVerifier(clock: clock, wait: { ns in clock.advance(by: ns); backend.replaceIdentity(of: "target") })
        XCTAssertEqual(verifier.wait(for: .enabled, target: handle, backend: backend, authority: authority, context: try context(clock, duration: 100_000_000)).result, .unknown)
    }
    func testReadThatFinishesAfterDeadlineCannotPublishSuccess() throws {
        let clock = FakeNativeClock(now: 0), backend = backend([kAXEnabledAttribute as String: .boolean(true)])
        let context = try context(clock)
        backend.onCall = { _ in clock.advance(by: 5_000_000) }
        let result = NativeVerifier(clock: clock).wait(for: .enabled, target: backend.handle("target"), backend: backend, authority: authority, context: context)
        XCTAssertEqual(result.result, .timedOut); XCTAssertNotEqual(result.evidence.truth, .satisfied)
    }
    func testScopedReferenceValidationRunsAgainAfterRead() throws {
        let clock = FakeNativeClock(now: 0), backend = backend([kAXEnabledAttribute as String: .boolean(true)])
        var checks = 0
        let result = NativeVerifier(clock: clock).wait(for: .enabled, target: backend.handle("target"), backend: backend,
            authority: authority, context: try context(clock), validateTarget: {
                checks += 1; if checks > 1 { throw NativeTargetRegistryError.staleGeneration }
            })
        XCTAssertEqual(result.result, .unknown); XCTAssertEqual(checks, 2)
    }
    func testCancellationReadsNoAttributes() throws {
        let clock = FakeNativeClock(now: 0), backend = backend([:]), token = FakeCancellationToken()
        token.isCancelled = true
        let result = NativeVerifier(clock: clock).wait(for: .exists, target: backend.handle("target"), backend: backend,
            authority: authority, context: try context(clock, token: token))
        XCTAssertEqual(result.result, .cancelled); XCTAssertTrue(backend.calls.isEmpty)
    }
    func testNestedViewportClippingAndWrongContainerAreNotWindowIntersection() throws {
        let clock = FakeNativeClock(now: 0), backend = FakeAXBackend(nodes: ["window": .init(), "clip": .init(), "target": .init(), "other": .init()])
        let window = backend.handle("window"), clip = backend.handle("clip"), target = backend.handle("target"), other = backend.handle("other")
        for (id, x, width) in [("window", 0.0, 500.0), ("clip", 0.0, 100.0), ("target", 200.0, 20.0), ("other", 0.0, 500.0)] {
            backend.updateAttribute(kAXPositionAttribute as String, value: .point(x: x, y: 0), node: id)
            backend.updateAttribute(kAXSizeAttribute as String, value: .size(width: width, height: 100), node: id)
        }
        backend.updateAttribute(kAXParentAttribute as String, value: .element(clip), node: "target")
        backend.updateAttribute(kAXParentAttribute as String, value: .element(window), node: "clip")
        func evaluate(_ container: AXHandle) throws -> NativeVerifierResult {
            NativeVerifier(clock: clock, wait: { clock.advance(by: $0) }).wait(for: .visibleWithinContainer,
                target: target, backend: backend, authority: authority, context: try context(clock), container: container)
        }
        XCTAssertEqual(try evaluate(window).result, .timedOut)
        XCTAssertEqual(try evaluate(other).result, .unknown)
        backend.updateAttribute(kAXPositionAttribute as String, value: .point(x: 20, y: 0), node: "target")
        XCTAssertEqual(try evaluate(window).result, .satisfied)
    }
    func testFreshPublicReceiptRequiresUniqueNewInventoryEntry() throws {
        func proof(_ baseline: [String], _ observed: [String]) throws -> NativeReconciliationEvidence {
            try NativePublicReceiptVerifier.evidence(actionID: "a", fingerprint: String(repeating: "f", count: 64),
                targetIdentity: "target", processIdentity: "process", workerEpoch: 1, evidenceID: "public",
                baseline: baseline, observed: observed, cleanup: .complete)
        }
        let evidence = try proof(["old"], ["old", "new"])
        XCTAssertTrue(evidence.causallyAccepted); XCTAssertEqual(evidence.receiptID, "new")
        XCTAssertThrowsError(try proof(["old"], ["old"]))
        XCTAssertThrowsError(try proof(["old"], ["old", "old"]))
        XCTAssertThrowsError(try proof(["old"], ["new", "another"]))
        XCTAssertThrowsError(try proof([], ["new", "another"]))
    }
}
private final class VerifierGeneration: NativeCancellationGenerationSource { let currentGeneration = NativeCancellationGeneration(value: 0) }
