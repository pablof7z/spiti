import Foundation
import SpitiPluginKit

@MainActor
final class CommandPipelineExecution: Equatable {
    let snapshot: CommandPipelineRunner.SnapshotContext
    let workspaceSession: ObjectIdentifier?
    let workspaceGroupID: UUID?
    let isMultiStep: Bool
    private var rollbackActions: [@MainActor () -> Void] = []

    init(
        snapshot: CommandPipelineRunner.SnapshotContext, workspaceSession: ObjectIdentifier? = nil,
        workspaceGroupID: UUID? = nil, isMultiStep: Bool = true
    ) {
        self.snapshot = snapshot
        self.workspaceSession = workspaceSession
        self.workspaceGroupID = workspaceGroupID
        self.isMultiStep = isMultiStep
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
/// - Executes steps after the accepting command path resolves required inputs.
/// - Short-circuits immediately on `.failed` or `.unavailable`, invoking the rollback operation
///   to undo reversible effects registered by command owners.
enum CommandPipelineRunner {
    struct SnapshotContext: Equatable, Sendable {
        let mode: CommandInvocationMode
        let logicalPath: String?
        let selection: PluginEditorSelection?
        let invocationContext: CommandValue?
        let sourcePaneID: UUID?
        let creationDirectory: String?
        var savedCommandRevision: WorkspaceCommandRevision? = nil
        var commandEditRevision: WorkspaceCommandRevision? = nil

        init(
            mode: CommandInvocationMode = .interactive,
            logicalPath: String? = nil,
            selection: PluginEditorSelection? = nil,
            invocationContext: CommandValue? = nil,
            sourcePaneID: UUID? = nil,
            creationDirectory: String? = nil
        ) {
            self.mode = mode
            self.logicalPath = logicalPath
            self.selection = selection
            self.invocationContext = invocationContext
            self.sourcePaneID = sourcePaneID
            self.creationDirectory = creationDirectory
        }
    }

    struct UnknownInput: LocalizedError {
        let key: String

        var errorDescription: String? { "Unknown command input '\(key)'." }
    }

    /// Binds keyed runtime inputs (`"<stepInputNumber>.<parameterID>"`) onto matching steps.
    static func bindRuntimeInputs(
        _ runtimeInputs: [String: CommandValue],
        to steps: [CommandPipelineStep]
    ) throws -> [CommandPipelineStep] {
        guard !runtimeInputs.isEmpty else { return steps }
        let indicesByPrefix = Dictionary(grouping: steps.indices) { index in
            steps[index].runtimeInputPrefix(stepIndex: index)
        }
        var bound = steps
        for key in runtimeInputs.keys.sorted() {
            guard let dot = key.firstIndex(of: "."),
                  let indices = indicesByPrefix[String(key[...dot])],
                  indices.count == 1, let index = indices.first else {
                throw UnknownInput(key: key)
            }
            let parameterID = String(key[key.index(after: dot)...])
            guard !parameterID.isEmpty else { throw UnknownInput(key: key) }
            if let value = runtimeInputs[key] {
                bound[index].arguments[parameterID] = .literal(value)
            }
        }
        return bound
    }

    @MainActor
    static func run(
        steps: [CommandPipelineStep],
        snapshot: SnapshotContext,
        readOutput: (_ commandID: String, _ field: String, _ value: CommandValue) -> CommandValue?,
        isOptionalParameter: (_ stepIndex: Int, _ parameterID: String) -> Bool = { _, _ in false },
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

        var outputs: [CommandValue?] = []
        outputs.reserveCapacity(steps.count)
        var lastResult: CommandDispatchResult = .executed(nil)

        for (stepIndex, step) in steps.enumerated() {
            if Task.isCancelled {
                rollback()
                return .failed(reason: outputs.isEmpty
                    ? "Pipeline cancelled."
                    : "Pipeline cancelled after completing Step \(stepIndex). Some changes may remain.")
            }

            var resolvedArgs: [String: CommandValue] = [:]
            for (paramID, binding) in step.arguments {
                switch binding {
                case .literal(let value):
                    resolvedArgs[paramID] = value
                case .output(let sourceIndex, let field):
                    guard sourceIndex >= 0, sourceIndex < outputs.count else {
                        rollback()
                        return .failed(reason: "Step \(stepIndex + 1) could not read the selected output from Step \(sourceIndex + 1).")
                    }
                    let extracted = outputs[sourceIndex].flatMap { readOutput(steps[sourceIndex].commandID, field, $0) }
                    if let extracted, extracted.isBoundValue {
                        resolvedArgs[paramID] = extracted
                    } else if isOptionalParameter(stepIndex, paramID) {
                        continue
                    } else {
                        rollback()
                        return .failed(reason: "Step \(stepIndex + 1) could not read the selected output from Step \(sourceIndex + 1).")
                    }
                }
            }

            let stepResult = await executeStep(stepIndex, step.commandID, resolvedArgs, snapshot)
            if Task.isCancelled {
                rollback()
                switch stepResult {
                case .executed:
                    return .failed(reason: "Pipeline cancelled after completing Step \(stepIndex + 1). Some changes may remain.")
                case .failed, .unavailable, .staleTarget:
                    return stepResult
                }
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
