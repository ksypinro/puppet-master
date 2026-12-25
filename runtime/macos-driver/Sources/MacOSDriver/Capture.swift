import AVFoundation
import CryptoKit
import Darwin
import Foundation
import ImageIO
import ScreenCaptureKit

struct CaptureReceipt: Encodable {
    let artifactID: String
    let path: String
    let mimeType: String
    let width: Int
    let height: Int
    let sha256: String
    let createdAt: String
    let kind: String
    let bundleID: String
    let pid: Int32
    let processStartTimeNS: String
    let windowID: UInt32
    let windowFrame: [String: Double]
    let displayTopology: [String: AnyCodable]
    let captureStartedUptimeNS: String
    let captureFinishedUptimeNS: String
    let durationMS: Int?
    var recordingReadyUptimeNS: String? = nil
    var finalizationStartedUptimeNS: String? = nil
    var finalizationFinishedUptimeNS: String? = nil

    init(artifactID: String, path: String, mimeType: String, width: Int, height: Int, sha256: String, createdAt: String,
         kind: String = "screenshot", bundleID: String = "unknown", pid: Int32 = 1, processStartTimeNS: String = "0",
         windowID: UInt32 = 1, windowFrame: [String: Double] = [:], displayTopology: [String: AnyCodable] = [:],
         captureStartedUptimeNS: String = "0", captureFinishedUptimeNS: String = "0", durationMS: Int? = nil) {
        self.artifactID = artifactID
        self.path = path
        self.mimeType = mimeType
        self.width = width
        self.height = height
        self.sha256 = sha256
        self.createdAt = createdAt
        self.kind = kind
        self.bundleID = bundleID
        self.pid = pid
        self.processStartTimeNS = processStartTimeNS
        self.windowID = windowID
        self.windowFrame = windowFrame
        self.displayTopology = displayTopology
        self.captureStartedUptimeNS = captureStartedUptimeNS
        self.captureFinishedUptimeNS = captureFinishedUptimeNS
        self.durationMS = durationMS
    }

    enum CodingKeys: String, CodingKey {
        case path, width, height, sha256, kind
        case artifactID = "artifact_id"
        case mimeType = "mime_type"
        case createdAt = "created_at"
        case bundleID = "bundle_id"
        case pid
        case processStartTimeNS = "process_start_time_ns"
        case windowID = "window_id"
        case windowFrame = "window_frame"
        case displayTopology = "display_topology"
        case captureStartedUptimeNS = "capture_started_uptime_ns"
        case captureFinishedUptimeNS = "capture_finished_uptime_ns"
        case durationMS = "duration_ms"
        case recordingReadyUptimeNS = "recording_ready_uptime_ns"
        case finalizationStartedUptimeNS = "finalization_started_uptime_ns"
        case finalizationFinishedUptimeNS = "finalization_finished_uptime_ns"
    }
}

// JSON-safe scalar wrapper for small provenance dictionaries.
struct AnyCodable: Encodable {
    private let value: Any
    init(_ value: Any) { self.value = value }
    func encode(to encoder: Encoder) throws {
        try Self.encode(value, to: encoder)
    }
    private static func encode(_ value: Any, to encoder: Encoder) throws {
        if let object = value as? [String: Any] {
            var values = encoder.container(keyedBy: AnyCodingKey.self)
            for (key, value) in object { try values.encode(AnyCodable(value), forKey: AnyCodingKey(key)) }
        } else if let array = value as? [Any] {
            var values = encoder.unkeyedContainer()
            for value in array { try values.encode(AnyCodable(value)) }
        } else {
            var valueContainer = encoder.singleValueContainer()
            switch value {
            case let value as String: try valueContainer.encode(value)
            case let value as Int: try valueContainer.encode(value)
            case let value as Double: try valueContainer.encode(value)
            case let value as Bool: try valueContainer.encode(value)
            case is NSNull: try valueContainer.encodeNil()
            default: try valueContainer.encode(String(describing: value))
            }
        }
    }
}

private struct AnyCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int? = nil
    init(_ value: String) { stringValue = value }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

