import Foundation
import SpitiPluginKit
import SwiftUI

/// Stable reference bridge registered on `WorkspaceCommandRouter.shared` and `SpitiPluginHost` per scene.
@MainActor
final class WorkspaceSceneCommandBridge: WorkspaceCommandDispatcher, CommandTargetCatalog {
    var dispatchHandler: ((CommandTarget, CommandInvocationInput) async -> CommandDispatchResult)?
    var dismissLauncherHandler: (() -> Void)?
    var catalogHandler: ((CommandTarget) -> ResolvedCommandTargetInfo)?
    var pluginDescriptorsHandler: (() -> [AppCommandDescriptor])?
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

    func activePluginCommandDescriptors() -> [AppCommandDescriptor] {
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
}

extension WorkspaceRootView {
    /// Projects active Swift UI plugin commands into wire `AppCommandDescriptor`s with real
    /// `producesOutput` and `inputSchema: [String: CommandValue]`.
    func buildActivePluginCommandDescriptors() -> [AppCommandDescriptor] {
        store.pluginHost.launcherCommands().map { hostCmd in
            let schema = Dictionary(
                uniqueKeysWithValues: hostCmd.command.parameters.map {
                    ($0.id, CommandValue.string($0.semanticType.rawValue))
                }
            )
            return AppCommandDescriptor(
                id: hostCmd.canonicalCommandID,
                title: hostCmd.command.title,
                description: hostCmd.command.subtitle ?? hostCmd.command.title,
                scope: hostCmd.command.acceptsPathParameter ? "path" : "window",
                executionMode: "ui",
                inputSchema: schema,
                producesOutput: hostCmd.command.producesOutput,
                available: true,
                unavailableReason: nil,
                source: "mac_app"
            )
        }
    }

    /// Pure execution path for plugin launcher commands (used by interactive Omnibar,
    /// `CommandPipelineRunner`, `spiti run`, and hooks). Never touches `launcherSession`.
    func executePluginLauncherCommand(
        _ hostCmd: SpitiPluginHost.HostPluginLauncherCommand,
        input: CommandInvocationInput,
        contextSelection: PluginEditorSelection?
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
            logicalPath: input.logicalPath ?? store.pluginHost.selectedLogicalPath,
            selection: contextSelection,
            invocationContext: input.invocationContext,
            arguments: resolvedArgs
        )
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
    func executeOpenURICommand(input: CommandInvocationInput) -> CommandDispatchResult {
        let rawURI = input.stringArgument("uri")
        let explicitTarget = input.stringArgument("target")
        let disposition = BuiltInExecutableCommands.parseDisposition(input.stringArgument("disposition"))
            ?? input.disposition
            ?? .currentPane
        let widthSpec = PaneWidthSpec.parse(input.stringArgument("width"))

        let resolvedSelection: WorkspaceSidebarSelection
        let resolvedURIValue: CommandValue

        if let rawURI {
            if let resolved = WorkspaceNavigator.resolveURL(rawURI, pluginHost: store.pluginHost) {
                switch resolved.destination {
                case .browser:
                    resolvedSelection = .web(url: resolved.url.absoluteString)
                    resolvedURIValue = .string(resolved.url.absoluteString)
                case .plugin(let pane):
                    resolvedSelection = .pluginPane(pane.descriptor)
                    resolvedURIValue = .string(resolved.url.absoluteString)
                case .system:
                    openURL(resolved.url)
                    return .executed(.object(["pane": .null, "uri": .string(resolved.url.absoluteString)]))
                }
            } else if case .note(let storagePath, let isArchived) = store.resolveTarget(forLogicalPath: rawURI), !isArchived {
                // Also support workspace-relative logical paths passed to open-uri.
                resolvedSelection = .note(path: storagePath)
                resolvedURIValue = .string(rawURI)
            } else {
                return .failed(reason: "Unsupported or invalid URI: \(rawURI)")
            }
        } else {
            let title = explicitTarget.map { "Waiting for \($0)…" } ?? "Waiting for command…"
            resolvedSelection = .pendingURI(title: title)
            resolvedURIValue = .null
        }

        let resolvedPaneTarget: String
        #if targetEnvironment(macCatalyst)
        resolvedPaneTarget = layoutController.openOrReuseTargetPane(
            selection: resolvedSelection,
            explicitTargetName: explicitTarget,
            disposition: disposition,
            widthSpec: widthSpec,
            rootContainerWidth: macSplitContainerSize.width
        )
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
        resolvedPaneTarget = explicitTarget ?? "main"
        #endif

        return .executed(.object([
            "pane": .string(resolvedPaneTarget),
            "uri": resolvedURIValue,
        ]))
    }

