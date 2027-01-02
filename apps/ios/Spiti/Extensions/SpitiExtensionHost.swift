import Combine
import SpitiDesignSystem
import Foundation
import NotesPeer
import Observation
import SpitiExtensionPoints
import SwiftUI
import SpitiCore

/// Identifiable sheet wrapper for module-presented native SwiftUI views.
struct IdentifiedPluginSheet: Identifiable {
    let id = UUID()
    let view: AnyView
    let onDismiss: (@MainActor () -> Void)?

    init(view: AnyView, onDismiss: (@MainActor () -> Void)? = nil) {
        self.view = view
        self.onDismiss = onDismiss
    }
}

/// Navigation target pairing a pane descriptor with its supported open-target dispositions.
struct ExtensionNavigationTarget: Equatable, Hashable, Sendable {
    let descriptor: PaneDescriptor
    let capabilities: OpenTargetCapabilities
}

/// Per-scene navigation and sheet routing registered by each `WorkspaceRootView`.
@MainActor
struct ScenePluginRouter {
    let openPath: (_ logicalPath: String, _ disposition: Disposition?) -> Void
    let openURL: (_ url: URL) -> Void
    var openSystemURL: ((_ url: URL) -> Void)? = nil
    let openPluginTarget: (_ target: ExtensionNavigationTarget, _ disposition: Disposition?, _ revealIfOpen: Bool) -> String?
    let updatePluginPane: (_ paneID: UUID, _ title: String?) -> Void
    var updatePluginPanePayload: (_ paneID: UUID, _ payloadJSON: String) -> Void = { _, _ in }
    var closePluginPane: (_ paneID: UUID) -> Void = { _ in }
    let ownsPane: (_ paneID: UUID) -> Bool
    let selectedLogicalPath: () -> String?
    let presentSheet: (_ sheet: IdentifiedPluginSheet) -> Void
    let dismissSheet: () -> Void
}

/// Central workspace-scoped runtime host wrapping `SpitiExtensionPoints.ExtensionHost`.
@MainActor
final class SpitiExtensionHost: ObservableObject {
    @Published private(set) var compiledDescriptors: [FfiPluginDescriptor] = []
    @Published private(set) var mountPoints: [MountPoint] = []
    @Published private(set) var mounts: [MountBinding] = []
    @Published private(set) var virtualChildrenByPath: [String: [VirtualNode]] = [:]

    /// Rare local-config invalidation counter for `PluginBlockShell` (not `@Published`).
    private(set) var blockHostRevision: Int = 0
    let blockHostInvalidatedSubject = PassthroughSubject<Void, Never>()
    /// Scoped per-path note-data change stream (`logicalPath == nil` for wildcard reset).
    let noteDataChangeSubject = PassthroughSubject<NoteDataChange, Never>()
    /// Scoped per-path note content change stream (`nil` for wildcard reset).
    let noteContentChangeSubject = PassthroughSubject<String?, Never>()

    var linkPresentationInvalidator: URLRouteRegistry.LinkInvalidator {
        extensionHost.urls.linkInvalidator
    }

    var sidebarAccessoriesSubject: CurrentValueSubject<[ScopedSidebarAccessory], Never> {
        extensionHost.chrome.sidebarAccessoriesSubject
    }

    var editorDecorationsCache: ScopedExtensionCache<[EditorDecoration]> {
        extensionHost.editor.decorationsCache
    }

    var anchoredBlocksCache: ScopedExtensionCache<[ScopedAnchoredBlock]> {
        extensionHost.editor.anchoredBlocksCache
    }

    enum EditorPaneCommand {
        case scrollToSourceRange(Range<Int>, pulseHighlight: Bool)
        case focusDecoration(ScopedID)
        case focusAnchoredBlock(ScopedID)
        case presentOverlay(EditorOverlay, onDismiss: (@MainActor () -> Void)?)
        case setToolbarMode(ScopedID?)
        case invalidateToolbar
    }

    struct EditorPaneBinding {
        let sceneID: String
        var paneID: UUID? = nil
        let logicalPath: String
        let isActivePane: Bool
        var canUseSourceOffsets: () -> Bool = { true }
        var canFocusDecoration: (ScopedID) -> Bool = { _ in true }
        let selectionProvider: () -> SpitiExtensionPoints.EditorSelection?
        let toolbarModeProvider: () -> ScopedID?
        let handleCommand: (EditorPaneCommand) -> Bool
    }

