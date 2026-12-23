import Foundation
import XCTest
@testable import MacOSDriver

final class CaptureTimingTests: XCTestCase {
    private func receipt() -> CaptureReceipt {
        CaptureReceipt(artifactID:"test",path:"/tmp/owned.mp4",mimeType:"video/mp4",width:2,height:2,
                       sha256:String(repeating:"a",count:64),createdAt:"2026-10-30T00:00:00Z",kind:"recording")
    }
    func testRecordingTimingEncodesIndependentLifecycleBoundaries() throws {
        var value=receipt()
        value.recordingReadyUptimeNS="100";value.finalizationStartedUptimeNS="6100";value.finalizationFinishedUptimeNS="6200"
        let object=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(value)) as? [String:Any])
        XCTAssertEqual(object["recording_ready_uptime_ns"] as? String,"100")
        XCTAssertEqual(object["finalization_started_uptime_ns"] as? String,"6100")
        XCTAssertEqual(object["finalization_finished_uptime_ns"] as? String,"6200")
    }
    func testAbsentTimingIsOmittedInsteadOfFabricatedZero() throws {
        let object=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(receipt())) as? [String:Any])
        XCTAssertNil(object["recording_ready_uptime_ns"])
        XCTAssertNil(object["finalization_started_uptime_ns"])
        XCTAssertNil(object["finalization_finished_uptime_ns"])
    }
}
