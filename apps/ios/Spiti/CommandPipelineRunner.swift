import Foundation
import SpitiPluginKit

@MainActor
final class CommandPipelineExecution: Equatable {
    let snapshot: CommandPipelineRunner.SnapshotContext
    let workspaceToken: UUID?
    let workspaceGroupID: UUID?
    let isComposite: Bool
    private var rollbackActions: [@MainActor () -> Void] = []

    init(
        snapshot: CommandPipelineRunner.SnapshotContext, workspaceToken: UUID? = nil,
        workspaceGroupID: UUID? = nil, isComposite: Bool = true
    ) {
        self.snapshot = snapshot
        self.workspaceToken = workspaceToken
        self.workspaceGroupID = workspaceGroupID
        self.isComposite = isComposite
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
    struct SnapshotContext: Equatable, Sendable {
        let mode: CommandInvocationMode
        let logicalPath: String?
        let selection: PluginEditorSelection?
        let invocationContext: CommandValue?
        var disposition: OpenDisposition?
        let sourcePaneID: UUID?
        let creationDirectory: String?

        init(
            mode: CommandInvocationMode = .interactive,
            logicalPath: String? = nil,
            selection: PluginEditorSelection? = nil,
            invocationContext: CommandValue? = nil,
            disposition: OpenDisposition? = nil,
            sourcePaneID: UUID? = nil,
            creationDirectory: String? = nil
        ) {
            self.mode = mode
            self.logicalPath = logicalPath
            self.selection = selection
            self.invocationContext = invocationContext
            self.disposition = disposition
            self.sourcePaneID = sourcePaneID
            self.creationDirectory = creationDirectory
        }
    }

    /// Key shown in command discovery for a saved prompt.
    static func runtimeInputKey(stepIndex: Int, parameterID: String) -> String {
        "\(stepIndex).\(parameterID)"
    }

    static func bindRuntimeInputs(
        _ runtimeInputs: [String: CommandValue],
        to steps: [CommandPipelineStep]
    ) -> [CommandPipelineStep] {
        let prompts = CommandPipeline.askSlots(in: steps)
        var bound = steps
        for (index, parameterID) in prompts {
            let key = runtimeInputKey(stepIndex: index, parameterID: parameterID)
            if let value = runtimeInputs[key], value.isBoundValue {
                bound[index].arguments[parameterID] = .literal(value)
            }
        }
        return bound
    }

    @MainActor
    static func run(
        steps: [CommandPipelineStep],
        snapshot: SnapshotContext,
        runtimeInputs: [String: CommandValue] = [:],
        readOutput: (_ commandID: String, _ field: String, _ value: CommandValue) -> CommandValue? = { _, field, value in
            value.field(field)
        },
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

        if let reason = CommandPipeline.validateBindings(in: steps) {
            return .failed(reason: reason)
        }

        let boundSteps = bindRuntimeInputs(runtimeInputs, to: steps)
        if let prompt = CommandPipeline.askSlots(in: boundSteps).first {
            return .failed(reason: "Step \(prompt.stepIndex + 1) requires a value.")
        }

        var outputs: [CommandValue?] = []
        outputs.reserveCapacity(steps.count)
        var lastResult: CommandDispatchResult = .executed(nil)

        for (stepIndex, step) in boundSteps.enumerated() {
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
                    rollback()
                    return .failed(reason: "Step \(stepIndex + 1) requires a value.")
                case .output(let sourceIndex, let field):
                    guard sourceIndex >= 0, sourceIndex < outputs.count,
                          let value = outputs[sourceIndex],
                          let extracted = readOutput(boundSteps[sourceIndex].commandID, field, value),
                          extracted.isBoundValue else {
                        rollback()
                        return .failed(reason: "Step \(stepIndex + 1) could not read the selected output from Step \(sourceIndex + 1).")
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
