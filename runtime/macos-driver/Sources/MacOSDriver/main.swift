import AppKit
@preconcurrency import ApplicationServices
import Darwin
import Foundation
import ScreenCaptureKit

struct Main {
    static func main() async {
        do {
            try await run(Array(CommandLine.arguments.dropFirst()))
        } catch let error as DriverError {
            try? emit(["code": error.code, "message": error.message], schema: "macos.driver.error")
            Foundation.exit(2)
        } catch {
            try? emit(["code": "INTERNAL_ERROR", "message": error.localizedDescription], schema: "macos.driver.error")
            Foundation.exit(1)
        }
    }

    private static func run(_ arguments: [String]) async throws {
        guard let command = arguments.first else { throw usage() }
        let flags = parseFlags(Array(arguments.dropFirst()))
        if command == "native-service" {
            guard let instance = flags["--instance-id"] else { throw usage() }
            try NativeServiceLifecycle.runInternalMode(instanceID: instance)
            return
        }
        if command == "native-ax-worker" {
            guard let workFD = flags["--work-fd"].flatMap(Int32.init),
                  let controlFD = flags["--control-fd"].flatMap(Int32.init), let nonce = flags["--nonce"],
                  let epoch = flags["--epoch"].flatMap(UInt64.init) else { throw usage() }
            try NativeAXWorkerMode.run(workFD: workFD, controlFD: controlFD, nonce: nonce, epoch: epoch)
            return
        }
        if command == "native-input-watchdog" {
            guard let instance = flags["--instance-id"],
                  let livenessFD = flags["--liveness-fd"].flatMap(Int32.init) else { throw usage() }
            try NativeInputWatchdogMode.run(instanceID: instance, livenessFD: livenessFD)
            return
        }
        switch command {
        case "recovery-inspect", "recovery-abandon":
            // Deliberately local operator commands, outside the agent action protocol.
            // Strict parsing prevents unknown/duplicate flags from granting authority.
            let abandoning = command == "recovery-abandon"
            guard arguments.count == (abandoning ? 6 : 3), arguments[1] == "--action-id" else { throw usage() }
            if abandoning {
                guard arguments[3] == "--receipt-sha256", arguments[5] == "--acknowledge-unknown-outcome" else { throw usage() }
            }
            guard FileManager.default.fileExists(atPath: RuntimePaths.stateDirectory.appendingPathComponent("store.marker").path) else {
                throw DriverError(code: "JOURNAL_INCOMPLETE", message: "Recovery requires an existing retained journal; it cannot create a replacement store.")
            }
            let journal = try Journal(directory: RuntimePaths.stateDirectory, recoveryIndex: .production)
            if abandoning {
                let lease = try MutationLease()
                let result = try journal.abandonClosedTarget(actionID: arguments[2], expectedReceiptSHA256: arguments[4], acknowledgeUnknown: true, lease: lease)
                try emitNative(result)
            } else {
                let candidate = try journal.closedTargetRecoveryCandidate(actionID: arguments[2])
                try emit(NativeClosedTargetInspection(candidate: candidate,
                    targetProcessExited: NativeClosedTargetRecovery.processHasExited(candidate.processIdentity),
                    recordedDisposition: try journal.closedTargetDisposition(actionID: candidate.actionID)),
                    schema: "macos.driver.closed_target_recovery_inspection")
            }
        case "recovery-inspect-lost":
            // Also local operator commands. They never open or create a journal: the indexed
            // one is gone, and the retained inspection file stands in for its receipt.
            guard arguments.count == 5, arguments[1] == "--action-id", arguments[3] == "--evidence" else { throw usage() }
            try emit(try NativeLostJournalRecovery.production.inspect(actionID: arguments[2], evidencePath: arguments[4]),
                     schema: "macos.driver.lost_journal_recovery_inspection")
        case "recovery-abandon-lost":
            guard arguments.count == 9, arguments[1] == "--action-id", arguments[3] == "--evidence",
                  arguments[5] == "--confirmation-sha256", arguments[7] == "--acknowledge-unknown-outcome",
                  arguments[8] == "--acknowledge-lost-journal" else { throw usage() }
            try emitNative(try NativeLostJournalRecovery.production.abandon(actionID: arguments[2], evidencePath: arguments[4],
                confirmationSHA256: arguments[6], acknowledgeUnknown: true, acknowledgeLostJournal: true, lease: try MutationLease()))
        case "binary-info":
            guard arguments.count == 1 else { throw usage() }
            try emit(["build_version": NativeServiceLifecycle.buildVersion,
                      "native_protocol_version": String(NativeServiceLifecycle.protocolVersion),
                      "native_request_schema_version": "2",
                      "executable_sha256": NativeServiceLifecycle.executableDigest(CommandLine.arguments[0])],
                     schema: "macos.driver.binary_identity")
        case "request-accessibility":
            guard arguments.count == 1 else { throw usage() }
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            let trusted = AXIsProcessTrustedWithOptions(options)
            try emit(["accessibility_trusted": trusted, "permission_prompt_requested": !trusted], schema: "macos.driver.permission_request")
        case "doctor":
            try await dispatchRequest(try requestData("system.doctor", payload: [:]))
        case "apps":
            guard flags["--json"] != nil else { throw usage() }
            try await dispatchRequest(try requestData("apps.list", payload: [:]))
        case "observe":
            guard let bundle = flags["--bundle-id"] else { throw usage() }
            var payload: [String: Any] = ["bundle_id": bundle]
            if let pid = flags["--pid"] {
                guard let parsed = int32(pid) else { throw usage() }
                payload["pid"] = parsed
            }
            if let title = flags["--window-title"] { payload["window_title"] = title }
            if flags["--include-values"] != nil { payload["include_values"] = true }
            try await dispatchRequest(try requestData("ui.observe", payload: payload))
        case "screenshot":
            guard let bundle = flags["--bundle-id"], let output = flags["--output"] else { throw usage() }
            var payload: [String: Any] = ["bundle_id": bundle, "output_path": output]
            if let pid = flags["--pid"] {
                guard let parsed = int32(pid) else { throw usage() }
                payload["pid"] = parsed
            }
            if let title = flags["--window-title"] { payload["window_title"] = title }
            try await dispatchRequest(try requestData("capture.screenshot", payload: payload))
        case "record":
            guard let bundle = flags["--bundle-id"], let output = flags["--output"], let duration = Int(flags["--duration-ms"] ?? "5000") else { throw usage() }
            var payload: [String: Any] = ["bundle_id": bundle, "output_path": output, "duration_ms": duration]
            if let pid = flags["--pid"] {
                guard let parsed = int32(pid) else { throw usage() }
                payload["pid"] = parsed
            }
            if let title = flags["--window-title"] { payload["window_title"] = title }
            try await dispatchRequest(try requestData("capture.recording", payload: payload))
        case "action":
            guard let path = flags["--file"], path.hasPrefix("/") else { throw usage() }
            let actionData = try readBoundedFile(path)
            guard let payload = try JSONSerialization.jsonObject(with: actionData) as? [String: Any],
                  let requestID = payload["request_id"] as? String else { throw usage() }
            try await dispatchRequest(try requestData("ui.action", requestID: requestID, payload: payload))
        case "request":
            try await dispatchRequest(try requestInput(flags))
        case "journal":
            let limit = parsedLimit(flags["--limit"])
            try await dispatchRequest(try requestData("journal.list", payload: ["limit": limit]))
        case "artifacts":
            try await dispatchRequest(try requestData("journal.artifacts", payload: ["limit": parsedLimit(flags["--limit"])]))
        case "summary":
            guard let episode = flags["--episode-id"] else { throw usage() }
            try await dispatchRequest(try requestData("journal.summary", payload: ["episode_id": episode, "limit": parsedLimit(flags["--limit"])]))
        case "process":
            guard let bundle = flags["--bundle-id"], let pid = int32(flags["--pid"]), let start = flags["--process-start-time-ns"] else { throw usage() }
            try await dispatchRequest(try requestData("process.sample", payload: ["bundle_id": bundle, "pid": pid, "process_start_time_ns": start]))
        case "telemetry":
            let interval = Int(flags["--interval-ms"] ?? "1000") ?? -1
            try await dispatchRequest(try requestData("system.sample", payload: ["interval_ms": interval]))
        case "replay":
            if let bundlePath = flags["--bundle-dir"] {
                try await dispatchRequest(try requestData("evidence.replay", payload: ["bundle_dir": bundlePath]))
            } else {
                let limit = parsedLimit(flags["--limit"])
                try await dispatchRequest(try requestData("journal.replay", payload: ["limit": limit]))
            }
        case "export":
            guard let output = flags["--output-dir"] else { throw usage() }
            try await dispatchRequest(try requestData("evidence.export", payload: ["output_dir": output]))
        case "browser":
            try await dispatchRequest(try requestData("browser.session.status", payload: [:]))
        case "help", "--help", "-h":
            printUsage()
        default:
            throw usage()
        }
    }

