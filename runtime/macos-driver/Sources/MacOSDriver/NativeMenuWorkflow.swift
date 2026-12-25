import Foundation

struct NativeMenuWorkflowStep: Sendable, Equatable {
    let expectedMenuChain: String
    var itemReference: NativeTargetRef? = nil
    let commandIdentity: String
}

struct NativeMenuItemEvidence: Sendable, Equatable {
    let menuChain: String
    let itemReference: NativeTargetRef
    let commandIdentity: String
    let enabled: Bool
}

protocol NativeMenuWorkflowDriver {
    func currentMenuChain() throws -> String?
    func resolveUniqueItem(_ step: NativeMenuWorkflowStep) throws -> [NativeMenuItemEvidence]
    func pressOnce(_ item: NativeMenuItemEvidence) throws -> NativeDispatch
}

struct NativeMenuWorkflowResult: Sendable, Equatable {
    let dispatch: NativeDispatch
    let completedSteps: Int
    let stoppedBy: String?
    let currentMenuChain: String?
}

/// Each menu action resolves against a fresh current chain and is attempted at most once.
/// The adapter is worker-owned; this executor neither activates apps nor guesses titles.
enum NativeMenuWorkflow {
    static func confirmedDispatch(_ report: NativeAXActionReport) -> NativeDispatch {
        if report.dispatch == .dispatched, report.outcome == .completed,
           report.cleanup == .notRequired, report.emittedUnits == 1 { return .dispatched }
        if report.dispatch == .notDispatched, report.emittedUnits == 0,
           report.outcome != .unknown, [.complete, .notRequired].contains(report.cleanup) { return .notDispatched }
        return .unknown
    }

    static func execute(steps: [NativeMenuWorkflowStep], deadlineNanoseconds: UInt64,
                        cancellation: NativeCancellationToken,
                        driver: NativeMenuWorkflowDriver,
                        clock: () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }) -> NativeMenuWorkflowResult {
        guard !steps.isEmpty, steps.count <= 16 else {
            return NativeMenuWorkflowResult(dispatch: .notDispatched, completedSteps: 0,
                stoppedBy: "invalid_step_count", currentMenuChain: nil)
        }
        var chain: String?
        var completed = 0
        for step in steps {
            if cancellation.isCancelled {
                return NativeMenuWorkflowResult(dispatch: completed == 0 ? .notDispatched : .mayHaveDispatched,
                    completedSteps: completed, stoppedBy: "cancelled", currentMenuChain: chain)
            }
            if clock() >= deadlineNanoseconds {
                return NativeMenuWorkflowResult(dispatch: completed == 0 ? .notDispatched : .mayHaveDispatched,
                    completedSteps: completed, stoppedBy: "deadline", currentMenuChain: chain)
            }
            do { chain = try driver.currentMenuChain() }
            catch {
                return NativeMenuWorkflowResult(dispatch: completed == 0 ? .notDispatched : .unknown,
                    completedSteps: completed, stoppedBy: "menu_context_unknown", currentMenuChain: chain)
            }
            guard chain == step.expectedMenuChain else {
                return NativeMenuWorkflowResult(dispatch: completed == 0 ? .notDispatched : .mayHaveDispatched,
                    completedSteps: completed, stoppedBy: "menu_chain_changed", currentMenuChain: chain)
            }
            let matches: [NativeMenuItemEvidence]
            do { matches = try driver.resolveUniqueItem(step) }
            catch {
                return NativeMenuWorkflowResult(dispatch: completed == 0 ? .notDispatched : .unknown,
                    completedSteps: completed, stoppedBy: "item_resolution_unknown", currentMenuChain: chain)
            }
            guard matches.count == 1, let item = matches.first,
                  item.menuChain == step.expectedMenuChain,
                  step.itemReference.map({ item.itemReference == $0 }) ?? true,
                  item.commandIdentity == step.commandIdentity, item.enabled else {
                return NativeMenuWorkflowResult(dispatch: completed == 0 ? .notDispatched : .mayHaveDispatched,
                    completedSteps: completed, stoppedBy: matches.count > 1 ? "ambiguous_item" : "item_unavailable", currentMenuChain: chain)
            }
            if cancellation.isCancelled || clock() >= deadlineNanoseconds {
                return NativeMenuWorkflowResult(dispatch: completed == 0 ? .notDispatched : .mayHaveDispatched,
                    completedSteps: completed, stoppedBy: "cancelled_or_expired", currentMenuChain: chain)
            }
            do {
                guard try driver.currentMenuChain() == step.expectedMenuChain else {
                    return NativeMenuWorkflowResult(dispatch: completed == 0 ? .notDispatched : .mayHaveDispatched,
                        completedSteps: completed, stoppedBy: "menu_chain_changed", currentMenuChain: chain)
                }
            } catch {
                return NativeMenuWorkflowResult(dispatch: completed == 0 ? .notDispatched : .unknown,
                    completedSteps: completed, stoppedBy: "menu_context_unknown", currentMenuChain: chain)
            }
            // The final chain read can block or deliver cancellation. Recheck before dispatch.
            if cancellation.isCancelled || clock() >= deadlineNanoseconds {
                return NativeMenuWorkflowResult(dispatch: completed == 0 ? .notDispatched : .mayHaveDispatched,
                    completedSteps: completed, stoppedBy: "cancelled_or_expired", currentMenuChain: chain)
            }
            let result: NativeDispatch
            do { result = try driver.pressOnce(item) }
            catch {
                return NativeMenuWorkflowResult(dispatch: .unknown, completedSteps: completed,
                    stoppedBy: "press_result_unknown", currentMenuChain: chain)
            }
            guard result == .dispatched else {
                return NativeMenuWorkflowResult(dispatch: completed > 0 && result == .notDispatched ? .mayHaveDispatched : result, completedSteps: completed,
                    stoppedBy: "press_not_confirmed", currentMenuChain: chain)
            }
            completed += 1
        }
        do { chain = try driver.currentMenuChain() }
        catch {
            return NativeMenuWorkflowResult(dispatch: .dispatched, completedSteps: completed,
                stoppedBy: "post_menu_state_unknown", currentMenuChain: nil)
        }
        return NativeMenuWorkflowResult(dispatch: .dispatched, completedSteps: completed,
            stoppedBy: nil, currentMenuChain: chain)
    }
}
