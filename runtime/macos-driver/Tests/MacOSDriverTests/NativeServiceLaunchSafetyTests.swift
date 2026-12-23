import Darwin
import Foundation
import XCTest
@testable import MacOSDriver

final class NativeServiceLaunchSafetyTests: XCTestCase {
    func testOwnedServiceLaunchSeparatesProcessGroupAndRedirectsStandardIO() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let launcher = SystemNativeProcessLauncher(directory: directory)
        let identity = NativeServiceIdentity(executablePath: "/bin/sh", executableIdentity: "headless-test", buildVersion: "test",
            protocolVersion: 1, instanceID: "instance", processID: 0, processStartIdentity: "pending")
        let child = try launcher.launch(executable: "/bin/sh", arguments: ["-c", "printf owned-output; exec /bin/sleep 2"], identity: identity)
        defer {
            if launcher.currentStartIdentity(pid: child.pid) == child.processStartIdentity { _ = kill(child.pid, SIGTERM) }
            var status: Int32 = 0; _ = waitpid(child.pid, &status, 0)
        }
        XCTAssertEqual(getpgid(child.pid), child.pid, "terminal interrupts must not share the CLI process group")
        let log = directory.appendingPathComponent("native-service.log")
        let deadline = Date().addingTimeInterval(1)
        while (try Data(contentsOf: log)).isEmpty, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertEqual(String(decoding: try Data(contentsOf: log), as: UTF8.self), "owned-output")
    }
}
