import Foundation
import XCTest
@testable import MacOSDriver

final class NativeProfileTests: XCTestCase {
    func record() throws -> NativeProfileRecord {
        let f = try NativeSemanticFixture()
        return .init(token: "token", bundle: "test.owned-fixture", pid: 44, processStart: "process", window: "owned",
            destination: "owned", digest: "digest", baseline: ["old"], state: "prepared", expires: 100,
            submitKeyDigest: nil, schemaVersion: 2, draftRef: f.ref, destinationRef: f.ref, submitRef: f.ref,
            windowInstanceID: "fixture.instance.owned")
    }
    func testPreparedIdentityAndLeaseAreBothRequired() throws {
        let r = try record()
        XCTAssertNoThrow(try NativeProfileGuard.requireSubmittable(r, leaseOwned: true, now: 99))
        XCTAssertThrowsError(try NativeProfileGuard.requireSubmittable(r, leaseOwned: false, now: 99))
        XCTAssertThrowsError(try NativeProfileGuard.requireSubmittable(r, leaseOwned: true, now: 100))
        var changed = r; changed.windowInstanceID = nil
        XCTAssertThrowsError(try NativeProfileGuard.requireSubmittable(changed, leaseOwned: true, now: 99))
    }
    func testLegacyAndEveryPossibleSubmitStateCannotRedispatch() throws {
        var r = try record(); r.schemaVersion = nil
        XCTAssertThrowsError(try NativeProfileGuard.requireSubmittable(r, leaseOwned: true, now: 1)) {
            XCTAssertEqual(($0 as? DriverError)?.code, "MIGRATION_REQUIRED")
        }
        r.schemaVersion = 2
        for state in ["dispatch_possible", "submitted_unknown", "accepted", "expired"] {
            r.state = state
            XCTAssertThrowsError(try NativeProfileGuard.requireSubmittable(r, leaseOwned: true, now: 1))
        }
        r.state = "prepared"; r.submitKeyDigest = "used"
        XCTAssertThrowsError(try NativeProfileGuard.requireSubmittable(r, leaseOwned: true, now: 1))
    }
    func testMixedWindowWorkerAndProcessReferencesCannotSubmit() throws {
        let r = try record(); let ref = r.draftRef!
        for key in ["window_token", "worker_epoch", "process_generation", "session_epoch", "producer_id", "snapshot_generation"] {
            var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ref)) as! [String: Any]
            object[key] = key == "snapshot_generation" ? 2 : "other"
            let changed = try JSONDecoder().decode(NativeTargetRef.self, from: JSONSerialization.data(withJSONObject: object))
            XCTAssertThrowsError(try NativeProfileGuard.requireSameScope([ref, changed], processGeneration: "process"))
        }
    }
    func testOnlyOneNewCausalPublicReceiptCanAccept() {
        XCTAssertEqual(NativeProfileGuard.uniqueNewReceipt(matchingIDs: ["new"], allIDs: ["old", "new"], baseline: ["old"]), "new")
        for (matching, all) in [(["old"], ["old"]), (["new"], ["old", "new", "extra"]), (["new", "new"], ["old", "new"]), (["new"], ["old", "new", "new"]), (["forged"], ["old", "new"])] {
            XCTAssertNil(NativeProfileGuard.uniqueNewReceipt(matchingIDs: matching, allIDs: all, baseline: ["old"]))
        }
    }
    func testDurableProfileAfterRestartDoesNotGrantAnInMemoryLease() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let r = try record()
        do { try Journal(directory: root).saveNativeProfile(r) }
        let loaded = try Journal(directory: root).nativeProfile(token: r.token)
        XCTAssertEqual(loaded.draftRef, r.draftRef)
        XCTAssertThrowsError(try NativeProfileGuard.requireSubmittable(loaded, leaseOwned: false, now: 1))
    }
}
