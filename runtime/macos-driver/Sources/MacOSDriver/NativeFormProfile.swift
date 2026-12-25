import Foundation

struct NativeProfileRecord: Codable {
    var token: String
    var bundle: String
    var pid: Int32
    var processStart: String
    var window: String
    var destination: String
    var digest: String
    var baseline: [String]
    var state: String
    var expires: Double
    var submitKeyDigest: String?
    // Optional to preserve decoding of the legacy v1 journal rows. New service-owned
    // workflows always persist schemaVersion 2 and the opaque worker-issued references.
    var schemaVersion: Int? = nil
    var draftRef: NativeTargetRef? = nil
    var destinationRef: NativeTargetRef? = nil
    var submitRef: NativeTargetRef? = nil
    var submitActionID: String? = nil
    var windowInstanceID: String? = nil
}

/// Legacy CLI-side mutation is deliberately retired. Profile requests are handled by
/// NativeFormProfileV2Service so the lease and worker coordinator share one owner.
enum NativeFormProfile {
    static func handle(_ request: DriverRequest) throws -> [String: Any] {
        throw DriverError(code: "MIGRATION_REQUIRED", message: "Native form profile requests must be handled by the service-owned v2 workflow.")
    }
}
