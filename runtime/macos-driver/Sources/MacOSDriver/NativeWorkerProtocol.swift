import Foundation

enum NativeWorkerCommand: String, Codable, Sendable { case ping, fakeHang, cancel, nativeRequest, nativeAction, nativeInputPrepare, nativeInputGuard }
enum NativeWorkerOutcome: String, Codable, Sendable { case completed, overloaded, timeout, workerLost, staleEpoch, fenced, cancelled }

struct NativeWorkerCancelPayload: Codable, Sendable {
    let targetRequestID: String
    enum CodingKeys: String, CodingKey { case targetRequestID = "target_request_id" }
}

struct NativeWorkerCancelAck: Codable, Sendable, Equatable {
    let targetRequestID: String
    let controlRequestID: String
    let acknowledged: Bool
    enum CodingKeys: String, CodingKey { case targetRequestID = "target_request_id", controlRequestID = "control_request_id", acknowledged }
}

struct NativeWorkerRequest: Codable, Sendable {
    let nonce: String
    let epoch: UInt64
    let id: String
    let command: NativeWorkerCommand
    let payload: Data
    let deadlineNanoseconds: UInt64?
    init(nonce: String, epoch: UInt64, id: String, command: NativeWorkerCommand, payload: Data = Data(), deadlineNanoseconds: UInt64? = nil) {
        self.nonce = nonce; self.epoch = epoch; self.id = id; self.command = command; self.payload = payload; self.deadlineNanoseconds = deadlineNanoseconds
    }
}

struct NativeWorkerReply: Codable, Equatable, Sendable {
    let nonce: String
    let epoch: UInt64
    let id: String
    let outcome: NativeWorkerOutcome
    let payload: Data
}

enum NativeWorkerProtocolError: Error, Equatable { case invalidIdentity, malformed, oversized, staleEpoch, channelLost }

/// Bounded worker frames preserve a 1 MiB request cap and leave encoding headroom for replies
/// under the native IPC response ceiling.
enum NativeWorkerProtocol {
    static let maximumRequestPayload = NativeIPC.maximumFrameSize
    static let maximumPayload = NativeIPC.maximumResponseFrameSize * 3 / 4 - 512
    static let maximumFrame = NativeIPC.maximumResponseFrameSize
    static func validate(_ request: NativeWorkerRequest, nonce: String, epoch: UInt64) throws {
        guard nonce.utf8.count >= 32, request.nonce == nonce, request.epoch == epoch else { throw NativeWorkerProtocolError.staleEpoch }
        guard !request.id.isEmpty, request.id.utf8.count <= 128 else { throw NativeWorkerProtocolError.invalidIdentity }
        guard request.payload.count <= maximumRequestPayload else { throw NativeWorkerProtocolError.oversized }
        if request.command == .cancel {
            guard let cancel = try? JSONDecoder().decode(NativeWorkerCancelPayload.self, from: request.payload),
                  !cancel.targetRequestID.isEmpty, cancel.targetRequestID.utf8.count <= 128 else { throw NativeWorkerProtocolError.invalidIdentity }
        } else if ![.nativeRequest, .nativeAction, .nativeInputPrepare, .nativeInputGuard].contains(request.command) && !request.payload.isEmpty {
            throw NativeWorkerProtocolError.invalidIdentity
        }
        if [.nativeRequest, .nativeAction, .nativeInputPrepare, .nativeInputGuard].contains(request.command) && request.payload.isEmpty { throw NativeWorkerProtocolError.invalidIdentity }
    }
    static func encode(_ reply: NativeWorkerReply) throws -> Data {
        guard reply.payload.count <= maximumPayload else { throw NativeWorkerProtocolError.oversized }
        let data = try JSONEncoder().encode(reply)
        guard data.count <= maximumFrame else { throw NativeWorkerProtocolError.oversized }
        return data
    }
    static func decode(_ data: Data, nonce: String, epoch: UInt64, requestID: String) throws -> NativeWorkerReply {
        guard data.count <= maximumFrame else { throw NativeWorkerProtocolError.oversized }
        guard let reply = try? JSONDecoder().decode(NativeWorkerReply.self, from: data), reply.payload.count <= maximumPayload else { throw NativeWorkerProtocolError.malformed }
        guard reply.nonce == nonce, reply.epoch == epoch, reply.id == requestID else { throw NativeWorkerProtocolError.staleEpoch }
        return reply
    }
}
