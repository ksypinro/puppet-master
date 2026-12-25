import Foundation
import Security

struct NativeTargetProcessIdentity: Equatable {
    let bundleID: String
    let pid: Int32
    let processStartIdentity: String
    let executableIdentity: String
}

struct NativeTargetRegistryAuthority: Equatable {
    let producerID: String
    let sessionEpoch: String
    let workerEpoch: String
    let processGeneration: String
    let process: NativeTargetProcessIdentity
}

struct NativeTargetAncestry {
    let windowToken: String?
    let parentToken: String?
}

struct NativeVirtualContentIdentity: Equatable {
    let value: String
}

enum NativeTargetRegistryError: Error, Equatable {
    case invalidAuthority, invalidInput, invalidTTL, invalidToken, tokenCollision
    case capacityEvicted, unknownToken, authorityMismatch, processIdentityMismatch
    case staleGeneration, expired, invalidAncestry, parentMismatch, windowMismatch
    case backendOwnershipUnavailable, backendOwnershipFailed, backendNotOwner
    case backendEqualityUnavailable, backendEqualityFailed, backendObjectMismatch
    case virtualContentMismatch
}

/// Worker-serial confined registry. Handles and backend references never leave this instance.
final class NativeTargetRegistry {
    typealias Clock = () -> UInt64
    typealias TokenSource = () throws -> String
    typealias ProcessIdentityProvider = () -> NativeTargetProcessIdentity?

    private struct Entry {
        let handle: AXHandle
        let backend: AXBackend
        let authority: NativeTargetRegistryAuthority
        let windowToken: String
        let parentToken: String?
        let snapshotGeneration: Int
        let subtreeGeneration: Int
        let expiresAt: UInt64
        let virtualContent: NativeVirtualContentIdentity?
    }

    private let clock: Clock
    private let tokenSource: TokenSource
    private let processIdentityProvider: ProcessIdentityProvider
    private let maximumEntries: Int
    private let maximumTTLNanoseconds: UInt64
    private var entries: [String: Entry] = [:]
    private var insertionOrder: [String] = []

    init(maximumEntries: Int = 512, maximumTTLNanoseconds: UInt64 = 60_000_000_000,
         clock: @escaping Clock, tokenSource: @escaping TokenSource = NativeTargetRegistry.randomToken,
         processIdentityProvider: @escaping ProcessIdentityProvider) {
        self.maximumEntries = min(max(1, maximumEntries), 4096)
        self.maximumTTLNanoseconds = min(max(1, maximumTTLNanoseconds), 3_600_000_000_000)
        self.clock = clock; self.tokenSource = tokenSource; self.processIdentityProvider = processIdentityProvider
    }

    @discardableResult
    func registerWindow(_ handle: AXHandle, backend: AXBackend, authority: NativeTargetRegistryAuthority,
                        snapshotGeneration: Int, subtreeGeneration: Int, ttlNanoseconds: UInt64,
                        context: AXCallContext) throws -> String {
        try validate(authority, snapshotGeneration, subtreeGeneration, ttlNanoseconds)
        try requireCurrentProcess(authority.process)
        try requireOwned(handle, backend: backend, context: context)
        let token = try makeToken()
        let expiry = try expiry(ttlNanoseconds)
        entries[token] = Entry(handle: handle, backend: backend, authority: authority, windowToken: token,
                               parentToken: nil, snapshotGeneration: snapshotGeneration,
                               subtreeGeneration: subtreeGeneration, expiresAt: expiry, virtualContent: nil)
        insertionOrder.append(token); evictIfNeeded()
        return token
    }

