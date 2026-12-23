import ApplicationServices
import Foundation

private final class NativeSnapshotObservationClock: NativeObservationMonotonicClock {
    private let clock: NativeMonotonicClock
    init(_ clock: NativeMonotonicClock) { self.clock = clock }
    var nowNanoseconds: UInt64 { clock.nowNanoseconds }
}

enum NativeAXSnapshotError: Error, Equatable { case invalidLimits, invalidContinuation, registry(NativeTargetRegistryError) }

/// Builds value-only read-only observations while retaining every AXHandle in the worker registry.
/// It never accepts labels or IDs as a substitute for backend object identity.
final class NativeAXSnapshotter {
    private let backend: AXBackend
    private let registry: NativeTargetRegistry
    private let authority: NativeTargetRegistryAuthority
    private let continuationVault: NativeContinuationVault
    private let clock: NativeMonotonicClock
    private let snapshotGeneration: () -> Int
    private let ttlNanoseconds: UInt64
    private let maxPages: Int
    private var remainingSnapshotNodes = 0
    private var remainingSnapshotPages = 0

    init(backend: AXBackend, registry: NativeTargetRegistry, authority: NativeTargetRegistryAuthority,
         snapshotGeneration: @escaping () -> Int, maximumContinuations: Int = 256,
         ttlNanoseconds: UInt64 = 60_000_000_000, maxPages: Int = 1500,
         clock: NativeMonotonicClock = SystemNativeClock()) {
        self.backend = backend; self.registry = registry; self.authority = authority
        self.clock = clock
        self.snapshotGeneration = snapshotGeneration; self.ttlNanoseconds = min(ttlNanoseconds, 3_600_000_000_000)
        self.maxPages = min(max(1, maxPages), 1500)
        continuationVault = NativeContinuationVault(maximumEntries: maximumContinuations,
            clock: NativeSnapshotObservationClock(clock))
    }

    func observe(window: AXHandle, scopeDescription: String, maximumDepth: Int, maximumNodes: Int,
                 pageSize: Int, includeValues: Bool, context: AXCallContext) throws -> NativeObservation {
        guard (1...24).contains(maximumDepth), (1...1500).contains(maximumNodes), (1...128).contains(pageSize),
              ttlNanoseconds > 0 else { throw NativeAXSnapshotError.invalidLimits }
        let generation = snapshotGeneration()
        guard generation >= 0 else { throw NativeAXSnapshotError.invalidLimits }
        let windowToken: String
        do { windowToken = try registry.registerWindow(window, backend: backend, authority: authority,
            snapshotGeneration: generation, subtreeGeneration: 0, ttlNanoseconds: ttlNanoseconds, context: context) }
        catch let error as NativeTargetRegistryError { throw NativeAXSnapshotError.registry(error) }
        var nodes: [NativeObservedNode] = []
        var failures: [NativeObservationFailure] = []
        var truncations = Set<String>()
        var pages = 0
        var ordinal = 0
        let root = observeNode(window, token: windowToken, rootWindow: window, parent: nil,
            generation: generation, maximumDepth: maximumDepth, maximumNodes: maximumNodes, pageSize: pageSize,
            includeValues: includeValues, depth: 0, context: context,
            nodes: &nodes, failures: &failures, truncations: &truncations,
            pages: &pages, ordinal: &ordinal, windowToken: windowToken)
        if let root { nodes.insert(root, at: 0) }
        else { truncations.insert("root_unavailable") }
        if nodes.contains(where: { $0.attributes.contains(where: { $0.availability == .failed }) }) {
            truncations.insert("attribute_read_failure")
        }
        if !failures.isEmpty, truncations.isEmpty { truncations.insert("read_failure") }
        let verdict: NativeCoverageVerdict = truncations.isEmpty ? .unique : .incomplete
        remainingSnapshotNodes = max(0, maximumNodes - nodes.count)
        remainingSnapshotPages = max(0, maxPages - pages)
        return NativeObservation(generation: generation,
            scope: NativeObservationScope(description: scopeDescription, maximumDepth: maximumDepth,
                maximumNodes: maximumNodes, maximumPages: maxPages, pageSize: pageSize),
            nodes: nodes, coverage: NativeObservationCoverage(verdict: verdict, visitedNodes: nodes.count,
                truncationReasons: Array(truncations).sorted(), failures: failures))
    }

