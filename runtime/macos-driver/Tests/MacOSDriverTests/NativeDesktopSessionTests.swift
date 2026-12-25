import XCTest
@testable import MacOSDriver

final class NativeDesktopSessionTests: XCTestCase {
    private let ready = NativeDesktopSessionSample(accessibility:true,onConsole:true,loginDone:true,locked:false)
    func testReadinessRequiresAffirmativePermissionConsoleLoginAndUnlock() {
        for sample in [NativeDesktopSessionSample(accessibility:false,onConsole:true,loginDone:true,locked:false),
                       .init(accessibility:true,onConsole:false,loginDone:true,locked:false),
                       .init(accessibility:true,onConsole:true,loginDone:false,locked:false),
                       .init(accessibility:true,onConsole:true,loginDone:true,locked:true),
                       .init(accessibility:true,onConsole:true,loginDone:true,locked:nil)] {
            XCTAssertFalse(sample.ready)
        }
        XCTAssertTrue(ready.ready)
    }
    func testMissingLockEvidenceHasSpecificDiagnosticAndCannotGrantReadiness() throws {
        let sample = NativeDesktopSessionSample(accessibility: true, onConsole: true, loginDone: true, locked: nil)
        XCTAssertEqual(sample.blockers, ["lock_state_unavailable"])
        let value = try JSONSerialization.jsonObject(with: JSONEncoder().encode(sample.diagnostic)) as! [String: Any]
        XCTAssertEqual(value["ready"] as? Bool, false)
        XCTAssertEqual(value["blockers"] as? [String], ["lock_state_unavailable"])
        let guardState = NativeDesktopSessionGuard(sample: { sample })
        let f = try NativeSemanticFixture()
        f.service.desktopSessionGuard = guardState
        XCTAssertThrowsError(try f.service.requireDesktopSession(observation: true)) { error in
            XCTAssertTrue(String(describing: error).contains("lock_state_unavailable"))
        }
        XCTAssertTrue(f.shim.actions.isEmpty)
    }
    func testTransientLifecycleGapSurvivesReturnToReady() {
        let guardState=NativeDesktopSessionGuard(sample:{ self.ready })
        let first=guardState.checkpoint();XCTAssertTrue(first.ready)
        guardState.recordGap();guardState.recordGap()
        let after=guardState.checkpoint();XCTAssertTrue(after.ready);XCTAssertGreaterThan(after.revision,first.revision)
    }
    func testPermissionLossInvalidatesReferencesAndRestorationNeedsObservation() throws {
        let f=try NativeSemanticFixture();var current=ready
        f.service.desktopSessionGuard=NativeDesktopSessionGuard(sample:{ current })
        try f.service.requireDesktopSession(observation:true)
        current = .init(accessibility:false,onConsole:true,loginDone:true,locked:false)
        let report=try f.execute("press")
        XCTAssertEqual(report.dispatch,.notDispatched);XCTAssertEqual(report.outcome,.refused)
        XCTAssertTrue(f.shim.actions.isEmpty);XCTAssertNil(f.service.registry)
        current=ready
        XCTAssertThrowsError(try f.service.requireDesktopSession())
        XCTAssertNoThrow(try f.service.requireDesktopSession(observation:true))
        XCTAssertNil(f.service.registry) // Readiness restoration does not resurrect targets.
    }
    func testLifecycleGapAtNativeCallBoundaryNeverInvokesAX() throws {
        let f=try NativeSemanticFixture();let guardState=NativeDesktopSessionGuard(sample:{ self.ready })
        f.service.desktopSessionGuard=guardState;try f.service.requireDesktopSession(observation:true)
        let report=try f.execute("press",beforeNativeCall:{ guardState.recordGap() })
        XCTAssertEqual(report.dispatch,.notDispatched);XCTAssertEqual(report.emittedUnits,0)
        XCTAssertTrue(f.shim.actions.isEmpty);XCTAssertNil(f.service.registry)
    }
    func testPreparedInputCannotContinueAfterGap() throws {
        let f=try NativeInputPlanFixture();let guardState=NativeDesktopSessionGuard(sample:{ self.ready })
        f.rig.service.desktopSessionGuard=guardState;try f.rig.service.requireDesktopSession(observation:true)
        let plan=try f.prepare(f.action("click",["geometry":f.geometry,"button":"left","click_count":1]))
        guardState.recordGap()
        XCTAssertFalse(f.rig.service.validateInputUnit(.init(validationToken:plan.validationToken,ordinal:0),cancellation:FakeCancellationToken()))
        XCTAssertNil(f.rig.service.inputGuardState);XCTAssertNil(f.rig.service.registry)
    }
}