private struct ResolvedCaptureTarget {
    let window: SCWindow
    let startTimeNS: String
}

private enum RecordingEvent {
    case started
    case finished
    case failed(String)
}

private final class RecordingDelegate: NSObject, SCRecordingOutputDelegate, @unchecked Sendable {
    let events: AsyncStream<RecordingEvent>
    private let continuation: AsyncStream<RecordingEvent>.Continuation

    override init() {
        var saved: AsyncStream<RecordingEvent>.Continuation!
        events = AsyncStream { saved = $0 }
        continuation = saved
        super.init()
    }

    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) { continuation.yield(.started) }
    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        continuation.yield(.finished)
        continuation.finish()
    }
    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        continuation.yield(.failed(error.localizedDescription))
        continuation.finish()
    }
}

enum Capture {
    static func screenshot(bundleID: String, pid: Int32?, windowTitle: String?, outputPath: String) async throws -> CaptureReceipt {
        try HostPolicy.requirePermitted(bundleID: bundleID)
        let target = try await resolveTarget(bundleID: bundleID, pid: pid, windowTitle: windowTitle)
        let output = try prepareOutput(outputPath, extensions: ["png"])
        let started = DispatchTime.now().uptimeNanoseconds
        do {
            let filter = SCContentFilter(desktopIndependentWindow: target.window)
            let configuration = SCStreamConfiguration()
            configuration.showsCursor = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            guard image.width > 0, image.height > 0 else {
                throw DriverError(code: "CAPTURE_INVALID", message: "ScreenCaptureKit returned an empty image.")
            }
            let encoded = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(encoded, "public.png" as CFString, 1, nil) else {
                throw DriverError(code: "CAPTURE_FAILED", message: "Could not create the PNG artifact.")
            }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else {
                throw DriverError(code: "CAPTURE_FAILED", message: "PNG encoding did not finalize.")
            }
            let data = encoded as Data
            try writeNewFile(data, to: output)
            return receipt(path: output.path, data: data, mimeType: "image/png", kind: "screenshot", target: target,
                           started: started, finished: DispatchTime.now().uptimeNanoseconds,
                           width: image.width, height: image.height, durationMS: nil)
        } catch let error as DriverError {
            throw error
        } catch {
            throw DriverError(code: "CAPTURE_FAILED", message: "ScreenCaptureKit failed: \(error.localizedDescription)")
        }
    }

