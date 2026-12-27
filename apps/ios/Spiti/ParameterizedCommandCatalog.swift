import Foundation
import SpitiPluginKit

struct PipelineSchemaSnapshot {
    enum Schema {
        case deferred
        case resolved([PluginCommandParameter])

        var parameters: [PluginCommandParameter]? {
            guard case .resolved(let parameters) = self else { return nil }
            return parameters
        }
    }

    fileprivate let parameters: [CommandPipelineStep.SchemaInput: Schema]

    subscript(_ input: CommandPipelineStep.SchemaInput) -> Schema? {
        parameters[input]
    }

    var byStepID: [UUID: [PluginCommandParameter]] {
        Dictionary(uniqueKeysWithValues: parameters.compactMap { input, schema in
            schema.parameters.map { (input.stepID, $0) }
        })
    }
}

/// Workspace-dependent completions and labels for the shared command descriptors.
@MainActor
final class ParameterizedCommandCatalog {
    private weak var store: WorkspaceStore?

    init(store: WorkspaceStore) {
        self.store = store
    }

    func allCommands() -> [ExecutableCommandDescriptor] {
        let plugins = store?.pluginHost.pluginExecutableCommandDescriptors() ?? []
        return (BuiltInExecutableCommands.all + plugins).filter { !$0.parameters.isEmpty }
    }

    func command(id: String) -> ExecutableCommandDescriptor? {
        Self.descriptor(id: id, pluginHost: store?.pluginHost)
    }

    func pickerTitle(for command: ExecutableCommandDescriptor) -> String {
        if let name = store?.pluginHost.launcherCommands().first(where: { $0.canonicalCommandID == command.id })?.pluginDisplayName {
            return "\(name): \(command.title)"
        }
        return command.title
    }

    static func descriptor(id: String, pluginHost: SpitiPluginHost?) -> ExecutableCommandDescriptor? {
        let id = CommandID.normalize(id)
        return BuiltInExecutableCommands.descriptor(for: id)
            ?? pluginHost?.pluginExecutableCommandDescriptors().first { $0.id == id }
    }

    func isParameterized(_ target: CommandTarget) -> Bool {
        switch target {
        case .command(let id), .parameterizedCommand(let id, _):
            if let definition = BuiltInExecutableCommands.definition(for: id) {
                return definition.composesInLauncher
            }
            return command(id: id)?.parameters.isEmpty == false
        default:
            return false
        }
    }

    static func completeCommandArgument(
        pluginHost: SpitiPluginHost,
        canonicalCommandID: String,
        parameterID: String,
        query: String,
        boundArguments: [String: CommandValue],
        store: WorkspaceStore? = nil
    ) async -> [PluginCommandCompletion] {
        if let definition = BuiltInExecutableCommands.definition(for: canonicalCommandID) {
            return definition.complete(parameterID, query, store)
        }
        return await pluginHost.completeLauncherArgument(
            canonicalCommandID: canonicalCommandID, parameterID: parameterID, query: query,
            boundArguments: boundArguments
        )
    }

    func displayArgument(
        for commandID: String,
        parameterID: String,
        value: CommandValue
    ) -> String {
        return BuiltInExecutableCommands.definition(for: commandID)?.display(parameterID, value, store)
            ?? store?.pluginHost.displayTitle(for: commandID, parameterID: parameterID, value: value)
            ?? value.displayText
    }

