import ApplicationServices
import Foundation

/// TextEdit's standard NSTextView omits AXEnabled/Subrole/Editable/ProtectedContent.
/// This exception is limited to the system-volume app and its named document view.
/// It never covers secure fields, dialogs, other apps or indeterminate AX failures.
extension SystemAXBackend {
    func isDocumentEditor(_ handle: AXHandle, context: AXCallContext) -> Bool {
        guard documentEditorProcess?.bundleID == "com.apple.TextEdit",
              documentEditorProcess?.executableIdentity == "/System/Applications/TextEdit.app" else { return false }
        func string(_ name: String, _ expected: String) -> Bool {
            if case .value(.string(let value)) = copyAttribute(name, from: handle, context: context) { return value == expected }
            return false
        }
        guard string("AXRole", "AXTextArea"), string("AXIdentifier", "First Text View") else { return false }
        // Explicit secure/disabled/read-only/protected values always veto the exception.
        func optionalBoolean(_ name: String, expected: Bool) -> Bool {
            switch copyAttribute(name, from: handle, context: context) {
            case .value(.boolean(let value)): return value == expected
            case .failure(let error): return error.kind == .unsupported && error.nativeCode == Int32(AXError.attributeUnsupported.rawValue)
            default: return false
            }
        }
        switch copyAttribute("AXSubrole", from: handle, context: context) {
        case .failure(let error):
            guard error.kind == .unsupported && error.nativeCode == Int32(AXError.attributeUnsupported.rawValue) else { return false }
        case .value(.string(let subrole)):
            guard subrole == "AXStandardTextArea" || subrole == "AXUnknown" else { return false }
        default: return false
        }
        guard optionalBoolean("AXEnabled", expected: true), optionalBoolean("AXEditable", expected: true),
              optionalBoolean("AXProtectedContent", expected: false) else { return false }
        for name in ["AXValue", "AXSelectedText", "AXSelectedTextRange"] {
            guard case .value(true) = isAttributeSettable(name, on: handle, context: context) else { return false }
        }
        return true
    }

    func isNamedSystemDocument(_ handle: AXHandle, context: AXCallContext) -> Bool {
        guard documentEditorProcess?.bundleID == "com.apple.TextEdit",
              documentEditorProcess?.executableIdentity == "/System/Applications/TextEdit.app",
              case .value(.string("AXTextArea")) = copyAttribute("AXRole", from: handle, context: context),
              case .value(.string("First Text View")) = copyAttribute("AXIdentifier", from: handle, context: context) else { return false }
        return true
    }

    func textIsNonsecure(_ handle: AXHandle, context: AXCallContext) -> Bool {
        if isNamedSystemDocument(handle, context: context) { return isDocumentEditor(handle, context: context) }
        switch copyAttribute("AXSubrole", from: handle, context: context) {
        case .value(.string(let role)): return role != "AXSecureTextField"
        default: return isDocumentEditor(handle, context: context)
        }
    }

    func enabledForInput(_ handle: AXHandle, context: AXCallContext) -> Bool {
        if isNamedSystemDocument(handle, context: context) { return isDocumentEditor(handle, context: context) }
        if case .value(.boolean(let value)) = copyAttribute("AXEnabled", from: handle, context: context) { return value }
        return isDocumentEditor(handle, context: context)
    }
}
