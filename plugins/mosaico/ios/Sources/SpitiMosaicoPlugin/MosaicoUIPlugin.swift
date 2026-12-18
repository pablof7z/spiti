import Foundation
import SpitiPluginKit
import SwiftUI

/// Compiled SwiftUI plugin for Mosaico (`plugins/mosaico/ios`).
@MainActor
public final class MosaicoUIPlugin: SpitiUIPlugin {
    public let pluginID = "mosaico"
    public let displayName = "Mosaico"
    public let registeredFenceLanguages: Set<String> = ["mosaico"]

    private var cachedMountKey: String = ""
    private var cachedEntities: [MentionEntity] = []
    private var lastFetchAt: Date?
    private var isFetching = false

    public init() {}

    public func onHostAttached(context: any PluginHostContext) {
        try? MosaicoLocalSettingsStore.shared.syncToRust(context: context)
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

    public func mentionEntities(query: String, context: any PluginHostContext) -> [MentionEntity] {
        let mounts = context.mountPoints(for: pluginID).filter(\.available)
        let mountKey = mounts.map(\.logicalPath).sorted().joined(separator: "|")
        if mountKey != cachedMountKey {
            cachedMountKey = mountKey
            cachedEntities = []
            lastFetchAt = nil
        }
        let stale = lastFetchAt.map { Date().timeIntervalSince($0) > 15 } ?? true
        if stale && !isFetching && !mounts.isEmpty {
            isFetching = true
            Task { @MainActor [weak self] in
                await self?.refreshRosterCache(mounts: mounts, mountKey: mountKey, context: context)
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
                id: "mosaico.mount-view",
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
                    id: "mosaico.open-channels",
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
                    id: "mosaico.open-sessions",
                    title: "Open Sessions",
                    subtitle: "\(primary.logicalPath)/sessions",
                    systemImage: "terminal",
                    perform: { _ in
                        context.openPath("\(primary.logicalPath)/sessions")
                        return .handled
                    }
                )
            )
            commands.append(
                PluginLauncherCommand(
                    id: "mosaico.manage-agent-identities",
                    title: "Manage Agent Identities",
                    subtitle: "Add Mosaico agents as assignable group members",
                    systemImage: "person.badge.plus",
                    perform: { _ in
                        context.presentSheet(
                            AnyView(
                                MosaicoAgentIdentitiesSheet(
                                    mountLogicalPath: primary.logicalPath,
                                    context: context,
                                    onDismiss: { context.dismissSheet() }
                                )
                            )
                        )
                        return .handled
                    }
                )
            )
        }
        commands.append(
            PluginLauncherCommand(
                id: "mosaico.refresh-roster",
                title: "Refresh Roster",
                subtitle: "Reload active agents and channels",
                systemImage: "arrow.clockwise",
                perform: { [weak self] _ in
                    guard let self else { return .handled }
                    let currentMounts = context.mountPoints(for: self.pluginID).filter(\.available)
                    let key = currentMounts.map(\.logicalPath).sorted().joined(separator: "|")
                    Task { @MainActor in
                        await self.refreshRosterCache(mounts: currentMounts, mountKey: key, context: context)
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
        context: any PluginHostContext
    ) async {
        defer { isFetching = false }
        var seenHandles = Set<String>()
        var entities: [MentionEntity] = []
        for mount in mounts {
            guard let payload = try? await context.readVirtualResource(at: mount.logicalPath),
                  let roster = try? JSONDecoder().decode(MosaicoRosterPayload.self, from: payload.bytes) else {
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
        if mountKey == cachedMountKey {
            cachedEntities = entities
            lastFetchAt = Date()
        }
    }
}
