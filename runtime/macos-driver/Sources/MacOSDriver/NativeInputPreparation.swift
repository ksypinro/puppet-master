import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

protocol NativeInputLeaseAuthority {
    var leaseEpoch: String { get }
    var canDispatch: Bool { get }
}
extension MutationLease: NativeInputLeaseAuthority {}

/// Constructed only after the private worker command's epoch/deadline checks. The supervisor
/// retains the actual canonical lease; the worker must not acquire a nested desktop lock.
private struct NativeInputPermitLease: NativeInputLeaseAuthority {
    let leaseEpoch: String
    let canDispatch = true
}

struct NativePreparedInput: Codable, Sendable {
    let sequence: NativeEventSequence
    let validationToken: String
}
struct NativeInputGuardRequest: Codable, Sendable {
    let validationToken: String
    let ordinal: Int
}
struct NativeInputGuardResponse: Codable, Sendable { let allowed: Bool }
struct NativeInputGuardState {
    let command: NativeAXActionCommand
    let prepared: NativePreparedInput
    let window: NativeTargetRef
    let targetFrame: NativeRect
    let windowFrame: NativeRect
    let displayFrames: [NativeRect]
    let destinationFrame: NativeRect?
    var nextOrdinal: Int
    var keyboardLayoutID: String? = nil
}

