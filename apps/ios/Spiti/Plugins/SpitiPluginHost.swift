import Foundation
import NotesPeer
import SpitiPluginKit
import SwiftUI

/// Central runtime plugin host for one `WorkspaceStore` / group.
@MainActor
final class SpitiPluginHost: ObservableObject, PluginHostContext {
    @Published private(set) var enabledPluginIDs: Set<String> = []
    @Published private(set) var compiledDescriptors: [FfiPluginDescriptor] = []
    @Published private(set) var mountPoints: [PluginMountPoint] = []
    @Published private(set) var mounts: [FfiMountBinding] = []
    @Published private(set) var virtualChildrenByPath: [String: [PluginVirtualNode]] = [:]

    private let uiPlugins: [any SpitiUIPlugin]
    private weak var store: WorkspaceStore?
    private var openPathHandler: ((String) -> Void)?

    init(
        store: WorkspaceStore? = nil,
        uiPlugins: [any SpitiUIPlugin]? = nil,
        openPathHandler: ((String) -> Void)? = nil
    ) {
        self.store = store
        self.uiPlugins = uiPlugins ?? GeneratedPluginRegistry.compiledUIPlugins()
        self.openPathHandler = openPathHandler
    }

    func attach(store: WorkspaceStore, openPathHandler: @escaping (String) -> Void) {
        self.store = store
        self.openPathHandler = openPathHandler
        refreshFromStore()
    }

    func refreshFromStore() {
        guard let peer = store?.notes else {
            enabledPluginIDs = []
            compiledDescriptors = []
            mountPoints = []
            mounts = []
            return
        }
        compiledDescriptors = peer.compiledPlugins()
        if let cfg = try? peer.pluginGroupConfig() {
            enabledPluginIDs = Set(cfg.enabled)
            mounts = cfg.mounts
        } else {
            enabledPluginIDs = []
            mounts = []
        }
        if let nodes = try? peer.workspaceMountPoints() {
            mountPoints = nodes.map {
                PluginMountPoint(
                    mountID: $0.mountId,
                    logicalPath: $0.logicalPath,
                    parentLogicalPath: $0.parentLogicalPath,
                    title: $0.title,
                    pluginID: $0.pluginId,
                    available: $0.available
                )
            }
        } else {
            mountPoints = []
        }
        // Sync enabled plugin fence languages into SegmentedDocumentCodec.
        SegmentedDocumentCodec.registeredPluginFenceLanguages = registeredFenceLanguages
        store?.bumpSidebarRevisionForPluginUpdate()
        // Eagerly warm plugin mention caches so the first `@` keystroke has entities ready.
        if !mountPoints.isEmpty {
            for plugin in enabledUIPlugins {
                _ = plugin.mentionEntities(query: "", context: self)
            }
        }
    }

    var enabledUIPlugins: [any SpitiUIPlugin] {
        uiPlugins.filter { enabledPluginIDs.contains($0.pluginID) }
    }

    var registeredFenceLanguages: Set<String> {
        var langs = Set<String>()
        for p in enabledUIPlugins {
            for lang in p.registeredFenceLanguages {
                langs.insert(lang.lowercased())
            }
        }
        return langs
    }

    func setPluginEnabled(_ pluginID: String, enabled: Bool) throws {
        guard let peer = store?.notes else { return }
        try peer.setPluginEnabled(pluginId: pluginID, enabled: enabled)
        refreshFromStore()
    }

    func upsertMount(_ binding: FfiMountBinding) throws {
        guard let peer = store?.notes else { return }
        try peer.upsertPluginMount(mount: binding)
        refreshFromStore()
    }

    func removeMount(id: String) throws {
        guard let peer = store?.notes else { return }
        try peer.removePluginMount(mountId: id)
        refreshFromStore()
    }

    func resolvePath(_ logicalPath: String) -> FfiResolvedPath? {
        guard let peer = store?.notes else { return nil }
        return try? peer.resolvePath(logicalPath: logicalPath)
    }

    /// Pure O(mounts) in-memory check (zero FFI / mutex / Catalog::load on @MainActor).
    func isKnownVirtualOrUnavailablePath(_ path: String) -> Bool {
        guard !mountPoints.isEmpty, path.hasPrefix("/") else { return false }
        return mountPoints.contains { mount in
            path == mount.logicalPath || path.hasPrefix(mount.logicalPath + "/")
        }
    }