    private(set) var extensionHost: ExtensionHost!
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
        let selection: SpitiExtensionPoints.EditorSelection?
    }

    @TaskLocal private static var commandContexts: [ObjectIdentifier: CommandContext] = [:]
    private var noteIndexCancellable: AnyCancellable?
    private var lastSyncedPeerID: ObjectIdentifier?
    private var lastAttachedPeerID: ObjectIdentifier?
    private var localConfigObserver: NSObjectProtocol?
    private let metadataBridge = ExtensionMetadataBridge()
    private var mountedSidebarObserverCount: Int = 0
    private var sidebarAccessoriesActive: Bool = false
    private var isShutDown: Bool = false
    var isHostShutDown: Bool { isShutDown }
    var editorPanes: [UUID: EditorPaneBinding] = [:]
    let editorPaneWaiter = AsyncConditionWaiter()

    /// App-level default process resources and module registrar wired once by `SpitiApp.init()`.
    static var defaultProcessResourcesProvider: (() -> ModuleProcessResources)?
    static var defaultModuleRegistrar: (
        (
            _ host: ExtensionHost,
            _ peerProvider: @escaping @MainActor () -> LocalNotes?,
            _ documentRevisionProvider: @escaping @MainActor (String) -> Int?,
            _ onRefreshFromStore: @escaping @MainActor () -> Void,
            _ noteDataChangePublisher: @escaping @MainActor () -> AnyPublisher<NoteDataChange, Never>
        ) -> Void
    )?

    private(set) lazy var workspaceBridge = SpitiExtensionWorkspaceBridge(host: self)
    private(set) lazy var editorBridge = SpitiExtensionEditorBridge(host: self)
    private(set) lazy var storeBridge = SpitiExtensionStoreBridge(host: self)
    private(set) lazy var noteObservationBridge = NoteObservationBridge(
        hostStoreProvider: { [weak self] in self?.hostStore },
        recordScopedNoteDataChange: { [weak self] path, pluginID in
            self?.recordScopedNoteDataChange(logicalPath: path, pluginID: pluginID)
        }
    )

    var workspace: any WorkspaceService { workspaceBridge }
    var editor: any EditorService { editorBridge }
    var navigation: any NavigationService { extensionHost.navigation }
    var localStore: SpitiLocalStore { storeBridge.localStore }

    init(
        store: WorkspaceStore? = nil,
        modules: [any SpitiModule]? = nil,
        sidebarAccessoriesEnabled: Bool = true,
        processResources: ModuleProcessResources? = nil
    ) {
        self.store = store
        self.sidebarAccessoriesEnabled = sidebarAccessoriesEnabled

        let resolvedProcessResources = processResources
            ?? Self.defaultProcessResourcesProvider?()
            ?? ModuleProcessResources()
        let services = SpitiServices(
            workspace: self.workspaceBridge,
            editor: self.editorBridge,
            store: self.storeBridge
        )
        let host = ExtensionHost(
            services: services,
            processResources: resolvedProcessResources,
            sidebarAccessoriesEnabled: sidebarAccessoriesEnabled
        )
        self.extensionHost = host

        if let modules {
            for module in modules {
                host.register(module)
            }
        } else {
            Self.defaultModuleRegistrar?(
                host,
                { [weak self] in self?.hostStore?.notes },
                { [weak self] path in self?.documentRevision(for: path) },
                { [weak self] in self?.refreshFromStore() },
                { [weak self] in
                    guard let self else {
                        return Empty(completeImmediately: false).eraseToAnyPublisher()
                    }
                    return self.noteDataChangeSubject.eraseToAnyPublisher()
                }
            )
        }

        self.localConfigObserver = NotificationCenter.default.addObserver(
            forName: SpitiLocalStore.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isShutDown, self.store?.notes != nil else { return }
                self.bumpBlockHostRevision()
                self.syncCompiledHeadlessActions(from: self.store?.notes)
                self.extensionHost.notifyWorkspaceAttached(WorkspaceAttachment(groupID: self.activeGroupID ?? ""))
                self.metadataBridge.notifyLocalConfigChanged(
                    providers: self.extensionHost.chrome.computedPropertyProviders,
                    store: self.store
                )
            }
        }
    }

    deinit {
        if let observer = localConfigObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func shutdown() {
        guard !isShutDown else { return }
        isShutDown = true
        noteObservationBridge.stopObserving()
        noteIndexCancellable?.cancel()
        noteIndexCancellable = nil
        if let observer = localConfigObserver {
            NotificationCenter.default.removeObserver(observer)
            localConfigObserver = nil
        }
        mountedSidebarObserverCount = 0
        syncSidebarAccessoryLifecycle()
        extensionHost.shutdown()
        metadataBridge.shutdown(
            providers: extensionHost.chrome.computedPropertyProviders,
            store: store
        )
        lastSyncedPeerID = nil
        lastAttachedPeerID = nil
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

    private func syncSidebarAccessoryLifecycle() {
        let shouldBeActive = sidebarAccessoriesEnabled && !isShutDown && store != nil && mountedSidebarObserverCount > 0
        guard sidebarAccessoriesActive != shouldBeActive else { return }
        sidebarAccessoriesActive = shouldBeActive
        if shouldBeActive {
            extensionHost.chrome.acquireSidebarAccessoryObserver()
        } else {
            extensionHost.chrome.releaseSidebarAccessoryObserver()
        }
    }

    func attach(store: WorkspaceStore) {
        guard !isShutDown else { return }
        self.store = store
        self.noteIndexCancellable = store.noteIndexDidChange.sink { [weak self] in
            guard let self else { return }
            self.metadataBridge.notifyBindingsDidChange(
                providers: self.extensionHost.chrome.computedPropertyProviders,
                workspace: self.workspaceBridge,
                store: self.store
            )
        }
        editorDecorationsCache.clearEntries()
        anchoredBlocksCache.clearEntries()
        let peer = store.notes
        noteObservationBridge.observe(peer)
        let peerID = ObjectIdentifier(peer)
        if lastSyncedPeerID != peerID {
            applyHostSnapshot(
                PluginHostSnapshot.fetch(from: peer),
                peer: peer,
                forceInvalidateDecorations: true
            )
        } else if lastAttachedPeerID != peerID {
            lastAttachedPeerID = peerID
            syncCompiledHeadlessActions(from: peer)
            extensionHost.notifyWorkspaceAttached(WorkspaceAttachment(groupID: store.groupID?.uuidString ?? ""))
        }
        syncSidebarAccessoryLifecycle()
    }

    @discardableResult
    func registerScene(sceneID: String, router: ScenePluginRouter, token: UUID = UUID()) -> UUID {
        let assigned = sceneRegistry.register(sceneID: sceneID, entry: router, token: token)
        let extRouter = SceneRouter(
            openPath: { path, disposition in
                router.openPath(path, disposition ?? ActiveCommandDisposition.current)
            },
            openURL: { url in
                router.openURL(url)
            },
            openSystemURL: { url in
                (router.openSystemURL ?? router.openURL)(url)
            },
            openPane: { descriptor, capabilities, disposition, revealIfOpen in
                let target = ExtensionNavigationTarget(descriptor: descriptor, capabilities: capabilities)
                return router.openPluginTarget(target, disposition ?? ActiveCommandDisposition.current, revealIfOpen)
            },
            updatePaneTitle: { paneID, title in
                router.updatePluginPane(paneID, title)
            },
            updatePanePayload: { paneID, payloadJSON in
                router.updatePluginPanePayload(paneID, payloadJSON)
            },
            closePane: { paneID in
                router.closePluginPane(paneID)
            },
            ownsPane: { paneID in
                router.ownsPane(paneID)
            },
            selectedLogicalPath: {
                router.selectedLogicalPath()
            },
            presentSheet: { view, onDismiss in
                router.presentSheet(IdentifiedPluginSheet(view: view, onDismiss: onDismiss))
            },
            dismissSheet: {
                router.dismissSheet()
            }
        )
        extensionHost.registerScene(id: sceneID, router: extRouter, token: assigned)
        return assigned
    }

    func unregisterScene(sceneID: String, token: UUID? = nil) {
        let effectiveToken = token ?? sceneRegistry.token(for: sceneID)
        sceneRegistry.unregister(sceneID: sceneID, token: token)
        if let effectiveToken {
            extensionHost.unregisterScene(id: sceneID, token: effectiveToken)
        }
    }

    private func bindingCommandScene(_ sceneID: String) -> [ObjectIdentifier: SceneBinding] {
        var bindings = Self.commandSceneBindings
        bindings[ObjectIdentifier(self)] = SceneBinding(id: sceneID, token: sceneRegistry.token(for: sceneID))
        return bindings
    }

    func withActiveScene<T>(_ sceneID: String, perform body: () throws -> T) rethrows -> T {
        try Self.$commandSceneBindings.withValue(bindingCommandScene(sceneID)) {
            try extensionHost.withCommandScene(sceneID, operation: body)
        }
    }

    func withActiveScene<T>(_ sceneID: String, perform body: () async throws -> T) async rethrows -> T {
        try await Self.$commandSceneBindings.withValue(bindingCommandScene(sceneID)) {
            try await extensionHost.withCommandScene(sceneID, operation: body)
        }
    }

    func withCommandContext<T>(path: String?, selection: SpitiExtensionPoints.EditorSelection?, perform body: () -> T) -> T {
        Self.$commandContexts.withValue(overridingCommandContext(path: path, selection: selection), operation: body)
    }

    func withCommandContext<T>(path: String?, selection: SpitiExtensionPoints.EditorSelection?, perform body: () async -> T) async -> T {
        await Self.$commandContexts.withValue(overridingCommandContext(path: path, selection: selection), operation: body)
    }

    private func overridingCommandContext(path: String?, selection: SpitiExtensionPoints.EditorSelection?) -> [ObjectIdentifier: CommandContext] {
        var contexts = Self.commandContexts
        contexts[ObjectIdentifier(self)] = CommandContext(logicalPath: path, selection: selection)
        return contexts
    }

    var hasCommandEditorContext: Bool { commandContext != nil }
    var commandEditorSelection: SpitiExtensionPoints.EditorSelection? { commandContext?.selection }
    var commandEditorSceneID: String? { commandSceneBinding?.id }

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

    private var nextRevision: Int = 0
    private var noteDataRevisionsByLogicalPath: [CanonicalLogicalPath: Int] = [:]
    private var wildcardNoteDataRevision: Int = 0
    private var noteContentRevisionsByLogicalPath: [CanonicalLogicalPath: Int] = [:]
    private var wildcardNoteContentRevision: Int = 0
    private(set) var pluginOwnedPropertyDescriptors: [FfiPluginPropertyDescriptor] = []
    private(set) var pluginOwnedPropertyKeys: Set<String> = []

    var persistedPluginPropertyDescriptors: [FfiPluginPropertyDescriptor] {
        pluginOwnedPropertyDescriptors.filter { !$0.liveOnly }
    }

    func persistedPluginPropertyDescriptor(forKey rawKey: String) -> FfiPluginPropertyDescriptor? {
        let canonical = PropertySchema.normalizeKey(rawKey)
        guard !canonical.isEmpty else { return nil }
        return pluginOwnedPropertyDescriptors.first {
            !$0.liveOnly && PropertySchema.normalizeKey($0.key) == canonical
        }
    }

    func allocateRevision() -> Int {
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
        editorDecorationsCache.revision(for: CanonicalLogicalPath(logicalPath).rawValue)
    }

    func applyHostSnapshot(
        _ snapshot: PluginHostSnapshot,
        peer: LocalNotes,
        forceInvalidateDecorations: Bool = false
    ) {
        let peerID = ObjectIdentifier(peer)
        let peerChanged = (lastSyncedPeerID != peerID)
        let needsAttach = (store != nil && lastAttachedPeerID != peerID)
        if store?.notes === peer { noteObservationBridge.observe(peer) }
        lastSyncedPeerID = peerID
        if compiledDescriptors != snapshot.compiledDescriptors {
            compiledDescriptors = snapshot.compiledDescriptors
        }
        pluginOwnedPropertyDescriptors = snapshot.ownedPropertyDescriptors
        pluginOwnedPropertyKeys = Set(
            snapshot.ownedPropertyDescriptors.map { PropertySchema.normalizeKey($0.key) }
        )
        let mountsChanged = (mounts != snapshot.mounts) || (mountPoints != snapshot.mountPoints)
        if mounts != snapshot.mounts {
            mounts = snapshot.mounts
        }
        if mountPoints != snapshot.mountPoints {
            mountPoints = snapshot.mountPoints
        }
        if peerChanged || needsAttach {
            editorDecorationsCache.clearEntries()
            anchoredBlocksCache.clearEntries()
        }
        if needsAttach {
            lastAttachedPeerID = peerID
            syncCompiledHeadlessActions(from: peer)
            extensionHost.notifyWorkspaceAttached(WorkspaceAttachment(groupID: activeGroupID ?? ""))
        }
        dismissInvalidEditorToolbarModes(clearAll: peerChanged)
        if mountsChanged || peerChanged {
            store?.bumpSidebarRevisionForPluginUpdate()
        }
        if !mountPoints.isEmpty {
            _ = extensionHost.editor.mentionEntities(query: "")
        }
        if peerChanged || forceInvalidateDecorations {
            emitWildcardNoteDataChange()
        }
        metadataBridge.syncLifecycle(
            providers: extensionHost.chrome.computedPropertyProviders,
            workspace: workspaceBridge,
            store: store
        )
    }

    func refreshFromStore() {
        guard let peer = store?.notes else {
            editorDecorationsCache.clearEntries()
            anchoredBlocksCache.clearEntries()
            lastSyncedPeerID = nil
            lastAttachedPeerID = nil
            if !compiledDescriptors.isEmpty { compiledDescriptors = [] }
            if !mountPoints.isEmpty { mountPoints = [] }
            if !mounts.isEmpty { mounts = [] }
            pluginOwnedPropertyDescriptors = []
            pluginOwnedPropertyKeys = []
            metadataBridge.clearAllMetadata(store: store)
            emitWildcardNoteDataChange()
            dismissInvalidEditorToolbarModes(clearAll: true)
            metadataBridge.syncLifecycle(
                providers: extensionHost.chrome.computedPropertyProviders,
                workspace: workspaceBridge,
                store: store
            )
            return
        }
        applyHostSnapshot(
            PluginHostSnapshot.fetch(from: peer),
            peer: peer,
            forceInvalidateDecorations: true
        )
    }

    func clearVirtualChildrenCache() {
        virtualChildrenByPath.removeAll()
    }

    var computedPropertyDescriptors: [ComputedPropertyDescriptor] {
        extensionHost.chrome.computedPropertyDescriptors
    }

    func computedPropertyDescriptor(forKey rawKey: String) -> ComputedPropertyDescriptor? {
        let canonical = PropertySchema.normalizeKey(rawKey)
        guard !canonical.isEmpty else { return nil }
        return computedPropertyDescriptors.first {
            PropertySchema.normalizeKey($0.key) == canonical
        }
    }

    var registeredFenceLanguages: Set<String> {
        extensionHost.editor.registeredFenceLanguages
    }

    func appSettingsEntries() -> [AppSettingsEntry] {
        extensionHost.chrome.appSettingsEntries()
    }

    func removeMount(id: String) throws {
        guard let peer = store?.notes else { return }
        let removedPrefixes = mountPoints
            .filter { $0.id == id }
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

    func mountPoint(at logicalPath: String) -> MountPoint? {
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
        extensionHost.virtualMounts.makeResourceView(for: resourceKind, logicalPath: logicalPath)
    }

    var panePresentationInvalidator: PaneRegistry.Invalidator {
        extensionHost.panes.presentationInvalidator
    }

    var paneNavigationInvalidator: PaneRegistry.Invalidator {
        extensionHost.panes.navigationInvalidator
    }

    func makePaneView(
        paneID: UUID,
        descriptor: PaneDescriptor,
        isActive: Bool,
        isMultiPane: Bool = false,
        canGoBack: Bool = false,
        canGoForward: Bool = false,
        goBack: @escaping () -> Void = {},
        goForward: @escaping () -> Void = {},
        focus: @escaping () -> Void = {},
        onHoverURL: @escaping (String?) -> Void = { _ in },
        openSidebar: (() -> Void)? = nil
    ) -> AnyView? {
        let rawContext = RawPaneContext(
            paneID: paneID,
            isActive: isActive,
            isMultiPane: isMultiPane,
            canGoBack: canGoBack,
            canGoForward: canGoForward,
            updateTitle: { [weak self] title in
                self?.updatePluginPane(paneID: paneID, title: title)
            },
            updatePayloadJSON: { [weak self] payloadJSON in
                self?.updatePluginPanePayload(paneID: paneID, payloadJSON: payloadJSON)
            },
            goBack: goBack,
            goForward: goForward,
            focus: focus,
            close: { [weak self] in
                self?.closePluginPane(paneID: paneID)
            },
            onHoverURL: onHoverURL,
            openSidebar: openSidebar
        )
        return extensionHost.panes.makeView(descriptor: descriptor, rawContext: rawContext)
    }

    func makePaneLeadingToolbarView(
        paneID: UUID,
        descriptor: PaneDescriptor,
        maxWidth: CGFloat,
        focus: @escaping () -> Void = {}
    ) -> AnyView? {
        let rawContext = RawPaneContext(
            paneID: paneID,
            isActive: true,
            updateTitle: { [weak self] title in
                self?.updatePluginPane(paneID: paneID, title: title)
            },
            updatePayloadJSON: { [weak self] payloadJSON in
                self?.updatePluginPanePayload(paneID: paneID, payloadJSON: payloadJSON)
            },
            focus: focus,
            close: { [weak self] in
                self?.closePluginPane(paneID: paneID)
            }
        )
        return extensionHost.panes.makeLeadingToolbarView(
            descriptor: descriptor,
            rawContext: rawContext,
            maxWidth: maxWidth
        )
    }

    func paneHasLeadingToolbar(kind: String) -> Bool {
        extensionHost.panes.hasLeadingToolbarView(kind: kind)
    }

    func paneCanGoBack(paneID: UUID, kind: String) -> Bool {
        extensionHost.panes.canGoBack(paneID: paneID, kind: kind)
    }

    func paneCanGoForward(paneID: UUID, kind: String) -> Bool {
        extensionHost.panes.canGoForward(paneID: paneID, kind: kind)
    }

    func paneGoBack(paneID: UUID, kind: String) -> Bool {
        extensionHost.panes.goBack(paneID: paneID, kind: kind)
    }

    func paneGoForward(paneID: UUID, kind: String) -> Bool {
        extensionHost.panes.goForward(paneID: paneID, kind: kind)
    }

    func paneCanFocusLocationBar(paneID: UUID, kind: String) -> Bool {
        extensionHost.panes.canFocusLocationBar(paneID: paneID, kind: kind)
    }

    func paneFocusLocationBar(paneID: UUID, kind: String) -> Bool {
        extensionHost.panes.focusLocationBar(paneID: paneID, kind: kind)
    }

    func panePresentation(paneID: UUID, descriptor: PaneDescriptor) -> PanePresentation {
        extensionHost.panes.presentation(paneID: paneID, descriptor: descriptor)
    }

    func duplicateDescriptorForSplit(sourcePaneID: UUID, descriptor: PaneDescriptor) -> PaneDescriptor? {
        extensionHost.panes.duplicateForSplit(sourcePaneID: sourcePaneID, descriptor: descriptor)
    }

    func notifyPanesClosed(_ paneIDs: [UUID]) {
        guard !paneIDs.isEmpty else { return }
        extensionHost.panes.notifyClosed(paneIDs)
    }

    func resolvePluginURL(_ url: URL) -> URLResolution {
        extensionHost.urls.resolve(url)
    }

    func linkPresentation(for url: URL) -> LinkPresentation? {
        extensionHost.urls.linkPresentation(for: url)
    }

    func invalidateLinkPresentations() {
        extensionHost.urls.linkInvalidator.invalidate()
    }

    func acceptsBlockFocus(language: String, source: String, allowsEditing: Bool) -> Bool {
        extensionHost.editor.acceptsBlockFocus(language: language.lowercased(), source: source, allowsEditing: allowsEditing)
    }

    func makeBlockView(input: FencedBlockInput, actions: FencedBlockActions) -> AnyView? {
        extensionHost.editor.makeFencedBlockView(input: input, actions: actions)
    }

    func pathOverflowActions(for resourceKind: ResourceKind, logicalPath: String) -> [PathOverflowAction] {
        extensionHost.chrome.pathOverflowActions(for: resourceKind, logicalPath: logicalPath)
    }

    func pathSettingsSections(for resourceKind: ResourceKind, logicalPath: String) -> [PathSettingsSection] {
        extensionHost.chrome.pathSettingsSections(for: resourceKind, logicalPath: logicalPath)
    }

    func mentionEntities(query: String) -> [MentionEntity] {
        extensionHost.editor.mentionEntities(query: query)
    }

    func validatedLauncherCommands() throws -> [RegisteredLauncherCommand] {
        try extensionHost.commands.validatedCommands().map(Self.withHostPrefix)
    }

    func launcherCommands() -> [RegisteredLauncherCommand] {
        extensionHost.commands.allCommands().map(Self.withHostPrefix)
    }

    private static func withHostPrefix(_ registered: RegisteredLauncherCommand) -> RegisteredLauncherCommand {
        let hostID = registered.canonicalCommandID.hasPrefix("plugin.")
            ? registered.canonicalCommandID
            : "plugin.\(registered.canonicalCommandID)"
        return RegisteredLauncherCommand(
            moduleID: registered.moduleID,
            displayName: registered.displayName,
            canonicalCommandID: hostID,
            command: registered.command
        )
    }

    private static func stripHostPrefix(_ canonicalCommandID: String) -> String {
        canonicalCommandID.hasPrefix("plugin.")
            ? String(canonicalCommandID.dropFirst("plugin.".count))
            : canonicalCommandID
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
    ) async -> [CommandCompletion] {
        await extensionHost.commands.completeArgument(
            canonicalCommandID: Self.stripHostPrefix(canonicalCommandID),
            parameterID: parameterID,
            query: query,
            dependencyValues: dependencyValues
        )
    }

    func dynamicParameters(
        for canonicalCommandID: String,
        selectorParameterID: String,
        selectorValue: CommandValue
    ) async -> DynamicParameterGroup {
        await extensionHost.commands.dynamicParameters(
            for: Self.stripHostPrefix(canonicalCommandID),
            selectorParameterID: selectorParameterID,
            selectorValue: selectorValue
        )
    }

    func displayTitle(
        for canonicalCommandID: String,
        parameterID: String,
        value: CommandValue
    ) -> String? {
        extensionHost.commands.displayTitle(
            for: Self.stripHostPrefix(canonicalCommandID),
            parameterID: parameterID,
            value: value
        )
    }

    func makeMountEditorView(
        for moduleID: String,
        binding: MountBinding?,
        suggestedMountPath: String?,
        onSave: @escaping @MainActor (MountBinding) throws -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) -> AnyView? {
        extensionHost.virtualMounts.makeMountEditor(
            for: moduleID,
            binding: binding,
            suggestedMountPath: suggestedMountPath,
            onSave: onSave,
            onCancel: onCancel
        )
    }

    func displayName(for moduleID: String) -> String {
        if let descriptor = compiledDescriptors.first(where: { $0.id == moduleID }) {
            return descriptor.displayName
        }
        return moduleID.capitalized
    }

    var activeGroupID: String? { store?.groupID?.uuidString }

    var selectedLogicalPath: String? {
        if let commandContext { return commandContext.logicalPath }
        return activeSceneRouter?.selectedLogicalPath()
    }

    func mountPoints(for moduleID: String) -> [MountPoint] {
        mountPoints.filter { $0.moduleID == moduleID }
    }

    func mountBindings(for moduleID: String) -> [MountBinding] {
        mounts.filter { $0.moduleID == moduleID }
    }

    func canonicalMountPath(_ path: String, relativeTo: String?) throws -> String {
        try canonicalPluginMountPath(path: path, relativeTo: relativeTo)
    }

    func propertyValue(_ observation: PropertyObservation) -> String? {
        if observation.provider == .history, observation.propertyType == .entityMember {
            guard case .entityMember(_, let label) = PropertySchema.parseValue(observation.raw, as: .entityMember) else { return nil }
            return label
        }
        return observation.raw
    }

    func updatePluginPane(paneID: UUID, title: String?) {
        let router = sceneRegistry.allEntries.first(where: { $0.ownsPane(paneID) }) ?? sceneRegistry.activeEntry
        router?.updatePluginPane(paneID, title)
    }

    func updatePluginPanePayload(paneID: UUID, payloadJSON: String) {
        let router = sceneRegistry.allEntries.first(where: { $0.ownsPane(paneID) }) ?? sceneRegistry.activeEntry
        router?.updatePluginPanePayload(paneID, payloadJSON)
    }

    func closePluginPane(paneID: UUID) {
        let router = sceneRegistry.allEntries.first(where: { $0.ownsPane(paneID) }) ?? sceneRegistry.activeEntry
        router?.closePluginPane(paneID)
    }

    var groupMembers: [GroupMember] {
        (store?.roster?.members ?? []).map {
            GroupMember(
                id: $0.id.uuidString.lowercased(),
                name: $0.name,
                detail: $0.detail,
                active: $0.active,
                hidden: $0.hidden
            )
        }
    }

    func upsertGroupMember(stableKey: String, name: String, detail: String?) throws -> GroupMember {
        guard let store else { throw WorkspaceError.Save }
        let person = try store.notes.upsertVirtualMember(
            stableKey: stableKey,
            name: name,
            detail: detail
        )
        try? store.reload()
        store.notes.nudgeSync()
        objectWillChange.send()
        return GroupMember(
            id: person.id.lowercased(),
            name: person.name,
            detail: person.detail,
            active: person.active,
            hidden: person.hidden
        )
    }

    func removeGroupMember(id: String) throws {
        guard let store else { throw WorkspaceError.Save }
        try store.notes.removeMember(personId: id)
        try? store.reload()
        store.notes.nudgeSync()
        objectWillChange.send()
    }

    func editorDecorations(for logicalPath: String) -> [EditorDecoration] {
        let canonical = CanonicalLogicalPath(logicalPath).rawValue
        return extensionHost.editor.decorations(for: canonical) {
            max(self.documentRevision(for: canonical), self.blockHostRevision)
        }
    }

    func handleEditorDecorationTap(
        moduleID: String,
        decorationID: String,
        logicalPath: String,
        origin: EditorOrigin
    ) {
        extensionHost.editor.onDecorationTapped(
            moduleID: moduleID,
            decorationID: decorationID,
            logicalPath: logicalPath,
            origin: origin
        )
    }

    func editorSelectionActions(for selection: SpitiExtensionPoints.EditorSelection) -> [EditorSelectionAction] {
        extensionHost.editor.selectionActions(for: selection)
    }

    func editorAnnotationCard(
        for key: ScopedID,
        logicalPath: String,
        isFocused: Bool,
        onDismiss: @escaping @MainActor () -> Void
    ) -> AnyView? {
        extensionHost.editor.annotationCard(
            moduleID: key.moduleID,
            decorationID: key.id,
            logicalPath: logicalPath,
            isFocused: isFocused,
            onDismiss: onDismiss
        )
    }

    func editorOverlayView(
        for overlay: EditorOverlay,
        onDismiss: @escaping @MainActor () -> Void
    ) -> AnyView? {
        extensionHost.editor.overlayView(for: overlay, onDismiss: onDismiss)
    }

    func bumpBlockHostRevision() {
        blockHostRevision &+= 1
        blockHostInvalidatedSubject.send()
        invalidateEditorDecorations(for: nil)
        invalidateAnchoredBlocks(for: nil)
    }

    func invalidateEditorDecorations(for logicalPath: String?) {
        let canonical = logicalPath.map { CanonicalLogicalPath($0).rawValue }
        editorDecorationsCache.invalidate(for: canonical)
        if let logicalPath {
            invalidateEditorToolbar(for: CanonicalLogicalPath(logicalPath))
        } else {
            invalidateActiveEditorToolbars()
        }
    }

    func notifyScopedNoteDataMutation(logicalPath: String, pluginID: String?) {
        let canonical = CanonicalLogicalPath(logicalPath)
        recordScopedNoteDataChange(logicalPath: canonical.rawValue, pluginID: pluginID)
        editorDecorationsCache.invalidate(for: canonical.rawValue)
        invalidateEditorToolbar(for: canonical)
    }

    func recordScopedNoteDataChange(logicalPath: String, pluginID: String?) {
        let canonical = CanonicalLogicalPath(logicalPath)
        let dataRev = allocateRevision()
        noteDataRevisionsByLogicalPath[canonical] = dataRev
        noteDataChangeSubject.send(NoteDataChange(
            logicalPath: canonical.rawValue,
            moduleID: pluginID,
            revision: dataRev
        ))
    }

    func emitWildcardNoteDataChange(pluginID: String? = nil) {
        let dataRev = allocateRevision()
        noteDataRevisionsByLogicalPath.removeAll()
        wildcardNoteDataRevision = dataRev
        noteDataChangeSubject.send(NoteDataChange(
            logicalPath: nil,
            moduleID: pluginID,
            revision: dataRev
        ))
        editorDecorationsCache.invalidate(for: nil)
        invalidateAnchoredBlocks(for: nil)
        invalidateActiveEditorToolbars()
    }

    func recordNoteContentChanges(logicalPaths: [String], invalidateEditorPresentations: Bool = false) {
        var seen = Set<CanonicalLogicalPath>()
        for logicalPath in logicalPaths {
            let canonical = CanonicalLogicalPath(logicalPath)
            guard seen.insert(canonical).inserted else { continue }
            noteContentRevisionsByLogicalPath[canonical] = allocateRevision()
            noteContentChangeSubject.send(canonical.rawValue)
            if invalidateEditorPresentations {
                editorDecorationsCache.invalidate(for: canonical.rawValue)
                invalidateAnchoredBlocks(for: canonical.rawValue)
                invalidateEditorToolbar(for: canonical)
            } else {
                editorDecorationsCache.clearEntry(for: canonical.rawValue)
                anchoredBlocksCache.clearEntry(for: canonical.rawValue)
            }
        }
    }

    func recordWildcardNoteContentChange(invalidateEditorPresentations: Bool = false) {
        noteContentRevisionsByLogicalPath.removeAll()
        wildcardNoteContentRevision = allocateRevision()
        noteContentChangeSubject.send(nil)
        if invalidateEditorPresentations {
            editorDecorationsCache.invalidate(for: nil)
            invalidateAnchoredBlocks(for: nil)
            invalidateActiveEditorToolbars()
        } else {
            editorDecorationsCache.clearEntries()
            anchoredBlocksCache.clearEntries()
        }
    }

    var hostStore: WorkspaceStore? { store }
}
