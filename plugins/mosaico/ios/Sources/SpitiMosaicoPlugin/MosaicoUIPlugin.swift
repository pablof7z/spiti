import Foundation
import SpitiExtensionPoints
import SwiftUI

/// First-party Mosaico feature module (`SpitiModule`).
/// Pure-Swift package: receives `MosaicoBackendClient` via composition root without importing `NotesPeer`.
public struct MosaicoModule: SpitiModule {
    public static let moduleID = "mosaico"
    public let id = MosaicoModule.moduleID
    public static let unansweredQuestionsPropertyKey = "mosaico:unanswered-questions"

    private let makeClient: @MainActor () -> (any MosaicoBackendClient)?

    public init(makeClient: @escaping @MainActor () -> (any MosaicoBackendClient)?) {
        self.makeClient = makeClient
    }

    @MainActor
    public func register(into host: ExtensionHost) {
        let runtime = MosaicoRuntime(
            services: host.services,
            navigation: host.navigation,
            commands: host.commands,
            makeClient: makeClient
        )
        let controller = MosaicoController(runtime: runtime)

        host.onWorkspaceAttached { _ in
            controller.rebindClientAndSyncLocalConfig()
        }
        host.onShutdown {
            controller.shutdown()
        }

        host.virtualMounts.register(
            moduleID: id,
            resourceKinds: [
                "mosaico.channel": { logicalPath in
                    AnyView(MosaicoChannelView(logicalPath: logicalPath, runtime: runtime))
                },
                "mosaico.session": { logicalPath in
                    AnyView(MosaicoSessionView(logicalPath: logicalPath, runtime: runtime))
                },
                "mosaico.roster": { logicalPath in
                    AnyView(MosaicoRosterView(logicalPath: logicalPath, runtime: runtime))
                },
                "mosaico.channels_index": { logicalPath in
                    AnyView(MosaicoIndexListView(logicalPath: logicalPath, title: "Channels", runtime: runtime))
                },
                "mosaico.sessions_index": { logicalPath in
                    AnyView(MosaicoIndexListView(logicalPath: logicalPath, title: "Sessions", runtime: runtime))
                },
            ],
            makeMountEditor: { binding, suggested, onSave, onCancel in
                AnyView(MosaicoMountEditorView(
                    binding: binding,
                    suggestedMountPath: suggested,
                    runtime: runtime,
                    onSave: onSave,
                    onCancel: onCancel
                ))
            }
        )

        host.editor.registerFencedBlock(languages: ["mosaico"]) { input, _ in
            AnyView(MosaicoRosterBlockView(noteLogicalPath: input.noteLogicalPath, runtime: runtime))
        }
        host.editor.registerMentions { query in
            controller.mentionEntities(query: query)
        }

        host.chrome.registerComputedProperties(
            moduleID: id,
            descriptors: [
                ComputedPropertyDescriptor(
                    key: Self.unansweredQuestionsPropertyKey,
                    label: "Unanswered Questions",
                    kind: .boolean
                )
            ],
            observedKeys: ["mosaico-agent"],
            onEvent: { event, sink in
                controller.handleMetadataEvent(event, sink: sink)
            }
        )

        host.urls.register(
            schemes: [MosaicoURLParser.scheme],
            resolve: { url in controller.resolveURL(url) }
        )

        host.panes.register(
            MosaicoChannelPanePayload.self,
            presentation: { _, payload, _ in controller.panePresentation(payload: payload) },
            makeView: { payload, ctx in controller.makePaneView(payload: payload, context: ctx) }
        )

        host.chrome.registerPathSettings { resourceKind, logicalPath in
            controller.pathSettingsSections(for: resourceKind, logicalPath: logicalPath)
        }

        host.chrome.registerAppSettings {
            controller.appSettingsEntry()
        }

        host.commands.register(controller.makeCommandProvider())
    }

