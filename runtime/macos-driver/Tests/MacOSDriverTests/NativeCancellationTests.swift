import Darwin
import Foundation
import XCTest
@testable import MacOSDriver

final class NativeCancellationTests: XCTestCase {
    private func action() throws -> (Journal, NativeRecoveryIndex, NativeDispatchPermit) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let index = NativeRecoveryIndex(directory: root.appendingPathComponent("session"))
        let journal = try Journal(directory: root.appendingPathComponent("journal"), recoveryIndex: index)
        let deadline = DispatchTime.now().uptimeNanoseconds + 10_000_000_000
        let fingerprint = try journal.beginNativeAction(actionID: "a", idempotencyKey: "k", canonicalRequest: Data("r".utf8),
            leaseEpoch: "l", workerEpoch: 1, deadlineNanoseconds: deadline)
        return (journal, index, .init(permitID: "p", actionID: "a", requestFingerprint: fingerprint, leaseEpoch: "l", workerEpoch: 1, deadlineNanoseconds: deadline))
    }
    func testCancelAfterIntentRevokesBeforePermitAndRepeatsWithoutDispatch() throws {
        let (journal, index, permit) = try action()
        XCTAssertTrue(try journal.revokeNativeActionBeforeDispatch(actionID: "a"))
        XCTAssertFalse(try journal.revokeNativeActionBeforeDispatch(actionID: "a"))
        XCTAssertThrowsError(try journal.commitNativeDispatchPermit(permit))
        XCTAssertNoThrow(try index.ensureMutationAdmission())
        XCTAssertThrowsError(try journal.revokeNativeActionBeforeDispatch(actionID: "not-admitted"))
    }
    func testCancelAfterPermitAndAfterApplicationCommitNeverMeansRollback() throws {
        let (journal, index, permit) = try action(); try journal.commitNativeDispatchPermit(permit)
        XCTAssertFalse(try journal.revokeNativeActionBeforeDispatch(actionID: "a"))
        try journal.recordNativeCancellationRequested(actionID: "a", targetRequestID: "a", controlRequestID: "cancel")
        let ack = NativeWorkerCancelAck(targetRequestID: "a", controlRequestID: "cancel", acknowledged: true)
        try journal.recordNativeCancellationAcknowledgement(ack)
        XCTAssertNoThrow(try journal.recordNativeCancellationAcknowledgement(ack))
        XCTAssertThrowsError(try journal.recordNativeCancellationAcknowledgement(.init(targetRequestID: "other", controlRequestID: "cancel", acknowledged: true)))
        XCTAssertThrowsError(try journal.recordNativeCancellationAcknowledgement(.init(targetRequestID: "a", controlRequestID: "cancel", acknowledged: false)))
        XCTAssertThrowsError(try index.ensureMutationAdmission())
        try journal.recordNativeDispatchReport(actionID: "a", permit: permit,
            report: .init(dispatch: .dispatched, outcome: .completed, verification: .unverified, cleanup: .notRequired, emittedUnits: 1))
        XCTAssertEqual(try journal.nativeActionStatus(idempotencyKey: "k", requestID: "s").report?.dispatch, .dispatched)
        XCTAssertFalse(try journal.revokeNativeActionBeforeDispatch(actionID: "a"))
    }
    func testClientDeathRequestsStopPromptlyOnceAndMonitorDoesNotOwnSocket() throws {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        defer { close(fds[0]) }
        let disconnected = expectation(description: "client lost"); disconnected.assertForOverFulfill = true
        let start = DispatchTime.now().uptimeNanoseconds
        let monitor = NativeClientDisconnectMonitor(fd: fds[0]) { disconnected.fulfill() }
        close(fds[1])
        wait(for: [disconnected], timeout: 0.25)
        XCTAssertLessThan(DispatchTime.now().uptimeNanoseconds - start, 250_000_000)
        monitor.stop(); monitor.stop()
        XCTAssertNotEqual(fcntl(fds[0], F_GETFD), -1)
    }
    func testStoppingMonitorDoesNotCancelCompletedActionOnLaterDisconnect() throws {
        var fds: [Int32] = [0, 0]; XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        defer { close(fds[0]); close(fds[1]) }
        let monitor = NativeClientDisconnectMonitor(fd: fds[0]) { XCTFail("completed action must not be cancelled") }
        monitor.stop()
        shutdown(fds[1], SHUT_RDWR)
    }
}
