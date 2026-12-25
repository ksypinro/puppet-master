import Darwin
import Foundation
import XCTest
@testable import MacOSDriver

private final class LockedIPCListeners: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Int32] = []
    func retain(_ fd: Int32) { lock.lock(); storage.append(fd); lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return storage.count }
    deinit { for fd in storage { Darwin.close(fd) } }
}

final class NativeIPCTests: XCTestCase {
    private func tempDirectory() throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp/native-ipc-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return url
    }
    private func identity() throws -> NativeIPCIdentity { try NativeIPCIdentity(instanceID: UUID().uuidString, processStartIdentity: "fixture-start") }
    private func socketPair() throws -> (Int32, Int32) {
        var fds: [Int32] = [0, 0]; guard Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { throw NativeIPCError.io("socketpair") }; return (fds[0], fds[1])
    }
    private func frame(_ body: Data) -> Data { var data = Data(); var n = UInt32(body.count).bigEndian; withUnsafeBytes(of: &n) { data.append(contentsOf: $0) }; data.append(body); return data }

    func testRoundTripAndIndependentLanes() throws {
        let id = try identity(); let dir = try tempDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let work = dir.appendingPathComponent("work.sock").path; let control = dir.appendingPathComponent("control.sock").path
        let w = try NativeIPC.listen(path: work, directory: dir); let c = try NativeIPC.listen(path: control, directory: dir); defer { Darwin.close(w); Darwin.close(c) }
        let client = try NativeClient(workPath: work, controlPath: control, identity: id, timeout: 0.5)
        let queue = DispatchQueue(label: "ipc-test", attributes: .concurrent)
        queue.async { let fd = try? NativeIPC.accept(w, timeout: 1); if let fd { defer { Darwin.close(fd) }; if let req = try? NativeIPC.receiveRequest(fd, identity: id) { Thread.sleep(forTimeInterval: 0.35); try? NativeIPC.send(fd, value: NativeIPCReply(protocolVersion: 1, instanceID: id.instanceID, requestID: req.requestID, payload: Data("work".utf8))) } } }
        queue.async { let fd = try? NativeIPC.accept(c, timeout: 1); if let fd { defer { Darwin.close(fd) }; if let req = try? NativeIPC.receiveRequest(fd, identity: id) { try? NativeIPC.send(fd, value: NativeIPCReply(protocolVersion: 1, instanceID: id.instanceID, requestID: req.requestID, payload: Data("control".utf8))) } } }
        let started = Date(); XCTAssertEqual(try client.request(channel: .control, requestID: "c", payload: Data()).utf8String, "control"); XCTAssertLessThan(Date().timeIntervalSince(started), 0.3)
        XCTAssertEqual(try client.request(channel: .work, requestID: "w", payload: Data()).utf8String, "work")
    }

    func testClientOpensOnlyRequestedLaneAndReconnectsForEachFrame() throws {
        let id = try identity(); let dir = try tempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let work = dir.appendingPathComponent("work.sock").path
        let control = dir.appendingPathComponent("control.sock").path
        let w = try NativeIPC.listen(path: work, directory: dir)
        let c = try NativeIPC.listen(path: control, directory: dir)
        defer { Darwin.close(w); Darwin.close(c) }
        let client = try NativeClient(workPath: work, controlPath: control, identity: id, timeout: 0.5)
        let served = expectation(description: "two one-frame connections")
        DispatchQueue.global().async {
            defer { served.fulfill() }
            for _ in 0..<2 {
                do {
                    let fd = try NativeIPC.accept(c, timeout: 1)
                    defer { Darwin.close(fd) }
                    let req = try NativeIPC.receiveRequest(fd, identity: id)
                    try NativeIPC.send(fd, value: NativeIPCReply(protocolVersion: 1,
                        instanceID: id.instanceID, requestID: req.requestID, payload: req.payload))
                } catch { XCTFail("control exchange failed: \(error)"); return }
            }
        }
        for index in 0..<2 {
            let bytes = Data("control-\(index)".utf8)
            XCTAssertEqual(try client.request(channel: .control, requestID: "c-\(index)", payload: bytes), bytes)
        }
        var descriptor = pollfd(fd: w, events: Int16(POLLIN), revents: 0)
        XCTAssertEqual(Darwin.poll(&descriptor, 1, 0), 0, "unused work lane must have no connection")
        wait(for: [served], timeout: 2)
    }

    func testOversizedAndTruncatedFramesAreExplicit() throws {
        let id = try identity()
        let (a,b) = try socketPair(); defer { Darwin.close(a); Darwin.close(b) }
        var oversized = Data(); var size = UInt32(NativeIPC.maximumFrameSize + 1).bigEndian; withUnsafeBytes(of: &size) { oversized.append(contentsOf: $0) }; XCTAssertEqual(Darwin.write(a, [UInt8](oversized), 4), 4)
        XCTAssertThrowsError(try NativeIPC.receiveRequest(b, identity: id)) { XCTAssertEqual($0 as? NativeIPCError, .oversizedFrame) }
        let (c,d) = try socketPair(); defer { Darwin.close(c); Darwin.close(d) }
        _ = Darwin.write(c, [UInt8](Data([0,0,0,20,0x7b])), 5); Darwin.close(c)
        XCTAssertThrowsError(try NativeIPC.receiveRequest(d, identity: id)) { XCTAssertEqual($0 as? NativeIPCError, .eof) }
        let (e,f) = try socketPair(); defer { Darwin.close(e); Darwin.close(f) }
        let malformed = frame(Data("not-json".utf8)); _ = malformed.withUnsafeBytes { Darwin.write(e, $0.baseAddress!, $0.count) }
        XCTAssertThrowsError(try NativeIPC.receiveRequest(f, identity: id)) { XCTAssertEqual($0 as? NativeIPCError, .malformedFrame) }
    }

    func testWrongVersionAndRequestIDRejected() throws {
        let id = try identity(); let (a,b) = try socketPair(); defer { Darwin.close(a); Darwin.close(b) }
        let request = NativeIPCRequest(protocolVersion: 1, instanceID: id.instanceID, requestID: "right", channel: .work, payload: Data())
        DispatchQueue.global().async { _ = try? NativeIPC.receiveRequest(b, identity: id); try? NativeIPC.send(b, value: NativeIPCReply(protocolVersion: 9, instanceID: id.instanceID, requestID: "wrong", payload: Data())) }
        XCTAssertThrowsError(try NativeIPC.exchange(a, request: request, identity: id)) { XCTAssertEqual($0 as? NativeIPCError, .wrongVersion) }
        let (c,d) = try socketPair(); defer { Darwin.close(c); Darwin.close(d) }
        DispatchQueue.global().async { _ = try? NativeIPC.receiveRequest(d, identity: id); try? NativeIPC.send(d, value: NativeIPCReply(protocolVersion: 1, instanceID: id.instanceID, requestID: "wrong", payload: Data())) }
        XCTAssertThrowsError(try NativeIPC.exchange(c, request: request, identity: id)) { XCTAssertEqual($0 as? NativeIPCError, .wrongRequestID) }
    }

    func testWrongPeerCredentialIsRejected() throws {
        let id = try identity(); let (a,b) = try socketPair(); defer { Darwin.close(a); Darwin.close(b) }
        XCTAssertThrowsError(try NativeIPC.receiveRequest(b, identity: id, expectedPeer: getuid() &+ 1)) { XCTAssertEqual($0 as? NativeIPCError, .peerDenied) }
    }

    func testWrongInstanceHandshakeIsRejected() throws {
        let id = try identity(); let (a,b) = try socketPair(); defer { Darwin.close(a); Darwin.close(b) }
        let forged = NativeIPCRequest(protocolVersion: NativeIPC.protocolVersion, instanceID: "other-instance", requestID: "r", channel: .control, payload: Data())
        let body = try JSONEncoder().encode(forged); let bytes = frame(body)
        _ = bytes.withUnsafeBytes { Darwin.write(a, $0.baseAddress!, $0.count) }
        XCTAssertThrowsError(try NativeIPC.receiveRequest(b, identity: id)) { XCTAssertEqual($0 as? NativeIPCError, .handshakeMismatch) }
    }

    func testSlowReaderTimesOutAndConnectionLossIsExplicit() throws {
        let id = try identity(); let (a,b) = try socketPair(); defer { Darwin.close(a); Darwin.close(b) }
        let request = NativeIPCRequest(protocolVersion: 1, instanceID: id.instanceID, requestID: "slow", channel: .work, payload: Data(repeating: 1, count: 400_000))
        XCTAssertThrowsError(try NativeIPC.exchange(a, request: request, identity: id, timeout: 0.05)) { XCTAssertEqual($0 as? NativeIPCError, .timeout) }
        Darwin.close(b)
        XCTAssertThrowsError(try NativeIPC.exchange(a, request: request, identity: id, timeout: 0.05))
    }

    func testDirectoryAndStaleSocketValidation() throws {
        let dir = try tempDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("service.sock").path
        let listener = try NativeIPC.listen(path: path, directory: dir); Darwin.close(listener)
        try NativeIPC.validateSocket(URL(fileURLWithPath: path)); try NativeIPC.removeStaleSocket(URL(fileURLWithPath: path))
        XCTAssertThrowsError(try NativeIPC.validateSocket(URL(fileURLWithPath: path)))
        let ordinary = dir.appendingPathComponent("ordinary"); try Data().write(to: ordinary)
        XCTAssertThrowsError(try NativeIPC.removeStaleSocket(ordinary)) { XCTAssertEqual($0 as? NativeIPCError, .invalidSocket) }
        let link = dir.appendingPathComponent("link"); try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dir)
        XCTAssertThrowsError(try NativeIPC.validateDirectory(link))
        XCTAssertThrowsError(try NativeIPC.validateDirectory(dir, owner: getuid() &+ 1)) { XCTAssertEqual($0 as? NativeIPCError, .invalidDirectory) }
        let modePath = dir.appendingPathComponent("mode.sock").path
        let modeFD = try NativeIPC.listen(path: modePath, directory: dir); Darwin.close(modeFD)
        XCTAssertEqual(chmod(modePath, mode_t(0o644)), 0)
        XCTAssertThrowsError(try NativeIPC.validateSocket(URL(fileURLWithPath: modePath))) { XCTAssertEqual($0 as? NativeIPCError, .invalidSocket) }
        _ = unlink(modePath)
    }

    func testConcurrentStartupHasOneWinnerWithoutWaitingForever() throws {
        let dir = try tempDirectory(); defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("shared.sock").path
        // Keep successful listeners alive until both attempts finish. Closing one
        // inside its task permits legitimate stale-socket replacement by the other.
        let group = DispatchGroup(); let successes = LockedIPCListeners()
        for _ in 0..<2 { group.enter(); DispatchQueue.global().async { defer { group.leave() }; if let fd = try? NativeIPC.listen(path: path, directory: dir) { successes.retain(fd) } } }
        XCTAssertEqual(group.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(successes.value, 1)
    }
}

private extension Data { var utf8String: String { String(decoding: self, as: UTF8.self) } }