    nonisolated public static func normalizeAgentHandle(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix("@") {
            trimmed.removeFirst()
        }
        return trimmed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func metadataFieldsByLogicalPath(
        bindings: [(logicalPath: String, handle: String)],
        sessions: [String: MosaicoSessionPropertyState]
    ) -> [String: [NoteMetadataField]] {
        var result: [String: [NoteMetadataField]] = [:]
        for binding in bindings {
            let handle = normalizeAgentHandle(binding.handle)
            guard let state = sessions[handle],
                  state.complete,
                  let hasUnanswered = state.unansweredQuestions else {
                continue
            }
            result[binding.logicalPath] = [
                NoteMetadataField(
                    key: unansweredQuestionsPropertyKey,
                    label: "Unanswered Questions",
                    value: hasUnanswered ? "true" : "false"
                )
            ]
        }
        return result
    }

    /// Resolves the nearest configured Mosaico mount for a note path (or first mount if global).
    @MainActor
    public static func nearestMount(
        for logicalPath: String,
        workspace: any WorkspaceService
    ) -> MountPoint? {
        let mounts = workspace.mountPoints(for: "mosaico").filter(\.available)
        guard !mounts.isEmpty else { return nil }
        let best = mounts.max { a, b in
            sharedPrefixScore(a.parentLogicalPath, logicalPath)
                < sharedPrefixScore(b.parentLogicalPath, logicalPath)
        }
        return best ?? mounts.first
    }

    private static func sharedPrefixScore(_ a: String, _ b: String) -> Int {
        let aSegs = a.split(separator: "/")
        let bSegs = b.split(separator: "/")
        var count = 0
        for (x, y) in zip(aSegs, bSegs) {
            if x == y { count += 1 } else { break }
        }
        return count
    }
}

/// Workspace-scoped controller for Mosaico virtual mounts, mentions, metadata feed, panes, and commands.
@MainActor
final class MosaicoController {
    let moduleID = "mosaico"
    let displayName = "Mosaico"
    let runtime: MosaicoRuntime

    private let sessionPropertiesFeed: MosaicoSessionPropertiesFeed
    private var cachedMountKey: String = ""
    private var cachedEntities: [MentionEntity] = []
    private var rosterStreamGeneration: UInt64 = 0
    private var rosterInitialLoadTask: Task<Void, Never>?
    private var rosterStreamTask: Task<Void, Never>?

    init(runtime: MosaicoRuntime, sessionPropertiesFeed: MosaicoSessionPropertiesFeed? = nil) {
        self.runtime = runtime
        self.sessionPropertiesFeed = sessionPropertiesFeed ?? MosaicoSessionPropertiesFeed()
    }

    func rebindClientAndSyncLocalConfig() {
        runtime.rebindClient()
        try? MosaicoLocalSettingsStore.shared.syncToRust(runtime: runtime)
    }

    func shutdown() {
        rosterInitialLoadTask?.cancel()
        rosterInitialLoadTask = nil
        rosterStreamTask?.cancel()
        rosterStreamTask = nil
        rosterStreamGeneration &+= 1
        sessionPropertiesFeed.cancel()
        runtime.clearClient()
    }

