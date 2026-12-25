import Darwin
import Foundation
import XCTest
@testable import MacOSDriver

final class NativeFaultHookTests: XCTestCase {
    func testNormalBuildIgnoresUntrustedEnvironmentHookRequests() throws {
        if NativeFaultHooks.compiledIn { return }
        let previous = ProcessInfo.processInfo.environment["MACOS_DRIVER_TEST_FAULT_SCOPE"]
        setenv("MACOS_DRIVER_TEST_FAULT_SCOPE", "/untrusted/missing.json", 1)
        defer { if let previous { setenv("MACOS_DRIVER_TEST_FAULT_SCOPE", previous, 1) } else { unsetenv("MACOS_DRIVER_TEST_FAULT_SCOPE") } }
        XCTAssertNoThrow(try NativeFaultHooks.pause("before_call", actionID: "a"))
    }
    func testOwnedBarrierAcknowledgesExactPointAndRejectsReplay() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try RuntimePaths.ensurePrivateDirectory(root)
        defer { try? FileManager.default.removeItem(at: root) }
        let nonce = UUID().uuidString
        let scope = root.appendingPathComponent("scope.json")
        try JSONSerialization.data(withJSONObject: ["schema":"macos.driver.test_fault_scope", "fixture_bundle":"ai.puppetmaster.phase4.run-test",
            "nonce":nonce, "barrier_directory":root.path]).write(to: scope)
        _ = chmod(scope.path, 0o600)
        let release = root.appendingPathComponent("before_call." + nonce + ".release")
        try Data(nonce.utf8).write(to: release); _ = chmod(release.path, 0o600)
        let barrier = NativeFaultBarrier(scope: scope)
        try barrier.pause("before_call", actionID: "a", timeout: 0.1)
        let ack = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("before_call." + nonce + ".entered"))) as! [String:String]
        XCTAssertEqual(ack["action_id"], "a"); XCTAssertEqual(ack["nonce"], nonce)
        XCTAssertThrowsError(try barrier.pause("before_call", actionID: "a", timeout: 0.1))
    }

    func testSelectedBoundarySkipsOnlyPausesAndRejectsInvalidSelection() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try RuntimePaths.ensurePrivateDirectory(root)
        defer { try? FileManager.default.removeItem(at: root) }
        let scope = root.appendingPathComponent("scope.json")
        for selection in ["disabled", "after_unit_1", "invalid"] {
            try JSONSerialization.data(withJSONObject: ["schema":"macos.driver.test_fault_scope",
                "fixture_bundle":"ai.puppetmaster.phase4.run-test", "nonce":UUID().uuidString,
                "barrier_directory":root.path, "point":selection]).write(to: scope)
            _ = chmod(scope.path, 0o600)
            let barrier = NativeFaultBarrier(scope: scope)
            if selection == "invalid" { XCTAssertThrowsError(try barrier.pause("before_call", actionID: "a", timeout: 0.01)) }
            else { XCTAssertNoThrow(try barrier.pause("before_call", actionID: "a", timeout: 0.01)) }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["scope.json"])
    }

    func testPolicyInjectionOnlyDeniesTheDeclaredOwnedFixture() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try RuntimePaths.ensurePrivateDirectory(root)
        defer { try? FileManager.default.removeItem(at: root) }
        let scope = root.appendingPathComponent("scope.json")
        try JSONSerialization.data(withJSONObject: ["schema":"macos.driver.test_fault_scope",
            "fixture_bundle":"ai.puppetmaster.phase4.run-test", "nonce":UUID().uuidString,
            "barrier_directory":root.path, "point":"disabled", "deny_policy":"true"]).write(to: scope)
        _ = chmod(scope.path, 0o600)
        let barrier = NativeFaultBarrier(scope: scope)
        XCTAssertTrue(try barrier.deniesFixture(bundleID: "ai.puppetmaster.phase4.run-test"))
        XCTAssertFalse(try barrier.deniesFixture(bundleID: "com.apple.TextEdit"))
        XCTAssertThrowsError(try HostPolicy.requirePermitted(bundleID: "com.openai.codex"))
    }

    func testMissingOrUntrustedScopeCannotEnableBarriers() {
        XCTAssertThrowsError(try NativeFaultBarrier(scope: URL(fileURLWithPath: "/missing")).pause("before_call", actionID: "a", timeout: 0.01))
        XCTAssertThrowsError(try NativeFaultBarrier(scope: URL(fileURLWithPath: "/missing")).pause("execute_script", actionID: "a"))
    }
}

