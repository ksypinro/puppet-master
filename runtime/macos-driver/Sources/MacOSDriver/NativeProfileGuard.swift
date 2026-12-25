import Foundation

/// Shared pre-dispatch identity rules, independent of AX and of an executor.
enum NativeProfileGuard {
    static func requireSubmittable(_ record: NativeProfileRecord, leaseOwned: Bool, now: Double) throws {
        guard record.schemaVersion == 2 else {
            throw DriverError(code: "MIGRATION_REQUIRED", message: "Legacy profile tokens cannot authorize v2 submission.")
        }
        guard leaseOwned, record.state == "prepared", record.expires > now, record.submitKeyDigest == nil else {
            throw DriverError(code: "PREPARE_EXPIRED", message: "The prepared profile lease expired, was lost or was already used.")
        }
        guard let draft = record.draftRef, let destination = record.destinationRef, let submit = record.submitRef,
              record.windowInstanceID?.isEmpty == false else {
            throw DriverError(code: "STALE_REF", message: "Prepared profile lacks its original exact control/window identities.")
        }
        try requireSameScope([draft, destination, submit], processGeneration: record.processStart)
    }

    static func requireSameScope(_ refs: [NativeTargetRef], processGeneration: String) throws {
        guard let first = refs.first, refs.allSatisfy({
            $0.producerID == first.producerID && $0.sessionEpoch == first.sessionEpoch &&
            $0.workerEpoch == first.workerEpoch && $0.windowToken == first.windowToken &&
            $0.processGeneration == processGeneration && $0.snapshotGeneration == first.snapshotGeneration
        }) else { throw DriverError(code: "STALE_REF", message: "Profile controls do not belong to the same exact native scope.") }
    }

    static func uniqueNewReceipt(matchingIDs: [String], allIDs: [String], baseline: [String]) -> String? {
        let fresh = Set(allIDs).subtracting(baseline)
        guard matchingIDs.count == 1, let match = matchingIDs.first,
              fresh.count == 1, fresh.contains(match), !baseline.contains(match),
              Set(allIDs).count == allIDs.count else { return nil }
        return match
    }
}