    func handleMetadataEvent(_ event: ComputedMetadataEvent, sink: MetadataSink) {
        switch event {
        case .deactivated:
            sessionPropertiesFeed.cancel()
        case .activated(let bindingsByKey):
            let rawMap = bindingsByKey["mosaico-agent"] ?? [:]
            let bindings = rawMap.compactMap { logicalPath, value -> MosaicoSessionNoteBinding? in
                let normalized = MosaicoModule.normalizeAgentHandle(value)
                guard !normalized.isEmpty else { return nil }
                return MosaicoSessionNoteBinding(logicalPath: logicalPath, handle: normalized)
            }
            .sorted { lhs, rhs in
                if lhs.logicalPath != rhs.logicalPath {
                    return lhs.logicalPath < rhs.logicalPath
                }
                return lhs.handle < rhs.handle
            }
            sessionPropertiesFeed.update(
                bindings: bindings,
                settingsRevision: MosaicoLocalSettingsStore.shared.revision,
                runtime: runtime,
                sink: sink
            )
        case .bindingsChanged(let propertyKey, let upserts, let removals):
            guard propertyKey == "mosaico-agent" else { return }
            let normalizedUpserts = Dictionary(
                uniqueKeysWithValues: upserts.compactMap { path, value -> (String, String)? in
                    let normalized = MosaicoModule.normalizeAgentHandle(value)
                    return normalized.isEmpty ? nil : (path, normalized)
                }
            )
            var effectiveRemovals = removals
            for (path, value) in upserts where MosaicoModule.normalizeAgentHandle(value).isEmpty {
                effectiveRemovals.insert(path)
            }
            sessionPropertiesFeed.applyBindingDelta(
                upserts: normalizedUpserts,
                removals: effectiveRemovals,
                settingsRevision: MosaicoLocalSettingsStore.shared.revision,
                runtime: runtime,
                sink: sink
            )
        case .localConfigChanged:
            sessionPropertiesFeed.handleLocalConfigChanged(
                settingsRevision: MosaicoLocalSettingsStore.shared.revision,
                runtime: runtime,
                sink: sink
            )
        }
    }

    func appSettingsEntry() -> AppSettingsEntry? {
        AppSettingsEntry(
            id: moduleID,
            title: displayName,
            systemImage: "bubble.left.and.text.bubble.right.fill",
            badgeTint: .orange,
            content: AnyView(MosaicoSettingsView(runtime: runtime))
        )
    }

    func pathSettingsSections(for resourceKind: ResourceKind, logicalPath: String) -> [PathSettingsSection] {
        guard resourceKind == .note else { return [] }
        return [
            PathSettingsSection(
                id: "mosaico-note-binding",
                title: "Mosaico",
                systemImage: "bubble.left.and.text.bubble.right",
                content: AnyView(
                    MosaicoNoteBindingControlsView(
                        noteLogicalPath: logicalPath,
                        runtime: runtime
                    )
                )
            )
        ]
    }

    func mentionEntities(query: String) -> [MentionEntity] {
        let mounts = runtime.services.workspace.mountPoints(for: moduleID).filter(\.available)
        let mountKey = mounts.map(\.logicalPath).sorted().joined(separator: "|")
        if mountKey != cachedMountKey {
            rosterInitialLoadTask?.cancel()
            rosterInitialLoadTask = nil
            rosterStreamTask?.cancel()
            rosterStreamTask = nil
            rosterStreamGeneration &+= 1
            cachedMountKey = mountKey
            cachedEntities = []
        }
        if rosterStreamTask == nil && !mounts.isEmpty {
            startRosterStream(mounts: mounts, mountKey: mountKey)
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return cachedEntities }
        return cachedEntities.filter {
            $0.handle.lowercased().contains(trimmed)
                || $0.displayName.lowercased().contains(trimmed)
        }
    }

    func makeCommandProvider() -> CommandRegistry.Provider {
        CommandRegistry.Provider(
            moduleID: moduleID,
            displayName: displayName,
            commands: { [weak self] in
                self?.launcherCommands() ?? []
            },
            completeArgument: { [weak self] commandID, parameterID, query, deps in
                guard let self else { return [] }
                return await self.completeLauncherArgument(
                    commandID: commandID,
                    parameterID: parameterID,
                    query: query,
                    dependencyValues: deps
                )
            },
            dynamicParameters: { [weak self] commandID, selectorParameterID, selectorValue in
                guard let self else {
                    return DynamicParameterGroup(parentParameterID: selectorParameterID, parameters: [])
                }
                return await self.dynamicParameters(
                    for: commandID,
                    selectorParameterID: selectorParameterID,
                    selectorValue: selectorValue
                )
            },
            displayTitle: { [weak self] commandID, parameterID, value in
                self?.displayTitle(for: commandID, parameterID: parameterID, value: value)
            }
        )
    }