    func expand(_ payload: NativeExpandPayload, includeValues: Bool,
                context: AXCallContext) throws -> NativeObservation {
        let scope = continuationScope
        let grant: NativeContinuationGrant
        do { grant = try continuationVault.consume(payload.continuationToken, scope: scope, requestedPageSize: payload.limit) }
        catch { throw NativeAXSnapshotError.invalidContinuation }
        let generation = Int(grant.generation)
        let parentHandle: AXHandle
        do { parentHandle = try registry.retainedHandle(for: grant.parentToken, authority: authority, backend: backend,
            snapshotGeneration: generation, subtreeGeneration: 0, context: context) }
        catch let error as NativeTargetRegistryError { throw NativeAXSnapshotError.registry(error) }
        guard let windowToken = registry.windowToken(for: grant.parentToken), let window = try? registry.retainedHandle(
            for: windowToken, authority: authority, backend: backend, snapshotGeneration: generation, subtreeGeneration: 0, context: context) else {
            throw NativeAXSnapshotError.invalidContinuation
        }
        var nodes: [NativeObservedNode] = []
        var failures: [NativeObservationFailure] = []
        var reasons = Set<String>()
        let count = readChildCount(parentHandle, context: context, ordinal: 0, failures: &failures)
        guard let count else { throw NativeAXSnapshotError.invalidContinuation }
        let (requestedEnd, overflow) = grant.offset.addingReportingOverflow(grant.pageSize)
        guard !overflow else { throw NativeAXSnapshotError.invalidContinuation }
        let end = min(count, requestedEnd)
        let reservedNodes = max(0, end - min(grant.offset, end))
        guard remainingSnapshotPages > 0, remainingSnapshotNodes >= reservedNodes else {
            throw NativeAXSnapshotError.invalidContinuation
        }
        remainingSnapshotNodes -= reservedNodes
        remainingSnapshotPages -= 1
        if grant.offset < end {
            for index in grant.offset..<end {
                guard (try? context.checkpoint()) != nil else { reasons.insert("deadline_or_cancelled"); break }
                guard case .value(let child) = backend.child(at: index, of: parentHandle, context: context) else {
                    failures.append(.init(context: "child_read", kind: "unavailable", nodeOrdinal: nodes.count, childIndex: index)); continue
                }
                let token: String
                do { token = try registry.registerElement(child, backend: backend, authority: authority,
                    ancestry: .init(windowToken: windowToken, parentToken: grant.parentToken), verifiedWindow: window,
                    verifiedParent: parentHandle, snapshotGeneration: generation, subtreeGeneration: 0,
                    ttlNanoseconds: ttlNanoseconds, context: context) }
                catch let error as NativeTargetRegistryError {
                    failures.append(.init(context: "target_registration", kind: String(describing: error), nodeOrdinal: nodes.count, childIndex: index)); continue
                }
                let childCount = readChildCount(child, context: context, ordinal: nodes.count, failures: &failures)
                let childContinuation = try issueContinuationIfNeeded(parentToken: token, generation: grant.generation,
                    offset: 0, pageSize: min(grant.pageSize, max(1, childCount ?? 0)),
                    nodesRemaining: remainingSnapshotNodes, pagesRemaining: remainingSnapshotPages,
                    deadline: grant.deadlineNanoseconds)
                if let node = makeNode(child, token: token, generation: generation, includeValues: includeValues,
                                       childCount: childCount, continuationToken: childContinuation, context: context) { nodes.append(node) }
            }
        }
        let next = try issueNextIfNeeded(parentToken: grant.parentToken, parentHandle: parentHandle,
            childCount: count, end: end, grant: grant,
            nodesRemaining: min(grant.remainingNodes, remainingSnapshotNodes),
            pagesRemaining: min(grant.remainingPages, remainingSnapshotPages))
        let parentNode = makeNode(parentHandle, token: grant.parentToken, generation: generation, includeValues: includeValues,
            childCount: count, continuationToken: next, context: context)
        if let parentNode { nodes.insert(parentNode, at: 0) }
        if nodes.contains(where: { $0.attributes.contains(where: { $0.availability == .failed }) }) {
            reasons.insert("attribute_read_failure")
        }
        if !failures.isEmpty { reasons.insert("read_failure") }
        return NativeObservation(generation: generation,
            scope: NativeObservationScope(description: "continuation", maximumDepth: 1, maximumNodes: min(1500, payload.limit + 1), maximumPages: maxPages, pageSize: payload.limit),
            nodes: nodes, coverage: NativeObservationCoverage(verdict: reasons.isEmpty ? .unique : .incomplete,
                visitedNodes: nodes.count, truncationReasons: Array(reasons), failures: failures))
    }

