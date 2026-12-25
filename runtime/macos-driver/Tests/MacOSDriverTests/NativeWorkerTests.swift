import Foundation
import XCTest
@testable import MacOSDriver

private final class FakeWorkerChild: NativeWorkerChild {
    let pid: Int32 = 456
    let processStartIdentity = "worker-start"
    var terminated = 0
    func terminate() throws { terminated += 1 }
}

private final class FakeWorkerChannel: NativeWorkerChannel, @unchecked Sendable {
    var requests: [NativeWorkerRequest] = []
    var callbacks: [@Sendable (Result<NativeWorkerReply, NativeWorkerError>) -> Void] = []
    var autoReply = true
    var autoTimeout = false
    var closed = false
    func submit(_ request: NativeWorkerRequest, timeout: TimeInterval, completion: @escaping @Sendable (Result<NativeWorkerReply, NativeWorkerError>) -> Void) {
        requests.append(request)
        if autoReply || request.command == .cancel { completion(.success(NativeWorkerReply(nonce: request.nonce, epoch: request.epoch, id: request.id, outcome: .completed, payload: Data()))) }
        else if autoTimeout { DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { completion(.failure(.timeout)) } }
        else { callbacks.append(completion) }
    }
    func close() { closed = true }
}

private final class FakeWorkerAdapter: NativeWorkerProcessAdapter {
    let child = FakeWorkerChild()
    let channel = FakeWorkerChannel()
    var identity: String? = "worker-start"
    var launches = 0
    func launch(nonce: String, epoch: UInt64) throws -> (NativeWorkerChild, NativeWorkerChannel) { launches += 1; identity = child.processStartIdentity; return (child, channel) }
    func currentStartIdentity(pid: Int32) -> String? { identity }
}

private final class WorkerResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Result<NativeWorkerReply, NativeWorkerError>?
    func set(_ value: Result<NativeWorkerReply, NativeWorkerError>) { lock.lock(); stored = value; lock.unlock() }
    var value: Result<NativeWorkerReply, NativeWorkerError>? { lock.lock(); defer { lock.unlock() }; return stored }
}

final class NativeWorkerTests: XCTestCase {
    func testResponsiveStatusLaneDespiteHungFakeAndCancellation() throws {
        let adapter = FakeWorkerAdapter()
        let worker = NativeAXWorker(adapter: adapter); try worker.start()
        adapter.channel.autoReply = false
        let done = expectation(description: "status reply")
        worker.submit(.fakeHang) { _ in }
        worker.submit(.cancel) { result in if case .success = result { done.fulfill() } }
        wait(for: [done], timeout: 1)
        XCTAssertEqual(worker.currentState, .ready)
    }

    func testQueueOverflowIsExplicit() throws {
        let adapter = FakeWorkerAdapter()
        let worker = NativeAXWorker(adapter: adapter); try worker.start()
        adapter.channel.autoReply = false
        for _ in 0..<NativeAXWorker.queueLimit { worker.submit(.fakeHang) { _ in } }
        let overflow = expectation(description: "overflow")
        worker.submit(.ping) { result in XCTAssertEqual(result, .failure(.overloaded)); overflow.fulfill() }
        wait(for: [overflow], timeout: 1)
    }

    func testCancellationHasReservedAdmissionWhenReadQueueIsFull() throws {
        let adapter = FakeWorkerAdapter(); let worker = NativeAXWorker(adapter: adapter); try worker.start()
        adapter.channel.autoReply = false
        for _ in 0..<NativeAXWorker.queueLimit { worker.submit(.fakeHang) { _ in } }
        let accepted = expectation(description: "control admission")
        worker.submit(.cancel) { result in
            if case .success = result { accepted.fulfill() }
        }
        wait(for: [accepted], timeout: 1)
        XCTAssertEqual(adapter.channel.requests.last?.command, .cancel)
    }

    func testLateOldEpochReplyRejectedAndReplacementWaitsForFence() throws {
        let adapter = FakeWorkerAdapter()
        let worker = NativeAXWorker(adapter: adapter); try worker.start()
        adapter.channel.autoReply = false
        let result = WorkerResultBox()
        worker.submit(.ping) { result.set($0) }
        try worker.fenceOwnedWorker()
        XCTAssertThrowsError(try worker.start())
        adapter.channel.autoReply = true
        adapter.identity = nil
        try worker.start()
        adapter.channel.callbacks[0](.success(NativeWorkerReply(nonce: adapter.channel.requests[1].nonce, epoch: 1, id: adapter.channel.requests[1].id, outcome: .completed, payload: Data())))
        XCTAssertEqual(result.value, .failure(.staleEpoch))
        XCTAssertEqual(adapter.launches, 2)
    }

    func testOwnedChildTerminationRequiresMatchingStartIdentity() throws {
        let adapter = FakeWorkerAdapter(); let worker = NativeAXWorker(adapter: adapter); try worker.start()
        adapter.identity = "pid-reused"
        try worker.fenceOwnedWorker()
        XCTAssertEqual(adapter.child.terminated, 0)
        XCTAssertEqual(worker.currentState, .fenced)
    }

