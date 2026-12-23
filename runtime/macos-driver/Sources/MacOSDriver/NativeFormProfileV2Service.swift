import Foundation

/// Owns a native-form prepare/submit lease inside the persistent service. A token
/// surviving a service restart is intentionally unusable for submission because its
/// in-memory lease no longer exists; reconciliation remains read-only.
final class NativeFormProfileV2Service: @unchecked Sendable {
    private let worker: NativeAXWorker
    private let coordinator: NativeActionCoordinator
    private let journal: Journal
    private let leaseFactory: () throws -> any NativeInputLeaseAuthority
    private let lock = NSLock()
    private var leases: [String: (lease: any NativeInputLeaseAuthority, expires: UInt64)] = [:]

    init(worker: NativeAXWorker, coordinator: NativeActionCoordinator, journal: Journal,
         leaseFactory: @escaping () throws -> any NativeInputLeaseAuthority = { try MutationLease() }) {
        self.worker = worker; self.coordinator = coordinator; self.journal = journal; self.leaseFactory = leaseFactory
    }

    var activeLeaseCount: Int {
        lock.lock(); defer { lock.unlock() }
        reapExpiredLeasesLocked()
        return leases.count
    }

    private func reapExpiredLeasesLocked(now: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        leases = leases.filter { $0.value.expires > now }
    }

    func handle(_ request: DriverRequest) throws -> [String: Any] {
        switch request.operation {
        case "profile.native.prepare": return try prepare(request)
        case "profile.native.submit": return try submit(request)
        case "profile.native.reconcile": return try reconcile(request)
        default: throw DriverError(code: "INVALID_REQUEST", message: "Unsupported native form profile operation.")
        }
    }

    private func prepare(_ request: DriverRequest) throws -> [String: Any] {
        let p = request.payload
        let bundle = p["bundle_id"] as! String
        try HostPolicy.requirePermitted(bundleID: bundle)
        let idempotencyKey = p["idempotency_key"] as! String
        try journal.requireUnusedProfileKey(idempotencyKey)
        try journal.ensureMutationAdmission()
        let lease = try leaseFactory()
        do {
            let observation = try observe(bundle: bundle, pid: (p["pid"] as! NSNumber).intValue,
                window: p["window_title"] as! String)
            let nodes = try completeNodes(observation)
            let draft = try unique(nodes, identifier: "fixture.draft")
            let destinationNode = try unique(nodes, identifier: "fixture.destination")
            let destination = try stringValue(destinationNode)
            guard destination == (p["destination"] as! String) else {
                throw DriverError(code: "DESTINATION_MISMATCH", message: "Native destination does not match the request.")
            }
            guard let old = stringValueIfAvailable(draft) else {
                throw DriverError(code: "VALUE_UNAVAILABLE", message: "The native draft value is not readable.")
            }
            let text = p["text"] as! String
            guard old.isEmpty || p["allow_replace"] as? Bool == true else {
                throw DriverError(code: "DRAFT_EXISTS", message: "Explicit allow_replace is required to replace the existing native draft.")
            }
            let submit = try unique(nodes, identifier: "fixture.submit")
            guard let draftRef = draft.ref, let destinationRef = destinationNode.ref, let submitRef = submit.ref else {
                throw DriverError(code: "STALE_REF", message: "A required native profile control has no worker-issued reference.")
            }
            try NativeProfileGuard.requireSameScope([draftRef, destinationRef, submitRef], processGeneration: draftRef.processGeneration)
            let action = try actionRequest(requestID: request.requestID, key: idempotencyKey, kind: .replace,
                ref: draftRef, text: NativeTextSpec(mode: .replace, mechanism: .accessibilityValue, text: text, expectedCurrent: old),
                expectedValue: nil)
            let performed = try perform(action, lease: lease)
            let report = performed.report
            guard (report.dispatch == .dispatched || report.dispatch == .notDispatched), report.verification == .verified,
                  report.outcome == .completed || report.outcome == .alreadySatisfied else {
                throw DriverError(code: "DRAFT_UNVERIFIED", message: "Native draft replacement was not independently verified. Inspect native action \(performed.actionID) before further mutation; the prepare request must not be retried.")
            }
            let record = NativeProfileRecord(token: UUID().uuidString.lowercased(), bundle: bundle,
                pid: Int32(p["pid"] as! Int), processStart: draftRef.processGeneration,
                window: p["window_title"] as! String, destination: destination,
                digest: journal.profileDigest(text), baseline: receiptIDs(nodes), state: "prepared",
                expires: Date().timeIntervalSince1970 + 60, submitKeyDigest: nil,
                schemaVersion: 2, draftRef: draftRef, destinationRef: destinationRef, submitRef: submitRef,
                windowInstanceID: try windowInstanceID(nodes))
            try journal.saveNativeProfile(record)
            lock.lock(); leases[record.token] = (lease, DispatchTime.now().uptimeNanoseconds + 60_000_000_000); lock.unlock()
            return ["prepare_token": record.token, "profile": "native-form@1", "backend": "native_accessibility_v2",
                "state": "prepared", "destination": destination, "expires_in_ms": 60000]
        } catch {
            withExtendedLifetime(lease) {}
            throw error
        }
    }