    private var continuationScope: NativeContinuationScope {
        NativeContinuationScope(value: [authority.producerID, authority.sessionEpoch, authority.workerEpoch,
            authority.processGeneration, String(authority.process.pid), authority.process.processStartIdentity].joined(separator: ":"))
    }

    private func observeNode(_ handle: AXHandle, token: String, rootWindow: AXHandle, parent: String?,
                             generation: Int, maximumDepth: Int, maximumNodes: Int, pageSize: Int,
                             includeValues: Bool, depth: Int, context: AXCallContext,
                             nodes: inout [NativeObservedNode],
                             failures: inout [NativeObservationFailure], truncations: inout Set<String>,
                             pages: inout Int, ordinal: inout Int, windowToken: String) -> NativeObservedNode? {
        guard (try? context.checkpoint()) != nil else { truncations.insert("deadline_or_cancelled"); return nil }
        let childCount = readChildCount(handle, context: context, ordinal: ordinal, failures: &failures)
        if childCount == nil { truncations.insert("child_count_failure") }
        let node = makeNode(handle, token: token, generation: generation, includeValues: includeValues,
                            childCount: childCount, continuationToken: nil, context: context)
        guard let node else { truncations.insert("node_read_failure"); return nil }
        ordinal += 1
        guard let childCount else { return node }
        if depth >= maximumDepth {
            guard childCount > 0 else { return node }
            truncations.insert("depth_limit")
            let continuation = try? issueContinuationIfNeeded(parentToken: token, generation: UInt64(generation),
                offset: 0, pageSize: pageSize, nodesRemaining: max(0, maximumNodes - ordinal),
                pagesRemaining: max(0, maxPages - pages), deadline: context.deadline.expiresAtNanoseconds)
            return NativeObservedNode(token: node.token, role: node.role, attributes: node.attributes, actions: node.actions,
                childCount: node.childCount, continuationToken: continuation, ref: node.ref, parentToken: node.parentToken)
        }
        guard childCount > 0 else {
            return node
        }
        var offset = 0
        while offset < childCount {
            guard ordinal < maximumNodes else { truncations.insert("node_limit"); break }
            guard pages < maxPages else { truncations.insert("page_limit"); break }
            pages += 1
            let batch = min(pageSize, childCount - offset, maximumNodes - ordinal)
            guard batch > 0 else { truncations.insert("node_limit"); break }
            for index in offset..<(offset + batch) {
                guard (try? context.checkpoint()) != nil else { truncations.insert("deadline_or_cancelled"); break }
                guard case .value(let child) = backend.child(at: index, of: handle, context: context) else {
                    failures.append(.init(context: "child_read", kind: "unavailable", nodeOrdinal: ordinal, childIndex: index)); truncations.insert("child_read_failure"); continue
                }
                let childToken: String
                do { childToken = try registry.registerElement(child, backend: backend, authority: authority,
                    ancestry: .init(windowToken: windowToken, parentToken: token), verifiedWindow: rootWindow,
                    verifiedParent: handle, snapshotGeneration: generation, subtreeGeneration: 0,
                    ttlNanoseconds: ttlNanoseconds, context: context) }
                catch let error as NativeTargetRegistryError {
                    failures.append(.init(context: "target_registration", kind: String(describing: error), nodeOrdinal: ordinal, childIndex: index)); truncations.insert("identity_unavailable"); continue
                } catch {
                    failures.append(.init(context: "target_registration", kind: "failed", nodeOrdinal: ordinal, childIndex: index)); truncations.insert("identity_unavailable"); continue
                }
                if let childNode = observeNode(child, token: childToken, rootWindow: rootWindow, parent: token,
                    generation: generation, maximumDepth: maximumDepth, maximumNodes: maximumNodes, pageSize: pageSize,
                    includeValues: includeValues, depth: depth + 1, context: context,
                    nodes: &nodes, failures: &failures, truncations: &truncations,
                    pages: &pages, ordinal: &ordinal, windowToken: windowToken) { nodes.append(childNode) }
            }
            offset += batch
        }
        if offset < childCount {
            do {
                let next = try issueContinuationIfNeeded(parentToken: token, generation: UInt64(generation),
                    offset: offset, pageSize: pageSize, nodesRemaining: maximumNodes - ordinal,
                    pagesRemaining: maxPages - pages, deadline: context.deadline.expiresAtNanoseconds)
                let replacement = NativeObservedNode(token: node.token, role: node.role, attributes: node.attributes,
                    actions: node.actions, childCount: node.childCount, continuationToken: next, ref: node.ref, parentToken: node.parentToken)
                return replacement
            } catch { truncations.insert("continuation_unavailable") }
        }
        return node
    }