    static func recording(bundleID: String, pid: Int32?, windowTitle: String?, outputPath: String, durationMS: Int) async throws -> CaptureReceipt {
        try HostPolicy.requirePermitted(bundleID: bundleID)
        guard (250...60_000).contains(durationMS) else {
            throw DriverError(code: "INVALID_REQUEST", message: "Recording duration must be from 250 to 60000 milliseconds.")
        }
        guard #available(macOS 15.0, *) else {
            throw DriverError(code: "UNSUPPORTED", message: "ScreenCaptureKit recording requires macOS 15 or newer.")
        }
        let target = try await resolveTarget(bundleID: bundleID, pid: pid, windowTitle: windowTitle)
        let output = try prepareOutput(outputPath, extensions: ["mp4"])
        let started = DispatchTime.now().uptimeNanoseconds
        let configuration = SCStreamConfiguration()
        configuration.showsCursor = false
        configuration.capturesAudio = false
        configuration.width = max(2, Int(target.window.frame.width.rounded()) & ~1)
        configuration.height = max(2, Int(target.window.frame.height.rounded()) & ~1)
        let filter = SCContentFilter(desktopIndependentWindow: target.window)
        let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
        let recordingConfiguration = SCRecordingOutputConfiguration()
        recordingConfiguration.outputURL = output
        recordingConfiguration.outputFileType = .mp4
        recordingConfiguration.videoCodecType = .h264
        let delegate = RecordingDelegate()
        let recorder = SCRecordingOutput(configuration: recordingConfiguration, delegate: delegate)
        do {
            try stream.addRecordingOutput(recorder)
            try await stream.startCapture()
            try await awaitRecordingStart(delegate.events)
            let recordingReady = DispatchTime.now().uptimeNanoseconds
            try await Task.sleep(for: .milliseconds(durationMS))
            let finalizationStarted = DispatchTime.now().uptimeNanoseconds
            try stream.removeRecordingOutput(recorder)
            try await awaitRecordingFinish(delegate.events)
            try await stream.stopCapture()
            let finalizationFinished = DispatchTime.now().uptimeNanoseconds
            let attrs = try FileManager.default.attributesOfItem(atPath: output.path)
            guard (attrs[.size] as? NSNumber)?.intValue ?? 0 > 1024 else {
                throw DriverError(code: "RECORDING_INVALID", message: "The finalized recording is empty or too small to contain valid media.")
            }
            let asset = AVURLAsset(url: output)
            let tracks = try await asset.load(.tracks)
            let duration = try await asset.load(.duration)
            guard tracks.contains(where: { $0.mediaType == .video }), duration.isNumeric, duration.seconds > 0 else {
                throw DriverError(code: "RECORDING_INVALID", message: "The MP4 did not contain a decodable video track and positive duration.")
            }
            let data = try Data(contentsOf: output, options: .mappedIfSafe)
            var result = receipt(path: output.path, data: data, mimeType: "video/mp4", kind: "recording", target: target,
                           started: started, finished: DispatchTime.now().uptimeNanoseconds,
                           width: configuration.width, height: configuration.height, durationMS: Int((duration.seconds * 1000).rounded()))
            result.recordingReadyUptimeNS = String(recordingReady)
            result.finalizationStartedUptimeNS = String(finalizationStarted)
            result.finalizationFinishedUptimeNS = String(finalizationFinished)
            return result
        } catch {
            try? await stream.stopCapture()
            try? FileManager.default.removeItem(at: output)
            if let driverError = error as? DriverError { throw driverError }
            throw DriverError(code: "RECORDING_FAILED", message: "ScreenCaptureKit recording did not finalize cleanly: \(error.localizedDescription)")
        }
    }

    private static func awaitRecordingStart(_ events: AsyncStream<RecordingEvent>) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for await event in events {
                    switch event {
                    case .started: return
                    case .failed(let message): throw DriverError(code: "RECORDING_FAILED", message: message)
                    case .finished: throw DriverError(code: "RECORDING_FAILED", message: "Recording ended before readiness.")
                    }
                }
                throw DriverError(code: "RECORDING_FAILED", message: "Recording ended before readiness.")
            }
            group.addTask {
                try await Task.sleep(for: .seconds(10))
                throw DriverError(code: "RECORDING_TIMEOUT", message: "ScreenCaptureKit did not report recording readiness within 10 seconds.")
            }
            _ = try await group.next()
            group.cancelAll()
        }
    }

    private static func awaitRecordingFinish(_ events: AsyncStream<RecordingEvent>) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for await event in events {
                    switch event {
                    case .finished: return
                    case .failed(let message): throw DriverError(code: "RECORDING_FAILED", message: message)
                    case .started: continue
                    }
                }
                throw DriverError(code: "RECORDING_FAILED", message: "Recording finish callback was missing.")
            }
            group.addTask {
                try await Task.sleep(for: .seconds(15))
                throw DriverError(code: "RECORDING_TIMEOUT", message: "ScreenCaptureKit did not finalize within 15 seconds.")
            }
            _ = try await group.next()
            group.cancelAll()
        }
    }

    private static func resolveTarget(bundleID: String, pid: Int32?, windowTitle: String?) async throws -> ResolvedCaptureTarget {
        let content: SCShareableContent
        do { content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) }
        catch { throw DriverError(code: "CAPTURE_UNAVAILABLE", message: "ScreenCaptureKit could not enumerate permitted windows: \(error.localizedDescription)") }
        let candidates = content.windows.filter {
            $0.owningApplication?.bundleIdentifier == bundleID
                && (pid == nil || $0.owningApplication?.processID == pid)
                && (windowTitle == nil || $0.title == windowTitle)
                && $0.isOnScreen
        }
        guard candidates.count == 1, let window = candidates.first,
              let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID && $0.processIdentifier == window.owningApplication?.processID }),
              let start = processStartTimeNS(app) else {
            throw DriverError(code: candidates.isEmpty ? "TARGET_LOST" : "AMBIGUOUS_TARGET", message: "The requested visible app window did not resolve uniquely with a stable process generation.")
        }
        return ResolvedCaptureTarget(window: window, startTimeNS: start)
    }

    private static func prepareOutput(_ path: String, extensions: Set<String>) throws -> URL {
        guard path.hasPrefix("/"), path.count <= 4096 else {
            throw DriverError(code: "INVALID_PATH", message: "Capture output must be an absolute path of at most 4096 characters.")
        }
        let output = URL(fileURLWithPath: path).standardizedFileURL
        guard extensions.contains(output.pathExtension.lowercased()) else {
            throw DriverError(code: "INVALID_PATH", message: "Capture output extension does not match the requested media type.")
        }
        let parent = output.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &isDirectory), isDirectory.boolValue,
              parent.resolvingSymlinksInPath().standardizedFileURL.path == parent.path else {
            throw DriverError(code: "INVALID_PATH", message: "Capture output directory must exist and must not traverse a symbolic link.")
        }
        guard !FileManager.default.fileExists(atPath: output.path) else {
            throw DriverError(code: "OUTPUT_EXISTS", message: "Refusing to overwrite an existing capture artifact.")
        }
        return output
    }

    private static func writeNewFile(_ data: Data, to output: URL) throws {
        let fd = open(output.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw DriverError(code: errno == EEXIST ? "OUTPUT_EXISTS" : "CAPTURE_WRITE_FAILED", message: "Could not safely create the capture artifact.") }
        defer { close(fd) }
        do {
            try data.withUnsafeBytes { bytes in
                var written = 0
                while written < bytes.count {
                    let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: written), bytes.count - written)
                    guard count > 0 else { throw DriverError(code: "CAPTURE_WRITE_FAILED", message: "Could not write the complete capture artifact.") }
                    written += count
                }
            }
            guard fsync(fd) == 0 else { throw DriverError(code: "CAPTURE_WRITE_FAILED", message: "Could not durably flush the capture artifact.") }
        } catch {
            unlink(output.path)
            throw error
        }
    }

    private static func receipt(path: String, data: Data, mimeType: String, kind: String, target: ResolvedCaptureTarget,
                                started: UInt64, finished: UInt64, width: Int, height: Int, durationMS: Int?) -> CaptureReceipt {
        let displayData = (NSScreen.screens.map { screen in
            ["frame": NSStringFromRect(screen.frame), "backing_scale": screen.backingScaleFactor.description]
        })
        let encodedTopology = (try? JSONSerialization.data(withJSONObject: displayData, options: [.sortedKeys])) ?? Data("[]".utf8)
        let topologyHash = SHA256.hash(data: encodedTopology).map { String(format: "%02x", $0) }.joined()
        let rect = target.window.frame
        let contents = try? JSONSerialization.jsonObject(with: encodedTopology) as? [[String: String]]
        return CaptureReceipt(artifactID: UUID().uuidString.lowercased(), path: path, mimeType: mimeType, width: width, height: height,
                              sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
                              createdAt: ISO8601DateFormatter().string(from: Date()), kind: kind,
                              bundleID: target.window.owningApplication?.bundleIdentifier ?? "unknown",
                              pid: target.window.owningApplication?.processID ?? 0, processStartTimeNS: target.startTimeNS,
                              windowID: target.window.windowID,
                              windowFrame: ["x": rect.origin.x, "y": rect.origin.y, "width": rect.width, "height": rect.height],
                              displayTopology: ["generation": AnyCodable(topologyHash), "displays": AnyCodable(contents ?? [])],
                              captureStartedUptimeNS: String(started), captureFinishedUptimeNS: String(finished), durationMS: durationMS)
    }
}
