import Combine
import Foundation
import NotesPeer
import Observation
import SpitiPluginKit
import SwiftUI

/// Fine-grained `@Observable` revision holder so SwiftUI link surfaces re-render when
/// async plugin link presentations arrive without firing `SpitiPluginHost.objectWillChange`.
@Observable
@MainActor
final class LinkPresentationInvalidator {
    private(set) var revision: Int = 0

    func invalidate() {
        revision &+= 1
    }
}

/// Identifiable sheet wrapper for plugin-presented native SwiftUI views.
struct IdentifiedPluginSheet: Identifiable {
    let id = UUID()
    let view: AnyView
    let onDismiss: (@MainActor () -> Void)?

    init(view: AnyView, onDismiss: (@MainActor () -> Void)? = nil) {
        self.view = view
        self.onDismiss = onDismiss
    }
}

/// Host-scoped sidebar accessory wrapper ensuring globally unique IDs across plugins.
struct HostSidebarAccessory: Identifiable {
    let id: PluginScopedID
    let pluginID: String
    let accessory: PluginSidebarAccessory
}

/// Per-scene navigation and sheet routing registered by each `WorkspaceRootView`.
@MainActor
struct ScenePluginRouter {
    let openPath: (_ logicalPath: String, _ disposition: Disposition?) -> Void
    let openURL: (_ url: URL) -> Void
    let openPluginTarget: (_ target: PluginNavigationTarget, _ disposition: Disposition?, _ revealIfOpen: Bool) -> String?
    let updatePluginPane: (_ paneID: UUID, _ title: String?, _ payloadJSON: String?) -> Void
    let ownsPane: (_ paneID: UUID) -> Bool
    let selectedLogicalPath: () -> String?
    let presentSheet: (_ sheet: IdentifiedPluginSheet) -> Void
    let dismissSheet: () -> Void
}

/// Off-`@MainActor` snapshot of host-level plugin metadata fetched alongside `ReloadSnapshot`.
struct PluginHostSnapshot: Sendable {
    let compiledDescriptors: [FfiPluginDescriptor]
    let ownedPropertyDescriptors: [FfiPluginPropertyDescriptor]
    let mounts: [FfiMountBinding]
    let mountPoints: [PluginMountPoint]

    nonisolated static func fetch(from peer: LocalNotes) -> PluginHostSnapshot {
        let compiled = peer.compiledPlugins()
        let ownedProps = peer.pluginOwnedPropertyDescriptors()
        let mounts = (try? peer.pluginMounts()) ?? []
        let mountPoints = ((try? peer.workspaceMountPoints()) ?? []).map {
            PluginMountPoint(
                mountID: $0.mountId,
                logicalPath: $0.logicalPath,
                parentLogicalPath: $0.parentLogicalPath,
                title: $0.title,
                pluginID: $0.pluginId,
                available: $0.available
            )
        }
        return PluginHostSnapshot(
            compiledDescriptors: compiled,
            ownedPropertyDescriptors: ownedProps,
            mounts: mounts,
            mountPoints: mountPoints
        )
    }
}

/// Central runtime plugin host for one `WorkspaceStore` / group.
@MainActor
final class SpitiPluginHost: ObservableObject, PluginHostContext {
    @Published private(set) var compiledDescriptors: [FfiPluginDescriptor] = []
    @Published private(set) var mountPoints: [PluginMountPoint] = []
    @Published private(set) var mounts: [FfiMountBinding] = []
    @Published private(set) var virtualChildrenByPath: [String: [PluginVirtualNode]] = [:]
    /// Rare local-config invalidation counter for `PluginBlockShell` (not `@Published`).
    private(set) var blockHostRevision: Int = 0
    let blockHostInvalidatedSubject = PassthroughSubject<Void, Never>()
    /// Scoped per-path plugin note-data change stream (`logicalPath == nil` for wildcard reset).
    let noteDataChangeSubject = PassthroughSubject<PluginNoteDataChange, Never>()
    /// Scoped per-path note content change stream (`nil` for wildcard reset).
    let noteContentChangeSubject = PassthroughSubject<String?, Never>()
    /// Scoped per-path editor decoration invalidation stream (`nil` for wildcard invalidation).
    let editorDecorationsInvalidatedSubject = PassthroughSubject<String?, Never>()
    let linkPresentationInvalidator = LinkPresentationInvalidator()
    /// Non-`@Published` publisher so high-frequency accessory updates (e.g. playback progress)
    /// only re-render the isolated leaf `SidebarAccessoriesHostView`, never `WorkspaceSplitView` or editors.
    let sidebarAccessoriesSubject = CurrentValueSubject<[HostSidebarAccessory], Never>([])
    /// Non-`@Published` publisher for plugin-owned Mac window trailing toolbar items.
    let windowToolbarItemsSubject = CurrentValueSubject<[HostWindowToolbarItem], Never>([])

    enum EditorPaneCommand {
        case scrollToSourceRange(Range<Int>, pulseHighlight: Bool)
        case focusDecoration(PluginScopedID)
        case presentOverlay(PluginEditorOverlay, onDismiss: (@MainActor () -> Void)?)
        case setToolbarMode(PluginScopedID?)
        case invalidateToolbar
    }

    struct EditorPaneBinding {
        let sceneID: String
        let logicalPath: String
        let isActivePane: Bool
        let selectionProvider: () -> PluginEditorSelection?
        let toolbarModeProvider: () -> PluginScopedID?
        let handleCommand: (EditorPaneCommand) -> Bool
    }

    private let uiPlugins: [any SpitiUIPlugin]
    private let sidebarAccessoriesEnabled: Bool
    private weak var store: WorkspaceStore?
    private let sceneRegistry = SceneRegistry<ScenePluginRouter>()
    private struct SceneBinding: Equatable, Sendable {
        let id: String
        let token: UUID?
    }

    @TaskLocal private static var commandSceneBindings: [ObjectIdentifier: SceneBinding] = [:]

    private struct CommandContext: Sendable {
        let logicalPath: String?
        let selection: PluginEditorSelection?
    }

    @TaskLocal private static var commandContexts: [ObjectIdentifier: CommandContext] = [:]
    private var presentedSheetScene: SceneBinding?
    private var noteIndexCancellable: AnyCancellable?
    private var lastSyncedPeerID: ObjectIdentifier?
    private var localConfigObserver: NSObjectProtocol?
    private var activeComputedMetadataPluginIDs: Set<String> = []
    private var activeSidebarAccessoryPluginIDs: Set<String> = []
    private var sidebarAccessoriesByPlugin: [String: [HostSidebarAccessory]] = [:]
    private var mountedSidebarObserverCount: Int = 0
    var activeWindowToolbarPluginIDs: Set<String> = []
    var windowToolbarItemsByPlugin: [String: [HostWindowToolbarItem]] = [:]
    var mountedWindowToolbarObserverCount: Int = 0
    private var isShutDown: Bool = false
    var isHostShutDown: Bool { isShutDown }
    var isWindowToolbarEnabled: Bool { sidebarAccessoriesEnabled }
    var hasAttachedStore: Bool { store != nil }
    var registeredUIPlugins: [any SpitiUIPlugin] { uiPlugins }
    var editorPanes: [UUID: EditorPaneBinding] = [:]
    let editorPaneWaiter = AsyncConditionWaiter()

