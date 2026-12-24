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

    @MainActor
    public final class ProcessState {
        fileprivate let sessionPropertiesFeed: MosaicoSessionPropertiesFeed

        public init() {
            sessionPropertiesFeed = MosaicoSessionPropertiesFeed(
                querySource: MosaicoSessionPropertiesQuerySource()
            )
        }
    }

    private let metadataRegistrationID = UUID()
    private let sessionPropertiesFeed: MosaicoSessionPropertiesFeed
    private var cachedMountKey: String = ""
    private var cachedEntities: [MentionEntity] = []
    private var lastFetchAt: Date?
    private var isFetching = false
    private var rosterFetchGeneration: UInt64 = 0
    private var rosterFetchTask: Task<Void, Never>?

    public convenience init(processState: ProcessState) {
        self.init(sessionPropertiesFeed: processState.sessionPropertiesFeed)
    }

    init(sessionPropertiesFeed: MosaicoSessionPropertiesFeed) {
        self.sessionPropertiesFeed = sessionPropertiesFeed
    }

    deinit {
        rosterFetchTask?.cancel()
        let feed = sessionPropertiesFeed
        let registrationID = metadataRegistrationID
        Task { @MainActor in
            feed.remove(id: registrationID)
        }
    }

    public func onHostAttached(context: any PluginHostContext) {
        try? MosaicoLocalSettingsStore.shared.syncToRust(context: context)
    }

    public func onComputedMetadataLifecycleChanged(
        enabled: Bool,
        context: any PluginHostContext,
        sink: PluginMetadataSink
    ) {
        guard enabled else {
            sessionPropertiesFeed.remove(id: metadataRegistrationID)
            return
        }

        let bindings = context.workspace.noteBindings(propertyKey: "mosaico-agent")
            .compactMap { pair -> MosaicoSessionNoteBinding? in
                let normalized = Self.normalizeAgentHandle(pair.value)
                guard !normalized.isEmpty else { return nil }
                return MosaicoSessionNoteBinding(logicalPath: pair.logicalPath, handle: normalized)
            }
            .sorted { lhs, rhs in
                if lhs.logicalPath != rhs.logicalPath {
                    return lhs.logicalPath < rhs.logicalPath
                }
                return lhs.handle < rhs.handle
            }

        sessionPropertiesFeed.update(
            id: metadataRegistrationID,
            bindings: bindings,
            settingsRevision: MosaicoLocalSettingsStore.shared.revision,
            context: context,
            sink: sink
        )
    }

    public static func normalizeAgentHandle(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasPrefix("@") {
            trimmed.removeFirst()
        }
        return trimmed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    public static func metadataFieldsByLogicalPath(
        bindings: [(logicalPath: String, handle: String)],
        snapshot: MosaicoSessionPropertiesSnapshot
    ) -> [String: [PluginNoteMetadataField]] {
        var result: [String: [PluginNoteMetadataField]] = [:]
        for binding in bindings {
            let handle = normalizeAgentHandle(binding.handle)
            guard let state = snapshot.sessions[handle],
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
            rosterFetchTask?.cancel()
            rosterFetchTask = nil
            rosterFetchGeneration &+= 1
            isFetching = false
            cachedMountKey = mountKey
            cachedEntities = []
            lastFetchAt = nil
        }
        let stale = lastFetchAt.map { Date().timeIntervalSince($0) > 15 } ?? true
        if stale && !isFetching && !mounts.isEmpty {
            isFetching = true
            rosterFetchGeneration &+= 1
            let generation = rosterFetchGeneration
            rosterFetchTask = Task { @MainActor [weak self] in
                await self?.refreshRosterCache(
                    mounts: mounts,
                    mountKey: mountKey,
                    generation: generation,
                    context: context
                )
            }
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
                id: "send-action",
                title: "Send Action to Agent",
                subtitle: "Run a configured Mosaico action on the current note",
                systemImage: "paperplane",
                parameterSummary: "Send {action} to {agent}",
                parameters: [
                    PluginCommandParameter(id: "action", placeholder: "action", kind: .entity),
                    PluginCommandParameter(id: "agent", placeholder: "agent", kind: .entity),
                ],
                outputFields: [
                    PluginCommandOutputField(id: "uri", label: "Channel URI", semanticType: .uri),
                    PluginCommandOutputField(id: "agent", label: "Agent", semanticType: .string),
                    PluginCommandOutputField(id: "channel", label: "Channel", semanticType: .string),
                ],
                perform: { [weak self] invocation, _ in
                    guard let self else { return nil }
                    return try await self.performSendAction(invocation: invocation, context: context)
                }
            ),
            PluginLauncherCommand(
                id: "mount-view",
                title: "Mount Mosaico View",
                subtitle: "Attach a live Mosaico view at a new path",
                systemImage: "plus.rectangle.on.folder",
                parameterSummary: "Mount Mosaico View at {path}",
                parameters: [
                    PluginCommandParameter(
                        id: "path", placeholder: "mosaico", kind: .path, semanticType: .path,
                        implicitInput: .invocationPath
                    ),
                ],
                supportsPipelineExecution: false,
                perform: { invocation, _ in
                    guard let path = invocation.stringArgument("path") else {
                        throw MosaicoCommandError(errorDescription: "A mount path is required.")
                    }
                    let targetPath = try context.canonicalMountPath(path, relativeTo: invocation.logicalPath)
                    guard !context.workspace.pathExists(targetPath) else {
                        throw MosaicoCommandError(errorDescription: "A workspace item already exists at \(targetPath).")
                    }
                    context.presentSheet(
                        AnyView(
                            NavigationStack {
                                MosaicoMountEditorView(
                                    binding: nil,
                                    suggestedMountPath: targetPath,
                                    context: context,
                                    onSave: { binding in
                                        context.dismissSheet()
                                        if let path = binding.mountPath {
                                            context.navigation.openPath(path)
                                        }
                                    },
                                    onCancel: {
                                        context.dismissSheet()
                                    }
                                )
                            }
                        )
                    )
                    return nil
                }
            ),
        ]
        if let primary = mounts.first {
            commands.append(
                PluginLauncherCommand(
                    id: "open-channels",
                    title: "Open Channels",
                    subtitle: "\(primary.logicalPath)/channels",
                    systemImage: "number",
                    dispositionSupport: .allPaneTargets(default: .currentPane),
                    perform: { _, disposition in
                        context.navigation.openPath("\(primary.logicalPath)/channels", disposition: disposition)
                        return nil
                    }
                )
            )
            commands.append(
                PluginLauncherCommand(
                    id: "open-sessions",
                    title: "Open Sessions",
                    subtitle: "\(primary.logicalPath)/sessions",
                    systemImage: "terminal",
                    dispositionSupport: .allPaneTargets(default: .currentPane),
                    perform: { _, disposition in
                        context.navigation.openPath("\(primary.logicalPath)/sessions", disposition: disposition)
                        return nil
                    }
                )
            )
        }
        commands.append(
            PluginLauncherCommand(
                id: "refresh-roster",
                title: "Refresh Roster",
                subtitle: "Reload active agents and channels",
                systemImage: "arrow.clockwise",
                supportsPipelineExecution: false,
                perform: { [weak self] _, _ in
                    guard let self else { return nil }
                    let currentMounts = context.mountPoints(for: self.pluginID).filter(\.available)
                    let key = currentMounts.map(\.logicalPath).sorted().joined(separator: "|")
                    self.rosterFetchTask?.cancel()
                    self.rosterFetchGeneration &+= 1
                    let generation = self.rosterFetchGeneration
                    self.isFetching = true
                    self.rosterFetchTask = Task { @MainActor in
                        await self.refreshRosterCache(
                            mounts: currentMounts,
                            mountKey: key,
                            generation: generation,
                            context: context
                        )
                    }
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
        boundArguments: [String: CommandValue],
        context: any PluginHostContext
    ) async -> [PluginCommandCompletion] {
        guard commandID == "send-action" else { return [] }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        switch parameterID {
        case "action":
            let actions = MosaicoActionsStore.loadActions(context: context)
            var result: [PluginCommandCompletion] = []
            for action in actions where q.isEmpty || action.title.lowercased().contains(q) || action.id.lowercased().contains(q) {
                let inspected = await MosaicoActionsStore.inspectAction(action, context: context)
                let hasAsk = !(inspected?.askPrompts.isEmpty ?? true)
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
            if entities.isEmpty, let fetchTask = rosterFetchTask {
                await fetchTask.value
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
        boundArguments: [String: CommandValue],
        context: any PluginHostContext
    ) async -> [PluginCommandParameter] {
        guard commandID == "send-action",
              let actionID = boundArguments["action"]?.stringValue,
              !actionID.isEmpty else {
            return []
        }
        let actions = MosaicoActionsStore.loadActions(context: context)
        guard let action = actions.first(where: { $0.id.caseInsensitiveCompare(actionID) == .orderedSame }) else {
            return []
        }
        guard let inspected = await MosaicoActionsStore.inspectAction(action, context: context) else {
            return []
        }
        return inspected.askPrompts.map { spec in
            PluginCommandParameter(id: spec.key, placeholder: spec.question, kind: .text)
        }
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
            return MosaicoActionsStore.loadActions(context: context)
                .first(where: { $0.id.caseInsensitiveCompare(raw) == .orderedSame })?
                .title ?? raw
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
        context: any PluginHostContext
    ) async throws -> CommandValue? {
        guard let logicalPath = invocation.logicalPath else {
            throw MosaicoCommandError(errorDescription: "No active note selected for Mosaico action.")
        }
        guard let actionID = invocation.stringArgument("action"),
              let agent = invocation.stringArgument("agent") else {
            throw MosaicoCommandError(errorDescription: "Missing required action or agent parameter.")
        }
        var payload: [String: Any] = [
            "action": actionID,
            "agent": agent,
        ]
        if let sel = invocation.selection {
            payload["selection_offset"] = sel.utf16SourceRange.lowerBound
            if !sel.isCollapsed {
                payload["selection"] = sel.selectedText
            }
        }
        for (k, v) in invocation.arguments where k.hasPrefix("ask_") {
            if let s = v.stringValue {
                payload[k] = s
            }
        }
        if let ws = invocation.stringArgument("workspace") {
            payload["workspace"] = ws
        }
        if let relay = invocation.stringArgument("relay") {
            payload["relay"] = relay
        }
        let data = try JSONSerialization.data(withJSONObject: payload)
        guard let json = String(data: data, encoding: .utf8) else {
            throw MosaicoCommandError(errorDescription: "Could not encode Mosaico action payload.")
        }
        let result = try await context.noteData.invokeNoteAction(
            for: logicalPath,
            pluginID: pluginID,
            actionID: "send-action",
            payloadJSON: json,
            author: "",
            role: "human",
            invocationContext: invocation.invocationContext
        )
        if !result.ok {
            let msg = result.payloadJSON.isEmpty ? "The action could not be dispatched." : result.payloadJSON
            throw MosaicoCommandError(errorDescription: msg)
        }
        return try CommandValue.decodeJSONString(result.payloadJSON)
    }

    private func presentActionError(
        title: String,
        message: String,
        context: any PluginHostContext
    ) {
        context.presentSheet(
            AnyView(
                NavigationStack {
                    ContentUnavailableView(
                        title,
                        systemImage: "exclamationmark.triangle",
                        description: Text(message)
                    )
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { context.dismissSheet() }
                        }
                    }
                }
                .presentationDetents([.medium])
            )
        )
    }

    @MainActor
    private func refreshRosterCache(
        mounts: [PluginMountPoint],
        mountKey: String,
        generation: UInt64,
        context: any PluginHostContext
    ) async {
        defer {
            if generation == rosterFetchGeneration {
                isFetching = false
            }
        }
        var rawPayloads: [Data] = []
        rawPayloads.reserveCapacity(mounts.count)
        for mount in mounts {
            guard !Task.isCancelled else { return }
            if let payload = try? await context.readVirtualResource(at: mount.logicalPath) {
                rawPayloads.append(payload.bytes)
            }
        }
        guard !Task.isCancelled else { return }
        let pluginID = self.pluginID
        let entities = await Task.detached(priority: .userInitiated) {
            Self.decodeMentionEntities(from: rawPayloads, pluginID: pluginID)
        }.value
        guard !Task.isCancelled,
              mountKey == cachedMountKey,
              generation == rosterFetchGeneration else {
            return
        }
        cachedEntities = entities
        lastFetchAt = Date()
    }

    private nonisolated static func decodeMentionEntities(
        from payloads: [Data],
        pluginID: String
    ) -> [MentionEntity] {
        var seenHandles = Set<String>()
        var entities: [MentionEntity] = []
        let decoder = JSONDecoder()
        for bytes in payloads {
            guard let roster = try? decoder.decode(MosaicoRosterPayload.self, from: bytes) else {
                continue
            }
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
