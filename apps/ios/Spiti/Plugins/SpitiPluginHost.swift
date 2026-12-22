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
    let openPath: (_ logicalPath: String, _ disposition: PluginOpenDisposition?) -> Void
    let openURL: (_ url: URL) -> Void
    let openPluginTarget: (_ target: PluginNavigationTarget, _ disposition: PluginOpenDisposition?, _ revealIfOpen: Bool) -> Void
    let updatePluginPane: (_ paneID: UUID, _ title: String?, _ payloadJSON: String?) -> Void
    let ownsPane: (_ paneID: UUID) -> Bool
    let selectedLogicalPath: () -> String?
    let presentSheet: (_ sheet: IdentifiedPluginSheet) -> Void
    let dismissSheet: () -> Void
}

/// Central runtime plugin host for one `WorkspaceStore` / group.
@MainActor
final class SpitiPluginHost: ObservableObject, PluginHostContext {
    @Published private(set) var compiledDescriptors: [FfiPluginDescriptor] = []
    @Published private(set) var mountPoints: [PluginMountPoint] = []
    @Published private(set) var mounts: [FfiMountBinding] = []
    @Published private(set) var virtualChildrenByPath: [String: [PluginVirtualNode]] = [:]
    @Published private(set) var noteDataRevision: Int = 0
    @Published private(set) var editorDecorationsRevision: Int = 0
    let linkPresentationInvalidator = LinkPresentationInvalidator()
    /// Non-`@Published` publisher so high-frequency accessory updates (e.g. playback progress)
    /// only re-render the isolated leaf `SidebarAccessoriesHostView`, never `WorkspaceSplitView` or editors.
    let sidebarAccessoriesSubject = CurrentValueSubject<[HostSidebarAccessory], Never>([])

    enum EditorPaneCommand {
        case scrollToSourceRange(Range<Int>, pulseHighlight: Bool)
        case focusDecoration(PluginScopedID)
        case presentOverlay(PluginEditorOverlay)
        case setToolbarMode(PluginScopedID?)
        case invalidateToolbar
    }

    struct EditorPaneBinding {
        let logicalPath: String
        let isActivePane: Bool
        let selectionProvider: () -> PluginEditorSelection?
        let toolbarModeProvider: () -> PluginScopedID?
        let handleCommand: (EditorPaneCommand) -> Void
    }

    private let uiPlugins: [any SpitiUIPlugin]
    private let sidebarAccessoriesEnabled: Bool
    private weak var store: WorkspaceStore?
    private let sceneRegistry = SceneRegistry<ScenePluginRouter>()
    private var activeSceneOverrideID: String?
    private var presentedSheetSceneID: String?
    private var noteIndexCancellable: AnyCancellable?
    private var lastSyncedPeerID: ObjectIdentifier?
    private var localConfigObserver: NSObjectProtocol?
    private var activeComputedMetadataPluginIDs: Set<String> = []
    private var activeSidebarAccessoryPluginIDs: Set<String> = []
    private var sidebarAccessoriesByPlugin: [String: [HostSidebarAccessory]] = [:]
    private var mountedSidebarObserverCount: Int = 0
    private var isShutDown: Bool = false
    var editorPanes: [UUID: EditorPaneBinding] = [:]

    private lazy var workspaceBridge: SpitiPluginWorkspaceBridge = SpitiPluginWorkspaceBridge(host: self)
    private lazy var navigationBridge: SpitiPluginSceneNavigationBridge = SpitiPluginSceneNavigationBridge(host: self)
    private lazy var noteDataBridge: SpitiPluginNoteDataBridge = SpitiPluginNoteDataBridge(host: self)
    private lazy var editorBridge: SpitiPluginEditorBridge = SpitiPluginEditorBridge(host: self)

