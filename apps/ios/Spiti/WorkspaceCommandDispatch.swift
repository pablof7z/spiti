import Foundation
import SpitiPluginKit
import SwiftUI

/// Pure result of executing a parameterized plugin command without touching `launcherSession`.
enum PluginCommandExecutionOutcome {
    case executed(CommandValue?)
    case missingParameters(
        dynamicGroups: [DynamicParameterGroup],
        firstUnboundIndex: Int,
        resolvedArguments: [String: CommandValue]
    )
    case failed(String)
    case unavailable(String)
    case cancelled
}

extension WorkspaceRootView {
    func dispatchCommandTargetAsync(
        _ target: CommandTarget,
        input: CommandInvocationInput
    ) async -> CommandDispatchResult {
        await makeCommandDispatcher().dispatchCommandTargetAsync(target, input: input)
    }
}

extension WorkspaceSceneCommandDispatcher {
    /// Pure execution path for plugin launcher commands (used by interactive Omnibar,
    /// `CommandPipelineRunner`, `spiti run`, and hooks). Never touches `launcherSession`.
    /// Resolves `Disposition` from `CommandParameter`s and propagates it into plugin navigation
    /// via `@TaskLocal ActiveCommandDisposition.current`.
    func executePluginLauncherCommand(
        _ hostCmd: PluginLauncherRegistration,
        input: CommandInvocationInput,
        invocationPath: String?,
        contextSelection: PluginEditorSelection?,
        canProceed: () -> Bool,
        beforePerform: () async -> Void
    ) async -> PluginCommandExecutionOutcome {
        let resolvedArgs = input.implicitArguments(for: hostCmd.command.parameters)
            .merging(input.arguments) { implicit, supplied in supplied.isBoundValue ? supplied : implicit }

        let dynamicGroups: [DynamicParameterGroup]
        if let resolved = input.resolvedDynamicParameters {
            dynamicGroups = resolved.isEmpty ? [] : [DynamicParameterGroup(parentParameterID: "_resolved", parameters: resolved)]
        } else {
            dynamicGroups = await store.commandCatalog.dynamicParameterGroups(
                for: hostCmd.canonicalCommandID,
                boundArguments: resolvedArgs
            )
        }
        guard !Task.isCancelled, canProceed() else { return .cancelled }
        guard store.pluginHost.isCommandSceneAvailable else {
            return .unavailable("The invoking workspace window closed.")
        }

        let resolvedSchema = ParameterTypeRegistry.shared.resolveSchema(
            base: hostCmd.command.parameters,
            pluginDynamic: dynamicGroups
        )
        let allParams = resolvedSchema.parameters
        if let firstUnbound = allParams.firstIndex(where: { param in
            !param.isOptional && (resolvedArgs[param.id]?.isBoundValue != true) && param.defaultValue == nil
        }) {
            return .missingParameters(
                dynamicGroups: dynamicGroups,
                firstUnboundIndex: firstUnbound,
                resolvedArguments: resolvedArgs
            )
        }

        let disposition = allParams.resolveDisposition(from: resolvedArgs)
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
            let value = try await ActiveCommandDisposition.$current.withValue(disposition) {
                try await hostCmd.command.perform(invocation)
            }
            guard store.pluginHost.isCommandSceneAvailable else {
                return .unavailable("The invoking workspace window closed.")
            }
            return .executed(value)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Generic prompt handoff when any built-in executable command is invoked interactively
    /// without all of its required parameters bound.
    func promptIfMissingRequiredParameter(
        for command: ExecutableCommandDescriptor,
        input: CommandInvocationInput,
        canPrompt: Bool
    ) -> Bool {
        let resolved = ParameterTypeRegistry.shared.resolveSchema(
            base: command.parameters
        )
        guard canPrompt,
              let firstUnbound = resolved.parameters.firstIndex(where: {
                  !$0.isOptional && input.arguments[$0.id]?.isBoundValue != true && $0.defaultValue == nil
              }) else {
            return false
        }
        let composition = LauncherPipelineComposition(
            canonicalCommandID: command.id,
            title: command.title,
            parameterSummary: command.parameterSummary,
            baseParameters: command.parameters,
            outputFields: command.outputFields,
            boundArguments: input.arguments,
            activeParameterIndex: firstUnbound,
            snapshot: environment.capturePipelineContext(input)
        )
        launcherSession.open(LauncherPresentationState(
            spec: LauncherPresetSpec(tab: .commands, pathScope: nil, query: ""),
            querySelection: .end,
            selectionToken: UUID(),
            composition: composition
        ))
        return true
    }

    /// Unified async dispatch entrypoint for this scene (used by `WorkspaceCommandRouter`,
    /// `spiti run`, hooks, Omnibar, and `CommandPipelineRunner`).
    func dispatchOpenURICommand(_ input: CommandInvocationInput, canPrompt: Bool) async -> CommandDispatchResult {
        if promptIfMissingRequiredParameter(for: BuiltInExecutableCommands.openURI, input: input, canPrompt: canPrompt) {
            return .executed(nil)
        }
        return await environment.executeOpenURICommand(input)
    }

    func dispatchLayoutSwitchCommand(_ input: CommandInvocationInput, canPrompt: Bool) async -> CommandDispatchResult {
        if let raw = input.arguments[LayoutSwitchArgs.layout]?.nonEmptyTrimmedString,
           let layoutID = WorkspaceLayoutID(validated: raw) {
            guard store.layouts.contains(where: { $0.id == layoutID }) else {
                return .failed(reason: "Layout not found.")
            }
            let disposition = BuiltInExecutableCommands.layoutSwitch.parameters.resolveDisposition(from: input.arguments)
            await environment.dismissLauncherBeforeCommand()
            let layout = store.layout(id: layoutID)
            if disposition == .newWindow {
                guard let openInNewWindow = environment.openLayoutInNewWindow else {
                    return .unavailable(reason: "Opening a layout in a new window is unavailable on this device.")
                }
                openInNewWindow(layoutID)
                return .executed(CommandOutputSchemas.layoutValue(layout: layout.id.rawValue, name: layout.name))
            }
            environment.selectLayout(layoutID)
            return .executed(CommandOutputSchemas.layoutValue(layout: layout.id.rawValue, name: layout.name))
        }
        if promptIfMissingRequiredParameter(for: BuiltInExecutableCommands.layoutSwitch, input: input, canPrompt: canPrompt) {
            return .executed(nil)
        }
        return .failed(reason: "Choose a layout to switch to.")
    }

    func dispatchSwitchGroupCommand(_ input: CommandInvocationInput, canPrompt: Bool) async -> CommandDispatchResult {
        let rawGroup = input.stringArgument(SwitchGroupCommandArgs.group)
        var matchedEntry: JoinedGroupEntry?
        if let raw = rawGroup, let address = SpitiWorkspaceAddress(wireHost: raw) {
            let byAddress = Dictionary(
                environment.joinedGroups.map { entry in
                    (entry.groupID.map(SpitiWorkspaceAddress.forGroupID) ?? .defaultLocal, entry)
                },
                uniquingKeysWith: { first, _ in first }
            )
            matchedEntry = byAddress[address]
        }
        guard let entry = matchedEntry else {
            if promptIfMissingRequiredParameter(for: BuiltInExecutableCommands.switchGroup, input: input, canPrompt: canPrompt) {
                return .executed(nil)
            }
            return .failed(reason: "Choose a workspace group to switch to.")
        }
        let disposition = BuiltInExecutableCommands.switchGroup.parameters.resolveDisposition(from: input.arguments)
        await environment.dismissLauncherBeforeCommand()
        if disposition == .newWindow, let openInNewWindow = environment.openGroupInNewWindow {
            openInNewWindow(entry)
            return .executed(nil)
        }
        do {
            try await environment.switchGroup(entry)
            return .executed(nil)
        } catch {
            if input.mode == .interactive { environment.presentAlert(error.localizedDescription) }
            return .failed(reason: error.localizedDescription)
        }
    }

    func dispatchClipboardCopyCommand(_ input: CommandInvocationInput, canPrompt: Bool) async -> CommandDispatchResult {
        guard let text = input.stringArgument(ClipboardCopyArgs.text) else {
            if promptIfMissingRequiredParameter(for: BuiltInExecutableCommands.clipboardCopy, input: input, canPrompt: canPrompt) {
                return .executed(nil)
            }
            return .failed(reason: "Nothing to copy.")
        }
        launcherSession.dismiss()
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #endif
        environment.showToast("Copied to clipboard")
        return .executed(.string(text))
    }

    func dispatchCommandTargetAsync(
        _ target: CommandTarget,
        input: CommandInvocationInput
    ) async -> CommandDispatchResult {
        let sceneID = commandBridge.registeredSceneID ?? ActiveSceneTracker.registrationID(for: windowSceneID)
        return await store.pluginHost.withActiveScene(sceneID) {
            let snapshot = input.pipelineExecution?.snapshot ?? environment.capturePipelineContext(input)
            return await store.pluginHost.withCommandContext(path: snapshot.logicalPath, selection: snapshot.selection) {
                await dispatchSnapshotCommand(target, input: input, snapshot: snapshot, sceneID: sceneID)
            }
        }
    }

    private func dispatchSnapshotCommand(
        _ target: CommandTarget,
        input: CommandInvocationInput,
        snapshot: CommandPipelineRunner.SnapshotContext,
        sceneID: String
    ) async -> CommandDispatchResult {
        if let reason = CommandAdmission.modeUnavailableReason(
            for: target,
            mode: input.mode,
            pluginHost: store.pluginHost
        ) {
            return .unavailable(reason: reason)
        }
        let canPrompt = input.mode == .interactive && input.pipelineExecution == nil
        let launcherToken = canPrompt && launcherSession.isOpen
            ? launcherSession.presentation.selectionToken : nil
        let canProceed = {
            guard let launcherToken else { return true }
            return launcherSession.isOpen && launcherSession.presentation.selectionToken == launcherToken
        }

        switch target {
        case .command(let id):
            let isDownstreamStep = (input.pipelineStepIndex ?? 0) > 0
            if let builtIn = CommandRegistry.builtInsByID[id], isDownstreamStep, builtIn.requiresMountedEditor {
                _ = await environment.activeEditorTarget.waitUntilReady(
                    logicalPath: environment.currentSelectedLogicalPath(),
                    timeout: .milliseconds(1500)
                )
            }
            if let definition = BuiltInExecutableCommands.definition(for: id) {
                return await definition.dispatch(self, input, canPrompt)
            }
            if id == CommandID.layoutNew {
                await environment.dismissLauncherBeforeCommand()
                guard let saved = await environment.presentNewLayoutAsync(nil) else {
                    return .unavailable(reason: "Cancelled")
                }
                return .executed(CommandOutputSchemas.layoutValue(layout: saved.id.rawValue, name: saved.name))
            }
            if id == CommandID.layoutEditCurrent {
                await environment.dismissLauncherBeforeCommand()
                guard let saved = await environment.presentEditCurrentLayoutAsync() else {
                    return .unavailable(reason: "Cancelled")
                }
                return .executed(CommandOutputSchemas.layoutValue(layout: saved.id.rawValue, name: saved.name))
            }
            if id == CommandID.editorCreatePage {
                if let reason = CommandRegistry.builtInsByID[id]?.availability?.unavailableReason(
                    hasWindow: true,
                    capabilities: environment.commandMenuCapabilities()
                ) {
                    return .unavailable(reason: reason)
                }
                if launcherSession.isOpen { launcherSession.dismiss() }
                guard let storagePath = await environment.activeEditorTarget.performCreatePage() else {
                    return .unavailable(reason: "Select text or a line to create a page")
                }
                #if targetEnvironment(macCatalyst)
                let placement: NavigationPlacement = .placed(paneID: layoutController.activePaneID)
                #else
                let placement: NavigationPlacement = .openedWithoutPane
                #endif
                return .executed(workspaceObjectOutput(forStoragePath: storagePath, placement: placement))
            }
            if let editorAction = CommandID.editorAction(for: id), case .attach(let attachAction) = editorAction {
                if let reason = CommandRegistry.builtInsByID[id]?.availability?.unavailableReason(
                    hasWindow: true,
                    capabilities: environment.commandMenuCapabilities()
                ) {
                    return .unavailable(reason: reason)
                }
                await environment.dismissLauncherBeforeCommand()
                guard let attachments = await environment.activeEditorTarget.performAttachment(attachAction),
                      !attachments.isEmpty else {
                    return .unavailable(reason: "Cancelled")
                }
                let hostLogicalPath = environment.currentSelectedLogicalPath()
                    ?? snapshot.logicalPath
                    ?? "/"
                let hostURI = CommandOutputSchemas.workspaceURI(forLogicalPath: hostLogicalPath, store: store)
                guard let payload = CommandOutputSchemas.attachmentValue(
                    attachments: attachments,
                    hostLogicalPath: hostLogicalPath,
                    hostURI: hostURI
                ) else {
                    return .unavailable(reason: "Cancelled")
                }
                return .executed(payload)
            }
            if let hostCmd = store.pluginHost.launcherCommands().first(where: { $0.canonicalCommandID == id }) {
                var effectivePath = snapshot.logicalPath
                var effectiveSelection = snapshot.selection
                if isDownstreamStep, hostCmd.command.requiresMountedEditor {
                    let expectedPath = input.stringArgument("path").map { CanonicalLogicalPath($0).rawValue }
                        ?? environment.currentSelectedLogicalPath()
                    _ = await environment.activeEditorTarget.waitUntilReady(
                        logicalPath: expectedPath,
                        timeout: .milliseconds(1500)
                    )
                    _ = await store.pluginHost.waitForMountedEditor(
                        logicalPath: expectedPath,
                        sceneID: sceneID,
                        timeout: .milliseconds(1500)
                    )
                    effectivePath = environment.currentSelectedLogicalPath() ?? effectivePath
                    effectiveSelection = store.pluginHost.liveEditorSelection ?? effectiveSelection
                }
                if hostCmd.command.requiresMountedEditor, !environment.commandMenuCapabilities().canEditPersistedNote {
                    return .unavailable(reason: "No editable note active")
                }
                let outcome = await store.pluginHost.withCommandContext(path: effectivePath, selection: effectiveSelection) {
                    await executePluginLauncherCommand(
                        hostCmd,
                        input: input,
                        invocationPath: effectivePath,
                        contextSelection: effectiveSelection,
                        canProceed: canProceed,
                        beforePerform: {
                            if input.mode == .interactive {
                                await environment.dismissLauncherBeforeCommand()
                            }
                        }
                    )
                }
                switch outcome {
                case .executed(let value):
                    return .executed(value)
                case .missingParameters(let dynamicGroups, let firstUnbound, let resolvedArgs):
                    if canPrompt {
                        let resolvedSchema = ParameterTypeRegistry.shared.resolveSchema(
                            base: hostCmd.command.parameters,
                            pluginDynamic: dynamicGroups
                        )
                        let activeParam = resolvedSchema.parameters[firstUnbound]
                        let initialQuery = activeParam.kind == .path ? activeParam.placeholder : ""
                        launcherSession.open(LauncherPresentationState(
                            spec: LauncherPresetSpec(tab: .commands, pathScope: nil, query: initialQuery),
                            querySelection: initialQuery.isEmpty ? .end : .selectAll,
                            selectionToken: UUID(),
                            composition: LauncherPipelineComposition(
                                canonicalCommandID: hostCmd.canonicalCommandID,
                                title: hostCmd.displayTitle,
                                parameterSummary: hostCmd.command.parameterSummary,
                                baseParameters: hostCmd.command.parameters,
                                pluginDynamicGroups: dynamicGroups,
                                outputFields: hostCmd.command.outputFields,
                                boundArguments: resolvedArgs,
                                activeParameterIndex: firstUnbound,
                                snapshot: snapshot
                            )
                        ))
                        return .executed(nil)
                    }
                    let resolvedSchema = ParameterTypeRegistry.shared.resolveSchema(
                        base: hostCmd.command.parameters,
                        pluginDynamic: dynamicGroups
                    )
                    let missing = resolvedSchema.parameters[firstUnbound].placeholder
                    return .failed(reason: "Enter '\(missing)' to run \(hostCmd.displayTitle).")
                case .cancelled:
                    return .unavailable(reason: "Command cancelled")
                case .unavailable(let reason):
                    return .unavailable(reason: reason)
                case .failed(let reason):
                    if input.mode == .interactive && input.pipelineExecution == nil {
                        environment.showToast(reason)
                    }
                    return .failed(reason: reason)
                }
            }
            let useAmbientContext = input.pipelineExecution == nil && input.allowsAmbientEditorContext
            return dispatchBuiltInCommand(
                id: id,
                target: target,
                invocation: input,
                capturedContext: useAmbientContext ? nil : snapshot
            )

        case .parameterizedCommand(let id, let boundArgs):
            var mergedInput = input
            mergedInput.arguments = boundArgs.merging(input.arguments) { _, incoming in incoming }
            return await dispatchSnapshotCommand(.command(id: id), input: mergedInput, snapshot: snapshot, sceneID: sceneID)

        case .pipeline(let pipelineID):
            guard input.pipelineExecution == nil else {
                return .failed(reason: "A saved command cannot contain another saved command.")
            }
            guard let pipeline = CompositeCommandRegistry.shared.pipeline(id: pipelineID) else {
                let label = KeymapStore.shared.title(for: target)
                if input.mode == .interactive {
                    environment.showToast("Saved command not found: \(label)")
                }
                return .staleTarget(label: label)
            }
            let steps = CommandPipelineRunner.bindRuntimeInputs(input.arguments, to: pipeline.steps)
            if canPrompt, !CommandPipeline.askSlots(in: steps).isEmpty {
                let descriptors = WorkspaceCommandRouter.shared.commandPipelineCatalog(pluginHost: store.pluginHost)
                let byID = Dictionary(descriptors.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let schemas = await ParameterizedCommandCatalog.resolvedPipelineStepSchemas(
                    for: steps, pluginHost: store.pluginHost, descriptor: { byID[$0] }
                )
                var compSteps: [LauncherCompositionStep] = []
                for (index, step) in steps.enumerated() {
                    let desc = byID[step.commandID]
                    var draftStep = LauncherCompositionStep(
                        id: step.id,
                        canonicalCommandID: step.commandID,
                        title: desc?.title ?? "Unavailable Command",
                        parameterSummary: desc?.parameterSummary,
                        baseParameters: desc?.parameters ?? [],
                        outputFields: desc?.outputFields ?? [],
                        boundArguments: step.arguments,
                        savedBindingIDs: Set(pipeline.steps[index].arguments.keys)
                    )
                    let dynamic = schemas[step.id] ?? []
                    if !dynamic.isEmpty {
                        draftStep.updateDynamicGroups([DynamicParameterGroup(parentParameterID: "_dynamic", parameters: dynamic)])
                    }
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
                await environment.dismissLauncherBeforeCommand()
            }
            return await environment.executePipelineSteps(steps, snapshot, true)

        case .launcherPreset(let id):
            guard let preset = KeymapStore.shared.preset(id: id) else {
                let label = KeymapStore.shared.title(for: target)
                environment.showToast("Preset not found: \(label)")
                return .staleTarget(label: label)
            }
            launcherSession.open(LauncherPresentationState(
                spec: preset.spec,
                querySelection: .end,
                selectionToken: UUID(),
                composition: nil
            ))
            return .executed(nil)
        }
    }
}
