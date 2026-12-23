import Foundation

enum AXTraversalVerdict: Equatable { case unique, ambiguous, notFoundComplete, incomplete }

enum AXTraversalTruncation: String, Equatable {
    case depthLimit, nodeLimit, deadline, cancelled, pageLimit, childCountFailure, childReadFailure
    case ownershipFailure, identityComparisonFailure, invalidChildCount, invalidBounds
}

struct AXTraversalScope: Equatable {
    let description: String
    let maximumDepth: Int
    let maximumUniqueNodes: Int
    let pageSize: Int
    let maximumPages: Int
}

struct AXTraversalFailureEvidence: Equatable {
    let context: AXFailureContext
    let kind: AXFailureKind
    let nativeCode: Int32?
    let nodeOrdinal: Int
    let childIndex: Int?
}

struct AXTraversalResult {
    let verdict: AXTraversalVerdict
    let scope: AXTraversalScope
    let visitedCount: Int
    let matches: [AXHandle]
    let truncationReasons: Set<AXTraversalTruncation>
    let failedReads: [AXTraversalFailureEvidence]
    /// Reserved for B04. B03 never issues resumable authority.
    let continuationToken: String? = nil
}

struct AXTraversalLimits {
    var maximumDepth = 24
    var maximumUniqueNodes = 1_500
    var pageSize = 128
    var maximumPages = 1_500
    var deadlineNanoseconds: UInt64 = 5_000_000_000
    var perCallCapNanoseconds: UInt64 = 250_000_000
}

    /// Bounded complete-scope resolver. The predicate is evaluated once per unique,
    /// owned node and receives the same budgeted context as traversal reads.
final class AXTraversalResolver {
    private struct Entry { let handle: AXHandle; let depth: Int }

    private let backend: AXBackend
    private let limits: AXTraversalLimits

    init(backend: AXBackend, limits: AXTraversalLimits = AXTraversalLimits()) {
        self.backend = backend; self.limits = limits
    }