    @discardableResult
    func registerElement(_ handle: AXHandle, backend: AXBackend, authority: NativeTargetRegistryAuthority,
                         ancestry: NativeTargetAncestry, verifiedWindow: AXHandle, verifiedParent: AXHandle?, snapshotGeneration: Int, subtreeGeneration: Int,
                         ttlNanoseconds: UInt64, context: AXCallContext,
                         virtualContent: NativeVirtualContentIdentity? = nil) throws -> String {
        try validate(authority, snapshotGeneration, subtreeGeneration, ttlNanoseconds)
        try requireCurrentProcess(authority.process)
        guard let windowToken = ancestry.windowToken, let window = entries[windowToken] else { throw NativeTargetRegistryError.invalidAncestry }
        try validateEntry(window, authority: authority, snapshotGeneration: snapshotGeneration,
                          subtreeGeneration: subtreeGeneration, expectedBackend: backend)
        guard window.windowToken == windowToken else { throw NativeTargetRegistryError.windowMismatch }
        var parent: Entry?
        if let parentToken = ancestry.parentToken {
            guard let found = entries[parentToken] else { throw NativeTargetRegistryError.invalidAncestry }
            try validateEntry(found, authority: authority, snapshotGeneration: snapshotGeneration,
                              subtreeGeneration: subtreeGeneration, expectedBackend: backend)
            guard found.windowToken == windowToken else { throw NativeTargetRegistryError.windowMismatch }
            parent = found
        } else if windowToken == "" { throw NativeTargetRegistryError.invalidAncestry }
        try requireOwned(handle, backend: backend, context: context)
        try requireOwned(window.handle, backend: backend, context: context)
        try requireEqual(window.handle, verifiedWindow, backend: backend, context: context)
        let expectedParent = parent?.handle ?? window.handle
        if let parent {
            guard let verifiedParent else { throw NativeTargetRegistryError.invalidAncestry }
            try requireOwned(parent.handle, backend: backend, context: context)
            try requireEqual(expectedParent, verifiedParent, backend: backend, context: context)
        } else if verifiedParent != nil { throw NativeTargetRegistryError.parentMismatch }
        try requireDirectChild(handle, of: expectedParent, backend: backend, context: context)
        let token = try makeToken()
        let expiry = try expiry(ttlNanoseconds)
        entries[token] = Entry(handle: handle, backend: backend, authority: authority, windowToken: windowToken,
                               parentToken: ancestry.parentToken, snapshotGeneration: snapshotGeneration,
                               subtreeGeneration: subtreeGeneration, expiresAt: expiry, virtualContent: virtualContent)
        insertionOrder.append(token); evictIfNeeded()
        return token
    }

    func resolve(_ reference: NativeTargetRef, authority: NativeTargetRegistryAuthority,
                 backend: AXBackend, ancestry: NativeTargetAncestry, verifiedWindow: AXHandle, verifiedParent: AXHandle?, snapshotGeneration: Int,
                 subtreeGeneration: Int, context: AXCallContext,
                 virtualContent: NativeVirtualContentIdentity? = nil) throws -> AXHandle {
        guard validString(reference.producerID), validString(reference.sessionEpoch), validString(reference.workerEpoch),
              validString(reference.processGeneration), validString(reference.windowToken), validString(reference.elementToken),
              reference.snapshotGeneration >= 0, reference.subtreeGeneration >= 0 else { throw NativeTargetRegistryError.invalidInput }
        try requireCurrentProcess(authority.process)
        guard reference.producerID == authority.producerID, reference.sessionEpoch == authority.sessionEpoch,
              reference.workerEpoch == authority.workerEpoch, reference.processGeneration == authority.processGeneration else {
            throw NativeTargetRegistryError.authorityMismatch
        }
        guard reference.snapshotGeneration == snapshotGeneration, reference.subtreeGeneration == subtreeGeneration else { throw NativeTargetRegistryError.staleGeneration }
        guard ancestry.windowToken == reference.windowToken else { throw NativeTargetRegistryError.windowMismatch }
        guard let entry = entries[reference.elementToken] else { throw NativeTargetRegistryError.unknownToken }
        try validateEntry(entry, authority: authority, snapshotGeneration: snapshotGeneration,
                          subtreeGeneration: subtreeGeneration, expectedBackend: backend)
        guard entry.windowToken == reference.windowToken else { throw NativeTargetRegistryError.windowMismatch }
        guard entry.parentToken == ancestry.parentToken else { throw NativeTargetRegistryError.parentMismatch }
        guard entry.expiresAt == reference.expiresAtMonotonicNS else { throw NativeTargetRegistryError.invalidToken }
        guard entry.virtualContent == virtualContent else { throw NativeTargetRegistryError.virtualContentMismatch }
        guard clock() < entry.expiresAt else { throw NativeTargetRegistryError.expired }
        try requireCurrentProcess(authority.process)
        try requireOwned(entry.handle, backend: backend, context: context)
        guard let window = entries[entry.windowToken] else { throw NativeTargetRegistryError.unknownToken }
        try validateEntry(window, authority: authority, snapshotGeneration: snapshotGeneration,
                          subtreeGeneration: subtreeGeneration, expectedBackend: backend)
        try requireOwned(window.handle, backend: backend, context: context)
        try requireEqual(window.handle, verifiedWindow, backend: backend, context: context)
        if let parentToken = entry.parentToken {
            guard let parent = entries[parentToken], ancestry.parentToken == parentToken else { throw NativeTargetRegistryError.parentMismatch }
            try validateEntry(parent, authority: authority, snapshotGeneration: snapshotGeneration,
                              subtreeGeneration: subtreeGeneration, expectedBackend: backend)
            try requireOwned(parent.handle, backend: backend, context: context)
            guard let verifiedParent else { throw NativeTargetRegistryError.invalidAncestry }
            try requireEqual(parent.handle, verifiedParent, backend: backend, context: context)
        } else {
            guard verifiedParent == nil else { throw NativeTargetRegistryError.parentMismatch }
        }
        try requireDirectChild(entry.handle, of: entry.parentToken.flatMap { entries[$0]?.handle } ?? window.handle,
                               backend: backend, context: context)
        return entry.handle
    }

