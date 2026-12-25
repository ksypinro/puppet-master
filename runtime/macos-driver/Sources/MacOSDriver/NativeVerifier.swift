import CryptoKit
import ApplicationServices
import CoreFoundation
import Foundation

enum NativePredicateTruth: String, Codable, Sendable { case satisfied, unsatisfied, unknown }
enum NativePredicateWaitResult: String, Codable, Sendable { case satisfied, timedOut = "timed_out", cancelled, unknown }

/// Explicit, non-executable predicate vocabulary. The AX evaluator handles only predicates whose
/// meaning is available from one authoritative attribute read; receipt/viewport predicates are
/// left to their typed providers and never guessed from labels or screenshots.
enum NativeVerificationPredicate: Sendable {
    case exists, enabled, selected, focused
    case valueEquals(String), booleanEquals(Bool), numericEquals(Double)
    case expectedWindowPresent(String)
    case visibleWithinContainer
}

struct NativeVerifierEvidence: Codable, Sendable {
    let evidenceID: String
    let predicate: String
    let truth: NativePredicateTruth
    let sampledAtMonotonicNS: UInt64
    let workerEpoch: String
    let processGeneration: String
    let targetIdentityDigest: String
    let valueDigest: String?
    let reason: String?
    enum CodingKeys: String, CodingKey {
        case evidenceID = "evidence_id", predicate, truth
        case sampledAtMonotonicNS = "sampled_at_monotonic_ns"
        case workerEpoch = "worker_epoch", processGeneration = "process_generation"
        case targetIdentityDigest = "target_identity_digest", valueDigest = "value_digest", reason
    }
}

struct NativeVerifierResult: Codable, Sendable {
    let result: NativePredicateWaitResult
    let evidence: NativeVerifierEvidence
    enum CodingKeys: String, CodingKey { case result, evidence }
}

struct NativeVerifierResponseEnvelope: Codable, Sendable {
    let schema: String
    let schemaVersion: Int
    let requestID: String
    let result: NativeVerifierResult
    enum CodingKeys: String, CodingKey { case schema, result; case schemaVersion = "schema_version"; case requestID = "request_id" }
    init(requestID: String, result: NativeVerifierResult) {
        schema = "macos.driver.native_verifier_response"; schemaVersion = 2
        self.requestID = String(requestID.prefix(128)); self.result = result
    }
}

/// Performs fresh, bounded AX reads. It never invokes an AX action or writes an attribute.
final class NativeVerifier {
    private let clock: NativeMonotonicClock
    private let pollIntervalNanoseconds: UInt64
    private let wait: (UInt64) -> Void

    init(clock: NativeMonotonicClock = SystemNativeClock(), pollIntervalNanoseconds: UInt64 = 50_000_000,
         wait: @escaping (UInt64) -> Void = { nanoseconds in
             _ = CFRunLoopRunInMode(CFRunLoopMode.defaultMode,
                 min(0.05, Double(nanoseconds) / 1_000_000_000), true)
         }) {
        self.clock = clock
        self.pollIntervalNanoseconds = min(max(1_000_000, pollIntervalNanoseconds), 1_000_000_000)
        self.wait = wait
    }

