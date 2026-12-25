import ApplicationServices
import CoreFoundation
import Foundation

/// Notification delivery is advisory. Callers must re-read AX state before relying on it.
enum NativeAXInvalidationKind: String, Sendable, CaseIterable {
    case elementDestroyed, focusedElementChanged, focusedWindowChanged, windowCreated
    case titleChanged, valueChanged, layoutChanged, moved, resized, selectedTextChanged
    case rowCountChanged, scrolled, processExited, workerRestarted, sessionClosed
}

struct NativeAXInvalidation: Sendable, Equatable {
    let registrationEpoch: UInt64
    let sequence: UInt64
    let kind: NativeAXInvalidationKind
    let targetToken: String?
}

enum NativeAXNotificationRegistration: Equatable {
    case registered(String)
    case unsupported(String)
    case failed(String, Int32)
}

enum NativeAXObserverError: Error, Equatable {
    case invalidProcess, invalidHandle, createFailed(Int32), runLoopUnavailable
}

enum NativeAXPollResult: Equatable { case changed, deadline, cancelled }

/// Used when an app does not support the relevant AX notification. Each poll performs a fresh
/// backend read and is bounded by the original monotonic deadline and cancellation signal.
enum NativeAXFreshReadPoller {
    static func wait(until deadline: UInt64, interval: UInt64, clock: NativeMonotonicClock,
                     isCancelled: () -> Bool, readChanged: () throws -> Bool,
                     sleep: (UInt64) -> Void = { ns in Thread.sleep(forTimeInterval: Double(ns) / 1_000_000_000) }) rethrows -> NativeAXPollResult {
        guard interval > 0 else { return .deadline }
        while true {
            if isCancelled() { return .cancelled }
            if clock.nowNanoseconds >= deadline { return .deadline }
            let changed = try readChanged()
            if isCancelled() { return .cancelled }
            let now = clock.nowNanoseconds
            if changed, now < deadline { return .changed }
            guard now < deadline else { return .deadline }
            sleep(min(interval, deadline - now))
        }
    }
}

private final class NativeAXObserverCallbackBox {
    let callback: (AXHandle, String) -> Void
    init(_ callback: @escaping (AXHandle, String) -> Void) { self.callback = callback }
}

private func nativeAXObserverCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    let box = Unmanaged<NativeAXObserverCallbackBox>.fromOpaque(refcon).takeUnretainedValue()
    box.callback(AXHandle(platformObject: element), notification as String)
}

/// Owns one per-process observer and every successful registration. Create, use and tear down
/// it on the AX worker's serial run loop. The callback must enqueue state changes on that worker.
final class NativeAXObserver: NativeAXObserverLease {
    static let notificationNames: [(String, NativeAXInvalidationKind)] = [
        (kAXUIElementDestroyedNotification as String, .elementDestroyed),
        (kAXFocusedUIElementChangedNotification as String, .focusedElementChanged),
        (kAXFocusedWindowChangedNotification as String, .focusedWindowChanged),
        (kAXWindowCreatedNotification as String, .windowCreated),
        (kAXTitleChangedNotification as String, .titleChanged),
        (kAXValueChangedNotification as String, .valueChanged),
        (kAXLayoutChangedNotification as String, .layoutChanged),
        (kAXMovedNotification as String, .moved),
        (kAXResizedNotification as String, .resized),
        (kAXSelectedTextChangedNotification as String, .selectedTextChanged),
        (kAXRowCountChangedNotification as String, .rowCountChanged)
    ]

    static func kind(for notification: String) -> NativeAXInvalidationKind? {
        notificationNames.first(where: { $0.0 == notification })?.1
    }

    private let observer: AXObserver
    private let callbackBox: NativeAXObserverCallbackBox
    private let applicationElement: AXUIElement
    private struct Registration { let element: AXUIElement; let name: String }
    private var registered: [Registration] = []
    private var attachedRunLoop: CFRunLoop?
    private var stopped = false

