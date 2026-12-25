import Foundation
import XCTest
@testable import MacOSDriver

final class NativeWatchdogReplyTests: XCTestCase {
    private func plan() throws -> NativeEventSequence {
        try NativeEventSequence(actionID: "action", workerEpoch: 1, deadlineNanoseconds: 100,
            units: [NativeEventUnit(actionID: "action", ordinal: 0, kind: .keyDown, point: nil,
                button: nil, virtualKey: 36, modifierFlags: 0, wheelDelta: nil, plan: .possiblePress),
                    NativeEventUnit(actionID: "action", ordinal: 1, kind: .keyUp, point: nil,
                button: nil, virtualKey: 36, modifierFlags: 0, wheelDelta: nil, plan: .possiblePress)])
    }
    private func receipt(_ ordinal: Int = 0, action: String = "action", kind: NativeEventKind = .keyDown,
                         time: UInt64 = 1, emitted: Bool = true, effect: String = "unknown") -> NativeEventEmissionReceipt {
        .init(actionID: action, ordinal: ordinal, kind: kind, emittedAtMonotonicNS: time, emitted: emitted, applicationEffect: effect)
    }
    private func reply(action: String = "action", prefix: [NativeEventEmissionReceipt]? = nil,
                       cleanup: [NativeEventEmissionReceipt] = [], stop: String? = "cancelled",
                       complete: Bool = true, unresolved: Int = 0, effect: String = "unknown") -> NativeWatchdogSequenceResult {
        .init(actionID: action, emittedPrefix: prefix ?? [receipt()], cleanupReceipts: cleanup,
            stoppedBy: stop, cleanupComplete: complete, unresolvedOwnershipCount: unresolved, applicationEffect: effect)
    }

    func testValidFullPrefixStoppedPrefixAndUncertainNextEmission() throws {
        let sequence = try plan()
        XCTAssertNoThrow(try reply(prefix: [receipt(), receipt(1, kind: .keyUp)], stop: nil).validateExecution(for: sequence))
        XCTAssertNoThrow(try reply(cleanup: [receipt(Int.max, kind: .keyUp)]).validateExecution(for: sequence))
        XCTAssertNoThrow(try reply(prefix: [], stop: "emission_acknowledgement_lost").validateExecution(for: sequence))
        XCTAssertNoThrow(try reply(complete: false, unresolved: 1).validateExecution(for: sequence))
    }

    func testWrongIdentitySkippedDuplicatedOrUnconfirmedEmissionCannotBecomeKnownPrefix() throws {
        let sequence = try plan()
        for value in [reply(action: "other"), reply(effect: "accepted"),
                      reply(prefix: [receipt(action: "other")]), reply(prefix: [receipt(1)]),
                      reply(prefix: [receipt(), receipt()]), reply(prefix: [receipt(kind: .keyUp)]),
                      reply(prefix: [receipt(time: 0)]), reply(prefix: [receipt(emitted: false)]),
                      reply(prefix: [receipt(effect: "accepted")]), reply(stop: nil),
                      reply(prefix: [receipt(), receipt(1, kind: .keyUp)], stop: "emission_acknowledgement_lost")] {
            XCTAssertThrowsError(try value.validateExecution(for: sequence))
        }
    }

    func testMalformedCleanupCannotAssertResolvedOwnership() throws {
        let sequence = try plan()
        for value in [reply(unresolved: -1), reply(unresolved: 1), reply(complete: false, unresolved: 65),
                      reply(cleanup: [receipt(Int.max, kind: .keyDown)]),
                      reply(cleanup: [receipt(1, kind: .keyUp)]),
                      reply(cleanup: [receipt(Int.max, kind: .keyUp, emitted: false)]),
                      reply(cleanup: [receipt(Int.max, kind: .keyUp, effect: "accepted")]),
                      reply(cleanup: Array(repeating: receipt(Int.max, kind: .keyUp), count: 65))] {
            XCTAssertThrowsError(try value.validateExecution(for: sequence))
        }
    }

    func testShutdownRequiresRecoveryIdentityNoExecutionAndConsistentCleanup() throws {
        XCTAssertNoThrow(try reply(action: "recovery", prefix: [], stop: nil).validateShutdown())
        XCTAssertNoThrow(try reply(action: "recovery", prefix: [], stop: "release_failed", complete: false, unresolved: 1).validateShutdown())
        for value in [reply(prefix: [], stop: nil), reply(action: "recovery", stop: nil),
                      reply(action: "recovery", prefix: [], stop: nil, complete: false),
                      reply(action: "recovery", prefix: [], stop: "release_failed"),
                      reply(action: "recovery", prefix: [], stop: nil, unresolved: 1),
                      reply(action: "recovery", prefix: [], stop: nil, effect: "accepted")] {
            XCTAssertThrowsError(try value.validateShutdown())
        }
    }
}
