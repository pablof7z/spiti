import Foundation
import SpitiPluginKit
import SwiftUI

extension WorkspaceRootView {
    private func selection(in logicalPath: String?) -> PluginEditorSelection? {
        guard let logicalPath, let selection = store.pluginHost.liveEditorSelection,
              CanonicalLogicalPath(selection.logicalPath) == CanonicalLogicalPath(logicalPath) else {
            return nil
        }
        return selection
    }

    func capturePipelineContext(_ input: CommandInvocationInput) -> CommandPipelineRunner.SnapshotContext {
        let useEditor = input.allowsAmbientEditorContext
        let path = input.logicalPath ?? (useEditor ? store.pluginHost.selectedLogicalPath : nil)
        #if targetEnvironment(macCatalyst)
        let sourcePane = input.sourcePaneID ?? layoutController.activePaneID
        #else
        let sourcePane = input.sourcePaneID
        #endif
        return CommandPipelineRunner.SnapshotContext(
            mode: input.mode,
            logicalPath: path,
            selection: useEditor ? selection(in: path) : nil,
            invocationContext: input.invocationContext,
            sourcePaneID: sourcePane,
            creationDirectory: commandCreationDirectory(for: path, useActiveDirectory: useEditor)
        )
    }

    /// Executes a `[CommandPipelineStep]` sequence through `CommandPipelineRunner` with
    /// pre-Step-0 context snapshotting and `.pendingURI` rollback on downstream failure.
    func executePipelineSteps(
        _ steps: [CommandPipelineStep],
        snapshot: CommandPipelineRunner.SnapshotContext,
        validatePipeline: Bool = true
    ) async -> CommandDispatchResult {
        let execution = CommandPipelineExecution(
            snapshot: snapshot, workspaceToken: commandBridge.commandToken,
            workspaceGroupID: store.groupID, isMultiStep: steps.count > 1
        )
        let sceneID = commandBridge.registeredSceneID ?? ActiveSceneTracker.registrationID(for: windowSceneID)
        let definitions = store.pluginHost.withCommandContext(path: snapshot.logicalPath, selection: snapshot.selection) {
            WorkspaceCommandRouter.shared.saveableCommandCatalog(pluginHost: store.pluginHost)
        }
        let byID = Dictionary(definitions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for step in steps {
            if let desc = byID[step.commandID],
               let reason = CommandAdmission.modeUnavailableReason(for: desc, mode: snapshot.mode) {
                if snapshot.mode == .interactive { showCommandPaletteToast(reason) }
                return .unavailable(reason: reason)
            }
        }
        if validatePipeline, let reason = CommandPipeline.unavailableStepReason(in: steps, descriptor: { byID[$0] }) {
            if snapshot.mode == .interactive { showCommandPaletteToast(reason) }
            return .unavailable(reason: reason)
        }
        let invocation = CommandInvocationInput(mode: snapshot.mode, logicalPath: snapshot.logicalPath)
        let schemas: [UUID: [CommandParameter]]
        if validatePipeline {
            let host = store.pluginHost
            schemas = await host.withActiveScene(sceneID) {
                await host.withCommandContext(path: snapshot.logicalPath, selection: snapshot.selection) {
                    await ParameterizedCommandCatalog.resolvedPipelineStepSchemas(
                        for: steps, pluginHost: host, descriptor: { byID[$0] },
                        implicitArguments: { invocation.implicitArguments(for: $0.parameters) }
                    )
                }
            }
        } else {
            schemas = [:]
        }
        guard !Task.isCancelled else { return .failed(reason: "Pipeline cancelled.") }
        if let reason = CommandPipeline.validateBindings(in: steps, descriptor: { byID[$0] }) {
            if snapshot.mode == .interactive { showCommandPaletteToast(reason) }
            return .failed(reason: reason)
        }
        let implicitInputs: (ExecutableCommandDescriptor) -> Set<String> = {
            Set(invocation.implicitArguments(for: $0.parameters).keys)
        }
        if let missing = CommandPipeline.unboundRequiredSlots(
            in: steps,
            descriptor: { byID[$0] },
            dynamicParameters: schemas,
            implicitInputs: implicitInputs
        ).first {
            let reason = "Step \(missing.stepIndex + 1) requires a value for '\(missing.parameter.placeholder)'."
            if snapshot.mode == .interactive { showCommandPaletteToast(reason) }
            return .failed(reason: reason)
        }
        let dynamicParamsByCommandID: [String: [CommandParameter]] = steps.reduce(into: [:]) { acc, step in
            if let resolved = schemas[step.id] {
                acc[step.commandID, default: []].append(contentsOf: resolved)
            }
        }
        let result = await CommandPipelineRunner.run(
            steps: steps,
            snapshot: snapshot,
            descriptor: { byID[$0] },
            dynamicParameters: schemas,
            implicitInputs: implicitInputs,
            readOutput: { commandID, field, value in byID[commandID]?.outputValue(field, from: value) },
            isOptionalParameter: { commandID, parameterID in
                if let param = byID[commandID]?.parameters.first(where: { $0.id == parameterID }) {
                    return param.isOptional
                }
                if let dynamicParam = dynamicParamsByCommandID[commandID]?.first(where: { $0.id == parameterID }) {
                    return dynamicParam.isOptional
                }
                return false
            },
            executeStep: { index, commandID, arguments, snap in
                var stepInput = CommandInvocationInput(
                    mode: snap.mode,
                    logicalPath: snap.logicalPath,
                    arguments: arguments,
                    invocationContext: snap.invocationContext
                )
                #if targetEnvironment(macCatalyst)
                stepInput.sourcePaneID = index == 0 ? snap.sourcePaneID : layoutController.activePaneID
                #else
                stepInput.sourcePaneID = snap.sourcePaneID
                #endif
                stepInput.pipelineExecution = execution
                stepInput.pipelineStepIndex = index
                stepInput.resolvedDynamicParameters = schemas[steps[index].id]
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