    func reference(for token: String, authority: NativeTargetRegistryAuthority) throws -> NativeTargetRef {
        guard let entry = entries[token] else { throw NativeTargetRegistryError.unknownToken }
        guard entry.authority == authority else { throw NativeTargetRegistryError.authorityMismatch }
        return NativeTargetRef(producerID: authority.producerID, sessionEpoch: authority.sessionEpoch,
                               workerEpoch: authority.workerEpoch, processGeneration: authority.processGeneration,
                               windowToken: entry.windowToken, elementToken: token,
                               snapshotGeneration: entry.snapshotGeneration, subtreeGeneration: entry.subtreeGeneration,
                               expiresAtMonotonicNS: entry.expiresAt)
    }

    /// Invalidates one retained element and, when requested, every registry descendant. The
    /// registry is worker-serial confined, so event callbacks must hop onto that executor first.
    @discardableResult
    func invalidate(elementToken: String, includingDescendants: Bool) -> Int {
        guard let root = entries[elementToken] else { return 0 }
        var invalidated: Set<String> = [elementToken]
        if includingDescendants {
            var changed = true
            while changed {
                changed = false
                for (token, entry) in entries where !invalidated.contains(token) {
                    if let parent = entry.parentToken, invalidated.contains(parent) {
                        invalidated.insert(token); changed = true
                    }
                }
            }
        }
        // Element invalidation never destroys the retained window root unless that was the target.
        if elementToken == root.windowToken { return invalidate(windowToken: elementToken) }
        for token in invalidated { entries.removeValue(forKey: token) }
        insertionOrder.removeAll { invalidated.contains($0) }
        return invalidated.count
    }

    @discardableResult
    func invalidate(windowToken: String) -> Int {
        let invalidated = Set(entries.keys.filter { entries[$0]?.windowToken == windowToken })
        for token in invalidated { entries.removeValue(forKey: token) }
        insertionOrder.removeAll { invalidated.contains($0) }
        return invalidated.count
    }

    @discardableResult
    func invalidateAll() -> Int {
        let count = entries.count
        entries.removeAll(keepingCapacity: true); insertionOrder.removeAll(keepingCapacity: true)
        return count
    }

    func tokens(matching handle: AXHandle, backend: AXBackend, context: AXCallContext) throws -> [String] {
        var matches: [String] = []
        for token in insertionOrder where entries[token] != nil {
            guard let entry = entries[token], entry.backend === backend else { continue }
            try requireOwned(entry.handle, backend: backend, context: context)
            switch backend.isEqual(entry.handle, handle, context: context) {
            case .value(true): matches.append(token)
            case .value(false): continue
            case .absent: throw NativeTargetRegistryError.backendEqualityUnavailable
            case .failure: throw NativeTargetRegistryError.backendEqualityFailed
            }
        }
        return matches
    }

