import Foundation
import SpitiPluginKit
import SwiftUI

/// Pure result of executing a parameterized plugin command without touching `launcherSession`.
enum PluginCommandExecutionOutcome {
    case executed(CommandValue?)
    case missingParameters(
        dynamicParameters: [PluginCommandParameter],
        firstUnboundIndex: Int,
        resolvedArguments: [String: CommandValue]
    )
    case failed(String)
    case unavailable(String)
    case cancelled
}

extension WorkspaceRootView {
    /// Pure execution path for plugin launcher commands (used by interactive Omnibar,
    /// `CommandPipelineRunner`, `spiti run`, and hooks). Never touches `launcherSession`.
    func executePluginLauncherCommand(
        _ hostCmd: SpitiPluginHost.HostPluginLauncherCommand,
        input: CommandInvocationInput,
        invocationPath: String?,
        contextSelection: PluginEditorSelection?,
        canProceed: () -> Bool,
        beforePerform: () async -> Void
    ) async -> PluginCommandExecutionOutcome {
        let resolvedArgs = input.implicitArguments(for: hostCmd.command.parameters)
            .merging(input.arguments) { implicit, supplied in supplied.isBoundValue ? supplied : implicit }

        let dynamic = await store.pluginHost.dynamicParameters(
            for: hostCmd.canonicalCommandID,
            boundArguments: resolvedArgs
        )
        guard !Task.isCancelled, canProceed() else { return .cancelled }
        guard store.pluginHost.isCommandSceneAvailable else {
            return .unavailable("The invoking workspace window closed.")
        }
        let allParams = hostCmd.command.parameters + dynamic
        if let firstUnbound = allParams.firstIndex(where: { param in
            !param.isOptional && (resolvedArgs[param.id]?.isBoundValue != true)
        }) {
            return .missingParameters(
                dynamicParameters: dynamic,
                firstUnboundIndex: firstUnbound,
                resolvedArguments: resolvedArgs
            )
        }

        let invocation = PluginCommandInvocation(
            logicalPath: invocationPath,
            selection: contextSelection,
            invocationContext: input.invocationContext,
            arguments: resolvedArgs
        )
        await beforePerform()
        guard !Task.isCancelled else { return .cancelled }
        guard store.pluginHost.isCommandSceneAvailable else {
            return .unavailable("The invoking workspace window closed.")
        }
        do {
            let value = try await hostCmd.command.perform(invocation, input.disposition?.pluginOpenDisposition)
            guard store.pluginHost.isCommandSceneAvailable else {
                return .unavailable("The invoking workspace window closed.")
            }
            return .executed(value)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Unified async dispatch entrypoint for this scene (used by `WorkspaceCommandRouter`,
    /// `spiti run`, hooks, Omnibar, and `CommandPipelineRunner`).
    func dispatchOpenURICommand(_ input: CommandInvocationInput, canPrompt: Bool) async -> CommandDispatchResult {
        if canPrompt, input.arguments.isEmpty {
            let command = BuiltInExecutableCommands.openURI
            let composition = LauncherPipelineComposition(
                canonicalCommandID: command.id,
                title: command.title,
                parameterSummary: command.parameterSummary,
                baseParameters: command.parameters,
                outputFields: command.outputFields,
                snapshot: capturePipelineContext(input)
            )
            launcherSession.open(LauncherPresentationState(
                spec: LauncherPresetSpec(tab: .commands, pathScope: nil, query: ""),
                querySelection: .end,
                selectionToken: UUID(),
                composition: composition
            ))
            return .executed(nil)
        }
        if input.mode == .interactive {
            await prepareURICommandNavigation()
        }
        return await executeOpenURICommand(input: input)
    }

    func dispatchCommandTargetAsync(
        _ target: CommandTarget,
        input: CommandInvocationInput
    ) async -> CommandDispatchResult {
        let sceneID = commandBridge.registeredSceneID ?? (windowSceneID ?? "default")
        return await store.pluginHost.withActiveScene(sceneID) {
            let path = input.pipelineExecution.map { $0.snapshot.logicalPath }
                ?? (input.logicalPath ?? store.pluginHost.selectedLogicalPath)
            return await store.pluginHost.withCommandPath(path) {
                await dispatchSnapshotCommand(target, input: input)
            }
        }
    }

    private func dispatchSnapshotCommand(
        _ target: CommandTarget,
        input: CommandInvocationInput
    ) async -> CommandDispatchResult {
        let canPrompt = input.mode == .interactive && input.pipelineExecution == nil
        let launcherToken = canPrompt && launcherSession.isOpen
            ? launcherSession.presentation.selectionToken : nil
        let canProceed = {
            guard let launcherToken else { return true }
            return launcherSession.isOpen && launcherSession.presentation.selectionToken == launcherToken
        }

        switch target {
        case .command(let id):
            if let definition = BuiltInExecutableCommands.definition(for: id) {
                return await definition.dispatch(self, input, canPrompt)
            }
            if let hostCmd = store.pluginHost.launcherCommands().first(where: { $0.canonicalCommandID == id }) {
                let snapshot = input.pipelineExecution?.snapshot ?? capturePipelineContext(input)
                let outcome = await executePluginLauncherCommand(
                    hostCmd,
                    input: input,
                    invocationPath: snapshot.logicalPath,
                    contextSelection: snapshot.selection,
                    canProceed: canProceed,
                    beforePerform: {
                        if input.mode == .interactive {
                            await dismissLauncherBeforeCommand()
                        }
                    }
                )
                switch outcome {
                case .executed(let value):
                    return .executed(value)
                case .missingParameters(let dynamic, let firstUnbound, let resolvedArgs):
                    if canPrompt {
                        let allParams = hostCmd.command.parameters + dynamic
                        let activeParam = allParams[firstUnbound]
                        let initialQuery = activeParam.kind == .path ? activeParam.placeholder : ""
                        launcherSession.open(LauncherPresentationState(
                            spec: LauncherPresetSpec(tab: .commands, pathScope: nil, query: initialQuery),
                            querySelection: initialQuery.isEmpty ? .end : .selectAll,
                            selectionToken: UUID(),
                            composition: LauncherPipelineComposition(
                                canonicalCommandID: hostCmd.canonicalCommandID,
                                title: hostCmd.command.title,
                                parameterSummary: hostCmd.command.parameterSummary,
                                baseParameters: hostCmd.command.parameters,
                                dynamicParameters: dynamic,
                                outputFields: hostCmd.command.outputFields,
                                boundArguments: resolvedArgs,
                                activeParameterIndex: firstUnbound,
                                snapshot: snapshot
                            )
                        ))
                        return .executed(nil)
                    }
                    let missingID = (hostCmd.command.parameters + dynamic)[firstUnbound].id
                    return .failed(reason: "Missing required parameter '\(missingID)' for \(hostCmd.canonicalCommandID)")
                case .cancelled:
                    return .unavailable(reason: "Command cancelled")
                case .unavailable(let reason):
                    return .unavailable(reason: reason)
                case .failed(let reason):
                    if input.mode == .interactive && input.pipelineExecution == nil {
                        showCommandPaletteToast(reason)
                    }
                    return .failed(reason: reason)
                }
            }
            return dispatchCommandTargetSync(
                target,
                input: input.stringArgument("title") ?? input.logicalPath,
                disposition: input.disposition,
                sourcePaneID: input.sourcePaneID,
                mode: input.mode,
                pipelineExecution: input.pipelineExecution
            )

        case .pipeline(let pipelineID):
            guard input.pipelineExecution == nil else {
                return .failed(reason: "A composite command cannot contain another composite command.")
            }
            guard let pipeline = CompositeCommandRegistry.shared.pipeline(id: pipelineID) else {
                let label = KeymapStore.shared.title(for: target)
                if input.mode == .interactive {
                    showCommandPaletteToast("Composite command not found: \(label)")
                }
                return .staleTarget(label: label)
            }
            let steps = CommandPipelineRunner.bindRuntimeInputs(input.arguments, to: pipeline.steps)
            let snapshot = capturePipelineContext(input)
            if canPrompt, !CommandPipeline.askSlots(in: steps).isEmpty {
                let descriptors = WorkspaceCommandRouter.shared.commandPipelineCatalog(pluginHost: store.pluginHost)
                var compSteps: [LauncherCompositionStep] = []
                for (index, step) in steps.enumerated() {
                    let desc = descriptors.first { $0.id == step.commandID }
                    let literalArgs = step.arguments.compactMapValues { argument -> CommandValue? in
                        guard case .literal(let value) = argument else { return nil }
                        return value
                    }
                    let dynamic = await store.pluginHost.dynamicParameters(for: step.commandID, boundArguments: literalArgs)
                    var draftStep = LauncherCompositionStep(
                        id: step.id,
                        canonicalCommandID: step.commandID,
                        title: desc?.title ?? step.commandID,
                        parameterSummary: desc?.parameterSummary,
                        baseParameters: desc?.parameters ?? [],
                        outputFields: desc?.outputFields ?? [],
                        boundArguments: step.arguments,
                        savedBindingIDs: Set(pipeline.steps[index].arguments.keys)
                    )
                    draftStep.updateDynamicParameters(dynamic)
                    compSteps.append(draftStep)
                }
                var composition = LauncherPipelineComposition(
                    steps: compSteps,
                    savedPipelineID: pipeline.id,
                    savedPipelineTitle: pipeline.title,
                    snapshot: snapshot
                )
                composition.selectNextUnboundParameter()
                guard !Task.isCancelled, canProceed() else { return .unavailable(reason: "Command cancelled") }
                launcherSession.open(LauncherPresentationState(
                    spec: LauncherPresetSpec(tab: .commands, pathScope: nil, query: ""),
                    querySelection: .end,
                    selectionToken: UUID(),
                    composition: composition
                ))
                return .executed(nil)
            }
            if input.mode == .interactive {
                await dismissLauncherBeforeCommand()
            }
            return await executePipelineSteps(steps, snapshot: snapshot)

        default:
            return dispatchCommandTargetSync(
                target,
                input: input.stringArgument("title") ?? input.logicalPath,
                disposition: input.disposition,
                sourcePaneID: input.sourcePaneID
            )
        }
    }
}
