import XCTest
@testable import MacOSDriver

final class NativeTargetRegistryTests: XCTestCase {
    private let process = NativeTargetProcessIdentity(bundleID: "test.app", pid: 77, processStartIdentity: "start-a", executableIdentity: "exe-a")
    private var authority: NativeTargetRegistryAuthority { .init(producerID: "producer", sessionEpoch: "session-1", workerEpoch: "worker-1", processGeneration: "proc-1", process: process) }

    func testValidStableReferenceAndSameTitleWindowsUseBackendIdentity() throws {
        let fixture = Fixture()
        let windowA = try fixture.window("window-a")
        let windowB = try fixture.window("window-b")
        let childA = try fixture.element("child-a", window: windowA)
        let ref = try fixture.registry.reference(for: childA, authority: authority)
        XCTAssertNoThrow(try fixture.resolve(ref, window: windowA))
        XCTAssertThrowsError(try fixture.resolve(ref, window: windowB)) { XCTAssertEqual($0 as? NativeTargetRegistryError, .windowMismatch) }
    }

    func testProcessReplacementAndPIDReuseRejectDespiteSameDescriptions() throws {
        let fixture = Fixture(); let window = try fixture.window("window")
        let element = try fixture.element("button", window: window)
        let ref = try fixture.registry.reference(for: element, authority: authority)
        fixture.processBox.value = .init(bundleID: process.bundleID, pid: process.pid, processStartIdentity: "start-b", executableIdentity: "exe-a")
        XCTAssertThrowsError(try fixture.registry.resolve(ref, authority: authority, backend: fixture.backend,
            ancestry: .init(windowToken: window, parentToken: nil), verifiedWindow: try fixture.handle(for: window), verifiedParent: nil,
            snapshotGeneration: 3, subtreeGeneration: 4, context: try fixture.context())) { XCTAssertEqual($0 as? NativeTargetRegistryError, .processIdentityMismatch) }
    }

    func testForgedTokenEpochMismatchExpiryAndCapacityEvictionFailClosed() throws {
        let fixture = Fixture(capacity: 2); let window = try fixture.window("window")
        let first = try fixture.element("one", window: window)
        let ref = try fixture.registry.reference(for: first, authority: authority)
        let forged = NativeTargetRef(producerID: ref.producerID, sessionEpoch: ref.sessionEpoch,
            workerEpoch: ref.workerEpoch, processGeneration: ref.processGeneration, windowToken: ref.windowToken,
            elementToken: String(repeating: "f", count: 64), snapshotGeneration: ref.snapshotGeneration,
            subtreeGeneration: ref.subtreeGeneration, expiresAtMonotonicNS: ref.expiresAtMonotonicNS)
        XCTAssertThrowsError(try fixture.resolve(forged, window: window))
        let changedAuthority = NativeTargetRegistryAuthority(producerID: "producer", sessionEpoch: "session-1", workerEpoch: "worker-2", processGeneration: "proc-1", process: process)
        XCTAssertThrowsError(try fixture.registry.resolve(ref, authority: changedAuthority, backend: fixture.backend,
            ancestry: .init(windowToken: window, parentToken: nil), verifiedWindow: try fixture.handle(for: window), verifiedParent: nil,
            snapshotGeneration: 3, subtreeGeneration: 4, context: try fixture.context())) { XCTAssertEqual($0 as? NativeTargetRegistryError, .authorityMismatch) }
        _ = try fixture.element("two", window: window)
        _ = try fixture.element("three", window: window)
        XCTAssertThrowsError(try fixture.registry.reference(for: first, authority: authority)) { XCTAssertEqual($0 as? NativeTargetRegistryError, .unknownToken) }
    }

    func testExpiryAndVirtualContentReuseReject() throws {
        let fixture = Fixture(); let window = try fixture.window("window")
        let content = NativeVirtualContentIdentity(value: "row-1")
        let token = try fixture.element("row", window: window, content: content)
        let ref = try fixture.registry.reference(for: token, authority: authority)
        XCTAssertThrowsError(try fixture.resolve(ref, window: window, virtualContent: .init(value: "row-2"))) { XCTAssertEqual($0 as? NativeTargetRegistryError, .virtualContentMismatch) }
        fixture.clock.advance(by: 60)
        XCTAssertThrowsError(try fixture.resolve(ref, window: window, virtualContent: content)) { XCTAssertEqual($0 as? NativeTargetRegistryError, .expired) }
    }

    func testParentMismatchAndBackendIdentityReplacementReject() throws {
        let fixture = Fixture(); let window = try fixture.window("window")
        let parent = try fixture.element("parent", window: window)
        let child = try fixture.element("child", window: window, parent: parent)
        let ref = try fixture.registry.reference(for: child, authority: authority)
        XCTAssertThrowsError(try fixture.resolve(ref, window: window)) { XCTAssertEqual($0 as? NativeTargetRegistryError, .parentMismatch) }
        XCTAssertNoThrow(try fixture.resolve(ref, window: window, parent: parent))
        fixture.backend.replaceIdentity(of: "child")
        XCTAssertThrowsError(try fixture.resolve(ref, window: window, parent: parent))
    }