    private func submit(_ request: DriverRequest) throws -> [String: Any] {
        let p = request.payload
        var record = try journal.nativeProfile(token: p["prepare_token"] as! String)
        guard record.schemaVersion == 2 else {
            throw DriverError(code: "MIGRATION_REQUIRED", message: "This profile token was created by the legacy v1 path and cannot be submitted through the v2 service.")
        }
        lock.lock(); reapExpiredLeasesLocked(); let owned = leases[record.token]; lock.unlock()
        guard let owned, owned.lease.canDispatch else {
            throw DriverError(code: "PREPARE_EXPIRED", message: "The service no longer owns the prepare lease; submission is refused and must not be retried.")
        }
        try NativeProfileGuard.requireSubmittable(record, leaseOwned: owned.lease.canDispatch, now: Date().timeIntervalSince1970)
        let lease = owned.lease
        try HostPolicy.requirePermitted(bundleID: record.bundle)
        guard record.state == "prepared", record.expires > Date().timeIntervalSince1970 else {
            throw DriverError(code: "PREPARE_EXPIRED", message: "Native prepare token expired or was already used.")
        }
        let key = p["idempotency_key"] as! String
        try journal.requireUnusedProfileKey(key)
        let observation = try observe(bundle: record.bundle, pid: Int(record.pid), window: record.window)
        let nodes = try completeNodes(observation)
        guard try windowInstanceID(nodes) == record.windowInstanceID else {
            throw DriverError(code: "STALE_REF", message: "The original native form window instance was replaced.")
        }
        let draft = try unique(nodes, identifier: "fixture.draft")
        guard draft.ref?.processGeneration == record.processStart else {
            throw DriverError(code: "STALE_REF", message: "The native process generation changed after preparation.")
        }
        let destination = try unique(nodes, identifier: "fixture.destination")
        guard try stringValue(destination) == record.destination else {
            throw DriverError(code: "DESTINATION_MISMATCH", message: "Native destination changed after preparation.")
        }
        guard journal.profileDigest(try stringValue(draft)) == record.digest else {
            throw DriverError(code: "DRAFT_CONFLICT", message: "Native draft changed after preparation.")
        }
        guard receiptIDs(nodes) == record.baseline else {
            throw DriverError(code: "ACCEPTANCE_CHANGED", message: "Native acceptance evidence changed after preparation.")
        }
        let submit = try unique(nodes, identifier: "fixture.submit")
        guard let ref = submit.ref else { throw DriverError(code: "STALE_REF", message: "The fresh submit reference is unavailable.") }
        guard let draftRef = draft.ref, let destinationRef = destination.ref else {
            throw DriverError(code: "STALE_REF", message: "Fresh profile control references are unavailable.")
        }
        try NativeProfileGuard.requireSameScope([draftRef, destinationRef, ref], processGeneration: record.processStart)
        record.state = "dispatch_possible"; record.submitKeyDigest = journal.profileKeyDigest(key)
        record.submitRef = ref
        try journal.saveNativeProfile(record)
        let action = try actionRequest(requestID: request.requestID, key: key, kind: .press, ref: ref,
            text: nil, expectedValue: nil)
        let performed: (report: NativeAXActionReport, actionID: String)
        do {
            performed = try perform(action, lease: lease, profileToken: record.token) { actionID in
                record.submitActionID = actionID
                try self.journal.saveNativeProfile(record)
            }
        }
        catch {
            record.state = "submitted_unknown"; try? journal.saveNativeProfile(record)
            lock.lock(); leases.removeValue(forKey: record.token); lock.unlock()
            throw error
        }
        record.state = "submitted_unknown"
        try journal.saveNativeProfile(record)
        lock.lock(); leases.removeValue(forKey: record.token); lock.unlock()
        return ["state": "unknown", "dispatched": performed.report.dispatch.rawValue, "action_id": performed.actionID,
            "prepare_token": record.token, "requires_reconciliation": true]
    }

