import Darwin
import Foundation
import XCTest
@testable import MacOSDriver

final class NativeWorkerDeadlineTests: XCTestCase {
    private func channel() throws -> (SocketpairWorkerChannel, Int32, Int32) {
        var work: [Int32] = [0, 0], control: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &work), 0)
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &control), 0)
        return (SocketpairWorkerChannel(workFD: work[0], controlFD: control[0]), work[1], control[1])
    }
    func testPartialHeaderCannotRenewWholeExchangeDeadline() throws {
        let (channel, peer, control) = try channel()
        defer { channel.close(); close(peer); close(control) }
        let request = NativeWorkerRequest(nonce: String(repeating: "n", count: 64), epoch: 1, id: "test", command: .ping)
        let done = expectation(description: "partial header timeout")
        let start = DispatchTime.now().uptimeNanoseconds
        channel.submit(request, timeout: 0.06) { result in
            XCTAssertEqual(result, .failure(.timeout)); done.fulfill()
        }
        // The peer never completes the header. One byte does not start a fresh timeout.
        let sender = DispatchQueue(label: "phase4.slow-worker")
        sender.asyncAfter(deadline: .now() + 0.02) { var byte: UInt8 = 0; _ = Darwin.write(peer, &byte, 1) }
        sender.asyncAfter(deadline: .now() + 0.04) { var byte: UInt8 = 0; _ = Darwin.write(peer, &byte, 1) }
        wait(for: [done], timeout: 0.25)
        sender.sync {}
        XCTAssertLessThan(DispatchTime.now().uptimeNanoseconds - start, 250_000_000)
    }
    func testQueuedWorkIncludesLockWaitInDeadlineAndControlRemainsIndependent() throws {
        let (channel, peer, control) = try channel()
        defer { channel.close(); close(peer); close(control) }
        let nonce = String(repeating: "n", count: 64)
        let first = expectation(description: "first bounded work"), second = expectation(description: "queue bounded work")
        channel.submit(.init(nonce: nonce, epoch: 1, id: "first", command: .ping), timeout: 0.12) { _ in first.fulfill() }
        var byte: UInt8 = 0
        var descriptor = pollfd(fd: peer, events: Int16(POLLIN), revents: 0)
        XCTAssertGreaterThan(Darwin.poll(&descriptor, 1, 250), 0)
        XCTAssertEqual(Darwin.read(peer, &byte, 1), 1) // First exchange owns the work lane.
        let start = DispatchTime.now().uptimeNanoseconds
        channel.submit(.init(nonce: nonce, epoch: 1, id: "second", command: .ping), timeout: 0.02) { result in
            XCTAssertEqual(result, .failure(.timeout)); second.fulfill()
        }
        wait(for: [second], timeout: 0.1)
        XCTAssertLessThan(DispatchTime.now().uptimeNanoseconds - start, 100_000_000)
        wait(for: [first], timeout: 0.25)
    }
    func testWaitTransportBudgetTracksPayloadInsteadOfFixedSixSeconds() throws {
        let ref = NativeTargetRef(producerID: "p", sessionEpoch: "s", workerEpoch: "w", processGeneration: "g",
            windowToken: "window", elementToken: "element", snapshotGeneration: 1, subtreeGeneration: 0, expiresAtMonotonicNS: 1000)
        for ms in [1, 1000, 60_000] {
            let request = NativeRequestEnvelope(schema: "macos.driver.native_request", schemaVersion: 2, requestID: "wait",
                operation: .wait, payload: .wait(.init(ref: ref, predicate: .enabled, value: nil, timeoutMS: ms)))
            XCTAssertEqual(NativeServiceLifecycle.readResponseTimeout(request), Double(ms) / 1000 + 0.5)
        }
    }
}