    private func launcherCommands() -> [LauncherCommand] {
        let runtime = self.runtime
        var commands: [LauncherCommand] = [
            LauncherCommand(
                id: "mount-view",
                title: "Mount Mosaico View",
                subtitle: "Attach a live Mosaico view at a new path",
                systemImage: "plus.rectangle.on.folder",
                parameterSummary: "Mount Mosaico View at {path}",
                parameters: [
                    CommandParameter(
                        id: "path", placeholder: "mosaico", kind: .path, semanticType: .path,
                        implicitInput: .invocationPath,
                        acceptsFreeformPath: true
                    ),
                ],
                outputFields: [
                    CommandOutputField(id: "path", label: "Mount Path", semanticType: .path),
                    CommandOutputField(id: "uri", label: "URI", semanticType: .uri, mayBeMissing: true),
                ],
                supportsPipelineExecution: true,
                requiresInteractiveUI: true,
                perform: { invocation in
                    guard let path = invocation.stringArgument("path") else {
                        throw MosaicoCommandError(errorDescription: "A mount path is required.")
                    }
                    let targetPath = try runtime.services.workspace.canonicalMountPath(path, relativeTo: invocation.logicalPath)
                    guard !runtime.services.workspace.pathExists(targetPath) else {
                        throw MosaicoCommandError(errorDescription: "A workspace item already exists at \(targetPath).")
                    }
                    let pending = SingleShotAction<String>()
                    runtime.navigation.presentSheet(
                        AnyView(
                            NavigationStack {
                                MosaicoMountEditorView(
                                    binding: nil,
                                    suggestedMountPath: targetPath,
                                    runtime: runtime,
                                    onSave: { binding in
                                        let savedPath = binding.mountPath ?? targetPath
                                        pending.resolve(savedPath)
                                        runtime.navigation.dismissSheet()
                                        runtime.navigation.openPath(savedPath, disposition: nil)
                                    },
                                    onCancel: {
                                        pending.cancel()
                                        runtime.navigation.dismissSheet()
                                    }
                                )
                            }
                        ),
                        onDismiss: {
                            pending.cancel()
                        }
                    )
                    guard let mountedPath = await pending.value() else {
                        throw MosaicoCommandError(errorDescription: "Mount cancelled.")
                    }
                    let uri = runtime.services.workspace.workspaceURI(forLogicalPath: mountedPath)
                    return .object([
                        "path": .string(mountedPath),
                        "uri": uri.map { .string($0) } ?? .null,
                    ])
                }
            ),
        ]
        if let action = runtime.commands.compiledHeadlessAction(moduleID: moduleID, actionID: "send-action") {
            commands.insert(
                LauncherCommand(
                    id: action.actionID,
                    title: "Send Action to Agent",
                    subtitle: "Run a configured Mosaico action on the current note",
                    systemImage: "paperplane",
                    parameterSummary: "Send {action} to {agent}",
                    parameters: [
                        CommandParameter(id: "action", placeholder: "action", kind: .entity, definesDynamicParameters: true),
                        CommandParameter(id: "agent", placeholder: "agent", kind: .entity),
                    ],
                    outputFields: action.outputFields,
                    headlessAction: action,
                    perform: { [weak self] invocation in
                        guard let self else { return nil }
                        return try await self.performSendAction(invocation: invocation, action: action)
                    }
                ),
                at: 0
            )
        }
        commands.append(
            LauncherCommand(
                id: "refresh-roster",
                title: "Refresh Roster",
                subtitle: "Reload active agents and channels",
                systemImage: "arrow.clockwise",
                supportsPipelineExecution: false,
                perform: { [weak self] _ in
                    guard let self else { return nil }
                    let currentMounts = self.runtime.services.workspace.mountPoints(for: self.moduleID).filter(\.available)
                    let key = currentMounts.map(\.logicalPath).sorted().joined(separator: "|")
                    self.cachedMountKey = key
                    self.startRosterStream(mounts: currentMounts, mountKey: key)
                    return nil
                }
            )
        )
        return commands
    }