    private init(observer: AXObserver, applicationElement: AXUIElement, callbackBox: NativeAXObserverCallbackBox) {
        self.observer = observer
        self.applicationElement = applicationElement
        self.callbackBox = callbackBox
    }

    static func create(processID: Int32, application: AXHandle,
                       callback: @escaping (AXHandle, String) -> Void) throws -> NativeAXObserver {
        guard processID > 0 else { throw NativeAXObserverError.invalidProcess }
        guard let element = application.platformObject, CFGetTypeID(element) == AXUIElementGetTypeID() else {
            throw NativeAXObserverError.invalidHandle
        }
        let appElement = unsafeDowncast(element, to: AXUIElement.self)
        let box = NativeAXObserverCallbackBox(callback)
        var created: AXObserver?
        let status = AXObserverCreate(processID, nativeAXObserverCallback, &created)
        guard status == .success, let observer = created else { throw NativeAXObserverError.createFailed(Int32(status.rawValue)) }
        return NativeAXObserver(observer: observer, applicationElement: appElement, callbackBox: box)
    }

    @discardableResult
    func registerSupportedNotifications() throws -> [NativeAXNotificationRegistration] {
        try registerNotifications(on: AXHandle(platformObject: applicationElement))
    }

    @discardableResult
    func registerNotifications(on handle: AXHandle) throws -> [NativeAXNotificationRegistration] {
        guard !stopped else { throw NativeAXObserverError.runLoopUnavailable }
        guard let object = handle.platformObject, CFGetTypeID(object) == AXUIElementGetTypeID() else {
            throw NativeAXObserverError.invalidHandle
        }
        let element = unsafeDowncast(object, to: AXUIElement.self)
        let loop = CFRunLoopGetCurrent()
        if attachedRunLoop == nil {
            CFRunLoopAddSource(loop, AXObserverGetRunLoopSource(observer), .defaultMode)
            attachedRunLoop = loop
        }
        return Self.notificationNames.map { name, _ in
            let result = AXObserverAddNotification(observer, element, name as CFString,
                Unmanaged.passUnretained(callbackBox).toOpaque())
            if result == .success || Int32(result.rawValue) == -25209 {
                if !registered.contains(where: { $0.name == name && $0.element === element }) {
                    registered.append(Registration(element: element, name: name))
                }
                return .registered(name)
            }
            if Int32(result.rawValue) == -25207 { return .unsupported(name) }
            return .failed(name, Int32(result.rawValue))
        }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        for entry in registered { _ = AXObserverRemoveNotification(observer, entry.element, entry.name as CFString) }
        registered.removeAll()
        if let loop = attachedRunLoop { CFRunLoopRemoveSource(loop, AXObserverGetRunLoopSource(observer), .defaultMode) }
        attachedRunLoop = nil
    }

    deinit { stop() }
}

protocol NativeAXObserverLease: AnyObject { func stop() }

/// Gives one observer lifetime a single cleanup owner; repeated teardown is harmless.
final class NativeAXObserverSession {
    let ledger: NativeAXInvalidationLedger
    private let lease: NativeAXObserverLease
    private let registry: NativeTargetRegistry?
    private var stopped = false
    init(ledger: NativeAXInvalidationLedger, lease: NativeAXObserverLease, registry: NativeTargetRegistry? = nil) {
        self.ledger = ledger; self.lease = lease; self.registry = registry
    }
    func stop() {
        guard !stopped else { return }
        stopped = true
        lease.stop()
        if let event = ledger.publish(kind: .sessionClosed, registrationEpoch: ledger.registrationEpoch), let registry {
            _ = ledger.apply(event, to: registry)
        }
    }
    deinit { stop() }
}