    private func makeNode(_ handle: AXHandle, token: String, generation: Int, includeValues: Bool,
                          childCount: Int?, continuationToken: String?, context: AXCallContext) -> NativeObservedNode? {
        var observations: [NativeAttributeObservation] = []
        let documentWindow = (backend as? SystemAXBackend)?.documentEditorProcess?.bundleID == "com.apple.TextEdit"
            && readString("AXRole", handle: handle, context: context) == "AXWindow"
        let names = [kAXRoleAttribute as String, kAXSubroleAttribute as String, kAXTitleAttribute as String,
            kAXDescriptionAttribute as String, kAXIdentifierAttribute as String, kAXHelpAttribute as String,
            kAXEnabledAttribute as String, kAXFocusedAttribute as String, kAXPositionAttribute as String,
            kAXSizeAttribute as String, kAXSelectedTextRangeAttribute as String] + (documentWindow ? ["AXDocument", "AXEdited"] : []) + (includeValues ? [kAXValueAttribute as String] : [])
        let secure = readString(kAXSubroleAttribute as String, handle: handle, context: context) == (kAXSecureTextFieldSubrole as String)
        for name in names {
            if name == kAXSubroleAttribute as String { continue }
            // This diagnostic is known to fail for the scoped TextEdit editor.
            // Mark it omitted explicitly; never turn an AX failure into success.
            if name == "AXDescription", let system = backend as? SystemAXBackend,
               system.isDocumentEditor(handle, context: context) {
                observations.append(NativeAttributeObservation(name: name, availability: .omitted))
                continue
            }
            let read = backend.copyAttribute(name, from: handle, context: context)
            switch read {
            case .value(let value):
                observations.append(NativeAttributeObservation(name: name, availability: .available,
                    value: nativeValue(value), settable: nil, secure: secure && name == (kAXValueAttribute as String)))
            case .absent: observations.append(NativeAttributeObservation(name: name, availability: secure && name == (kAXValueAttribute as String) ? .redacted : .absent))
            case .failure(let error): observations.append(NativeAttributeObservation(name: name, availability: error.kind == .unsupported ? .unsupported : .failed,
                failure: .init(context: error.context.rawValue, kind: error.kind.rawValue, nativeCode: error.nativeCode),
                secure: secure && name == (kAXValueAttribute as String)))
            }
        }
        let role = readString(kAXRoleAttribute as String, handle: handle, context: context)
        let actions: [String]
        switch backend.actionNames(of: handle, context: context) { case .value(let names): actions = names; case .absent: actions = []; case .failure: actions = [] }
        let ref = try? registry.reference(for: token, authority: authority)
        return NativeObservedNode(token: token, role: role, attributes: observations, actions: actions,
                                  childCount: childCount, continuationToken: continuationToken, ref: ref, parentToken: registry.parentToken(for: token))
    }