    private lazy var workspaceBridge: SpitiPluginWorkspaceBridge = SpitiPluginWorkspaceBridge(host: self)
    private lazy var navigationBridge: SpitiPluginSceneNavigationBridge = SpitiPluginSceneNavigationBridge(host: self)
    private lazy var noteDataBridge: SpitiPluginNoteDataBridge = SpitiPluginNoteDataBridge(host: self)
    private lazy var editorBridge: SpitiPluginEditorBridge = SpitiPluginEditorBridge(host: self)

    var workspace: any PluginWorkspaceHost { workspaceBridge }
    var navigation: any PluginNavigationHost { navigationBridge }
    var noteData: any PluginNoteDataHost { noteDataBridge }
    var editor: any PluginEditorHost { editorBridge }
    var appLifecycle: any PluginAppLifecycleHost { SpitiAppLifecycleRegistry.shared.current }

    init(
        store: WorkspaceStore? = nil,
        uiPlugins: [any SpitiUIPlugin]? = nil,
        sidebarAccessoriesEnabled: Bool = true
    ) {
        self.store = store
        self.uiPlugins = uiPlugins ?? GeneratedPluginRegistry.compiledUIPlugins()
        self.sidebarAccessoriesEnabled = sidebarAccessoriesEnabled
        self.localConfigObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name("SpitiPluginLocalConfigDidChange"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isShutDown, self.store?.notes != nil else { return }
                self.bumpBlockHostRevision()
                for plugin in self.uiPlugins {
                    plugin.onHostAttached(context: self)
                }
                self.syncComputedMetadataLifecycle(forceNotifyActive: true)
            }
        }
    }

    deinit {
        if let observer = localConfigObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Explicit `@MainActor` teardown invoked by `WorkspacePool.teardownSession(_:)` when a
    /// session is evicted, replaced, or left. Guards against late observer or `.task` callbacks.
    func shutdown() {
        guard !isShutDown else { return }
        isShutDown = true
        noteIndexCancellable?.cancel()
        noteIndexCancellable = nil
        if let observer = localConfigObserver {
            NotificationCenter.default.removeObserver(observer)
            localConfigObserver = nil
        }
        mountedSidebarObserverCount = 0
        syncSidebarAccessoryLifecycle()
        mountedWindowToolbarObserverCount = 0
        syncWindowToolbarLifecycle()
        for plugin in uiPlugins {
            guard let provider = plugin as? any PluginComputedPropertyProviding else { continue }
            let pluginID = plugin.pluginID
            if activeComputedMetadataPluginIDs.remove(pluginID) != nil {
                provider.onComputedMetadataLifecycleChanged(
                    enabled: false,
                    context: self,
                    sink: makeMetadataSink(for: pluginID)
                )
            }
        }
        computedPluginMetadataByPlugin.removeAll()
    }

    func acquireSidebarAccessoryObserver() {
        guard !isShutDown else { return }
        mountedSidebarObserverCount += 1
        syncSidebarAccessoryLifecycle()
    }

    func releaseSidebarAccessoryObserver() {
        mountedSidebarObserverCount = max(0, mountedSidebarObserverCount - 1)
        syncSidebarAccessoryLifecycle()
    }

    private func makeSidebarAccessorySink(for pluginID: String) -> PluginSidebarAccessorySink {
        PluginSidebarAccessorySink { [weak self] accessories in
            guard let self, !self.isShutDown else { return }
            let scoped = accessories.map { item in
                HostSidebarAccessory(
                    id: PluginScopedID(pluginID: pluginID, id: item.id),
                    pluginID: pluginID,
                    accessory: item
                )
            }
            if scoped.isEmpty {
                self.sidebarAccessoriesByPlugin.removeValue(forKey: pluginID)
            } else {
                self.sidebarAccessoriesByPlugin[pluginID] = scoped
            }
            self.publishMergedSidebarAccessories()
        }
    }

    private func publishMergedSidebarAccessories() {
        var merged: [HostSidebarAccessory] = []
        for plugin in uiPlugins {
            if let slice = sidebarAccessoriesByPlugin[plugin.pluginID] {
                merged.append(contentsOf: slice)
            }
        }
        sidebarAccessoriesSubject.send(merged)
    }

    private func syncSidebarAccessoryLifecycle() {
        let shouldBeActive = sidebarAccessoriesEnabled && !isShutDown && store != nil && mountedSidebarObserverCount > 0
        for plugin in uiPlugins {
            guard let provider = plugin as? any PluginSidebarAccessoryProviding else { continue }
            let pluginID = plugin.pluginID
            let wasActive = activeSidebarAccessoryPluginIDs.contains(pluginID)
            let sink = makeSidebarAccessorySink(for: pluginID)
            if shouldBeActive, !wasActive {
                activeSidebarAccessoryPluginIDs.insert(pluginID)
                provider.onSidebarAccessoryLifecycleChanged(active: true, context: self, sink: sink)
            } else if !shouldBeActive, wasActive {
                activeSidebarAccessoryPluginIDs.remove(pluginID)
                provider.onSidebarAccessoryLifecycleChanged(active: false, context: self, sink: sink)
                sidebarAccessoriesByPlugin.removeValue(forKey: pluginID)
            }
        }
        if !shouldBeActive, !sidebarAccessoriesSubject.value.isEmpty {
            sidebarAccessoriesSubject.send([])
        }
    }

    func attach(store: WorkspaceStore) {
        guard !isShutDown else { return }
        self.store = store
        self.noteIndexCancellable = store.noteIndexDidChange.sink { [weak self] in
            self?.syncComputedMetadataLifecycle(forceNotifyActive: true)
        }
        cachedEditorDecorations.removeAll()
        for plugin in uiPlugins {
            plugin.onHostAttached(context: self)
        }
        refreshFromStore()
        syncSidebarAccessoryLifecycle()
        syncWindowToolbarLifecycle()
    }

    @discardableResult
    func registerScene(sceneID: String, router: ScenePluginRouter, token: UUID = UUID()) -> UUID {
        sceneRegistry.register(sceneID: sceneID, entry: router, token: token)
    }

    func unregisterScene(sceneID: String, token: UUID? = nil) {
        sceneRegistry.unregister(sceneID: sceneID, token: token)
    }

    private func bindingCommandScene(_ sceneID: String) -> [ObjectIdentifier: SceneBinding] {
        var bindings = Self.commandSceneBindings
        bindings[ObjectIdentifier(self)] = SceneBinding(id: sceneID, token: sceneRegistry.token(for: sceneID))
        return bindings
    }

    func withActiveScene<T>(_ sceneID: String, perform body: () throws -> T) rethrows -> T {
        try Self.$commandSceneBindings.withValue(bindingCommandScene(sceneID), operation: body)
    }

    func withActiveScene<T>(_ sceneID: String, perform body: () async throws -> T) async rethrows -> T {
        try await Self.$commandSceneBindings.withValue(bindingCommandScene(sceneID), operation: body)
    }

    func withCommandContext<T>(path: String?, selection: PluginEditorSelection?, perform body: () -> T) -> T {
        Self.$commandContexts.withValue(overridingCommandContext(path: path, selection: selection), operation: body)
    }

    func withCommandContext<T>(path: String?, selection: PluginEditorSelection?, perform body: () async -> T) async -> T {
        await Self.$commandContexts.withValue(overridingCommandContext(path: path, selection: selection), operation: body)
    }

    private func overridingCommandContext(path: String?, selection: PluginEditorSelection?) -> [ObjectIdentifier: CommandContext] {
        var contexts = Self.commandContexts
        contexts[ObjectIdentifier(self)] = CommandContext(logicalPath: path, selection: selection)
        return contexts
    }

    private var commandContext: CommandContext? {
        Self.commandContexts[ObjectIdentifier(self)]
    }

    private var commandSceneBinding: SceneBinding? {
        Self.commandSceneBindings[ObjectIdentifier(self)]
    }

    private func registeredRouter(for binding: SceneBinding) -> ScenePluginRouter? {
        guard let token = binding.token, sceneRegistry.token(for: binding.id) == token else { return nil }
        return sceneRegistry.entry(for: binding.id)
    }

    var isCommandSceneAvailable: Bool {
        guard let binding = commandSceneBinding else { return true }
        return registeredRouter(for: binding) != nil
    }

    var activeSceneRouter: ScenePluginRouter? {
        if let binding = commandSceneBinding {
            return registeredRouter(for: binding)
        }
        return sceneRegistry.activeEntry
    }

    private struct CachedEditorDecorationsEntry {
        let decorationRevision: Int
        let documentRevision: Int
        let blockHostRevision: Int
        let storeID: ObjectIdentifier?
        let decorations: [PluginEditorDecoration]
    }

    private var cachedEditorDecorations: [CanonicalLogicalPath: CachedEditorDecorationsEntry] = [:]
    private var nextRevision: Int = 0
    private var noteDataRevisionsByLogicalPath: [CanonicalLogicalPath: Int] = [:]
    private var wildcardNoteDataRevision: Int = 0
    private var noteContentRevisionsByLogicalPath: [CanonicalLogicalPath: Int] = [:]
    private var wildcardNoteContentRevision: Int = 0
    private var editorDecorationRevisionsByLogicalPath: [CanonicalLogicalPath: Int] = [:]
    private var wildcardEditorDecorationRevision: Int = 0
    private(set) var pluginOwnedPropertyDescriptors: [FfiPluginPropertyDescriptor] = []
    private(set) var pluginOwnedPropertyKeys: Set<String> = []
    private var computedPluginMetadataByPlugin: [String: [String: [PathMetadataField]]] = [:]

    var persistedPluginPropertyDescriptors: [FfiPluginPropertyDescriptor] {
        pluginOwnedPropertyDescriptors.filter { !$0.liveOnly }
    }

    func persistedPluginPropertyDescriptor(forKey rawKey: String) -> FfiPluginPropertyDescriptor? {
        let canonical = WorkspaceSearchIndex.canonicalPropertyKey(rawKey)
        guard !canonical.isEmpty else { return nil }
        return pluginOwnedPropertyDescriptors.first {
            !$0.liveOnly && WorkspaceSearchIndex.canonicalPropertyKey($0.key) == canonical
        }
    }

    private func allocateRevision() -> Int {
        nextRevision &+= 1
        return nextRevision
    }

    func noteDataRevision(for logicalPath: String) -> Int {
        let canonical = CanonicalLogicalPath(logicalPath)
        return max(noteDataRevisionsByLogicalPath[canonical] ?? 0, wildcardNoteDataRevision)
    }

    func noteContentRevision(for logicalPath: String) -> Int {
        let canonical = CanonicalLogicalPath(logicalPath)
        return max(noteContentRevisionsByLogicalPath[canonical] ?? 0, wildcardNoteContentRevision)
    }

    func documentRevision(for logicalPath: String) -> Int {
        max(noteContentRevision(for: logicalPath), noteDataRevision(for: logicalPath))
    }

    func editorDecorationRevision(for logicalPath: String) -> Int {
        let canonical = CanonicalLogicalPath(logicalPath)
        return max(editorDecorationRevisionsByLogicalPath[canonical] ?? 0, wildcardEditorDecorationRevision)
    }

    func applyHostSnapshot(
        _ snapshot: PluginHostSnapshot,
        peer: LocalNotes,
        forceInvalidateDecorations: Bool = false
    ) {
        let peerID = ObjectIdentifier(peer)
        let peerChanged = (lastSyncedPeerID != peerID)
        if peerChanged {
            lastSyncedPeerID = peerID
            cachedEditorDecorations.removeAll()
            for plugin in uiPlugins {
                plugin.onHostAttached(context: self)
            }
        }
        if compiledDescriptors != snapshot.compiledDescriptors {
            compiledDescriptors = snapshot.compiledDescriptors
        }
        pluginOwnedPropertyDescriptors = snapshot.ownedPropertyDescriptors
        pluginOwnedPropertyKeys = Set(
            snapshot.ownedPropertyDescriptors.map { WorkspaceSearchIndex.canonicalPropertyKey($0.key) }
        )
        let mountsChanged = (mounts != snapshot.mounts) || (mountPoints != snapshot.mountPoints)
        if mounts != snapshot.mounts {
            mounts = snapshot.mounts
        }
        if mountPoints != snapshot.mountPoints {
            mountPoints = snapshot.mountPoints
        }
        dismissInvalidEditorToolbarModes(clearAll: peerChanged)
        if mountsChanged || peerChanged {
            store?.bumpSidebarRevisionForPluginUpdate()
        }
        // Eagerly warm plugin mention caches so the first `@` keystroke has entities ready.
        if !mountPoints.isEmpty {
            for plugin in uiPlugins {
                if let provider = plugin as? any PluginMentionProviding {
                    _ = provider.mentionEntities(query: "", context: self)
                }
            }
        }
        if peerChanged || forceInvalidateDecorations {
            emitWildcardNoteDataChange()
        }
        syncComputedMetadataLifecycle(forceNotifyActive: false)
    }

    func refreshFromStore() {
        guard let peer = store?.notes else {
            cachedEditorDecorations.removeAll()
            lastSyncedPeerID = nil
            if !compiledDescriptors.isEmpty { compiledDescriptors = [] }
            if !mountPoints.isEmpty { mountPoints = [] }
            if !mounts.isEmpty { mounts = [] }
            pluginOwnedPropertyDescriptors = []
            pluginOwnedPropertyKeys = []
            for pluginID in computedPluginMetadataByPlugin.keys {
                store?.replacePluginMetadata(pluginID: pluginID, byStoragePath: [:])
            }
            computedPluginMetadataByPlugin.removeAll()
            emitWildcardNoteDataChange()
            dismissInvalidEditorToolbarModes(clearAll: true)
            syncComputedMetadataLifecycle(forceNotifyActive: false)
            return
        }
        applyHostSnapshot(
            PluginHostSnapshot.fetch(from: peer),
            peer: peer,
            forceInvalidateDecorations: true
        )
    }

    private func refreshHostSnapshotOffMainActor(for peer: LocalNotes) async {
        guard !isShutDown, store?.notes === peer else { return }
        guard let snapshot = try? await PluginProviderFFI.call({
            PluginHostSnapshot.fetch(from: peer)
        }) else {
            return
        }
        guard !isShutDown, store?.notes === peer else { return }
        applyHostSnapshot(snapshot, peer: peer)
    }

    var computedPropertyDescriptors: [PluginComputedPropertyDescriptor] {
        uiPlugins
            .compactMap { $0 as? any PluginComputedPropertyProviding }
            .flatMap(\.computedPropertyDescriptors)
    }

    func computedPropertyDescriptor(forKey rawKey: String) -> PluginComputedPropertyDescriptor? {
        let canonical = WorkspaceSearchIndex.canonicalPropertyKey(rawKey)
        guard !canonical.isEmpty else { return nil }
        return computedPropertyDescriptors.first {
            WorkspaceSearchIndex.canonicalPropertyKey($0.key) == canonical
        }
    }

    func makeMetadataSink(for pluginID: String) -> PluginMetadataSink {
        PluginMetadataSink { [weak self] byLogicalPath in
            guard let self, let store = self.store else { return }
            var byStoragePath: [String: [PathMetadataField]] = [:]
            byStoragePath.reserveCapacity(byLogicalPath.count)
            for (logicalPath, fields) in byLogicalPath {
                guard let storagePath = store.pathCatalog.resolveStoragePath(forLogical: logicalPath) else {
                    continue
                }
                let mapped = fields.compactMap { field -> PathMetadataField? in
                    let trimmedKey = field.key.trimmingCharacters(in: .whitespacesAndNewlines)
                    let trimmedValue = field.value.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedKey.isEmpty, !trimmedValue.isEmpty else { return nil }
                    return PathMetadataField(
                        key: trimmedKey,
                        label: field.label.isEmpty ? trimmedKey : field.label,
                        value: .text(trimmedValue),
                        isReadOnly: true,
                        source: .plugin(pluginID)
                    )
                }
                if !mapped.isEmpty {
                    byStoragePath[storagePath] = mapped
                }
            }
            self.computedPluginMetadataByPlugin[pluginID] = byStoragePath
            store.replacePluginMetadata(pluginID: pluginID, byStoragePath: byStoragePath)
        }
    }

    private func syncComputedMetadataLifecycle(forceNotifyActive: Bool) {
        for plugin in uiPlugins {
            guard let provider = plugin as? any PluginComputedPropertyProviding else { continue }
            let pluginID = plugin.pluginID
            let isEnabled = store?.notes != nil
            let wasActive = activeComputedMetadataPluginIDs.contains(pluginID)
            let sink = makeMetadataSink(for: pluginID)
            if isEnabled {
                activeComputedMetadataPluginIDs.insert(pluginID)
                if !wasActive || forceNotifyActive {
                    provider.onComputedMetadataLifecycleChanged(enabled: true, context: self, sink: sink)
                }
            } else if wasActive {
                activeComputedMetadataPluginIDs.remove(pluginID)
                provider.onComputedMetadataLifecycleChanged(enabled: false, context: self, sink: sink)
                computedPluginMetadataByPlugin.removeValue(forKey: pluginID)
                store?.replacePluginMetadata(pluginID: pluginID, byStoragePath: [:])
            }
        }
    }

    var registeredFenceLanguages: Set<String> {
        var langs = Set<String>()
        for plugin in uiPlugins {
            guard let provider = plugin as? any PluginBlockProviding else { continue }
            for lang in provider.registeredFenceLanguages {
                langs.insert(lang.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            }
        }
        return langs
    }

    func setPluginLocalConfig(pluginID: String, configJSON: String) throws {
        guard let peer = store?.notes else { return }
        try peer.setPluginLocalConfig(pluginId: pluginID, configJson: configJSON)
        let previouslyLoadedPaths = Array(virtualChildrenByPath.keys)
        virtualChildrenByPath.removeAll()
        store?.bumpSidebarRevisionForPluginUpdate()
        for path in previouslyLoadedPaths {
            loadVirtualChildrenIfNeeded(for: path)
        }
        bumpBlockHostRevision()
    }

    func appSettingsEntries() -> [PluginAppSettingsEntry] {
        uiPlugins.compactMap { $0.appSettingsEntry(context: self) }
    }

    func upsertMount(_ binding: FfiMountBinding) throws {
        guard let peer = store?.notes else { return }
        try peer.upsertPluginMount(mount: binding)
        refreshFromStore()
    }

    func removeMount(id: String) throws {
        guard let peer = store?.notes else { return }
        let removedPrefixes = mountPoints
            .filter { $0.mountID == id }
            .map { $0.logicalPath.lowercased() }
        try peer.removePluginMount(mountId: id)
        if !removedPrefixes.isEmpty {
            virtualChildrenByPath = virtualChildrenByPath.filter { key, _ in
                let lower = key.lowercased()
                return !removedPrefixes.contains { prefix in
                    lower == prefix || lower.hasPrefix(prefix + "/")
                }
            }
        }
        refreshFromStore()
    }

    /// Returns the synced mount point whose exact logical path matches `logicalPath`
    /// (case-insensitive), regardless of whether the plugin is compiled on this device.
    func mountPoint(at logicalPath: String) -> PluginMountPoint? {
        guard !mountPoints.isEmpty, logicalPath.hasPrefix("/") else { return nil }
        let normalized = LayeredSettingsResolver.normalizePath(logicalPath).lowercased()
        return mountPoints.first {
            LayeredSettingsResolver.normalizePath($0.logicalPath).lowercased() == normalized
        }
    }

    func resolvePath(_ logicalPath: String) -> FfiResolvedPath? {
        guard let peer = store?.notes else { return nil }
        return try? peer.resolvePath(logicalPath: logicalPath)
    }

    /// Pure O(mounts) in-memory check (zero FFI / mutex / Catalog::load on @MainActor).
    func isKnownVirtualOrUnavailablePath(_ path: String) -> Bool {
        guard !mountPoints.isEmpty, path.hasPrefix("/") else { return false }
        let normalizedPath = path.lowercased()
        return mountPoints.contains { mount in
            let mountLower = mount.logicalPath.lowercased()
            return normalizedPath == mountLower || normalizedPath.hasPrefix(mountLower + "/")
        }
    }

    func hasVirtualPath(_ logicalPath: String) -> Bool {
        isKnownVirtualOrUnavailablePath(logicalPath)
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
        for plugin in uiPlugins {
            guard let provider = plugin as? any PluginResourceProviding else { continue }
            if let view = provider.makeResourceView(
                for: resourceKind,
                logicalPath: logicalPath,
                context: self
            ) {
                return view
            }
        }
        return nil
    }

    func makePaneView(paneID: UUID, descriptor: PluginPaneDescriptor, isActive: Bool) -> AnyView? {
        guard let plugin = uiPlugins.first(where: { $0.pluginID == descriptor.pluginID }),
              let provider = plugin as? any PluginPaneProviding else {
            return nil
        }
        return provider.makePaneView(paneID: paneID, descriptor: descriptor, isActive: isActive, context: self)
    }

    func panePresentation(paneID: UUID, descriptor: PluginPaneDescriptor) -> PluginPanePresentation {
        guard let plugin = uiPlugins.first(where: { $0.pluginID == descriptor.pluginID }),
              let provider = plugin as? any PluginPaneProviding else {
            return PluginPanePresentation(subtitle: nil, icon: .systemSymbol(descriptor.systemImage))
        }
        return provider.panePresentation(paneID: paneID, descriptor: descriptor, context: self)
    }

    func duplicateDescriptorForSplit(sourcePaneID: UUID, descriptor: PluginPaneDescriptor) -> PluginPaneDescriptor? {
        guard let plugin = uiPlugins.first(where: { $0.pluginID == descriptor.pluginID }),
              let provider = plugin as? any PluginPaneProviding else {
            return nil
        }
        return provider.duplicateDescriptorForSplit(sourcePaneID: sourcePaneID, descriptor: descriptor, context: self)
    }

    func notifyPanesClosed(_ paneIDs: [UUID]) {
        guard !paneIDs.isEmpty else { return }
        for plugin in uiPlugins {
            (plugin as? any PluginPaneProviding)?.onPanesClosed(paneIDs)
        }
    }

    func resolvePluginURL(_ url: URL) -> PluginURLResolution {
        for plugin in uiPlugins {
            guard let handler = plugin as? any PluginURLHandling else { continue }
            let resolution = handler.resolveURL(url)
            if resolution != .unhandled { return resolution }
        }
        return .unhandled
    }

    func linkPresentation(for url: URL) -> PluginLinkPresentation? {
        for plugin in uiPlugins {
            guard let provider = plugin as? any PluginLinkPresentationProviding else { continue }
            if let presentation = provider.linkPresentation(for: url, context: self) {
                return presentation
            }
        }
        return nil
    }

    func invalidateLinkPresentations() {
        linkPresentationInvalidator.invalidate()
    }

    func acceptsBlockFocus(language: String, source: String, allowsEditing: Bool) -> Bool {
        let lower = language.lowercased()
        for plugin in uiPlugins {
            guard let provider = plugin as? any PluginBlockProviding else { continue }
            let matches = provider.registeredFenceLanguages.contains {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lower
            }
            guard matches else { continue }
            if provider.acceptsBlockFocus(language: lower, source: source, allowsEditing: allowsEditing) {
                return true
            }
        }
        return false
    }

    func makeBlockView(
        input: PluginBlockInput,
        actions: PluginBlockActions
    ) -> AnyView? {
        let lower = input.language.lowercased()
        let normalizedInput = PluginBlockInput(
            language: lower,
            source: input.source,
            noteLogicalPath: input.noteLogicalPath,
            isSelected: input.isSelected,
            isFocused: input.isFocused,
            allowsEditing: input.allowsEditing,
            focusRequest: input.focusRequest
        )
        for plugin in uiPlugins {
            guard let provider = plugin as? any PluginBlockProviding else { continue }
            let matches = provider.registeredFenceLanguages.contains {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lower
            }
            guard matches else { continue }
            if let view = provider.makeBlockView(
                input: normalizedInput,
                actions: actions,
                context: self
            ) {
                return view
            }
        }
        return nil
    }

    func inspectorTabs(for logicalPath: String) -> [PluginInspectorTab] {
        uiPlugins.compactMap { plugin in
            (plugin as? any PluginInspectorTabProviding)?.inspectorTab(for: logicalPath, context: self)
        }
    }

    func pathOverflowActions(for resourceKind: String, logicalPath: String) -> [PluginPathOverflowAction] {
        uiPlugins.flatMap { plugin in
            (plugin as? any PluginPathOverflowActionProviding)?.pathOverflowActions(
                for: resourceKind,
                logicalPath: logicalPath,
                context: self
            ) ?? []
        }
    }

    func pathSettingsSections(for resourceKind: String, logicalPath: String) -> [PluginPathSettingsSection] {
        uiPlugins.flatMap { plugin in
            (plugin as? any PluginPathSettingsSectionProviding)?.pathSettingsSections(
                for: resourceKind,
                logicalPath: logicalPath,
                context: self
            ) ?? []
        }
    }

    func mentionEntities(query: String) -> [MentionEntity] {
        uiPlugins.flatMap { plugin in
            (plugin as? any PluginMentionProviding)?.mentionEntities(query: query, context: self) ?? []
        }
    }

    func validatedLauncherCommands() throws -> [PluginLauncherRegistration] {
        try Self.validatedLauncherCommands(for: uiPlugins, context: self)
    }

    static func validatedLauncherCommands(
        for plugins: [any SpitiUIPlugin],
        context: any PluginHostContext
    ) throws -> [PluginLauncherRegistration] {
        try PluginLauncherRegistration.collect(from: plugins, context: context) { throw $0 }
    }

    func launcherCommands() -> [PluginLauncherRegistration] {
        PluginLauncherRegistration.collect(from: uiPlugins, context: self) { error in
            NSLog("Invalid plugin launcher registration: %@", error.localizedDescription)
        }
    }

    private func resolveLauncherProvider(canonicalCommandID: String) -> PluginLauncherRegistration? {
        launcherCommands().first { $0.canonicalCommandID == canonicalCommandID }
    }

    func pluginExecutableCommandDescriptors() -> [ExecutableCommandDescriptor] {
        launcherCommands().map { hostCmd in
            ExecutableCommandDescriptor(
                id: hostCmd.canonicalCommandID,
                title: hostCmd.displayTitle,
                subtitle: hostCmd.command.subtitle,
                systemImage: hostCmd.command.systemImage,
                parameterSummary: hostCmd.command.parameterSummary,
                parameters: hostCmd.command.parameters,
                outputFields: hostCmd.command.outputFields,
                scope: hostCmd.command.acceptsPathInput ? "path" : "window",
                executionMode: "ui",
                source: "mac_app",
                supportsPipelineExecution: hostCmd.command.supportsPipelineExecution,
                requiresInteractiveUI: hostCmd.command.requiresInteractiveUI,
                requiresMountedEditor: hostCmd.command.requiresMountedEditor,
                headlessActionID: hostCmd.command.headlessAction?.canonicalID
            )
        }
    }

    func completeLauncherArgument(
        canonicalCommandID: String,
        parameterID: String,
        query: String,
        dependencyValues: [String: CommandValue]
    ) async -> [PluginCommandCompletion] {
        guard let resolved = resolveLauncherProvider(canonicalCommandID: canonicalCommandID) else {
            return []
        }
        return await resolved.provider.completeLauncherArgument(
            commandID: resolved.command.id,
            parameterID: parameterID,
            query: query,
            dependencyValues: dependencyValues,
            context: self
        )
    }

    func dynamicParameters(
        for canonicalCommandID: String,
        selectorParameterID: String,
        selectorValue: CommandValue
    ) async -> DynamicParameterGroup {
        guard let resolved = resolveLauncherProvider(canonicalCommandID: canonicalCommandID) else {
            return DynamicParameterGroup(parentParameterID: selectorParameterID, parameters: [])
        }
        return await resolved.provider.dynamicParameters(
            for: resolved.command.id,
            selectorParameterID: selectorParameterID,
            selectorValue: selectorValue,
            context: self
        )
    }

    func displayTitle(
        for canonicalCommandID: String,
        parameterID: String,
        value: CommandValue
    ) -> String? {
        guard let resolved = resolveLauncherProvider(canonicalCommandID: canonicalCommandID) else {
            return nil
        }
        return resolved.provider.displayTitle(
            for: resolved.command.id,
            parameterID: parameterID,
            value: value,
            context: self
        )
    }

    func pluginGroupSettingsJSON(for pluginID: String) -> String? {
        try? store?.notes.pluginGroupSettingsJson(pluginId: pluginID)
    }

    func setPluginGroupSettingsJSON(_ settingsJSON: String, for pluginID: String) throws {
        guard let notes = store?.notes else { return }
        try notes.setPluginGroupSettingsJson(pluginId: pluginID, settingsJson: settingsJSON)
        refreshFromStore()
    }

    func makeMountEditorView(
        for pluginID: String,
        binding: PluginMountBinding?,
        suggestedMountPath: String?,
        onSave: @escaping @MainActor (PluginMountBinding) throws -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) -> AnyView? {
        guard let plugin = uiPlugins.first(where: { $0.pluginID == pluginID }),
              let provider = plugin as? any PluginMountEditorProviding else {
            return nil
        }
        return provider.makeMountEditorView(
            binding: binding,
            suggestedMountPath: suggestedMountPath,
            context: self,
            onSave: onSave,
            onCancel: onCancel
        )
    }

    func displayName(for pluginID: String) -> String {
        if let plugin = uiPlugins.first(where: { $0.pluginID == pluginID }) {
            return plugin.displayName
        }
        if let descriptor = compiledDescriptors.first(where: { $0.id == pluginID }) {
            return descriptor.displayName
        }
        return pluginID.capitalized
    }

    // MARK: - PluginHostContext

    var activeGroupID: String? { store?.groupID?.uuidString }

    var selectedLogicalPath: String? {
        if let commandContext { return commandContext.logicalPath }
        return activeSceneRouter?.selectedLogicalPath()
    }

    func mountPoints(for pluginID: String) -> [PluginMountPoint] {
        mountPoints.filter { $0.pluginID == pluginID }
    }

    func mountBindings(for pluginID: String) -> [PluginMountBinding] {
        mounts
            .filter { $0.pluginId == pluginID }
            .map(Self.mapBinding)
    }

    func upsertMount(_ binding: PluginMountBinding) throws {
        try upsertMount(Self.ffiBinding(binding))
    }

    func canonicalMountPath(_ path: String, relativeTo: String?) throws -> String {
        try canonicalPluginMountPath(path: path, relativeTo: relativeTo)
    }

    func saveMountOptions(
        expectedGroupID: String, pluginID: String, original: PluginMountBinding?, path: String?, editsJSON: String
    ) async throws -> PluginMountBinding {
        guard activeGroupID == expectedGroupID else {
            throw FfiPluginError.Conflict(detail: "The active group changed. Reopen the mount editor.")
        }
        guard let peer = store?.notes else {
            throw FfiPluginError.NotFound(detail: "Open the group before editing a mount.")
        }
        let ffiOriginal = original.map(Self.ffiBinding)
        do {
            let saved = try await PluginProviderFFI.call {
                try peer.savePluginMountOptions(
                    expectedGroupId: expectedGroupID, pluginId: pluginID, original: ffiOriginal,
                    path: path, editsJson: editsJSON
                )
            }
            await refreshHostSnapshotOffMainActor(for: peer)
            return Self.mapBinding(saved)
        } catch {
            await refreshHostSnapshotOffMainActor(for: peer)
            throw error
        }
    }

    private static func ffiBinding(_ binding: PluginMountBinding) -> FfiMountBinding {
        FfiMountBinding(
            id: binding.id,
            mountPath: binding.mountPath,
            pattern: binding.pattern,
            pluginId: binding.pluginID,
            optionsJson: binding.optionsJSON,
            sourceToken: binding.sourceToken
        )
    }

    func presentSheet(_ view: AnyView, onDismiss: (@MainActor () -> Void)?) {
        let binding = commandSceneBinding ?? sceneRegistry.activeSceneID.map { id in
            SceneBinding(id: id, token: sceneRegistry.token(for: id))
        }
        guard let binding, let router = registeredRouter(for: binding) else {
            onDismiss?()
            return
        }
        presentedSheetScene = binding
        router.presentSheet(IdentifiedPluginSheet(view: view, onDismiss: onDismiss))
    }

    func dismissSheet() {
        if let binding = commandSceneBinding ?? presentedSheetScene {
            if binding == presentedSheetScene { presentedSheetScene = nil }
            registeredRouter(for: binding)?.dismissSheet()
            return
        }
        for router in sceneRegistry.allEntries {
            router.dismissSheet()
        }
    }

    func propertyValue(_ observation: PropertyObservation) -> String? {
        if observation.provider == .history, observation.propertyType == .entityMember {
            guard case .entityMember(_, let label) = PropertySchema.parseValue(observation.raw, as: .entityMember) else { return nil }
            return label
        }
        return observation.raw
    }

    func listVirtualChildren(
        at logicalPath: String,
        cursor: String?,
        limit: UInt32
    ) async throws -> PluginVirtualPage {
        guard let peer = store?.notes else {
            return PluginVirtualPage(nodes: [], nextCursor: nil)
        }
        let page = try await PluginProviderFFI.call {
            try peer.listVirtualChildren(logicalPath: logicalPath, cursor: cursor, limit: limit)
        }
        return PluginVirtualPage(
            nodes: page.nodes.map(Self.mapNode),
            nextCursor: page.nextCursor
        )
    }

    func readVirtualResource(at logicalPath: String) async throws -> PluginArtifactPayload {
        guard let peer = store?.notes else {
            throw FfiPluginError.NotFound(detail: logicalPath)
        }
        let payload = try await PluginProviderFFI.call {
            try peer.readVirtualResource(logicalPath: logicalPath)
        }
        return Self.mapPayload(payload)
    }

    func invokeVirtualAction(
        at logicalPath: String,
        actionID: String,
        payloadJSON: String
    ) async throws -> PluginActionResult {
        guard let peer = store?.notes else {
            throw FfiPluginError.NotFound(detail: logicalPath)
        }
        let result = try await PluginProviderFFI.call {
            try peer.invokeVirtualAction(
                logicalPath: logicalPath,
                actionId: actionID,
                payloadJson: payloadJSON
            )
        }
        return Self.mapActionResult(result)
    }

    static func mapActionResult(_ result: FfiProviderActionResult) -> PluginActionResult {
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
        let delta = try await PluginProviderFFI.call(qos: .utility) {
            try peer.pollVirtualDelta(
                logicalPath: logicalPath,
                sinceCursor: sinceCursor,
                timeoutMs: timeoutMs
            )
        }
        return delta.map {
            PluginProviderDelta(cursor: $0.cursor, payload: $0.payload.map(Self.mapPayload))
        }
    }

    func updatePluginPane(paneID: UUID, title: String?, payloadJSON: String?) {
        let router = sceneRegistry.allEntries.first(where: { $0.ownsPane(paneID) }) ?? sceneRegistry.activeEntry
        router?.updatePluginPane(paneID, title, payloadJSON)
    }

    var groupMembers: [PluginGroupMember] {
        (store?.roster?.members ?? []).map {
            PluginGroupMember(
                id: $0.id.uuidString.lowercased(),
                name: $0.name,
                detail: $0.detail,
                active: $0.active,
                hidden: $0.hidden
            )
        }
    }

    func upsertGroupMember(
        stableKey: String,
        name: String,
        detail: String?
    ) throws -> PluginGroupMember {
        guard let store else {
            throw WorkspaceError.Save
        }
        let person = try store.notes.upsertVirtualMember(
            stableKey: stableKey,
            name: name,
            detail: detail
        )
        try? store.reload()
        store.notes.nudgeSync()
        objectWillChange.send()
        return PluginGroupMember(
            id: person.id.lowercased(),
            name: person.name,
            detail: person.detail,
            active: person.active,
            hidden: person.hidden
        )
    }

    func removeGroupMember(id: String) throws {
        guard let store else {
            throw WorkspaceError.Save
        }
        try store.notes.removeMember(personId: id)
        try? store.reload()
        store.notes.nudgeSync()
        objectWillChange.send()
    }

    func editorDecorations(for logicalPath: String) -> [PluginEditorDecoration] {
        let canonical = CanonicalLogicalPath(logicalPath)
        let startDecoRev = editorDecorationRevision(for: canonical.rawValue)
        let startDocRev = documentRevision(for: canonical.rawValue)
        let startBlockRev = blockHostRevision
        let startStoreID = store.map(ObjectIdentifier.init)
        if let cached = cachedEditorDecorations[canonical],
           cached.decorationRevision == startDecoRev,
           cached.documentRevision == startDocRev,
           cached.blockHostRevision == startBlockRev,
           cached.storeID == startStoreID {
            return cached.decorations
        }
        var result: [PluginEditorDecoration] = []
        for plugin in uiPlugins {
            guard let provider = plugin as? any PluginEditorDecorationProviding else { continue }
            result.append(contentsOf: provider.editorDecorations(for: logicalPath, context: self))
        }
        if editorDecorationRevision(for: canonical.rawValue) == startDecoRev,
           documentRevision(for: canonical.rawValue) == startDocRev,
           blockHostRevision == startBlockRev,
           store.map(ObjectIdentifier.init) == startStoreID {
            cachedEditorDecorations[canonical] = CachedEditorDecorationsEntry(
                decorationRevision: startDecoRev,
                documentRevision: startDocRev,
                blockHostRevision: startBlockRev,
                storeID: startStoreID,
                decorations: result
            )
        }
        return result
    }

    func handleEditorDecorationTap(pluginID: String, decorationID: String, logicalPath: String) {
        guard let plugin = uiPlugins.first(where: { $0.pluginID == pluginID }),
              let provider = plugin as? any PluginEditorDecorationProviding else { return }
        provider.onEditorDecorationTapped(decorationID: decorationID, logicalPath: logicalPath, context: self)
    }

    func editorSelectionActions(for selection: PluginEditorSelection) -> [PluginEditorSelectionAction] {
        var result: [PluginEditorSelectionAction] = []
        for plugin in uiPlugins {
            guard let provider = plugin as? any PluginEditorSelectionActionProviding else { continue }
            result.append(contentsOf: provider.editorSelectionActions(selection: selection, context: self))
        }
        return result
    }

    func editorAnnotationCard(
        for key: PluginScopedID,
        logicalPath: String,
        isFocused: Bool,
        onDismiss: @escaping @MainActor () -> Void
    ) -> AnyView? {
        guard let plugin = uiPlugins.first(where: { $0.pluginID == key.pluginID }),
              let provider = plugin as? any PluginEditorDecorationProviding else { return nil }
        return provider.editorAnnotationCard(
            for: key.id,
            logicalPath: logicalPath,
            isFocused: isFocused,
            context: self,
            onDismiss: onDismiss
        )
    }

    func editorOverlayView(
        for overlay: PluginEditorOverlay,
        onDismiss: @escaping @MainActor () -> Void
    ) -> AnyView? {
        guard let plugin = uiPlugins.first(where: { $0.pluginID == overlay.pluginID }),
              let provider = plugin as? any PluginEditorOverlayProviding else { return nil }
        return provider.editorOverlayView(
            for: overlay,
            context: self,
            onDismiss: onDismiss
        )
    }

    var currentEditorSelection: PluginEditorSelection? {
        if let commandContext { return commandContext.selection }
        return liveEditorSelection
    }

    var liveEditorSelection: PluginEditorSelection? {
        if let activePath = activeSceneRouter?.selectedLogicalPath(),
           let binding = editorPanes.values.first(where: { $0.isActivePane && $0.logicalPath == activePath }) {
            return binding.selectionProvider()
        }
        if let active = editorPanes.values.first(where: { $0.isActivePane }) {
            return active.selectionProvider()
        }
        return nil
    }

    func editorToolbarMode(for logicalPath: String) -> PluginScopedID? {
        if let active = editorPanes.values.first(where: { $0.isActivePane && $0.logicalPath == logicalPath }) {
            return active.toolbarModeProvider()
        }
        if let fallback = editorPanes.values.first(where: { $0.logicalPath == logicalPath }) {
            return fallback.toolbarModeProvider()
        }
        return nil
    }

    func editorToolbarDescriptor(
        for mode: PluginScopedID,
        logicalPath: String,
        hasSelection: Bool
    ) -> PluginEditorToolbarDescriptor? {
        guard let plugin = uiPlugins.first(where: { $0.pluginID == mode.pluginID }),
              let provider = plugin as? any PluginEditorToolbarProviding else { return nil }
        return provider.editorToolbar(
            for: mode.id,
            logicalPath: logicalPath,
            hasSelection: hasSelection,
            context: self
        )
    }

    func notifyEditorSelectionSettled(
        _ selection: PluginEditorSelection,
        mode: PluginScopedID
    ) {
        guard let plugin = uiPlugins.first(where: { $0.pluginID == mode.pluginID }),
              let provider = plugin as? any PluginEditorToolbarProviding else { return }
        provider.onEditorSelectionSettled(selection, modeID: mode.id, context: self)
    }

    func notifyEditorToolbarModeDismissed(
        _ mode: PluginScopedID,
        logicalPath: String
    ) {
        guard let plugin = uiPlugins.first(where: { $0.pluginID == mode.pluginID }),
              let provider = plugin as? any PluginEditorToolbarProviding else { return }
        provider.onEditorToolbarModeDismissed(
            modeID: mode.id,
            logicalPath: logicalPath,
            context: self
        )
    }

    func invalidateActiveEditorToolbars() {
        for binding in editorPanes.values where binding.toolbarModeProvider() != nil {
            _ = binding.handleCommand(.invalidateToolbar)
        }
    }

    func invalidateEditorToolbar(for canonicalPath: CanonicalLogicalPath) {
        for binding in editorPanes.values
        where binding.toolbarModeProvider() != nil
            && CanonicalLogicalPath(binding.logicalPath) == canonicalPath {
            _ = binding.handleCommand(.invalidateToolbar)
        }
    }

    private func dismissInvalidEditorToolbarModes(clearAll: Bool) {
        guard clearAll else { return }
        for binding in editorPanes.values {
            guard binding.toolbarModeProvider() != nil else { continue }
            _ = binding.handleCommand(.setToolbarMode(nil))
        }
    }

    func registerEditorPane(id: UUID, binding: EditorPaneBinding) {
        editorPanes[id] = binding
        editorPaneWaiter.notify()
    }

    func unregisterEditorPane(id: UUID) {
        editorPanes.removeValue(forKey: id)
        editorPaneWaiter.notify()
    }

    func waitForMountedEditor(
        logicalPath: String?,
        sceneID: String?,
        timeout: Duration = .milliseconds(1500)
    ) async -> Bool {
        await editorPaneWaiter.waitUntil(timeout: timeout) { [weak self] in
            guard let self else { return false }
            let targetScene = sceneID ?? self.commandSceneBinding?.id
            return self.editorPanes.values.contains { pane in
                if let targetScene, pane.sceneID != targetScene { return false }
                if let logicalPath, !logicalPath.isEmpty { return pane.logicalPath == logicalPath }
                return pane.isActivePane && !pane.logicalPath.isEmpty
            }
        }
    }

    @discardableResult
    func dispatchEditorCommand(_ command: EditorPaneCommand, forLogicalPath logicalPath: String) -> Bool {
        let sceneFilter = commandSceneBinding?.id
        let candidates = sceneFilter.map { id in editorPanes.values.filter { $0.sceneID == id } } ?? Array(editorPanes.values)
        if let active = candidates.first(where: { $0.isActivePane && $0.logicalPath == logicalPath }) {
            return active.handleCommand(command)
        }
        if let fallback = candidates.first(where: { $0.logicalPath == logicalPath }) {
            return fallback.handleCommand(command)
        }
        return false
    }

    func bumpBlockHostRevision() {
        blockHostRevision &+= 1
        blockHostInvalidatedSubject.send()
        invalidateEditorDecorations(for: nil)
    }

    func invalidateEditorDecorations(for logicalPath: String?) {
        if let logicalPath {
            let canonical = CanonicalLogicalPath(logicalPath)
            cachedEditorDecorations.removeValue(forKey: canonical)
            editorDecorationRevisionsByLogicalPath[canonical] = allocateRevision()
            editorDecorationsInvalidatedSubject.send(canonical.rawValue)
            invalidateEditorToolbar(for: canonical)
        } else {
            cachedEditorDecorations.removeAll()
            editorDecorationRevisionsByLogicalPath.removeAll()
            wildcardEditorDecorationRevision = allocateRevision()
            editorDecorationsInvalidatedSubject.send(nil)
            invalidateActiveEditorToolbars()
        }
    }

    func notifyScopedNoteDataMutation(logicalPath: String, pluginID: String?) {
        let canonical = CanonicalLogicalPath(logicalPath)
        cachedEditorDecorations.removeValue(forKey: canonical)
        let dataRev = allocateRevision()
        noteDataRevisionsByLogicalPath[canonical] = dataRev
        editorDecorationRevisionsByLogicalPath[canonical] = allocateRevision()
        noteDataChangeSubject.send(PluginNoteDataChange(
            logicalPath: canonical.rawValue,
            pluginID: pluginID,
            revision: dataRev
        ))
        editorDecorationsInvalidatedSubject.send(canonical.rawValue)
        invalidateEditorToolbar(for: canonical)
    }

    func emitWildcardNoteDataChange(pluginID: String? = nil) {
        cachedEditorDecorations.removeAll()
        let dataRev = allocateRevision()
        noteDataRevisionsByLogicalPath.removeAll()
        wildcardNoteDataRevision = dataRev
        editorDecorationRevisionsByLogicalPath.removeAll()
        wildcardEditorDecorationRevision = allocateRevision()
        noteDataChangeSubject.send(PluginNoteDataChange(
            logicalPath: nil,
            pluginID: pluginID,
            revision: dataRev
        ))
        editorDecorationsInvalidatedSubject.send(nil)
        invalidateActiveEditorToolbars()
    }

    func recordNoteContentChanges(logicalPaths: [String], invalidateDecorations: Bool = false) {
        var seen = Set<CanonicalLogicalPath>()
        for logicalPath in logicalPaths {
            let canonical = CanonicalLogicalPath(logicalPath)
            guard seen.insert(canonical).inserted else { continue }
            cachedEditorDecorations.removeValue(forKey: canonical)
            noteContentRevisionsByLogicalPath[canonical] = allocateRevision()
            noteContentChangeSubject.send(canonical.rawValue)
            if invalidateDecorations {
                editorDecorationRevisionsByLogicalPath[canonical] = allocateRevision()
                editorDecorationsInvalidatedSubject.send(canonical.rawValue)
                invalidateEditorToolbar(for: canonical)
            }
        }
    }

    func recordWildcardNoteContentChange(invalidateDecorations: Bool = false) {
        cachedEditorDecorations.removeAll()
        noteContentRevisionsByLogicalPath.removeAll()
        wildcardNoteContentRevision = allocateRevision()
        noteContentChangeSubject.send(nil)
        if invalidateDecorations {
            editorDecorationRevisionsByLogicalPath.removeAll()
            wildcardEditorDecorationRevision = allocateRevision()
            editorDecorationsInvalidatedSubject.send(nil)
            invalidateActiveEditorToolbars()
        }
    }

    var hostStore: WorkspaceStore? { store }

    private static func mapBinding(_ b: FfiMountBinding) -> PluginMountBinding {
        PluginMountBinding(
            id: b.id,
            pluginID: b.pluginId,
            mountPath: b.mountPath,
            pattern: b.pattern,
            optionsJSON: b.optionsJson,
            sourceToken: b.sourceToken
        )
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
