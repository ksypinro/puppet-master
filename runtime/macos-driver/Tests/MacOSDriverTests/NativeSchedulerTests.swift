import Darwin
import Foundation
import XCTest
@testable import MacOSDriver

final class NativeSchedulerTests: XCTestCase {
    private func root() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try RuntimePaths.ensurePrivateDirectory(url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    func testCompetingNativeAndBrowserOwnersUseOneLockAndNewEpochAfterRelease() throws {
        let dir = try root()
        var native: MutationLease? = try MutationLease(directory: dir)
        let epoch = try XCTUnwrap(native?.leaseEpoch)
        XCTAssertFalse(try XCTUnwrap(native).canDispatch)
        XCTAssertThrowsError(try MutationLease(directory: dir)) { XCTAssertEqual(($0 as? DriverError)?.code, "LEASE_BUSY") }
        native = nil
        let browser = try MutationLease(directory: dir)
        XCTAssertNotEqual(browser.leaseEpoch, epoch)
        XCTAssertFalse(browser.canDispatch)
        // Nested profile steps receive this authority; attempting a nested lock is refused.
        func profileStep(_ authority: MutationLease) { XCTAssertEqual(authority.leaseEpoch, browser.leaseEpoch) }
        profileStep(browser)
        XCTAssertThrowsError(try MutationLease(directory: dir))
    }
    func testCrashedOwnedLockHolderReleasesOnlyLockNotRecoveryFence() throws {
        let root = try root(), session = root.appendingPathComponent("session")
        try RuntimePaths.ensurePrivateDirectory(session)
        let ready = root.appendingPathComponent("ready")
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        child.arguments = ["-e", "open(my $lock, '>>', $ARGV[0]) or die; chmod(0600, $ARGV[0]); flock($lock, 2) or die; open(my $ready, '>', $ARGV[1]) or die; close($ready); sleep 60;",
            session.appendingPathComponent("desktop-session.lease").path, ready.path]
        child.standardOutput = FileHandle.nullDevice; child.standardError = FileHandle.nullDevice
        try child.run()
        defer { if child.isRunning { kill(child.processIdentifier, SIGKILL); child.waitUntilExit() } }
        let deadline = Date().addingTimeInterval(2)
        while !FileManager.default.fileExists(atPath: ready.path), Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: ready.path))
        XCTAssertThrowsError(try MutationLease(directory: session))
        let index = NativeRecoveryIndex(directory: session)
        _ = try Journal(directory: root.appendingPathComponent("journal"), recoveryIndex: index)
        try index.register(actionID: "unresolved", journalDirectory: root.appendingPathComponent("journal"), leaseEpoch: "old")
        kill(child.processIdentifier, SIGKILL); child.waitUntilExit()
        let next = try MutationLease(directory: session)
        XCTAssertFalse(next.canDispatch)
        XCTAssertThrowsError(try index.ensureMutationAdmission())
    }

    func testCanonicalPathsIgnoreJournalEnvironment() {
        let leasePath = RuntimePaths.desktopSessionDirectory, inputPath = RuntimePaths.inputWatchdogDirectory
        let previous = getenv("MACOS_DRIVER_STATE_DIR").map { String(cString: $0) }
        defer { if let previous { setenv("MACOS_DRIVER_STATE_DIR", previous, 1) } else { unsetenv("MACOS_DRIVER_STATE_DIR") } }
        for state in ["/tmp/phase4-a", "/tmp/phase4-b"] {
            setenv("MACOS_DRIVER_STATE_DIR", state, 1)
            XCTAssertEqual(RuntimePaths.stateDirectory.path, state)
            XCTAssertEqual(RuntimePaths.desktopSessionDirectory, leasePath)
            XCTAssertEqual(RuntimePaths.inputWatchdogDirectory, inputPath)
        }
    }
    func testCrossJournalUnknownRecoverySurvivesOwnerRelease() throws {
        let root = try root(), session = root.appendingPathComponent("session")
        let index = NativeRecoveryIndex(directory: session)
        let first = try Journal(directory: root.appendingPathComponent("a"), recoveryIndex: index)
        let deadline = DispatchTime.now().uptimeNanoseconds + 5_000_000_000
        let fingerprint = try first.beginNativeAction(actionID: "a", idempotencyKey: "key", canonicalRequest: Data("r".utf8),
            leaseEpoch: "epoch", workerEpoch: 1, deadlineNanoseconds: deadline)
        let permit = NativeDispatchPermit(permitID: "permit", actionID: "a", requestFingerprint: fingerprint,
            leaseEpoch: "epoch", workerEpoch: 1, deadlineNanoseconds: deadline)
        try first.commitNativeDispatchPermit(permit)
        try first.recordNativeDispatchReport(actionID: "a", permit: permit,
            report: .init(dispatch: .unknown, outcome: .unknown, verification: .unknown, cleanup: .unknown, emittedUnits: 0))
        let second = try Journal(directory: root.appendingPathComponent("b"), recoveryIndex: NativeRecoveryIndex(directory: session))
        XCTAssertThrowsError(try second.ensureMutationAdmission())
        XCTAssertThrowsError(try NativeRecoveryIndex(directory: session).ensureMutationAdmission())
    }
    func testMissingJournalCorruptIndexAndSymlinksFailClosed() throws {
        let root = try root(), index = NativeRecoveryIndex(directory: root.appendingPathComponent("session"))
        try index.register(actionID: "a", journalDirectory: root.appendingPathComponent("missing"), leaseEpoch: "epoch")
        XCTAssertThrowsError(try index.ensureMutationAdmission())
        let file = root.appendingPathComponent("session/recovery-index.json")
        try Data("{}".utf8).write(to: file)
        XCTAssertThrowsError(try index.ensureMutationAdmission())
        let symlink = root.appendingPathComponent("symlink")
        XCTAssertEqual(symlink.path.withCString { link in root.path.withCString { symlinkTarget in Darwin.symlink(symlinkTarget, link) } }, 0)
        XCTAssertThrowsError(try MutationLease(directory: symlink))
    }
    func testExpiredAdmissionAndResolvedIndexDoNotGrantProductionEmitterAuthority() throws {
        let root = try root(), index = NativeRecoveryIndex(directory: root.appendingPathComponent("session"))
        let journal = try Journal(directory: root.appendingPathComponent("journal"), recoveryIndex: index)
        XCTAssertThrowsError(try journal.beginNativeAction(actionID: "expired", idempotencyKey: "k", canonicalRequest: Data("r".utf8),
            leaseEpoch: "e", workerEpoch: 1, deadlineNanoseconds: 1))
        XCTAssertNoThrow(try index.ensureMutationAdmission())
        XCTAssertFalse(try MutationLease(directory: root.appendingPathComponent("isolated")).canDispatch)
    }
}
