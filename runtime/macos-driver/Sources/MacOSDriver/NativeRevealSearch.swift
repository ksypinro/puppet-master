import Foundation

struct NativeViewportObservation: Sendable, Equatable {
    let container: NativeTargetRef
    let processGeneration: String
    let viewportGeneration: UInt64
    let viewportSignature: String
    let visibleTargetKeys: [String]
    let atStart: Bool
    let atEnd: Bool
    let searchTowardEnd: Bool
    var containerWitness: String? = nil
}

enum NativeRevealSearchOutcome: String, Sendable {
    case found, stepRequired = "step_required", edgeReached = "edge_reached"
    case noProgress = "no_progress", repeatedViewport = "repeated_viewport"
    case stepUnconfirmed = "step_unconfirmed"
    case ambiguous, staleContainer = "stale_container", cancelled, deadline, budgetExhausted = "budget_exhausted"
}

struct NativeRevealSearchDecision: Sendable, Equatable {
    let outcome: NativeRevealSearchOutcome
    let stepIndex: Int
    let invalidateReferences: Bool
}

/// State machine for a caller-driven search. It chooses only whether one separately
/// authorized step may be prepared; it never emits or reuses a row reference across steps.
struct NativeRevealSearch {
    let targetKey: String
    let container: NativeTargetRef
    let processGeneration: String
    let deadlineNanoseconds: UInt64
    let maximumSteps: Int
    let noProgressLimit: Int
    let containerWitness: String?
    private(set) var stepsCompleted = 0
    private(set) var consecutiveNoProgress = 0
    private(set) var seenSignatures = Set<String>()
    private(set) var lastViewportGeneration: UInt64?
    private(set) var terminalStepUncertain = false
    private(set) var terminalOutcome: NativeRevealSearchOutcome?
    private(set) var previousSignature: String?

    init(targetKey: String, container: NativeTargetRef, processGeneration: String,
         deadlineNanoseconds: UInt64, maximumSteps: Int, noProgressLimit: Int = 2, containerWitness: String? = nil) throws {
        guard !targetKey.isEmpty, targetKey.utf8.count <= 256,
              !processGeneration.isEmpty, deadlineNanoseconds > 0,
              (1...64).contains(maximumSteps), (1...4).contains(noProgressLimit) else {
            throw NativeScrollPlanError.invalidAmount
        }
        self.targetKey = targetKey; self.container = container; self.processGeneration = processGeneration
        self.deadlineNanoseconds = deadlineNanoseconds; self.maximumSteps = maximumSteps
        self.noProgressLimit = noProgressLimit; self.containerWitness = containerWitness
    }

    mutating func observe(_ viewport: NativeViewportObservation, nowNanoseconds: UInt64,
                          cancelled: Bool) -> NativeRevealSearchDecision {
        if let terminalOutcome { return decision(terminalOutcome) }
        if cancelled { return decision(.cancelled) }
        if nowNanoseconds >= deadlineNanoseconds { return decision(.deadline) }
        guard viewport.container.producerID == container.producerID,
              viewport.container.sessionEpoch == container.sessionEpoch,
              viewport.container.workerEpoch == container.workerEpoch,
              (containerWitness.map { !$0.isEmpty && viewport.containerWitness == $0 } ??
                (viewport.container.windowToken == container.windowToken && viewport.container.elementToken == container.elementToken)),
              viewport.processGeneration == processGeneration,
              viewport.container.processGeneration == processGeneration,
              viewport.container.expiresAtMonotonicNS > nowNanoseconds,
              lastViewportGeneration.map({ viewport.viewportGeneration > $0 }) ?? true,
              !viewport.viewportSignature.isEmpty, viewport.viewportGeneration > 0 else {
            return decision(.staleContainer)
        }
        lastViewportGeneration = viewport.viewportGeneration
        let matches = viewport.visibleTargetKeys.filter { $0 == targetKey }.count
        if matches == 1 { return decision(.found) }
        if matches > 1 { return decision(.ambiguous) }
        if let previousSignature {
            if previousSignature == viewport.viewportSignature { consecutiveNoProgress += 1 }
            else { consecutiveNoProgress = 0 }
        }
        if consecutiveNoProgress >= noProgressLimit { return decision(.noProgress) }
        if previousSignature != viewport.viewportSignature, seenSignatures.contains(viewport.viewportSignature) { return decision(.repeatedViewport) }
        seenSignatures.insert(viewport.viewportSignature)
        previousSignature = viewport.viewportSignature
        if (viewport.searchTowardEnd && viewport.atEnd) || (!viewport.searchTowardEnd && viewport.atStart) {
            return decision(.edgeReached)
        }
        if stepsCompleted >= maximumSteps { return decision(.budgetExhausted) }
        stepsCompleted += 1
        return decision(.stepRequired, invalidate: true)
    }

    private mutating func decision(_ outcome: NativeRevealSearchOutcome, invalidate: Bool = false) -> NativeRevealSearchDecision {
        if outcome != .stepRequired { terminalOutcome = outcome }
        return NativeRevealSearchDecision(outcome: outcome, stepIndex: stepsCompleted, invalidateReferences: invalidate)
    }

    mutating func stop(_ outcome: NativeRevealSearchOutcome, uncertainStep: Bool = false) {
        guard outcome != .stepRequired, terminalOutcome == nil else { return }
        terminalOutcome = outcome
        terminalStepUncertain = uncertainStep
    }
}
