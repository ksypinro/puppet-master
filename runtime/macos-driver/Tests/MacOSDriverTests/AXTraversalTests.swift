import XCTest
@testable import MacOSDriver

final class AXTraversalTests: XCTestCase {
    private final class Generation: NativeCancellationGenerationSource {
        let currentGeneration = NativeCancellationGeneration(value: 0)
    }

    private func resolver(_ backend: FakeAXBackend,
                          depth: Int = 24, nodes: Int = 1_500, pageSize: Int = 128, pages: Int = 1_500,
                          duration: UInt64 = 1_000) -> AXTraversalResolver {
        var limits = AXTraversalLimits(); limits.maximumDepth = depth; limits.maximumUniqueNodes = nodes
        limits.pageSize = pageSize; limits.maximumPages = pages; limits.deadlineNanoseconds = duration
        limits.perCallCapNanoseconds = max(1, duration)
        return AXTraversalResolver(backend: backend, limits: limits)
    }

    private func graph(_ links: [String: [String]], matches: Set<String> = []) -> FakeAXBackend {
        let backend = FakeAXBackend()
        for id in Set(links.keys).union(links.values.flatMap { $0 }).union(matches) {
            var node = FakeAXBackend.Node(); node.children = links[id] ?? []
            if matches.contains(id) { node.attributes["match"] = .boolean(true) }
            backend.addNode(id, node: node)
        }
        return backend
    }

    private func run(_ backend: FakeAXBackend, root: String = "root", clock: FakeNativeClock = FakeNativeClock(),
                     depth: Int = 24, nodes: Int = 1_500, pageSize: Int = 128, pages: Int = 1_500,
                     duration: UInt64 = 1_000, parentDuration: UInt64 = 10_000) -> AXTraversalResult {
        let r = resolver(backend, depth: depth, nodes: nodes, pageSize: pageSize, pages: pages, duration: duration)
        let generation = Generation()
        let parent = try! AXCallContext(deadline: NativeDeadline.after(nanoseconds: parentDuration, clock: clock),
                                        cancellation: generation, expectedGeneration: generation.currentGeneration,
                                        token: nil, perCallCapNanoseconds: parentDuration)
        return r.resolve(root: backend.handle(root), scopeDescription: "test tree", parentContext: parent) { h, context in
            if case .value(.boolean(true)) = backend.copyAttribute("match", from: h, context: context) { return true }
            return false
        }
    }

    private func assertNoMutation(_ backend: FakeAXBackend, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(backend.calls.contains { if case .action = $0 { return true }; if case .write = $0 { return true }; return false }, file: file, line: line)
    }

    func testDuplicateHiddenInDeepBranchIsAmbiguous() {
        let b = graph(["root": ["branch", "hit1"], "branch": ["deep"], "deep": ["hit2"]], matches: ["hit1", "hit2"])
        let r = run(b); XCTAssertEqual(r.verdict, .ambiguous); XCTAssertEqual(r.matches.count, 2); assertNoMutation(b)
    }

    func testDepthLimitedBranchStillVisitsEligibleSibling() {
        let b = graph(["root": ["branch", "sibling"], "branch": ["tooDeep"]], matches: ["tooDeep", "sibling"])
        let r = run(b, depth: 1); XCTAssertEqual(r.verdict, .incomplete); XCTAssertTrue(r.truncationReasons.contains(.depthLimit))
        XCTAssertEqual(r.matches.count, 1); assertNoMutation(b)
    }

    func testUnreadableChildBranchIsIncomplete() {
        let b = graph(["root": ["bad", "hit"]], matches: ["hit"])
        b.inject(AXFailure(kind: .timeout, nativeCode: -25202, context: .childRead), for: .child("root", 0))
        let r = run(b); XCTAssertEqual(r.verdict, .incomplete); XCTAssertEqual(r.failedReads.first?.nativeCode, -25202); assertNoMutation(b)
    }

    func testWideTreeUsesIndexedPagesAndCompletes() {
        let children = (0..<300).map { "n\($0)" }; let b = graph(["root": children])
        let r = run(b, pageSize: 17); XCTAssertEqual(r.verdict, .notFoundComplete); XCTAssertEqual(r.visitedCount, 301)
        XCTAssertTrue(b.calls.contains { if case .child("root", 299) = $0 { return true }; return false }); assertNoMutation(b)
    }

    func testCycleAndDuplicateReferencesAreVisitedOnce() {
        let b = graph(["root": ["a"], "a": ["root", "root"]])
        let r = run(b); XCTAssertEqual(r.verdict, .notFoundComplete); XCTAssertEqual(r.visitedCount, 2); assertNoMutation(b)
    }

    func testExactNodeCapCompletesWhenScopeHasExactlyThatManyNodes() {
        let b = graph(["root": ["a", "b"]]); let r = run(b, nodes: 3)
        XCTAssertEqual(r.verdict, .notFoundComplete); XCTAssertEqual(r.visitedCount, 3); assertNoMutation(b)
    }

    func testNodeCapWithUnvisitedUniqueNodeIsIncomplete() {
        let b = graph(["root": ["a", "b", "c"]]); let r = run(b, nodes: 3)
        XCTAssertEqual(r.verdict, .incomplete); XCTAssertTrue(r.truncationReasons.contains(.nodeLimit)); assertNoMutation(b)
    }

