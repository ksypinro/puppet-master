import CryptoKit
import Darwin
import Foundation

private struct BundleArtifact: Codable {
    let artifactID: String
    let requestID: String
    let relativePath: String
    let mimeType: String
    let sizeBytes: String
    let sha256: String
    let createdAt: String
    let provenanceJSON: String

    enum CodingKeys: String, CodingKey {
        case mimeType = "mime_type"
        case artifactID = "artifact_id"
        case requestID = "request_id"
        case relativePath = "relative_path"
        case sizeBytes = "size_bytes"
        case sha256
        case createdAt = "created_at"
        case provenanceJSON = "provenance_json"
    }
}

private struct EvidenceBundleManifest: Codable {
    let schema: String
    let schemaVersion: Int
    let eventSchemaVersion: Int
    let reducerVersion: Int
    let createdAt: String
    let source: String
    let eventsPath: String
    let eventsSizeBytes: String
    let eventsSHA256: String
    let eventsCount: Int
    let eventWindowMayBeTruncated: Bool
    let redactionState: String
    let clockMappings: [ClockMapping]
    let missingArtifacts: [String]
    let artifacts: [BundleArtifact]

    enum CodingKeys: String, CodingKey {
        case schema, source, artifacts
        case schemaVersion = "schema_version"
        case eventSchemaVersion = "event_schema_version"
        case reducerVersion = "reducer_version"
        case createdAt = "created_at"
        case eventsPath = "events_path"
        case eventsSizeBytes = "events_size_bytes"
        case eventsSHA256 = "events_sha256"
        case eventsCount = "events_count"
        case eventWindowMayBeTruncated = "event_window_may_be_truncated"
        case redactionState = "redaction_state"
        case clockMappings = "clock_mappings"
        case missingArtifacts = "missing_artifacts"
    }
}

private struct ClockMapping: Codable {
    let clockID: String
    let source: String
    let mapping: String
    enum CodingKeys: String, CodingKey {
        case source, mapping
        case clockID = "clock_id"
    }
}

struct ReplayAction: Encodable {
    let actionID: String
    let state: String
    let dispatch: String
    let outcome: String
    let verification: String?

    enum CodingKeys: String, CodingKey {
        case state, dispatch, outcome, verification
        case actionID = "action_id"
    }
}

struct ReplayArtifact: Encodable {
    let artifactID: String
    let requestID: String
    let relativePath: String
    let mimeType: String
    let sizeBytes: String
    let sha256: String
    let createdAt: String

    enum CodingKeys: String, CodingKey {
        case mimeType = "mime_type"
        case artifactID = "artifact_id"
        case requestID = "request_id"
        case relativePath = "relative_path"
        case sizeBytes = "size_bytes"
        case sha256
        case createdAt = "created_at"
    }
}

struct EvidenceExportReceipt: Encodable {
    let bundlePath: String
    let eventCount: Int
    let artifactCount: Int
    let missingArtifactIDs: [String]
    let manifestSHA256: String

    enum CodingKeys: String, CodingKey {
        case bundlePath = "bundle_path"
        case eventCount = "event_count"
        case artifactCount = "artifact_count"
        case missingArtifactIDs = "missing_artifact_ids"
        case manifestSHA256 = "manifest_sha256"
    }
}

struct ImportedReplayOutput: Encodable {
    let mode: String
    let executor: String
    let source: String
    let complete: Bool
    let gaps: [String]
    let actions: [ReplayAction]
    let artifacts: [ReplayArtifact]
    let events: [JournalRecord]

    enum CodingKeys: String, CodingKey {
        case mode, executor, source, complete, gaps, actions, artifacts, events
    }
}

enum EvidenceReplay {
    private static let maximumEventsBytes = 16 * 1024 * 1024
    private static let maximumArtifactBytes = 128 * 1024 * 1024
    private static let maximumBundleBytes = 256 * 1024 * 1024