    var workspace: any PluginWorkspaceHost { workspaceBridge }
    var navigation: any PluginNavigationHost { navigationBridge }
    var noteData: any PluginNoteDataHost { noteDataBridge }
    var editor: any PluginEditorHost { editorBridge }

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
                self.bumpEditorDecorationsRevision()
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
        persistedPluginMetadataByPlugin.removeAll()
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
    }

    @discardableResult
    func registerScene(sceneID: String, router: ScenePluginRouter, token: UUID = UUID()) -> UUID {
        sceneRegistry.register(sceneID: sceneID, entry: router, token: token)
    }

    func unregisterScene(sceneID: String, token: UUID? = nil) {
        sceneRegistry.unregister(sceneID: sceneID, token: token)
    }

    func withActiveScene<T>(_ sceneID: String, perform body: () -> T) -> T {
        let previous = activeSceneOverrideID
        activeSceneOverrideID = sceneID
        defer { activeSceneOverrideID = previous }
        return body()
    }

    fileprivate var activeSceneRouter: ScenePluginRouter? {
        if let overrideID = activeSceneOverrideID, let entry = sceneRegistry.entry(for: overrideID) {
            return entry
        }
        return sceneRegistry.activeEntry
    }

    private struct CachedEditorDecorationsEntry {
        let revision: Int
        let storeID: ObjectIdentifier?
        let storeRevision: Int
        let decorations: [PluginEditorDecoration]
    }

    private var cachedEditorDecorations: [String: CachedEditorDecorationsEntry] = [:]
    private(set) var pluginOwnedPropertyKeys: Set<String> = []
    private var persistedPluginMetadataByPlugin: [String: [String: [PathMetadataField]]] = [:]
    private var computedPluginMetadataByPlugin: [String: [String: [PathMetadataField]]] = [:]

    func refreshFromStore() {
        cachedEditorDecorations.removeAll()
        guard let peer = store?.notes else {
            lastSyncedPeerID = nil
            compiledDescriptors = []
            mountPoints = []
            mounts = []
            pluginOwnedPropertyKeys = []
            for pluginID in Set(persistedPluginMetadataByPlugin.keys).union(computedPluginMetadataByPlugin.keys) {
                store?.replacePluginMetadata(pluginID: pluginID, byStoragePath: [:])
            }
            persistedPluginMetadataByPlugin.removeAll()
            computedPluginMetadataByPlugin.removeAll()
            editorDecorationsRevision &+= 1
            dismissInvalidEditorToolbarModes(clearAll: true)
            syncComputedMetadataLifecycle(forceNotifyActive: false)
            return
        }
        let peerID = ObjectIdentifier(peer)
        let peerChanged = (lastSyncedPeerID != peerID)
        if peerChanged {
            lastSyncedPeerID = peerID
            for plugin in uiPlugins {
                plugin.onHostAttached(context: self)
            }
        }
        compiledDescriptors = peer.compiledPlugins()
        pluginOwnedPropertyKeys = Set(
            peer.pluginOwnedPropertyKeys().map { WorkspaceSearchIndex.canonicalPropertyKey($0) }
        )
        if let syncedMounts = try? peer.pluginMounts() {
            mounts = syncedMounts
        } else {
            mounts = []
        }
        dismissInvalidEditorToolbarModes(clearAll: peerChanged)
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
        refreshPersistedPluginProperties()
        store?.bumpSidebarRevisionForPluginUpdate()
        // Eagerly warm plugin mention caches so the first `@` keystroke has entities ready.
        if !mountPoints.isEmpty {
            for plugin in uiPlugins {
                if let provider = plugin as? any PluginMentionProviding {
                    _ = provider.mentionEntities(query: "", context: self)
                }
            }
        }
        cachedEditorDecorations.removeAll()
        noteDataRevision &+= 1
        editorDecorationsRevision &+= 1
        syncComputedMetadataLifecycle(forceNotifyActive: false)
    }

    private func pushMergedPluginMetadata(for pluginID: String) {
        guard let store else { return }
        let persisted = persistedPluginMetadataByPlugin[pluginID] ?? [:]
        let computed = computedPluginMetadataByPlugin[pluginID] ?? [:]
        var merged: [String: [PathMetadataField]] = persisted
        for (path, fields) in computed {
            var list = merged[path] ?? []
            let existingKeys = Set(list.map { WorkspaceSearchIndex.canonicalPropertyKey($0.key) })
            for field in fields where !existingKeys.contains(WorkspaceSearchIndex.canonicalPropertyKey(field.key)) {
                list.append(field)
            }
            merged[path] = list
        }
        store.replacePluginMetadata(pluginID: pluginID, byStoragePath: merged)
    }

    func refreshPersistedPluginProperties() {
        guard let peer = store?.notes else { return }
        let rawProps = (try? peer.readAllPluginNoteProperties()) ?? []
        var nextByPlugin: [String: [String: [PathMetadataField]]] = [:]
        for item in rawProps {
            let trimmedKey = item.key.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedValue = item.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedKey.isEmpty, !trimmedValue.isEmpty else { continue }
            let field = PathMetadataField(
                key: trimmedKey,
                label: item.label.isEmpty ? trimmedKey : item.label,
                value: .text(trimmedValue),
                isReadOnly: true,
                source: .plugin(item.pluginId)
            )
            nextByPlugin[item.pluginId, default: [:]][item.storagePath, default: []].append(field)
        }
        let affectedPlugins = Set(persistedPluginMetadataByPlugin.keys).union(nextByPlugin.keys)
        persistedPluginMetadataByPlugin = nextByPlugin
        for pluginID in affectedPlugins {
            pushMergedPluginMetadata(for: pluginID)
        }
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
            self.pushMergedPluginMetadata(for: pluginID)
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
                persistedPluginMetadataByPlugin.removeValue(forKey: pluginID)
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
        bumpEditorDecorationsRevision()
    }

    func queryPlugin(pluginID: String, queryID: String, paramsJSON: String) async throws -> Data {
        guard let peer = store?.notes else {
            throw FfiPluginError.NotFound(detail: pluginID)
        }
        // Run synchronous Rust FFI (which may long-poll via Thread::park) on a GCD
        // global queue rather than Swift's cooperative thread pool to avoid starvation.
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let data = try peer.queryPlugin(pluginId: pluginID, queryId: queryID, paramsJson: paramsJSON)
                    continuation.resume(returning: data)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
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

    struct HostPluginLauncherCommand: Sendable {
        let pluginID: String
        let pluginDisplayName: String
        let canonicalCommandID: String
        let command: PluginLauncherCommand
    }

    /// Validates all compiled UI plugin launcher command declarations for unqualified local action IDs
    /// and unique canonical `plugin.<pluginID>.<action>` IDs.
    func validatedLauncherCommands() throws -> [HostPluginLauncherCommand] {
        try Self.validatedLauncherCommands(for: uiPlugins, context: self)
    }

    private static func wrapLauncherCommand(
        _ cmd: PluginLauncherCommand,
        pluginDisplayName: String
    ) -> PluginLauncherCommand {
        let prefix = "\(pluginDisplayName): "
        let prefixedTitle = cmd.title.hasPrefix(prefix) ? cmd.title : "\(prefix)\(cmd.title)"
        return PluginLauncherCommand(
            id: cmd.id,
            title: prefixedTitle,
            subtitle: cmd.subtitle,
            systemImage: cmd.systemImage,
            parameterSummary: cmd.parameterSummary,
            parameters: cmd.parameters,
            dispositionSupport: cmd.dispositionSupport,
            perform: cmd.perform
        )
    }

    static func validatedLauncherCommands(
        for plugins: [any SpitiUIPlugin],
        context: any PluginHostContext
    ) throws -> [HostPluginLauncherCommand] {
        var seen = Set<String>()
        var results: [HostPluginLauncherCommand] = []
        for plugin in plugins {
            guard let provider = plugin as? any PluginLauncherCommandProviding else { continue }
            for cmd in provider.launcherCommands(context: context) {
                let canonical = try CommandID.validatedPluginCommandID(
                    pluginID: plugin.pluginID,
                    localActionID: cmd.id
                )
                guard seen.insert(canonical).inserted else {
                    throw CommandID.PluginCommandValidationError.duplicateCanonicalID(canonical)
                }
                results.append(
                    HostPluginLauncherCommand(
                        pluginID: plugin.pluginID,
                        pluginDisplayName: plugin.displayName,
                        canonicalCommandID: canonical,
                        command: wrapLauncherCommand(cmd, pluginDisplayName: plugin.displayName)
                    )
                )
            }
        }
        return results
    }

    func launcherCommands() -> [HostPluginLauncherCommand] {
        var seen = Set<String>()
        var results: [HostPluginLauncherCommand] = []
        for plugin in uiPlugins {
            guard let provider = plugin as? any PluginLauncherCommandProviding else { continue }
            for cmd in provider.launcherCommands(context: self) {
                guard let canonical = try? CommandID.validatedPluginCommandID(
                    pluginID: plugin.pluginID,
                    localActionID: cmd.id
                ), seen.insert(canonical).inserted else {
                    assertionFailure("Invalid or duplicate plugin launcher command '\(cmd.id)' on plugin '\(plugin.pluginID)'")
                    continue
                }
                results.append(
                    HostPluginLauncherCommand(
                        pluginID: plugin.pluginID,
                        pluginDisplayName: plugin.displayName,
                        canonicalCommandID: canonical,
                        command: Self.wrapLauncherCommand(cmd, pluginDisplayName: plugin.displayName)
                    )
                )
            }
        }
        return results
    }

    func isParameterizedLauncherCommand(_ target: CommandTarget) -> Bool {
        guard let id = target.pluginCommandID else { return false }
        let hostCmd = launcherCommands().first(where: { $0.canonicalCommandID == id })
        if case .parameterizedCommand = target {
            return hostCmd != nil
        }
        return hostCmd?.command.parameters.isEmpty == false
    }

    private func resolveLauncherProvider(
        canonicalCommandID: String
    ) -> (provider: any PluginLauncherCommandProviding, localID: String)? {
        for plugin in uiPlugins {
            guard let provider = plugin as? any PluginLauncherCommandProviding else { continue }
            let prefix = "plugin.\(plugin.pluginID)."
            if canonicalCommandID.hasPrefix(prefix) {
                let localID = String(canonicalCommandID.dropFirst(prefix.count))
                return (provider, localID)
            }
        }
        return nil
    }

    func completeLauncherArgument(
        canonicalCommandID: String,
        parameterID: String,
        query: String,
        boundArguments: [String: String]
    ) async -> [PluginCommandCompletion] {
        guard let resolved = resolveLauncherProvider(canonicalCommandID: canonicalCommandID) else {
            return []
        }
        return await resolved.provider.completeLauncherArgument(
            commandID: resolved.localID,
            parameterID: parameterID,
            query: query,
            boundArguments: boundArguments,
            context: self
        )
    }

    func dynamicParameters(
        for canonicalCommandID: String,
        boundArguments: [String: String]
    ) async -> [PluginCommandParameter] {
        guard let resolved = resolveLauncherProvider(canonicalCommandID: canonicalCommandID) else {
            return []
        }
        return await resolved.provider.dynamicParameters(
            for: resolved.localID,
            boundArguments: boundArguments,
            context: self
        )
    }

    /// Single shared formatter for parameterized command labels across Launcher pills, pins, recents, and keymaps.
    func formattedParameterizedTitle(
        canonicalCommandID: String,
        fallbackTitle: String,
        parameterSummary: String?,
        parameters: [PluginCommandParameter],
        boundArguments: [String: String],
        includePluginPrefix: Bool
    ) -> String {
        guard let summary = parameterSummary, !summary.isEmpty else { return fallbackTitle }
        var rendered = summary
        for param in parameters {
            let token = "{\(param.id)}"
            if let value = boundArguments[param.id], !value.isEmpty {
                let label = displayTitle(
                    for: canonicalCommandID,
                    parameterID: param.id,
                    value: value
                ) ?? value
                rendered = rendered.replacingOccurrences(of: token, with: label)
            }
        }
        if includePluginPrefix,
           let hostCmd = launcherCommands().first(where: { $0.canonicalCommandID == canonicalCommandID }) {
            let prefix = "\(hostCmd.pluginDisplayName): "
            return rendered.hasPrefix(prefix) ? rendered : "\(prefix)\(rendered)"
        }
        return rendered
    }

    func displayTitle(
        for canonicalCommandID: String,
        parameterID: String,
        value: String
    ) -> String? {
        guard let resolved = resolveLauncherProvider(canonicalCommandID: canonicalCommandID) else {
            return nil
        }
        return resolved.provider.displayTitle(
            for: resolved.localID,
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
        sceneRegistry.activeEntry?.selectedLogicalPath()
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
        defer { refreshFromStore() }
        return Self.mapBinding(try peer.savePluginMountOptions(
            expectedGroupId: expectedGroupID, pluginId: pluginID, original: original.map(Self.ffiBinding),
            path: path, editsJson: editsJSON
        ))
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

    func presentSheet(_ view: AnyView) {
        let targetSceneID = activeSceneOverrideID ?? sceneRegistry.activeSceneID
        presentedSheetSceneID = targetSceneID
        activeSceneRouter?.presentSheet(IdentifiedPluginSheet(view: view))
    }

    func dismissSheet() {
        if let sceneID = presentedSheetSceneID, let router = sceneRegistry.entry(for: sceneID) {
            presentedSheetSceneID = nil
            router.dismissSheet()
            return
        }
        presentedSheetSceneID = nil
        for router in sceneRegistry.allEntries {
            router.dismissSheet()
        }
    }

    fileprivate func propertyValue(_ observation: PropertyObservation) -> String? {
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
            throw FfiPluginError.NotFound(detail: logicalPath)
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
            throw FfiPluginError.NotFound(detail: logicalPath)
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
        let startRevision = editorDecorationsRevision
        let startStoreID = store.map(ObjectIdentifier.init)
        let startStoreRevision = store?.revisionTick ?? 0
        if let cached = cachedEditorDecorations[logicalPath],
           cached.revision == startRevision,
           cached.storeID == startStoreID,
           cached.storeRevision == startStoreRevision {
            return cached.decorations
        }
        var result: [PluginEditorDecoration] = []
        for plugin in uiPlugins {
            guard let provider = plugin as? any PluginEditorDecorationProviding else { continue }
            result.append(contentsOf: provider.editorDecorations(for: logicalPath, context: self))
        }
        if editorDecorationsRevision == startRevision,
           store.map(ObjectIdentifier.init) == startStoreID,
           (store?.revisionTick ?? 0) == startStoreRevision {
            cachedEditorDecorations[logicalPath] = CachedEditorDecorationsEntry(
                revision: startRevision,
                storeID: startStoreID,
                storeRevision: startStoreRevision,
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
        if let activePath = selectedLogicalPath,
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
            binding.handleCommand(.invalidateToolbar)
        }
    }

    private func dismissInvalidEditorToolbarModes(clearAll: Bool) {
        guard clearAll else { return }
        for binding in editorPanes.values {
            guard binding.toolbarModeProvider() != nil else { continue }
            binding.handleCommand(.setToolbarMode(nil))
        }
    }

    func dispatchEditorCommand(_ command: EditorPaneCommand, forLogicalPath logicalPath: String) {
        if let active = editorPanes.values.first(where: { $0.isActivePane && $0.logicalPath == logicalPath }) {
            active.handleCommand(command)
            return
        }
        if let fallback = editorPanes.values.first(where: { $0.logicalPath == logicalPath }) {
            fallback.handleCommand(command)
        }
    }

    func bumpNoteDataRevision() {
        cachedEditorDecorations.removeAll()
        refreshPersistedPluginProperties()
        noteDataRevision &+= 1
        editorDecorationsRevision &+= 1
        invalidateActiveEditorToolbars()
        syncComputedMetadataLifecycle(forceNotifyActive: true)
    }

    func bumpEditorDecorationsRevision() {
        cachedEditorDecorations.removeAll()
        editorDecorationsRevision &+= 1
        invalidateActiveEditorToolbars()
    }

    fileprivate var hostStore: WorkspaceStore? { store }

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

@MainActor
final class SpitiPluginNoteDataBridge: PluginNoteDataHost {
    private weak var host: SpitiPluginHost?

    init(host: SpitiPluginHost) {
        self.host = host
    }

    var dataRevision: Int {
        host?.noteDataRevision ?? 0
    }

    var documentRevision: Int {
        (host?.hostStore?.revisionTick ?? 0) &+ (host?.noteDataRevision ?? 0)
    }

    func readEntries(for logicalPath: String, pluginID: String) throws -> [PluginNoteEntry] {
        guard let peer = host?.hostStore?.notes else { return [] }
        let entries = try peer.readPluginNoteEntries(logicalPath: logicalPath, pluginId: pluginID)
        return entries.map { PluginNoteEntry(key: $0.key, valueJSON: $0.valueJson) }
    }

    func upsertEntry(for logicalPath: String, pluginID: String, key: String, valueJSON: String) throws {
        guard let peer = host?.hostStore?.notes else { return }
        try peer.upsertPluginNoteEntry(
            logicalPath: logicalPath,
            pluginId: pluginID,
            key: key,
            valueJson: valueJSON
        )
        peer.nudgeSync()
        host?.bumpNoteDataRevision()
    }

    func deleteEntry(for logicalPath: String, pluginID: String, key: String) throws -> Bool {
        guard let peer = host?.hostStore?.notes else { return false }
        let removed = try peer.deletePluginNoteEntry(
            logicalPath: logicalPath,
            pluginId: pluginID,
            key: key
        )
        if removed {
            peer.nudgeSync()
            host?.bumpNoteDataRevision()
        }
        return removed
    }

    func createTextAnchor(for logicalPath: String, utf16Start: UInt32, utf16End: UInt32) throws -> PluginTextAnchor {
        guard let peer = host?.hostStore?.notes else {
            throw WorkspaceError.Save
        }
        let anchor = try peer.createTextAnchor(
            logicalPath: logicalPath,
            utf16Start: utf16Start,
            utf16End: utf16End
        )
        return Self.mapAnchor(anchor)
    }

    func resolveTextAnchors(
        for logicalPath: String,
        anchors: [PluginTextAnchor]
    ) throws -> [PluginResolvedTextAnchor] {
        guard let peer = host?.hostStore?.notes, !anchors.isEmpty else { return [] }
        let ffiAnchors = anchors.map {
            FfiTextAnchor(
                startCursor: $0.startCursor,
                endCursor: $0.endCursor,
                exact: $0.exact,
                prefix: $0.prefix,
                suffix: $0.suffix,
                hintUtf16Start: $0.hintUTF16Start
            )
        }
        let resolved = try peer.resolveTextAnchors(logicalPath: logicalPath, anchors: ffiAnchors)
        return resolved.map { item in
            let status: PluginResolvedAnchorStatus
            switch item.status {
            case .resolved: status = .resolved
            case .fallback: status = .fallback
            case .orphaned: status = .orphaned
            }
            return PluginResolvedTextAnchor(
                status: status,
                utf16Start: item.utf16Start,
                utf16End: item.utf16End,
                exact: item.exact
            )
        }
    }

    func invokeNoteAction(
        for logicalPath: String,
        pluginID: String,
        actionID: String,
        payloadJSON: String,
        author: String,
        role: String
    ) async throws -> PluginNoteActionResult {
        guard let peer = host?.hostStore?.notes else {
            throw WorkspaceError.Save
        }
        let result = try await Task.detached(priority: .userInitiated) {
            try peer.invokePluginNoteAction(
                logicalPath: logicalPath,
                pluginId: pluginID,
                actionId: actionID,
                payloadJson: payloadJSON,
                author: author,
                role: role
            )
        }.value
        if result.didMutate && actionID != "list" && result.ok {
            peer.nudgeSync()
            host?.bumpNoteDataRevision()
        }
        return PluginNoteActionResult(
            ok: result.ok,
            payloadJSON: result.payloadJson
        )
    }

    private static func mapAnchor(_ a: FfiTextAnchor) -> PluginTextAnchor {
        PluginTextAnchor(
            startCursor: Data(a.startCursor),
            endCursor: Data(a.endCursor),
            exact: a.exact,
            prefix: a.prefix,
            suffix: a.suffix,
            hintUTF16Start: a.hintUtf16Start
        )
    }
}

@MainActor
final class SpitiPluginEditorBridge: PluginEditorHost {
    private weak var host: SpitiPluginHost?

    init(host: SpitiPluginHost) {
        self.host = host
    }

    var currentSelection: PluginEditorSelection? {
        host?.currentEditorSelection
    }

    func editorToolbarMode(for logicalPath: String) -> PluginScopedID? {
        host?.editorToolbarMode(for: logicalPath)
    }

    var currentUserName: String {
        if let memberName = host?.hostStore?.roster?.currentMember?.name.trimmingCharacters(in: .whitespacesAndNewlines),
           !memberName.isEmpty {
            return memberName
        }
        if let displayName = host?.hostStore?.displayName.trimmingCharacters(in: .whitespacesAndNewlines),
           !displayName.isEmpty {
            return displayName
        }
        return "You"
    }

    func scrollToSourceRange(logicalPath: String, range: Range<Int>, pulseHighlight: Bool) {
        host?.dispatchEditorCommand(
            .scrollToSourceRange(range, pulseHighlight: pulseHighlight),
            forLogicalPath: logicalPath
        )
    }

    func invalidateDecorations(for logicalPath: String) {
        host?.bumpEditorDecorationsRevision()
    }

    func presentEditorOverlay(_ overlay: PluginEditorOverlay) {
        host?.dispatchEditorCommand(.presentOverlay(overlay), forLogicalPath: overlay.logicalPath)
    }

    func focusEditorDecoration(_ key: PluginScopedID, logicalPath: String) {
        host?.dispatchEditorCommand(.focusDecoration(key), forLogicalPath: logicalPath)
    }

    func setEditorToolbarMode(_ mode: PluginScopedID?, logicalPath: String) {
        host?.dispatchEditorCommand(.setToolbarMode(mode), forLogicalPath: logicalPath)
    }

    func invalidateEditorToolbar() {
        host?.invalidateActiveEditorToolbars()
    }
}

@MainActor
final class SpitiPluginWorkspaceBridge: PluginWorkspaceHost {
    private weak var host: SpitiPluginHost?

    init(host: SpitiPluginHost) {
        self.host = host
    }

    var metadataRevision: Int {
        host?.hostStore?.workspaceMetadataRevision ?? 0
    }

    var metadataRevisionPublisher: AnyPublisher<Int, Never> {
        host?.hostStore?.workspaceMetadataRevisionSubject.eraseToAnyPublisher()
            ?? Empty(completeImmediately: false).eraseToAnyPublisher()
    }

    func pathExists(_ logicalPath: String) -> Bool {
        guard let store = host?.hostStore else {
            let trimmed = logicalPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return false }
            let normalized = trimmed.hasPrefix("/") ? trimmed : "/\(trimmed)"
            return host?.isKnownVirtualOrUnavailablePath(normalized) == true
        }
        switch store.resolveTarget(forLogicalPath: logicalPath) {
        case .root, .virtualPlugin, .note, .folder, .storageCollision:
            return true
        case .missing, .invalidPath:
            return false
        }
    }

    func noteSummary(for logicalPath: String) -> PluginNoteSummary? {
        guard let store = host?.hostStore,
              let storagePath = store.pathCatalog.resolveStoragePath(forLogical: logicalPath) else {
            return nil
        }
        return summary(forStoragePath: storagePath, in: store)
    }

    func noteBody(for logicalPath: String) -> String? {
        guard let store = host?.hostStore,
              let storagePath = store.pathCatalog.resolveStoragePath(forLogical: logicalPath),
              store.exists(storagePath) else {
            return nil
        }
        return store.text(for: storagePath)
    }

    func noteBindings(propertyKey: String) -> [(logicalPath: String, value: String)] {
        guard let host, let store = host.hostStore else { return [] }
        let key = PropertySchema.normalizeKey(propertyKey)
        guard !key.isEmpty else { return [] }
        let observations = store.queryPropertyRows
        return store.linkMetadata.entries.compactMap { entry in
            guard !entry.isArchived else { return nil }
            if let observation = observations.observation(for: key, path: entry.path),
               let value = host.propertyValue(observation), !value.isEmpty {
                return (store.pathCatalog.logicalPath(forStorage: entry.path), value)
            }
            let pluginProps = store.pathMetadata.pluginProperties(forStoragePath: entry.path)
            if let value = pluginProps[key], !value.isEmpty {
                return (store.pathCatalog.logicalPath(forStorage: entry.path), value)
            }
            return nil
        }
    }

    func resolveNote(target: String, relativeTo sourceLogicalPath: String) -> PluginNoteSummary? {
        guard let store = host?.hostStore else { return nil }
        let sourceStoragePath: String
        if let existing = store.pathCatalog.resolveStoragePath(forLogical: sourceLogicalPath) {
            sourceStoragePath = existing
        } else {
            switch store.pathCatalog.resolveForWrite(logicalPath: sourceLogicalPath) {
            case .existing(let path), .create(let path):
                sourceStoragePath = path
            case .invalidPath, .storageCollision:
                return nil
            }
        }
        guard let targetStoragePath = store.pathCatalog.resolveNoteLink(target, from: sourceStoragePath) else {
            return nil
        }
        return summary(forStoragePath: targetStoragePath, in: store)
    }

    func noteIcon(for logicalPath: String) -> PluginIcon? {
        guard let store = host?.hostStore,
              let storagePath = store.pathCatalog.resolveStoragePath(forLogical: logicalPath) else {
            return nil
        }
        let entry = store.linkMetadataEntry(forPath: storagePath)
        return store.pluginNoteIcon(forPath: storagePath, frontmatterIcon: entry?.icon)
    }

    func searchNotes(query: String, limit: Int) -> [PluginNoteSummary] {
        guard let store = host?.hostStore, limit > 0 else { return [] }
        let matches = store.searchNoteSummaries(
            query: query,
            limit: limit,
            excludingPath: nil,
            includeViews: false,
            allowEmptyQuery: true
        )
        return matches.compactMap { summary(for: $0, in: store) }
    }

    func setNoteProperty(for logicalPath: String, key: String, value: String) throws {
        guard let store = host?.hostStore else {
            throw PluginWorkspaceError.saveFailed("Workspace unavailable")
        }
        guard let storagePath = store.pathCatalog.resolveStoragePath(forLogical: logicalPath),
              store.exists(storagePath) else {
            throw PluginWorkspaceError.noteNotFound(logicalPath)
        }
        do {
            try store.setNoteProperty(atStoragePath: storagePath, key: key, value: value, nudgeSync: true)
        } catch {
            throw Self.translateWriteError(error, logicalPath: logicalPath, key: key)
        }
    }

    func removeNoteProperty(for logicalPath: String, key: String) throws {
        guard let store = host?.hostStore else {
            throw PluginWorkspaceError.saveFailed("Workspace unavailable")
        }
        guard let storagePath = store.pathCatalog.resolveStoragePath(forLogical: logicalPath),
              store.exists(storagePath) else {
            throw PluginWorkspaceError.noteNotFound(logicalPath)
        }
        do {
            try store.removeNoteProperty(atStoragePath: storagePath, key: key, nudgeSync: true)
        } catch {
            throw Self.translateWriteError(error, logicalPath: logicalPath, key: key)
        }
    }

    @discardableResult
    func createNote(at logicalPath: String, content: String) throws -> String {
        guard let store = host?.hostStore else {
            throw PluginWorkspaceError.saveFailed("Workspace unavailable")
        }
        do {
            return try store.createNote(atLogicalPath: logicalPath, content: content)
        } catch {
            throw Self.translateWriteError(error, logicalPath: logicalPath)
        }
    }

    func canArchive(_ logicalPath: String) -> Bool {
        guard let store = host?.hostStore,
              let storagePath = store.pathCatalog.resolveStoragePath(forLogical: logicalPath),
              store.exists(storagePath) else {
            return false
        }
        return store.canArchive(path: storagePath)
    }

    func setArchived(_ archived: Bool, for logicalPath: String) throws {
        guard let store = host?.hostStore else {
            throw PluginWorkspaceError.saveFailed("Workspace unavailable")
        }
        guard let storagePath = store.pathCatalog.resolveStoragePath(forLogical: logicalPath),
              store.exists(storagePath) else {
            throw PluginWorkspaceError.noteNotFound(logicalPath)
        }
        do {
            try store.setArchived(archived, path: storagePath)
        } catch {
            throw Self.translateWriteError(error, logicalPath: logicalPath)
        }
    }

    private func summary(forStoragePath storagePath: String, in store: WorkspaceStore) -> PluginNoteSummary? {
        guard let entry = store.linkMetadataEntry(forPath: storagePath) else { return nil }
        return summary(for: entry, in: store)
    }

    private func summary(for entry: WorkspaceEntrySummary, in store: WorkspaceStore) -> PluginNoteSummary {
        var properties: [String: String] = [:]
        if let row = store.queryPropertyRows.row(for: entry.path), let host {
            for (key, observation) in row {
                if let value = host.propertyValue(observation) {
                    properties[key] = value
                }
            }
        }
        let pluginProps = store.pathMetadata.pluginProperties(forStoragePath: entry.path)
        for (key, value) in pluginProps where properties[key] == nil {
            properties[key] = value
        }
        return PluginNoteSummary(
            logicalPath: store.pathCatalog.logicalPath(forStorage: entry.path),
            title: entry.title,
            properties: properties,
            isArchived: entry.isArchived,
            createdAt: entry.createdAt,
            updatedAt: entry.updatedAt > .distantPast ? entry.updatedAt : nil
        )
    }

    private static func translateWriteError(
        _ error: Error,
        logicalPath: String,
        key: String? = nil
    ) -> PluginWorkspaceError {
        if let writeError = error as? WorkspaceWriteError {
            switch writeError {
            case .noteNotFound:
                return .noteNotFound(logicalPath)
            case .noteAlreadyExists(let existing):
                return .noteAlreadyExists(existing)
            case .invalidPath(let detail):
                return .invalidLogicalPath(detail)
            case .readOnlyPropertyKey(let rejectedKey):
                return .readOnlyPropertyKey(rejectedKey)
            case .propertiesNotEditable:
                return .propertiesNotEditable(logicalPath)
            case .cannotArchiveRoot:
                return .cannotArchive(logicalPath)
            case .saveFailed(let detail):
                return .saveFailed(detail)
            }
        }
        if let editError = error as? NoteDocument.EditError {
            switch editError {
            case .reservedKey:
                return .readOnlyPropertyKey(key ?? editError.localizedDescription)
            case .unavailable, .unsupportedProperty:
                return .propertiesNotEditable(logicalPath)
            case .invalidKey, .duplicateKey, .missingProperty, .invalidIcon, .templateVariablesChanged:
                return .saveFailed(editError.localizedDescription)
            }
        }
        return .saveFailed(error.localizedDescription)
    }
}

@MainActor
final class SpitiPluginSceneNavigationBridge: PluginNavigationHost {
    private weak var host: SpitiPluginHost?

    init(host: SpitiPluginHost) {
        self.host = host
    }

    func openPath(_ logicalPath: String, disposition: PluginOpenDisposition?) {
        host?.activeSceneRouter?.openPath(logicalPath, disposition)
    }

    func openURL(_ url: URL) {
        host?.activeSceneRouter?.openURL(url)
    }

    func openPluginTarget(
        _ target: PluginNavigationTarget,
        disposition: PluginOpenDisposition?,
        revealIfOpen: Bool
    ) {
        host?.activeSceneRouter?.openPluginTarget(target, disposition, revealIfOpen)
    }
}
