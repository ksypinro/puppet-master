import Foundation
import XCTest
@testable import MacOSDriver

/// Executes the real service/profile/coordinator/journal pipeline. The sole worker channel
/// terminates in an in-memory model; it cannot launch a target, call AX or post input.
final class NativeProfileServiceTests: XCTestCase {
    func testPrepareHoldsOneLeaseSubmitCommitsOnceAndLostAckNeverResubmits() throws {
        let f = try ProfileRig(); f.channel.losePressAck = true
        let prepared = try f.prepare()
        XCTAssertEqual(f.channel.commits, 0); XCTAssertEqual(f.service.activeLeaseCount, 1)
        XCTAssertThrowsError(try MutationLease(directory: f.leaseDirectory))
        let token = prepared["prepare_token"] as! String
        let submitted = try f.service.handle(f.submit(token))
        XCTAssertEqual(submitted["state"] as? String, "unknown"); XCTAssertEqual(f.channel.commits, 1)
        XCTAssertEqual(f.service.activeLeaseCount, 0)
        let record = try f.journal.nativeProfile(token: token)
        XCTAssertEqual(record.state, "submitted_unknown"); XCTAssertNotNil(record.submitActionID)
        XCTAssertThrowsError(try f.service.handle(f.submit(token, key: "different")))
        XCTAssertEqual(f.channel.commits, 1)
        XCTAssertEqual(try f.journal.nativeActionStatus(idempotencyKey: "submit", requestID: "status").report?.dispatch, .unknown)
        XCTAssertThrowsError(try f.journal.requireUnusedProfileKey("submit"))
    }
    func testChangedDraftDestinationAndWindowRefuseBeforeSubmit() throws {
        for change in ["draft", "destination", "window"] {
            let f = try ProfileRig(); let token = try f.prepare()["prepare_token"] as! String
            switch change { case "draft": f.channel.draft = "interference"
            case "destination": f.channel.destination = "elsewhere"
            default: f.channel.instance = "replacement" }
            XCTAssertThrowsError(try f.service.handle(f.submit(token)))
            XCTAssertEqual(f.channel.commits, 0)
        }
    }
    func testServiceRestartLosesPrepareLeaseAndRepeatedPrepareKeyDoesNotEdit() throws {
        let f = try ProfileRig(); let token = try f.prepare()["prepare_token"] as! String
        let writes = f.channel.writes
        XCTAssertThrowsError(try f.prepare()); XCTAssertEqual(f.channel.writes, writes)
        let restarted = NativeFormProfileV2Service(worker: f.worker, coordinator: f.coordinator, journal: f.journal,
            leaseFactory: { try ProfileLeaseAuthority(directory: f.leaseDirectory) })
        XCTAssertThrowsError(try restarted.handle(f.submit(token)))
        XCTAssertEqual(f.channel.commits, 0)
    }
}
private final class ProfileRig {
    let root: URL; let leaseDirectory: URL; let journal: Journal; let channel: ProfileChannel
    let worker: NativeAXWorker; let coordinator: NativeActionCoordinator; let service: NativeFormProfileV2Service
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        leaseDirectory = root.appendingPathComponent("lease")
        let recovery = NativeRecoveryIndex(directory: root.appendingPathComponent("recovery"))
        journal = try Journal(directory: root.appendingPathComponent("journal"), recoveryIndex: recovery)
        channel = try ProfileChannel(); worker = NativeAXWorker(adapter: ProfileAdapter(channel: channel))
        try worker.start()
        coordinator = NativeActionCoordinator(worker: worker, journal: journal, receiptStore: NativeReceiptStore(journal: journal))
        let directory = leaseDirectory
        service = NativeFormProfileV2Service(worker: worker, coordinator: coordinator, journal: journal,
            leaseFactory: { try ProfileLeaseAuthority(directory: directory) })
    }
    deinit { try? FileManager.default.removeItem(at: root) }
    func prepare() throws -> [String: Any] {
        try service.handle(.init(requestID: "prepare", operation: "profile.native.prepare", payload: [
            "bundle_id":"test.owned-fixture", "pid":44, "window_title":"owned", "text":"exact text",
            "destination":"inbox", "allow_replace":true, "idempotency_key":"prepare"]))
    }
    func submit(_ token: String, key: String = "submit") -> DriverRequest {
        .init(requestID: "submit", operation: "profile.native.submit", payload: ["prepare_token":token, "idempotency_key":key])
    }
}
private final class ProfileChild: NativeWorkerChild {
    let pid: Int32 = 44; let processStartIdentity = "fake"
    func terminate() throws {}
}
private struct ProfileAdapter: NativeWorkerProcessAdapter {
    let channel: ProfileChannel
    func launch(nonce: String, epoch: UInt64) throws -> (NativeWorkerChild, NativeWorkerChannel) { (ProfileChild(), channel) }
    func currentStartIdentity(pid: Int32) -> String? { "fake" }
}
private final class ProfileChannel: NativeWorkerChannel, @unchecked Sendable {
    let ref: NativeTargetRef
    var draft = "old"; var destination = "inbox"; var instance = "original"
    var commits = 0; var writes = 0; var losePressAck = false
    init() throws { ref = try NativeSemanticFixture().ref }
    func close() {}
    func observation() -> NativeObservation {
        func node(_ id: String, _ value: String) -> NativeObservedNode {
            .init(token: id, role: "AXTextField", attributes: [
                .init(name: "AXIdentifier", availability: .available, value: .string(id)),
                .init(name: "AXValue", availability: .available, value: .string(value))], ref: ref)
        }
        return .init(generation: 1, scope: .init(description: "owned", maximumDepth: 24, maximumNodes: 100, maximumPages: 1, pageSize: 100),
            nodes: [node("fixture.draft", draft), node("fixture.destination", destination), node("fixture.submit", "submit"), node("fixture.instance." + instance, instance)],
            coverage: .init(verdict: .unique, visitedNodes: 4, truncationReasons: [], failures: []))
    }
    func submit(_ request: NativeWorkerRequest, timeout: TimeInterval,
                completion: @escaping @Sendable (Result<NativeWorkerReply, NativeWorkerError>) -> Void) {
        do {
            var payload = Data()
            if request.command == .nativeRequest { payload = try JSONEncoder().encode(observation()) }
            if request.command == .nativeAction {
                let command = try JSONDecoder().decode(NativeAXActionCommand.self, from: request.payload)
                if command.action.kind == .replace { writes += 1; draft = command.action.text!.text }
                if command.action.kind == .press {
                    commits += 1
                    if losePressAck { completion(.failure(.workerLost)); return }
                }
                payload = try JSONEncoder().encode(NativeAXActionReport(dispatch: .dispatched, outcome: .completed,
                    verification: command.action.kind == .replace ? .verified : .unverified, cleanup: .notRequired, emittedUnits: 1))
            }
            if request.command == .cancel {
                let cancel = try JSONDecoder().decode(NativeWorkerCancelPayload.self, from: request.payload)
                payload = try JSONEncoder().encode(NativeWorkerCancelAck(targetRequestID: cancel.targetRequestID, controlRequestID: request.id, acknowledged: true))
            }
            completion(.success(.init(nonce: request.nonce, epoch: request.epoch, id: request.id, outcome: .completed, payload: payload)))
        } catch { completion(.failure(.workerLost)) }
    }
}

