import Foundation
import SpitiPluginKit

/// Projects the registered commands for composition and Mac command discovery.
@MainActor
enum CommandDiscovery {
    /// Daemon-only commands stay in CLI and hook discovery unless a UI plugin supplies a composer.
    static func composable(
        appCommands: [String: AppCommandRegistration], plugins: [ExecutableCommandDescriptor]
    ) -> [ExecutableCommandDescriptor] {
        var seen: Set<String> = []
        var result: [ExecutableCommandDescriptor] = []

        for desc in BuiltInExecutableCommands.all where desc.supportsPipelineExecution {
            if seen.insert(desc.id).inserted {
                result.append(desc)
            }
        }
        for desc in plugins where desc.supportsPipelineExecution {
            if seen.insert(desc.id).inserted {
                result.append(desc)
            }
        }

        var extra: [ExecutableCommandDescriptor] = []
        for reg in appCommands.values {
            let desc = reg.descriptor
            guard desc.supportsPipelineExecution, seen.insert(desc.id).inserted else { continue }
            extra.append(desc)
        }
        for command in CommandRegistry.builtIns {
            guard command.discovery != nil,
                  command.supportsPipelineExecution,
                  DevicePlatform.isMac || !command.isMacOnly,
                  seen.insert(command.id).inserted else { continue }
            extra.append(command.executableDescriptor())
        }
        extra.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        result.append(contentsOf: extra)
        return result
    }

    /// Commands eligible as a saved user command (all composable commands plus parameterized
    /// standalone commands such as `launcher.open`).
    static func saveable(
        appCommands: [String: AppCommandRegistration], plugins: [ExecutableCommandDescriptor]
    ) -> [ExecutableCommandDescriptor] {
        var result = composable(appCommands: appCommands, plugins: plugins)
        var seen = Set(result.map(\.id))
        for desc in BuiltInExecutableCommands.all where !desc.parameters.isEmpty && seen.insert(desc.id).inserted {
            result.append(desc)
        }
        for desc in plugins where !desc.parameters.isEmpty && seen.insert(desc.id).inserted {
            result.append(desc)
        }
        return result
    }

    /// Returns live command descriptors for all Mac app commands (app commands, built-in parameterized
    /// commands, window built-ins, and active Swift UI plugins).
    static func live(
        appCommands: [String: AppCommandRegistration],
        windowAvailable hasWindow: Bool,
        capabilities caps: CommandMenuCapabilities,
        plugins: [ExecutableCommandDescriptor],
        pipelines: [CommandPipeline],
        pipelineSchemas: [UUID: [CommandParameter]] = [:],
        excluding daemonCommandIDs: Set<String>,
        mode: CommandInvocationMode = .programmatic
    ) -> [AppCommandDescriptor] {
        let noWindowReason = "No active workspace window"

        var byID: [String: AppCommandDescriptor] = [:]

        // 1. Registered app-scoped commands (single owner: SpitiApp / WorkspacePool)
        for reg in appCommands.values {
            let desc = reg.descriptor
            let reason = (reg.isAvailable() ? nil : (reg.unavailableReason() ?? "Command unavailable"))
                ?? CommandAdmission.modeUnavailableReason(for: desc, mode: mode)
            byID[reg.id] = desc.appCommandDescriptor(
                available: reason == nil,
                unavailableReason: reason
            )
        }

        for command in CommandRegistry.builtIns where byID[command.id] == nil {
            guard command.executable != nil || command.discovery != nil else { continue }
            let desc = command.executableDescriptor()
            let reason = command.availability?.unavailableReason(hasWindow: hasWindow, capabilities: caps)
                ?? CommandAdmission.modeUnavailableReason(for: desc, mode: mode)
            byID[command.id] = desc.appCommandDescriptor(
                available: reason == nil, unavailableReason: reason
            )
        }

        for descriptor in plugins where byID[descriptor.id] == nil {
            if let actionID = descriptor.headlessActionID, daemonCommandIDs.contains(actionID) { continue }
            let reason: String? = (!hasWindow ? noWindowReason : nil)
                ?? (descriptor.requiresMountedEditor && !caps.canEditPersistedNote ? "No editable note active" : nil)
                ?? CommandAdmission.modeUnavailableReason(for: descriptor, mode: mode)
            byID[descriptor.id] = descriptor.appCommandDescriptor(
                available: reason == nil,
                unavailableReason: reason
            )
        }

        let saveableByID = Dictionary(
            saveable(appCommands: appCommands, plugins: plugins).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for pipeline in pipelines {
            let stepModeReason = pipeline.steps.lazy.compactMap { step -> String? in
                guard let desc = saveableByID[step.commandID] else { return nil }
                return CommandAdmission.modeUnavailableReason(for: desc, mode: mode)
            }.first
            let firstStepReason: String? = pipeline.steps.first.flatMap { step in
                guard let liveDesc = byID[step.commandID], !liveDesc.available else { return nil }
                return liveDesc.unavailableReason ?? "\(liveDesc.title) is currently unavailable"
            }
            let reason = stepModeReason
                ?? (!hasWindow ? noWindowReason : nil)
                ?? CommandPipeline.unavailableStepReason(in: pipeline.steps, descriptor: { saveableByID[$0] })
                ?? firstStepReason
            let inputSchema = pipeline.promptInputSchema(descriptor: { saveableByID[$0] }, dynamicParameters: pipelineSchemas)
            let output = pipeline.steps.last.flatMap { saveableByID[$0.commandID] }
            byID[pipeline.commandID] = AppCommandDescriptor(
                id: pipeline.commandID,
                title: pipeline.title,
                description: "Run the saved command steps",
                scope: "window",
                executionMode: "ui",
                inputSchema: inputSchema,
                producesOutput: output?.producesOutput ?? false,
                outputFields: output?.outputFields ?? [],
                available: reason == nil,
                unavailableReason: reason,
                source: "mac_app"
            )
        }

        return byID.values.sorted { $0.id < $1.id }
    }
}
