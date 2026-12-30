import Foundation
import SpitiPluginKit

struct PipelineSchemaSnapshot {
    enum Schema {
        case deferred
        case resolved([DynamicParameterGroup])

        var groups: [DynamicParameterGroup]? {
            guard case .resolved(let groups) = self else { return nil }
            return groups
        }

        var parameters: [CommandParameter]? {
            groups?.flatMap(\.parameters)
        }
    }

    fileprivate let parameters: [CommandPipelineStep.SchemaInput: Schema]

    subscript(_ input: CommandPipelineStep.SchemaInput) -> Schema? {
        parameters[input]
    }

    var byStepID: [UUID: [CommandParameter]] {
        Dictionary(uniqueKeysWithValues: parameters.compactMap { input, schema in
            schema.parameters.map { (input.stepID, $0) }
        })
    }

    var groupsByStepID: [UUID: [DynamicParameterGroup]] {
        Dictionary(uniqueKeysWithValues: parameters.compactMap { input, schema in
            schema.groups.map { (input.stepID, $0) }
        })
    }
}

/// Workspace-dependent completions and labels for the shared command descriptors.
@MainActor
final class ParameterizedCommandCatalog {
    struct ResolvedPickerOption: Equatable, Sendable {
        let completion: PluginCommandCompletion
        let pathItem: LauncherItem?
    }

    private weak var store: WorkspaceStore?

    init(store: WorkspaceStore) {
        self.store = store
    }