    private func reconcile(_ request: DriverRequest) throws -> [String: Any] {
        var record = try journal.nativeProfile(token: request.payload["prepare_token"] as! String)
        guard ["dispatch_possible", "submitted_unknown"].contains(record.state), record.submitKeyDigest != nil else {
            return ["state": record.state, "reason": "no_submission_to_reconcile"]
        }
        try HostPolicy.requirePermitted(bundleID: record.bundle)
        let observation = try observe(bundle: record.bundle, pid: Int(record.pid), window: record.window)
        let nodes = try completeNodes(observation)
        if record.schemaVersion == 2 {
            guard try windowInstanceID(nodes) == record.windowInstanceID else {
                throw DriverError(code: "STALE_REF", message: "Public receipt belongs to a replacement form window.")
            }
        }
        let processGenerations = Set(nodes.compactMap(\.ref).map(\.processGeneration))
        let processStillMatches = processGenerations.contains { generation in
            if record.schemaVersion == 2 { return generation == record.processStart }
            return generation.hasSuffix(":" + record.processStart)
        }
        guard processStillMatches else { throw DriverError(code: "STALE_REF", message: "Native process generation changed since submission.") }
        let destination = try stringValue(unique(nodes, identifier: "fixture.destination"))
        guard destination == record.destination else { throw DriverError(code: "DESTINATION_MISMATCH", message: "Native destination changed.") }
        let matches = nodes.compactMap { node -> String? in
            guard case .string(let identifier)? = attribute(node, "AXIdentifier"),
                  identifier.hasPrefix("fixture.receipt."), !record.baseline.contains(identifier),
                  let value = stringValueIfAvailable(node) else { return nil }
            let parts = value.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, String(parts[0]) == record.destination,
                  journal.profileDigest(String(parts[1])) == record.digest else { return nil }
            return identifier
        }
        guard let receipt = NativeProfileGuard.uniqueNewReceipt(matchingIDs: matches, allIDs: receiptIDs(nodes), baseline: record.baseline) else { return ["state": "unknown", "reason": "no_unique_new_public_receipt"] }
        try journal.acceptNativeProfile(record, requestID: request.requestID, receipt: receipt)
        record.state = "accepted"
        return ["state": "accepted", "acceptance_id": receipt, "destination": record.destination,
            "evidence_ids": record.submitActionID.map { ["profile-receipt:" + $0] } ?? []]
    }

    private func observe(bundle: String, pid: Int, window: String) throws -> NativeObservation {
        let payload = NativeObservePayload(bundleID: bundle, pid: pid, windowTitle: window,
            includeValues: true, maxNodes: 1500, maxDepth: 24)
        let request = NativeRequestEnvelope(schema: "macos.driver.native_request", schemaVersion: 2,
            requestID: UUID().uuidString.lowercased(), operation: .observe, payload: .observe(payload))
        let bytes = try JSONEncoder.sorted.encode(request)
        let box = NativeResultBox<NativeWorkerReply>()
        worker.submit(.nativeRequest, payload: bytes, timeout: 8) { result in
            switch result { case .success(let reply): box.finish(reply); case .failure(let error): box.fail(error) }
        }
        switch box.wait(timeout: 9) {
        case .success(let reply) where reply.outcome == .completed:
            let observation = try JSONDecoder().decode(NativeObservation.self, from: reply.payload)
            guard observation.coverage.verdict == .unique else {
                throw DriverError(code: "OBSERVATION_INCOMPLETE", message: "The native profile controls were not observed with complete unique coverage.")
            }
            return observation
        case .success:
            throw DriverError(code: "OBSERVATION_UNAVAILABLE", message: "The native observation worker did not complete the profile observation.")
        case .failure(let error): throw error
        }
    }

    private func completeNodes(_ observation: NativeObservation) throws -> [NativeObservedNode] {
        guard observation.coverage.verdict == .unique,
              observation.coverage.truncationReasons.isEmpty,
              observation.nodes.allSatisfy({ $0.continuationToken == nil }) else {
            throw DriverError(code: "OBSERVATION_INCOMPLETE", message: "Native profile requires a complete, untruncated observation.")
        }
        return observation.nodes
    }

    private func windowInstanceID(_ nodes: [NativeObservedNode]) throws -> String {
        let instances = nodes.compactMap { node -> String? in
            guard case .string(let identifier)? = attribute(node, "AXIdentifier"), identifier.hasPrefix("fixture.instance.") else { return nil }
            return identifier
        }
        guard instances.count == 1, let instance = instances.first else {
            throw DriverError(code: "PROFILE_MISMATCH", message: "The owned form has no unique public window instance identity.")
        }
        return instance
    }

