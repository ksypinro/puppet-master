import XCTest
@testable import MacOSDriver

final class NativeAXSnapshotterTests: XCTestCase {
    func testObservationRetainsAndReturnsBackendBoundReferences() throws {
        var root = FakeAXBackend.Node(); root.children = ["button", "secure"]
        root.attributes[(kAXRoleAttribute as String)] = .string(kAXWindowRole as String)
        var button = FakeAXBackend.Node(); button.attributes[kAXRoleAttribute as String] = .string(kAXButtonRole as String)
        button.attributes[kAXTitleAttribute as String] = .string("Save")
        var secure = FakeAXBackend.Node(); secure.attributes[kAXRoleAttribute as String] = .string(kAXTextFieldRole as String)
        secure.attributes[kAXSubroleAttribute as String] = .string(kAXSecureTextFieldSubrole as String)
        secure.attributes[kAXValueAttribute as String] = .string("secret")
        let backend = FakeAXBackend(nodes: ["window": root, "button": button, "secure": secure])
        let fixture = RegistryFixture(backend: backend)
        let snapshotter = NativeAXSnapshotter(backend: backend, registry: fixture.registry, authority: fixture.authority,
            snapshotGeneration: { 9 }, maximumContinuations: 8, ttlNanoseconds: 1000, maxPages: 10, clock: fixture.clock)
        let observation = try snapshotter.observe(window: backend.handle("window"), scopeDescription: "window",
            maximumDepth: 4, maximumNodes: 10, pageSize: 2, includeValues: true, context: try fixture.context())
        XCTAssertEqual(observation.coverage.verdict, .unique)
        XCTAssertEqual(observation.nodes.count, 3)
        XCTAssertNil(observation.nodes[0].parentToken)
        XCTAssertTrue(observation.nodes.dropFirst().allSatisfy { $0.parentToken == observation.nodes[0].token })
        XCTAssertTrue(observation.nodes.allSatisfy { $0.ref != nil })
        XCTAssertEqual(observation.nodes[0].ref?.windowToken, observation.nodes[0].ref?.elementToken)
        let secureNode = try XCTUnwrap(observation.nodes.first { $0.role == (kAXTextFieldRole as String) })
        let value = try XCTUnwrap(secureNode.attributes.first { $0.name == (kAXValueAttribute as String) })
        XCTAssertEqual(value.availability, .redacted)
        XCTAssertNil(value.value)
        XCTAssertThrowsError(try fixture.registry.retainedHandle(for: secureNode.token, authority: fixture.authority,
            backend: FakeAXBackend(), snapshotGeneration: 9, subtreeGeneration: 0, context: try fixture.context()))
    }

    func testLargeDirectChildListReturnsOneUseContinuationAndExpandsFreshly() throws {
        var root = FakeAXBackend.Node(); root.children = ["a"]
        var branch = FakeAXBackend.Node(); branch.children = ["b", "c"]
        let backend = FakeAXBackend(nodes: ["window": root, "a": branch, "b": FakeAXBackend.Node(), "c": FakeAXBackend.Node()])
        let fixture = RegistryFixture(backend: backend)
        let snapshotter = NativeAXSnapshotter(backend: backend, registry: fixture.registry, authority: fixture.authority,
            snapshotGeneration: { 2 }, maximumContinuations: 8, ttlNanoseconds: 10_000_000_000, maxPages: 4, clock: fixture.clock)
        let first = try snapshotter.observe(window: backend.handle("window"), scopeDescription: "window",
            maximumDepth: 1, maximumNodes: 10, pageSize: 1, includeValues: false, context: try fixture.context())
        XCTAssertEqual(first.coverage.verdict, .incomplete)
        let parent = try XCTUnwrap(first.nodes.first { $0.continuationToken != nil })
        let token = try XCTUnwrap(parent.continuationToken)
        let expanded = try snapshotter.expand(NativeExpandPayload(continuationToken: token, limit: 1),
            includeValues: false, context: try fixture.context())
        XCTAssertEqual(expanded.coverage.verdict, .unique)
        XCTAssertEqual(expanded.nodes.count, 2, "nodes: \(expanded.nodes.map { ($0.token, $0.role) }), first: \(first.nodes.map { ($0.token, $0.role, $0.continuationToken) }), failures: \(expanded.coverage.failures)")
        guard expanded.nodes.count == 2 else { return }
        XCTAssertEqual(expanded.nodes[0].token, parent.token)
        XCTAssertEqual(expanded.nodes[1].role, nil)
        XCTAssertNotNil(expanded.nodes[1].ref)
        XCTAssertThrowsError(try snapshotter.expand(NativeExpandPayload(continuationToken: token, limit: 1),
            includeValues: false, context: try fixture.context()))
    }

