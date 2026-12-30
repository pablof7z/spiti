import Foundation
import SpitiPluginKit
import SwiftUI

extension WorkspaceRootView {
    func capturePipelineContext(_ input: CommandInvocationInput) -> CommandPipelineRunner.SnapshotContext {
        let useEditor = input.allowsAmbientEditorContext
        #if targetEnvironment(macCatalyst)
        let sourcePane = input.sourcePaneID ?? layoutController.activePaneID
        #else
        let sourcePane = input.sourcePaneID
        #endif
        let sceneID = commandBridge.registeredSceneID ?? ActiveSceneTracker.registrationID(for: windowSceneID)
        let selection = useEditor ? store.pluginHost.editorSelection(sceneID: sceneID, paneID: sourcePane) : nil
        let scenePath = useEditor ? store.pluginHost.withActiveScene(sceneID) { store.pluginHost.selectedLogicalPath } : nil
        let path = input.logicalPath ?? selection?.logicalPath ?? scenePath
        return CommandPipelineRunner.SnapshotContext(
            mode: input.mode,
            logicalPath: path,
            selection: selection,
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
            snapshot: snapshot, workspaceSession: ObjectIdentifier(store.pluginHost),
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
                if index == 0 { stepInput.sourcePaneID = snap.sourcePaneID }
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
        if snapshot.mode == .interactive, commandBridge.registeredSceneID == sceneID {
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
