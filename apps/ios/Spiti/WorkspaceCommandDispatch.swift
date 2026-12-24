import Foundation
import SpitiPluginKit
import SwiftUI

/// Stable reference bridge registered on `WorkspaceCommandRouter.shared` and `SpitiPluginHost` per scene.
@MainActor
final class WorkspaceSceneCommandBridge: WorkspaceCommandDispatcher, CommandTargetCatalog {
    var dispatchHandler: ((CommandTarget, CommandInvocationInput) async -> CommandDispatchResult)?
    var dismissLauncherHandler: (() -> Void)?
    var catalogHandler: ((CommandTarget) -> ResolvedCommandTargetInfo)?
    var pluginDescriptorsHandler: (() -> [ExecutableCommandDescriptor])?
    var registeredSceneID: String?
    var commandToken: UUID = UUID()
    var pluginToken: UUID = UUID()
    var onOpenPluginPath: ((String, PluginOpenDisposition?) -> Void)?
    var onOpenPluginURL: ((URL) -> Void)?
    var onOpenPluginTarget: ((PluginNavigationTarget, PluginOpenDisposition?, Bool) -> Void)?
    var onUpdatePluginPane: ((UUID, String?, String?) -> Void)?
    var onOwnsPane: ((UUID) -> Bool)?
    var onSelectedLogicalPath: (() -> String?)?
    var onPresentPluginSheet: ((IdentifiedPluginSheet) -> Void)?
    var onDismissPluginSheet: (() -> Void)?

    func makeScenePluginRouter() -> ScenePluginRouter {
        ScenePluginRouter(
            openPath: { [weak self] logicalPath, disposition in
                self?.onOpenPluginPath?(logicalPath, disposition)
            },
            openURL: { [weak self] url in
                self?.onOpenPluginURL?(url)
            },
            openPluginTarget: { [weak self] target, disposition, revealIfOpen in
                self?.onOpenPluginTarget?(target, disposition, revealIfOpen)
            },
            updatePluginPane: { [weak self] paneID, title, payloadJSON in
                self?.onUpdatePluginPane?(paneID, title, payloadJSON)
            },
            ownsPane: { [weak self] paneID in
                self?.onOwnsPane?(paneID) ?? false
            },
            selectedLogicalPath: { [weak self] in
                self?.onSelectedLogicalPath?()
            },
            presentSheet: { [weak self] sheet in
                self?.onPresentPluginSheet?(sheet)
            },
            dismissSheet: { [weak self] in
                self?.onDismissPluginSheet?()
            }
        )
    }

    func dispatch(_ target: CommandTarget, input: CommandInvocationInput) async -> CommandDispatchResult {
        guard let dispatchHandler else {
            return .unavailable(reason: "Workspace unavailable")
        }
        return await dispatchHandler(target, input)
    }

    func dismissLauncherIfOpen() {
        dismissLauncherHandler?()
    }

    func resolveInfo(for target: CommandTarget) -> ResolvedCommandTargetInfo {
        catalogHandler?(target) ?? ResolvedCommandTargetInfo(
            title: KeymapStore.shared.title(for: target),
            subtitle: nil,
            systemImage: "command",
            isStale: false
        )
    }

    func activePluginCommandDescriptors() -> [ExecutableCommandDescriptor] {
        pluginDescriptorsHandler?() ?? []
    }
}

/// Pure result of executing a parameterized plugin command without touching `launcherSession`.
enum PluginCommandExecutionOutcome {
    case executed(CommandValue?)
    case missingParameters(
        dynamicParameters: [PluginCommandParameter],
        firstUnboundIndex: Int,
        resolvedArguments: [String: CommandValue]
    )
    case failed(String)
    case cancelled
}

extension WorkspaceRootView {
    private func selection(in logicalPath: String?) -> PluginEditorSelection? {
        guard let logicalPath, let selection = store.pluginHost.editor.currentSelection,
              CanonicalLogicalPath(selection.logicalPath) == CanonicalLogicalPath(logicalPath) else {
            return nil
        }
        return selection
    }

    private func capturePipelineContext(_ input: CommandInvocationInput) -> CommandPipelineRunner.SnapshotContext {
        let path = input.logicalPath ?? store.pluginHost.selectedLogicalPath
        return CommandPipelineRunner.SnapshotContext(
            mode: input.mode,
            logicalPath: path,
            selection: selection(in: path),
            invocationContext: input.invocationContext,
            disposition: input.disposition,
            sourcePaneID: input.sourcePaneID,
            creationDirectory: commandCreationDirectory(for: path)
        )
    }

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
        var resolvedArgs = input.arguments
        if input.mode == .programmatic,
           let rawPath = input.logicalPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawPath.isEmpty,
           let pathParam = hostCmd.command.parameters.first(where: { $0.kind == .path }),
           resolvedArgs[pathParam.id]?.isBoundValue != true {
            resolvedArgs[pathParam.id] = .string(rawPath)
        }