    func loadVirtualChildrenIfNeeded(for logicalPath: String) {
        guard virtualChildrenByPath[logicalPath] == nil else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let page = try? await self.listVirtualChildren(at: logicalPath, cursor: nil, limit: 100) {
                self.virtualChildrenByPath[logicalPath] = page.nodes
                self.store?.bumpSidebarRevisionForPluginUpdate()
            }
        }
    }

    func makeResourceView(for resourceKind: String, logicalPath: String) -> AnyView? {
        for plugin in enabledUIPlugins {
            if let view = plugin.makeResourceView(
                for: resourceKind,
                logicalPath: logicalPath,
                context: self
            ) {
                return view
            }
        }
        return nil
    }

    func makeFencedBlockView(language: String, source: String, noteLogicalPath: String) -> AnyView? {
        let lower = language.lowercased()
        for plugin in enabledUIPlugins where plugin.registeredFenceLanguages.contains(lower) {
            if let view = plugin.makeFencedBlockView(
                language: lower,
                source: source,
                noteLogicalPath: noteLogicalPath,
                context: self
            ) {
                return view
            }
        }
        return nil
    }

    func inspectorTabs(for logicalPath: String) -> [PluginInspectorTab] {
        enabledUIPlugins.compactMap { $0.inspectorTab(for: logicalPath, context: self) }
    }

    func mentionEntities(query: String) -> [MentionEntity] {
        enabledUIPlugins.flatMap { $0.mentionEntities(query: query, context: self) }
    }

    func launcherCommands() -> [PluginLauncherCommand] {
        enabledUIPlugins.flatMap { $0.launcherCommands(context: self) }
    }

    // MARK: - PluginHostContext

    func mountPoints(for pluginID: String) -> [PluginMountPoint] {
        mountPoints.filter { $0.pluginID == pluginID }
    }

    func noteProperties(for logicalPath: String) -> [String: String] {
        guard let store else { return [:] }
        guard let storagePath = store.index.pathCatalog.resolveStoragePath(forLogical: logicalPath),
              let summary = store.index.entries.first(where: { $0.path == storagePath }) else {
            return [:]
        }
        return summary.frontmatterProperties
    }

    func listVirtualChildren(
        at logicalPath: String,
        cursor: String?,
        limit: UInt32
    ) async throws -> PluginVirtualPage {
        guard let peer = store?.notes else {
            return PluginVirtualPage(nodes: [], nextCursor: nil)
        }
        let page = try await Task.detached(priority: .userInitiated) {
            try peer.listVirtualChildren(logicalPath: logicalPath, cursor: cursor, limit: limit)
        }.value
        return PluginVirtualPage(
            nodes: page.nodes.map(Self.mapNode),
            nextCursor: page.nextCursor
        )
    }

    func readVirtualResource(at logicalPath: String) async throws -> PluginArtifactPayload {
        guard let peer = store?.notes else {
            throw FfiPluginError.NotFound(message: logicalPath)
        }
        let payload = try await Task.detached(priority: .userInitiated) {
            try peer.readVirtualResource(logicalPath: logicalPath)
        }.value
        return Self.mapPayload(payload)
    }

    func invokeVirtualAction(
        at logicalPath: String,
        actionID: String,
        payloadJSON: String
    ) async throws -> PluginActionResult {
        guard let peer = store?.notes else {
            throw FfiPluginError.NotFound(message: logicalPath)
        }
        let result = try await Task.detached(priority: .userInitiated) {
            try peer.invokeVirtualAction(
                logicalPath: logicalPath,
                actionId: actionID,
                payloadJson: payloadJSON
            )
        }.value
        return PluginActionResult(
            ok: result.ok,
            message: result.message,
            updatedPayload: result.updatedPayload.map(Self.mapPayload)
        )
    }

    func pollVirtualDelta(
        at logicalPath: String,
        sinceCursor: String?,
        timeoutMs: UInt32
    ) async throws -> PluginProviderDelta? {
        guard let peer = store?.notes else { return nil }
        let delta = try await Task.detached(priority: .utility) {
            try peer.pollVirtualDelta(
                logicalPath: logicalPath,
                sinceCursor: sinceCursor,
                timeoutMs: timeoutMs
            )
        }.value
        return delta.map {
            PluginProviderDelta(cursor: $0.cursor, payload: $0.payload.map(Self.mapPayload))
        }
    }

    func openPath(_ logicalPath: String) {
        openPathHandler?(logicalPath)
    }

    private static func mapNode(_ n: FfiVirtualNode) -> PluginVirtualNode {
        PluginVirtualNode(
            logicalPath: n.logicalPath,
            relPath: n.relPath,
            title: n.title,
            resourceKind: n.resourceKind,
            isContainer: n.isContainer,
            icon: n.icon,
            badgeText: n.badgeText,
            statusTone: n.statusTone.map(mapTone)
        )
    }

    private static func mapTone(_ t: FfiStatusTone) -> PluginStatusTone {
        switch t {
        case .neutral: return .neutral
        case .active: return .active
        case .warning: return .warning
        case .error: return .error
        }
    }

    private static func mapPayload(_ p: FfiArtifactPayload) -> PluginArtifactPayload {
        PluginArtifactPayload(
            resourceKind: p.resourceKind,
            contentType: p.contentType,
            bytes: Data(p.bytes),
            cursor: p.cursor,
            readable: p.capabilities.readable,
            streamable: p.capabilities.streamable,
            writable: p.capabilities.writable
        )
    }
}