/// Worker-confined generation and waiter ledger. Coalescing is safe because consumers always
/// perform a fresh read after waking; the sequence is a wake-up cursor, not event history.
final class NativeAXInvalidationLedger {
    private(set) var registrationEpoch: UInt64
    private(set) var sequence: UInt64 = 0
    private var windowGenerations: [String: UInt64] = [:]
    private var subtreeGenerations: [String: UInt64] = [:]
    private var valueGenerations: [String: UInt64] = [:]
    private var waiters: [UUID: (after: UInt64, callback: (NativeAXInvalidation) -> Void)] = [:]

    init(registrationEpoch: UInt64) { self.registrationEpoch = registrationEpoch }

    func generation(forWindow token: String) -> UInt64 { windowGenerations[token, default: 0] }
    func generation(forSubtree token: String) -> UInt64 { subtreeGenerations[token, default: 0] }
    func generation(forValue token: String) -> UInt64 { valueGenerations[token, default: 0] }

    @discardableResult
    func publish(kind: NativeAXInvalidationKind, targetToken: String? = nil,
                 registrationEpoch sourceEpoch: UInt64) -> NativeAXInvalidation? {
        guard sourceEpoch == registrationEpoch else { return nil }
        sequence &+= 1
        switch kind {
        case .processExited, .workerRestarted, .sessionClosed:
            windowGenerations = windowGenerations.mapValues { $0 &+ 1 }
            subtreeGenerations = subtreeGenerations.mapValues { $0 &+ 1 }
            valueGenerations = valueGenerations.mapValues { $0 &+ 1 }
        case .elementDestroyed, .layoutChanged, .moved, .resized, .rowCountChanged, .scrolled:
            if let targetToken { subtreeGenerations[targetToken, default: 0] &+= 1 }
        case .valueChanged, .selectedTextChanged:
            if let targetToken { valueGenerations[targetToken, default: 0] &+= 1 }
        case .focusedElementChanged, .focusedWindowChanged, .windowCreated:
            break
        case .titleChanged:
            if let targetToken { windowGenerations[targetToken, default: 0] &+= 1 }
        }
        let event = NativeAXInvalidation(registrationEpoch: registrationEpoch, sequence: sequence,
                                         kind: kind, targetToken: targetToken)
        let ready = waiters.filter { $0.value.after < sequence }
        for (id, waiter) in ready { waiters.removeValue(forKey: id); waiter.callback(event) }
        return event
    }

    func wait(after cursor: UInt64, callback: @escaping (NativeAXInvalidation) -> Void) -> UUID? {
        guard cursor <= sequence else { return nil }
        if cursor < sequence {
            callback(NativeAXInvalidation(registrationEpoch: registrationEpoch, sequence: sequence,
                                          kind: .layoutChanged, targetToken: nil))
            return nil
        }
        let id = UUID(); waiters[id] = (cursor, callback); return id
    }

    func cancelWait(_ id: UUID) { waiters.removeValue(forKey: id) }

    @discardableResult
    func apply(_ event: NativeAXInvalidation, to registry: NativeTargetRegistry) -> Int {
        guard event.registrationEpoch == registrationEpoch else { return 0 }
        switch event.kind {
        case .processExited, .workerRestarted, .sessionClosed:
            return registry.invalidateAll()
        case .titleChanged:
            guard let token = event.targetToken else { return 0 }
            return registry.invalidate(windowToken: token)
        case .elementDestroyed:
            guard let token = event.targetToken else { return 0 }
            return registry.invalidate(elementToken: token, includingDescendants: true)
        case .layoutChanged, .moved, .resized, .rowCountChanged, .scrolled:
            guard let token = event.targetToken else { return 0 }
            return registry.invalidate(elementToken: token, includingDescendants: true)
        case .focusedElementChanged, .focusedWindowChanged, .windowCreated, .valueChanged, .selectedTextChanged:
            return 0
        }
    }

    func replaceRegistration(epoch: UInt64) {
        guard epoch > registrationEpoch else { return }
        registrationEpoch = epoch
        windowGenerations = windowGenerations.mapValues { $0 &+ 1 }
        subtreeGenerations = subtreeGenerations.mapValues { $0 &+ 1 }
        valueGenerations = valueGenerations.mapValues { $0 &+ 1 }
        _ = publish(kind: .workerRestarted, registrationEpoch: epoch)
    }
}

