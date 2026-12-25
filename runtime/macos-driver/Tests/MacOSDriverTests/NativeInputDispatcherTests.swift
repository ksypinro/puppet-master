import Foundation
import XCTest
@testable import MacOSDriver

private final class DispatchTestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false
    func set() { lock.lock(); stored = true; lock.unlock() }
    var value: Bool { lock.lock(); defer { lock.unlock() }; return stored }
}
private final class GuardWorkerChannel: NativeWorkerChannel, @unchecked Sendable {
    let allow: Bool
    let limit: Int
    init(allow: Bool, limit: Int) { self.allow = allow; self.limit = limit }
    func submit(_ request: NativeWorkerRequest, timeout: TimeInterval,
                completion: @escaping @Sendable (Result<NativeWorkerReply, NativeWorkerError>) -> Void) {
        let ordinal = (try? JSONDecoder().decode(NativeInputGuardRequest.self, from: request.payload).ordinal) ?? Int.max
        let payload = request.command == .nativeInputGuard ? (try! JSONEncoder().encode(NativeInputGuardResponse(allowed: allow && ordinal < limit))) : Data()
        completion(.success(.init(nonce: request.nonce, epoch: request.epoch, id: request.id, outcome: .completed, payload: payload)))
    }
    func close() {}
}
private struct GuardWorkerChild: NativeWorkerChild {
    let pid: Int32 = 1
    let processStartIdentity = "fake"
    func terminate() throws {}
}
private struct GuardWorkerAdapter: NativeWorkerProcessAdapter {
    let allow: Bool
    var limit: Int = Int.max
    func launch(nonce: String, epoch: UInt64) throws -> (NativeWorkerChild, NativeWorkerChannel) {
        (GuardWorkerChild(), GuardWorkerChannel(allow: allow, limit: limit))
    }
    func currentStartIdentity(pid: Int32) -> String? { "fake" }
}
private final class RecordingInputProcess: NativeInputProcess, @unchecked Sendable {
    let committed: DispatchTestBox
    let stopAfterFirst: Bool
    let lost: Bool
    let shutdownLost: Bool
    let malformedShutdown: Bool
    let loseFirstEmission: Bool
    let executed = DispatchTestBox()
    let stopped = DispatchTestBox()
    init(committed: DispatchTestBox, lost: Bool = false, stopAfterFirst: Bool = false,
         shutdownLost: Bool = false, malformedShutdown: Bool = false, loseFirstEmission: Bool = false) {
        self.committed = committed; self.lost = lost; self.stopAfterFirst = stopAfterFirst
        self.shutdownLost = shutdownLost; self.malformedShutdown = malformedShutdown
        self.loseFirstEmission = loseFirstEmission
    }
    func execute(_ sequence: NativeEventSequence, permit: NativeDispatchPermit, timeout: TimeInterval,
                 authorizeUnit: (@Sendable (NativeEventUnit) -> Bool)?) throws -> NativeWatchdogSequenceResult {
        executed.set()
        XCTAssertTrue(committed.value, "emission authority must be committed before entering the input process")
        if lost { throw NativeIPCError.eof }
        var receipts: [NativeEventEmissionReceipt] = []
        for unit in sequence.units {
            guard authorizeUnit?(unit) == true else {
                let releases: [NativeEventEmissionReceipt] = receipts.last?.kind == .pointerDown ? [
                    .init(actionID: sequence.actionID, ordinal: Int.max, kind: .pointerUp,
                          emittedAtMonotonicNS: DispatchTime.now().uptimeNanoseconds, emitted: true, applicationEffect: "unknown")] : []
                return .init(actionID: sequence.actionID, emittedPrefix: receipts, cleanupReceipts: releases, stoppedBy: "guard_failed",
                    cleanupComplete: true, unresolvedOwnershipCount: 0, applicationEffect: "unknown")
            }
            if loseFirstEmission {
                return .init(actionID: sequence.actionID, emittedPrefix: [], cleanupReceipts: [],
                    stoppedBy: "emission_acknowledgement_lost", cleanupComplete: true,
                    unresolvedOwnershipCount: 0, applicationEffect: "unknown")
            }
            receipts.append(.init(actionID: unit.actionID, ordinal: unit.ordinal, kind: unit.kind,
                emittedAtMonotonicNS: DispatchTime.now().uptimeNanoseconds, emitted: true, applicationEffect: "unknown"))
            if stopAfterFirst { break }
        }
        return .init(actionID: sequence.actionID, emittedPrefix: receipts, cleanupReceipts: [], stoppedBy: stopAfterFirst ? "cancelled" : nil,
            cleanupComplete: true, unresolvedOwnershipCount: 0, applicationEffect: "unknown")
    }
    func cancel(actionID: String) -> Bool { true }
    func close() {}
    func shutdown(timeout: TimeInterval) throws -> NativeWatchdogSequenceResult {
        stopped.set()
        if shutdownLost { throw NativeIPCError.eof }
        return .init(actionID: "recovery", emittedPrefix: [], cleanupReceipts: [], stoppedBy: nil,
            cleanupComplete: true, unresolvedOwnershipCount: malformedShutdown ? 1 : 0, applicationEffect: "unknown")
    }
}