    /// Single shared formatter for parameterized command labels across Launcher pills, pins, recents, and keymaps.
    func formattedParameterizedTitle(
        pluginHost: SpitiPluginHost,
        canonicalCommandID: String,
        fallbackTitle: String,
        parameterSummary: String?,
        parameters: [PluginCommandParameter],
        boundArguments: [String: CommandValue],
        includePluginPrefix: Bool
    ) -> String {
        guard let summary = parameterSummary, !summary.isEmpty else { return fallbackTitle }
        var rendered = summary
        for param in parameters {
            let token = "{\(param.id)}"
            if let value = boundArguments[param.id], value.isBoundValue {
                let label = displayArgument(
                    for: canonicalCommandID,
                    parameterID: param.id,
                    value: value
                )
                rendered = rendered.replacingOccurrences(of: token, with: label)
            }
        }
        if parameters.contains(where: { rendered.contains("{\($0.id)}") }) {
            let firstValue = parameters.compactMap { parameter -> String? in
                guard let value = boundArguments[parameter.id], value.isBoundValue else { return nil }
                return displayArgument(for: canonicalCommandID, parameterID: parameter.id, value: value)
            }.first
            rendered = firstValue.map { "\(fallbackTitle): \($0)" } ?? fallbackTitle
        }
        if includePluginPrefix,
           CommandID.isPluginCommand(canonicalCommandID),
           let hostCmd = pluginHost.launcherCommands().first(where: { $0.canonicalCommandID == canonicalCommandID }) {
            let prefix = "\(hostCmd.pluginDisplayName): "
            return rendered.hasPrefix(prefix) ? rendered : "\(prefix)\(rendered)"
        }
        return rendered
    }

    static func commandParameters(id: String, pluginHost: SpitiPluginHost?) -> [PluginCommandParameter] {
        let id = CommandID.normalize(id)
        if let pipeline = CompositeCommandRegistry.shared.pipeline(commandID: id) {
            return pipeline.promptParameters(descriptor: { descriptor(id: $0, pluginHost: pluginHost) })
        }
        return descriptor(id: id, pluginHost: pluginHost)?.parameters ?? []
    }

    static func resolvedCommandParameters(
        id: String, pluginHost: SpitiPluginHost, boundArguments: [String: CommandValue]
    ) async -> [PluginCommandParameter] {
        let id = CommandID.normalize(id)
        func lookup(_ commandID: String) -> ExecutableCommandDescriptor? {
            descriptor(id: commandID, pluginHost: pluginHost)
        }
        guard let pipeline = CompositeCommandRegistry.shared.pipeline(commandID: id) else {
            let base = lookup(id)?.parameters ?? []
            let dynamic = await resolveCommandSchema(
                id: id, parameters: base, arguments: boundArguments, pluginHost: pluginHost
            )
            return base + (dynamic.parameters ?? [])
        }
        let schemas = await resolvedPipelineStepSchemas(
            for: CommandPipelineRunner.bindRuntimeInputs(boundArguments, to: pipeline.steps),
            pluginHost: pluginHost, descriptor: lookup
        )
        return pipeline.promptParameters(descriptor: lookup, dynamicParameters: schemas)
    }

    static func resolvedPipelineStepSchemas(
        for steps: [CommandPipelineStep],
        pluginHost: SpitiPluginHost,
        descriptor: (String) -> ExecutableCommandDescriptor?,
        implicitArguments: (ExecutableCommandDescriptor) -> [String: CommandValue] = { _ in [:] }
    ) async -> [UUID: [PluginCommandParameter]] {
        let inputs = steps.compactMap { step -> CommandPipelineStep.SchemaInput? in
            guard let command = descriptor(step.commandID) else { return nil }
            return step.schemaInput(for: command.parameters, implicitArguments: implicitArguments(command))
        }
        let snapshot = await resolveStepSchemas(inputs, pluginHost: pluginHost)
        return snapshot.byStepID
    }

    func resolveStepSchemas(
        _ inputs: [CommandPipelineStep.SchemaInput], snapshot: CommandPipelineRunner.SnapshotContext? = nil
    ) async -> PipelineSchemaSnapshot {
        let host = store?.pluginHost
        if let snapshot, let host {
            return await host.withCommandContext(path: snapshot.logicalPath, selection: snapshot.selection) {
                await Self.resolveStepSchemas(inputs, pluginHost: host)
            }
        }
        return await Self.resolveStepSchemas(inputs, pluginHost: host)
    }

    private static func resolveStepSchemas(
        _ inputs: [CommandPipelineStep.SchemaInput], pluginHost: SpitiPluginHost?
    ) async -> PipelineSchemaSnapshot {
        var schemas: [CommandPipelineStep.SchemaInput: PipelineSchemaSnapshot.Schema] = [:]
        for input in inputs {
            schemas[input] = await resolveStepSchema(input, pluginHost: pluginHost)
            guard !Task.isCancelled else { return PipelineSchemaSnapshot(parameters: [:]) }
        }
        return PipelineSchemaSnapshot(parameters: schemas)
    }

