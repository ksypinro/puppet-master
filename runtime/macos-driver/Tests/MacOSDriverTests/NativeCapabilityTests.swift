import XCTest
@testable import MacOSDriver

final class NativeCapabilityTests: XCTestCase {
    let variant = NativeCapabilities.variants.first { $0.operation == "drag" }!
    func identity(_ source: String = "source", app: String = "app", mechanism: String = "bounded_foreground_input") -> NativeQualificationIdentity {
        .init(sourceDigest: source, binaryDigest: "binary", osBuild: "os", applicationBuild: app, operation: "drag", mechanism: mechanism)
    }
    func testReadinessAxesAreIndependentOfQualification() {
        var c = NativeCapabilityContext()
        XCTAssertEqual(NativeCapabilities.evaluate(variant, context: c).readiness, "permission_required")
        c.accessibilityTrusted = true
        XCTAssertEqual(NativeCapabilities.evaluate(variant, context: c).readiness, "fresh_worker_required")
        c.workerCurrent = true; c.targetIdentityCurrent = true; c.foregroundAuthorized = true
        XCTAssertEqual(NativeCapabilities.evaluate(variant, context: c).readiness, "geometry_required")
        c.geometryKnown = true
        XCTAssertEqual(NativeCapabilities.evaluate(variant, context: c).readiness, "ready")
        c.cleanupPending = true
        XCTAssertEqual(NativeCapabilities.evaluate(variant, context: c).readiness, "cleanup_pending")
        c.policyPermitted = false
        XCTAssertEqual(NativeCapabilities.evaluate(variant, context: c).readiness, "policy_denied")
        XCTAssertEqual(NativeCapabilities.evaluate(variant, context: c).qualification, "implemented_unqualified")
    }
    func testQualificationRequiresExactAdmittedConfigurationAndEvidence() {
        let c = NativeCapabilityContext(); let good = NativeAdmittedQualification(identity: identity(), evidenceIDs: ["evidence"], gatePassed: true)
        XCTAssertEqual(NativeCapabilities.evaluate(variant, context: c, identity: identity(), admitted: [good]).qualification, "qualified_exact_configuration")
        for wrong in [identity("other"), identity(app: "other"), identity(mechanism: "other")] {
            XCTAssertEqual(NativeCapabilities.evaluate(variant, context: c, identity: wrong, admitted: [good]).qualification, "implemented_unqualified")
        }
        for record in [NativeAdmittedQualification(identity: identity(), evidenceIDs: [], gatePassed: true),
                       .init(identity: identity(), evidenceIDs: ["evidence"], gatePassed: false)] {
            XCTAssertEqual(NativeCapabilities.evaluate(variant, context: c, identity: identity(), admitted: [record]).qualification, "implemented_unqualified")
        }
    }
    func testUnsupportedVariantCannotInheritSupportedQualification() {
        let unsupported = NativeCapabilities.variants.first { !$0.implemented }!
        XCTAssertEqual(NativeCapabilities.evaluate(unsupported, context: .init()).qualification, "not_available")
        XCTAssertEqual(Set(NativeCapabilities.variants.map { "\($0.operation):\($0.mechanism)" }).count, NativeCapabilities.variants.count)
    }
}