    private static func dispatchRequest(_ data: Data) async throws {
        let request = try DriverRequestDecoder.decode(data)
        if request.operation.hasPrefix("native.") {
            let envelope = try NativeRequestDecoder.decode(data)
            if envelope.operation == .sessionStatus || envelope.operation == .sessionClose {
                try emit(try NativeServiceLifecycle.handlePublic(envelope), schema: "macos.driver.native_session")
            } else if envelope.operation == .observe || envelope.operation == .expand {
                let response = try NativeServiceLifecycle.dispatchReadOnly(data)
                if let error = try? JSONSerialization.jsonObject(with: response) as? [String: Any],
                   let code = error["error_code"] as? String, let message = error["message"] as? String {
                    throw DriverError(code: code, message: message)
                }
                let observation = try JSONDecoder().decode(NativeObservation.self, from: response)
                try emitNative(NativeObservationResponseEnvelope(requestID: envelope.requestID, result: observation))
            } else if envelope.operation == .wait {
                let response = try NativeServiceLifecycle.dispatchReadOnly(data)
                if let error = try? JSONSerialization.jsonObject(with: response) as? [String: Any],
                   let code = error["error_code"] as? String, let message = error["message"] as? String {
                    throw DriverError(code: code, message: message)
                }
                try emitNative(JSONDecoder().decode(NativeVerifierResponseEnvelope.self, from: response))
            } else if envelope.operation == .action {
                let journal = try Journal(directory: RuntimePaths.stateDirectory)
                if let replay = try NativeReceiptStore(journal: journal).lookup(request: envelope) {
                    try emitNative(replay)
                } else {
                    let response = try NativeServiceLifecycle.dispatchNativeAction(data)
                    if let error = try? JSONSerialization.jsonObject(with: response) as? [String: Any],
                       let code = error["error_code"] as? String, let message = error["message"] as? String {
                        throw DriverError(code: code, message: message)
                    }
                    if let replay = try? JSONDecoder().decode(NativeReceiptReplayEnvelope.self, from: response) {
                        try emitNative(replay)
                    } else {
                        try emitNative(JSONDecoder().decode(NativeResponseEnvelope.self, from: response))
                    }
                }
            } else if envelope.operation == .actionCancel {
                let response = try NativeServiceLifecycle.dispatchNativeAction(data)
                if let error = try? JSONSerialization.jsonObject(with: response) as? [String: Any],
                   let code = error["error_code"] as? String, let message = error["message"] as? String {
                    throw DriverError(code: code, message: message)
                }
                try emitNative(NativeActionCancellationEnvelope(requestID: envelope.requestID,
                    result: JSONDecoder().decode(NativeActionCancellationResult.self, from: response)))
            } else if envelope.operation == .actionStatus {
                guard case .actionStatus(let status) = envelope.payload else { throw usage() }
                try emitNative(try Journal(directory: RuntimePaths.stateDirectory).nativeActionStatus(
                    idempotencyKey: status.idempotencyKey, requestID: envelope.requestID))
            } else if envelope.operation == .actionReconcile {
                let response = try NativeServiceLifecycle.dispatchNativeAction(data)
                if let error = try? JSONSerialization.jsonObject(with: response) as? [String: Any],
                   let code = error["error_code"] as? String, let message = error["message"] as? String {
                    throw DriverError(code: code, message: message)
                }
                try emitNative(JSONDecoder().decode(NativeReconciliationResponse.self, from: response))
            } else {
                let receipt = NativeDispatchReceipt(dispatch: .notDispatched, outcome: .notImplemented, verification: .unavailable,
                    cleanup: .notRequired, emittedUnits: 0, evidenceIDs: [], errorCode: .unavailable, unavailableReason: .notImplemented)
                let response = NativeResponseEnvelope(schema: "macos.driver.native_response", schemaVersion: 2, requestID: request.requestID, result: receipt)
                try emitNative(response)
            }
            return
        }
        if request.operation.hasPrefix("profile.native.") {
            let response = try NativeServiceLifecycle.dispatchNativeProfile(data)
            if let error = try? JSONSerialization.jsonObject(with: response) as? [String: Any],
               let code = error["error_code"] as? String, let message = error["message"] as? String {
                throw DriverError(code: code, message: message)
            }
            FileHandle.standardOutput.write(response + Data([0x0A]))
            return
        }
        if request.operation.hasPrefix("browser.") || request.operation.hasPrefix("profile.") {
            try dispatchBrowser(request)
            return
        }
        switch request.operation {
        case "system.doctor":
            try emit(doctor(), schema: "macos.driver.doctor")
        case "apps.list":
            let apps = NSWorkspace.shared.runningApplications
                .filter { $0.activationPolicy == .regular && !HostPolicy.protectedBundleIDs.contains($0.bundleIdentifier ?? "") }
                .map { app -> AppInfo in
                    let start = processStartTimeNS(app)
                    let bundle = app.bundleIdentifier ?? "unknown"
                    let generation: String? = start.map { "\(bundle):\(app.processIdentifier):\($0)" }
                    let active = NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
                    return AppInfo(pid: app.processIdentifier, bundleID: app.bundleIdentifier, name: app.localizedName ?? "Unknown application", active: active, startTimeNS: start, startTimeClock: "unix_epoch", startTimeResolutionNS: "1000000", generationToken: generation)
                }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            try emit(apps, schema: "macos.driver.app_list")
        case "ui.observe":
            let observation = try AccessibilityReader(includeValues: request.payload["include_values"] as? Bool ?? false)
                .observe(bundleID: request.payload["bundle_id"] as! String, pid: (request.payload["pid"] as? NSNumber)?.int32Value, windowTitle: request.payload["window_title"] as? String)
            try emit(observation, schema: "macos.driver.observation")
        case "capture.screenshot":
            await initializeCaptureApplication()
            let receipt = try await Capture.screenshot(bundleID: request.payload["bundle_id"] as! String, pid: (request.payload["pid"] as? NSNumber)?.int32Value, windowTitle: request.payload["window_title"] as? String, outputPath: request.payload["output_path"] as! String)
            try Journal(directory: RuntimePaths.stateDirectory).recordArtifact(receipt, requestID: request.requestID)
            try emit(receipt, schema: "macos.driver.artifact")
        case "capture.recording":
            await initializeCaptureApplication()
            let receipt = try await Capture.recording(bundleID: request.payload["bundle_id"] as! String, pid: (request.payload["pid"] as? NSNumber)?.int32Value, windowTitle: request.payload["window_title"] as? String, outputPath: request.payload["output_path"] as! String, durationMS: (request.payload["duration_ms"] as! NSNumber).intValue)
            try Journal(directory: RuntimePaths.stateDirectory).recordArtifact(receipt, requestID: request.requestID)
            try emit(receipt, schema: "macos.driver.artifact")
        case "ui.action":
            let actionData = try JSONSerialization.data(withJSONObject: request.payload)
            let actionRequest = try ActionRequestDecoder.decode(actionData)
            try emit(try AccessibilityReader().perform(actionRequest), schema: "macos.driver.action_result")
        case "process.sample":
            try emit(try processMetrics(bundleID: request.payload["bundle_id"] as! String, pid: (request.payload["pid"] as! NSNumber).int32Value, expectedStartTimeNS: request.payload["process_start_time_ns"] as? String), schema: "macos.driver.process_metrics")
        case "system.sample":
            try emit(try hostMetrics(intervalMS: (request.payload["interval_ms"] as? NSNumber)?.intValue ?? 1000), schema: "macos.driver.host_metrics")
        case "evidence.export":
            let receipt = try EvidenceReplay.export(journal: Journal(directory: RuntimePaths.stateDirectory), outputPath: request.payload["output_dir"] as! String)
            try emit(receipt, schema: "macos.driver.evidence_export")
        case "evidence.replay":
            let replay = try EvidenceReplay.replay(bundlePath: request.payload["bundle_dir"] as! String)
            try emit(replay, schema: "macos.driver.evidence_replay")
        case "journal.list":
            let limit = (request.payload["limit"] as? NSNumber)?.intValue ?? 100
            try emit(try Journal(directory: RuntimePaths.stateDirectory).recent(limit: limit).reversed(), schema: "macos.driver.event_export")
        case "journal.replay":
            let limit = (request.payload["limit"] as? NSNumber)?.intValue ?? 100
            let records = try Journal(directory: RuntimePaths.stateDirectory).recent(limit: limit)
            try emit(ReplayOutput(mode: "evidence_playback", executor: "absent", events: Array(records.reversed())), schema: "macos.driver.replay")
        case "journal.summary":
            let limit = (request.payload["limit"] as? NSNumber)?.intValue ?? 500
            let summary = try Journal(directory: RuntimePaths.stateDirectory).episodeSummary(episodeID: request.payload["episode_id"] as! String, limit: limit)
            try emit(summary, schema: "macos.driver.episode_summary")
        case "journal.artifacts":
            let limit = (request.payload["limit"] as? NSNumber)?.intValue ?? 100
            try emit(try Journal(directory: RuntimePaths.stateDirectory).artifactManifest(limit: limit), schema: "macos.driver.artifact_manifest")
        default:
            throw DriverError(code: "UNSUPPORTED", message: "The requested operation is not implemented by this runtime.")
        }
    }

