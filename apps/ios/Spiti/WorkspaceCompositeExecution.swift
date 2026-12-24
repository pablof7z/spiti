import Foundation
import SpitiPluginKit
import SwiftUI

extension WorkspaceRootView {
    private func selection(in logicalPath: String?) -> PluginEditorSelection? {
        guard let logicalPath, let selection = store.pluginHost.editor.currentSelection,
              CanonicalLogicalPath(selection.logicalPath) == CanonicalLogicalPath(logicalPath) else {
            return nil
        }
        return selection
    }

    func capturePipelineContext(_ input: CommandInvocationInput) -> CommandPipelineRunner.SnapshotContext {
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
        let byID = Dictionary(definitions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if isComposite, let unavailable = steps.first(where: { byID[$0.commandID] == nil }) {
            let name = store.commandCatalog.command(id: unavailable.commandID)?.title
                ?? CommandRegistry.builtInsByID[unavailable.commandID]?.title ?? unavailable.commandID
            let reason = "\(name) is unavailable as a composite command step."
            if snapshot.mode == .interactive { showCommandPaletteToast(reason) }
            return .unavailable(reason: reason)
        }
        let invocation = CommandInvocationInput(mode: snapshot.mode, logicalPath: snapshot.logicalPath)
        if let reason = CommandPipeline.validateBindings(
            in: steps, descriptor: { byID[$0] },
            implicitInputs: { Set(invocation.implicitArguments(for: $0.parameters).keys) }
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
}
