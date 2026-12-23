import AppKit
import ApplicationServices
import Foundation

private final class NativeWorkerFixedGeneration: NativeCancellationGenerationSource {
    let currentGeneration = NativeCancellationGeneration(value: 0)
}

/// Lives for exactly one worker epoch. AX elements, registry, continuation state and observers
/// are retained here and never leave the child process.
/// All mutable state is confined to the AX worker's main run loop; NSWorkspace termination
/// callbacks are explicitly delivered on that same queue.
final class NativeAXReadOnlyService: @unchecked Sendable {
    private let windowWitnesses = NativeWindowWitnessRegistry()
    private let containerWitnesses = NativeWindowWitnessRegistry()
    private let nonce: String
    let epoch: UInt64
    var applicationHandle: AXHandle?
    var frontmostProcessID: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var backend: SystemAXBackend?
    var registry: NativeTargetRegistry?
    private var snapshotter: NativeAXSnapshotter?
    var authority: NativeTargetRegistryAuthority?
    private var observer: NativeAXObserverSession?
    private var coordinator: NativeAXInvalidationCoordinator?
    private var terminationObserver: NSObjectProtocol?
    private var observedPID: pid_t?
    private var observerEpoch: UInt64 = 1
    var generation = 0
    private var includeValues = false
    var inputSourceIDProvider: () -> String? = { NativeKeyboardInputSource.currentID() }
    var inputDisplayFramesProvider: (() throws -> [NativeRect])?
    var inputGuardState: NativeInputGuardState?
    var desktopSessionGuard: NativeDesktopSessionGuard?
    private var desktopRevision: UInt64?

    func requireDesktopSession(observation: Bool = false) throws {
        guard let desktopSessionGuard else { return } // Test rigs install fake AX without the production handle entry point.
        let state = desktopSessionGuard.checkpoint()
        let changed = desktopRevision.map { $0 != state.revision } ?? false
        if changed || !state.ready { stop() }
        desktopRevision = state.revision
        guard state.ready else { throw DriverError(code: "SESSION_NOT_READY", message: "Permission/session readiness is unavailable (\(state.blockers.joined(separator: ", "))); references and prepared input were invalidated. No prompt requested.") }
        if changed && !observation { throw DriverError(code: "STALE_REFERENCE", message: "A permission/session gap requires fresh observation.") }
    }

    init(nonce: String, epoch: UInt64) { self.nonce = nonce; self.epoch = epoch }

    func handle(_ data: Data, cancellation: NativeCancellationToken, parentDeadline: UInt64? = nil) -> Data {
        do {
            let request = try NativeRequestDecoder.decode(data)
            if desktopSessionGuard == nil { desktopSessionGuard = NativeDesktopSessionGuard(sample: NativeDesktopSessionSample.current, notifications: true) }
            try requireDesktopSession(observation: request.operation == .observe)
            let timeoutMS: Int
            if case .wait(let payload) = request.payload { timeoutMS = payload.timeoutMS }
            else { timeoutMS = 5_000 }
            let now = DispatchTime.now().uptimeNanoseconds
            guard parentDeadline.map({ $0 > now }) ?? true else { throw NativeDeadlineError.expired }
            let budget = min(UInt64(timeoutMS) * 1_000_000, parentDeadline.map { $0 - now } ?? UInt64.max)
            let context = try Self.context(timeoutNanoseconds: budget, cancellation: cancellation)
            let response: Data
            switch (request.operation, request.payload) {
            case (.observe, .observe(let payload)):
                response = try JSONEncoder().encode(observe(payload, context: context))
            case (.expand, .expand(let payload)):
                guard let snapshotter else { throw DriverError(code: "STALE_CONTINUATION", message: "The observation session is no longer active.") }
                response = try JSONEncoder().encode(snapshotter.expand(payload, includeValues: includeValues, context: context))
            case (.wait, .wait(let payload)):
                response = try wait(payload, requestID: request.requestID, context: context)
            default:
                throw DriverError(code: "NOT_IMPLEMENTED", message: "Only native observe, expand and typed wait are available in this read-only service.")
            }
            guard response.count <= NativeWorkerProtocol.maximumPayload else { throw DriverError(code: "RESPONSE_TOO_LARGE", message: "The native read response exceeded its bounded size.") }
            return response
        } catch let error as DriverError {
            return (try? JSONSerialization.data(withJSONObject: ["error_code": error.code, "message": error.message])) ?? Data()
        } catch let error as NativeAXSnapshotError {
            return (try? JSONSerialization.data(withJSONObject: ["error_code": "OBSERVATION_UNAVAILABLE", "message": String(describing: error)])) ?? Data()
        } catch {
            return (try? JSONSerialization.data(withJSONObject: ["error_code": "OBSERVATION_UNAVAILABLE", "message": "The read-only AX observation could not be completed."])) ?? Data()
        }
    }

