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

    /// Single scene-side executor for `workspace.open-uri`.
    /// Accepts optional `uri`, optional `target` (named pane or prior pane UUID),
    /// optional `disposition` (`current-pane`, `split-right`, `split-below`, `new-tab`, `background-tab`, `new-window`),
    /// and optional `width` (fraction `0..<1` or pixels).
    /// Returns `{"pane": "<resolved-target>", "uri": "<uri-or-null>"}`.
    func executeOpenURICommand(input: CommandInvocationInput) async -> CommandDispatchResult {
        let rawURI = input.stringArgument("uri")
        let explicitTarget = input.stringArgument("target")
        let rawDisposition = input.arguments["disposition"]
        let parsedDisposition = OpenDisposition(wireValue: rawDisposition?.stringValue)
        if let rawDisposition, rawDisposition != .null, parsedDisposition == nil {
            return .failed(reason: "Invalid open disposition: \(rawDisposition.displayText)")
        }
        let requestedDisposition = parsedDisposition ?? input.disposition
        let disposition = requestedDisposition ?? .currentPane
        let widthSpec = PaneWidthSpec.parse(input.stringArgument("width"))

        let resolvedSelection: WorkspaceSidebarSelection
        let resolvedURIValue: CommandValue

        if let rawURI {
            if let url = URL(string: rawURI), let route = WorkspaceOwnedURI(url: url) {
                guard explicitTarget == nil else {
                    return .unavailable(reason: "Workspace links select their own workspace.")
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
                guard let onOpenOwnedURI else {
                    return .unavailable(reason: "Workspace navigation unavailable.")
                }
                onOpenOwnedURI(route, requestedDisposition)
                return .executed(.object(["pane": .null, "uri": .string(rawURI)]))
                #endif
            }
            if let resolved = input.resolvedURI ?? WorkspaceNavigator.resolveURL(rawURI, pluginHost: store.pluginHost) {
                if resolved.destination == .system || disposition == .externalApp {
                    let opened = await WorkspaceNavigator.openInSystem(resolved) { url in
                        await withCheckedContinuation { continuation in
                            openURL(url) { continuation.resume(returning: $0) }
                        }
                    }
                    guard opened else { return .failed(reason: "No handler available for URI: \(rawURI)") }
                    return .executed(.object(["pane": .null, "uri": .string(resolved.url.absoluteString)]))
                }
                switch resolved.destination {
                case .browser:
                    resolvedSelection = .web(url: resolved.url.absoluteString)
                    resolvedURIValue = .string(resolved.url.absoluteString)
                case .plugin(let pane):
                    resolvedSelection = .pluginPane(pane.descriptor)
                    resolvedURIValue = .string(resolved.url.absoluteString)
                case .system:
                    return .unavailable(reason: "The URI could not be opened.")
                }
            } else if case .note(let storagePath, let isArchived) = store.resolveTarget(forLogicalPath: rawURI), !isArchived {
                // Also support workspace-relative logical paths passed to open-uri.
                resolvedSelection = .note(path: storagePath)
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
            guard rawURI != nil, let openInNewWindow = macOpenInNewWindowHandler else {
                return .failed(reason: "Opening a window requires a URI.")
            }
            openInNewWindow(resolvedSelection, false, nil)
            return .executed(.object(["pane": .null, "uri": resolvedURIValue]))
        }
        let target = layoutController.openOrReuseTargetPane(
            selection: resolvedSelection,
            explicitTargetName: explicitTarget,
            disposition: disposition,
            widthSpec: widthSpec,
            rootContainerWidth: macSplitContainerSize.width,
            availableSize: macSplitContainerSize,
            onPendingPaneCreated: { paneID in
                input.pipelineExecution?.onFailure {
                    layoutController.closePendingPane(id: paneID)
                }
            }
        )
        resolvedPaneTarget = .string(target)
        #else
        if case .note(let path) = resolvedSelection {
            openEntry(path, disposition: disposition)
        } else if case .web(let urlString) = resolvedSelection, let url = URL(string: urlString) {
            openInAppBrowser(url: url, disposition: disposition)
        } else if case .pluginPane(let descriptor) = resolvedSelection {
            openPluginTarget(
                PluginNavigationTarget(descriptor: descriptor),
                disposition: disposition.pluginOpenDisposition,
                revealIfOpen: false
            )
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
        input: CommandInvocationInput,
        runtimeInputs: [String: CommandValue] = [:],
        capturedContext: CommandPipelineRunner.SnapshotContext? = nil
    ) async -> CommandDispatchResult {
        let snapshotPath = input.logicalPath ?? store.pluginHost.selectedLogicalPath
        let snapshotSelection = selection(in: snapshotPath)
        let snapshot = capturedContext ?? CommandPipelineRunner.SnapshotContext(
            mode: input.mode,
            logicalPath: snapshotPath,
            selection: snapshotSelection,
            invocationContext: input.invocationContext,
            disposition: input.disposition
        )
        let execution = CommandPipelineExecution(
            snapshot: snapshot, creationDirectory: commandCreationDirectory(for: snapshot.logicalPath)
        )
        let sceneID = commandBridge.registeredSceneID ?? (windowSceneID ?? "default")
        let result = await CommandPipelineRunner.run(
            steps: steps,
            snapshot: snapshot,
            runtimeInputs: runtimeInputs,
            executeStep: { _, commandID, arguments, snap in
                var stepInput = CommandInvocationInput(
                    mode: snap.mode,
                    logicalPath: snap.logicalPath,
                    arguments: arguments,
                    invocationContext: snap.invocationContext,
                    disposition: OpenDisposition(wireValue: arguments["disposition"]?.stringValue) ?? snap.disposition
                )
                stepInput.pipelineExecution = execution
                return await WorkspaceCommandRouter.shared.dispatch(
                    .command(id: commandID),
                    input: stepInput,
                    sceneID: sceneID
                )
            },
            rollback: execution.rollback
        )
        if input.mode == .interactive {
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
            if normID == CommandID.openURI {
                if canPrompt, effectiveInput.arguments.isEmpty {
                    let command = BuiltInExecutableCommands.openURI
                    let path = effectiveInput.logicalPath ?? store.pluginHost.selectedLogicalPath
                    let composition = LauncherPipelineComposition(
                        canonicalCommandID: command.id,
                        title: command.title,
                        parameterSummary: command.parameterSummary,
                        baseParameters: command.parameters,
                        outputFields: command.outputFields,
                        contextLogicalPath: path,
                        contextSelection: selection(in: path)
                    )
                    launcherSession.open(LauncherPresentationState(
                        spec: LauncherPresetSpec(tab: .commands, pathScope: nil, query: ""),
                        querySelection: .end,
                        selectionToken: UUID(),
                        composition: composition
                    ))
                    return .executed(nil)
                }
                if effectiveInput.mode == .interactive {
                    launcherSession.dismiss()
                }
                return await executeOpenURICommand(input: effectiveInput)
            }
            if let hostCmd = store.pluginHost.launcherCommands().first(where: { $0.canonicalCommandID == normID }) {
                let invocationPath: String?
                let capturedSelection: PluginEditorSelection?
                if let execution = effectiveInput.pipelineExecution {
                    invocationPath = execution.snapshot.logicalPath
                    capturedSelection = execution.snapshot.selection
                } else {
                    invocationPath = effectiveInput.logicalPath ?? store.pluginHost.selectedLogicalPath
                    capturedSelection = selection(in: invocationPath)
                }
                let outcome = await executePluginLauncherCommand(
                    hostCmd,
                    input: effectiveInput,
                    invocationPath: invocationPath,
                    contextSelection: capturedSelection,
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
                                contextLogicalPath: invocationPath,
                                contextSelection: capturedSelection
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
            let askSlots = pipeline.askSlots()
            if canPrompt, !askSlots.isEmpty {
                let snapPath = effectiveInput.logicalPath ?? store.pluginHost.selectedLogicalPath
                let snapSel = selection(in: snapPath)
                let descriptors = WorkspaceCommandRouter.shared.commandPipelineCatalog(pluginHost: store.pluginHost)
                var compSteps: [LauncherCompositionStep] = []
                for step in pipeline.steps {
                    let desc = descriptors.first { $0.id == step.commandID }
                    let literalArgs = step.arguments.compactMapValues { argument -> CommandValue? in
                        guard case .literal(let value) = argument else { return nil }
                        return value
                    }
                    var dynamic = await store.pluginHost.dynamicParameters(for: step.commandID, boundArguments: literalArgs)
                    let base = desc?.parameters ?? []
                    let known = Set((base + dynamic).map(\.id))
                    for id in step.arguments.keys.sorted() where !known.contains(id) {
                        guard case .ask = step.arguments[id] else { continue }
                        dynamic.append(PluginCommandParameter(id: id, placeholder: id, kind: .text))
                    }
                    compSteps.append(LauncherCompositionStep(
                        id: step.id,
                        canonicalCommandID: step.commandID,
                        title: desc?.title ?? step.commandID,
                        parameterSummary: desc?.parameterSummary,
                        baseParameters: base,
                        dynamicParameters: dynamic,
                        outputFields: desc?.outputFields ?? [],
                        boundArguments: step.arguments
                    ))
                }
                var composition = LauncherPipelineComposition(
                    steps: compSteps,
                    savedPipelineID: pipeline.id,
                    savedPipelineTitle: pipeline.title,
                    contextLogicalPath: snapPath,
                    contextSelection: snapSel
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
            return await executePipelineSteps(
                pipeline.steps,
                input: effectiveInput,
                runtimeInputs: effectiveInput.arguments
            )

        default:
            return dispatchCommandTargetSync(
                normalizedTarget,
                input: effectiveInput.stringArgument("title") ?? effectiveInput.logicalPath,
                disposition: effectiveInput.disposition
            )
        }
    }
}
