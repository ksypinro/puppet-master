import Darwin
import Foundation

/// Compiled out in ordinary builds. A test build may wait at named boundaries, but cannot
/// manufacture dispatch/verification success. Scope belongs to a disposable owned fixture.
enum NativeFaultHooks {
    static var compiledIn: Bool {
        #if MACOS_DRIVER_FAULT_INJECTION
        true
        #else
        false
        #endif
    }
    static func deniesFixture(bundleID: String) throws -> Bool {
        #if MACOS_DRIVER_FAULT_INJECTION
        guard let path = ProcessInfo.processInfo.environment["MACOS_DRIVER_TEST_FAULT_SCOPE"] else { return false }
        return try NativeFaultBarrier(scope: URL(fileURLWithPath: path)).deniesFixture(bundleID: bundleID)
        #else
        return false
        #endif
    }
    static func pause(_ point: String, actionID: String) throws {
        #if MACOS_DRIVER_FAULT_INJECTION
        guard let path = ProcessInfo.processInfo.environment["MACOS_DRIVER_TEST_FAULT_SCOPE"] else { return }
        let barrier = NativeFaultBarrier(scope: URL(fileURLWithPath: path))
        try barrier.pause(point, actionID: actionID)
        // This process terminates itself only at an explicitly selected recoverable
        // fixture boundary. Never accept a caller-supplied PID or emit a receipt.
        if try barrier.exitsAfterRelease(point) {
            try barrier.recordExit(point, actionID: actionID)
            Darwin._exit(86)
        }
        #endif
    }
}

/// Internal test seam. No CLI operation exposes it. Only entered/release acknowledgments exist.
struct NativeFaultBarrier {
    let scope: URL
    func configuration() throws -> [String: String] {
        var info = stat()
        guard lstat(scope.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_mode & 0o077 == 0, info.st_size > 0, info.st_size <= 16_384,
              let object = try JSONSerialization.jsonObject(with: Data(contentsOf: scope)) as? [String: String],
              object["schema"] == "macos.driver.test_fault_scope",
              object["fixture_bundle"]?.hasPrefix("ai.puppetmaster.phase4.run") == true,
              let root = object["barrier_directory"], root.hasPrefix(NSTemporaryDirectory()),
              let nonce = object["nonce"], nonce.count >= 32 else { throw NativeEmissionFailure.stalePermit }
        _ = root
        return object
    }
    func recordExit(_ point: String, actionID: String) throws {
        let object = try configuration()
        guard try exitsAfterRelease(point) else { throw NativeEmissionFailure.stalePermit }
        let path = URL(fileURLWithPath: object["barrier_directory"]!)
            .appendingPathComponent(point + "." + object["nonce"]! + ".exiting")
        let data = try JSONSerialization.data(withJSONObject: ["action_id": actionID, "point": point,
            "nonce": object["nonce"]!, "pid": String(getpid()),
            "process_start": NativeSupervisor.processStartIdentity(), "exit_code": "86"])
        let fd = open(path.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw NativeEmissionFailure.stalePermit }
        defer { close(fd) }
        let count = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        guard count == data.count, fsync(fd) == 0 else { throw NativeHeldInputLedgerError.persistence }
    }
    func exitsAfterRelease(_ point: String) throws -> Bool {
        let object = try configuration()
        return object["point"] == point && object["exit_after_release"] == "true"
            && ["after_call", "before_receipt", "after_receipt"].contains(point)
    }
    func deniesFixture(bundleID: String) throws -> Bool {
        let object = try configuration()
        return object["deny_policy"] == "true" && object["fixture_bundle"] == bundleID
    }
    func pause(_ point: String, actionID: String, timeout: TimeInterval = 10) throws {
        let points = ["input_prepared", "before_intent", "after_intent", "before_permit", "after_permit", "before_call", "after_call", "before_receipt", "after_receipt"] + (0..<64).map { "after_unit_\($0)" }
        guard points.contains(point),
              timeout.isFinite, timeout > 0, timeout <= 60 else { throw NativeEmissionFailure.invalidSequence }
        let object = try configuration()
        let root = object["barrier_directory"]!, nonce = object["nonce"]!
        // Selecting a boundary only suppresses pauses, never a production guard or result.
        if let selected = object["point"] {
            guard points.contains(selected) || selected == "disabled" else { throw NativeEmissionFailure.invalidSequence }
            if selected != point { return }
        }
        let directory = URL(fileURLWithPath: root)
        try RuntimePaths.ensurePrivateDirectory(directory)
        let name = point + "." + nonce
        let entered = directory.appendingPathComponent(name + ".entered")
        let release = directory.appendingPathComponent(name + ".release")
        let bytes = try JSONSerialization.data(withJSONObject: ["point": point, "action_id": actionID, "nonce": nonce,
            "pid": String(getpid()), "process_start": NativeSupervisor.processStartIdentity(),
            "monotonic_ns": String(DispatchTime.now().uptimeNanoseconds)])
        let fd = open(entered.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw NativeEmissionFailure.stalePermit }
        let written = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        let synced = fsync(fd); close(fd)
        guard written == bytes.count, synced == 0 else { throw NativeHeldInputLedgerError.persistence }
        let deadline = try NativeIPC.deadline(timeout)
        while DispatchTime.now().uptimeNanoseconds < deadline {
            let fd = open(release.path, O_RDONLY | O_NOFOLLOW)
            if fd >= 0 {
                defer { close(fd) }
                var info = stat()
                guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { throw NativeEmissionFailure.stalePermit }
                return
            }
            Thread.sleep(forTimeInterval: 0.005)
        }
        throw NativeDeadlineError.expired
    }
}
