import Darwin
import Foundation

/// Serialize each lane independently and connect only when it has a request.
/// The service consumes one frame per connection, so every exchange owns its socket.
final class NativeClient: @unchecked Sendable {
    private let workPath: String
    private let controlPath: String
    private let expectedPeer: uid_t
    private let identity: NativeIPCIdentity
    private let workLock = NSLock()
    private let controlLock = NSLock()
    private let timeout: TimeInterval

    init(workPath: String, controlPath: String, identity: NativeIPCIdentity, timeout: TimeInterval = NativeIPC.defaultTimeout, expectedPeer: uid_t = getuid()) throws {
        self.identity = identity; self.timeout = timeout
        self.workPath = workPath; self.controlPath = controlPath; self.expectedPeer = expectedPeer
    }

    func request(channel: NativeIPCChannel, requestID: String, payload: Data) throws -> Data {
        let laneLock = channel == .work ? workLock : controlLock
        laneLock.lock(); defer { laneLock.unlock() }
        let fd = try NativeIPC.connect(path: channel == .work ? workPath : controlPath,
                                      timeout: timeout, expectedPeer: expectedPeer)
        defer { Darwin.close(fd) }
        let request = NativeIPCRequest(protocolVersion: NativeIPC.protocolVersion, instanceID: identity.instanceID, requestID: requestID, channel: channel, payload: payload)
        return try NativeIPC.exchange(fd, request: request, identity: identity, timeout: timeout).payload
    }
}