    func testRegistrationRequiresActualDirectBackendAncestry() throws {
        let fixture = Fixture(); let window = try fixture.window("window")
        XCTAssertThrowsError(try fixture.element("orphan", window: window)) { XCTAssertEqual($0 as? NativeTargetRegistryError, .invalidAncestry) }
    }

    private final class Fixture {
        let backend: FakeAXBackend
        let clock = FakeNativeClock(now: 100)
        let processBox = TestProcessBox()
        let registry: NativeTargetRegistry
        private var handles: [String: AXHandle] = [:]
        private var windowHandleByToken: [String: AXHandle] = [:]
        init(capacity: Int = 32) {
            var windowNode = FakeAXBackend.Node()
            windowNode.children = ["child-a", "child-b", "button", "one", "two", "three", "row", "parent"]
            var parentNode = FakeAXBackend.Node(); parentNode.children = ["child"]
            backend = FakeAXBackend(nodes: ["window": windowNode, "window-a": windowNode, "window-b": windowNode,
                "parent": parentNode, "child": FakeAXBackend.Node(), "child-a": FakeAXBackend.Node(), "child-b": FakeAXBackend.Node(),
                "button": FakeAXBackend.Node(), "one": FakeAXBackend.Node(), "two": FakeAXBackend.Node(), "three": FakeAXBackend.Node(),
                "row": FakeAXBackend.Node(), "orphan": FakeAXBackend.Node()])
            processBox.value = NativeTargetProcessIdentity(bundleID: "test.app", pid: 77, processStartIdentity: "start-a", executableIdentity: "exe-a")
            let localClock = clock
            let tokenBox = TestTokenBox()
            registry = NativeTargetRegistry(maximumEntries: capacity, maximumTTLNanoseconds: 100,
                clock: { localClock.nowNanoseconds }, tokenSource: { try tokenBox.next() },
                processIdentityProvider: { [processBox] in processBox.value })
        }
        func window(_ id: String) throws -> String {
            let handle = backend.handle(id)
            let token = try registry.registerWindow(handle, backend: backend, authority: testAuthority,
                snapshotGeneration: 3, subtreeGeneration: 4, ttlNanoseconds: 50, context: context())
            windowHandleByToken[token] = handle
            return token
        }
        func element(_ id: String, window: String, parent: String? = nil, content: NativeVirtualContentIdentity? = nil) throws -> String {
            guard let windowHandle = windowHandleByToken[window] else { throw NativeTargetRegistryError.invalidAncestry }
            let parentHandle = try parent.map(handle(for:))
            let elementHandle = backend.handle(id)
            let token = try registry.registerElement(elementHandle, backend: backend, authority: testAuthority,
                ancestry: .init(windowToken: window, parentToken: parent), verifiedWindow: windowHandle,
                verifiedParent: parentHandle, snapshotGeneration: 3, subtreeGeneration: 4, ttlNanoseconds: 50,
                context: context(), virtualContent: content)
            handles[token] = elementHandle
            return token
        }
        func handle(for token: String) throws -> AXHandle {
            if let handle = handles[token] { return handle }
            if let handle = windowHandleByToken[token] { return handle }
            throw NativeTargetRegistryError.invalidAncestry
        }
        func resolve(_ ref: NativeTargetRef, window: String, parent: String? = nil, virtualContent: NativeVirtualContentIdentity? = nil) throws -> AXHandle {
            guard let windowHandle = windowHandleByToken[window] else { throw NativeTargetRegistryError.invalidAncestry }
            return try registry.resolve(ref, authority: testAuthority, backend: backend,
                ancestry: .init(windowToken: window, parentToken: parent), verifiedWindow: windowHandle,
                verifiedParent: try parent.map(handle(for:)), snapshotGeneration: 3, subtreeGeneration: 4,
                context: context(), virtualContent: virtualContent)
        }
        func context() throws -> AXCallContext {
            let generation = NativeCancellationGeneration(value: 0)
            return AXCallContext(deadline: try NativeDeadline.after(nanoseconds: 1_000_000_000, clock: clock),
                cancellation: TestGeneration(), expectedGeneration: generation, token: nil, perCallCapNanoseconds: 100_000_000)
        }
        private var testAuthority: NativeTargetRegistryAuthority {
            .init(producerID: "producer", sessionEpoch: "session-1", workerEpoch: "worker-1", processGeneration: "proc-1",
                  process: .init(bundleID: "test.app", pid: 77, processStartIdentity: "start-a", executableIdentity: "exe-a"))
        }
    }
}

private final class TestProcessBox { var value: NativeTargetProcessIdentity? }
private final class TestTokenBox {
    private var value = 1
    func next() throws -> String { defer { value += 1 }; return String(format: "%064x", value) }
}
private final class TestGeneration: NativeCancellationGenerationSource { let currentGeneration = NativeCancellationGeneration(value: 0) }