        let dynamic = await store.pluginHost.dynamicParameters(
            for: hostCmd.canonicalCommandID,
            boundArguments: resolvedArgs
        )
        guard !Task.isCancelled, canProceed() else { return .cancelled }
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

        let invokingSceneID = commandBridge.registeredSceneID ?? (windowSceneID ?? "default")
        let invocation = PluginCommandInvocation(
            logicalPath: invocationPath,
            selection: contextSelection,
            invocationContext: input.invocationContext,
            arguments: resolvedArgs
        )
        await beforePerform()
        guard !Task.isCancelled else { return .cancelled }
        do {
            let value = try await store.pluginHost.withActiveScene(invokingSceneID) {
                try await hostCmd.command.perform(invocation, input.disposition?.pluginOpenDisposition)
            }
            return .executed(value)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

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
        if input.mode == .interactive || input.resolvedURI != nil {
            await prepareURICommandNavigation()
        }
        return await executeOpenURICommand(input: input)
    }

    /// Single scene-side executor for `workspace.open-uri`.
    /// Accepts optional `uri`, optional `target` (named pane or prior pane UUID),
    /// optional `disposition` (`current-pane`, `split-right`, `split-below`, `new-tab`, `background-tab`, `new-window`),
    /// and optional `width` (fraction `0..<1` or pixels).
    /// Returns `{"pane": "<resolved-target>", "uri": "<uri-or-null>"}`.
    func executeOpenURICommand(input: CommandInvocationInput) async -> CommandDispatchResult {
        let arguments: OpenURIArguments
        do {
            arguments = try OpenURIArguments(input.arguments)
        } catch {
            return .failed(reason: error.localizedDescription)
        }
        let rawURI = arguments.uri
        let explicitTarget = arguments.target
        let requestedDisposition = arguments.disposition ?? input.disposition
        var disposition = requestedDisposition ?? .currentPane

        let resolvedSelection: WorkspaceSidebarSelection
        let resolvedURIValue: CommandValue
        #if !targetEnvironment(macCatalyst)
        guard !arguments.hasPaneOptions else {
            return .unavailable(reason: "Named panes and pane sizing are available on Mac.")
        }
        if let requestedDisposition, requestedDisposition != .currentPane, requestedDisposition != .externalApp {
            return .unavailable(reason: "This device opens links in the current workspace.")
        }
        var resolvedPluginTarget: PluginNavigationTarget?
        #endif

        if let rawURI {
            if let url = URL(string: rawURI), let route = WorkspaceOwnedURI(url: url) {
                guard !arguments.hasPaneOptions else {
                    return .unavailable(reason: "Workspace links select their own workspace.")
                }
                if case .note(let link) = route {
                    let effective = requestedDisposition ?? link.disposition
                    #if !targetEnvironment(macCatalyst)
                    if let effective, effective != .currentPane {
                        return .unavailable(reason: "This device opens links in the current workspace.")
                    }
                    #endif
                    if link.matches(
                        groupID: store.groupID, groupName: store.groupName,
                        matchesLocalWhenUnspecified: true
                    ), link.groupID != nil || link.groupName != nil || store.groupID == nil,
                       effective != .newWindow && effective != .externalApp {
                        let target = link.withDisposition(effective)
                        guard navigateToDeepLink(target, existingOnly: true, sourcePaneID: input.sourcePaneID) else {
                            return .unavailable(reason: "That note is unavailable.")
                        }
                        return .executed(.object(["pane": .null, "uri": .string(rawURI)]))
                    }
                }
                guard input.pipelineExecution?.isComposite != true else {
                    return .unavailable(reason: "This link changes workspace or window and must be opened on its own.")
                }
                #if targetEnvironment(macCatalyst)
                guard let open = WorkspaceCommandRouter.shared.openOwnedURI else {
                    return .unavailable(reason: "Workspace navigation unavailable.")
                }
                switch await open(route, requestedDisposition, input.mode == .interactive) {
                case .executed:
                    return .executed(.object(["pane": .null, "uri": .string(rawURI)]))
                case let failure:
                    return failure
                }
                #else
                if case .folder = route {
                    return .unavailable(reason: "Opening a local folder is available on Mac.")
                }
                guard input.mode == .interactive, let onOpenOwnedURI else {
                    return .unavailable(reason: "This link requires opening another workspace interactively.")
                }
                return await onOpenOwnedURI(route, requestedDisposition)
                #endif
            }
            if let resolved = input.resolvedURI ?? WorkspaceNavigator.resolveURL(rawURI, pluginHost: store.pluginHost) {
                if resolved.destination == .system || disposition == .externalApp {
                    guard !arguments.hasPaneOptions,
                          requestedDisposition == nil || requestedDisposition == .externalApp else {
                        return .unavailable(reason: "This link opens in an external app and cannot be placed in a pane.")
                    }
                    return await WorkspaceNavigator.executeSystemURICommand(resolved) { url in
                        await withCheckedContinuation { continuation in
                            openURL(url) { continuation.resume(returning: $0) }
                        }
                    }
                }
                switch resolved.destination {
                case .browser:
                    resolvedSelection = .web(url: resolved.url.absoluteString)
                    resolvedURIValue = .string(resolved.url.absoluteString)
                case .plugin(let pane):
                    let target = pane.navigationTarget
                    #if !targetEnvironment(macCatalyst)
                    resolvedPluginTarget = target
                    #endif
                    resolvedSelection = .pluginPane(target.descriptor)
                    #if targetEnvironment(macCatalyst)
                    disposition = WorkspaceNavigator.pluginDisposition(for: target, requested: requestedDisposition, surface: .launcher)
                    #endif
                    resolvedURIValue = .string(resolved.url.absoluteString)
                case .system:
                    return .unavailable(reason: "The URI could not be opened.")
                }
            } else if let selection = store.resolveSelection(forDeepLinkPath: rawURI, existingOnly: true) {
                guard disposition != .externalApp else {
                    return .unavailable(reason: "This workspace path opens inside Spiti+.")
                }
                resolvedSelection = selection
                resolvedURIValue = .string(rawURI)
            } else {
                return .failed(reason: "Unsupported or invalid URI: \(rawURI)")
            }
        } else {
            #if !targetEnvironment(macCatalyst)
            return .unavailable(reason: "Opening an empty pane is available on Mac.")
            #else
            let title = explicitTarget.map { "Waiting for \($0)…" } ?? "Waiting for command…"
            resolvedSelection = .pendingURI(title: title)
            resolvedURIValue = .null
            #endif
        }

        let resolvedPaneTarget: CommandValue
        #if targetEnvironment(macCatalyst)
        if disposition == .newWindow {
            guard !arguments.hasPaneOptions else {
                return .unavailable(reason: "Opening a new window does not support a named pane or pane width.")
            }
            guard rawURI != nil, let openInNewWindow = macOpenInNewWindowHandler else {
                return .failed(reason: "Opening a window requires a URI.")
            }
            openInNewWindow(resolvedSelection, false, nil)
            return .executed(.object(["pane": .null, "uri": resolvedURIValue]))
        }
        guard disposition != .externalApp else {
            return .unavailable(reason: "Opening an external app requires a URI.")
        }
        guard let target = layoutController.openOrReuseTargetPane(
            selection: resolvedSelection,
            explicitTargetName: explicitTarget,
            disposition: disposition,
            widthSpec: arguments.width,
            rootContainerWidth: macSplitContainerSize.width,
            availableSize: macSplitContainerSize,
            sourcePaneID: input.sourcePaneID,
            onPendingPaneCreated: { paneID in
                input.pipelineExecution?.onFailure {
                    layoutController.closePendingPane(id: paneID)
                }
            }
        ) else { return .staleTarget(label: explicitTarget ?? "Pane") }
        resolvedPaneTarget = .string(target)
        #else
        guard openURISelection(resolvedSelection, pluginTarget: resolvedPluginTarget, disposition: disposition) else {
            return .unavailable(reason: "That destination is unavailable on this device.")
        }
        resolvedPaneTarget = .null
        #endif

        return .executed(.object([
            "pane": resolvedPaneTarget,
            "uri": resolvedURIValue,
        ]))
    }