    func testRunningWorkerCannotBeReplacedWithoutFence() throws {
        let adapter = FakeWorkerAdapter(); let worker = NativeAXWorker(adapter: adapter); try worker.start()
        worker.submit(.fakeHang) { _ in }
        XCTAssertThrowsError(try worker.start())
        XCTAssertEqual(adapter.launches, 1)
    }

    func testWorkerExitsWhenParentChannelsAreLost() throws {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let candidates = [package.appendingPathComponent(".build/out/Products/Debug/macos-driver"), package.appendingPathComponent(".build/debug/macos-driver")]
        guard let executable = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            throw XCTSkip("macos-driver executable is unavailable for the no-op worker process check")
        }
        let adapter = SystemNativeWorkerProcessAdapter(executable: executable.path)
        let nonce = UUID().uuidString + UUID().uuidString
        let (child, channel) = try adapter.launch(nonce: nonce, epoch: 1)
        let ready = DispatchSemaphore(value: 0)
        channel.submit(NativeWorkerRequest(nonce: nonce, epoch: 1, id: UUID().uuidString, command: .ping), timeout: 1) { _ in ready.signal() }
        XCTAssertEqual(ready.wait(timeout: .now() + 1), .success)
        channel.submit(NativeWorkerRequest(nonce: nonce, epoch: 1, id: UUID().uuidString, command: .fakeHang), timeout: 1) { _ in }
        Thread.sleep(forTimeInterval: 0.05)
        channel.close()
        let deadline = DispatchTime.now().uptimeNanoseconds + 2_000_000_000
        while adapter.currentStartIdentity(pid: child.pid) == child.processStartIdentity,
              DispatchTime.now().uptimeNanoseconds < deadline { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertNotEqual(adapter.currentStartIdentity(pid: child.pid), child.processStartIdentity)
    }

    func testWorkerMustCompleteBoundedReadinessBeforeItIsAdmitted() {
        let adapter = FakeWorkerAdapter(); adapter.channel.autoReply = false
        let worker = NativeAXWorker(adapter: adapter, timeout: 0.01)
        XCTAssertThrowsError(try worker.start())
        XCTAssertNotEqual(worker.currentState, .ready)
        XCTAssertEqual(adapter.child.terminated, 1)
        XCTAssertEqual(adapter.launches, 1)
        XCTAssertThrowsError(try worker.start())
        XCTAssertEqual(adapter.launches, 1)
    }

    func testWatchdogFencesTimedOutOwnedWorkerAfterGrace() throws {
        let adapter = FakeWorkerAdapter(); let worker = NativeAXWorker(adapter: adapter, timeout: 0.01)
        try worker.start()
        adapter.channel.autoReply = false; adapter.channel.autoTimeout = true
        let timedOut = expectation(description: "bounded worker timeout")
        worker.submit(.fakeHang) { result in XCTAssertEqual(result, .failure(.timeout)); timedOut.fulfill() }
        wait(for: [timedOut], timeout: 1)
        let deadline = Date().addingTimeInterval(1)
        while adapter.child.terminated == 0, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertEqual(adapter.child.terminated, 1); XCTAssertEqual(worker.currentState, .fenced)
    }

    func testProtocolRejectsStaleEpochAndBoundsPayload() throws {
        let request = NativeWorkerRequest(nonce: String(repeating: "a", count: 64), epoch: 2, id: "x", command: .ping)
        XCTAssertThrowsError(try NativeWorkerProtocol.validate(request, nonce: request.nonce, epoch: 1))
        let reply = NativeWorkerReply(nonce: request.nonce, epoch: 2, id: "x", outcome: .completed, payload: Data(repeating: 0, count: NativeWorkerProtocol.maximumPayload + 1))
        XCTAssertThrowsError(try NativeWorkerProtocol.encode(reply))
    }

    func testInheritedSocketpairRunsOnlyFakeNoOpPing() throws {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let candidates = [package.appendingPathComponent(".build/out/Products/Debug/macos-driver"), package.appendingPathComponent(".build/debug/macos-driver")]
        guard let executable = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            throw XCTSkip("macos-driver executable is unavailable for the no-op worker protocol check")
        }
        let worker = NativeAXWorker(adapter: SystemNativeWorkerProcessAdapter(executable: executable.path), timeout: 1, startupTimeout: 2)
        try worker.start()
        defer { try? worker.fenceOwnedWorker() }
        let reply = expectation(description: "inherited channel ping")
        worker.submit(.ping) { result in
            if case .success(let value) = result, value.outcome == .completed { reply.fulfill() }
        }
        wait(for: [reply], timeout: 2)
        let workCancelled = expectation(description: "hung work cancelled")
        let cancelAcknowledged = expectation(description: "independent control reply")
        let workID = UUID().uuidString
        worker.submit(.fakeHang, requestID: workID) { result in
            if case .success(let value) = result, value.outcome == .cancelled { workCancelled.fulfill() }
        }
        worker.cancel(targetRequestID: workID, controlRequestID: UUID().uuidString) { result in
            if case .success(let value) = result, value.acknowledged { cancelAcknowledged.fulfill() }
        }
        wait(for: [workCancelled, cancelAcknowledged], timeout: 2)
    }
}
