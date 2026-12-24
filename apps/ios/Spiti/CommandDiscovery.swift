import Foundation
import SpitiPluginKit

/// Projects the registered commands for composition and Mac command discovery.
@MainActor
enum CommandDiscovery {
    /// Daemon-only commands stay in CLI and hook discovery unless a UI plugin supplies a composer.
    static func composable(
        appCommands: [String: AppCommandRegistration], plugins: [ExecutableCommandDescriptor]
    ) -> [ExecutableCommandDescriptor] {
        let app = appCommands.values.map(\.descriptor)
        let window = CommandRegistry.builtIns.compactMap { command -> ExecutableCommandDescriptor? in
            guard let discovery = command.discovery, appCommands[command.id] == nil,
                  command.executable == nil, command.supportsPipelineExecution,
                  DevicePlatform.isMac || !command.isMacOnly else { return nil }
            return .unparameterized(
                id: command.id, title: command.title, subtitle: discovery.description,
                scope: discovery.scope.rawValue, executionMode: "ui"
            )
        }
        let commands = BuiltInExecutableCommands.all + plugins
            + (app + window).sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        return commands.filter(\.supportsPipelineExecution)
    }

    /// Returns live command descriptors for all Mac app commands (app commands, built-in parameterized
    /// commands, window built-ins, and active Swift UI plugins).
    static func live(
        appCommands: [String: AppCommandRegistration],
        windowAvailable hasWindow: Bool,
        capabilities caps: CommandMenuCapabilities,
        plugins: [ExecutableCommandDescriptor],
        pipelines: [CommandPipeline],
        excluding daemonCommandIDs: Set<String>
    ) -> [AppCommandDescriptor] {
        let noWindowReason = "No active workspace window"

        var byID: [String: AppCommandDescriptor] = [:]

        // 1. Registered app-scoped commands (single owner: SpitiApp / WorkspacePool)
        for reg in appCommands.values {
            let avail = reg.isAvailable()
            byID[reg.id] = reg.descriptor.appCommandDescriptor(
                available: avail,
                unavailableReason: avail ? nil : reg.unavailableReason()
            )
        }

        for command in CommandRegistry.builtIns where byID[command.id] == nil {
            if let executable = command.executable?.descriptor {
                let reason = command.availability?.unavailableReason(hasWindow: hasWindow, capabilities: caps)
                byID[command.id] = executable.appCommandDescriptor(
                    available: reason == nil, unavailableReason: reason
                )
            } else if let discovery = command.discovery {
                byID[command.id] = discovery.descriptor(
                    id: command.id, title: command.title, hasWindow: hasWindow, caps: caps
                )
            }
        }

        for descriptor in plugins where !daemonCommandIDs.contains(descriptor.id) && byID[descriptor.id] == nil {
            byID[descriptor.id] = descriptor.appCommandDescriptor(available: true)
        }

        let composableByID = Dictionary(
            composable(appCommands: appCommands, plugins: plugins).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for pipeline in pipelines {
            let reason = hasWindow
                ? CommandPipeline.unavailableStepReason(in: pipeline.steps, descriptor: { composableByID[$0] })
                : noWindowReason
            let prompts = pipeline.promptParameters(descriptor: { composableByID[$0] })
            let inputSchema = Dictionary(uniqueKeysWithValues: prompts.map {
                ($0.id, CommandValue.string($0.semanticType.rawValue))
            })
            let lastID = pipeline.steps.last?.commandID
            let producesOutput = lastID.flatMap { composableByID[$0]?.producesOutput } ?? false
            byID[pipeline.commandID] = AppCommandDescriptor(
                id: pipeline.commandID,
                title: pipeline.title,
                description: "Run the saved command steps",
                scope: "window",
                executionMode: "ui",
                inputSchema: inputSchema,
                producesOutput: producesOutput,
                available: reason == nil,
                unavailableReason: reason,
                source: "mac_app"
            )
        }

        return byID.values.sorted { $0.id < $1.id }
    }
}
