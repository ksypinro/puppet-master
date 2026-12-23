import Darwin
import Foundation
import XCTest
@testable import MacOSDriver

/// No desktop IO: real socket EOF/control parser, fake physical state and emitter,
/// disposable journals. This is deliberately distinct from live latency evidence.
final class NativeRecoveryQualificationTests: XCTestCase {
    private func root() -> URL {
        let value = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: value) }
        return value
    }

    func testRealControlEOFAndMalformedFramesStopHeldPrefixesWithoutReplay() throws {
        for fault in ["eof", "malformed", "wrong_instance", "oversized"] {
            let fixture = try NativeInputPlanFixture()
            let plan = try fixture.prepare(fixture.action("hotkey", ["key": "right",
                "modifiers": ["command", "shift", "option", "control"]])).sequence
            let ledger = try FileNativeHeldInputLedger(directory: root())
            let emitter = NativeRecordingEventEmitter()
            let watchdog = NativeInputWatchdog(ledger: ledger, physical: FakePhysicalUp(), emitter: emitter)
            let token = NativeWatchdogLiveness()
            XCTAssertTrue(token.begin(actionID: plan.actionID, generation: 1))
            var sockets: [Int32] = [-1, -1]
            XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets), 0)
            let reader = sockets[0], writer = sockets[1]
            defer { close(reader); close(writer) }
            let done = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                NativeWatchdogControlMonitor.run(fd: reader, instanceID: "instance", liveness: token)
                done.signal()
            }
            let result = watchdog.execute(plan, permit: fixture.permit, cancellation: token) { unit in
                guard unit.ordinal == 5 else { return } // All modifiers and main key held.
                if fault == "eof" { XCTAssertEqual(shutdown(writer, SHUT_WR), 0) }
                else {
                    let bytes: Data
                    if fault == "wrong_instance" {
                        bytes = try JSONEncoder().encode(NativeWatchdogCancelMessage(instanceID: "foreign",
                            actionID: plan.actionID, generation: 1)) + Data([10])
                    } else { bytes = Data((fault == "oversized" ? String(repeating: "x", count: 512) : "bad\n").utf8) }
                    XCTAssertEqual(bytes.withUnsafeBytes { Darwin.write(writer, $0.baseAddress, $0.count) }, bytes.count)
                }
                XCTAssertEqual(done.wait(timeout: .now() + 2), .success)
                XCTAssertTrue(token.isLost)
            }
            XCTAssertEqual(result.emittedPrefix.count, 5)
            XCTAssertEqual(emitter.units.suffix(5).map(\.virtualKey), [124,59,58,56,55])
            XCTAssertTrue(emitter.units.suffix(5).allSatisfy { $0.kind == .keyUp && $0.ordinal == Int.max })
            XCTAssertTrue(result.cleanupComplete)
            XCTAssertEqual(result.applicationEffect, "unknown")
            let count = emitter.units.count
            XCTAssertEqual(watchdog.execute(plan, permit: fixture.permit,
                cancellation: FakeCancellationToken()).stoppedBy, "duplicate_permit")
            XCTAssertEqual(emitter.units.count, count)
            XCTAssertFalse(try ledger.snapshot().unresolved)
        }
    }

    func testEveryJournalCrashBoundaryReopensWithoutInventingDispatchOrReplaying() throws {
        let faults: [JournalFaultPoint] = [.beforeNativeIntentCommit, .afterNativeIntentCommit,
            .beforeNativePermitCommit, .afterNativePermitCommit, .beforeNativeReportCommit, .afterNativeReportCommit]
        for fault in faults {
            let directory = root(), index = NativeRecoveryIndex(directory: directory.appendingPathComponent("index"))
            let journal = try Journal(directory: directory.appendingPathComponent("journal"), faultPoints: [fault], recoveryIndex: index)
            let deadline = DispatchTime.now().uptimeNanoseconds + 20_000_000_000
            var emitted = 0
            do {
                let fingerprint = try journal.beginNativeAction(actionID: "a", idempotencyKey: "key", canonicalRequest: Data("request".utf8),
                    leaseEpoch: "lease", workerEpoch: 1, deadlineNanoseconds: deadline)
                let permit = NativeDispatchPermit(permitID: "permit", actionID: "a", requestFingerprint: fingerprint,
                    leaseEpoch: "lease", workerEpoch: 1, deadlineNanoseconds: deadline)
                try journal.commitNativeDispatchPermit(permit)
                emitted += 1 // Fake application only; never an OS event.
                try journal.recordNativeDispatchReport(actionID: "a", permit: permit,
                    report: .init(dispatch: .dispatched, outcome: .completed, verification: .unverified,
                                  cleanup: .notRequired, emittedUnits: 1))
                XCTFail("fault did not interrupt")
            } catch {}
            let reopened = try Journal(directory: journal.directory, recoveryIndex: index)
            if fault == .beforeNativeIntentCommit {
                XCTAssertThrowsError(try reopened.nativeActionStatus(idempotencyKey: "key", requestID: "s"))
                XCTAssertNoThrow(try index.ensureMutationAdmission())
            } else {
                let status = try reopened.nativeActionStatus(idempotencyKey: "key", requestID: "s")
                XCTAssertEqual(status.dispatchPermitCommitted,
                    [.afterNativePermitCommit, .beforeNativeReportCommit, .afterNativeReportCommit].contains(fault))
                XCTAssertEqual(status.report != nil, fault == .afterNativeReportCommit)
                XCTAssertThrowsError(try index.ensureMutationAdmission())
                XCTAssertThrowsError(try reopened.beginNativeAction(actionID: "another", idempotencyKey: "key",
                    canonicalRequest: Data("request".utf8), leaseEpoch: "lease", workerEpoch: 2, deadlineNanoseconds: deadline))
                XCTAssertEqual(try reopened.nativeActionStatus(idempotencyKey: "key", requestID: "after").report, status.report)
            }
            XCTAssertEqual(emitted, [.beforeNativeReportCommit, .afterNativeReportCommit].contains(fault) ? 1 : 0)
        }
    }
}