    /// Executes a `[CommandPipelineStep]` sequence through `CommandPipelineRunner` with
    /// pre-Step-0 context snapshotting and `.pendingURI` rollback on downstream failure.
    func executePipelineSteps(
        _ steps: [CommandPipelineStep],
        snapshot: CommandPipelineRunner.SnapshotContext,
        isComposite: Bool = true
    ) async -> CommandDispatchResult {
        let definitions = await store.pluginHost.withCommandPath(snapshot.logicalPath) {
            WorkspaceCommandRouter.shared.commandPipelineCatalog(pluginHost: store.pluginHost)
        }
        if let reason = CommandPipeline.validateBindings(
            in: steps, descriptor: { id in definitions.first(where: { $0.id == id }) },
            implicitInputs: { command in
                guard snapshot.mode == .programmatic, snapshot.logicalPath != nil,
                      CommandID.isPluginCommand(command.id),
                      let pathParameter = command.parameters.first(where: { $0.kind == .path }) else { return [] }
                return [pathParameter.id]
            }
        ) {
            if snapshot.mode == .interactive { showCommandPaletteToast(reason) }
            return .failed(reason: reason)
        }
        let execution = CommandPipelineExecution(
            snapshot: snapshot, workspaceToken: commandBridge.commandToken,
            workspaceGroupID: store.groupID, isComposite: isComposite
        )
        let sceneID = commandBridge.registeredSceneID ?? (windowSceneID ?? "default")
        let result = await CommandPipelineRunner.run(
            steps: steps,
            snapshot: snapshot,
            executeStep: { _, commandID, arguments, snap in
                var stepInput = CommandInvocationInput(
                    mode: snap.mode,
                    logicalPath: snap.logicalPath,
                    arguments: arguments,
                    invocationContext: snap.invocationContext,
                    disposition: snap.disposition
                )
                stepInput.sourcePaneID = snap.sourcePaneID
                stepInput.pipelineExecution = execution
                return await WorkspaceCommandRouter.shared.dispatch(
                    .command(id: commandID),
                    input: stepInput,
                    sceneID: sceneID
                )
            },
            rollback: execution.rollback
        )
        if snapshot.mode == .interactive {
            switch result {
            case .failed(let reason), .unavailable(let reason):
                showCommandPaletteToast(reason)
            case .staleTarget(let label):
                showCommandPaletteToast("Target not found: \(label)")
            case .executed:
                break
            }
        }
        return result
    }