    private func completeLauncherArgument(
        commandID: String,
        parameterID: String,
        query: String,
        dependencyValues: [String: CommandValue]
    ) async -> [CommandCompletion] {
        guard commandID == "send-action" else { return [] }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        switch parameterID {
        case "action":
            let inspectedActions = await MosaicoActionsStore.fetchInspectedActions(runtime: runtime)
            var result: [CommandCompletion] = []
            for inspected in inspectedActions {
                let action = inspected.action
                guard q.isEmpty || action.title.lowercased().contains(q) || action.id.lowercased().contains(q) else {
                    continue
                }
                let hasAsk = !inspected.askPrompts.isEmpty
                result.append(
                    CommandCompletion(
                        id: action.id,
                        title: action.title,
                        subtitle: action.prompt.replacingOccurrences(of: "\n", with: " "),
                        systemImage: hasAsk ? "questionmark.bubble" : "sparkles",
                        badge: hasAsk ? "Prompts" : nil,
                        section: "Mosaico Actions"
                    )
                )
            }
            return result

        case "agent":
            var entities = mentionEntities(query: query)
            if entities.isEmpty, let initialTask = rosterInitialLoadTask {
                await initialTask.value
                entities = mentionEntities(query: query)
            }
            let permanent = entities
                .filter { $0.section == .permanent }
                .map { entity in
                    CommandCompletion(
                        id: entity.entityID,
                        title: entity.handle,
                        subtitle: entity.statusText,
                        systemImage: "terminal",
                        badge: "Permanent",
                        section: "Permanent Agents"
                    )
                }
            let ephemeral = entities
                .filter { $0.section == .activeEphemeral }
                .map { entity in
                    CommandCompletion(
                        id: entity.entityID,
                        title: entity.displayName,
                        subtitle: entity.statusText,
                        systemImage: "bolt.horizontal.circle",
                        badge: "Session",
                        section: "Active Sessions"
                    )
                }
            return permanent + ephemeral

        default:
            return []
        }
    }

    private func dynamicParameters(
        for commandID: String,
        selectorParameterID: String,
        selectorValue: CommandValue
    ) async -> DynamicParameterGroup {
        guard commandID == "send-action",
              selectorParameterID == "action",
              let actionID = selectorValue.stringValue,
              !actionID.isEmpty else {
            return DynamicParameterGroup(parentParameterID: selectorParameterID, parameters: [])
        }
        guard let inspected = await MosaicoActionsStore.inspectInvokedAction(id: actionID, runtime: runtime) else {
            return DynamicParameterGroup(parentParameterID: selectorParameterID, parameters: [])
        }
        let params = inspected.askPrompts.map { spec in
            CommandParameter(id: spec.key, placeholder: spec.question, kind: .text, reuse: .perInvocation)
        }
        return DynamicParameterGroup(parentParameterID: selectorParameterID, parameters: params)
    }

    private func displayTitle(
        for commandID: String,
        parameterID: String,
        value: CommandValue
    ) -> String? {
        guard commandID == "send-action", let raw = value.stringValue else { return nil }
        switch parameterID {
        case "action":
            return MosaicoActionsStore.cachedTitle(for: raw, groupID: runtime.services.workspace.activeGroupID) ?? raw
        case "agent":
            return raw
        default:
            return nil
        }
    }

    private struct MosaicoCommandError: LocalizedError {
        let errorDescription: String?
    }

