import Foundation
import NotesPeer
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
        guard canPrompt else { return false }
        let step = CommandBindingStep(
            commandID: command.id,
            title: command.title,
            systemImage: command.systemImage,
            parameterSummary: command.parameterSummary,
            baseParameters: store.commandCatalog.parameters(forCommandID: command.id, boundArguments: input.arguments),
            outputFields: command.outputFields,
            arguments: input.arguments.mapValues(CommandStepArgument.literal)
        )
        guard let session = LauncherCommandSession.promptingForMissingRequired(
            steps: [step],
            baseTarget: .command(id: command.id, boundArguments: input.arguments),
            canSaveAsCommand: true,
            snapshot: environment.capturePipelineContext(input)
        ) else {
            return false
        }
        launcherSession.open(LauncherPresentationState(
            tab: .commands,
            pathScope: nil,
            query: "",
            querySelection: .end,
            selectionToken: UUID(),
            commandSession: session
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
        if input.arguments[LayoutSwitchArgs.layout]?.isBoundValue != true {
            return .failed(reason: "Missing required command input: layout.")
        }
        return .failed(reason: "Choose a layout to switch to.")
    }

    func dispatchSwitchGroupCommand(_ input: CommandInvocationInput, canPrompt: Bool) async -> CommandDispatchResult {
        let rawGroup = input.stringArgument(SwitchGroupCommandArgs.group)
        var matchedEntry: JoinedGroupEntry?
        if let raw = rawGroup, let address = SpitiWorkspaceAddress(wireHost: raw) {
            let byAddress = Dictionary(
                environment.joinedGroups.map { entry in
                    (entry.isLocalOnly ? .defaultLocal : SpitiWorkspaceAddress.forWorkspaceName(entry.name), entry)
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

    func dispatchDeleteCommand(_ input: CommandInvocationInput, canPrompt: Bool) async -> CommandDispatchResult {
        let rawIDs = input.arguments[DeleteCommandArgs.command]?.stringArrayValues ?? []
        if store.groupID == nil, !rawIDs.isEmpty {
            var requested = Set<String>()
            let ids = rawIDs.filter { requested.insert($0).inserted }
            let files = ids.compactMap { store.commandCatalog.savedCommand(id: $0) }
            guard files.count == ids.count else {
                return .failed(reason: "A saved command is unavailable. Reopen the picker.")
            }
            do {
                for file in files {
                    try store.notes.deleteCommandFile(path: file.id, revision: file.revision.revision)
                    store.settings.commandFileDidChange(at: file.id)
                }
            } catch {
                return .failed(reason: error.localizedDescription)
            }
            await environment.dismissLauncherBeforeCommand()
            environment.showToast(files.count == 1 ? "Deleted 1 saved command" : "Deleted \(files.count) saved commands")
            return .executed(.array(ids.map(CommandValue.string)))
        }
        var matchedIDs: [UUID] = []
        var seen: Set<UUID> = []
        for raw in rawIDs {
            if let uuid = UUID(uuidString: raw),
               CompositeCommandRegistry.shared.pipeline(id: uuid) != nil,
               seen.insert(uuid).inserted {
                matchedIDs.append(uuid)
            }
        }
        guard !matchedIDs.isEmpty else {
            if promptIfMissingRequiredParameter(for: BuiltInExecutableCommands.deleteCommand, input: input, canPrompt: canPrompt) {
                return .executed(nil)
            }
            return .failed(reason: "Choose one or more saved commands to delete.")
        }
        await environment.dismissLauncherBeforeCommand()
        for uuid in matchedIDs {
            let target = CommandTarget.pipeline(id: uuid)
            if store.launcherPins.isPinned(target) {
                store.launcherPins.togglePin(target)
            }
            CompositeCommandRegistry.shared.delete(id: uuid)
        }
        let count = matchedIDs.count
        environment.showToast(count == 1 ? "Deleted 1 saved command" : "Deleted \(count) saved commands")
        return .executed(.array(matchedIDs.map { .string($0.uuidString.lowercased()) }))
    }

    func dispatchEditCommand(_ input: CommandInvocationInput, canPrompt: Bool) async -> CommandDispatchResult {
        let rawID = input.arguments[EditCommandArgs.command]?.nonEmptyTrimmedString
        let file = rawID.flatMap { store.commandCatalog.savedCommand(id: $0) }
        let pipeline = rawID.flatMap(UUID.init(uuidString:)).flatMap {
            CompositeCommandRegistry.shared.pipeline(id: $0)
        }
        guard let rawID, file != nil || pipeline != nil else {
            if promptIfMissingRequiredParameter(for: BuiltInExecutableCommands.editCommand, input: input, canPrompt: canPrompt) {
                return .executed(nil)
            }
            return .failed(reason: "Choose a saved command to edit.")
        }

        let newName = input.arguments[EditCommandArgs.name]?.nonEmptyTrimmedString
        let hasIconArgument = input.arguments[EditCommandArgs.icon] != nil
        let newIcon = input.arguments[EditCommandArgs.icon]?.nonEmptyTrimmedString

        guard newName != nil || hasIconArgument else {
            if canPrompt {
                let editDesc = BuiltInExecutableCommands.editCommand
                let boundArgs: [String: CommandValue] = [EditCommandArgs.command: .string(rawID)]
                let step = CommandBindingStep(
                    commandID: editDesc.id,
                    title: editDesc.title,
                    systemImage: editDesc.systemImage,
                    footerVerb: BuiltInExecutableCommands.editCommandDefinition.launcherFooterVerb,
                    parameterSummary: editDesc.parameterSummary,
                    baseParameters: editDesc.parameters,
                    outputFields: editDesc.outputFields,
                    arguments: boundArgs.mapValues(CommandStepArgument.literal)
                )
                var snapshot = environment.capturePipelineContext(input)
                snapshot.commandEditRevision = file?.revision
                let session = LauncherCommandSession(
                    steps: [step],
                    activeStepIndex: 0,
                    mode: .parameterList,
                    selectedRowID: LauncherCommandSession.parameterRowID(stepCount: 1, stepIndex: 0, parameterID: EditCommandArgs.name),
                    baseTarget: .command(id: editDesc.id, boundArguments: boundArgs),
                    canSaveAsCommand: file == nil,
                    snapshot: snapshot
                )
                launcherSession.open(LauncherPresentationState(
                    tab: .commands,
                    pathScope: nil,
                    query: "",
                    querySelection: .end,
                    selectionToken: UUID(),
                    commandSession: session
                ))
                return .executed(nil)
            }
            return .failed(reason: "Provide a new name or icon to update.")
        }

        if let file {
            if let expected = input.pipelineExecution?.snapshot.commandEditRevision, expected != file.revision {
                return .failed(reason: "The saved command changed. Reopen it before editing.")
            }
            do {
                try WorkspaceCommandFileBridge.updateMetadata(
                    file, title: newName, icon: newIcon, replaceIcon: hasIconArgument, in: store.notes
                )
                store.settings.commandFileDidChange(at: file.id)
            } catch {
                return .failed(reason: error.localizedDescription)
            }
            await environment.dismissLauncherBeforeCommand()
            environment.showToast("Updated “\(newName ?? file.title)”")
            return .executed(.string(file.id))
        }

        guard var updated = pipeline else { return .failed(reason: "The saved command is unavailable.") }
        if let newName {
            updated.title = newName
        }
        if hasIconArgument {
            updated.icon = newIcon
        }

        let descriptorLookup: (String) -> ExecutableCommandDescriptor? = { [store] commandID in
            store.commandCatalog.command(id: commandID)
        }
        let inputs = updated.steps.compactMap { step -> CommandPipelineStep.SchemaInput? in
            guard let command = descriptorLookup(step.commandID) else { return nil }
            return step.schemaInput(for: command.parameters)
        }
        let schemas = await store.commandCatalog.resolveStepSchemas(
            inputs,
            snapshot: environment.capturePipelineContext(input)
        )
        guard CompositeCommandRegistry.shared.save(updated, descriptor: descriptorLookup, schemas: schemas) else {
            return .failed(reason: "Could not save changes to “\(updated.title)”.")
        }
        await environment.dismissLauncherBeforeCommand()
        environment.showToast("Updated “\(updated.title)”")
        return .executed(.string(updated.id.uuidString.lowercased()))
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
        let canPrompt = input.allowPrompt && input.pipelineExecution == nil
        let launcherToken = canPrompt && launcherSession.isOpen
            ? launcherSession.presentation.selectionToken : nil
        let canProceed = {
            guard let launcherToken else { return true }
            return launcherSession.isOpen && launcherSession.presentation.selectionToken == launcherToken
        }

        switch target {
        case .command(let id):
            if WorkspaceCommandFileBridge.contains(id) {
                guard store.groupID == nil else { return .staleTarget(label: "Saved command") }
                do {
                    let saved = try WorkspaceCommandFileBridge.read(id, from: store.notes, resolveBindings: true)
                    var accepted = snapshot
                    accepted.savedCommandRevision = saved.revision
                    return await dispatchSavedSteps(
                        saved.steps, title: saved.title, target: target, input: input,
                        snapshot: accepted, canPrompt: canPrompt, canProceed: canProceed
                    )
                } catch CommandFileError.Invalid(let detail) {
                    return .unavailable(reason: detail)
                } catch {
                    return .staleTarget(label: "Saved command")
                }
            }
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
                    effectiveSelection = store.pluginHost.editorSelection(sceneID: sceneID, paneID: input.sourcePaneID)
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
                        let step = CommandBindingStep(
                            commandID: hostCmd.canonicalCommandID,
                            title: hostCmd.displayTitle,
                            systemImage: hostCmd.command.systemImage,
                            parameterSummary: hostCmd.command.parameterSummary,
                            baseParameters: hostCmd.command.parameters,
                            pluginDynamicGroups: dynamicGroups,
                            outputFields: hostCmd.command.outputFields,
                            arguments: resolvedArgs.mapValues(CommandStepArgument.literal)
                        )
                        if let session = LauncherCommandSession.promptingForMissingRequired(
                            steps: [step],
                            baseTarget: .command(id: hostCmd.canonicalCommandID, boundArguments: resolvedArgs),
                            canSaveAsCommand: true,
                            snapshot: snapshot
                        ) {
                            let initialQuery: String
                            if case .parameterValue = session.mode,
                               let activeParam = session.activeParameter,
                               activeParam.kind == .path {
                                initialQuery = activeParam.placeholder
                            } else {
                                initialQuery = ""
                            }
                            launcherSession.open(LauncherPresentationState(
                                tab: .commands,
                                pathScope: nil,
                                query: initialQuery,
                                querySelection: initialQuery.isEmpty ? .end : .selectAll,
                                selectionToken: UUID(),
                                commandSession: session
                            ))
                            return .executed(nil)
                        }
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
            return await dispatchSavedSteps(
                pipeline.steps, title: pipeline.title, target: target, input: input,
                snapshot: snapshot, canPrompt: canPrompt, canProceed: canProceed
            )
        }
    }

    private func dispatchSavedSteps(
        _ savedSteps: [CommandPipelineStep],
        title: String, target: CommandTarget, input: CommandInvocationInput,
        snapshot: CommandPipelineRunner.SnapshotContext,
        canPrompt: Bool, canProceed: () -> Bool
    ) async -> CommandDispatchResult {
        guard input.pipelineExecution == nil else {
            return .failed(reason: "A saved command cannot contain another saved command.")
        }
        let pipelineID: UUID?
        if case .pipeline(let id) = target { pipelineID = id } else { pipelineID = nil }
        let steps: [CommandPipelineStep]
        do {
            steps = try CommandPipelineRunner.bindRuntimeInputs(input.arguments, to: savedSteps)
        } catch {
            return .failed(reason: error.localizedDescription)
        }
        let descriptors = WorkspaceCommandRouter.shared.saveableCommandCatalog(pluginHost: store.pluginHost)
        let byID = Dictionary(descriptors.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if let reason = CommandPipeline.unavailableStepReason(in: steps, descriptor: { byID[$0] }) {
            return .unavailable(reason: reason)
        }
        if snapshot.savedCommandRevision != nil,
           let dynamicStep = steps.first(where: { step in
               byID[step.commandID]?.parameters.contains { $0.definesDynamicParameters == true } == true
           }) {
            return .unavailable(reason: "Saved command schema verification is unavailable for \(dynamicStep.commandID).")
        }
        if let reason = CommandPipeline.validateBindings(in: steps, descriptor: { byID[$0] }) {
            return .failed(reason: reason)
        }
        if let reason = steps.lazy.compactMap({ step in
            byID[step.commandID].flatMap { CommandAdmission.modeUnavailableReason(for: $0, mode: input.mode) }
        }).first {
            return .unavailable(reason: reason)
        }
        let stepInputs = steps.compactMap { step -> CommandPipelineStep.SchemaInput? in
            guard let command = byID[step.commandID] else { return nil }
            return step.schemaInput(
                for: command.parameters,
                implicitArguments: input.implicitArguments(for: command.parameters)
            )
        }
        let schemaSnapshot = await store.commandCatalog.resolveStepSchemas(stepInputs, snapshot: snapshot)
        guard !Task.isCancelled, canProceed() else { return .unavailable(reason: "Command cancelled") }
        guard snapshot.savedCommandRevision?.matches(store.notes) != false else {
            return .unavailable(reason: "The saved command changed. Run it again.")
        }
        if let unknown = CommandPipeline.unrecognizedBindingKey(
            in: steps, descriptor: { byID[$0] }, schemas: schemaSnapshot,
            implicitArguments: { input.implicitArguments(for: $0.parameters) }
        ) {
            return .failed(reason: "Unknown command input '\(unknown)'.")
        }
        let schemasByStepID = schemaSnapshot.byStepID
        let groupsByStepID = schemaSnapshot.groupsByStepID
        let missing = CommandPipeline.unboundRequiredSlots(
            in: steps,
            descriptor: { byID[$0] },
            dynamicParameters: schemasByStepID,
            implicitInputs: { Set(input.implicitArguments(for: $0.parameters).keys) }
        )
        if !missing.isEmpty {
            if canPrompt {
                let bindingSteps = steps.map { step -> CommandBindingStep in
                    let desc = byID[step.commandID]
                    let params = store.commandCatalog.parameters(
                        forCommandID: step.commandID,
                        boundArguments: step.literalArguments
                    )
                    return CommandBindingStep(
                        id: step.id,
                        commandID: step.commandID,
                        title: desc?.title ?? "Unavailable Command",
                        systemImage: desc?.systemImage ?? "command",
                        parameterSummary: desc?.parameterSummary,
                        baseParameters: params.isEmpty ? (desc?.parameters ?? []) : params,
                        pluginDynamicGroups: groupsByStepID[step.id] ?? [],
                        outputFields: desc?.outputFields ?? [],
                        arguments: step.arguments
                    )
                }
                guard !Task.isCancelled, canProceed() else { return .unavailable(reason: "Command cancelled") }
                if let session = LauncherCommandSession.promptingForMissingRequired(
                    steps: bindingSteps,
                    baseTarget: target,
                    savedPipelineID: pipelineID,
                    savedPipelineTitle: title,
                    canSaveAsCommand: pipelineID != nil,
                    snapshot: snapshot
                ) {
                    launcherSession.open(LauncherPresentationState(
                        tab: .commands,
                        pathScope: nil,
                        query: "",
                        querySelection: .end,
                        selectionToken: UUID(),
                        commandSession: session
                    ))
                    return .executed(nil)
                }
            }
            let keys = missing.map(\.runtimeInputKey).joined(separator: ", ")
            return .failed(reason: "Missing required command inputs: \(keys).")
        }
        let keepsLauncherOpen = steps.count == 1 && steps[0].commandID == CommandID.launcher
        if input.mode == .interactive && !keepsLauncherOpen {
            await environment.dismissLauncherBeforeCommand()
        }
        return await environment.executePipelineSteps(steps, snapshot, true)
    }
}