    func testDeadlineExpiresMidPage() {
        let clock = FakeNativeClock(); let b = graph(["root": ["a", "b", "c"]])
        b.onCall = { call in if case .child("root", 0) = call { clock.advance(by: 1_000) } }
        let r = run(b, clock: clock, duration: 100, parentDuration: 10_000)
        XCTAssertEqual(r.verdict, .incomplete); XCTAssertTrue(r.truncationReasons.contains(.deadline)); assertNoMutation(b)
    }

    func testTwoMatchesStopEarly() {
        let b = graph(["root": ["a", "b", "later"], "later": ["unread"]], matches: ["a", "b"])
        let r = run(b); XCTAssertEqual(r.verdict, .ambiguous)
        XCTAssertFalse(b.calls.contains { if case .count("later") = $0 { return true }; return false }); assertNoMutation(b)
    }

    func testCompleteUniqueAndCompleteAbsence() {
        let unique = graph(["root": ["a"]], matches: ["a"]); let one = run(unique)
        XCTAssertEqual(one.verdict, .unique); XCTAssertEqual(one.matches.count, 1); XCTAssertTrue(one.truncationReasons.isEmpty); assertNoMutation(unique)
        let absent = graph(["root": ["a"]]); let none = run(absent)
        XCTAssertEqual(none.verdict, .notFoundComplete); XCTAssertTrue(none.matches.isEmpty); assertNoMutation(absent)
    }

    func testIdentityComparisonFailureFailsClosed() {
        let b = graph(["root": ["a"]]); b.injectEqualityFailure(AXFailure(kind: .nativeFailure, context: .identityComparison))
        let r = run(b); XCTAssertEqual(r.verdict, .incomplete); XCTAssertTrue(r.truncationReasons.contains(.identityComparisonFailure)); assertNoMutation(b)
    }

    func testChildDeadlineCannotRefreshAlmostExpiredParent() throws {
        let clock = FakeNativeClock(now: 0); let b = graph(["root": ["child"]])
        b.onCall = { call in if case .count("root") = call { clock.advance(by: 6) } }
        let generation = Generation()
        let parent = AXCallContext(deadline: try NativeDeadline.after(nanoseconds: 100, clock: clock), cancellation: generation,
                                   expectedGeneration: generation.currentGeneration, token: nil, perCallCapNanoseconds: 70)
        clock.advance(by: 95)
        var limits = AXTraversalLimits(); limits.perCallCapNanoseconds = 500
        let resolver = AXTraversalResolver(backend: b, limits: limits)
        let r = resolver.resolve(root: b.handle("root"), scopeDescription: "test", parentContext: parent) { _, _ in false }
        XCTAssertEqual(r.verdict, .incomplete); XCTAssertTrue(r.truncationReasons.contains(.deadline))
        XCTAssertTrue(b.calls.contains { if case .count("root") = $0 { return true }; return false })
        XCTAssertFalse(b.calls.contains { if case .child = $0 { return true }; return false })
    }

    func testCancelledParentHasTypedCancellationTruncation() throws {
        let clock = FakeNativeClock(); let b = graph(["root": []])
        let generation = NativeCancellationGenerationToken()
        let expected = generation.currentGeneration
        _ = try generation.advance()
        let parent = AXCallContext(deadline: try NativeDeadline.after(nanoseconds: 10_000, clock: clock), cancellation: generation,
                                   expectedGeneration: expected, token: nil, perCallCapNanoseconds: 100)
        let resolver = AXTraversalResolver(backend: b)
        let r = resolver.resolve(root: b.handle("root"), scopeDescription: "test", parentContext: parent) { _, _ in false }
        XCTAssertEqual(r.verdict, .incomplete); XCTAssertTrue(r.truncationReasons.contains(.cancelled))
        XCTAssertFalse(r.truncationReasons.contains(.deadline)); XCTAssertTrue(b.calls.isEmpty)
    }

    func testInvalidConfiguredBoundsReturnIncomplete() throws {
        let b = graph(["root": []]); var limits = AXTraversalLimits(); limits.pageSize = 0
        let resolver = AXTraversalResolver(backend: b, limits: limits)
        let generation = Generation()
        let parent = AXCallContext(deadline: try NativeDeadline.after(nanoseconds: 10_000, clock: FakeNativeClock()), cancellation: generation,
                                   expectedGeneration: generation.currentGeneration, token: nil, perCallCapNanoseconds: 100)
        let r = resolver.resolve(root: b.handle("root"), scopeDescription: "test", parentContext: parent) { _, _ in false }
        XCTAssertEqual(r.verdict, .incomplete); XCTAssertTrue(r.truncationReasons.contains(.invalidBounds)); XCTAssertTrue(b.calls.isEmpty)
    }

    func testInvalidParentCallCapReturnsIncomplete() throws {
        let clock = FakeNativeClock(); let b = graph(["root": []]); let generation = Generation()
        let parent = AXCallContext(deadline: try NativeDeadline.after(nanoseconds: 10_000, clock: clock), cancellation: generation,
                                   expectedGeneration: generation.currentGeneration, token: nil, perCallCapNanoseconds: 0)
        let r = AXTraversalResolver(backend: b).resolve(root: b.handle("root"), scopeDescription: "test", parentContext: parent) { _, _ in false }
        XCTAssertEqual(r.verdict, .incomplete); XCTAssertTrue(r.truncationReasons.contains(.invalidBounds)); XCTAssertTrue(b.calls.isEmpty)
    }
}