    func stop() {
        windowWitnesses.invalidateAll(); containerWitnesses.invalidateAll()
        inputGuardState = nil
        if let terminationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(terminationObserver)
            self.terminationObserver = nil
        }
        observedPID = nil
        observer?.stop()
        observer = nil; coordinator = nil; snapshotter = nil; registry = nil; backend = nil; authority = nil; applicationHandle = nil
    }

    private func observe(_ payload: NativeObservePayload, context: AXCallContext) throws -> NativeObservation {
        try HostPolicy.requirePermitted(bundleID: payload.bundleID)
        guard AXIsProcessTrusted() else {
            throw DriverError(code: "PERMISSION_REQUIRED", message: "Accessibility permission is not ready for the native worker. No permission prompt was requested.")
        }
        let apps = NSWorkspace.shared.runningApplications.filter { app in
            app.bundleIdentifier == payload.bundleID && (payload.pid.map { requestedPID in Int(app.processIdentifier) == requestedPID } ?? true)
                && !app.isTerminated
        }
        guard apps.count == 1, let app = apps.first else {
            throw DriverError(code: apps.count > 1 ? "AMBIGUOUS_TARGET" : "TARGET_LOST",
                message: apps.count > 1 ? "More than one matching process is running; specify its PID." : "The requested process is not running.")
        }
        guard let startText = processStartTimeNS(app) else {
            throw DriverError(code: "IDENTITY_UNAVAILABLE", message: "The process start identity is unavailable; no target references were issued.")
        }
        let pid = app.processIdentifier
        let appHandle = AXHandle(platformObject: AXUIElementCreateApplication(pid) as AnyObject)
        let newBackend = SystemAXBackend(documentEditorProcess: NativeTargetProcessIdentity(bundleID: payload.bundleID,
            pid: pid, processStartIdentity: startText, executableIdentity: app.bundleURL?.standardizedFileURL.path ?? "unavailable"))
        let values: [AXHandle]
        switch newBackend.copyAttribute(kAXWindowsAttribute as String, from: appHandle, context: context) {
        case .value(.array(let elements)): values = elements
        case .value(.element(let element)): values = [element]
        case .absent: values = []
        case .failure: values = []
        default: values = []
        }
        guard !values.isEmpty else { throw DriverError(code: "OBSERVATION_UNAVAILABLE", message: "The target process exposes no accessible windows.") }
        let window: AXHandle
        if let title = payload.windowTitle {
            let matches = values.filter { readString(kAXTitleAttribute as String, from: $0, backend: newBackend, context: context) == title }
            guard matches.count == 1, let match = matches.first else {
                throw DriverError(code: matches.isEmpty ? "TARGET_LOST" : "AMBIGUOUS_TARGET", message: "The requested window title did not resolve uniquely.")
            }
            window = match
        } else if values.count == 1, let only = values.first { window = only }
        else { throw DriverError(code: "AMBIGUOUS_TARGET", message: "The process has multiple windows; specify a unique window title.") }

        // A new observation owns a new process/session registry. Old worker refs are invalidated first.
        inputGuardState = nil
        observer?.stop(); observer = nil; coordinator = nil; registry?.invalidateAll()
        generation &+= 1
        includeValues = payload.includeValues
        let process = NativeTargetProcessIdentity(bundleID: payload.bundleID, pid: pid,
            processStartIdentity: startText, executableIdentity: app.bundleURL?.standardizedFileURL.path ?? "unavailable")
        let newAuthority = NativeTargetRegistryAuthority(producerID: "native-cli", sessionEpoch: nonce,
            workerEpoch: String(epoch), processGeneration: "\(pid):\(startText)", process: process)
        let processProvider: NativeTargetRegistry.ProcessIdentityProvider = {
            guard let current = NSWorkspace.shared.runningApplications.first(where: { $0.processIdentifier == pid && !$0.isTerminated }),
                  current.bundleIdentifier == payload.bundleID, processStartTimeNS(current) == startText else { return nil }
            return process
        }
        let newRegistry = NativeTargetRegistry(maximumEntries: 2048, clock: { DispatchTime.now().uptimeNanoseconds },
            processIdentityProvider: processProvider)
        let snapshotter = NativeAXSnapshotter(backend: newBackend, registry: newRegistry, authority: newAuthority,
            snapshotGeneration: { [weak self] in self?.generation ?? 0 })
        let newLedger = NativeAXInvalidationLedger(registrationEpoch: observerEpoch)
        let newCoordinator = NativeAXInvalidationCoordinator(ledger: newLedger, registry: newRegistry, backend: newBackend,
            context: { try Self.context(timeoutNanoseconds: 1_000_000_000, cancellation: nil) })
        let newObserver = try NativeAXObserver.create(processID: pid, application: appHandle) { [weak self, weak newCoordinator] element, name in
            if name == kAXUIElementDestroyedNotification as String {
                let equal: (AXHandle, AXHandle) -> Bool? = { left, right in
                    guard let eventContext = try? Self.context(timeoutNanoseconds: 50_000_000, cancellation: nil) else { return nil }
                    if case .value(let value) = newBackend.isEqual(left, right, context: eventContext) { return value }
                    return nil
                }
                self?.windowWitnesses.destroyed(element, equal: equal)
                self?.containerWitnesses.destroyed(element, equal: equal)
            }
            newCoordinator?.receive(element: element, notification: name)
        }
        _ = try newObserver.registerSupportedNotifications()
        for observedWindow in values { _ = try newObserver.registerNotifications(on: observedWindow) }
        backend = newBackend; registry = newRegistry; authority = newAuthority; applicationHandle = appHandle
        self.snapshotter = snapshotter; coordinator = newCoordinator
        observer = NativeAXObserverSession(ledger: newLedger, lease: newObserver, registry: newRegistry)
        watchProcessTermination(pid, processStart: startText)
        let snapshot = try snapshotter.observe(window: window, scopeDescription: payload.windowTitle ?? "unique_window",
            maximumDepth: payload.maxDepth, maximumNodes: payload.maxNodes, pageSize: 128,
            includeValues: payload.includeValues, context: context)
        let witness = windowWitnesses.witness(window: window, process: newAuthority.processGeneration,
            now: DispatchTime.now().uptimeNanoseconds) { left, right in
                if case .value(let equal) = newBackend.isEqual(left, right, context: context) { return equal }
                return nil
            }
        let selected: Bool
        if frontmostProcessID() == pid,
           case .value(.element(let focused)) = newBackend.copyAttribute(kAXFocusedWindowAttribute as String, from: appHandle, context: context),
           case .value(true) = newBackend.isEqual(focused, window, context: context) { selected = true }
        else { selected = false }
        var containers: [String:String] = [:]
        for node in snapshot.nodes where ["AXScrollArea", "AXTable", "AXOutline", "AXList"].contains(node.role ?? "") {
            guard containers.count < 64, let ref = node.ref,
                  let handle = try? newRegistry.retainedHandle(for: ref, authority: newAuthority, backend: newBackend, context: context) else { continue }
            _ = try newObserver.registerNotifications(on: handle)
            containers[ref.elementToken] = containerWitnesses.witness(window: handle,
                process: newAuthority.processGeneration + ":" + witness, now: DispatchTime.now().uptimeNanoseconds) { left, right in
                    if case .value(let equal) = newBackend.isEqual(left, right, context: context) { return equal }
                    return nil
                }
        }
        return NativeObservation(generation: snapshot.generation, scope: snapshot.scope, nodes: snapshot.nodes,
            coverage: snapshot.coverage, windowWitness: witness, selectedWindow: selected, containerWitnesses: containers)
    }

    private func readString(_ name: String, from handle: AXHandle, backend: AXBackend, context: AXCallContext) -> String? {
        guard case .value(.string(let value)) = backend.copyAttribute(name, from: handle, context: context) else { return nil }
        return value
    }

    private func wait(_ payload: NativeWaitPayload, requestID: String, context: AXCallContext) throws -> Data {
        guard let backend, let registry, let authority else {
            throw DriverError(code: "STALE_REFERENCE", message: "No active native observation owns this target reference.")
        }
        let target: AXHandle
        do { target = try registry.retainedHandle(for: payload.ref, authority: authority, backend: backend, context: context) }
        catch {
            throw DriverError(code: "STALE_REFERENCE", message: "The target reference expired or no longer matches this worker, process and snapshot.")
        }
        let containerReference = try registry.reference(for: payload.ref.windowToken, authority: authority)
        let container = try registry.retainedHandle(for: containerReference, authority: authority, backend: backend, context: context)
        let predicate: NativeVerificationPredicate
        switch payload.predicate {
        case .exists: predicate = .exists
        case .enabled: predicate = .enabled
        case .selected: predicate = .selected
        case .focused: predicate = .focused
        case .valueEquals: predicate = .valueEquals(payload.value ?? "")
        case .booleanEquals:
            guard let value = payload.value, let expected = Bool(value) else {
                throw DriverError(code: "INVALID_REQUEST", message: "boolean_equals requires true or false.")
            }
            predicate = .booleanEquals(expected)
        case .numericEquals:
            guard let value = payload.value, let expected = Double(value), expected.isFinite else {
                throw DriverError(code: "INVALID_REQUEST", message: "numeric_equals requires a finite number.")
            }
            predicate = .numericEquals(expected)
        case .expectedWindowPresent: predicate = .expectedWindowPresent(payload.value ?? "")
        case .visibleWithinContainer: predicate = .visibleWithinContainer
        }
        let result = NativeVerifier().wait(for: predicate, target: target, backend: backend,
            authority: authority, context: context, container: container,
            targetIdentity: "\(payload.ref.windowToken):\(payload.ref.elementToken):\(payload.ref.snapshotGeneration):\(payload.ref.subtreeGeneration)",
            validateTarget: { _ = try registry.retainedHandle(for: payload.ref, authority: authority, backend: backend, context: context) })
        return try JSONEncoder().encode(NativeVerifierResponseEnvelope(requestID: requestID, result: result))
    }

    private func watchProcessTermination(_ pid: pid_t, processStart: String) {
        let registrationGeneration = generation
        if let terminationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(terminationObserver)
        }
        observedPID = pid
        terminationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            guard let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  NativeAXTerminationScope.matches(expectedPID: pid, expectedStart: processStart,
                    registeredGeneration: registrationGeneration, currentGeneration: self?.generation,
                    notificationPID: application.processIdentifier, notificationStart: processStartTimeNS(application)) else { return }
            self?.targetProcessExited(pid)
        }
    }

    private func targetProcessExited(_ pid: pid_t) {
        guard observedPID == pid else { return }
        windowWitnesses.invalidateAll(); containerWitnesses.invalidateAll()
        coordinator?.processExited()
        observer?.stop()
        observer = nil
        coordinator = nil
        snapshotter = nil
        registry = nil
        backend = nil
        authority = nil
        applicationHandle = nil
        inputGuardState = nil
        if let terminationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(terminationObserver)
            self.terminationObserver = nil
        }
        observedPID = nil
    }

    static func context(timeoutNanoseconds: UInt64, cancellation: NativeCancellationToken?) throws -> AXCallContext {
        let clock = SystemNativeClock()
        let deadline = try NativeDeadline.after(nanoseconds: timeoutNanoseconds, clock: clock)
        let generation = NativeCancellationGeneration(value: 0)
        return AXCallContext(deadline: deadline, cancellation: NativeWorkerFixedGeneration(),
            expectedGeneration: generation, token: cancellation, perCallCapNanoseconds: 250_000_000)
    }
}