    private func unique(_ nodes: [NativeObservedNode], identifier: String) throws -> NativeObservedNode {
        let matches = nodes.filter {
            if case .string(let value)? = attribute($0, "AXIdentifier") { return value == identifier }
            return false
        }
        guard matches.count == 1, let node = matches.first else {
            throw DriverError(code: "PROFILE_MISMATCH", message: "The qualified native form control is missing or ambiguous: \(identifier).")
        }
        return node
    }

    private func attribute(_ node: NativeObservedNode, _ name: String) -> NativeObservationValue? {
        node.attributes.first(where: { $0.name == name && $0.availability == .available })?.value
    }
    private func stringValue(_ node: NativeObservedNode) throws -> String {
        guard let value = stringValueIfAvailable(node) else { throw DriverError(code: "VALUE_UNAVAILABLE", message: "The native profile value is not readable.") }
        return value
    }
    private func stringValueIfAvailable(_ node: NativeObservedNode) -> String? {
        guard case .string(let value)? = attribute(node, "AXValue") ?? attribute(node, "AXTitle") else { return nil }
        return value
    }
    private func receiptIDs(_ nodes: [NativeObservedNode]) -> [String] {
        nodes.compactMap { attribute($0, "AXIdentifier").flatMap { if case .string(let value) = $0 { return value }; return nil } }
            .filter { $0.hasPrefix("fixture.receipt.") }.sorted()
    }

    private func actionRequest(requestID: String, key: String, kind: NativeActionKind,
                               ref: NativeTargetRef, text: NativeTextSpec?, expectedValue: String?) throws -> NativeRequestEnvelope {
        var payload: [String: Any] = ["kind": kind.rawValue, "ref": try JSONSerialization.jsonObject(with: JSONEncoder.sorted.encode(ref)),
            "idempotency_key": key, "timeout_ms": 5000,
            "delivery": ["delivery": "semantic_ax", "allow_foreground": true]]
        if let text { payload["text"] = try JSONSerialization.jsonObject(with: JSONEncoder.sorted.encode(text)) }
        if let expectedValue { payload["expected_value"] = expectedValue }
        let data = try JSONSerialization.data(withJSONObject: ["schema": "macos.driver.native_request", "schema_version": 2,
            "request_id": requestID, "operation": "native.action", "payload": payload], options: [.sortedKeys])
        return try NativeRequestDecoder.decode(data)
    }

    private func perform(_ request: NativeRequestEnvelope, lease: any NativeInputLeaseAuthority, profileToken: String? = nil,
                         onAdmitted: ((String) throws -> Void)? = nil) throws -> (report: NativeAXActionReport, actionID: String) {
        guard case .action(let action) = request.payload else { throw DriverError(code: "INVALID_REQUEST", message: "Profile action was malformed.") }
        let admitted = try coordinator.admit(request, lease: lease, timeoutMS: action.timeoutMS, excludingNativeProfile: profileToken)
        do { try onAdmitted?(admitted.actionID) }
        catch { coordinator.cancel(actionID: admitted.actionID) { _ in }; throw error }
        let box = NativeResultBox<NativeAXActionReport>()
        coordinator.dispatch(request, actionID: admitted.actionID, permit: admitted.permit,
            timeout: Double(action.timeoutMS) / 1000) { result in
                switch result { case .success(let report): box.finish(report); case .failure(let error): box.fail(error) }
            }
        switch box.wait(timeout: Double(action.timeoutMS) / 1000 + 3) {
        case .success(let report): return (report, admitted.actionID)
        case .failure(let error): throw error
        }
    }
}

private final class NativeResultBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var result: Result<Value, Error>?

    func finish(_ value: Value) {
        lock.lock(); defer { lock.unlock() }
        guard self.result == nil else { return }
        self.result = .success(value)
        semaphore.signal()
    }

    func fail(_ error: Error) {
        lock.lock(); defer { lock.unlock() }
        guard self.result == nil else { return }
        self.result = .failure(error)
        semaphore.signal()
    }

    func wait(timeout: TimeInterval) -> Result<Value, Error> {
        guard semaphore.wait(timeout: .now() + max(0.1, timeout)) == .success else {
            return .failure(DriverError(code: "WORKER_TIMEOUT", message: "The native profile worker did not respond before its bounded deadline."))
        }
        lock.lock(); defer { lock.unlock() }
        return result ?? .failure(DriverError(code: "WORKER_LOST", message: "The native profile worker response was lost."))
    }
}