    /// Native v2 envelopes own their schema/version fields and must be emitted directly rather
    /// than nested inside the legacy v1 command envelope.
    private static func emitNative<T: Encodable>(_ value: T) throws {
        let data = try JSONEncoder.sorted.encode(value)
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data([0x0a]))
    }

    @MainActor
    private static func initializeCaptureApplication() {
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
    }

    private static func browserFaultCut(_ point: String) {
        // Opt-in crash cuts used only by the owned-profile qualification harness.
        guard ProcessInfo.processInfo.environment["MACOS_DRIVER_BROWSER_FAULT"] == point else { return }
        let file = RuntimePaths.stateDirectory.appendingPathComponent("browser-fault-fired").path
        let fd = open(file, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        if fd >= 0 { _ = fsync(fd); close(fd); _exit(86) }
    }

    private static func dispatchBrowser(_ request: DriverRequest) throws {
        let mutating = ["browser.tabs.activate", "browser.action", "browser.dialog.handle", "browser.files.upload", "profile.prepare", "profile.submit"].contains(request.operation)
            || CoreBrowsing.mutations.contains(request.operation)
        let lease = mutating ? try MutationLease() : nil
        defer { withExtendedLifetime(lease) {} }
        if let lease, !lease.canDispatch {
            throw DriverError(code: "LEASE_NOT_DISPATCH_CAPABLE", message: "An isolated test lease cannot authorize real browser input.")
        }
        let journal = try Journal(directory: RuntimePaths.stateDirectory,
            recoveryIndex: NativeRecoveryIndex.production, leaseEpoch: lease?.leaseEpoch)
        var action: (id: String, existing: Bool)?
        var preflightToken: String?
        var approval: String?
        var settled = CoreBrowsing.mutations.contains(request.operation)
        if mutating {
            if request.operation != "browser.dialog.handle" { try journal.ensureMutationAdmission() }
            guard let key = request.payload["idempotency_key"] as? String else { throw DriverError(code: "INVALID_REQUEST", message: "Browser mutation requires idempotency_key.") }
            let encoded = try JSONSerialization.data(withJSONObject: ["operation": request.operation, "payload": request.payload], options: [.sortedKeys])
            try journal.checkBrowserReplay(idempotencyKey: key, encodedRequest: encoded)
            do {
                var check = request.payload
                check["_phase"] = "prepare"
                var prepared = try BrowserClient.request(request, payloadOverride: check) as? [String: Any]
                if let question = prepared?["confirmation"] as? [String: Any], let id = question["id"] as? String, let message = question["message"] as? String {
                    try BrowserConsent.require(message)
                    // The first permit expired while the user was reading, so check the page again.
                    prepared = try BrowserClient.request(request, payloadOverride: check) as? [String: Any]
                    guard (prepared?["confirmation"] as? [String: Any])?["id"] as? String == id else {
                        throw DriverError(code: "CONFIRMATION_CHANGED", message: "The page changed while the user was deciding. Look at it again before continuing.")
                    }
                    approval = id
                }
                if request.operation == "browser.dialog.handle" {
                    try journal.ensureMutationAdmission(excludingBrowserAction: prepared?["parent_action_id"] as? String)
                    // With nothing unresolved behind it, answering a dialog is an ordinary browsing step.
                    settled = (try? journal.ensureMutationAdmission()) != nil
                }
                preflightToken = prepared?["preflight_token"] as? String
                guard preflightToken != nil else { throw DriverError(code: "BROWSER_PREFLIGHT_FAILED", message: "Worker did not issue an action preflight token.") }
            }
            let started = try journal.beginBrowserAction(requestID: request.requestID, idempotencyKey: key, encodedRequest: encoded, settled: settled)
            guard !started.1 else { throw DriverError(code: "BROWSER_REPLAY_REFUSED", message: "This browser mutation request was already admitted; observe and reconcile its prior result instead of replaying it.") }
            action = (started.0, false)
            if request.operation == "profile.submit", let token = request.payload["prepare_token"] as? String {
                do {
                    _ = try BrowserClient.request(DriverRequest(requestID: request.requestID, operation: "profile.bindJournal", payload: ["prepare_token": token, "action_id": started.0]))
                } catch {
                    try? journal.finish(actionID: started.0, requestID: request.requestID, dispatch: "not_yet_attempted", outcome: "failed_before_dispatch", verification: "preflight_failed", message: "Could not bind the pending profile operation to its journal action.")
                    throw error
                }
            }
            if request.operation == "profile.submit" { browserFaultCut("after_intent") }
            if !settled { try journal.markDispatchPossible(actionID: started.0, requestID: request.requestID) }
            if request.operation == "profile.submit" { browserFaultCut("after_dispatch_marker") }
        }
        do {
            var executePayload = request.payload
            if let preflightToken { executePayload["_phase"] = "execute"; executePayload["_preflight_token"] = preflightToken }
            if let action { executePayload["_journal_action_id"] = action.id }
            if let approval { executePayload["_user_confirmed"] = approval }
            let response: Any
            if request.operation == "browser.handoff.prepare" { response = try BrowserHandoff.prepare(request) }
            else if request.operation == "browser.handoff.complete" { response = try BrowserHandoff.complete(request) }
            else { response = try BrowserClient.request(request, payloadOverride: mutating ? executePayload : nil) }
            if request.operation == "browser.downloads.save", let file = response as? [String: Any] { try journal.recordBrowserDownload(file, requestID: request.requestID) }
            if request.operation == "profile.submit" { browserFaultCut("before_outcome") }
            if let action, settled {
                try journal.recordSettledOutcome(actionID: action.id, requestID: request.requestID, dispatch: "may_have_dispatched", outcome: "completed", code: nil)
            } else if let action {
                let result = response as? [String: Any]
                let uncertainSubmit = request.operation == "profile.submit" && (result?["state"] as? String == "dispatch_possible")
                try journal.finish(actionID: action.id, requestID: request.requestID, dispatch: "may_have_dispatched", outcome: uncertainSubmit ? "outcome_unknown" : "completed", verification: uncertainSubmit ? "not_verified" : "not_verified", message: nil)
            }
            if request.operation == "profile.reconcile", let result = response as? [String: Any], result["state"] as? String == "accepted",
               let actionID = result["journal_action_id"] as? String, let acceptanceID = result["acceptance_id"] as? String, let destination = result["destination"] as? String {
                try journal.resolveBrowserAction(actionID: actionID, requestID: request.requestID, acceptanceID: acceptanceID, destination: destination)
            }
            let output: [String: Any] = ["schema": "macos.driver.browser", "schema_version": 1, "request_id": request.requestID, "result": response]
            let bytes = try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys, .withoutEscapingSlashes])
            FileHandle.standardOutput.write(bytes)
            FileHandle.standardOutput.write(Data([0x0A]))
        } catch {
            if let action, settled {
                let failure = CoreBrowsing.failure(error)
                try? journal.recordSettledOutcome(actionID: action.id, requestID: request.requestID, dispatch: failure.dispatch, outcome: failure.outcome, code: (error as? DriverError)?.code)
                throw failure.reported
            } else if let action {
                try? journal.finish(actionID: action.id, requestID: request.requestID, dispatch: "may_have_dispatched", outcome: "outcome_unknown", verification: "not_verified", message: "Browser worker returned an error after dispatch was durably marked possible.")
            }
            throw error
        }
    }

    private static func requestInput(_ flags: [String: String]) throws -> Data {
        let hasFile = flags["--file"] != nil
        let hasStdin = flags["--stdin"] != nil
        guard hasFile != hasStdin else { throw usage() }
        if let path = flags["--file"] {
            guard path.hasPrefix("/") else { throw usage() }
            return try readBoundedFile(path)
        }
        guard isatty(STDIN_FILENO) == 0 else {
            throw DriverError(code: "INVALID_REQUEST", message: "--stdin requires piped input; no request was read.")
        }
        return try readBounded(FileHandle.standardInput)
    }

    private static func readBoundedFile(_ path: String) throws -> Data {
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? handle.close() }
        return try readBounded(handle)
    }

    private static func readBounded(_ handle: FileHandle) throws -> Data {
        var result = Data()
        while result.count < 1_048_577 {
            let remaining = 1_048_577 - result.count
            let chunk = try handle.read(upToCount: min(64 * 1024, remaining)) ?? Data()
            if chunk.isEmpty { break }
            result.append(chunk)
        }
        return result
    }

    private static func requestData(_ operation: String, requestID: String = UUID().uuidString.lowercased(), payload: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "schema": "macos.driver.request",
            "schema_version": 1,
            "request_id": requestID,
            "operation": operation,
            "payload": payload
        ], options: [.sortedKeys])
    }

    private static func parsedLimit(_ value: String?) -> Int {
        guard let value, let result = Int(value), (1...500).contains(result) else { return 100 }
        return result
    }

    private static func doctor() -> DoctorReport {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let osString = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        let axReady = AXIsProcessTrusted()
        let scrollToVisibleAvailable = os.majorVersion >= 26
        var caps = [
            Capability(operation: "observe.ax", implementation: "implemented", readiness: axReady ? "ready" : "permission_required", qualification: "available_untested", modelConsumption: "structured_text", hostPolicy: "unknown"),
            Capability(operation: "capture.image", implementation: "implemented", readiness: "unknown_no_capture_performed", qualification: "available_untested", modelConsumption: "host_dependent", hostPolicy: "unknown"),
            Capability(operation: "interaction.ax_action", implementation: "implemented_limited", readiness: axReady ? "ready" : "permission_required", qualification: "available_untested", modelConsumption: "structured_text", hostPolicy: "unknown"),
            Capability(operation: "interaction.set_value", implementation: "implemented_limited", readiness: axReady ? "ready" : "permission_required", qualification: "available_untested", modelConsumption: "structured_text", hostPolicy: "unknown"),
            Capability(operation: "native.observe.wait", implementation: "implemented_limited", readiness: axReady ? "ready" : "permission_required", qualification: "available_untested", modelConsumption: "structured_text", hostPolicy: "protected_services_denied"),
            Capability(operation: "native.action.semantic_ax", implementation: "implemented_limited", readiness: axReady ? "worker_and_fresh_reference_required" : "permission_required", qualification: "implemented_unqualified", modelConsumption: "structured_text", hostPolicy: "protected_services_denied"),
            Capability(operation: "native.action.foreground_input", implementation: "guarded_watchdog_dispatch", readiness: "fresh_worker_guard_and_post_event_permission_required", qualification: "not_qualified", modelConsumption: "structured_text", hostPolicy: "protected_services_denied"),
            Capability(operation: "native.action.reconcile", implementation: "trusted_journal_evidence", readiness: "recorded_no_dispatch_or_public_profile_receipt_required", qualification: "not_qualified", modelConsumption: "structured_text", hostPolicy: "protected_services_denied"),
            Capability(operation: "interaction.scroll_to_visible", implementation: scrollToVisibleAvailable ? "implemented_limited" : "unsupported", readiness: scrollToVisibleAvailable ? (axReady ? "ready" : "permission_required") : "os_version_unsupported", qualification: scrollToVisibleAvailable ? "available_untested" : "not_available", modelConsumption: scrollToVisibleAvailable ? "structured_text" : "unavailable", hostPolicy: "unknown"),
            Capability(operation: "capture.recording", implementation: "implemented_bounded", readiness: "permission_dependent", qualification: "available_untested", modelConsumption: "host_dependent", hostPolicy: "unknown"),
            Capability(operation: "browser.cdp", implementation: "implemented_scoped", readiness: "explicit_loopback_endpoint_and_target_ids_required", qualification: "available_untested", modelConsumption: "structured_text", hostPolicy: "protected_services_denied"),
            Capability(operation: "browser.observe", implementation: "implemented_limited", readiness: "explicitly_selected_tab_and_frame_required", qualification: "fixture_qualified_frames_and_open_shadow", modelConsumption: "structured_text", hostPolicy: "protected_services_denied"),
            Capability(operation: "browser.action", implementation: "implemented_limited", readiness: "explicitly_selected_tab_required", qualification: "fixture_qualified", modelConsumption: "structured_text", hostPolicy: "protected_services_denied"),
            Capability(operation: "browser.core", implementation: "implemented", readiness: "node_and_chrome_required_user_approves_launch", qualification: "fixture_qualified_headless", modelConsumption: "structured_text_and_image", hostPolicy: "site_list_enforced_for_launched_chrome"),
            Capability(operation: "browser.dialog", implementation: "implemented", readiness: "pending_dialog_required", qualification: "fixture_qualified_headed_and_headless", modelConsumption: "structured_text", hostPolicy: "protected_services_denied"),
            Capability(operation: "browser.native_handoff", implementation: "implemented", readiness: axReady ? "unique_browser_window_and_native_accessibility_required" : "accessibility_permission_required", qualification: "implemented_unqualified", modelConsumption: "structured_text", hostPolicy: "protected_services_denied"),
            Capability(operation: "profile.native_form", implementation: "service_owned_v2_profile_workflow", readiness: axReady ? "service_worker_and_owned_fixture_required" : "accessibility_permission_required", qualification: "implemented_unqualified", modelConsumption: "structured_text", hostPolicy: "protected_services_denied"),
            Capability(operation: "profile.rich_composer", implementation: "implemented_fixture_qualified", readiness: "qualified_composer_marker_required", qualification: "fixture_qualified", modelConsumption: "structured_text", hostPolicy: "protected_services_denied"),
            Capability(operation: "telemetry.process", implementation: "implemented_basic", readiness: "process_specific", qualification: "available_untested", modelConsumption: "structured_text", hostPolicy: "unknown"),
            Capability(operation: "telemetry.host", implementation: "implemented_basic", readiness: "host_statistics_available", qualification: "available_untested", modelConsumption: "structured_text", hostPolicy: "unknown"),
            Capability(operation: "telemetry.disk", implementation: "unsupported", readiness: "not_configured", qualification: "not_available", modelConsumption: "unavailable", hostPolicy: "unknown"),
            Capability(operation: "telemetry.network", implementation: "unsupported", readiness: "not_configured", qualification: "not_available", modelConsumption: "unavailable", hostPolicy: "unknown"),
            Capability(operation: "telemetry.energy", implementation: "unsupported", readiness: "not_configured", qualification: "not_available", modelConsumption: "unavailable", hostPolicy: "unknown"),
            Capability(operation: "evidence.export", implementation: "implemented_bounded", readiness: "local_filesystem", qualification: "available_untested", modelConsumption: "structured_text", hostPolicy: "unknown"),
            Capability(operation: "evidence.replay", implementation: "implemented_offline", readiness: "local_bundle", qualification: "available_untested", modelConsumption: "structured_text", hostPolicy: "unknown")
        ]
        var nativeContext = NativeCapabilityContext()
        nativeContext.accessibilityTrusted = axReady
        caps += NativeCapabilities.variants.map { variant in
            var context = nativeContext
            if variant.operation == "reveal" { context.osSupportsAction = scrollToVisibleAvailable }
            return NativeCapabilities.evaluate(variant, context: context)
        }
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        var report = DoctorReport(product: "macos-driver", version: "0.1.0", osVersion: osString, architecture: architecture, guiSession: "unknown", accessibilityTrusted: axReady, capabilities: caps, targetPolicy: TargetPolicyReport(defaultDecision: "unknown", explicitDenials: HostPolicy.protectedBundleIDs.sorted()))
        report.nativeSession = NativeDesktopSessionSample.current().diagnostic
        do {
            try NativeRecoveryIndex.production.ensureMutationAdmission()
            report.mutationAdmission = "clear"
        } catch let error as DriverError {
            report.mutationAdmission = error.code
        } catch {
            report.mutationAdmission = "RECOVERY_INDEX_UNAVAILABLE"
        }
        return report
    }

    private static func parseFlags(_ arguments: [String]) -> [String: String] {
        var result: [String: String] = [:]
        var index = 0
        while index < arguments.count {
            let key = arguments[index]
            if key.hasPrefix("--") {
                if index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--") {
                    result[key] = arguments[index + 1]
                    index += 2
                } else {
                    result[key] = "true"
                    index += 1
                }
            } else {
                index += 1
            }
        }
        return result
    }

    private static func int32(_ value: String?) -> Int32? {
        guard let value, let result = Int32(value), result > 0 else { return nil }
        return result
    }

    private static func usage() -> DriverError {
        DriverError(code: "USAGE", message: "Run macos-driver help for supported commands.")
    }

    private static func printUsage() {
        print("""
        macos-driver — bounded macOS observation and verified semantic actions

        request --file /absolute/request.json | --stdin
        doctor
        request-accessibility
        apps --json
        observe --bundle-id ID [--pid PID] [--window-title TITLE]
        screenshot --bundle-id ID --output /absolute/path.png [--pid PID] [--window-title TITLE]
        record --bundle-id ID --output /absolute/path.mp4 [--duration-ms 5000] [--pid PID] [--window-title TITLE]
        telemetry [--interval-ms 1000]
        action --file /absolute/request.json
        journal [--limit N]
        artifacts [--limit N]
        summary --episode-id ID [--limit N]
        replay [--limit N]       offline evidence playback only
        export --output-dir /absolute/new-bundle-dir
        replay --bundle-dir /absolute/evidence-bundle-dir
        recovery-inspect --action-id ID
        recovery-abandon --action-id ID --receipt-sha256 SHA256 --acknowledge-unknown-outcome
        recovery-inspect-lost --action-id ID --evidence /absolute/inspection.json
        recovery-abandon-lost --action-id ID --evidence /absolute/inspection.json --confirmation-sha256 SHA256 --acknowledge-unknown-outcome --acknowledge-lost-journal

        Native mutations use native.observe/native.action v2; legacy action references require migration.
        Recovery abandonment is an explicit operator decision in the retained MACOS_DRIVER_STATE_DIR.
        It preserves the unknown receipt, never replays the action, and does not establish acceptance or qualification.
        The -lost forms apply only when the indexed journal directory no longer exists; the evidence is an earlier recovery-inspect result.
        binary-info returns executable SHA-256 and native protocol/schema versions without starting a service.
        Foreground input requires explicit authorization and fresh worker guards. Live native qualification remains pending.
        """)
    }
}

func processStartTimeNS(_ app: NSRunningApplication) -> String? {
    // LaunchServices may omit launchDate for a CDP browser launched by a harness.
    // Use the kernel process start time consistently across short-lived CLI calls.
    var info = proc_bsdinfo()
    let expected = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(app.processIdentifier, PROC_PIDTBSDINFO, 0, &info, expected) == expected,
          info.pbi_start_tvsec > 0 else { return nil }
    let milliseconds = UInt64(info.pbi_start_tvsec) * 1000 + UInt64(info.pbi_start_tvusec) / 1000
    return String(milliseconds * 1_000_000)
}

// main.swift is top-level code, so Swift 6.3 and earlier reject @main here.
await Main.main()
