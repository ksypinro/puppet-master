import Foundation

/// Qualification evidence is admitted by the gate, never inferred from implementation,
/// host permission, historical reports or a caller-supplied JSON capability flag.
struct NativeQualificationIdentity: Equatable, Sendable {
    let sourceDigest: String
    let binaryDigest: String
    let osBuild: String
    let applicationBuild: String
    let operation: String
    let mechanism: String
}
struct NativeAdmittedQualification: Sendable {
    let identity: NativeQualificationIdentity
    let evidenceIDs: [String]
    let gatePassed: Bool
}
struct NativeCapabilityContext: Sendable {
    var accessibilityTrusted = false
    var workerCurrent = false
    var targetIdentityCurrent = false
    var geometryKnown = false
    var cleanupPending = false
    var foregroundAuthorized = false
    var osSupportsAction = true
    var policyPermitted = true
}

enum NativeCapabilities {
    struct Variant: Sendable {
        let operation: String
        let mechanism: String
        let foreground: Bool
        let geometry: Bool
        let implemented: Bool
    }
    static let variants: [Variant] = [
        .init(operation: "press", mechanism: "semantic_ax", foreground: false, geometry: false, implemented: true),
        .init(operation: "ensure_boolean", mechanism: "semantic_ax", foreground: false, geometry: false, implemented: true),
        .init(operation: "set_numeric", mechanism: "semantic_ax", foreground: false, geometry: false, implemented: true),
        .init(operation: "focus", mechanism: "semantic_ax", foreground: true, geometry: false, implemented: true),
        .init(operation: "select_range", mechanism: "semantic_ax", foreground: false, geometry: false, implemented: true),
        .init(operation: "select_item", mechanism: "semantic_ax", foreground: false, geometry: false, implemented: true),
        .init(operation: "replace", mechanism: "accessibility_value", foreground: false, geometry: false, implemented: true),
        .init(operation: "insert", mechanism: "selected_text", foreground: true, geometry: false, implemented: true),
        .init(operation: "append", mechanism: "selected_text", foreground: true, geometry: false, implemented: true),
        .init(operation: "insert", mechanism: "unicode_text", foreground: true, geometry: false, implemented: false),
        .init(operation: "paste", mechanism: "clipboard_paste_supported_best_effort", foreground: true, geometry: false, implemented: true),
        .init(operation: "move", mechanism: "foreground_input", foreground: true, geometry: true, implemented: true),
        .init(operation: "left_click", mechanism: "foreground_input", foreground: true, geometry: true, implemented: true),
        .init(operation: "right_click", mechanism: "foreground_input", foreground: true, geometry: true, implemented: true),
        .init(operation: "double_click", mechanism: "foreground_input", foreground: true, geometry: true, implemented: true),
        .init(operation: "key", mechanism: "physical_key", foreground: true, geometry: false, implemented: true),
        .init(operation: "hotkey", mechanism: "physical_key", foreground: true, geometry: false, implemented: true),
        .init(operation: "scroll", mechanism: "pixel_wheel", foreground: true, geometry: true, implemented: true),
        .init(operation: "scroll", mechanism: "line_or_page", foreground: true, geometry: true, implemented: false),
        .init(operation: "reveal", mechanism: "advertised_ax_scroll_to_visible", foreground: false, geometry: false, implemented: true),
        .init(operation: "menu", mechanism: "exact_item_ax_press", foreground: true, geometry: false, implemented: true),
        .init(operation: "modal", mechanism: "advertised_ax_confirm_cancel", foreground: true, geometry: false, implemented: true),
        .init(operation: "drag", mechanism: "bounded_foreground_input", foreground: true, geometry: true, implemented: true)
    ]
    static func evaluate(_ variant: Variant, context: NativeCapabilityContext,
                         identity: NativeQualificationIdentity? = nil,
                         admitted: [NativeAdmittedQualification] = []) -> Capability {
        let readiness: String
        if !variant.implemented { readiness = "not_implemented" }
        else if !context.policyPermitted { readiness = "policy_denied" }
        else if !context.osSupportsAction { readiness = "os_or_target_unsupported" }
        else if !context.accessibilityTrusted { readiness = "permission_required" }
        else if context.cleanupPending { readiness = "cleanup_pending" }
        else if !context.workerCurrent { readiness = "fresh_worker_required" }
        else if !context.targetIdentityCurrent { readiness = "exact_target_required" }
        else if variant.foreground && !context.foregroundAuthorized { readiness = "explicit_foreground_authorization_required" }
        else if variant.geometry && !context.geometryKnown { readiness = "geometry_required" }
        else { readiness = "ready" }
        let qualified = variant.implemented && identity.map { identity in
            identity.operation == variant.operation && identity.mechanism == variant.mechanism &&
            !identity.sourceDigest.isEmpty && !identity.binaryDigest.isEmpty && !identity.osBuild.isEmpty && !identity.applicationBuild.isEmpty &&
            admitted.contains { $0.gatePassed && $0.identity == identity && !$0.evidenceIDs.isEmpty }
        } == true
        return Capability(operation: "native.action.\(variant.operation).\(variant.mechanism)",
            implementation: variant.implemented ? "implemented_limited" : "unsupported",
            readiness: readiness, qualification: qualified ? "qualified_exact_configuration" : variant.implemented ? "implemented_unqualified" : "not_available",
            modelConsumption: variant.implemented ? "structured_text_unqualified" : "unavailable",
            hostPolicy: context.policyPermitted ? "protected_services_denied" : "policy_denied")
    }
}
