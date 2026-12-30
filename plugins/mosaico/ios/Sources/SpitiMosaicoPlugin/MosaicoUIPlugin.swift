import Foundation
import SpitiPluginKit
import SwiftUI

/// Compiled SwiftUI plugin for Mosaico (`plugins/mosaico/ios`).
@MainActor
public final class MosaicoUIPlugin:
    SpitiUIPlugin,
    PluginResourceProviding,
    PluginMountEditorProviding,
    PluginBlockProviding,
    PluginPathSettingsSectionProviding,
    PluginMentionProviding,
    PluginLauncherCommandProviding,
    PluginComputedPropertyProviding
{
    public let pluginID = "mosaico"
    public let displayName = "Mosaico"
    public let registeredFenceLanguages: Set<String> = ["mosaico"]
    public static let unansweredQuestionsPropertyKey = "mosaico:unanswered-questions"

    public var computedPropertyDescriptors: [PluginComputedPropertyDescriptor] {
        [
            PluginComputedPropertyDescriptor(
                key: Self.unansweredQuestionsPropertyKey,
                label: "Unanswered Questions",
                kind: .boolean
            )
        ]
    }

    private let sessionPropertiesFeed: MosaicoSessionPropertiesFeed
    private var cachedMountKey: String = ""
    private var cachedEntities: [MentionEntity] = []
    private var rosterStreamGeneration: UInt64 = 0
    private var rosterInitialLoadTask: Task<Void, Never>?
    private var rosterStreamTask: Task<Void, Never>?

    public convenience init() {
        self.init(sessionPropertiesFeed: MosaicoSessionPropertiesFeed())
    }

    init(sessionPropertiesFeed: MosaicoSessionPropertiesFeed) {
        self.sessionPropertiesFeed = sessionPropertiesFeed
    }

    deinit {
        rosterInitialLoadTask?.cancel()
        rosterStreamTask?.cancel()
        let feed = sessionPropertiesFeed
        Task { @MainActor [feed] in
            feed.cancel()
        }
    }

    public func onHostAttached(context: any PluginHostContext) {
        try? MosaicoLocalSettingsStore.shared.syncToRust(context: context)
    }

    public var observedBindingPropertyKeys: Set<String> { ["mosaico-agent"] }

    public func onComputedMetadataEvent(
        _ event: PluginComputedMetadataEvent,
        context: any PluginHostContext,
        sink: PluginMetadataSink
    ) {
        switch event {
        case .deactivated:
            sessionPropertiesFeed.cancel()
        case .activated(let bindingsByKey):
            let rawMap = bindingsByKey["mosaico-agent"] ?? [:]
            let bindings = rawMap.compactMap { logicalPath, value -> MosaicoSessionNoteBinding? in
                let normalized = Self.normalizeAgentHandle(value)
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
                context: context,
                sink: sink
            )
        case .bindingsChanged(let propertyKey, let upserts, let removals):
            guard propertyKey == "mosaico-agent" else { return }
            let normalizedUpserts = Dictionary(
                uniqueKeysWithValues: upserts.compactMap { path, value -> (String, String)? in
                    let normalized = Self.normalizeAgentHandle(value)
                    return normalized.isEmpty ? nil : (path, normalized)
                }
            )
            var effectiveRemovals = removals
            for (path, value) in upserts where Self.normalizeAgentHandle(value).isEmpty {
                effectiveRemovals.insert(path)
            }
            sessionPropertiesFeed.applyBindingDelta(
                upserts: normalizedUpserts,
                removals: effectiveRemovals,
                settingsRevision: MosaicoLocalSettingsStore.shared.revision,
                context: context,
                sink: sink
            )
        case .localConfigChanged:
            sessionPropertiesFeed.handleLocalConfigChanged(
                settingsRevision: MosaicoLocalSettingsStore.shared.revision,
                context: context,
                sink: sink
            )
        }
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
    ) -> [String: [PluginNoteMetadataField]] {
        var result: [String: [PluginNoteMetadataField]] = [:]
        for binding in bindings {
            let handle = normalizeAgentHandle(binding.handle)
            guard let state = sessions[handle],
                  state.complete,
                  let hasUnanswered = state.unansweredQuestions else {
                continue
            }
            result[binding.logicalPath] = [
                PluginNoteMetadataField(
                    key: unansweredQuestionsPropertyKey,
                    label: "Unanswered Questions",
                    value: hasUnanswered ? "true" : "false"
                )
            ]
        }
        return result
    }

    public func appSettingsEntry(context: any PluginHostContext) -> PluginAppSettingsEntry? {
        PluginAppSettingsEntry(
            id: pluginID,
            title: displayName,
            systemImage: "bubble.left.and.text.bubble.right.fill",
            badgeTint: .orange,
            content: AnyView(MosaicoSettingsView(context: context))
        )
    }

    /// Resolves the nearest configured Mosaico mount for a note path (or first mount if global).
    public static func nearestMount(
        for logicalPath: String,
        context: any PluginHostContext
    ) -> PluginMountPoint? {
        let mounts = context.mountPoints(for: "mosaico").filter(\.available)
        guard !mounts.isEmpty else { return nil }
        // Prefer mount sharing the longest directory prefix with `logicalPath`.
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

    public func makeResourceView(
        for resourceKind: String,
        logicalPath: String,
        context: any PluginHostContext
    ) -> AnyView? {
        switch resourceKind {
        case "mosaico.channel":
            return AnyView(MosaicoChannelView(logicalPath: logicalPath, context: context))
        case "mosaico.session":
            return AnyView(MosaicoSessionView(logicalPath: logicalPath, context: context))
        case "mosaico.roster":
            return AnyView(MosaicoRosterView(logicalPath: logicalPath, context: context))
        case "mosaico.channels_index":
            return AnyView(
                MosaicoIndexListView(logicalPath: logicalPath, title: "Channels", context: context)
            )
        case "mosaico.sessions_index":
            return AnyView(
                MosaicoIndexListView(logicalPath: logicalPath, title: "Sessions", context: context)
            )
        default:
            return nil
        }
    }

    public func makeBlockView(
        input: PluginBlockInput,
        actions: PluginBlockActions,
        context: any PluginHostContext
    ) -> AnyView? {
        guard input.language.lowercased() == "mosaico" else { return nil }
        return AnyView(MosaicoRosterBlockView(noteLogicalPath: input.noteLogicalPath, context: context))
    }

    public func makeMountEditorView(
        binding: PluginMountBinding?,
        suggestedMountPath: String?,
        context: any PluginHostContext,
        onSave: @escaping @MainActor (PluginMountBinding) throws -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) -> AnyView? {
        AnyView(
            MosaicoMountEditorView(
                binding: binding,
                suggestedMountPath: suggestedMountPath,
                context: context,
                onSave: onSave,
                onCancel: onCancel
            )
        )
    }

    public func pathSettingsSections(
        for resourceKind: String,
        logicalPath: String,
        context: any PluginHostContext
    ) -> [PluginPathSettingsSection] {
        guard resourceKind == PluginResourceKind.note else { return [] }
        return [
            PluginPathSettingsSection(
                id: "mosaico-note-binding",
                title: "Mosaico",
                systemImage: "bubble.left.and.text.bubble.right",
                content: AnyView(
                    MosaicoNoteBindingControlsView(
                        noteLogicalPath: logicalPath,
                        context: context
                    )
                )
            )
        ]
    }

    public func mentionEntities(query: String, context: any PluginHostContext) -> [MentionEntity] {
        let mounts = context.mountPoints(for: pluginID).filter(\.available)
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
            startRosterStream(mounts: mounts, mountKey: mountKey, context: context)
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return cachedEntities }
        return cachedEntities.filter {
            $0.handle.lowercased().contains(trimmed)
                || $0.displayName.lowercased().contains(trimmed)
        }
    }

    public func launcherCommands(context: any PluginHostContext) -> [PluginLauncherCommand] {
        let mounts = context.mountPoints(for: pluginID).filter(\.available)
        var commands: [PluginLauncherCommand] = [
            PluginLauncherCommand(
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
                    PluginCommandOutputField(id: "path", label: "Mount Path", semanticType: .path),
                    PluginCommandOutputField(id: "uri", label: "URI", semanticType: .uri, mayBeMissing: true),
                ],
                supportsPipelineExecution: true,
                requiresInteractiveUI: true,
                perform: { invocation in
                    guard let path = invocation.stringArgument("path") else {
                        throw MosaicoCommandError(errorDescription: "A mount path is required.")
                    }
                    let targetPath = try context.canonicalMountPath(path, relativeTo: invocation.logicalPath)
                    guard !context.workspace.pathExists(targetPath) else {
                        throw MosaicoCommandError(errorDescription: "A workspace item already exists at \(targetPath).")
                    }
                    let pending = SingleShotAction<String>()
                    context.presentSheet(
                        AnyView(
                            NavigationStack {
                                MosaicoMountEditorView(
                                    binding: nil,
                                    suggestedMountPath: targetPath,
                                    context: context,
                                    onSave: { binding in
                                        let savedPath = binding.mountPath ?? targetPath
                                        pending.resolve(savedPath)
                                        context.dismissSheet()
                                        context.navigation.openPath(savedPath)
                                    },
                                    onCancel: {
                                        pending.cancel()
                                        context.dismissSheet()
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
                    let uri = context.workspace.workspaceURI(forLogicalPath: mountedPath)
                    return .object([
                        "path": .string(mountedPath),
                        "uri": uri.map { .string($0) } ?? .null,
                    ])
                }
            ),
        ]
        if let action = context.compiledHeadlessAction(pluginID: pluginID, actionID: "send-action") {
            commands.insert(
                PluginLauncherCommand(
                    registration: .headless(action),
                    title: "Send Action to Agent",
                    subtitle: "Run a configured Mosaico action on the current note",
                    systemImage: "paperplane",
                    parameterSummary: "Send {action} to {agent}",
                    parameters: [
                        CommandParameter(id: "action", placeholder: "action", kind: .entity, definesDynamicParameters: true),
                        CommandParameter(id: "agent", placeholder: "agent", kind: .entity),
                    ],
                    perform: { [weak self] invocation in
                        guard let self else { return nil }
                        return try await self.performSendAction(invocation: invocation, action: action, context: context)
                    }
                ),
                at: 0
            )
        }
        commands.append(
            PluginLauncherCommand(
                id: "refresh-roster",
                title: "Refresh Roster",
                subtitle: "Reload active agents and channels",
                systemImage: "arrow.clockwise",
                supportsPipelineExecution: false,
                perform: { [weak self] _ in
                    guard let self else { return nil }
                    let currentMounts = context.mountPoints(for: self.pluginID).filter(\.available)
                    let key = currentMounts.map(\.logicalPath).sorted().joined(separator: "|")
                    self.cachedMountKey = key
                    self.startRosterStream(mounts: currentMounts, mountKey: key, context: context)
                    return nil
                }
            )
        )
        return commands
    }

    public func completeLauncherArgument(
        commandID: String,
        parameterID: String,
        query: String,
        dependencyValues: [String: CommandValue],
        context: any PluginHostContext
    ) async -> [PluginCommandCompletion] {
        guard commandID == "send-action" else { return [] }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        switch parameterID {
        case "action":
            let inspectedActions = await MosaicoActionsStore.fetchInspectedActions(context: context)
            var result: [PluginCommandCompletion] = []
            for inspected in inspectedActions {
                let action = inspected.action
                guard q.isEmpty || action.title.lowercased().contains(q) || action.id.lowercased().contains(q) else {
                    continue
                }
                let hasAsk = !inspected.askPrompts.isEmpty
                result.append(
                    PluginCommandCompletion(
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
            var entities = mentionEntities(query: query, context: context)
            if entities.isEmpty, let initialTask = rosterInitialLoadTask {
                await initialTask.value
                entities = mentionEntities(query: query, context: context)
            }
            let permanent = entities
                .filter { $0.section == .permanent }
                .map { entity in
                    PluginCommandCompletion(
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
                    PluginCommandCompletion(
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

    public func dynamicParameters(
        for commandID: String,
        selectorParameterID: String,
        selectorValue: CommandValue,
        context: any PluginHostContext
    ) async -> DynamicParameterGroup {
        guard commandID == "send-action",
              selectorParameterID == "action",
              let actionID = selectorValue.stringValue,
              !actionID.isEmpty else {
            return DynamicParameterGroup(parentParameterID: selectorParameterID, parameters: [])
        }
        guard let inspected = await MosaicoActionsStore.inspectInvokedAction(id: actionID, context: context) else {
            return DynamicParameterGroup(parentParameterID: selectorParameterID, parameters: [])
        }
        let params = inspected.askPrompts.map { spec in
            CommandParameter(id: spec.key, placeholder: spec.question, kind: .text, reuse: .perInvocation)
        }
        return DynamicParameterGroup(parentParameterID: selectorParameterID, parameters: params)
    }

    public func displayTitle(
        for commandID: String,
        parameterID: String,
        value: CommandValue,
        context: any PluginHostContext
    ) -> String? {
        guard commandID == "send-action", let raw = value.stringValue else { return nil }
        switch parameterID {
        case "action":
            return MosaicoActionsStore.cachedTitle(for: raw, groupID: context.activeGroupID) ?? raw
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
        invocation: PluginCommandInvocation,
        action: PluginHeadlessAction,
        context: any PluginHostContext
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
            context: context
        )
        let publicFields = Set(action.outputFields.map(\.id))
        return .object(values.filter { publicFields.contains($0.key) })
    }

    @MainActor
    private func startRosterStream(
        mounts: [PluginMountPoint],
        mountKey: String,
        context: any PluginHostContext
    ) {
        rosterInitialLoadTask?.cancel()
        rosterStreamTask?.cancel()
        rosterStreamGeneration &+= 1
        let generation = rosterStreamGeneration
        guard !mounts.isEmpty else {
            rosterInitialLoadTask = nil
            rosterStreamTask = nil
            return
        }
        let initialTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let initial = await MosaicoResourceClient.readRosters(mounts: mounts, context: context)
            guard !Task.isCancelled, mountKey == self.cachedMountKey, generation == self.rosterStreamGeneration else {
                return
            }
            self.cachedEntities = Self.buildMentionEntities(from: initial, pluginID: self.pluginID)
        }
        rosterInitialLoadTask = initialTask
        rosterStreamTask = Task { @MainActor [weak self] in
            await initialTask.value
            guard let self, !Task.isCancelled, mountKey == self.cachedMountKey, generation == self.rosterStreamGeneration else {
                return
            }
            let stream = context.subscribePluginStream(pluginID: self.pluginID, streamID: "session_roster")
            do {
                for try await _ in stream {
                    guard !Task.isCancelled,
                          mountKey == self.cachedMountKey,
                          generation == self.rosterStreamGeneration else {
                        return
                    }
                    let updated = await MosaicoResourceClient.readRosters(mounts: mounts, context: context)
                    guard !Task.isCancelled,
                          mountKey == self.cachedMountKey,
                          generation == self.rosterStreamGeneration else {
                        return
                    }
                    self.cachedEntities = Self.buildMentionEntities(from: updated, pluginID: self.pluginID)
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
        pluginID: String
    ) -> [MentionEntity] {
        var seenHandles = Set<String>()
        var entities: [MentionEntity] = []
        for roster in rosters {
            for s in roster.sessions where seenHandles.insert(s.handle).inserted {
                entities.append(
                    MentionEntity(
                        pluginID: pluginID,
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
                        pluginID: pluginID,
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
