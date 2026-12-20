import Foundation
import SpitiPluginKit
import SwiftUI

/// Compiled SwiftUI plugin for Mosaico (`plugins/mosaico/ios`).
@MainActor
public final class MosaicoUIPlugin:
    SpitiUIPlugin,
    PluginResourceProviding,
    PluginMountEditorProviding,
    PluginFencedBlockProviding,
    PluginInspectorTabProviding,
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

    private struct SessionNoteBinding: Equatable {
        let logicalPath: String
        let handle: String
    }

    private var cachedMountKey: String = ""
    private var cachedEntities: [MentionEntity] = []
    private var lastFetchAt: Date?
    private var isFetching = false
    private var rosterFetchGeneration: UInt64 = 0
    private var rosterFetchTask: Task<Void, Never>?
    private var metadataSyncTask: Task<Void, Never>?
    private var metadataSyncEnabled = false
    private var watchedSessionBindings: [SessionNoteBinding] = []
    private var watchedSettingsRevision: Int = -1
    private var cachedPublishedFieldsByLogicalPath: [String: [PluginNoteMetadataField]] = [:]

    public init() {}

    deinit {
        rosterFetchTask?.cancel()
        metadataSyncTask?.cancel()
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
            metadataSyncEnabled = false
            watchedSessionBindings = []
            watchedSettingsRevision = -1
            cachedPublishedFieldsByLogicalPath = [:]
            return
        }
        metadataSyncEnabled = true

        let bindings = context.noteBindings(propertyKey: "mosaico-agent")
            .compactMap { pair -> SessionNoteBinding? in
                let normalized = Self.normalizeAgentHandle(pair.value)
                guard !normalized.isEmpty else { return nil }
                return SessionNoteBinding(logicalPath: pair.logicalPath, handle: normalized)
            }
            .sorted { lhs, rhs in
                if lhs.logicalPath != rhs.logicalPath {
                    return lhs.logicalPath < rhs.logicalPath
                }
                return lhs.handle < rhs.handle
            }
        let settingsRevision = MosaicoLocalSettingsStore.shared.revision

        if bindings == watchedSessionBindings
            && settingsRevision == watchedSettingsRevision
            && (metadataSyncTask != nil || bindings.isEmpty) {
            return
        }

        let previousByPath = Dictionary(
            watchedSessionBindings.map { ($0.logicalPath, $0.handle) },
            uniquingKeysWith: { first, _ in first }
        )
        let settingsChanged = settingsRevision != watchedSettingsRevision
        var retained: [String: [PluginNoteMetadataField]] = [:]
        if !settingsChanged {
            for binding in bindings where previousByPath[binding.logicalPath] == binding.handle {
                if let existing = cachedPublishedFieldsByLogicalPath[binding.logicalPath] {
                    retained[binding.logicalPath] = existing
                }
            }
        }
        cachedPublishedFieldsByLogicalPath = retained
        sink.replaceMetadata(byLogicalPath: retained)

        watchedSessionBindings = bindings
        watchedSettingsRevision = settingsRevision
        startMetadataSyncIfNeeded(context: context, sink: sink)
    }

    private func startMetadataSyncIfNeeded(
        context: any PluginHostContext,
        sink: PluginMetadataSink
    ) {
        guard metadataSyncEnabled,
              !watchedSessionBindings.isEmpty,
              metadataSyncTask == nil else {
            return
        }

        let bindings = watchedSessionBindings
        let settingsRevision = watchedSettingsRevision
        let uniqueHandles = Array(Set(bindings.map(\.handle))).sorted()
        metadataSyncTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runSessionPropertiesSyncLoop(
                bindings: bindings,
                handles: uniqueHandles,
                settingsRevision: settingsRevision,
                context: context,
                sink: sink
            )
            self.metadataSyncTask = nil
            self.startMetadataSyncIfNeeded(context: context, sink: sink)
        }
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

    @MainActor
    private func runSessionPropertiesSyncLoop(
        bindings: [SessionNoteBinding],
        handles: [String],
        settingsRevision: Int,
        context: any PluginHostContext,
        sink: PluginMetadataSink
    ) async {
        let bindingPairs = bindings.map { ($0.logicalPath, $0.handle) }
        var sinceRevision = ""

        if let initialParams = Self.encodeJSON(["handles": handles]),
           let data = try? await context.queryPlugin(
               pluginID: pluginID,
               queryID: "session_properties",
               paramsJSON: initialParams
           ),
           let snapshot = try? JSONDecoder().decode(MosaicoSessionPropertiesSnapshot.self, from: data) {
            guard isCurrentMetadataSync(
                bindings: bindings,
                settingsRevision: settingsRevision
            ) else { return }
            sinceRevision = snapshot.revision
            let nextFields = Self.metadataFieldsByLogicalPath(
                bindings: bindingPairs,
                snapshot: snapshot
            )
            cachedPublishedFieldsByLogicalPath = nextFields
            sink.replaceMetadata(byLogicalPath: nextFields)
        }

        while isCurrentMetadataSync(bindings: bindings, settingsRevision: settingsRevision) {
            let waitPayload: [String: Any] = [
                "handles": handles,
                "since_revision": sinceRevision,
                "timeout_ms": 20_000,
            ]
            guard let waitParams = Self.encodeJSON(waitPayload) else { return }
            do {
                let data = try await context.queryPlugin(
                    pluginID: pluginID,
                    queryID: "wait_session_properties",
                    paramsJSON: waitParams
                )
                guard isCurrentMetadataSync(
                    bindings: bindings,
                    settingsRevision: settingsRevision
                ) else { return }
                if let response = try? JSONDecoder().decode(
                    MosaicoWaitSessionPropertiesResponse.self,
                    from: data
                ) {
                    sinceRevision = response.snapshot.revision
                    if response.changed {
                        let nextFields = Self.metadataFieldsByLogicalPath(
                            bindings: bindingPairs,
                            snapshot: response.snapshot
                        )
                        cachedPublishedFieldsByLogicalPath = nextFields
                        sink.replaceMetadata(byLogicalPath: nextFields)
                    }
                }
            } catch {
                if Task.isCancelled { return }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func isCurrentMetadataSync(
        bindings: [SessionNoteBinding],
        settingsRevision: Int
    ) -> Bool {
        !Task.isCancelled
            && metadataSyncEnabled
            && bindings == watchedSessionBindings
            && settingsRevision == watchedSettingsRevision
    }

    private static func encodeJSON(_ object: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return String(data: data, encoding: .utf8)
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

    public func makeFencedBlockView(
        language: String,
        source: String,
        noteLogicalPath: String,
        context: any PluginHostContext
    ) -> AnyView? {
        guard language.lowercased() == "mosaico" else { return nil }
        return AnyView(MosaicoRosterBlockView(noteLogicalPath: noteLogicalPath, context: context))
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

    public func inspectorTab(
        for logicalPath: String,
        context: any PluginHostContext
    ) -> PluginInspectorTab? {
        PluginInspectorTab(
            id: "mosaico",
            title: "Mosaico",
            systemImage: "bubble.left.and.text.bubble.right",
            content: AnyView(MosaicoInspectorView(noteLogicalPath: logicalPath, context: context))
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
                id: "mount-view",
                title: "Mount Mosaico View",
                subtitle: "Attach a live Mosaico view at a new path",
                systemImage: "plus.rectangle.on.folder",
                acceptsPathInput: true,
                perform: { input in
                    if let targetPath = Self.resolvedNonExistentMountPath(from: input, context: context) {
                        context.presentSheet(
                            AnyView(
                                NavigationStack {
                                    MosaicoMountEditorView(
                                        binding: nil,
                                        suggestedMountPath: targetPath,
                                        context: context,
                                        onSave: { binding in
                                            try context.upsertMount(binding)
                                            context.dismissSheet()
                                            if let path = binding.mountPath {
                                                context.openPath(path)
                                            }
                                        },
                                        onCancel: {
                                            context.dismissSheet()
                                        }
                                    )
                                }
                            )
                        )
                        return .handled
                    }
                    let scopePath = Self.defaultScopePath(for: context.selectedLogicalPath)
                    return .promptLauncher(
                        PluginLauncherPrompt(
                            scopePath: scopePath,
                            query: "mosaico",
                            selectQuery: true,
                            verb: "Mount Mosaico View"
                        )
                    )
                }
            )
        ]
        if let primary = mounts.first {
            commands.append(
                PluginLauncherCommand(
                    id: "open-channels",
                    title: "Open Channels",
                    subtitle: "\(primary.logicalPath)/channels",
                    systemImage: "number",
                    perform: { _ in
                        context.openPath("\(primary.logicalPath)/channels")
                        return .handled
                    }
                )
            )
            commands.append(
                PluginLauncherCommand(
                    id: "open-sessions",
                    title: "Open Sessions",
                    subtitle: "\(primary.logicalPath)/sessions",
                    systemImage: "terminal",
                    perform: { _ in
                        context.openPath("\(primary.logicalPath)/sessions")
                        return .handled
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
                perform: { [weak self] _ in
                    guard let self else { return .handled }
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
                    return .handled
                }
            )
        )
        return commands
    }

    private static func resolvedNonExistentMountPath(
        from input: String?,
        context: any PluginHostContext
    ) -> String? {
        guard let raw = input?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let candidate: String
        if raw.hasPrefix("/") {
            candidate = MosaicoMountEditorView.normalizeLogicalPath(raw)
        } else if let scope = defaultScopePath(for: context.selectedLogicalPath), scope != "/" {
            candidate = MosaicoMountEditorView.normalizeLogicalPath("\(scope)/\(raw)")
        } else {
            candidate = MosaicoMountEditorView.normalizeLogicalPath("/\(raw)")
        }
        guard !candidate.isEmpty, candidate != "/", !context.pathExists(candidate) else {
            return nil
        }
        return candidate
    }

    private static func defaultScopePath(for selectedLogicalPath: String?) -> String? {
        guard let selected = selectedLogicalPath?.trimmingCharacters(in: .whitespacesAndNewlines),
              !selected.isEmpty,
              selected != "/" else {
            return nil
        }
        let normalized = MosaicoMountEditorView.normalizeLogicalPath(selected)
        return normalized == "/" ? nil : normalized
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