private final class ProfileLeaseAuthority: NativeInputLeaseAuthority {
    let lease: MutationLease
    var leaseEpoch: String { lease.leaseEpoch }
    let canDispatch = true // Test-only authority accepted only by the fake worker channel above.
    init(directory: URL) throws { lease = try MutationLease(directory: directory) }
}

extension NativeProfileServiceTests {
    func testCompositeChildrenUseOneLeaseDistinctKeysAndStopAfterUnknown() throws {
        let f = try ProfileRig()
        let lease = try ProfileLeaseAuthority(directory: f.leaseDirectory)
        let context = try NativeCompositeActionContext(workflowID: "workflow", deadlineNanoseconds: DispatchTime.now().uptimeNanoseconds + 5_000_000_000,
            lease: lease, cancellation: FakeCancellationToken(), coordinator: f.coordinator)
        let data = try JSONSerialization.data(withJSONObject: ["kind":"press", "ref":try JSONSerialization.jsonObject(with:JSONEncoder().encode(f.channel.ref)),
            "idempotency_key":"ignored", "timeout_ms":1000, "delivery":["delivery":"semantic_ax","allow_foreground":true]])
        let action = try JSONDecoder().decode(NativeActionPayload.self, from: data)
        XCTAssertEqual(try context.perform(action: action).dispatch, .dispatched)
        XCTAssertEqual(try context.perform(action: action).dispatch, .dispatched)
        XCTAssertEqual(f.channel.commits, 2)
        let replayContext = try NativeCompositeActionContext(workflowID: "workflow", deadlineNanoseconds: DispatchTime.now().uptimeNanoseconds + 5_000_000_000,
            lease: lease, cancellation: FakeCancellationToken(), coordinator: f.coordinator)
        XCTAssertThrowsError(try replayContext.perform(action: action))
        XCTAssertEqual(f.channel.commits, 2)
        XCTAssertEqual(try f.journal.nativeActionStatus(idempotencyKey:"workflow:step:1",requestID:"status").report?.dispatch, .dispatched)
        XCTAssertEqual(try f.journal.nativeActionStatus(idempotencyKey:"workflow:step:2",requestID:"status").report?.dispatch, .dispatched)
        XCTAssertThrowsError(try MutationLease(directory:f.leaseDirectory))
        f.channel.losePressAck = true
        XCTAssertEqual(try context.perform(action: action).dispatch, .unknown)
        XCTAssertThrowsError(try context.perform(action: action))
        XCTAssertEqual(f.channel.commits, 3)
    }
}