    func wait(for predicate: NativeVerificationPredicate, target: AXHandle, backend: AXBackend,
              authority: NativeTargetRegistryAuthority, context: AXCallContext,
              container: AXHandle? = nil, targetIdentity: String? = nil,
              validateTarget: (() throws -> Void)? = nil) -> NativeVerifierResult {
        let description = Self.description(predicate)
        let targetDigest = Self.digest(targetIdentity ?? "\(authority.process.bundleID):\(authority.process.pid):\(authority.process.processStartIdentity):\(authority.processGeneration)")
        var lastTruth: NativePredicateTruth = .unknown
        var lastValueDigest: String?
        var reason: String?
        while true {
            do { _ = try context.checkpoint() }
            catch NativeDeadlineError.cancelled {
                return result(.cancelled, predicate: description, truth: lastTruth, authority: authority,
                    targetDigest: targetDigest, valueDigest: lastValueDigest, reason: "cancelled")
            }
            catch {
                return result(.timedOut, predicate: description, truth: lastTruth, authority: authority,
                    targetDigest: targetDigest, valueDigest: lastValueDigest, reason: "deadline")
            }

            do {
                try validateTarget?()
                guard case .value(true) = backend.owns(target, context: context) else {
                    return result(.unknown, predicate: description, truth: .unknown, authority: authority,
                        targetDigest: targetDigest, valueDigest: nil, reason: "stale_predicate_target")
                }
            } catch {
                return result(.unknown, predicate: description, truth: .unknown, authority: authority,
                    targetDigest: targetDigest, valueDigest: nil, reason: "stale_predicate_target")
            }
            let evaluation = evaluate(predicate, target: target, container: container, backend: backend, context: context)
            lastTruth = evaluation.truth
            lastValueDigest = evaluation.valueDigest
            reason = evaluation.reason
            // Reads can consume the last budget or pump an invalidation callback. Recheck
            // authority and budget before publishing any affirmative sample.
            do { _ = try context.checkpoint(); try validateTarget?() }
            catch NativeDeadlineError.cancelled {
                return result(.cancelled, predicate: description, truth: .unknown, authority: authority,
                    targetDigest: targetDigest, valueDigest: nil, reason: "cancelled")
            } catch NativeDeadlineError.expired {
                return result(.timedOut, predicate: description, truth: .unknown, authority: authority,
                    targetDigest: targetDigest, valueDigest: nil, reason: "deadline")
            } catch {
                return result(.unknown, predicate: description, truth: .unknown, authority: authority,
                    targetDigest: targetDigest, valueDigest: nil, reason: "stale_predicate_target")
            }
            if evaluation.truth == .satisfied {
                return result(.satisfied, predicate: description, truth: .satisfied, authority: authority,
                    targetDigest: targetDigest, valueDigest: lastValueDigest, reason: nil)
            }
            if evaluation.truth == .unknown {
                return result(.unknown, predicate: description, truth: .unknown, authority: authority,
                    targetDigest: targetDigest, valueDigest: lastValueDigest, reason: reason ?? "authoritative_read_unavailable")
            }
            do {
                let checkpoint = try context.deadline.checkpoint(cancellation: context.cancellation,
                    expectedGeneration: context.expectedGeneration, token: context.token)
                let duration = min(pollIntervalNanoseconds, checkpoint.remainingNanoseconds)
                guard duration > 0 else { continue }
                wait(duration)
            } catch NativeDeadlineError.cancelled {
                return result(.cancelled, predicate: description, truth: lastTruth, authority: authority,
                    targetDigest: targetDigest, valueDigest: lastValueDigest, reason: "cancelled")
            } catch {
                return result(.timedOut, predicate: description, truth: lastTruth, authority: authority,
                    targetDigest: targetDigest, valueDigest: lastValueDigest, reason: "deadline")
            }
        }
    }

    private func evaluate(_ predicate: NativeVerificationPredicate, target: AXHandle, container: AXHandle?,
                          backend: AXBackend, context: AXCallContext)
        -> (truth: NativePredicateTruth, valueDigest: String?, reason: String?) {
        let attribute: String
        switch predicate {
        case .exists:
            switch backend.owns(target, context: context) {
            case .value(true): return (.satisfied, nil, nil)
            case .value(false): return (.unsatisfied, nil, nil)
            case .absent: return (.unknown, nil, "ownership_read_absent")
            case .failure(let error): return (.unknown, nil, error.kind.rawValue)
            }
        case .enabled: attribute = kAXEnabledAttribute as String
        case .selected: attribute = kAXSelectedAttribute as String
        case .focused: attribute = kAXFocusedAttribute as String
        case .valueEquals, .booleanEquals, .numericEquals: attribute = kAXValueAttribute as String
        case .expectedWindowPresent(let expected):
            guard let container else { return (.unknown, nil, "window_identity_unavailable") }
            switch backend.copyAttribute(kAXTitleAttribute as String, from: container, context: context) {
            case .value(.string(let actual)):
                return (actual == expected ? .satisfied : .unsatisfied, Self.digest(actual), nil)
            case .failure(let error): return (.unknown, nil, error.kind.rawValue)
            default: return (.unknown, nil, "window_title_unavailable")
            }
        case .visibleWithinContainer:
            guard let container,
                  let targetRect = rectangle(target, backend: backend, context: context),
                  let containerRect = rectangle(container, backend: backend, context: context) else {
                return (.unknown, nil, "visibility_geometry_unavailable")
            }
            // Intersect every ancestor viewport up to the exact retained container.
            // A matching title or overlapping unrelated window is never ancestry proof.
            var clipped = targetRect
            var current = target
            var visited: [AXHandle] = []
            for _ in 0..<24 {
                guard case .value(true) = backend.owns(current, context: context) else {
                    return (.unknown, nil, "visibility_stale_ancestor")
                }
                if case .value(true) = backend.isEqual(current, container, context: context) {
                    let visible = clipped.maxX > clipped.minX && clipped.maxY > clipped.minY
                    return (visible ? .satisfied : .unsatisfied,
                        Self.digest("\(clipped.minX),\(clipped.minY),\(clipped.maxX),\(clipped.maxY)"), nil)
                }
                guard !visited.contains(where: { ancestor in
                    if case .value(true) = backend.isEqual(ancestor, current, context: context) { return true }; return false
                }), case .value(.element(let parent)) = backend.copyAttribute(kAXParentAttribute as String, from: current, context: context),
                    let rect = rectangle(parent, backend: backend, context: context) else {
                    return (.unknown, nil, "visibility_ancestry_unavailable")
                }
                visited.append(current)
                clipped = (max(clipped.minX, rect.minX), max(clipped.minY, rect.minY),
                           min(clipped.maxX, rect.maxX), min(clipped.maxY, rect.maxY))
                current = parent
            }
            _ = containerRect
            return (.unknown, nil, "visibility_ancestry_limit")
        }
        switch backend.copyAttribute(attribute, from: target, context: context) {
        case .absent: return (.unknown, nil, "attribute_absent")
        case .failure(let error): return (.unknown, nil, error.kind.rawValue)
        case .value(let value):
            let typed: String
            switch value {
            case .string(let text): typed = "string:\(text)"
            case .boolean(let boolean): typed = "boolean:\(boolean)"
            case .integer(let integer): typed = "integer:\(integer)"
            case .number(let number) where number.isFinite: typed = "number:\(number)"
            default: return (.unknown, nil, "attribute_type_unsupported")
            }
            let truth: Bool
            switch (predicate, value) {
            case (.enabled, .boolean(let actual)), (.selected, .boolean(let actual)), (.focused, .boolean(let actual)):
                truth = actual
            case (.valueEquals(let expected), .string(let actual)): truth = actual.utf16.elementsEqual(expected.utf16)
            case (.booleanEquals(let expected), .boolean(let actual)): truth = actual == expected
            case (.numericEquals(let expected), .number(let actual)) where expected.isFinite: truth = actual == expected
            case (.numericEquals(let expected), .integer(let actual)) where expected.isFinite: truth = Double(actual) == expected
            default: return (.unknown, nil, "attribute_type_mismatch")
            }
            return (truth ? .satisfied : .unsatisfied, Self.digest(typed), nil)
        }
    }