final class NativeInputDispatcherTests: XCTestCase {
    private func run(allow: Bool, lost: Bool, cancel: Bool = false, cancelAfterCommit: Bool = false, stopAfterFirst: Bool = false,
                     shutdownLost: Bool = false, malformedShutdown: Bool = false, loseFirstEmission: Bool = false) throws {
        let worker = NativeAXWorker(adapter: GuardWorkerAdapter(allow: allow)); try worker.start()
        defer { try? worker.fenceOwnedWorker() }
        let committed = DispatchTestBox()
        let process = RecordingInputProcess(committed: committed, lost: lost, stopAfterFirst: stopAfterFirst,
            shutdownLost: shutdownLost, malformedShutdown: malformedShutdown, loseFirstEmission: loseFirstEmission)
        let dispatcher = NativeInputDispatcher(factory: { process })
        let deadline = DispatchTime.now().uptimeNanoseconds + 5_000_000_000
        let unit = NativeEventUnit(actionID: "action", ordinal: 0, kind: .pointerMove,
            point: NativeDesktopPoint(x: 1, y: 2), button: nil, virtualKey: nil,
            modifierFlags: 0, wheelDelta: nil, plan: .noStateChange)
        let second = NativeEventUnit(actionID: "action", ordinal: 1, kind: .pointerMove,
            point: NativeDesktopPoint(x: 3, y: 4), button: nil, virtualKey: nil,
            modifierFlags: 0, wheelDelta: nil, plan: .noStateChange)
        let prepared = NativePreparedInput(sequence: try .init(actionID: "action", workerEpoch: 1,
            deadlineNanoseconds: deadline, units: stopAfterFirst ? [unit, second] : [unit]), validationToken: "worker-issued")
        let permit = NativeDispatchPermit(permitID: "permit", actionID: "action", requestFingerprint: String(repeating: "a", count: 64),
            leaseEpoch: "lease", workerEpoch: 1, deadlineNanoseconds: deadline)
        if cancel { XCTAssertTrue(dispatcher.cancel(actionID: "action")) }
        let done = expectation(description: "input lifecycle")
        dispatcher.execute(prepared, permit: permit, worker: worker, commit: { committed.set(); if cancelAfterCommit { _ = dispatcher.cancel(actionID: "action") } }) { report, didCommit in
            if cancel {
                XCTAssertFalse(didCommit); XCTAssertEqual(report.dispatch, .notDispatched)
            } else if cancelAfterCommit {
                XCTAssertTrue(didCommit); XCTAssertEqual(report.dispatch, .notDispatched)
                XCTAssertEqual(report.outcome, .cancelled)
                XCTAssertEqual(report.cleanup, malformedShutdown ? .unresolved : .complete)
                XCTAssertFalse(process.executed.value); XCTAssertTrue(process.stopped.value)
            } else if lost {
                XCTAssertTrue(didCommit); XCTAssertEqual(report.dispatch, .unknown); XCTAssertEqual(report.cleanup, .unknown)
            } else if loseFirstEmission {
                XCTAssertTrue(didCommit); XCTAssertEqual(report.dispatch, .unknown); XCTAssertEqual(report.outcome, .unknown)
                XCTAssertEqual(report.emittedUnits, 0, "zero confirmed events does not prove zero events")
                XCTAssertEqual(report.cleanup, shutdownLost ? .unknown : .complete)
            } else if shutdownLost || malformedShutdown {
                XCTAssertTrue(didCommit); XCTAssertTrue(process.stopped.value)
                XCTAssertEqual(report.dispatch, allow ? .dispatched : .notDispatched)
                XCTAssertEqual(report.emittedUnits, allow ? 1 : 0)
                XCTAssertEqual(report.outcome, .unknown); XCTAssertEqual(report.cleanup, .unknown)
                XCTAssertEqual(report.verification, .unknown)
            } else if stopAfterFirst {
                XCTAssertTrue(didCommit); XCTAssertEqual(report.dispatch, .dispatched)
                XCTAssertEqual(report.outcome, .cancelled); XCTAssertEqual(report.emittedUnits, 1)
                XCTAssertEqual(report.cleanup, .complete); XCTAssertEqual(report.verification, .unverified)
            } else if allow {
                XCTAssertTrue(didCommit); XCTAssertEqual(report.dispatch, .dispatched)
                XCTAssertEqual(report.emittedUnits, 1); XCTAssertEqual(report.verification, .unverified)
                XCTAssertEqual(report.cleanup, .complete)
            } else {
                XCTAssertEqual(report.dispatch, .notDispatched); XCTAssertEqual(report.emittedUnits, 0)
            }
            done.fulfill()
        }
        wait(for: [done], timeout: 2)
    }
    func testTargetLossAfterDragDownPreservesUnknownAndCleanup() throws {
        let f = try NativeInputPlanFixture()
        let endpoint: [String: Any] = ["ref": try JSONSerialization.jsonObject(with: JSONEncoder().encode(f.rig.ref)), "geometry": f.geometry]
        let prepared = try f.prepare(f.action("drag", ["source": endpoint, "destination": endpoint]))
        let worker = NativeAXWorker(adapter: GuardWorkerAdapter(allow: true, limit: 2)); try worker.start()
        defer { try? worker.fenceOwnedWorker() }
        let committed = DispatchTestBox()
        let process = RecordingInputProcess(committed: committed)
        let dispatcher = NativeInputDispatcher(factory: { process })
        let done = expectation(description: "target lost after down")
        dispatcher.execute(prepared, permit: f.permit, worker: worker, commit: { committed.set() }) { report, didCommit in
            XCTAssertTrue(didCommit)
            XCTAssertEqual(report.dispatch, .dispatched); XCTAssertEqual(report.emittedUnits, 2)
            XCTAssertEqual(report.outcome, .unknown); XCTAssertEqual(report.verification, .unverified)
            XCTAssertEqual(report.cleanup, .complete)
            XCTAssertTrue(report.message?.contains("guard_failed") == true)
            done.fulfill()
        }
        wait(for: [done], timeout: 2)
    }
    func testKnownCancelledPrefixRemainsDispatchedAndUnverified() throws { try run(allow: true, lost: false, stopAfterFirst: true) }
    func testWorkerAuthorizesEveryUnitAfterCommit() throws { try run(allow: true, lost: false) }
    func testFailedWorkerGuardPreventsEmission() throws { try run(allow: false, lost: false) }
    func testLostInputIPCRemainsUnknown() throws { try run(allow: true, lost: true) }
    func testCancellationAfterCommitBeforeExecuteProvesZeroDispatch() throws { try run(allow: true, lost: false, cancelAfterCommit: true) }
    func testQueuedCancellationStopsBeforeCommit() throws { try run(allow: true, lost: false, cancel: true) }
    func testLostShutdownPreservesKnownFullAndCancelledPrefixes() throws {
        try run(allow: true, lost: false, shutdownLost: true)
        try run(allow: true, lost: false, stopAfterFirst: true, shutdownLost: true)
    }
    func testLostShutdownPreservesKnownZeroDispatch() throws { try run(allow: false, lost: false, shutdownLost: true) }
    func testMalformedShutdownCannotClaimCleanupAfterEmissionOrBeforeExecute() throws {
        try run(allow: true, lost: false, malformedShutdown: true)
        try run(allow: true, lost: false, cancelAfterCommit: true, malformedShutdown: true)
    }
    func testMissingFirstEmissionAcknowledgementNeverProvesZeroDispatch() throws {
        try run(allow: true, lost: false, loseFirstEmission: true)
        try run(allow: true, lost: false, shutdownLost: true, loseFirstEmission: true)
    }
}
