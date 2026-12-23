import Darwin
import Foundation

/// Independent fixture-side oracle. The driver has no protocol for reading this file.
final class FixtureOracle: @unchecked Sendable {
    static let shared = FixtureOracle()
    private let lock = NSLock()
    private let runID: String
    private let caseID: String
    private var sequence: UInt64 = 0
    private var controlInstances: [String: String] = [:]

    private init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        runID = Self.bounded(environment["MACOS_DRIVER_FIXTURE_RUN_ID"] ?? UUID().uuidString.lowercased(), maximum: 128)
        caseID = Self.bounded(environment["MACOS_DRIVER_FIXTURE_CASE_ID"] ?? "fixture-default", maximum: 128)
    }

    func record(instanceID: String, controlID: String, operation: String, value: String) {
        guard let path = ProcessInfo.processInfo.environment["MACOS_DRIVER_FIXTURE_ORACLE_PATH"],
              path.hasSuffix(".jsonl") else { return }
        let temporaryRoot = URL(fileURLWithPath: NSTemporaryDirectory()).standardizedFileURL.path + "/"
        let standardizedPath = URL(fileURLWithPath: path).standardizedFileURL.path
        guard standardizedPath.hasPrefix(temporaryRoot) else { return }

        lock.lock(); defer { lock.unlock() }
        guard !controlID.localizedCaseInsensitiveContains("secure") else { return }
        sequence &+= 1
        let key = instanceID + ":" + controlID
        if operation == "control_replaced" { controlInstances.removeValue(forKey: key) }
        let controlInstance = controlInstances[key] ?? UUID().uuidString.lowercased()
        controlInstances[key] = controlInstance
        let entry: [String: Any] = [
            "schema": "macos.driver.fixture_oracle",
            "schema_version": 1,
            "run_id": runID,
            "case_id": caseID,
            "instance_id": Self.bounded(instanceID, maximum: 128),
            "control_id": Self.bounded(controlID, maximum: 128),
            "sequence": sequence,
            "monotonic_ns": DispatchTime.now().uptimeNanoseconds,
            "control_instance_id": controlInstance,
            "truncated": value.count > 32_768,
            "operation": Self.bounded(operation, maximum: 64),
            "value": Self.bounded(value, maximum: 32_768),
            "timestamp": ISO8601DateFormatter().string(from: Date())
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) else { return }
        let descriptor = open(standardizedPath, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0, info.st_size < 8 * 1024 * 1024 else { return }
        let bytes = data + Data([0x0a])
        let complete = bytes.withUnsafeBytes { raw -> Bool in
            var offset = 0
            while offset < raw.count {
                let count = write(descriptor, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { return false }; offset += count
            }
            return true
        }
        guard complete else { return }
        _ = fsync(descriptor)
    }

    private static func bounded(_ value: String, maximum: Int) -> String {
        String(value.prefix(maximum)).replacingOccurrences(of: "\0", with: "")
    }
}
