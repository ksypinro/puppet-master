import AppKit
import ApplicationServices
import Foundation

extension NativeAXReadOnlyService {
    /// Semantic actions stay on the owning worker's AX run loop. The private receiver consumes
    /// one-use supervisor permits before entry; each action performs fresh guarded preflight.
    func performSemanticAction(_ command: NativeAXActionCommand,
                               cancellation: NativeCancellationToken,
                               beforeNativeCall: () throws -> Void = {}) -> NativeAXActionReport {
        do { try requireDesktopSession() } catch {
            return actionFailure(.notDispatched, .refused, .staleReference, "Permission/session gap invalidated this action; fresh observation required.")
        }
        guard let backend, let registry, let authority,
              command.permit.workerEpoch == epoch,
              command.permit.leaseEpoch.utf8.count <= 128,
              command.permit.requestFingerprint.utf8.count == 64,
              command.permit.deadlineNanoseconds > DispatchTime.now().uptimeNanoseconds else {
            return actionFailure(.notDispatched, .refused, .staleReference, "The worker, lease or action deadline is stale.")
        }
        guard command.action.delivery.delivery == .semanticAX else {
            return actionFailure(.notDispatched, .refused, .policyDenied, "This worker slice accepts semantic AX delivery only.")
        }
        do { try HostPolicy.requirePermitted(bundleID: authority.process.bundleID) }
        catch { return actionFailure(.notDispatched, .refused, .policyDenied, "The target process is not permitted by host policy.") }
        let remaining = command.permit.deadlineNanoseconds - DispatchTime.now().uptimeNanoseconds
        let context: AXCallContext
        do { context = try Self.context(timeoutNanoseconds: remaining, cancellation: cancellation) }
        catch { return actionFailure(.notDispatched, .timedOut, .unavailable, "The action deadline expired before AX preflight.") }
        let target: AXHandle
        do { target = try registry.retainedHandle(for: command.action.ref, authority: authority, backend: backend, context: context) }
        catch { return actionFailure(.notDispatched, .refused, .staleReference, "The action target is stale or belongs to a different worker/process generation.") }
        let window: AXHandle
        do {
            window = try registry.retainedHandle(for: command.action.ref.windowToken, authority: authority,
                backend: backend, snapshotGeneration: command.action.ref.snapshotGeneration,
                subtreeGeneration: command.action.ref.subtreeGeneration, context: context)
        } catch {
            return actionFailure(.notDispatched, .refused, .staleReference, "The action's owning window reference is stale.")
        }

        // Re-read identity and action-critical state after capability discovery, immediately
        // before the sole mutating call. An observed value is never a reservation on app state.
        func fresh(_ attribute: String? = nil, _ expected: AXAttributeValue? = nil) -> Bool {
            do {
                try requireDesktopSession()
                _ = try context.checkpoint()
                _ = try registry.retainedHandle(for: command.action.ref, authority: authority, backend: backend, context: context)
                guard isEnabled(target, backend: backend, context: context) == true else { return false }
                if [.replace, .selectRange].contains(command.action.kind) {
                    guard case .value(.string(let role)) = backend.copyAttribute(kAXRoleAttribute as String, from: target, context: context),
                          role == (kAXTextFieldRole as String) || role == (kAXTextAreaRole as String),
                          backend.textIsNonsecure(target, context: context) else { return false }
                }
                if command.action.kind == .setNumeric {
                    guard let desired = command.action.numberValue,
                          case .value(.string(let role)) = backend.copyAttribute(kAXRoleAttribute as String, from: target, context: context),
                          role == (kAXSliderRole as String) || role == (kAXIncrementorRole as String),
                          let minimum = numericValue(backend.copyAttribute(kAXMinValueAttribute as String, from: target, context: context)),
                          let maximum = numericValue(backend.copyAttribute(kAXMaxValueAttribute as String, from: target, context: context)),
                          minimum <= maximum, desired >= minimum, desired <= maximum else { return false }
                }
                if let attribute, let expected {
                    guard case .value(let actual) = backend.copyAttribute(attribute, from: target, context: context), actual == expected else { return false }
                }
                _ = try context.checkpoint()
                return true
            } catch { return false }
        }
        func selectedWindow() -> Bool {
            guard frontmostProcessID() == authority.process.pid, let applicationHandle,
                  case .value(.element(let focusedWindow)) = backend.copyAttribute(kAXFocusedWindowAttribute as String, from: applicationHandle, context: context),
                  case .value(true) = backend.isEqual(focusedWindow, window, context: context) else { return false }
            return true
        }
        func focusedReceiver() -> Bool {
            guard selectedWindow(), let applicationHandle,
                  case .value(.element(let receiver)) = backend.copyAttribute(kAXFocusedUIElementAttribute as String, from: applicationHandle, context: context),
                  case .value(true) = backend.isEqual(receiver, target, context: context) else { return false }
            return true
        }

        var skippedNativeCall: NativeOutcome?
        func nativeCall(_ operation: () -> AXRead<Void>) -> AXRead<Void> {
            do {
                try NativeFaultHooks.pause("before_call", actionID: command.permit.actionID)
                try beforeNativeCall()
                try requireDesktopSession()
                // Cancellation/deadline can change while waiting at the call boundary.
                // No native invocation has occurred on this path; retain that fact.
                _ = try context.checkpoint()
            } catch {
                if cancellation.isCancelled { skippedNativeCall = .cancelled }
                else if case NativeDeadlineError.expired = error { skippedNativeCall = .timedOut }
                else { skippedNativeCall = .refused }
                return .failure(.init(kind: .cancelled, context: .actionInvoke))
            }
            let result = operation()
            do { try NativeFaultHooks.pause("after_call", actionID: command.permit.actionID) }
            catch { return .failure(.init(kind: .nativeFailure, context: .actionInvoke)) }
            return result
        }

        // A transient AX messaging timeout during verification does not authorize
        // another setter. Read only, retain the original deadline, and revalidate
        // the issued target before each of at most two additional reads.
        func textReadback() -> AXRead<AXAttributeValue> {
            var result = backend.copyAttribute(kAXValueAttribute as String, from: target, context: context)
            for _ in 0..<2 {
                guard case .failure(let failure) = result,
                      failure.kind == .timeout,
                      failure.nativeCode == Int32(AXError.cannotComplete.rawValue) else { return result }
                do {
                    _ = try context.checkpoint()
                    _ = try registry.retainedHandle(for: command.action.ref, authority: authority, backend: backend, context: context)
                } catch {
                    // Preserve the last real read failure; never reacquire a
                    // same-label replacement or extend expired action authority.
                    return result
                }
                result = backend.copyAttribute(kAXValueAttribute as String, from: target, context: context)
            }
            return result
        }

        let report: NativeAXActionReport = {
        switch command.action.kind {
        case .press:
            guard isEnabled(target, backend: backend, context: context) == true else {
                return actionFailure(.notDispatched, .refused, .policyDenied, "The target is disabled or its enabled state is unknown.")
            }
            guard advertisesPress(target, backend: backend, context: context) else {
                return actionFailure(.notDispatched, .refused, .unavailable, "The target does not advertise AXPress.")
            }
            guard !cancellation.isCancelled else {
                return actionFailure(.notDispatched, .cancelled, nil, "Cancellation arrived before AXPress.")
            }
            guard fresh(), advertisesPress(target, backend: backend, context: context) else {
                return actionFailure(.notDispatched, .refused, .staleReference, "Action authority changed before AXPress.")
            }
            switch nativeCall({ backend.performAction(kAXPressAction as String, on: target, context: context) }) {
            case .value:
                return NativeAXActionReport(dispatch: .dispatched, outcome: .completed, verification: .unverified,
                    cleanup: .notRequired, emittedUnits: 1, message: "AXPress returned; application state was not independently verified.")
            case .absent:
                return actionFailure(.unknown, .unknown, .unknown, "AXPress returned no authoritative result after invocation was attempted.")
            case .failure(let failure):
                return actionFailure(.unknown, .unknown, .unknown, "AXPress failed after invocation was attempted; dispatch remains uncertain.", nativeErrorCode: failure.nativeCode)
            }
        case .menu, .modal:
            // Public composite steps remain exact-ref actions. A path is never resolved
            // by a title guess, and an uncertain callback never permits another press.
            let operation: String
            guard command.action.delivery.allowForeground, selectedWindow(), fresh(),
                  case .value(.string(let role)) = backend.copyAttribute(kAXRoleAttribute as String, from: target, context: context) else {
                return actionFailure(.notDispatched, .refused, .staleReference, "Composite action requires the exact selected window and enabled target.")
            }
            if command.action.kind == .menu {
                guard role == "AXMenuItem" || role == "AXMenuBarItem" else {
                    return actionFailure(.notDispatched, .refused, .policyDenied, "Menu steps require an issued menu item reference.")
                }
                operation = kAXPressAction as String
            } else {
                guard role == "AXSheet" || role == "AXDialog" || role == "AXWindow",
                      command.action.modalAction != nil else {
                    return actionFailure(.notDispatched, .refused, .policyDenied, "Modal action requires an exact sheet or dialog reference.")
                }
                // A plain window is not proof of a modal; AXModal must be affirmative.
                guard role == "AXSheet" || {
                    if case .value(.boolean(true)) = backend.copyAttribute("AXModal", from: target, context: context) { return true }
                    return false
                }() else { return actionFailure(.notDispatched, .refused, .policyDenied, "Target is not affirmatively modal.") }
                operation = command.action.modalAction == .accept ? "AXConfirm" : "AXCancel"
            }
            guard advertisesAction(operation, target: target, backend: backend, context: context),
                  selectedWindow(), fresh(), !cancellation.isCancelled else {
                return actionFailure(.notDispatched, .refused, .unavailable, "The exact composite action is unavailable or authority changed.")
            }
            switch nativeCall({ backend.performAction(operation, on: target, context: context) }) {
            case .value:
                return NativeAXActionReport(dispatch: .dispatched, outcome: .completed, verification: .unverified,
                    cleanup: .notRequired, emittedUnits: 1,
                    message: "One AX composite invocation returned; only native call completion is established. Re-observe the menu or modal before continuing; application callback completion is unverified.")
            default:
                return actionFailure(.unknown, .unknown, .unknown, "Composite step was attempted once; reconcile public state before continuing.")
            }
        case .ensureBoolean:
            guard case .value(.string(let role)) = backend.copyAttribute(kAXRoleAttribute as String, from: target, context: context),
                  role == (kAXCheckBoxRole as String),
                  case .value(.boolean(let current)) = backend.copyAttribute(kAXValueAttribute as String, from: target, context: context),
                  let expected = command.action.expectedBoolean, let desired = command.action.booleanValue else {
                return actionFailure(.notDispatched, .refused, .unavailable, "Boolean ensure is restricted to a readable checkbox with typed current and desired values.")
            }
            if current == desired {
                return NativeAXActionReport(dispatch: .notDispatched, outcome: .alreadySatisfied,
                    verification: .verified, cleanup: .notRequired, emittedUnits: 0)
            }
            guard current == expected else {
                return actionFailure(.notDispatched, .refused, .staleReference, "The checkbox value changed from expected_current before permit use.")
            }
            guard isEnabled(target, backend: backend, context: context) == true,
                  advertisesPress(target, backend: backend, context: context) else {
                return actionFailure(.notDispatched, .refused, .unavailable, "The checkbox is disabled or does not advertise AXPress.")
            }
            guard !cancellation.isCancelled else { return actionFailure(.notDispatched, .cancelled, nil, "Cancellation arrived before the checkbox action.") }
            guard fresh(kAXValueAttribute as String, .boolean(current)) else {
                return actionFailure(.notDispatched, .refused, .staleReference, "Checkbox state changed before AXPress.")
            }
            switch nativeCall({ backend.performAction(kAXPressAction as String, on: target, context: context) }) {
            case .value:
                guard case .value(.boolean(let observed)) = backend.copyAttribute(kAXValueAttribute as String, from: target, context: context) else {
                    return NativeAXActionReport(dispatch: .dispatched, outcome: .unknown, verification: .unknown,
                        cleanup: .notRequired, emittedUnits: 1, message: "The checkbox action returned but its typed value could not be read back.")
                }
                return NativeAXActionReport(dispatch: .dispatched, outcome: observed == desired ? .completed : .unknown,
                    verification: observed == desired ? .verified : .failed, cleanup: .notRequired, emittedUnits: 1,
                    message: observed == desired ? nil : "The checkbox value did not reach the requested state; no second press was attempted.")
            case .failure(let failure):
                return actionFailure(.unknown, .unknown, .unknown, "Checkbox AXPress was attempted; its effect is uncertain and will not be retried.", nativeErrorCode: failure.nativeCode)
            case .absent:
                return actionFailure(.unknown, .unknown, .unknown, "Checkbox AXPress was attempted; its effect is uncertain and will not be retried.")
            }
        case .setNumeric:
            guard let desired = command.action.numberValue, desired.isFinite,
                  let expected = command.action.expectedNumber, expected.isFinite,
                  case .value(let current) = backend.copyAttribute(kAXValueAttribute as String, from: target, context: context) else {
                return actionFailure(.notDispatched, .refused, .unavailable, "Numeric set requires finite typed values and a readable numeric AX value.")
            }
            let currentNumber: Double
            let writeValue: AXAttributeValue
            switch current {
            case .integer(let integer):
                currentNumber = Double(integer)
                guard let desiredInteger = Int64(exactly: desired) else {
                    return actionFailure(.notDispatched, .refused, .invalidRequest, "The desired value does not fit the target's integer AX value type.")
                }
                writeValue = .integer(desiredInteger)
            case .number(let number) where number.isFinite: currentNumber = number; writeValue = .number(desired)
            default: return actionFailure(.notDispatched, .refused, .invalidRequest, "The target AX value is not a supported finite numeric type.")
            }
            guard isEnabled(target, backend: backend, context: context) == true,
                  case .value(.string(let role)) = backend.copyAttribute(kAXRoleAttribute as String, from: target, context: context),
                  role == (kAXSliderRole as String) || role == (kAXIncrementorRole as String),
                  let minimum = numericValue(backend.copyAttribute(kAXMinValueAttribute as String, from: target, context: context)),
                  let maximum = numericValue(backend.copyAttribute(kAXMaxValueAttribute as String, from: target, context: context)),
                  minimum <= maximum, desired >= minimum, desired <= maximum else {
                return actionFailure(.notDispatched, .refused, .invalidRequest,
                    "Numeric set requires an enabled supported control with an authoritative finite range containing the desired value.")
            }
            if currentNumber == desired {
                return NativeAXActionReport(dispatch: .notDispatched, outcome: .alreadySatisfied,
                    verification: .verified, cleanup: .notRequired, emittedUnits: 0)
            }
            guard currentNumber == expected else {
                return actionFailure(.notDispatched, .refused, .staleReference, "The numeric value changed from expected_current before permit use.")
            }
            guard case .value(true) = backend.isAttributeSettable(kAXValueAttribute as String, on: target, context: context) else {
                return actionFailure(.notDispatched, .refused, .policyDenied, "The target value attribute is not affirmatively writable.")
            }
            guard !cancellation.isCancelled else { return actionFailure(.notDispatched, .cancelled, nil, "Cancellation arrived before the numeric setter.") }
            guard fresh(kAXValueAttribute as String, current) else {
                return actionFailure(.notDispatched, .refused, .staleReference, "Action authority or precondition changed before the native call.")
            }
            switch nativeCall({ backend.setAttribute(kAXValueAttribute as String, value: writeValue, on: target, context: context) }) {
            case .value:
                guard let observed = numericValue(backend.copyAttribute(kAXValueAttribute as String, from: target, context: context)) else {
                    return NativeAXActionReport(dispatch: .dispatched, outcome: .unknown, verification: .unknown,
                        cleanup: .notRequired, emittedUnits: 1, message: "The numeric setter returned but typed read-back is unavailable.")
                }
                return NativeAXActionReport(dispatch: .dispatched, outcome: observed == desired ? .completed : .unknown,
                    verification: observed == desired ? .verified : .failed, cleanup: .notRequired, emittedUnits: 1,
                    message: observed == desired ? nil : "The numeric value did not match after one setter call.")
            case .failure(let failure):
                return actionFailure(.unknown, .unknown, .unknown, "The numeric setter was attempted; its effect is uncertain and it will not be retried.", nativeErrorCode: failure.nativeCode)
            case .absent:
                return actionFailure(.unknown, .unknown, .unknown, "The numeric setter was attempted; its effect is uncertain and it will not be retried.")
            }
        case .replace:
            guard let text = command.action.text, text.mode == .replace, text.mechanism == .accessibilityValue,
                  let expected = text.expectedCurrent,
                  case .value(.string(let role)) = backend.copyAttribute(kAXRoleAttribute as String, from: target, context: context),
                  role == (kAXTextFieldRole as String) || role == (kAXTextAreaRole as String),
                  backend.textIsNonsecure(target, context: context),
                  case .value(.string(let current)) = backend.copyAttribute(kAXValueAttribute as String, from: target, context: context) else {
                return actionFailure(.notDispatched, .refused, .policyDenied, "Replacement requires a readable, supported non-secure text field or text area.")
            }
            guard current.utf16.elementsEqual(expected.utf16) else { return actionFailure(.notDispatched, .refused, .staleReference, "The text changed from expected_current before replacement.") }
            guard case .value(true) = backend.isAttributeSettable(kAXValueAttribute as String, on: target, context: context) else {
                return actionFailure(.notDispatched, .refused, .policyDenied, "The target AXValue is not affirmatively writable.")
            }
            guard !cancellation.isCancelled else { return actionFailure(.notDispatched, .cancelled, nil, "Cancellation arrived before text replacement.") }
            guard fresh(kAXValueAttribute as String, .string(expected)) else {
                return actionFailure(.notDispatched, .refused, .staleReference, "Action authority or precondition changed before the native call.")
            }
            switch nativeCall({ backend.setAttribute(kAXValueAttribute as String, value: .string(text.text), on: target, context: context) }) {
            case .value:
                let readback = textReadback()
                guard case .value(.string(let observed)) = readback else {
                    let detail: String
                    let nativeCode: Int32?
                    switch readback {
                    case .failure(let failure):
                        detail = "\(failure.kind.rawValue)/\(failure.context.rawValue)"
                        nativeCode = failure.nativeCode
                    case .absent: detail = "absent"; nativeCode = nil
                    case .value: detail = "unexpected_type"; nativeCode = nil
                    }
                    return NativeAXActionReport(dispatch: .dispatched, outcome: .unknown, verification: .unknown,
                        cleanup: .notRequired, emittedUnits: 1,
                        message: "The text setter returned but readback failed (\(detail)); the setter was not retried.",
                        nativeErrorCode: nativeCode)
                }
                let exact = observed.utf16.elementsEqual(text.text.utf16)
                return NativeAXActionReport(dispatch: .dispatched, outcome: exact ? .completed : .unknown,
                    verification: exact ? .verified : .failed, cleanup: .notRequired, emittedUnits: 1,
                    message: exact ? nil : "The text value did not match after one setter call.")
            case .failure(let failure):
                return actionFailure(.unknown, .unknown, .unknown, "The text setter was attempted; its effect is uncertain and it will not be retried.", nativeErrorCode: failure.nativeCode)
            case .absent:
                return actionFailure(.unknown, .unknown, .unknown, "The text setter was attempted; its effect is uncertain and it will not be retried.")
            }
        case .focus:
            guard command.action.delivery.allowForeground,
                  selectedWindow() else {
                return actionFailure(.notDispatched, .refused, .policyDenied, "Focus requires explicit foreground authorization and the target application already frontmost.")
            }
            guard case .value(.boolean(let current)) = backend.copyAttribute(kAXFocusedAttribute as String, from: target, context: context) else {
                return actionFailure(.notDispatched, .refused, .unavailable, "The target's focused state is not readable.")
            }
            if current && focusedReceiver() { return NativeAXActionReport(dispatch: .notDispatched, outcome: .alreadySatisfied,
                verification: .verified, cleanup: .notRequired, emittedUnits: 0) }
            guard case .value(true) = backend.isAttributeSettable(kAXFocusedAttribute as String, on: target, context: context) else {
                return actionFailure(.notDispatched, .refused, .policyDenied, "The target does not advertise a writable focused attribute.")
            }
            guard !cancellation.isCancelled else { return actionFailure(.notDispatched, .cancelled, nil, "Cancellation arrived before focus change.") }
            guard fresh() && selectedWindow() else {
                return actionFailure(.notDispatched, .refused, .staleReference, "Action authority or precondition changed before the native call.")
            }
            switch nativeCall({ backend.setAttribute(kAXFocusedAttribute as String, value: .boolean(true), on: target, context: context) }) {
            case .value:
                guard case .value(.boolean(let focused)) = backend.copyAttribute(kAXFocusedAttribute as String, from: target, context: context) else {
                    return NativeAXActionReport(dispatch: .dispatched, outcome: .unknown, verification: .unknown,
                        cleanup: .notRequired, emittedUnits: 1, message: "Focus setter returned but focused state is unreadable.")
                }
                let exactReceiver = focused && focusedReceiver()
                return NativeAXActionReport(dispatch: .dispatched, outcome: exactReceiver ? .completed : .unknown,
                    verification: exactReceiver ? .verified : .failed, cleanup: .notRequired, emittedUnits: 1,
                    message: exactReceiver ? nil : "The target did not become focused; focus was not retried.")
            case .failure(let failure):
                return actionFailure(.unknown, .unknown, .unknown, "The focus setter was attempted; its effect is uncertain and it will not be retried.", nativeErrorCode: failure.nativeCode)
            case .absent:
                return actionFailure(.unknown, .unknown, .unknown, "The focus setter was attempted; its effect is uncertain and it will not be retried.")
            }
        case .selectItem:
            // Item selection is a distinct semantic operation, never an emulated drag/press.
            // Qualify only writable rows in a table/outline and tabs in a tab group.
            guard let expected = command.action.expectedBoolean,
                  case .value(.string(let role)) = backend.copyAttribute(kAXRoleAttribute as String, from: target, context: context),
                  case .value(.element(let parent)) = backend.copyAttribute(kAXParentAttribute as String, from: target, context: context),
                  case .value(.string(let parentRole)) = backend.copyAttribute(kAXRoleAttribute as String, from: parent, context: context),
                  (role == (kAXRowRole as String) && [kAXTableRole as String, kAXOutlineRole as String].contains(parentRole))
                    || (role == (kAXRadioButtonRole as String) && parentRole == (kAXTabGroupRole as String)),
                  case .value(.boolean(let current)) = backend.copyAttribute(kAXSelectedAttribute as String, from: target, context: context) else {
                return actionFailure(.notDispatched, .refused, .unavailable, "Item selection requires an exact supported item/container relationship and typed selected state.")
            }
            if current { return NativeAXActionReport(dispatch: .notDispatched, outcome: .alreadySatisfied,
                verification: .verified, cleanup: .notRequired, emittedUnits: 0) }
            guard current == expected,
                  case .value(true) = backend.isAttributeSettable(kAXSelectedAttribute as String, on: target, context: context),
                  fresh(kAXSelectedAttribute as String, .boolean(current)) else {
                return actionFailure(.notDispatched, .refused, .staleReference, "Item selection state or capability changed before dispatch.")
            }
            switch nativeCall({ backend.setAttribute(kAXSelectedAttribute as String, value: .boolean(true), on: target, context: context) }) {
            case .value:
                let selected: Bool
                if case .value(.boolean(true)) = backend.copyAttribute(kAXSelectedAttribute as String, from: target, context: context) { selected = true }
                else { selected = false }
                return NativeAXActionReport(dispatch: .dispatched, outcome: selected ? .completed : .unknown,
                    verification: selected ? .verified : .unverified, cleanup: .notRequired, emittedUnits: 1)
            case .failure(let failure):
                return actionFailure(.unknown, .unknown, .unknown, "Item selection was attempted; its effect remains uncertain and will not be retried.", nativeErrorCode: failure.nativeCode)
            case .absent:
                return actionFailure(.unknown, .unknown, .unknown, "Item selection was attempted; its effect remains uncertain and will not be retried.")
            }
        case .selectRange:
            guard let start = command.action.rangeStart, let length = command.action.rangeLength,
                  case .value(.string(let role)) = backend.copyAttribute(kAXRoleAttribute as String, from: target, context: context),
                  role == (kAXTextFieldRole as String) || role == (kAXTextAreaRole as String),
                  backend.textIsNonsecure(target, context: context),
                  case .value(.string(let text)) = backend.copyAttribute(kAXValueAttribute as String, from: target, context: context) else {
                return actionFailure(.notDispatched, .refused, .policyDenied, "Selection requires a readable, supported non-secure text control.")
            }
            let utf16Length = text.utf16.count
            guard start >= 0, length >= 0, start <= utf16Length, length <= utf16Length - start else {
                return actionFailure(.notDispatched, .refused, .invalidRequest, "The requested UTF-16 selection range is outside the current text.")
            }
            guard case .value(true) = backend.isAttributeSettable(kAXSelectedTextRangeAttribute as String, on: target, context: context) else {
                return actionFailure(.notDispatched, .refused, .policyDenied, "The target selection range is not affirmatively writable.")
            }
            guard !cancellation.isCancelled else { return actionFailure(.notDispatched, .cancelled, nil, "Cancellation arrived before selection change.") }
            guard fresh(kAXValueAttribute as String, .string(text)) else {
                return actionFailure(.notDispatched, .refused, .staleReference, "Action authority or precondition changed before the native call.")
            }
            switch nativeCall({ backend.setAttribute(kAXSelectedTextRangeAttribute as String, value: .range(location: start, length: length), on: target, context: context) }) {
            case .value:
                guard case .value(.range(let observedStart, let observedLength)) = backend.copyAttribute(kAXSelectedTextRangeAttribute as String, from: target, context: context) else {
                    return NativeAXActionReport(dispatch: .dispatched, outcome: .unknown, verification: .unknown,
                        cleanup: .notRequired, emittedUnits: 1, message: "Selection setter returned but its range could not be read back.")
                }
                let exact = observedStart == start && observedLength == length
                return NativeAXActionReport(dispatch: .dispatched, outcome: exact ? .completed : .unknown,
                    verification: exact ? .verified : .failed, cleanup: .notRequired, emittedUnits: 1,
                    message: exact ? nil : "The selected UTF-16 range did not match; selection was not retried.")
            case .failure(let failure):
                return actionFailure(.unknown, .unknown, .unknown, "The selection setter was attempted; its effect is uncertain and it will not be retried.", nativeErrorCode: failure.nativeCode)
            case .absent:
                return actionFailure(.unknown, .unknown, .unknown, "The selection setter was attempted; its effect is uncertain and it will not be retried.")
            }
        case .insert, .append:
            let plan: NativeTextEditPlan
            do { plan = try NativeTextEntryPlanner.plan(action: command.action) }
            catch {
                return actionFailure(.notDispatched, .refused, .invalidRequest,
                    "Text insertion requires selected_text semantics and a valid UTF-16 selection baseline.")
            }
            guard command.action.delivery.allowForeground,
                  focusedReceiver(),
                  case .value(.boolean(true)) = backend.copyAttribute(kAXFocusedAttribute as String, from: target, context: context),
                  isEnabled(target, backend: backend, context: context) == true,
                  case .value(.string(let role)) = backend.copyAttribute(kAXRoleAttribute as String, from: target, context: context),
                  role == (kAXTextFieldRole as String) || role == (kAXTextAreaRole as String),
                  backend.textIsNonsecure(target, context: context),
                  case .value(.string(let current)) = backend.copyAttribute(kAXValueAttribute as String, from: target, context: context),
                  case .value(.range(let selectionStart, let selectionLength)) = backend.copyAttribute(kAXSelectedTextRangeAttribute as String, from: target, context: context) else {
                return actionFailure(.notDispatched, .refused, .policyDenied,
                    "Insertion requires an enabled, focused, foreground, readable non-secure text control.")
            }
            guard current.utf16.elementsEqual(plan.expectedCurrent.utf16) else {
                return actionFailure(.notDispatched, .refused, .staleReference,
                    "The text changed from expected_current before insertion.")
            }
            guard selectionStart == plan.expectedSelectionStart && selectionLength == plan.expectedSelectionLength else {
                return actionFailure(.notDispatched, .refused, .staleReference,
                    "The current selection differs from the explicit insertion baseline.")
            }
            guard case .value(true) = backend.isAttributeSettable(kAXSelectedTextAttribute as String, on: target, context: context) else {
                return actionFailure(.notDispatched, .refused, .policyDenied,
                    "The target selected-text attribute is not affirmatively writable.")
            }
            guard !cancellation.isCancelled else {
                return actionFailure(.notDispatched, .cancelled, nil, "Cancellation arrived before selected-text insertion.")
            }
            guard focusedReceiver(), fresh(kAXValueAttribute as String, .string(plan.expectedCurrent)),
                  case .value(.range(let start, let length)) = backend.copyAttribute(kAXSelectedTextRangeAttribute as String, from: target, context: context),
                  start == plan.expectedSelectionStart, length == plan.expectedSelectionLength else {
                return actionFailure(.notDispatched, .refused, .staleReference, "Insertion baseline or receiver changed before dispatch.")
            }
            switch nativeCall({ backend.setAttribute(kAXSelectedTextAttribute as String, value: .string(plan.replacement), on: target, context: context) }) {
            case .value:
                guard case .value(.string(let observedText)) = backend.copyAttribute(kAXValueAttribute as String, from: target, context: context),
                      case .value(.range(let observedStart, let observedLength)) = backend.copyAttribute(kAXSelectedTextRangeAttribute as String, from: target, context: context) else {
                    return NativeAXActionReport(dispatch: .dispatched, outcome: .unknown, verification: .unknown,
                        cleanup: .notRequired, emittedUnits: 1,
                        message: "Selected-text insertion returned but text or selection read-back was unavailable.")
                }
                let exact = observedText.utf16.elementsEqual(plan.expectedResult.utf16) && observedStart == plan.resultingSelectionStart && observedLength == 0
                return NativeAXActionReport(dispatch: .dispatched, outcome: exact ? .completed : .unknown,
                    verification: exact ? .verified : .failed, cleanup: .notRequired, emittedUnits: 1,
                    message: exact ? nil : "Text or caret position differed after one selected-text setter call; it was not retried.")
            case .failure(let failure):
                return actionFailure(.unknown, .unknown, .unknown,
                    "Selected-text insertion was attempted; its effect is uncertain and it will not be retried.", nativeErrorCode: failure.nativeCode)
            case .absent:
                return actionFailure(.unknown, .unknown, .unknown,
                    "Selected-text insertion was attempted; its effect is uncertain and it will not be retried.")
            }
        case .reveal:
            guard #available(macOS 26.0, *) else {
                return NativeAXActionReport(dispatch: .notDispatched, outcome: .unavailable,
                    verification: .unavailable, cleanup: .notRequired, emittedUnits: 0,
                    errorCode: .unavailable, unavailableReason: .unsupported,
                    message: "AXScrollToVisible is unavailable in this runtime.")
            }
            let revealAction = NSAccessibility.Action.scrollToVisibleAction.rawValue
            guard advertisesAction(revealAction, target: target, backend: backend, context: context) else {
                return NativeAXActionReport(dispatch: .notDispatched, outcome: .unavailable,
                    verification: .unavailable, cleanup: .notRequired, emittedUnits: 0,
                    errorCode: .unavailable, unavailableReason: .unsupported,
                    message: "The target does not advertise AXScrollToVisible.")
            }
            guard !cancellation.isCancelled else { return actionFailure(.notDispatched, .cancelled, nil, "Cancellation arrived before AXScrollToVisible.") }
            guard fresh() else {
                return actionFailure(.notDispatched, .refused, .staleReference, "Action authority or precondition changed before the native call.")
            }
            switch nativeCall({ backend.performAction(revealAction, on: target, context: context) }) {
            case .value:
                let verification = NativeVerifier().wait(for: .visibleWithinContainer, target: target,
                    backend: backend, authority: authority, context: context, container: window,
                    targetIdentity: "\(command.action.ref.windowToken):\(command.action.ref.elementToken)",
                    validateTarget: { _ = try registry.retainedHandle(for: command.action.ref, authority: authority, backend: backend, context: context) })
                let visible = verification.result == .satisfied
                return NativeAXActionReport(dispatch: .dispatched, outcome: visible ? .completed : .unknown,
                    verification: visible ? .verified : .unverified, cleanup: .notRequired, emittedUnits: 1,
                    evidenceIDs: [verification.evidence.evidenceID],
                    message: visible ? nil : "AXScrollToVisible returned but target visibility was not established.")
            case .failure(let failure):
                return actionFailure(.unknown, .unknown, .unknown, "AXScrollToVisible was attempted; dispatch remains uncertain and will not be retried.", nativeErrorCode: failure.nativeCode)
            case .absent:
                return actionFailure(.unknown, .unknown, .unknown, "AXScrollToVisible was attempted; dispatch remains uncertain and will not be retried.")
            }
        default:
            return NativeAXActionReport(dispatch: .notDispatched, outcome: .notImplemented,
                verification: .unavailable, cleanup: .notRequired, emittedUnits: 0,
                errorCode: .unavailable, unavailableReason: .notImplemented,
                message: "This semantic action is not part of the E02 worker slice.")
        }
        }()
        if let skippedNativeCall {
            return actionFailure(.notDispatched, skippedNativeCall,
                cancellation.isCancelled ? nil : .unavailable,
                "The action stopped at the native call boundary before invocation.")
        }
        return report
    }

    private func actionFailure(_ dispatch: NativeDispatch, _ outcome: NativeOutcome,
                               _ error: NativeErrorCode?, _ message: String, nativeErrorCode: Int32? = nil) -> NativeAXActionReport {
        NativeAXActionReport(dispatch: dispatch, outcome: outcome, verification: .unavailable,
            cleanup: .notRequired, emittedUnits: 0, errorCode: error,
            unavailableReason: error == .unavailable ? .unsupported : nil, message: message, nativeErrorCode: nativeErrorCode)
    }

    private func isEnabled(_ handle: AXHandle, backend: SystemAXBackend, context: AXCallContext) -> Bool? {
        backend.enabledForInput(handle, context: context)
    }

    private func advertisesPress(_ handle: AXHandle, backend: AXBackend, context: AXCallContext) -> Bool {
        advertisesAction(kAXPressAction as String, target: handle, backend: backend, context: context)
    }

    private func advertisesAction(_ action: String, target: AXHandle, backend: AXBackend,
                                  context: AXCallContext) -> Bool {
        guard case .value(let names) = backend.actionNames(of: target, context: context) else { return false }
        return names.contains(action)
    }

    private func numericValue(_ read: AXRead<AXAttributeValue>) -> Double? {
        switch read {
        case .value(.integer(let value)): return Double(value)
        case .value(.number(let value)) where value.isFinite: return value
        default: return nil
        }
    }

}