extension NativeFaultHookTests {
    func testSelfExitScopeOnlyAllowsRecoverableCutsAndBindsWitness() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try RuntimePaths.ensurePrivateDirectory(root)
        defer { try? FileManager.default.removeItem(at: root) }
        let scope = root.appendingPathComponent("scope.json")
        let nonce = UUID().uuidString
        for point in ["after_call", "before_receipt", "after_receipt", "after_permit", "after_unit_0", "disabled"] {
            try JSONSerialization.data(withJSONObject: ["schema":"macos.driver.test_fault_scope",
                "fixture_bundle":"ai.puppetmaster.phase4.run-test", "nonce":nonce,
                "barrier_directory":root.path, "point":point, "exit_after_release":"true"]).write(to: scope)
            _ = chmod(scope.path, 0o600)
            let barrier = NativeFaultBarrier(scope: scope)
            let allowed = ["after_call", "before_receipt", "after_receipt"].contains(point)
            XCTAssertEqual(try barrier.exitsAfterRelease(point), allowed)
            XCTAssertFalse(try barrier.exitsAfterRelease("before_call"))
            if allowed {
                try barrier.recordExit(point, actionID: "a")
                let data = try Data(contentsOf: root.appendingPathComponent(point + "." + nonce + ".exiting"))
                let witness = try JSONSerialization.jsonObject(with: data) as! [String:String]
                XCTAssertEqual(witness["pid"], String(getpid()))
                XCTAssertEqual(witness["process_start"], NativeSupervisor.processStartIdentity())
                XCTAssertEqual(witness["exit_code"], "86")
                XCTAssertEqual(witness["action_id"], "a")
                XCTAssertThrowsError(try barrier.recordExit(point, actionID: "a"))
            } else { XCTAssertThrowsError(try barrier.recordExit(point, actionID: "a")) }
        }
    }

    func testJournalBarrierDoesNotHoldStatusLockInInstrumentedBuild() throws {
        guard NativeFaultHooks.compiledIn else { throw XCTSkip("Requires fault-instrumented offline build") }
        let previous = ProcessInfo.processInfo.environment["MACOS_DRIVER_TEST_FAULT_SCOPE"]
        defer {
            if let previous { setenv("MACOS_DRIVER_TEST_FAULT_SCOPE", previous, 1) }
            else { unsetenv("MACOS_DRIVER_TEST_FAULT_SCOPE") }
        }
        for point in ["before_intent", "after_intent", "before_permit", "after_permit", "before_receipt", "after_receipt"] {
            let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
            try RuntimePaths.ensurePrivateDirectory(root)
            defer { try? FileManager.default.removeItem(at: root) }
            let scope = root.appendingPathComponent("scope.json"), nonce = UUID().uuidString
            try JSONSerialization.data(withJSONObject: ["schema":"macos.driver.test_fault_scope",
                "fixture_bundle":"ai.puppetmaster.phase4.run-test", "nonce":nonce,
                "barrier_directory":root.path, "point":point]).write(to: scope)
            _ = chmod(scope.path, 0o600)
            setenv("MACOS_DRIVER_TEST_FAULT_SCOPE", scope.path, 1)
            let index = NativeRecoveryIndex(directory: root.appendingPathComponent("index"))
            // Journal serializes access with its own lock; this test calls it from two queues on purpose.
            nonisolated(unsafe) let journal = try Journal(directory: root.appendingPathComponent("journal"), recoveryIndex: index)
            let done = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                defer { done.signal() }
                do {
                    let deadline = DispatchTime.now().uptimeNanoseconds + 5_000_000_000
                    let fingerprint = try journal.beginNativeAction(actionID: "a", idempotencyKey: "key",
                        canonicalRequest: Data("request".utf8), leaseEpoch: "lease", workerEpoch: 1, deadlineNanoseconds: deadline)
                    let permit = NativeDispatchPermit(permitID: "permit", actionID: "a", requestFingerprint: fingerprint,
                        leaseEpoch: "lease", workerEpoch: 1, deadlineNanoseconds: deadline)
                    try journal.commitNativeDispatchPermit(permit)
                    try journal.recordNativeDispatchReport(actionID: "a", permit: permit,
                        report: .init(dispatch: .dispatched, outcome: .completed, verification: .unverified,
                                      cleanup: .notRequired, emittedUnits: 1))
                } catch { XCTFail("journal fixture failed: \(error)") }
            }
            let entered = root.appendingPathComponent(point + "." + nonce + ".entered")
            let end = Date().addingTimeInterval(2)
            while !FileManager.default.fileExists(atPath: entered.path), Date() < end { Thread.sleep(forTimeInterval: 0.005) }
            XCTAssertTrue(FileManager.default.fileExists(atPath: entered.path))
            let status = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                _ = try? journal.nativeActionStatus(idempotencyKey: "key", requestID: "status")
                status.signal()
            }
            let responsive = status.wait(timeout: .now() + 0.250)
            let release = root.appendingPathComponent(point + "." + nonce + ".release")
            // Publish an already-private file. Creating mode 0644 then chmod
            // races the production barrier's mandatory ownership/mode check.
            let fd = open(release.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
            XCTAssertGreaterThanOrEqual(fd, 0)
            let bytes = Data(nonce.utf8)
            XCTAssertEqual(bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }, bytes.count)
            XCTAssertEqual(fsync(fd), 0); close(fd)
            XCTAssertEqual(done.wait(timeout: .now() + 3), .success)
            XCTAssertEqual(responsive, .success, point)
        }
    }
}