    func resolve(root: AXHandle, scopeDescription: String, parentContext: AXCallContext,
                 matching predicate: (AXHandle, AXCallContext) -> Bool) -> AXTraversalResult {
        let scope = AXTraversalScope(description: scopeDescription, maximumDepth: limits.maximumDepth,
                                     maximumUniqueNodes: limits.maximumUniqueNodes, pageSize: limits.pageSize,
                                     maximumPages: limits.maximumPages)
        guard limits.maximumDepth >= 0, limits.maximumUniqueNodes > 0, limits.pageSize > 0,
              limits.maximumPages > 0, limits.deadlineNanoseconds > 0, limits.perCallCapNanoseconds > 0,
              parentContext.perCallCapNanoseconds > 0 else {
            return result(.incomplete, scope, 0, [], [.invalidBounds], [])
        }
        let deadline: NativeDeadline
        do { deadline = try parentContext.deadline.child(nanoseconds: limits.deadlineNanoseconds) }
        catch let error as NativeDeadlineError {
            return result(.incomplete, scope, 0, [], [error == .cancelled ? .cancelled : .deadline], [])
        } catch { return result(.incomplete, scope, 0, [], [.deadline], []) }
        let context = AXCallContext(deadline: deadline, cancellation: parentContext.cancellation,
                                    expectedGeneration: parentContext.expectedGeneration, token: parentContext.token,
                                    perCallCapNanoseconds: min(limits.perCallCapNanoseconds, parentContext.perCallCapNanoseconds))
        var queue: [Entry] = [Entry(handle: root, depth: 0)]
        var cursor = 0
        var visited: [AXHandle] = []
        var matches: [AXHandle] = []
        var reasons = Set<AXTraversalTruncation>()
        var failures: [AXTraversalFailureEvidence] = []
        var pages = 0

        func fail(_ reason: AXTraversalTruncation, _ failure: AXFailure? = nil, _ ordinal: Int, _ index: Int? = nil) {
            reasons.insert(reason)
            if let failure { failures.append(.init(context: failure.context, kind: failure.kind, nativeCode: failure.nativeCode, nodeOrdinal: ordinal, childIndex: index)) }
        }
        func checkpoint() -> Bool {
            do { _ = try context.checkpoint(); return true }
            catch let error as NativeDeadlineError { reasons.insert(error == .cancelled ? .cancelled : .deadline); return false }
            catch { reasons.insert(.deadline); return false }
        }
        func same(_ a: AXHandle, _ b: AXHandle, _ ordinal: Int) -> Bool? {
            switch backend.isEqual(a, b, context: context) {
            case .value(let equal): return equal
            case .absent: fail(.identityComparisonFailure, nil, ordinal); return nil
            case .failure(let f): fail(.identityComparisonFailure, f, ordinal); return nil
            }
        }

        guard checkpoint() else { return result(.incomplete, scope, 0, [], reasons, failures) }
        switch backend.owns(root, context: context) {
        case .value(true): break
        case .value(false): fail(.ownershipFailure, nil, 0, nil); return result(.incomplete, scope, 0, [], reasons, failures)
        case .absent: fail(.ownershipFailure, nil, 0, nil); return result(.incomplete, scope, 0, [], reasons, failures)
        case .failure(let f): fail(.ownershipFailure, f, 0, nil); return result(.incomplete, scope, 0, [], reasons, failures)
        }

        while cursor < queue.count {
            guard checkpoint() else { break }
            let current = queue[cursor]; cursor += 1
            switch backend.owns(current.handle, context: context) {
            case .value(true): break
            case .value(false): fail(.ownershipFailure, nil, visited.count, nil); continue
            case .absent: fail(.ownershipFailure, nil, visited.count, nil); continue
            case .failure(let f): fail(.ownershipFailure, f, visited.count, nil); continue
            }
            var duplicate = false
            var identityUnknown = false
            for prior in visited {
                guard let equal = same(current.handle, prior, visited.count) else { identityUnknown = true; break }
                if equal { duplicate = true; break }
            }
            if duplicate { continue }
            if identityUnknown { continue }
            guard visited.count < limits.maximumUniqueNodes else { fail(.nodeLimit, nil, visited.count, nil); break }
            visited.append(current.handle)
            if predicate(current.handle, context) {
                matches.append(current.handle)
                if matches.count >= 2 { return result(.ambiguous, scope, visited.count, matches, reasons, failures) }
            }
            if current.depth >= limits.maximumDepth {
                // Check whether a branch exists; count errors remain incomplete.
                switch backend.childCount(of: current.handle, context: context) {
                case .value(let count): if count > 0 { fail(.depthLimit, nil, visited.count, nil) }
                case .absent: fail(.childCountFailure, nil, visited.count, nil)
                case .failure(let f): fail(.childCountFailure, f, visited.count, nil)
                }
                continue
            }
            let count: Int
            switch backend.childCount(of: current.handle, context: context) {
            case .value(let value) where value >= 0: count = value
            case .value: fail(.invalidChildCount, nil, visited.count, nil); continue
            case .absent: fail(.childCountFailure, nil, visited.count, nil); continue
            case .failure(let f): fail(.childCountFailure, f, visited.count, nil); continue
            }
            var start = 0
            while start < count {
                guard checkpoint() else { break }
                guard pages < limits.maximumPages else { fail(.pageLimit, nil, visited.count, start); break }
                pages += 1
                let (pageEnd, overflow) = start.addingReportingOverflow(limits.pageSize)
                let end = overflow ? count : min(count, pageEnd)
                for index in start..<end {
                    guard checkpoint() else { break }
                    switch backend.child(at: index, of: current.handle, context: context) {
                    case .value(let child): queue.append(Entry(handle: child, depth: current.depth + 1))
                    case .absent: fail(.childReadFailure, nil, visited.count, index)
                    case .failure(let f): fail(.childReadFailure, f, visited.count, index)
                    }
                }
                if reasons.contains(.deadline) || reasons.contains(.cancelled) { break }
                start = end
            }
        }
        // The budget is only exhausted if there is still a queued candidate after
        // the last permitted unique node; cycles/duplicates at the boundary are safe.
        if visited.count >= limits.maximumUniqueNodes && cursor < queue.count && !reasons.contains(.nodeLimit) {
            fail(.nodeLimit, nil, visited.count, nil)
        }
        let verdict: AXTraversalVerdict = reasons.isEmpty ? (matches.count == 1 ? .unique : .notFoundComplete) : .incomplete
        return result(verdict, scope, visited.count, matches, reasons, failures)
    }

    private func result(_ verdict: AXTraversalVerdict, _ scope: AXTraversalScope, _ visited: Int, _ matches: [AXHandle],
                        _ reasons: Set<AXTraversalTruncation>, _ failures: [AXTraversalFailureEvidence]) -> AXTraversalResult {
        AXTraversalResult(verdict: verdict, scope: scope, visitedCount: visited, matches: matches,
                          truncationReasons: reasons, failedReads: failures)
    }
}