/// Bridges AXObserver hints to ref invalidation on the same serial worker. Failure to map or
/// compare a notification handle is surfaced to the caller, which must use bounded fresh reads.
final class NativeAXInvalidationCoordinator {
    let ledger: NativeAXInvalidationLedger
    private let registry: NativeTargetRegistry
    private let backend: AXBackend
    private let context: () throws -> AXCallContext
    private let onMappingFailure: (Error) -> Void

    init(ledger: NativeAXInvalidationLedger, registry: NativeTargetRegistry, backend: AXBackend,
         context: @escaping () throws -> AXCallContext, onMappingFailure: @escaping (Error) -> Void = { _ in }) {
        self.ledger = ledger; self.registry = registry; self.backend = backend
        self.context = context; self.onMappingFailure = onMappingFailure
    }

    func receive(element: AXHandle, notification: String) {
        guard let kind = NativeAXObserver.kind(for: notification) else { return }
        do {
            let tokens = try registry.tokens(matching: element, backend: backend, context: context())
            if tokens.isEmpty {
                _ = ledger.publish(kind: kind, registrationEpoch: ledger.registrationEpoch)
                return
            }
            for token in tokens {
                let target = kind == .titleChanged ? registry.windowToken(for: token) : token
                guard let event = ledger.publish(kind: kind, targetToken: target, registrationEpoch: ledger.registrationEpoch) else { continue }
                _ = ledger.apply(event, to: registry)
            }
        } catch { onMappingFailure(error) }
    }

    func processExited() {
        if let event = ledger.publish(kind: .processExited, registrationEpoch: ledger.registrationEpoch) {
            _ = ledger.apply(event, to: registry)
        }
    }

    func workerRestarted(epoch: UInt64) {
        guard epoch > ledger.registrationEpoch else { return }
        ledger.replaceRegistration(epoch: epoch)
        _ = registry.invalidateAll()
    }

    /// Waits only on the worker run loop. Supported notifications are wake hints followed by a
    /// fresh read; when registration is unsupported, bounded polling performs those reads itself.
    func waitForFreshChange(after cursor: UInt64, until deadline: UInt64, interval: UInt64,
                            notificationSupported: Bool, clock: NativeMonotonicClock,
                            isCancelled: () -> Bool, readChanged: () throws -> Bool,
                            pumpRunLoop: (TimeInterval) -> Void = { seconds in
                                _ = CFRunLoopRunInMode(CFRunLoopMode.defaultMode, min(0.01, seconds), true)
                            }) rethrows -> NativeAXPollResult {
        guard notificationSupported else {
            return try NativeAXFreshReadPoller.wait(until: deadline, interval: interval, clock: clock,
                isCancelled: isCancelled, readChanged: readChanged,
                sleep: { nanoseconds in pumpRunLoop(Double(nanoseconds) / 1_000_000_000) })
        }
        // Notifications may be dropped or coalesced even after successful registration.
        // Pumping wakes promptly on events; every bounded interval still performs a fresh read.
        return try NativeAXFreshReadPoller.wait(until: deadline, interval: interval, clock: clock,
            isCancelled: isCancelled, readChanged: readChanged,
            sleep: { nanoseconds in pumpRunLoop(Double(nanoseconds) / 1_000_000_000) })
    }
}

/// A delayed termination notification for a reused PID or an old observation is advisory only.
/// If the OS cannot supply start identity, registry fresh-process polling remains authoritative.
enum NativeAXTerminationScope {
    static func matches(expectedPID: Int32, expectedStart: String, registeredGeneration: Int,
                        currentGeneration: Int?, notificationPID: Int32, notificationStart: String?) -> Bool {
        expectedPID == notificationPID && !expectedStart.isEmpty && notificationStart == expectedStart
            && currentGeneration == registeredGeneration
    }
}
