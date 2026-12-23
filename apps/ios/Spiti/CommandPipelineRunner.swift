import Foundation
import SpitiPluginKit

@MainActor
final class CommandPipelineExecution: Equatable {
    let snapshot: CommandPipelineRunner.SnapshotContext
    let creationDirectory: String?
    private var rollbackActions: [@MainActor () -> Void] = []

    init(snapshot: CommandPipelineRunner.SnapshotContext, creationDirectory: String? = nil) {
        self.snapshot = snapshot
        self.creationDirectory = creationDirectory
    }

    nonisolated static func == (lhs: CommandPipelineExecution, rhs: CommandPipelineExecution) -> Bool {
        lhs === rhs
    }

    func onFailure(_ action: @escaping @MainActor () -> Void) {
        rollbackActions.append(action)
    }

    func rollback() {
        for action in rollbackActions.reversed() {
            action()
        }
        rollbackActions.removeAll()
    }
}

/// Pure, headless sequential executor for `[CommandPipelineStep]`.
///
/// Guarantees:
/// - Snapshots `(logicalPath, selection, invocationContext)` once BEFORE Step 0 so a pane-opening
///   step cannot clobber the active note context for downstream steps.
/// - Fails cleanly if any `.ask` parameter was not provided up-front.
/// - Short-circuits immediately on `.failed` or `.unavailable`, invoking the rollback operation
///   to undo reversible effects registered by command owners.
enum CommandPipelineRunner {
    struct SnapshotContext: Sendable {
        let mode: CommandInvocationMode
        let logicalPath: String?
        let selection: PluginEditorSelection?
        let invocationContext: CommandValue?
        let disposition: OpenDisposition?
    }

    /// Keyed by `"\(stepIndex).\(parameterID)"` or bare `parameterID` for single-step runtime prompts.
    static func runtimeInputKey(stepIndex: Int, parameterID: String) -> String {
        "\(stepIndex).\(parameterID)"
    }

    @MainActor
    static func run(
        steps: [CommandPipelineStep],
        snapshot: SnapshotContext,
        runtimeInputs: [String: CommandValue] = [:],
        executeStep: @MainActor (
            _ stepIndex: Int,
            _ commandID: String,
            _ arguments: [String: CommandValue],
            _ snapshot: SnapshotContext
        ) async -> CommandDispatchResult,
        rollback: @MainActor () -> Void = {}
    ) async -> CommandDispatchResult {
        guard !steps.isEmpty else {
            return .failed(reason: "Pipeline has no steps.")
        }

        let prompts = steps.enumerated().flatMap { index, step in
            step.arguments.keys.sorted().compactMap { parameterID -> (Int, String)? in
                guard case .ask = step.arguments[parameterID] else { return nil }
                return (index, parameterID)
            }
        }
        let promptCounts = Dictionary(grouping: prompts, by: { $0.1 }).mapValues(\.count)
        var promptInputs: [String: CommandValue] = [:]
        for (index, parameterID) in prompts {
            let key = runtimeInputKey(stepIndex: index, parameterID: parameterID)
            let fallback = promptCounts[parameterID] == 1 ? runtimeInputs[parameterID] : nil
            guard let input = runtimeInputs[key] ?? fallback, input.isBoundValue else {
                return .failed(reason: "Missing required runtime input '\(key)' for step \(index + 1).")
            }
            promptInputs[key] = input
        }

        var outputs: [CommandValue?] = []
        outputs.reserveCapacity(steps.count)
        var lastResult: CommandDispatchResult = .executed(nil)

        for (stepIndex, step) in steps.enumerated() {
            if Task.isCancelled {
                rollback()
                return .failed(reason: "Pipeline cancelled.")
            }

            var resolvedArgs: [String: CommandValue] = [:]
            for (paramID, binding) in step.arguments {
                switch binding {
                case .literal(let value):
                    resolvedArgs[paramID] = value
                case .ask:
                    let scopedKey = runtimeInputKey(stepIndex: stepIndex, parameterID: paramID)
                    resolvedArgs[paramID] = promptInputs[scopedKey]
                case .output(let sourceIndex, let field):
                    guard sourceIndex >= 0, sourceIndex < outputs.count,
                          let upstreamValue = outputs[sourceIndex],
                          let extracted = upstreamValue.field(field),
                          extracted.isBoundValue else {
                        rollback()
                        return .failed(reason: "Step \(stepIndex + 1) could not read '\(field)' from Step \(sourceIndex + 1).")
                    }
                    resolvedArgs[paramID] = extracted
                }
            }

            let stepResult = await executeStep(stepIndex, step.commandID, resolvedArgs, snapshot)
            if Task.isCancelled {
                rollback()
                return .failed(reason: "Pipeline cancelled.")
            }
            lastResult = stepResult

            switch stepResult {
            case .executed(let value):
                outputs.append(value)
            case .failed, .unavailable, .staleTarget:
                rollback()
                return stepResult
            }
        }

        return lastResult
    }
}