    private func readString(_ name: String, handle: AXHandle, context: AXCallContext) -> String? {
        guard case .value(.string(let value)) = backend.copyAttribute(name, from: handle, context: context) else { return nil }
        return value
    }
    private func readChildCount(_ handle: AXHandle, context: AXCallContext, ordinal: Int,
                                failures: inout [NativeObservationFailure]) -> Int? {
        switch backend.childCount(of: handle, context: context) {
        case .value(let count) where count >= 0: return count
        case .value: failures.append(.init(context: "child_count", kind: "invalid_count", nodeOrdinal: ordinal)); return nil
        case .absent: failures.append(.init(context: "child_count", kind: "absent", nodeOrdinal: ordinal)); return nil
        case .failure(let error): failures.append(.init(context: error.context.rawValue, kind: error.kind.rawValue, nativeCode: error.nativeCode, nodeOrdinal: ordinal)); return nil
        }
    }
    private func nativeValue(_ value: AXAttributeValue) -> NativeObservationValue? {
        switch value {
        case .string(let v): return .string(v)
        case .boolean(let v): return .boolean(v)
        case .integer(let v): return .integer(v)
        case .number(let v) where v.isFinite: return .number(v)
        case .point(let x, let y) where x.isFinite && y.isFinite: return .point(x: x, y: y)
        case .size(let w, let h) where w.isFinite && h.isFinite: return .size(width: w, height: h)
        case .range(let location, let length) where location >= 0 && length >= 0: return .range(location: location, length: length)
        default: return nil
        }
    }

    private func issueNextIfNeeded(parentToken: String, parentHandle: AXHandle, childCount: Int, end: Int,
                                   grant: NativeContinuationGrant, nodesRemaining: Int, pagesRemaining: Int) throws -> String? {
        guard end < childCount else { return nil }
        guard nodesRemaining > 0, pagesRemaining > 0 else { return nil }
        return try issueContinuationIfNeeded(parentToken: parentToken, generation: grant.generation, offset: end,
            pageSize: grant.pageSize, nodesRemaining: nodesRemaining, pagesRemaining: pagesRemaining,
            deadline: grant.deadlineNanoseconds)
    }

    private func issueContinuationIfNeeded(parentToken: String, generation: UInt64, offset: Int, pageSize: Int,
                                          nodesRemaining: Int, pagesRemaining: Int, deadline: UInt64) throws -> String? {
        guard nodesRemaining > 0, pagesRemaining > 0, pageSize > 0 else { return nil }
        let now = clock.nowNanoseconds
        guard now < deadline else { return nil }
        let expiry = min(ttlNanoseconds, deadline - now)
        return try continuationVault.issue(scope: continuationScope, generation: generation, parentToken: parentToken,
            offset: offset, pageSize: pageSize, remainingNodes: nodesRemaining, remainingPages: pagesRemaining,
            deadlineNanoseconds: deadline, ttlNanoseconds: max(1, expiry))
    }
}