    func parentToken(for token: String) -> String? { entries[token]?.parentToken }

    func windowToken(for token: String) -> String? { entries[token]?.windowToken }

    func retainedHandle(for token: String, authority: NativeTargetRegistryAuthority, backend: AXBackend,
                        snapshotGeneration: Int, subtreeGeneration: Int, context: AXCallContext) throws -> AXHandle {
        let reference = try reference(for: token, authority: authority)
        guard reference.snapshotGeneration == snapshotGeneration, reference.subtreeGeneration == subtreeGeneration else {
            throw NativeTargetRegistryError.staleGeneration
        }
        return try retainedHandle(for: reference, authority: authority, backend: backend, context: context)
    }

    func retainedHandle(for reference: NativeTargetRef, authority: NativeTargetRegistryAuthority,
                        backend: AXBackend, context: AXCallContext) throws -> AXHandle {
        guard reference.producerID == authority.producerID,
              reference.sessionEpoch == authority.sessionEpoch,
              reference.workerEpoch == authority.workerEpoch,
              reference.processGeneration == authority.processGeneration,
              reference.snapshotGeneration >= 0, reference.subtreeGeneration >= 0,
              let entry = entries[reference.elementToken],
              let window = entries[reference.windowToken],
              entry.windowToken == reference.windowToken,
              entry.authority == authority,
              entry.snapshotGeneration == reference.snapshotGeneration,
              entry.subtreeGeneration == reference.subtreeGeneration,
              entry.expiresAt == reference.expiresAtMonotonicNS,
              clock() < entry.expiresAt else { throw NativeTargetRegistryError.staleGeneration }
        try validateEntry(entry, authority: authority, snapshotGeneration: reference.snapshotGeneration,
                          subtreeGeneration: reference.subtreeGeneration, expectedBackend: backend)
        try validateEntry(window, authority: authority, snapshotGeneration: reference.snapshotGeneration,
                          subtreeGeneration: reference.subtreeGeneration, expectedBackend: backend)
        try requireOwned(entry.handle, backend: backend, context: context)
        try requireOwned(window.handle, backend: backend, context: context)
        // Retention proves object identity, not continued membership in the observed window.
        // Revalidate each registered parent edge without path/label re-resolution.
        var currentToken = reference.elementToken
        var visited = Set<String>()
        while currentToken != reference.windowToken {
            _ = try context.checkpoint()
            guard visited.count < 24, visited.insert(currentToken).inserted,
                  let current = entries[currentToken] else { throw NativeTargetRegistryError.invalidAncestry }
            let parentToken = current.parentToken ?? reference.windowToken
            guard let parent = entries[parentToken], parent.windowToken == reference.windowToken else {
                throw NativeTargetRegistryError.parentMismatch
            }
            try validateEntry(parent, authority: authority, snapshotGeneration: reference.snapshotGeneration,
                subtreeGeneration: reference.subtreeGeneration, expectedBackend: backend)
            try requireOwned(parent.handle, backend: backend, context: context)
            try requireDirectChild(current.handle, of: parent.handle, backend: backend, context: context)
            currentToken = parentToken
        }
        return entry.handle
    }