    private func performSendAction(
        invocation: CommandInvocation,
        action: HeadlessCommandDescriptor
    ) async throws -> CommandValue? {
        guard let logicalPath = invocation.logicalPath else {
            throw MosaicoCommandError(errorDescription: "No active note selected for Mosaico action.")
        }
        guard let selectedActionID = invocation.stringArgument("action"),
              let agent = invocation.stringArgument("agent") else {
            throw MosaicoCommandError(errorDescription: "Missing required action or agent parameter.")
        }
        var payload = invocation.arguments
        payload["action"] = .string(selectedActionID)
        payload["agent"] = .string(agent)
        payload["selection_offset"] = invocation.selection.map { .int(Int64($0.utf16SourceRange.lowerBound)) }
        payload["selection"] = invocation.selection.flatMap { $0.isCollapsed ? nil : .string($0.selectedText) }
        let values = try await MosaicoResourceClient.sendHeadlessAction(
            at: logicalPath,
            actionID: action.actionID,
            payload: payload,
            invocationContext: invocation.invocationContext,
            runtime: runtime
        )
        let publicFields = Set(action.outputFields.map(\.id))
        return .object(values.filter { publicFields.contains($0.key) })
    }

    private func startRosterStream(mounts: [MountPoint], mountKey: String) {
        rosterInitialLoadTask?.cancel()
        rosterStreamTask?.cancel()
        rosterStreamGeneration &+= 1
        let generation = rosterStreamGeneration
        guard !mounts.isEmpty else {
            rosterInitialLoadTask = nil
            rosterStreamTask = nil
            return
        }
        let runtime = self.runtime
        let initialTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let initial = await MosaicoResourceClient.readRosters(mounts: mounts, runtime: runtime)
            guard !Task.isCancelled, mountKey == self.cachedMountKey, generation == self.rosterStreamGeneration else {
                return
            }
            self.cachedEntities = Self.buildMentionEntities(from: initial, moduleID: self.moduleID)
        }
        rosterInitialLoadTask = initialTask
        rosterStreamTask = Task { @MainActor [weak self] in
            await initialTask.value
            guard let self, !Task.isCancelled, mountKey == self.cachedMountKey, generation == self.rosterStreamGeneration else {
                return
            }
            guard let client = self.runtime.client else { return }
            let stream = client.subscribeRoster()
            do {
                for try await _ in stream {
                    guard !Task.isCancelled,
                          mountKey == self.cachedMountKey,
                          generation == self.rosterStreamGeneration else {
                        return
                    }
                    let updated = await MosaicoResourceClient.readRosters(mounts: mounts, runtime: runtime)
                    guard !Task.isCancelled,
                          mountKey == self.cachedMountKey,
                          generation == self.rosterStreamGeneration else {
                        return
                    }
                    self.cachedEntities = Self.buildMentionEntities(from: updated, moduleID: self.moduleID)
                }
            } catch {
                // Stream ended or failed; cleared below so next mention query can restart.
            }
            if generation == self.rosterStreamGeneration {
                self.rosterStreamTask = nil
            }
        }
    }

    private nonisolated static func buildMentionEntities(
        from rosters: [MosaicoRosterPayload],
        moduleID: String
    ) -> [MentionEntity] {
        var seenHandles = Set<String>()
        var entities: [MentionEntity] = []
        for roster in rosters {
            for s in roster.sessions where seenHandles.insert(s.handle).inserted {
                entities.append(
                    MentionEntity(
                        moduleID: moduleID,
                        entityID: s.handle,
                        handle: s.handle,
                        displayName: "@\(s.handle)",
                        section: .activeEphemeral,
                        statusText: s.title.isEmpty ? s.state : "\(s.state) · \(s.title)",
                        statusTone: s.state == "working" ? .active : .neutral
                    )
                )
            }
            for a in roster.permanentAgents where seenHandles.insert(a.slug).inserted {
                entities.append(
                    MentionEntity(
                        moduleID: moduleID,
                        entityID: a.slug,
                        handle: a.slug,
                        displayName: "@\(a.slug)",
                        section: .permanent,
                        statusText: a.useCriteria.isEmpty ? a.harness : a.useCriteria,
                        statusTone: .neutral
                    )
                )
            }
        }
        return entities
    }
}