    /// Unified async dispatch entrypoint for this scene (used by `WorkspaceCommandRouter`,
    /// `spiti run`, hooks, Omnibar, and `CommandPipelineRunner`).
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
        let (normalizedTarget, mergedArgs) = target.normalizedForDispatch(merging: input.arguments)
        var effectiveInput = input
        effectiveInput.arguments = mergedArgs
        let canPrompt = effectiveInput.mode == .interactive && effectiveInput.pipelineExecution == nil
        let launcherToken = canPrompt && launcherSession.isOpen
            ? launcherSession.presentation.selectionToken : nil
        let canProceed = {
            guard let launcherToken else { return true }
            return launcherSession.isOpen && launcherSession.presentation.selectionToken == launcherToken
        }

        switch normalizedTarget {
        case .command(let id):
            let normID = CommandID.normalize(id)
            if let definition = BuiltInExecutableCommands.definition(for: normID) {
                return await definition.dispatch(self, effectiveInput, canPrompt)
            }
            if let hostCmd = store.pluginHost.launcherCommands().first(where: { $0.canonicalCommandID == normID }) {
                let snapshot = effectiveInput.pipelineExecution?.snapshot ?? capturePipelineContext(effectiveInput)
                let outcome = await executePluginLauncherCommand(
                    hostCmd,
                    input: effectiveInput,
                    invocationPath: snapshot.logicalPath,
                    contextSelection: snapshot.selection,
                    canProceed: canProceed,
                    beforePerform: {
                        if effectiveInput.mode == .interactive {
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
                case .failed(let reason):
                    if effectiveInput.mode == .interactive {
                        showCommandPaletteToast(reason)
                    }
                    return .failed(reason: reason)
                }
            }
            return dispatchCommandTargetSync(
                normalizedTarget,
                input: effectiveInput.stringArgument("title") ?? effectiveInput.logicalPath,
                disposition: effectiveInput.disposition,
                sourcePaneID: effectiveInput.sourcePaneID,
                mode: effectiveInput.mode,
                pipelineExecution: effectiveInput.pipelineExecution
            )

        case .pipeline(let pipelineID):
            guard effectiveInput.pipelineExecution == nil else {
                return .failed(reason: "A composite command cannot contain another composite command.")
            }
            guard let pipeline = KeymapStore.shared.pipeline(id: pipelineID) else {
                let label = KeymapStore.shared.title(for: normalizedTarget)
                if effectiveInput.mode == .interactive {
                    showCommandPaletteToast("Composite command not found: \(label)")
                }
                return .staleTarget(label: label)
            }
            let steps = CommandPipelineRunner.bindRuntimeInputs(effectiveInput.arguments, to: pipeline.steps)
            let snapshot = capturePipelineContext(effectiveInput)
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
            if effectiveInput.mode == .interactive {
                await dismissLauncherBeforeCommand()
            }
            return await executePipelineSteps(steps, snapshot: snapshot)

        default:
            return dispatchCommandTargetSync(
                normalizedTarget,
                input: effectiveInput.stringArgument("title") ?? effectiveInput.logicalPath,
                disposition: effectiveInput.disposition,
                sourcePaneID: effectiveInput.sourcePaneID
            )
        }
    }
}
