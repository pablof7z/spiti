import Foundation
import SpitiPluginKit

/// Pure, headless sequential executor for `[CommandPipelineStep]`.
///
/// Guarantees:
/// - Snapshots `(logicalPath, selection, invocationContext)` once BEFORE Step 0 so a pane-opening
///   step cannot clobber the active note context for downstream steps.
/// - Fails cleanly if any `.ask` parameter was not provided up-front.
/// - Short-circuits immediately on `.failed` or `.unavailable`, invoking `onRollbackPendingPanes`
///   for any `.pendingURI` panes opened during the run so no spinning pane is orphaned.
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
        rollbackPendingPanes: @MainActor (_ paneTargets: [String]) -> Void = { _ in }
    ) async -> CommandDispatchResult {
        guard !steps.isEmpty else {
            return .failed(reason: "Pipeline has no steps.")
        }

        var outputs: [CommandValue?] = []
        outputs.reserveCapacity(steps.count)
        var pendingPaneTargets: [String] = []
        var lastResult: CommandDispatchResult = .executed(nil)

        for (stepIndex, step) in steps.enumerated() {
            if Task.isCancelled {
                rollbackPendingPanes(pendingPaneTargets)
                return .failed(reason: "Pipeline cancelled.")
            }

            var resolvedArgs: [String: CommandValue] = [:]
            for (paramID, binding) in step.arguments {
                switch binding {
                case .literal(let value):
                    resolvedArgs[paramID] = value
                case .ask:
                    let scopedKey = runtimeInputKey(stepIndex: stepIndex, parameterID: paramID)
                    if let provided = runtimeInputs[scopedKey] ?? runtimeInputs[paramID], provided.isBoundValue {
                        resolvedArgs[paramID] = provided
                    } else {
                        rollbackPendingPanes(pendingPaneTargets)
                        return .failed(reason: "Missing required runtime input '\(paramID)' for step \(stepIndex + 1).")
                    }
                case .output(let sourceIndex, let field):
                    guard sourceIndex >= 0, sourceIndex < outputs.count,
                          let upstreamValue = outputs[sourceIndex],
                          let extracted = upstreamValue.field(field),
                          extracted.isBoundValue else {
                        rollbackPendingPanes(pendingPaneTargets)
                        return .failed(reason: "Step \(stepIndex + 1) could not read '\(field)' from Step \(sourceIndex + 1).")
                    }
                    resolvedArgs[paramID] = extracted
                }
            }

            // Track if this step is opening an empty pending pane so we can roll it back on downstream failure.
            let isOpeningPendingPane = CommandID.normalize(step.commandID) == CommandID.openURI
                && (resolvedArgs["uri"]?.isBoundValue != true)

            let stepResult = await executeStep(stepIndex, step.commandID, resolvedArgs, snapshot)
            lastResult = stepResult

            switch stepResult {
            case .executed(let value):
                outputs.append(value)
                if isOpeningPendingPane,
                   let pane = value?.field("pane")?.stringValue,
                   !pane.isEmpty {
                    pendingPaneTargets.append(pane)
                }
            case .failed, .unavailable, .staleTarget:
                rollbackPendingPanes(pendingPaneTargets)
                return stepResult
            }
        }

        return lastResult
    }
}