    private static func resolveStepSchema(
        _ input: CommandPipelineStep.SchemaInput, pluginHost: SpitiPluginHost?
    ) async -> PipelineSchemaSnapshot.Schema {
        guard !input.isDeferred else { return .deferred }
        return .resolved(await pluginHost?.dynamicParameters(for: input.commandID, boundArguments: input.arguments) ?? [])
    }

    private static func resolveCommandSchema(
        id: String, parameters: [PluginCommandParameter], arguments: [String: CommandValue], pluginHost: SpitiPluginHost?
    ) async -> PipelineSchemaSnapshot.Schema {
        let step = CommandPipelineStep(commandID: id, arguments: arguments.mapValues(CommandStepArgument.literal))
        return await resolveStepSchema(step.schemaInput(for: parameters), pluginHost: pluginHost)
    }

    func dispositionSupport(forCommandID id: String) -> DispositionSupport? {
        let normalized = CommandID.normalize(id)
        return command(id: normalized)?.dispositionSupport
            ?? CommandRegistry.builtInsByID[normalized]?.dispositionSupport
    }

    func dispositionSupport(for target: CommandTarget, defaultOverride: OpenDisposition? = nil) -> DispositionSupport {
        switch target {
        case .command(let id), .parameterizedCommand(let id, _):
            guard let support = dispositionSupport(forCommandID: id) else { return .none }
            if let defaultOverride,
               case .navigable(_, let supported) = support,
               support.supports(defaultOverride) {
                return .navigable(default: defaultOverride, supported: supported)
            }
            return support
        case .pipeline(let id):
            guard let pipeline = CompositeCommandRegistry.shared.pipeline(id: id),
                  pipeline.steps.count == 1,
                  let step = pipeline.steps.first,
                  let support = dispositionSupport(forCommandID: step.commandID) else {
                return .none
            }
            let effectiveDefault = defaultOverride ?? step.disposition
            if let effectiveDefault,
               case .navigable(_, let supported) = support,
               support.supports(effectiveDefault) {
                return .navigable(default: effectiveDefault, supported: supported)
            }
            return support
        case .path:
            return .allPaneTargets(default: defaultOverride ?? .currentPane)
        case .scopedCommand, .launcherPreset:
            return .none
        }
    }

    /// Synchronous schema query for `KeymapStore` path pruning/rekeying.
    /// Returns parameter IDs declared with `kind == .path` for any built-in or plugin command.
    func pathParameterIDs(for commandID: String) -> Set<String> {
        guard let spec = command(id: commandID) else { return [] }
        return Set(spec.parameters.filter { $0.kind == .path }.map(\.id))
    }

    func completeArgument(
        canonicalCommandID: String,
        parameterID: String,
        query: String,
        boundArguments: [String: CommandValue]
    ) async -> [PluginCommandCompletion] {
        let normalized = CommandID.normalize(canonicalCommandID)
        guard let pluginHost = store?.pluginHost else { return [] }
        return await Self.completeCommandArgument(
            pluginHost: pluginHost,
            canonicalCommandID: normalized,
            parameterID: parameterID,
            query: query,
            boundArguments: boundArguments,
            store: store
        )
    }

    func dynamicParameters(
        for canonicalCommandID: String,
        boundArguments: [String: CommandValue]
    ) async -> [PluginCommandParameter] {
        let normalized = CommandID.normalize(canonicalCommandID)
        let schema = await Self.resolveCommandSchema(
            id: normalized, parameters: command(id: normalized)?.parameters ?? [],
            arguments: boundArguments, pluginHost: store?.pluginHost
        )
        return schema.parameters ?? []
    }