    static func export(journal: Journal, outputPath: String) throws -> EvidenceExportReceipt {
        let destination = try outputDirectory(outputPath, mustExist: false)
        let events = try journal.recent(limit: 500).reversed()
        let eventData = try JSONEncoder.prettySorted.encode(Array(events))
        guard eventData.count <= maximumEventsBytes else {
            throw DriverError(code: "BUNDLE_TOO_LARGE", message: "The bounded event export exceeds the evidence bundle limit.")
        }
        try createPrivateDirectory(destination)
        var published = false
        defer { if !published { try? FileManager.default.removeItem(at: destination) } }
        let artifactsDirectory = destination.appendingPathComponent("artifacts", isDirectory: true)
        try createPrivateDirectory(artifactsDirectory)
        let eventFile = destination.appendingPathComponent("events.json")
        try writePrivateFile(eventData, to: eventFile)

        var included: [BundleArtifact] = []
        var missing: [String] = []
        var copiedBytes = eventData.count
        for row in try journal.artifactManifest(limit: 500) {
            guard included.count + missing.count < 500 else { break }
            guard let source = safeRegularFile(URL(fileURLWithPath: row.path)),
                  let attributes = try? FileManager.default.attributesOfItem(atPath: source.path),
                  let size = attributes[.size] as? NSNumber, size.intValue >= 0,
                  size.intValue <= maximumArtifactBytes,
                  copiedBytes + size.intValue <= maximumBundleBytes,
                  let bytes = try? boundedRead(source, maxBytes: maximumArtifactBytes),
                  sha256(bytes) == row.sha256, copiedBytes + bytes.count <= maximumBundleBytes else {
                missing.append(row.artifactID)
                continue
            }
            let ext = URL(fileURLWithPath: row.path).pathExtension.lowercased()
            let suffix = ext.range(of: "^[a-z0-9]{1,8}$", options: .regularExpression) == nil ? "bin" : ext
            let leaf = "\(row.artifactID.filter { $0.isLetter || $0.isNumber || $0 == "-" })-\(included.count).\(suffix)"
            let relativePath = "artifacts/\(leaf)"
            try writePrivateFile(bytes, to: artifactsDirectory.appendingPathComponent(leaf))
            copiedBytes += bytes.count
            included.append(BundleArtifact(artifactID: row.artifactID, requestID: row.requestID, relativePath: relativePath,
                                           mimeType: row.mimeType, sizeBytes: String(bytes.count), sha256: row.sha256,
                                           createdAt: row.createdAt, provenanceJSON: row.provenanceJSON))
        }
        let clocks = Set(events.map(\.clock)).sorted().map {
            ClockMapping(clockID: $0, source: "journal_event", mapping: "UTC and monotonic timestamp are paired per event only; no cross-session clock conversion")
        }
        let manifest = EvidenceBundleManifest(schema: "macos.driver.evidence_bundle", schemaVersion: 1,
                                              eventSchemaVersion: 1, reducerVersion: 1,
                                              createdAt: ISO8601DateFormatter().string(from: Date()), source: "local_journal",
                                              eventsPath: "events.json", eventsSizeBytes: String(eventData.count), eventsSHA256: sha256(eventData),
                                              eventsCount: events.count, eventWindowMayBeTruncated: events.count == 500,
                                              redactionState: "journal_metadata_policy_applied_artifacts_unredacted", clockMappings: clocks,
                                              missingArtifacts: missing, artifacts: included)
        let manifestData = try JSONEncoder.prettySorted.encode(manifest)
        guard copiedBytes + manifestData.count <= maximumBundleBytes else {
            throw DriverError(code: "BUNDLE_TOO_LARGE", message: "The evidence bundle exceeds the aggregate size limit.")
        }
        try writePrivateFile(manifestData, to: destination.appendingPathComponent("manifest.json"))
        published = true
        return EvidenceExportReceipt(bundlePath: destination.path, eventCount: events.count, artifactCount: included.count,
                                     missingArtifactIDs: missing, manifestSHA256: sha256(manifestData))
    }