extension NativeAXReadOnlyService {
    func prepareInput(_ command: NativeAXActionCommand, cancellation: NativeCancellationToken) throws -> NativePreparedInput {
        try requireDesktopSession()
        inputGuardState = nil
        let started = DispatchTime.now().uptimeNanoseconds
        guard let backend, let registry, let authority,
              command.permit.workerEpoch == epoch,
              command.permit.deadlineNanoseconds > started,
              !command.permit.leaseEpoch.isEmpty,
              (command.action.delivery.delivery == .foregroundInput || (command.action.kind == .paste && command.action.delivery.delivery == .clipboard)),
              command.action.delivery.allowForeground else { throw NativeEmissionFailure.stalePermit }
        try HostPolicy.requirePermitted(bundleID: authority.process.bundleID)
        let context = try Self.context(timeoutNanoseconds: min(500_000_000,
            command.permit.deadlineNanoseconds - started), cancellation: cancellation)
        let action = command.action
        let target = try registry.retainedHandle(for: action.ref, authority: authority, backend: backend, context: context)
        let windowRef = try registry.reference(for: action.ref.windowToken, authority: authority)
        let window = try registry.retainedHandle(for: windowRef, authority: authority, backend: backend, context: context)
        try requireInputWindow(window, authority: authority, backend: backend, context: context)
        guard backend.enabledForInput(target, context: context) else {
            throw NativeEmissionFailure.emitterUnavailable
        }
        let targetFrame = try inputFrame(target, backend: backend, context: context)
        let windowFrame = try inputFrame(window, backend: backend, context: context)
        let displays = try inputDisplays()
        let now = DispatchTime.now().uptimeNanoseconds
        let lease = NativeInputPermitLease(leaseEpoch: command.permit.leaseEpoch)
        let sequence: NativeEventSequence
        var destinationFrame: NativeRect?
        var keyboardLayout: String?
        switch action.kind {
        case .move, .click:
            guard let geometry = action.geometry else { throw NativeEmissionFailure.invalidSequence }
            let point = try inputPoint(geometry, ref: action.ref, window: windowRef,
                targetFrame: targetFrame, windowFrame: windowFrame, displays: displays,
                backend: backend, registry: registry, authority: authority, context: context)
            sequence = try NativePointerActionPlanner.sequence(action: action,
                preparation: NativePointerPreparation(target: action.ref, window: windowRef,
                    processID: authority.process.pid, processGeneration: authority.processGeneration,
                    geometryGeneration: generation, point: point, preparedAtMonotonicNS: now,
                    foregroundConfirmed: true, enabled: true), permit: command.permit, lease: lease, nowNanoseconds: now)
        case .key, .hotkey:
            try requireInputFocus(target, authority: authority, backend: backend, context: context)
            sequence = try NativeKeyActionPlanner.sequence(action: action,
                preparation: NativeKeyboardPreparation(target: action.ref, window: windowRef,
                    processGeneration: authority.processGeneration, focusedReceiver: action.ref,
                    frontmost: true, preparedAtMonotonicNS: now, keyboardLayoutID: nil),
                permit: command.permit, lease: lease, nowNanoseconds: now)
        case .paste:
            try requireInputFocus(target, authority: authority, backend: backend, context: context)
            guard let layout = inputSourceIDProvider(), ["com.apple.keylayout.US", "com.apple.keylayout.ABC"].contains(layout),
                  action.text?.clipboardPreservation == "supported_best_effort",
                  let expected = action.text?.expectedCurrent, let start = action.rangeStart, let length = action.rangeLength,
                  start >= 0, length >= 0, start <= expected.utf16.count, length <= expected.utf16.count - start,
                  NativeTextEntryPlanner.validUTF16Boundary(start, in: expected), NativeTextEntryPlanner.validUTF16Boundary(start + length, in: expected),
                  Range(NSRange(location: start, length: length), in: expected) != nil,
                  case .value(.string(let actual)) = backend.copyAttribute(kAXValueAttribute as String, from: target, context: context),
                  actual.utf16.elementsEqual(expected.utf16),
                  case .value(.range(let actualStart, let actualLength)) = backend.copyAttribute(kAXSelectedTextRangeAttribute as String, from: target, context: context),
                  start == actualStart, length == actualLength else { throw NativeEmissionFailure.stalePermit }
            keyboardLayout = layout
            var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(action)) as! [String: Any]
            object["kind"] = "hotkey"; object["key"] = "physical:9"; object["modifiers"] = ["command"]
            object["delivery"] = ["delivery": "foreground_input", "allow_foreground": true]
            let pasteCommand = try JSONDecoder().decode(NativeActionPayload.self, from: JSONSerialization.data(withJSONObject: object))
            sequence = try NativeKeyActionPlanner.sequence(action: pasteCommand,
                preparation: NativeKeyboardPreparation(target: action.ref, window: windowRef, processGeneration: authority.processGeneration,
                    focusedReceiver: action.ref, frontmost: true, preparedAtMonotonicNS: now, keyboardLayoutID: layout),
                permit: command.permit, lease: lease, nowNanoseconds: now)
        case .scroll:
            guard case .value(.string(let role)) = backend.copyAttribute(kAXRoleAttribute as String, from: target, context: context),
                  ["AXScrollArea", "AXTable", "AXOutline", "AXList"].contains(role),
                  let clipped = try inputVisibleFrame(target, window: window, backend: backend, context: context).inset(1),
                  let point = clipped.center else {
                throw NativeEmissionFailure.invalidSequence
            }
            try requireInputHit(point, ref: action.ref, window: windowRef, backend: backend,
                registry: registry, authority: authority, context: context)
            sequence = try NativeScrollPlanner.plan(action: action,
                preparation: NativeScrollPreparation(container: action.ref, window: windowRef,
                    processGeneration: authority.processGeneration, geometryGeneration: generation,
                    viewportPoint: point, beforeViewportSignature: "\(targetFrame)", frontmost: true,
                    enabled: true, hitValidated: true, supportedMechanisms: ["foreground_pixel_wheel"]),
                permit: command.permit, lease: lease, nowNanoseconds: now).sequence
        case .drag:
            guard let source = action.source, let destination = action.destination,
                  source.ref == action.ref, let destinationRef = destination.ref,
                  destinationRef.windowToken == windowRef.elementToken else { throw NativeEmissionFailure.invalidSequence }
            let destinationHandle = try registry.retainedHandle(for: destinationRef, authority: authority,
                backend: backend, context: context)
            guard case .value(.boolean(true)) = backend.copyAttribute(kAXEnabledAttribute as String, from: destinationHandle, context: context) else {
                throw NativeEmissionFailure.invalidSequence
            }
            let endFrame = try inputFrame(destinationHandle, backend: backend, context: context)
            destinationFrame = endFrame
            let start = try inputPoint(source.geometry, ref: action.ref, window: windowRef,
                targetFrame: targetFrame, windowFrame: windowFrame, displays: displays,
                backend: backend, registry: registry, authority: authority, context: context)
            let end = try inputPoint(destination.geometry, ref: destinationRef, window: windowRef,
                targetFrame: endFrame, windowFrame: windowFrame, displays: displays,
                backend: backend, registry: registry, authority: authority, context: context)
            sequence = try NativeDragPlanner.plan(action: action,
                preparation: NativeDragPreparation(source: action.ref, destination: destinationRef,
                    sourcePoint: start, destinationPoint: end, processGeneration: authority.processGeneration,
                    geometryGeneration: generation, preparedAtMonotonicNS: now, frontmost: true,
                    sourceEnabled: true, sourceHitValidated: true, destinationHitValidated: true),
                permit: command.permit, lease: lease, nowNanoseconds: now).sequence
        default: throw NativeEmissionFailure.invalidSequence
        }
        let prepared = NativePreparedInput(sequence: sequence, validationToken: UUID().uuidString.lowercased())
        inputGuardState = NativeInputGuardState(command: command, prepared: prepared, window: windowRef,
            targetFrame: targetFrame, windowFrame: windowFrame, displayFrames: displays,
            destinationFrame: destinationFrame, nextOrdinal: 0, keyboardLayoutID: keyboardLayout)
        return prepared
    }

    func validateInputUnit(_ request: NativeInputGuardRequest, cancellation: NativeCancellationToken) -> Bool {
        do {
            try requireDesktopSession()
            guard var state = inputGuardState, state.prepared.validationToken == request.validationToken,
                  state.nextOrdinal == request.ordinal, state.prepared.sequence.units.indices.contains(request.ordinal),
                  let backend, let registry, let authority else { return false }
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < state.command.permit.deadlineNanoseconds else { return false }
            let context = try Self.context(timeoutNanoseconds: min(100_000_000,
                state.command.permit.deadlineNanoseconds - now), cancellation: cancellation)
            let action = state.command.action
            let unit = state.prepared.sequence.units[request.ordinal]
            if [.key, .hotkey, .paste].contains(action.kind), request.ordinal > 0,
               unit.kind == .keyUp, state.prepared.sequence.units[request.ordinal...].allSatisfy({ $0.kind == .keyUp }) {
                // The main key-down has already been authorized and emitted. The remaining
                // fixed-plan units only release the owned V/Command downs. AX
                // layout/focus can change as a consequence of the paste itself;
                // do not make these releases depend on another AX round trip.
                // The watchdog still owns the permit, ledger and release checks.
                _ = try context.checkpoint()
                state.nextOrdinal += 1
                inputGuardState = state
                return true
            }
            let target = try registry.retainedHandle(for: action.ref, authority: authority, backend: backend, context: context)
            let window = try registry.retainedHandle(for: state.window, authority: authority, backend: backend, context: context)
            try requireInputWindow(window, authority: authority, backend: backend, context: context)
            guard try inputFrame(window, backend: backend, context: context) == state.windowFrame,
                  try inputFrame(target, backend: backend, context: context) == state.targetFrame,
                  try inputDisplays() == state.displayFrames,
                  backend.enabledForInput(target, context: context) else { return false }
            if action.kind == .key || action.kind == .hotkey || action.kind == .paste {
                try requireInputFocus(target, authority: authority, backend: backend, context: context)
                if action.kind == .paste {
                    guard inputSourceIDProvider() == state.keyboardLayoutID else { return false }
                    if request.ordinal <= 1 {
                        guard let expected = action.text?.expectedCurrent,
                              case .value(.string(let actual)) = backend.copyAttribute(kAXValueAttribute as String, from: target, context: context),
                              actual.utf16.elementsEqual(expected.utf16),
                              case .value(.range(let start, let length)) = backend.copyAttribute(kAXSelectedTextRangeAttribute as String, from: target, context: context),
                              start == action.rangeStart, length == action.rangeLength else { return false }
                    }
                }
            } else if let point = unit.point {
                guard state.windowFrame.contains(point), state.displayFrames.contains(where: { $0.contains(point) }) else { return false }
                if action.kind != .drag {
                    guard try inputVisibleFrame(target, window: window, backend: backend, context: context).contains(point) else { return false }
                }
                if action.kind == .drag {
                    guard let destination = action.destination?.ref, let expected = state.destinationFrame else { return false }
                    let handle = try registry.retainedHandle(for: destination, authority: authority, backend: backend, context: context)
                    guard try inputFrame(handle, backend: backend, context: context) == expected,
                          case .value(.boolean(true)) = backend.copyAttribute(kAXEnabledAttribute as String, from: handle, context: context) else { return false }
                    // During a drag the dragged overlay may own the hit. Check original source
                    // only before down; retain exact source/destination geometry throughout.
                    if unit.kind == .pointerDown || request.ordinal == 0 {
                        try requireInputHit(point, ref: action.ref, window: state.window, backend: backend,
                            registry: registry, authority: authority, context: context)
                    } else if unit.kind == .pointerUp {
                        // A drop must still hit the destination or the retained dragged source.
                        // An unrelated overlay cannot authorize the final release as a drop.
                        let destinationHit = NativeAXHitTestProvider(backend: backend, registry: registry,
                            authority: authority, target: destination, window: state.window)
                        if try destinationHit.hitIdentity(at: point, context: context) == nil {
                            try requireInputHit(point, ref: action.ref, window: state.window, backend: backend,
                                registry: registry, authority: authority, context: context)
                        }
                    }
                } else {
                    try requireInputHit(point, ref: action.ref, window: state.window, backend: backend,
                        registry: registry, authority: authority, context: context)
                }
            }
            _ = try context.checkpoint()
            state.nextOrdinal += 1
            inputGuardState = state
            return true
        } catch { return false }
    }

    private func requireInputWindow(_ window: AXHandle, authority: NativeTargetRegistryAuthority,
                                    backend: AXBackend, context: AXCallContext) throws {
        guard frontmostProcessID() == authority.process.pid else {
            throw NativeEmissionFailure.stalePermit
        }
        guard let app = applicationHandle else { throw NativeEmissionFailure.stalePermit }
        guard case .value(.element(let focused)) = backend.copyAttribute(kAXFocusedWindowAttribute as String, from: app, context: context),
              case .value(true) = backend.isEqual(focused, window, context: context) else { throw NativeEmissionFailure.stalePermit }
    }

    private func requireInputFocus(_ target: AXHandle, authority: NativeTargetRegistryAuthority,
                                   backend: SystemAXBackend, context: AXCallContext) throws {
        guard let app = applicationHandle else { throw NativeEmissionFailure.stalePermit }
        guard case .value(.element(let focused)) = backend.copyAttribute(kAXFocusedUIElementAttribute as String, from: app, context: context),
              case .value(true) = backend.isEqual(target, focused, context: context),
              case .value(.boolean(true)) = backend.copyAttribute(kAXFocusedAttribute as String, from: target, context: context) else { throw NativeEmissionFailure.stalePermit }
        guard case .value(.string(let role)) = backend.copyAttribute(kAXRoleAttribute as String, from: target, context: context) else { throw NativeEmissionFailure.stalePermit }
        if role == (kAXTextFieldRole as String) || role == (kAXTextAreaRole as String) {
            guard backend.textIsNonsecure(target, context: context) else { throw NativeEmissionFailure.stalePermit }
        }
    }

    private func inputFrame(_ target: AXHandle, backend: AXBackend, context: AXCallContext) throws -> NativeRect {
        guard case .value(.point(let x, let y)) = backend.copyAttribute(kAXPositionAttribute as String, from: target, context: context),
              case .value(.size(let width, let height)) = backend.copyAttribute(kAXSizeAttribute as String, from: target, context: context),
              let frame = NativeRect(x: x, y: y, width: width, height: height) else { throw NativeGeometryError.geometryUnavailable }
        return frame
    }

    private func inputVisibleFrame(_ target: AXHandle, window: AXHandle, backend: AXBackend, context: AXCallContext) throws -> NativeRect {
        var clipped = try inputFrame(target, backend: backend, context: context)
        var current = target
        for _ in 0..<24 {
            _ = try context.checkpoint()
            if case .value(true) = backend.isEqual(current, window, context: context) { return clipped }
            guard case .value(.element(let parent)) = backend.copyAttribute(kAXParentAttribute as String, from: current, context: context),
                  let intersection = clipped.intersection(try inputFrame(parent, backend: backend, context: context)) else { throw NativeGeometryError.targetOutsideVisibleWindow }
            clipped = intersection; current = parent
        }
        throw NativeGeometryError.geometryUnavailable
    }

    private func inputDisplays() throws -> [NativeRect] {
        if let inputDisplayFramesProvider { return try inputDisplayFramesProvider() }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &count) == .success, count > 0, count < 16 else { throw NativeGeometryError.geometryUnavailable }
        return try ids.prefix(Int(count)).sorted().map {
            let bounds = CGDisplayBounds($0)
            guard let rect = NativeRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height) else {
                throw NativeGeometryError.geometryUnavailable
            }
            return rect
        }
    }

    private func inputPoint(_ geometry: NativeGeometry, ref: NativeTargetRef, window: NativeTargetRef,
                            targetFrame: NativeRect, windowFrame: NativeRect, displays: [NativeRect],
                            backend: SystemAXBackend, registry: NativeTargetRegistry,
                            authority: NativeTargetRegistryAuthority, context: AXCallContext) throws -> NativeDesktopPoint {
        guard geometry.coordinateSpace == .desktopPointsTopLeft || geometry.coordinateSpace == .accessibilityScreenPoints,
              geometry.geometryGeneration == generation,
              let point = NativeDesktopPoint(x: geometry.x, y: geometry.y),
              let target = try? registry.retainedHandle(for: ref, authority: authority, backend: backend, context: context),
              let windowHandle = try? registry.retainedHandle(for: window, authority: authority, backend: backend, context: context),
              let interior = try? inputVisibleFrame(target, window: windowHandle, backend: backend, context: context).inset(1),
              interior.contains(point),
              displays.contains(where: { $0.contains(point) }) else { throw NativeGeometryError.staleGeneration }
        try requireInputHit(point, ref: ref, window: window, backend: backend, registry: registry, authority: authority, context: context)
        return point
    }

    private func requireInputHit(_ point: NativeDesktopPoint, ref: NativeTargetRef, window: NativeTargetRef,
                                 backend: SystemAXBackend, registry: NativeTargetRegistry,
                                 authority: NativeTargetRegistryAuthority, context: AXCallContext) throws {
        let provider = NativeAXHitTestProvider(backend: backend, registry: registry, authority: authority, target: ref, window: window)
        guard let hit = try provider.hitIdentity(at: point, context: context), hit.elementReference == ref,
              hit.windowReference == window else { throw NativeGeometryError.hitMismatch }
    }
}