    /// Executes a `[CommandPipelineStep]` sequence through `CommandPipelineRunner` with
    /// pre-Step-0 context snapshotting and `.pendingURI` rollback on downstream failure.
    func executePipelineSteps(
        _ steps: [CommandPipelineStep],
        input: CommandInvocationInput,
        runtimeInputs: [String: CommandValue] = [:]
    ) async -> CommandDispatchResult {
        let snapshotPath = input.logicalPath ?? store.pluginHost.selectedLogicalPath
        let snapshotSelection = store.pluginHost.editor.currentSelection
        let snapshot = CommandPipelineRunner.SnapshotContext(
            mode: input.mode,
            logicalPath: snapshotPath,
            selection: snapshotSelection,
            invocationContext: input.invocationContext,
            disposition: input.disposition
        )
        let result = await CommandPipelineRunner.run(
            steps: steps,
            snapshot: snapshot,
            runtimeInputs: runtimeInputs,
            executeStep: { _, commandID, arguments, snap in
                let stepInput = CommandInvocationInput(
                    mode: .programmatic,
                    logicalPath: snap.logicalPath,
                    arguments: arguments,
                    invocationContext: snap.invocationContext,
                    disposition: BuiltInExecutableCommands.parseDisposition(arguments["disposition"]?.stringValue)
                )
                return await dispatchCommandTargetAsync(
                    .command(id: commandID),
                    input: stepInput,
                    overrideSelection: snap.selection
                )
            },
            rollbackPendingPanes: { pendingTargets in
                #if targetEnvironment(macCatalyst)
                layoutController.closePendingPanes(matchingTargets: pendingTargets)
                #endif
            }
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
        input: CommandInvocationInput,
        overrideSelection: PluginEditorSelection? = nil
    ) async -> CommandDispatchResult {
        let (normalizedTarget, mergedArgs) = target.normalizedForDispatch(merging: input.arguments)
        var effectiveInput = input
        effectiveInput.arguments = mergedArgs

        switch normalizedTarget {
        case .command(let id):
            let normID = CommandID.normalize(id)
            if normID == CommandID.openURI {
                if effectiveInput.mode == .interactive {
                    launcherSession.dismiss()
                }
                return executeOpenURICommand(input: effectiveInput)
            }
            if let hostCmd = store.pluginHost.launcherCommands().first(where: { $0.canonicalCommandID == normID }) {
                let selection = overrideSelection ?? store.pluginHost.editor.currentSelection
                let outcome = await executePluginLauncherCommand(
                    hostCmd,
                    input: effectiveInput,
                    contextSelection: selection
                )
                switch outcome {
                case .executed(let value):
                    if effectiveInput.mode == .interactive {
                        launcherSession.dismiss()
                    }
                    return .executed(value)
                case .missingParameters(let dynamic, let firstUnbound, let resolvedArgs):
                    if effectiveInput.mode == .interactive {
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
                                contextLogicalPath: effectiveInput.logicalPath ?? store.pluginHost.selectedLogicalPath,
                                contextSelection: selection
                            )
                        ))
                        return .executed(nil)
                    }
                    let missingID = (hostCmd.command.parameters + dynamic)[firstUnbound].id
                    return .failed(reason: "Missing required parameter '\(missingID)' for \(hostCmd.canonicalCommandID)")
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
                disposition: effectiveInput.disposition
            )

        case .pipeline(let pipelineID):
            guard let pipeline = KeymapStore.shared.pipeline(id: pipelineID) else {
                let label = KeymapStore.shared.title(for: normalizedTarget)
                if effectiveInput.mode == .interactive {
                    showCommandPaletteToast("Composite command not found: \(label)")
                }
                return .staleTarget(label: label)
            }
            let askSlots = pipeline.askSlots()
            if effectiveInput.mode == .interactive, !askSlots.isEmpty {
                let snapPath = effectiveInput.logicalPath ?? store.pluginHost.selectedLogicalPath
                let snapSel = overrideSelection ?? store.pluginHost.editor.currentSelection
                let descriptors = store.pluginHost.executableCommandDescriptors()
                let compSteps: [LauncherCompositionStep] = pipeline.steps.map { step in
                    let desc = descriptors.first(where: { $0.id == step.commandID })
                    let params = desc?.parameters ?? []
                    let firstAskIdx = params.firstIndex { param in
                        if case .ask = step.arguments[param.id] { return true }
                        return false
                    } ?? params.count
                    return LauncherCompositionStep(
                        id: step.id,
                        canonicalCommandID: step.commandID,
                        title: desc?.title ?? step.commandID,
                        parameterSummary: desc?.parameterSummary,
                        baseParameters: params,
                        outputFields: desc?.outputFields ?? [],
                        boundArguments: step.arguments,
                        activeParameterIndex: firstAskIdx
                    )
                }
                let firstAskStep = askSlots[0].stepIndex
                launcherSession.open(LauncherPresentationState(
                    spec: LauncherPresetSpec(tab: .commands, pathScope: nil, query: ""),
                    querySelection: .end,
                    selectionToken: UUID(),
                    composition: LauncherPipelineComposition(
                        steps: compSteps,
                        activeStepIndex: firstAskStep,
                        isPickingNextPipeCommand: false,
                        savedPipelineID: pipeline.id,
                        savedPipelineTitle: pipeline.title,
                        contextLogicalPath: snapPath,
                        contextSelection: snapSel
                    )
                ))
                return .executed(nil)
            }
            if effectiveInput.mode == .interactive {
                launcherSession.dismiss()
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
