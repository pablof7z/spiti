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
/// - Fails cleanly before Step 0 if any required parameter is unbound.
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

    /// Binds keyed runtime inputs (`"<stepInputNumber>.<parameterID>"`) onto matching steps.
    static func bindRuntimeInputs(
        _ runtimeInputs: [String: CommandValue],
        to steps: [CommandPipelineStep]
    ) -> [CommandPipelineStep] {
        guard !runtimeInputs.isEmpty else { return steps }
        var stepIndexByPrefix: [String: Int] = [:]
        stepIndexByPrefix.reserveCapacity(steps.count)
        for (index, step) in steps.enumerated() {
            stepIndexByPrefix[step.runtimeInputPrefix(stepIndex: index)] = index
        }
        var bound = steps
        for (key, value) in runtimeInputs where value.isBoundValue {
            guard let dot = key.firstIndex(of: ".") else { continue }
            let prefix = String(key[...dot])
            let parameterID = String(key[key.index(after: dot)...])
            guard !parameterID.isEmpty, let index = stepIndexByPrefix[prefix] else { continue }
            bound[index].arguments[parameterID] = .literal(value)
        }
        return bound
    }

    @MainActor
    static func run(
        steps: [CommandPipelineStep],
        snapshot: SnapshotContext,
        descriptor: ((String) -> ExecutableCommandDescriptor?)? = nil,
        dynamicParameters: [UUID: [CommandParameter]] = [:],
        implicitInputs: (ExecutableCommandDescriptor) -> Set<String> = { _ in [] },
        readOutput: (_ commandID: String, _ field: String, _ value: CommandValue) -> CommandValue?,
        isOptionalParameter: (_ commandID: String, _ parameterID: String) -> Bool = { _, _ in false },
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

        if let descriptor,
           let missing = CommandPipeline.unboundRequiredSlots(
               in: steps,
               descriptor: descriptor,
               dynamicParameters: dynamicParameters,
               implicitInputs: implicitInputs
           ).first {
            return .failed(reason: "Step \(missing.stepIndex + 1) requires a value for '\(missing.parameter.placeholder)'.")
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
                case .output(let sourceIndex, let field):
                    guard sourceIndex >= 0, sourceIndex < outputs.count else {
                        rollback()
                        return .failed(reason: "Step \(stepIndex + 1) could not read the selected output from Step \(sourceIndex + 1).")
                    }
                    let extracted = outputs[sourceIndex].flatMap { readOutput(steps[sourceIndex].commandID, field, $0) }
                    if let extracted, extracted.isBoundValue {
                        resolvedArgs[paramID] = extracted
                    } else if isOptionalParameter(step.commandID, paramID) {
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
