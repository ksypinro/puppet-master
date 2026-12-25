import Darwin
import Foundation

/// Fixture-only barrier protocol. The production driver has no command that can create or release
/// these barriers; the harness coordinates with this independent app using private files.
final class FixtureFaultController: @unchecked Sendable {
    static let shared = FixtureFaultController()
    private enum Configuration {
        case disabled
        case ready(URL)
        case invalid
    }
    private let configuration: Configuration
    private let barriersEnabled: Bool
    private let lock = NSLock()
    private(set) var modelRejectionEnabled = false

    private init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        barriersEnabled = environment["MACOS_DRIVER_FIXTURE_BARRIER_DIR"] != nil
        guard let value = environment["MACOS_DRIVER_FIXTURE_BARRIER_DIR"] ?? environment["MACOS_DRIVER_FIXTURE_COMMAND_DIR"] else {
            configuration = .disabled
            return
        }
        let path = URL(fileURLWithPath: value, isDirectory: true).standardizedFileURL
        let temporaryRoot = URL(fileURLWithPath: NSTemporaryDirectory()).standardizedFileURL.path + "/"
        var info = stat()
        guard path.path.hasPrefix(temporaryRoot), lstat(path.path, &info) == 0,
              info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            configuration = .invalid
            return
        }
        configuration = .ready(path)
    }

    @discardableResult
    func pause(at point: String, timeout: TimeInterval = 10) -> Bool {
        guard barriersEnabled else { return true }
        guard valid(point), timeout.isFinite, timeout > 0, timeout <= 60 else { return false }
        let root: URL
        switch configuration {
        case .disabled: return true
        case .ready(let configuredRoot): root = configuredRoot
        case .invalid: return false
        }
        lock.lock(); defer { lock.unlock() }
        let entered = root.appendingPathComponent(point + ".entered")
        let release = root.appendingPathComponent(point + ".release")
        let descriptor = open(entered.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { return false }
        let message = Data((point + "\n").utf8)
        let written = message.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        _ = fsync(descriptor); close(descriptor)
        guard written == message.count else { return false }

        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeout * 1_000_000_000)
        while DispatchTime.now().uptimeNanoseconds < deadline {
            var info = stat()
            if lstat(release.path, &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { return false }
                return true
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return false
    }

    /// Harness-only fixture commands are consumed once and acknowledged without deleting history.
    func nextCommand(instanceID: String) -> [String: String]? {
        guard case .ready(let root) = configuration else { return nil }
        let url = root.appendingPathComponent("command.json")
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0, info.st_size > 0, info.st_size <= 4096,
              let bytes = try? Data(contentsOf: url),
              let command = try? JSONDecoder().decode([String: String].self, from: bytes),
              command["instance_id"] == instanceID, let id = command["id"], UUID(uuidString: id) != nil,
              ["resource_idle", "resource_cpu_one", "resource_cpu_two", "resource_memory", "ime_snapshot", "replace_control", "replace_window", "focus_other", "edit_draft", "move_geometry", "noop", "reject_model", "snapshot_clipboard",
               "calibration_next", "calibration_shift", "calibration_snapshot", "drag_reset", "drag_reject", "drag_occlude", "drag_move_source", "drag_move_destination", "drag_snapshot", "menu_normal", "menu_delayed", "menu_unknown", "menu_replace_window", "scroll_reset", "scroll_freeze", "scroll_ambiguous", "scroll_end", "scroll_replace", "scroll_snapshot"].contains(command["kind"] ?? "") else { return nil }
        let ack = root.appendingPathComponent(id + ".handled.json")
        guard !FileManager.default.fileExists(atPath: ack.path) else { return nil }
        do { try bytes.write(to: ack, options: [.withoutOverwriting]); _ = chmod(ack.path, 0o600) }
        catch { return nil }
        if command["kind"] == "reject_model" { modelRejectionEnabled = true }
        return command
    }

    private func valid(_ point: String) -> Bool {
        !point.isEmpty && point.utf8.count <= 64 && point.utf8.allSatisfy {
            ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 95
        }
    }
}