    func formattedTitle(
        canonicalCommandID: String,
        boundArguments: [String: CommandValue],
        includePluginPrefix: Bool = true
    ) -> String {
        let normalized = CommandID.normalize(canonicalCommandID)
        if let format = BuiltInExecutableCommands.definition(for: normalized)?.formatTitle {
            return format(boundArguments, store)
        }
        guard let host = store?.pluginHost, let descriptor = command(id: normalized) else {
            return canonicalCommandID
        }
        return formattedParameterizedTitle(
            pluginHost: host,
            canonicalCommandID: normalized,
            fallbackTitle: descriptor.title,
            parameterSummary: descriptor.parameterSummary,
            parameters: descriptor.parameters,
            boundArguments: boundArguments,
            includePluginPrefix: includePluginPrefix
        )
    }

    func displayTitle(for pin: PathPinnedCommand) -> String {
        if let label = pin.label, !label.isEmpty { return label }
        switch pin.target {
        case .command(let id, let args):
            if !args.isEmpty {
                return formattedTitle(canonicalCommandID: id, boundArguments: args.mapValues(CommandValue.string))
            }
            if let spec = command(id: id) {
                return spec.title
            }
            return KeymapStore.shared.title(for: pin.target.commandTarget)
        case .path(let logicalPath):
            return logicalPath.authoredPath
        }
    }

    func displayIcon(for pin: PathPinnedCommand) -> String {
        if let icon = pin.icon, !icon.isEmpty { return icon }
        switch pin.target {
        case .command(let id, _):
            return command(id: id)?.systemImage ?? "pin.fill"
        case .path:
            return "doc.text"
        }
    }

    enum NewNoteResolution: Equatable {
        case template(TemplateLaunchRequest)
        case blank(directory: String, title: String?)
        case unavailable(String)
    }

    enum CreationDirectoryResolution: Equatable {
        case directory(String)
        case unavailable(String)
    }

    func resolveCreationDirectory(
        boundArguments: [String: CommandValue],
        anchorScope: CanonicalLogicalPath?,
        fallbackDirectory: String?
    ) -> CreationDirectoryResolution {
        guard let store else { return .unavailable("Workspace unavailable") }
        let rawDir = boundArguments[NewNoteCommandArgs.directory]?.nonEmptyTrimmedString
        if let rawDir, !rawDir.isEmpty {
            let effectiveAnchor: CanonicalLogicalPath
            if rawDir.hasPrefix("/") {
                effectiveAnchor = .root
            } else if let anchorScope {
                effectiveAnchor = anchorScope
            } else {
                return .unavailable("The original note location is unavailable.")
            }
            guard let resolved = store.pathCatalog.resolveActionDirectory(target: rawDir, relativeTo: effectiveAnchor) else {
                return .unavailable("Invalid destination folder: \(rawDir)")
            }
            return .directory(resolved)
        } else if let fallbackDirectory {
            return .directory(fallbackDirectory)
        } else {
            return .unavailable("The original note location is unavailable.")
        }
    }

    func resolveNewNote(
        boundArguments: [String: CommandValue],
        anchorScope: CanonicalLogicalPath?,
        fallbackDirectory: String?
    ) -> NewNoteResolution {
        guard let store else { return .unavailable("Workspace unavailable") }
        let targetDirectory: String
        switch resolveCreationDirectory(
            boundArguments: boundArguments,
            anchorScope: anchorScope,
            fallbackDirectory: fallbackDirectory
        ) {
        case .directory(let dir):
            targetDirectory = dir
        case .unavailable(let reason):
            return .unavailable(reason)
        }

        let effectiveTitle = boundArguments[NewNoteCommandArgs.title]?.nonEmptyTrimmedString

        if let rawTemplate = boundArguments[NewNoteCommandArgs.template]?.nonEmptyTrimmedString,
           !rawTemplate.isEmpty {
            guard let request = store.resolveTemplateLaunch(
                templateLogicalPath: CanonicalLogicalPath(rawTemplate),
                scope: nil,
                targetDirectory: targetDirectory,
                titleOverride: effectiveTitle,
                explicitReference: true
            ) else {
                return .unavailable("Template unavailable.")
            }
            return .template(request)
        }
        return .blank(directory: targetDirectory, title: effectiveTitle)
    }
}