    private func rectangle(_ handle: AXHandle, backend: AXBackend, context: AXCallContext)
        -> (minX: Double, minY: Double, maxX: Double, maxY: Double)? {
        guard case .value(.point(let x, let y)) = backend.copyAttribute(kAXPositionAttribute as String, from: handle, context: context),
              case .value(.size(let width, let height)) = backend.copyAttribute(kAXSizeAttribute as String, from: handle, context: context),
              x.isFinite, y.isFinite, width.isFinite, height.isFinite, width > 0, height > 0, (x + width).isFinite, (y + height).isFinite else { return nil }
        return (x, y, x + width, y + height)
    }

    private func result(_ result: NativePredicateWaitResult, predicate: String, truth: NativePredicateTruth,
                        authority: NativeTargetRegistryAuthority, targetDigest: String,
                        valueDigest: String?, reason: String?) -> NativeVerifierResult {
        NativeVerifierResult(result: result, evidence: NativeVerifierEvidence(
            evidenceID: UUID().uuidString.lowercased(), predicate: predicate, truth: truth,
            sampledAtMonotonicNS: clock.nowNanoseconds, workerEpoch: authority.workerEpoch,
            processGeneration: authority.processGeneration, targetIdentityDigest: targetDigest,
            valueDigest: valueDigest, reason: reason.map { String($0.prefix(128)) }))
    }

    private static func description(_ predicate: NativeVerificationPredicate) -> String {
        switch predicate {
        case .exists: return "exists"
        case .enabled: return "enabled"
        case .selected: return "selected"
        case .focused: return "focused"
        case .valueEquals: return "value_equals"
        case .booleanEquals: return "boolean_equals"
        case .numericEquals: return "numeric_equals"
        case .expectedWindowPresent: return "expected_window_present"
        case .visibleWithinContainer: return "visible_within_container"
        }
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// Internal adapter for a fresh, public receipt inventory. Callers capture the baseline before
/// dispatch and read the complete inventory again under the same retained window/process identity.
/// Private fixture oracle records are never an input to this adapter or the public API.
enum NativePublicReceiptVerifier {
    static func evidence(actionID: String, fingerprint: String, targetIdentity: String,
                         processIdentity: String, workerEpoch: UInt64, evidenceID: String,
                         baseline: [String], observed: [String], cleanup: NativeReconciliationCleanup) throws -> NativeReconciliationEvidence {
        let before = Set(baseline), after = Set(observed)
        guard !actionID.isEmpty, fingerprint.utf8.count == 64, !targetIdentity.isEmpty,
              !processIdentity.isEmpty, workerEpoch > 0, !evidenceID.isEmpty,
              baseline.count <= 4096, observed.count <= 4096,
              before.count == baseline.count, after.count == observed.count,
              before.isSubset(of: after), after.count == before.count + 1,
              let receipt = after.subtracting(before).first,
              (baseline + observed).allSatisfy({ !$0.isEmpty && $0.utf8.count <= 1024 }) else {
            throw DriverError(code: "RECONCILIATION_EVIDENCE_MISMATCH", message: "Public receipt inventory does not prove exactly one new receipt relative to the captured baseline.")
        }
        return NativeReconciliationEvidence(authority: .verifier, actionID: actionID,
            requestFingerprint: fingerprint, targetIdentity: targetIdentity, processIdentity: processIdentity,
            verifierVersion: "native-public-receipt-v1", workerEpoch: workerEpoch, evidenceIDs: [evidenceID],
            state: .satisfied, baselineCounter: UInt64(before.count), observedCounter: UInt64(after.count),
            receiptID: receipt, cleanup: cleanup, provesNoDispatch: false)
    }
}
