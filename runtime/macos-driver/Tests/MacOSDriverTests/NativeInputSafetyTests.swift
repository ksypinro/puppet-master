import CoreGraphics
import Darwin
import Foundation
import XCTest
@testable import MacOSDriver

final class NativeInputSafetyTests: XCTestCase {
    private func sequence() throws -> NativeEventSequence {
        try NativeEventSequence(actionID: "action", workerEpoch: 1,
            deadlineNanoseconds: DispatchTime.now().uptimeNanoseconds + 5_000_000_000,
            units: [unit(.keyDown, key: 0), unit(.keyUp, key: 0, ordinal: 1)])
    }

    private func unit(_ kind: NativeEventKind, key: UInt16? = nil, ordinal: Int = 0,
                      point: NativeDesktopPoint? = nil, button: NativeEventButton? = nil,
                      delta: Int32? = nil, axis: NativeScrollAxis? = nil, click: Int? = nil) -> NativeEventUnit {
        NativeEventUnit(actionID: "action", ordinal: ordinal, kind: kind, point: point,
            button: button, virtualKey: key, modifierFlags: 0, wheelDelta: delta,
            plan: .possiblePress, wheelAxis: axis, clickState: click)
    }

    private func mutatedJSON(_ change: (inout [String: Any]) -> Void) throws -> Data {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(sequence())) as? [String: Any])
        change(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }

    func testDecodingRejectsUnbalancedAndOversizedSequences() throws {
        let unbalanced = try mutatedJSON { $0["units"] = [($0["units"] as! [[String: Any]])[0]] }
        XCTAssertThrowsError(try JSONDecoder().decode(NativeEventSequence.self, from: unbalanced))
        let oversized = try mutatedJSON { $0["units"] = Array(repeating: ($0["units"] as! [[String: Any]])[0], count: 65) }
        XCTAssertThrowsError(try JSONDecoder().decode(NativeEventSequence.self, from: oversized))
        let delayed = try mutatedJSON { $0["interUnitDelayNanoseconds"] = UInt64.max }
        XCTAssertThrowsError(try JSONDecoder().decode(NativeEventSequence.self, from: delayed))
    }

    func testDecodingRejectsMixedEventFieldsAndWrongAction() throws {
        let mixed = try mutatedJSON {
            var units = $0["units"] as! [[String: Any]]
            units[0]["point"] = ["x": 1, "y": 2]
            $0["units"] = units
        }
        XCTAssertThrowsError(try JSONDecoder().decode(NativeEventSequence.self, from: mixed))
        let wrong = try mutatedJSON { $0["actionID"] = "different" }
        XCTAssertThrowsError(try JSONDecoder().decode(NativeEventSequence.self, from: wrong))
    }

    func testValidPhysicalKeyZeroRoundTrips() throws {
        let value = try sequence()
        XCTAssertEqual(try JSONDecoder().decode(NativeEventSequence.self, from: JSONEncoder().encode(value)), value)
        let held = NativeHeldInput.key(virtualKey: 0)
        XCTAssertEqual(try JSONDecoder().decode(NativeHeldInput.self, from: JSONEncoder().encode(held)), held)
    }

    func testDragRequiresOwnedButtonAndBuildsDragEvent() throws {
        let point = NativeDesktopPoint(x: 20, y: 30)!
        let drag = unit(.pointerDrag, point: point, button: .left)
        XCTAssertThrowsError(try NativeEventSequence(actionID: "action", workerEpoch: 1,
            deadlineNanoseconds: 1, units: [drag]))
        XCTAssertEqual(try CGEventEmitter.makeEvent(drag).type, .leftMouseDragged)
    }

    func testClickStateAndHorizontalWheelFieldsWithoutPosting() throws {
        let point = NativeDesktopPoint(x: 20, y: 30)!
        let click = try CGEventEmitter.makeEvent(unit(.pointerDown, point: point, button: .left, click: 2))
        XCTAssertEqual(click.getIntegerValueField(.mouseEventClickState), 2)
        let wheel = try CGEventEmitter.makeEvent(unit(.wheel, point: point, delta: 120, axis: .horizontal))
        XCTAssertEqual(wheel.getIntegerValueField(.scrollWheelEventPointDeltaAxis1), 0)
        XCTAssertNotEqual(wheel.getIntegerValueField(.scrollWheelEventPointDeltaAxis2), 0)
    }

    func testCancellationIsBoundToActionAndGeneration() {
        let state = NativeWatchdogLiveness()
        state.cancel(actionID: "first", generation: 1)
        XCTAssertTrue(state.begin(actionID: "first", generation: 1))
        XCTAssertTrue(state.isCancelled)
        state.finish(generation: 1)
        XCTAssertTrue(state.begin(actionID: "first", generation: 2))
        state.cancel(actionID: "first", generation: 1)
        state.cancel(actionID: "other", generation: 2)
        XCTAssertFalse(state.isCancelled)
        state.cancel(actionID: "first", generation: 2)
        XCTAssertTrue(state.isCancelled)
        state.markLost()
        state.finish(generation: 2)
        XCTAssertTrue(state.isCancelled)
        XCTAssertFalse(state.begin(actionID: "third", generation: 3))
    }

    func testCancelDoesNotWaitForBlockedWorkExchange() throws {
        var work: [Int32] = [-1, -1], response: [Int32] = [-1, -1], live: [Int32] = [-1, -1]
        XCTAssertEqual(pipe(&work), 0)
        XCTAssertEqual(pipe(&response), 0)
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &live), 0)
        defer { Darwin.close(work[0]); Darwin.close(response[1]); Darwin.close(live[1]) }
        let parent = NativeInputWatchdogProcess(instanceID: "instance", pid: getpid(), start: "fake",
            workFD: work[1], responseFD: response[0], livenessFD: live[0])
        let sequence = try sequence()
        let permit = NativeDispatchPermit(permitID: "permit", actionID: sequence.actionID,
            requestFingerprint: String(repeating: "a", count: 64), leaseEpoch: "lease",
            workerEpoch: 1, deadlineNanoseconds: sequence.deadlineNanoseconds)
        let done = expectation(description: "blocked request times out")
        DispatchQueue.global().async {
            _ = try? parent.execute(sequence, permit: permit, timeout: 0.75)
            done.fulfill()
        }
        var ready = pollfd(fd: work[0], events: Int16(POLLIN), revents: 0)
        XCTAssertEqual(Darwin.poll(&ready, 1, 500), 1)
        let start = DispatchTime.now().uptimeNanoseconds
        XCTAssertTrue(parent.cancel(actionID: "action"))
        XCTAssertLessThan(DispatchTime.now().uptimeNanoseconds - start, 250_000_000)
        var control = pollfd(fd: live[1], events: Int16(POLLIN), revents: 0)
        XCTAssertEqual(Darwin.poll(&control, 1, 250), 1)
        var buffer = [UInt8](repeating: 0, count: 512)
        let count = Darwin.recv(live[1], &buffer, buffer.count, Int32(MSG_DONTWAIT))
        XCTAssertGreaterThan(count, 0)
        let message = try JSONDecoder().decode(NativeWatchdogCancelMessage.self,
            from: Data(buffer.prefix(max(0, count - 1))))
        XCTAssertEqual(message.actionID, "action")
        XCTAssertEqual(message.generation, 1)
        wait(for: [done], timeout: 2)
        parent.close()
    }
}