    static func replay(bundlePath: String) throws -> ImportedReplayOutput {
        let root = try outputDirectory(bundlePath, mustExist: true)
        try requireExactChildren(root, expected: ["manifest.json", "events.json", "artifacts"])
        let manifestURL = root.appendingPathComponent("manifest.json")
        let eventURL = root.appendingPathComponent("events.json")
        let manifestData = try boundedRead(manifestURL, maxBytes: 1_048_576)
        let parsedManifest: Any
        do { parsedManifest = try JSONSerialization.jsonObject(with: manifestData) }
        catch { throw DriverError(code: "BUNDLE_INVALID", message: "The bundle manifest is not valid JSON.") }
        guard let rootObject = parsedManifest as? [String: Any],
              Set(rootObject.keys) == Set(["schema", "schema_version", "event_schema_version", "reducer_version", "created_at", "source", "events_path", "events_size_bytes", "events_sha256", "events_count", "event_window_may_be_truncated", "redaction_state", "clock_mappings", "missing_artifacts", "artifacts"]) else {
            throw DriverError(code: "BUNDLE_INVALID", message: "The bundle manifest has an invalid or unsupported shape.")
        }
        let manifest: EvidenceBundleManifest
        do { manifest = try JSONDecoder().decode(EvidenceBundleManifest.self, from: manifestData) }
        catch { throw DriverError(code: "BUNDLE_INVALID", message: "The bundle manifest is malformed.") }
        guard manifest.schema == "macos.driver.evidence_bundle", manifest.schemaVersion == 1,
              manifest.eventSchemaVersion == 1, manifest.reducerVersion == 1,
              manifest.eventsPath == "events.json", manifest.source == "local_journal",
              manifest.eventsCount <= 500, manifest.artifacts.count <= 500,
              manifest.missingArtifacts.count <= 500, manifest.clockMappings.count <= 16,
              manifest.clockMappings.allSatisfy({ !$0.clockID.isEmpty && $0.clockID.utf8.count <= 128 }),
              Set(manifest.clockMappings.map(\.clockID)).count == manifest.clockMappings.count,
              manifest.missingArtifacts.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 128 }),
              manifest.clockMappings.allSatisfy({ $0.source == "journal_event" && $0.mapping == "UTC and monotonic timestamp are paired per event only; no cross-session clock conversion" }),
              ["journal_metadata_policy_applied_media_unredacted", "journal_metadata_policy_applied_artifacts_unredacted"].contains(manifest.redactionState),
              ISO8601DateFormatter().date(from: manifest.createdAt) != nil,
              !manifest.eventsSizeBytes.isEmpty, manifest.eventsSizeBytes.allSatisfy(\.isNumber),
              manifest.eventsSHA256.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
            throw DriverError(code: "BUNDLE_UNSUPPORTED", message: "The bundle schema, source, or declared limits are unsupported.")
        }
        let eventsData = try boundedRead(eventURL, maxBytes: maximumEventsBytes)
        guard Int(manifest.eventsSizeBytes) == eventsData.count, sha256(eventsData) == manifest.eventsSHA256 else {
            throw DriverError(code: "BUNDLE_INTEGRITY_FAILED", message: "The event file size or SHA-256 does not match the manifest.")
        }
        let events: [JournalRecord]
        let eventObject: Any
        do { eventObject = try JSONSerialization.jsonObject(with: eventsData) }
        catch { throw DriverError(code: "BUNDLE_INVALID", message: "The event file is not valid JSON.") }
        guard let rawEvents = eventObject as? [[String: Any]],
              rawEvents.allSatisfy({ Set($0.keys) == Set(["sequence", "event_id", "run_id", "session_id", "episode_id", "attempt_id", "action_id", "request_id", "event_type", "timestamp", "monotonic_ns", "clock", "details"]) }) else {
            throw DriverError(code: "BUNDLE_INVALID", message: "Journal event records contain unknown or missing fields.")
        }
        do { events = try JSONDecoder().decode([JournalRecord].self, from: eventsData) }
        catch { throw DriverError(code: "BUNDLE_INVALID", message: "The event export does not match the supported journal record schema.") }
        guard events.count == manifest.eventsCount,
              events.allSatisfy(validEvent),
              Set(events.map(\.clock)) == Set(manifest.clockMappings.map(\.clockID)),
              zip(events, events.dropFirst()).allSatisfy({ $0.0.sequence < $0.1.sequence }) else {
            throw DriverError(code: "BUNDLE_INVALID", message: "Event count or chronological ordering is invalid.")
        }

        let artifactRoot = root.appendingPathComponent("artifacts", isDirectory: true)
        try requireDirectory(artifactRoot)
        var total = eventsData.count + manifestData.count
        var artifactNames = Set<String>()
        var artifactIDs = Set<String>()
        guard let rawArtifacts = rootObject["artifacts"] as? [[String: Any]],
              rawArtifacts.allSatisfy({ Set($0.keys) == Set(["artifact_id", "request_id", "relative_path", "mime_type", "size_bytes", "sha256", "created_at", "provenance_json"]) }) else {
            throw DriverError(code: "BUNDLE_INVALID", message: "Artifact records contain unknown or missing fields.")
        }
        guard let rawClockMappings = rootObject["clock_mappings"] as? [[String: Any]],
              rawClockMappings.allSatisfy({ Set($0.keys) == Set(["clock_id", "source", "mapping"]) }) else {
            throw DriverError(code: "BUNDLE_INVALID", message: "Clock mapping records contain unknown or missing fields.")
        }
        for artifact in manifest.artifacts {
            guard validRelativeArtifactPath(artifact.relativePath), artifactNames.insert(artifact.relativePath).inserted,
                  !artifact.artifactID.isEmpty, artifact.artifactID.utf8.count <= 128, artifactIDs.insert(artifact.artifactID).inserted,
                  !artifact.requestID.isEmpty, artifact.requestID.utf8.count <= 128,
                  ["image/png", "video/mp4", "application/octet-stream"].contains(artifact.mimeType),
                  artifact.provenanceJSON.utf8.count <= 8192,
                  !artifact.sizeBytes.isEmpty, artifact.sizeBytes.allSatisfy(\.isNumber),
                  ISO8601DateFormatter().date(from: artifact.createdAt) != nil else {
                throw DriverError(code: "BUNDLE_INVALID", message: "Artifact paths must be unique, relative, and confined beneath artifacts/.")
            }
            let fileURL = root.appendingPathComponent(artifact.relativePath).standardizedFileURL
            guard fileURL.path.hasPrefix(artifactRoot.path + "/") else {
                throw DriverError(code: "BUNDLE_INVALID", message: "An artifact path escapes the bundle directory.")
            }
            let data = try boundedRead(fileURL, maxBytes: maximumArtifactBytes)
            guard Int(artifact.sizeBytes) == data.count, artifact.sha256.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil,
                  sha256(data) == artifact.sha256 else {
                throw DriverError(code: "BUNDLE_INTEGRITY_FAILED", message: "An artifact size or SHA-256 does not match the manifest.")
            }
            total += data.count
            guard total <= maximumBundleBytes else { throw DriverError(code: "BUNDLE_TOO_LARGE", message: "The bundle exceeds the aggregate import size limit.") }
        }
        try requireExactChildren(artifactRoot, expected: Set(artifactNames.map { URL(fileURLWithPath: $0).lastPathComponent }))
        let actions = reduce(events)
        var gaps = manifest.missingArtifacts.map { "artifact_missing:\($0)" }
        if manifest.eventWindowMayBeTruncated { gaps.append("event_window_may_be_truncated") }
        for action in actions where action.outcome == "unknown" || action.outcome == "outcome_unknown" {
            gaps.append("action_outcome_unknown:\(action.actionID)")
        }
        for action in actions where action.state == "unsupported_browser_event" {
            gaps.append("unsupported_browser_event:\(action.actionID)")
        }
        let artifacts = manifest.artifacts.map {
            ReplayArtifact(artifactID: $0.artifactID, requestID: $0.requestID, relativePath: $0.relativePath,
                           mimeType: $0.mimeType, sizeBytes: $0.sizeBytes, sha256: $0.sha256, createdAt: $0.createdAt)
        }
        return ImportedReplayOutput(mode: "evidence_playback", executor: "absent", source: root.path,
                                    complete: gaps.isEmpty, gaps: gaps, actions: actions,
                                    artifacts: artifacts, events: events)
    }

    private static func reduce(_ events: [JournalRecord]) -> [ReplayAction] {
        struct State { var state = "observed"; var dispatch = "unknown"; var outcome = "unknown"; var verification: String? }
        var stateByID: [String: State] = [:]
        for event in events.sorted(by: { $0.sequence < $1.sequence }) where !event.actionID.isEmpty {
            var state = stateByID[event.actionID] ?? State()
            switch event.eventType {
            case "action.intent_committed", "browser.action.intent_committed": state.state = "intent_committed"
            case "action.dispatch_possible": state.state = "dispatch_possible"; state.dispatch = "possible"
            case "action.outcome_committed":
                state.state = "outcome_committed"
                if let data = event.details.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    state.outcome = object["outcome"] as? String ?? "unknown"
                    state.dispatch = object["dispatch"] as? String ?? state.dispatch
                    state.verification = object["verification"] as? String
                }
            case "browser.action.reconciled", "native.profile.reconciled":
                state.state = "reconciled_accepted"; state.outcome = "reconciled_accepted"; state.verification = "public_acceptance_receipt"
            default:
                if event.eventType.hasPrefix("browser.") { state.state = "unsupported_browser_event"; state.verification = "unknown" }
            }
            stateByID[event.actionID] = state
        }
        return stateByID.map { ReplayAction(actionID: $0.key, state: $0.value.state, dispatch: $0.value.dispatch,
                                             outcome: $0.value.outcome, verification: $0.value.verification) }
            .sorted { $0.actionID < $1.actionID }
    }

    private static func validEvent(_ event: JournalRecord) -> Bool {
        event.sequence > 0 && event.eventID.utf8.count <= 128 && event.runID.utf8.count <= 128 && event.sessionID.utf8.count <= 128
            && event.episodeID.utf8.count <= 128 && event.attemptID.utf8.count <= 128 && event.actionID.utf8.count <= 128
            && event.requestID.utf8.count <= 128 && !event.eventType.isEmpty && event.eventType.utf8.count <= 128
            && !event.clock.isEmpty && event.clock.utf8.count <= 128 && event.timestamp.utf8.count <= 64 && event.details.utf8.count <= 65_536
            && !event.monotonicNS.isEmpty && event.monotonicNS.allSatisfy(\.isNumber)
            && ISO8601DateFormatter().date(from: event.timestamp) != nil
    }

    private static func outputDirectory(_ path: String, mustExist: Bool) throws -> URL {
        guard path.hasPrefix("/"), path.utf8.count <= 4096 else {
            throw DriverError(code: "INVALID_PATH", message: "Evidence bundle path must be absolute and no longer than 4096 bytes.")
        }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        if mustExist {
            try requireDirectory(url)
            let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
            let canonical = parent.appendingPathComponent(url.lastPathComponent, isDirectory: true).standardizedFileURL
            guard canonical.path == url.resolvingSymlinksInPath().standardizedFileURL.path else {
                throw DriverError(code: "BUNDLE_INVALID", message: "Bundle root could not be canonicalized safely.")
            }
            return canonical
        } else {
            let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
            try requireDirectory(parent)
            let canonical = parent.appendingPathComponent(url.lastPathComponent, isDirectory: true).standardizedFileURL
            guard !FileManager.default.fileExists(atPath: canonical.path) else {
                throw DriverError(code: "INVALID_PATH", message: "Export destination must not already exist.")
            }
            return canonical
        }
    }

    private static func requireDirectory(_ url: URL) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
            throw DriverError(code: "BUNDLE_INVALID", message: "Expected a real directory without a symbolic link: \(url.lastPathComponent).")
        }
    }

    private static func safeRegularFile(_ url: URL) -> URL? {
        var info = stat()
        guard url.path.hasPrefix("/"), lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        let canonicalParent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        guard canonicalParent.appendingPathComponent(url.lastPathComponent).standardizedFileURL.path == url.resolvingSymlinksInPath().standardizedFileURL.path else { return nil }
        return url
    }

    private static func boundedRead(_ url: URL, maxBytes: Int) throws -> Data {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else {
            throw DriverError(code: "BUNDLE_INVALID", message: "Bundle member is missing, not a regular file, or exceeds its size limit.")
        }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size >= 0, info.st_size <= off_t(maxBytes) else {
            throw DriverError(code: "BUNDLE_INVALID", message: "Bundle member is missing, not a regular file, or exceeds its size limit.")
        }
        let expectedSize = Int(info.st_size)
        var result = Data()
        result.reserveCapacity(expectedSize)
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let amount = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress!, $0.count) }
            guard amount >= 0 else { throw DriverError(code: "BUNDLE_INVALID", message: "Could not read a bundle member safely.") }
            if amount == 0 { break }
            guard result.count + amount <= maxBytes else { throw DriverError(code: "BUNDLE_TOO_LARGE", message: "A bundle member exceeds its size limit.") }
            result.append(contentsOf: buffer[0..<amount])
        }
        guard result.count == expectedSize else { throw DriverError(code: "BUNDLE_INVALID", message: "A bundle member changed while it was being read.") }
        return result
    }

    private static func requireExactChildren(_ directory: URL, expected: Set<String>) throws {
        let actual = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
        guard actual == expected else { throw DriverError(code: "BUNDLE_INVALID", message: "Bundle directory entries do not match the manifest format.") }
        for child in actual {
            let url = directory.appendingPathComponent(child)
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT != S_IFLNK else {
                throw DriverError(code: "BUNDLE_INVALID", message: "Symbolic links are not allowed in an evidence bundle.")
            }
        }
    }

    private static func validRelativeArtifactPath(_ path: String) -> Bool {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        return components.count == 2 && components[0] == "artifacts"
            && !components[1].isEmpty && components[1] != "." && components[1] != ".."
            && components[1].allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") }
    }

    private static func createPrivateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        _ = chmod(url.path, 0o700)
    }

    private static func writePrivateFile(_ data: Data, to url: URL) throws {
        let descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw DriverError(code: "BUNDLE_WRITE_FAILED", message: "Could not safely create an evidence bundle member.") }
        defer { close(descriptor) }
        do {
            try data.withUnsafeBytes { bytes in
                var offset = 0
                while offset < bytes.count {
                    let amount = Darwin.write(descriptor, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                    guard amount > 0 else { throw DriverError(code: "BUNDLE_WRITE_FAILED", message: "Could not write a complete evidence bundle member.") }
                    offset += amount
                }
            }
            guard fsync(descriptor) == 0 else { throw DriverError(code: "BUNDLE_WRITE_FAILED", message: "Could not flush an evidence bundle member.") }
        } catch {
            unlink(url.path)
            throw error
        }
    }

    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