    func testExpandedPageAttributeFailureCannotClaimCompleteCoverage() throws {
        var root = FakeAXBackend.Node(); root.children = ["branch"]
        var branch = FakeAXBackend.Node(); branch.children = ["leaf"]
        let backend = FakeAXBackend(nodes: ["window": root, "branch": branch, "leaf": .init()])
        let fixture = RegistryFixture(backend: backend)
        let snapshotter = NativeAXSnapshotter(backend: backend, registry: fixture.registry, authority: fixture.authority,
            snapshotGeneration: { 2 }, ttlNanoseconds: 10_000_000_000, maxPages: 4, clock: fixture.clock)
        let first = try snapshotter.observe(window: backend.handle("window"), scopeDescription: "window",
            maximumDepth: 1, maximumNodes: 10, pageSize: 1, includeValues: false, context: try fixture.context())
        let token = try XCTUnwrap(first.nodes.first { $0.continuationToken != nil }?.continuationToken)
        backend.inject(.init(kind: .nativeFailure, context: .attributeRead), for: .attribute("leaf", kAXTitleAttribute as String))
        let expanded = try snapshotter.expand(.init(continuationToken: token, limit: 1),
            includeValues: false, context: try fixture.context())
        XCTAssertEqual(expanded.coverage.verdict, .incomplete)
        XCTAssertTrue(expanded.coverage.truncationReasons.contains("attribute_read_failure"))
        XCTAssertTrue(expanded.nodes.contains { $0.attributes.contains { $0.availability == .failed } })
    }

    func testExhaustedGlobalPageBudgetCannotIssueMoreAuthority() throws {
        var root = FakeAXBackend.Node(); root.children = ["a", "b", "c"]
        let backend = FakeAXBackend(nodes: ["window": root, "a": .init(), "b": .init(), "c": .init()])
        let fixture = RegistryFixture(backend: backend)
        let snapshotter = NativeAXSnapshotter(backend: backend, registry: fixture.registry, authority: fixture.authority,
            snapshotGeneration: { 2 }, ttlNanoseconds: 10_000_000_000, maxPages: 1, clock: fixture.clock)
        let value = try snapshotter.observe(window: backend.handle("window"), scopeDescription: "window",
            maximumDepth: 1, maximumNodes: 10, pageSize: 1, includeValues: false, context: try fixture.context())
        XCTAssertEqual(value.coverage.verdict, .incomplete)
        XCTAssertTrue(value.coverage.truncationReasons.contains("page_limit"))
        XCTAssertTrue(value.nodes.allSatisfy { $0.continuationToken == nil })
    }

    private final class RegistryFixture {
        let backend: FakeAXBackend
        let clock = FakeNativeClock(now: 100)
        let authority = NativeTargetRegistryAuthority(producerID: "producer", sessionEpoch: "session", workerEpoch: "worker",
            processGeneration: "process", process: NativeTargetProcessIdentity(bundleID: "test.app", pid: 44,
                processStartIdentity: "start", executableIdentity: "exe"))
        let registry: NativeTargetRegistry
        init(backend: FakeAXBackend) {
            self.backend = backend
            let identity = authority.process
            registry = NativeTargetRegistry(maximumEntries: 64, maximumTTLNanoseconds: 20_000_000_000,
                clock: { [clock] in clock.nowNanoseconds }, tokenSource: { UUID().uuidString.replacingOccurrences(of: "-", with: "") + UUID().uuidString },
                processIdentityProvider: { identity })
        }
        func context() throws -> AXCallContext {
            let generation = NativeCancellationGeneration(value: 0)
            return AXCallContext(deadline: try NativeDeadline.after(nanoseconds: 10_000_000_000, clock: clock),
                cancellation: FixedGeneration(), expectedGeneration: generation, token: nil, perCallCapNanoseconds: 250_000_000)
        }
    }
}

private final class FixedGeneration: NativeCancellationGenerationSource {
    let currentGeneration = NativeCancellationGeneration(value: 0)
}