    func allCommands() -> [ExecutableCommandDescriptor] {
        let plugins = store?.pluginHost.pluginExecutableCommandDescriptors() ?? []
        let builtIns = CommandRegistry.builtIns.compactMap { def -> ExecutableCommandDescriptor? in
            guard def.executable != nil || !def.parameters.isEmpty else { return nil }
            return def.executableDescriptor()
        }
        return (builtIns + plugins).sorted { pickerTitle(for: $0).localizedStandardCompare(pickerTitle(for: $1)) == .orderedAscending }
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

    /// Statically visible inputs for launcher navigation and display.
    func missingRequiredInputs(for target: CommandTarget) -> [CommandPipeline.UnboundRequiredSlot] {
        let steps: [CommandPipelineStep]
        switch target {
        case .command(let id):
            steps = [CommandPipelineStep(commandID: id)]
        case .parameterizedCommand(let id, let arguments):
            steps = [CommandPipelineStep(commandID: id, arguments: arguments.mapValues(CommandStepArgument.literal))]
        case .pipeline(let id):
            guard let pipeline = CompositeCommandRegistry.shared.pipeline(id: id) else { return [] }
            steps = pipeline.steps
        }
        return CommandPipeline.unboundRequiredSlots(in: steps, descriptor: { command(id: $0) })
    }

    func hasAnyParameters(for target: CommandTarget) -> Bool {
        switch target {
        case .command(let id), .parameterizedCommand(let id, _):
            return !(command(id: id)?.parameters.isEmpty ?? true)
        case .pipeline(let id):
            guard let pipeline = CompositeCommandRegistry.shared.pipeline(id: id) else { return false }
            return pipeline.steps.contains { !(command(id: $0.commandID)?.parameters.isEmpty ?? true) }
        }
    }

    /// Strips `reuse == .perInvocation` arguments from a parameterized target before saving
    /// to MRU history, personal pins, or keyboard shortcuts.
    func reusableTarget(for target: CommandTarget) -> CommandTarget {
        guard case .parameterizedCommand(let id, let bound) = target,
              let desc = command(id: id) else {
            return target
        }
        let perInvocationIDs = Set(desc.parameters.filter { $0.reuse == .perInvocation }.map(\.id))
        guard !perInvocationIDs.isEmpty else { return target }
        let stripped = bound.filter { !perInvocationIDs.contains($0.key) }
        return .command(id: id, boundArguments: stripped)
    }

    static func completeCommandArgument(
        pluginHost: SpitiPluginHost,
        canonicalCommandID: String,
        parameter: CommandParameter,
        query: String,
        boundArguments: [String: CommandValue],
        store: WorkspaceStore? = nil
    ) async -> [PluginCommandCompletion] {
        // 1. Built-in `.disposition` completions via ParameterTypeRegistry — zero plugin calls.
        if let typeCompletions = ParameterTypeRegistry.shared.completions(
            for: parameter,
            query: query
        ) {
            return typeCompletions
        }
        // 2. Built-in command completions.
        if let definition = BuiltInExecutableCommands.definition(for: canonicalCommandID) {
            return definition.complete(parameter.id, query, store)
        }
        // 3. Plugin command completions (projected strictly to declared completionDependencyIDs).
        var dependencyValues: [String: CommandValue] = [:]
        for depID in parameter.completionDependencyIDs {
            if let value = boundArguments[depID] {
                dependencyValues[depID] = value
            }
        }
        let pluginResults = await pluginHost.completeLauncherArgument(
            canonicalCommandID: canonicalCommandID,
            parameterID: parameter.id,
            query: query,
            dependencyValues: dependencyValues
        )
        if !pluginResults.isEmpty {
            return pluginResults
        }
        if parameter.semanticType == .uri, let store {
            return OpenURIArguments.resolvedOptions(query: query, store: store).map(\.completion)
        }
        if parameter.kind == .path || parameter.semanticType == .path {
            return WorkspacePathCompletionRanker.completions(query: query, store: store)
        }
        return []
    }

    /// True when this parameter's picker completions resolve synchronously on `@MainActor`
    /// without needing an async plugin provider round-trip.
    func resolvesCompletionsSynchronously(
        commandID: String,
        parameter: CommandParameter
    ) -> Bool {
        if parameter.semanticType == .disposition || parameter.semanticType == .uri {
            return true
        }
        if parameter.kind == .path || parameter.semanticType == .path {
            return true
        }
        return BuiltInExecutableCommands.definition(for: CommandID.normalize(commandID)) != nil
    }

    /// Unified option resolver for Omnibar parameter pickers.
    /// Produces canonical `PathRowView`-backed `LauncherItem` payloads for every `.path` and `.uri`
    /// picker while preserving plugin `.entity` async completions.
    func pickerOptions(
        forCommandID commandID: String,
        parameter: CommandParameter,
        query: String,
        scopePath: CanonicalLogicalPath? = nil,
        activeFolder: String? = nil,
        liveTargets: LauncherLiveTargetsSnapshot = .empty,
        asyncCompletions: [PluginCommandCompletion] = []
    ) -> [ResolvedPickerOption] {
        let normalizedID = CommandID.normalize(commandID)
        if let typeCompletions = ParameterTypeRegistry.shared.completions(for: parameter, query: query) {
            var list = typeCompletions
            if parameter.semanticType == .disposition,
               normalizedID == CommandID.openURI,
               !liveTargets.isEmpty,
               OpenTargetCapabilities(from: [parameter])?.supports(.currentPane) == true {
                list.append(contentsOf: liveTargets.completions(query: query))
            }
            return list.map { ResolvedPickerOption(completion: $0, pathItem: nil) }
        }

        if parameter.semanticType == .uri, let store {
            return OpenURIArguments.resolvedOptions(
                query: query,
                store: store,
                scopePath: scopePath,
                activeFolder: activeFolder
            )
        }

        if parameter.kind == .path || parameter.semanticType == .path, let store {
            if normalizedID == CommandID.newNote && parameter.id == NewNoteCommandArgs.template {
                let templates = BuiltInExecutableCommands.newNoteDefinition.complete(parameter.id, query, store)
                return templates.map { completion in
                    ResolvedPickerOption(
                        completion: completion,
                        pathItem: WorkspacePathCompletionRanker.item(forLogicalPath: completion.id, in: store)
                    )
                }
            }
            return WorkspacePathCompletionRanker.resolvedOptions(
                query: query,
                store: store,
                allowsFreeformPath: parameter.allowsFreeformPath,
                scopePath: scopePath,
                activeFolder: activeFolder
            )
        }

        if !asyncCompletions.isEmpty {
            return asyncCompletions.map { ResolvedPickerOption(completion: $0, pathItem: nil) }
        }

        if let definition = BuiltInExecutableCommands.definition(for: normalizedID) {
            return definition.complete(parameter.id, query, store)
                .map { ResolvedPickerOption(completion: $0, pathItem: nil) }
        }

        return []
    }

    func displayArgument(
        for commandID: String,
        parameter: CommandParameter? = nil,
        parameterID: String,
        value: CommandValue,
        boundArguments: [String: CommandValue] = [:],
        liveTargets: LauncherLiveTargetsSnapshot? = nil
    ) -> String {
        let resolvedParam: CommandParameter?
        if let parameter {
            resolvedParam = parameter
        } else {
            let baseParams = command(id: commandID)?.parameters ?? []
            resolvedParam = baseParams.first { $0.id == parameterID }
                ?? ParameterTypeRegistry.shared.resolveSchema(base: baseParams).parameter(id: parameterID)
        }
        if let resolvedParam, resolvedParam.semanticType == .disposition {
            if let typeTitle = ParameterTypeRegistry.shared.displayTitle(
                for: resolvedParam.semanticType,
                value: value,
                parameter: resolvedParam
            ) {
                return typeTitle
            }
            if let handle = LiveTargetHandle(value.stringValue) {
                return liveTargets?.displayLabel(for: handle) ?? handle.staleLabel
            }
        }
        if let builtInDisplay = BuiltInExecutableCommands.definition(for: commandID)?.display(parameterID, value, store) {
            return builtInDisplay
        }
        if CommandID.isPluginCommand(commandID),
           let pluginDisplay = store?.pluginHost.displayTitle(for: commandID, parameterID: parameterID, value: value) {
            return pluginDisplay
        }
        return value.displayText
    }

    /// Structured spec-driven preview shared across the Omnibar live command bar,
    /// Saved Commands, Pinned Commands, and Recents.
    func commandPreview(
        canonicalCommandID: String,
        fallbackTitle: String? = nil,
        parameterSummary: String? = nil,
        parameters explicitParameters: [CommandParameter]? = nil,
        arguments: [String: CommandStepArgument],
        upstreamFields: [PipelineUpstreamField] = [],
        includeUnboundRequiredPlaceholders: Bool = false,
        includePluginPrefix: Bool = true,
        liveTargets: LauncherLiveTargetsSnapshot? = nil
    ) -> CommandPreview {
        let normalized = CommandID.normalize(canonicalCommandID)
        let descriptor: ExecutableCommandDescriptor? = {
            if let builtIn = BuiltInExecutableCommands.descriptor(for: normalized) {
                return builtIn
            }
            if fallbackTitle == nil || explicitParameters == nil {
                return command(id: normalized)
            }
            return nil
        }()
        let literalArgs = CommandPipelineStep.literalArguments(in: arguments)
        let resolvedParameters = explicitParameters
            ?? parameters(forCommandID: normalized, boundArguments: literalArgs)
        let resolvedTitle = fallbackTitle
            ?? descriptor?.title
            ?? CommandRegistry.builtInsByID[normalized]?.title
            ?? canonicalCommandID
        let resolvedSummary = parameterSummary ?? descriptor?.parameterSummary
        let pluginPrefix: String? = {
            guard includePluginPrefix,
                  CommandID.isPluginCommand(normalized),
                  let hostCmd = store?.pluginHost.launcherCommands().first(where: { $0.canonicalCommandID == normalized }) else {
                return nil
            }
            return hostCmd.pluginDisplayName
        }()
        return CommandPreviewFormatter.format(
            fallbackTitle: resolvedTitle,
            parameterSummary: resolvedSummary,
            parameters: resolvedParameters,
            arguments: arguments,
            upstreamFields: upstreamFields,
            includeUnboundRequiredPlaceholders: includeUnboundRequiredPlaceholders,
            pluginPrefix: pluginPrefix,
            liveTargets: liveTargets
        ) { param, value in
            displayArgument(
                for: normalized,
                parameter: param,
                parameterID: param.id,
                value: value,
                boundArguments: literalArgs,
                liveTargets: liveTargets
            )
        }
    }

    static func commandParameters(id: String, pluginHost: SpitiPluginHost?) -> [CommandParameter] {
        let id = CommandID.normalize(id)
        if let pipeline = CompositeCommandRegistry.shared.pipeline(commandID: id) {
            return pipeline.promptParameters(descriptor: { descriptor(id: $0, pluginHost: pluginHost) })
        }
        return descriptor(id: id, pluginHost: pluginHost)?.parameters ?? []
    }

    static func resolvedCommandParameters(
        id: String, pluginHost: SpitiPluginHost, boundArguments: [String: CommandValue]
    ) async -> [CommandParameter] {
        let id = CommandID.normalize(id)
        func lookup(_ commandID: String) -> ExecutableCommandDescriptor? {
            descriptor(id: commandID, pluginHost: pluginHost)
        }
        guard let pipeline = CompositeCommandRegistry.shared.pipeline(commandID: id) else {
            let base = lookup(id)?.parameters ?? []
            let dynamic = await resolveCommandSchema(
                id: id, parameters: base, arguments: boundArguments, pluginHost: pluginHost
            )
            let resolved = ParameterTypeRegistry.shared.resolveSchema(
                base: base,
                pluginDynamic: dynamic.groups ?? []
            )
            return resolved.parameters
        }
        guard let steps = try? CommandPipelineRunner.bindRuntimeInputs(boundArguments, to: pipeline.steps) else {
            return []
        }
        let schemas = await resolvedPipelineStepSchemas(
            for: steps,
            pluginHost: pluginHost, descriptor: lookup
        )
        return pipeline.promptParameters(descriptor: lookup, dynamicParameters: schemas)
    }

    static func resolvedPipelineStepSchemas(
        for steps: [CommandPipelineStep],
        pluginHost: SpitiPluginHost,
        descriptor: (String) -> ExecutableCommandDescriptor?,
        implicitArguments: (ExecutableCommandDescriptor) -> [String: CommandValue] = { _ in [:] }
    ) async -> [UUID: [CommandParameter]] {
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
        guard let pluginHost else { return .resolved([]) }
        var groups: [DynamicParameterGroup] = []
        for (selectorID, selectorValue) in input.arguments.sorted(by: { $0.key < $1.key }) {
            let group = await pluginHost.dynamicParameters(
                for: input.commandID,
                selectorParameterID: selectorID,
                selectorValue: selectorValue
            )
            if !group.parameters.isEmpty {
                groups.append(group)
            }
        }
        return .resolved(groups)
    }

    private static func resolveCommandSchema(
        id: String, parameters: [CommandParameter], arguments: [String: CommandValue], pluginHost: SpitiPluginHost?
    ) async -> PipelineSchemaSnapshot.Schema {
        let step = CommandPipelineStep(commandID: id, arguments: arguments.mapValues(CommandStepArgument.literal))
        return await resolveStepSchema(step.schemaInput(for: parameters), pluginHost: pluginHost)
    }

    func openURICapabilities(
        forURI rawURI: String?,
        surface: NavigationSurface = .launcher
    ) -> OpenTargetCapabilities {
        Self.openURICapabilities(forURI: rawURI, pluginHost: store?.pluginHost, surface: surface)
    }

    static func openURICapabilities(
        forURI rawURI: String?,
        pluginHost: SpitiPluginHost?,
        surface: NavigationSurface = .launcher
    ) -> OpenTargetCapabilities {
        let defaultWorkspace: OpenTargetCapabilities = {
            #if targetEnvironment(macCatalyst)
            .allPaneTargets(default: .currentPane)
            #else
            OpenTargetCapabilities(defaultDisposition: .currentPane, supported: [.currentPane])
            #endif
        }()
        guard let rawURI = rawURI?.trimmingCharacters(in: .whitespacesAndNewlines), !rawURI.isEmpty else {
            return defaultWorkspace
        }
        let address = WorkspaceURIAddress(rawURI)
        if case .workspace = address.destination {
            return defaultWorkspace
        }
        if let resolved = WorkspaceNavigator.resolveURIURL(address, pluginHost: pluginHost) {
            switch resolved.destination {
            case .browser:
                #if targetEnvironment(macCatalyst)
                return .webLink(surface: surface)
                #else
                return OpenTargetCapabilities(defaultDisposition: .currentPane, supported: [.currentPane, .externalApp])
                #endif
            case .plugin(let pane):
                #if targetEnvironment(macCatalyst)
                return OpenTargetCapabilities(
                    defaultDisposition: pane.capabilities.defaultDisposition,
                    supported: pane.capabilities.supported.union([.externalApp])
                )
                #else
                return OpenTargetCapabilities(defaultDisposition: .currentPane, supported: [.currentPane, .externalApp])
                #endif
            case .system:
                return .externalOnly
            }
        }
        return defaultWorkspace
    }

    func parameters(
        forCommandID id: String,
        boundArguments: [String: CommandValue] = [:]
    ) -> [CommandParameter] {
        let normalized = CommandID.normalize(id)
        let base = command(id: normalized)?.parameters ?? CommandRegistry.builtInsByID[normalized]?.parameters ?? []
        guard normalized == CommandID.openURI,
              let rawURI = boundArguments[OpenURIArguments.Parameter.uri.rawValue]?.nonEmptyTrimmedString else {
            return base
        }
        let capabilities = openURICapabilities(forURI: rawURI, surface: .launcher)
        return base.map { param in
            param.semanticType == .disposition ? .disposition(capabilities: capabilities) : param
        }
    }

    func openTargetCapabilities(forCommandID id: String) -> OpenTargetCapabilities? {
        let normalized = CommandID.normalize(id)
        return command(id: normalized)?.openTargetCapabilities
            ?? CommandRegistry.builtInsByID[normalized]?.openTargetCapabilities
    }

    func openTargetCapabilities(
        for target: CommandTarget,
        defaultOverride: DispositionKind? = nil
    ) -> OpenTargetCapabilities? {
        let base: OpenTargetCapabilities?
        switch target {
        case .command(let id):
            base = openTargetCapabilities(forCommandID: id)
        case .parameterizedCommand(let id, let boundArguments):
            if CommandID.normalize(id) == CommandID.openURI,
               let rawURI = boundArguments[OpenURIArguments.Parameter.uri.rawValue]?.nonEmptyTrimmedString {
                base = openURICapabilities(forURI: rawURI, surface: .launcher)
            } else {
                base = openTargetCapabilities(forCommandID: id)
            }
        case .pipeline(let id):
            guard let pipeline = CompositeCommandRegistry.shared.pipeline(id: id),
                  pipeline.steps.count == 1,
                  let step = pipeline.steps.first else {
                return nil
            }
            if CommandID.normalize(step.commandID) == CommandID.openURI,
               let rawURI = step.literalArguments[OpenURIArguments.Parameter.uri.rawValue]?.nonEmptyTrimmedString {
                base = openURICapabilities(forURI: rawURI, surface: .launcher)
            } else {
                base = openTargetCapabilities(forCommandID: step.commandID)
            }
        }
        guard let base else { return nil }
        if let defaultOverride, base.supports(defaultOverride) {
            return OpenTargetCapabilities(defaultDisposition: defaultOverride, supported: base.supported)
        }
        return base
    }

    /// Synchronous schema query for `KeymapStore` path pruning/rekeying.
    func pathParameterIDs(for commandID: String) -> Set<String> {
        guard let spec = command(id: commandID) else { return [] }
        return Set(spec.parameters.filter { $0.kind == .path || $0.semanticType == .path }.map(\.id))
    }

    /// Synchronous schema query for `KeymapStore` `.uri` relocation/pruning.
    func uriParameterIDs(for commandID: String) -> Set<String> {
        guard let spec = command(id: commandID) else { return [] }
        return Set(spec.parameters.filter { $0.semanticType == .uri }.map(\.id))
    }

    func completeArgument(
        canonicalCommandID: String,
        parameter: CommandParameter,
        query: String,
        boundArguments: [String: CommandValue]
    ) async -> [PluginCommandCompletion] {
        let normalized = CommandID.normalize(canonicalCommandID)
        guard let pluginHost = store?.pluginHost else { return [] }
        return await Self.completeCommandArgument(
            pluginHost: pluginHost,
            canonicalCommandID: normalized,
            parameter: parameter,
            query: query,
            boundArguments: boundArguments,
            store: store
        )
    }

    func dynamicParameterGroups(
        for canonicalCommandID: String,
        boundArguments: [String: CommandValue]
    ) async -> [DynamicParameterGroup] {
        let normalized = CommandID.normalize(canonicalCommandID)
        let schema = await Self.resolveCommandSchema(
            id: normalized, parameters: command(id: normalized)?.parameters ?? [],
            arguments: boundArguments, pluginHost: store?.pluginHost
        )
        return schema.groups ?? []
    }

    func dynamicParameterGroup(
        for canonicalCommandID: String,
        selectorParameterID: String,
        selectorValue: CommandValue,
        snapshot: CommandPipelineRunner.SnapshotContext? = nil
    ) async -> DynamicParameterGroup {
        let normalized = CommandID.normalize(canonicalCommandID)
        guard let host = store?.pluginHost else {
            return DynamicParameterGroup(parentParameterID: selectorParameterID, parameters: [])
        }
        if let snapshot {
            return await host.withCommandContext(path: snapshot.logicalPath, selection: snapshot.selection) {
                await host.dynamicParameters(
                    for: normalized,
                    selectorParameterID: selectorParameterID,
                    selectorValue: selectorValue
                )
            }
        }
        return await host.dynamicParameters(
            for: normalized,
            selectorParameterID: selectorParameterID,
            selectorValue: selectorValue
        )
    }

    func formattedTitle(
        canonicalCommandID: String,
        boundArguments: [String: CommandValue],
        includePluginPrefix: Bool = true,
        liveTargets: LauncherLiveTargetsSnapshot? = nil
    ) -> String {
        let normalized = CommandID.normalize(canonicalCommandID)
        guard command(id: normalized) != nil || CommandRegistry.builtInsByID[normalized] != nil else {
            return canonicalCommandID
        }
        return commandPreview(
            canonicalCommandID: normalized,
            arguments: boundArguments.mapValues(CommandStepArgument.literal),
            includeUnboundRequiredPlaceholders: false,
            includePluginPrefix: includePluginPrefix,
            liveTargets: liveTargets
        ).plainText
    }

    func savedCommand(id: String) -> WorkspaceCommandFileBridge.SavedCommand? {
        guard WorkspaceCommandFileBridge.contains(id), let store, store.groupID == nil else { return nil }
        _ = store.pinnedCommandsRevisionTick
        return try? WorkspaceCommandFileBridge.read(id, from: store.notes)
    }

    func savedCommands() -> [WorkspaceCommandFileBridge.SavedCommand] {
        guard let store, store.groupID == nil else { return [] }
        _ = store.pinnedCommandsRevisionTick
        return ((try? store.notes.listCommandFiles()) ?? []).compactMap { savedCommand(id: $0) }
    }

    func pinTitle(commandID: String) -> String {
        if WorkspaceCommandFileBridge.contains(commandID) {
            return savedCommand(id: commandID)?.title ?? "Unavailable Saved Command"
        }
        return command(id: commandID)?.title ?? KeymapStore.shared.title(for: .command(id: commandID))
    }

    func pinIcon(commandID: String) -> String {
        if let icon = savedCommand(id: commandID)?.icon, !NoteDocument.isEmoji(icon) { return icon }
        return command(id: commandID)?.systemImage ?? "pin.fill"
    }

    func displayTitle(for pin: ResolvedPinnedCommand) -> String {
        if let label = pin.label { return label }
        if case .parameterizedCommand(_, let arguments) = pin.target {
            return formattedTitle(canonicalCommandID: pin.commandID, boundArguments: arguments)
        }
        return pinTitle(commandID: pin.commandID)
    }

    func displayIcon(for pin: ResolvedPinnedCommand) -> String {
        pin.icon ?? pinIcon(commandID: pin.commandID)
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
                return .unavailable("Invalid destination path: \(rawDir)")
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