    private func validateEntry(_ entry: Entry, authority: NativeTargetRegistryAuthority, snapshotGeneration: Int,
                               subtreeGeneration: Int, expectedBackend: AXBackend) throws {
        guard entry.authority == authority else { throw NativeTargetRegistryError.authorityMismatch }
        guard entry.snapshotGeneration == snapshotGeneration, entry.subtreeGeneration == subtreeGeneration else { throw NativeTargetRegistryError.staleGeneration }
        guard entry.backend === expectedBackend else { throw NativeTargetRegistryError.backendObjectMismatch }
        guard clock() < entry.expiresAt else { throw NativeTargetRegistryError.expired }
        try requireCurrentProcess(authority.process)
    }
    private func validate(_ authority: NativeTargetRegistryAuthority, _ snapshot: Int, _ subtree: Int, _ ttl: UInt64) throws {
        guard validString(authority.producerID), validString(authority.sessionEpoch), validString(authority.workerEpoch), validString(authority.processGeneration),
              validString(authority.process.bundleID), authority.process.pid > 0, validString(authority.process.processStartIdentity),
              validString(authority.process.executableIdentity), snapshot >= 0, subtree >= 0 else { throw NativeTargetRegistryError.invalidAuthority }
        guard ttl > 0, ttl <= maximumTTLNanoseconds else { throw NativeTargetRegistryError.invalidTTL }
    }
    private func validString(_ value: String) -> Bool { !value.isEmpty && value.utf8.count <= 256 }
    private func requireCurrentProcess(_ expected: NativeTargetProcessIdentity) throws {
        guard let current = processIdentityProvider() else { throw NativeTargetRegistryError.processIdentityMismatch }
        guard current == expected else { throw NativeTargetRegistryError.processIdentityMismatch }
    }
    private func requireOwned(_ handle: AXHandle, backend: AXBackend, context: AXCallContext) throws {
        switch backend.owns(handle, context: context) {
        case .value(true): return
        case .value(false): throw NativeTargetRegistryError.backendNotOwner
        case .absent: throw NativeTargetRegistryError.backendOwnershipUnavailable
        case .failure: throw NativeTargetRegistryError.backendOwnershipFailed
        }
    }
    private func requireEqual(_ lhs: AXHandle, _ rhs: AXHandle, backend: AXBackend, context: AXCallContext) throws {
        switch backend.isEqual(lhs, rhs, context: context) {
        case .value(true): return
        case .value(false): throw NativeTargetRegistryError.backendObjectMismatch
        case .absent: throw NativeTargetRegistryError.backendEqualityUnavailable
        case .failure: throw NativeTargetRegistryError.backendEqualityFailed
        }
    }
    private func requireDirectChild(_ child: AXHandle, of parent: AXHandle, backend: AXBackend, context: AXCallContext) throws {
        let count: Int
        switch backend.childCount(of: parent, context: context) {
        case .value(let value): count = value
        case .absent: throw NativeTargetRegistryError.invalidAncestry
        case .failure: throw NativeTargetRegistryError.backendEqualityFailed
        }
        guard count >= 0, count <= 10_000 else { throw NativeTargetRegistryError.invalidAncestry }
        for index in 0..<count {
            _ = try context.checkpoint()
            let candidate: AXHandle
            switch backend.child(at: index, of: parent, context: context) {
            case .value(let value): candidate = value
            case .absent: throw NativeTargetRegistryError.invalidAncestry
            case .failure: throw NativeTargetRegistryError.backendEqualityFailed
            }
            switch backend.isEqual(candidate, child, context: context) {
            case .value(true): return
            case .value(false): continue
            case .absent: throw NativeTargetRegistryError.backendEqualityUnavailable
            case .failure: throw NativeTargetRegistryError.backendEqualityFailed
            }
        }
        throw NativeTargetRegistryError.invalidAncestry
    }
    private func makeToken() throws -> String {
        let token = try tokenSource()
        guard token.utf8.count >= 32, token.utf8.count <= 128, token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw NativeTargetRegistryError.invalidToken }
        guard entries[token] == nil else { throw NativeTargetRegistryError.tokenCollision }
        return token
    }
    private func expiry(_ ttl: UInt64) throws -> UInt64 {
        let now = clock(); let (value, overflow) = now.addingReportingOverflow(ttl)
        guard !overflow else { throw NativeTargetRegistryError.invalidTTL }; return value
    }
    private func evictIfNeeded() {
        while entries.count > maximumEntries, !insertionOrder.isEmpty {
            let candidate = insertionOrder.first(where: { token in
                guard let entry = entries[token] else { return false }
                return token != entry.windowToken
            }) ?? insertionOrder[0]
            let evictedWindow = entries[candidate].map { $0.windowToken == candidate } ?? false
            let invalidated = evictedWindow
                ? entries.keys.filter { entries[$0]?.windowToken == candidate }
                : [candidate]
            for token in invalidated {
                entries.removeValue(forKey: token)
                insertionOrder.removeAll { $0 == token }
            }
        }
    }
    private static func randomToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw NativeTargetRegistryError.invalidToken }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
