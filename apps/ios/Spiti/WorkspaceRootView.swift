import Combine
import SpitiPluginKit
import SwiftUI

struct WorkspaceRootView: View {
    @Environment(\.openURL) var openURL
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation
    let switchGroup: (JoinedGroupEntry) async throws -> Void
    let openSettings: () -> Void
    let closeSettingsForNavigation: (() -> Void)?
    var openAddDevice: (() -> Void)? = nil
    var openGroupInNewWindow: ((JoinedGroupEntry) -> Void)? = nil
    var windowSceneID: String? = nil
    var onActiveLayoutChanged: ((WorkspaceLayoutID) -> Void)? = nil
    var tryFocusOtherWindowOwningLayout: ((WorkspaceLayoutID) -> Bool)? = nil
    @Binding var pendingDeepLink: SpitiNoteDeepLink?
    var onDeepLinkNoteMissing: (() -> Void)? = nil
    let onOpenOwnedURI: ((WorkspaceOwnedURI, OpenDisposition?, Bool) async -> CommandDispatchResult)?
    var showsSidebar: Bool = true
    var initialDetachedTarget: DetachedWindowTarget? = nil
    var onDetachedTitleChange: ((String) -> Void)? = nil
    @State var commandBridge = WorkspaceSceneCommandBridge()
    @State var sceneNavigationBox = PluginNavigationBox()
    @State var compactNavigationBox = PluginNavigationBox()
    @State var presentedPluginSheet: IdentifiedPluginSheet?
    @State var activeEditorTarget = ActiveEditorTarget()
    @State var editorCapabilitiesRevision: Int = 0

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        joinedGroups: [JoinedGroupEntry],
        activeGroupLocation: WorkspaceLocation,
        switchGroup: @escaping (JoinedGroupEntry) async throws -> Void,
        openSettings: @escaping () -> Void,
        closeSettingsForNavigation: (() -> Void)? = nil,
        openAddDevice: (() -> Void)? = nil,
        openGroupInNewWindow: ((JoinedGroupEntry) -> Void)? = nil,
        windowSceneID: String? = nil,
        onActiveLayoutChanged: ((WorkspaceLayoutID) -> Void)? = nil,
        tryFocusOtherWindowOwningLayout: ((WorkspaceLayoutID) -> Bool)? = nil,
        pendingDeepLink: Binding<SpitiNoteDeepLink?> = .constant(nil),
        onDeepLinkNoteMissing: (() -> Void)? = nil,
        onOpenOwnedURI: ((WorkspaceOwnedURI, OpenDisposition?, Bool) async -> CommandDispatchResult)? = nil,
        showsSidebar: Bool = true,
        initialDetachedTarget: DetachedWindowTarget? = nil,
        onDetachedTitleChange: ((String) -> Void)? = nil
    ) {
        self.store = store
        self.sync = sync
        self.joinedGroups = joinedGroups
        self.activeGroupLocation = activeGroupLocation
        self.switchGroup = switchGroup
        self.openSettings = openSettings
        self.closeSettingsForNavigation = closeSettingsForNavigation
        self.openAddDevice = openAddDevice
        self.openGroupInNewWindow = openGroupInNewWindow
        self.windowSceneID = windowSceneID
        self.onActiveLayoutChanged = onActiveLayoutChanged
        self.tryFocusOtherWindowOwningLayout = tryFocusOtherWindowOwningLayout
        self._pendingDeepLink = pendingDeepLink
        self.onDeepLinkNoteMissing = onDeepLinkNoteMissing
        self.onOpenOwnedURI = onOpenOwnedURI
        self.showsSidebar = showsSidebar
        self.initialDetachedTarget = initialDetachedTarget
        self.onDetachedTitleChange = onDetachedTitleChange
        let pool = WorkspaceWebViewPool()
        #if targetEnvironment(macCatalyst)
        let detachedTarget = initialDetachedTarget
        let initialController = Self.makeInitialLayoutController(
            store: store,
            pool: pool,
            initialDetachedTarget: detachedTarget
        )
        let initialSelection = initialController.activeSelection
        self._webViewPool = StateObject(wrappedValue: pool)
        self._layoutController = StateObject(wrappedValue: initialController)
        self._sidebarSelection = State(initialValue: initialSelection)
        #else
        let layoutStore = store.layoutStore
        let initialLayoutID = layoutStore.loadActiveLayoutID()
        let resolvedInitialLayoutID = store.layouts.contains(where: { $0.id == initialLayoutID })
            ? initialLayoutID
            : .default
        self._webViewPool = StateObject(wrappedValue: pool)
        self._layoutController = StateObject(
            wrappedValue: WorkspaceLayoutController(
                layoutStore: layoutStore,
                initialLayoutID: resolvedInitialLayoutID
            )
        )
        #endif
    }

    #if targetEnvironment(macCatalyst)
    private static func makeInitialLayoutController(
        store: WorkspaceStore,
        pool: WorkspaceWebViewPool,
        initialDetachedTarget: DetachedWindowTarget?
    ) -> WorkspaceLayoutController {
        let controller: WorkspaceLayoutController
        if let detached = initialDetachedTarget {
            controller = WorkspaceLayoutController(
                layoutStore: nil,
                initialSelection: detached.resolvedSidebarSelection,
                initialWebTitle: detached.webTitle,
                initialAutoFocus: detached.autoFocus
            )
        } else {
            let persistedLayoutID = store.layoutStore.loadActiveLayoutID()
            let resolvedInitialLayoutID = store.layouts.contains(where: { $0.id == persistedLayoutID })
                ? persistedLayoutID
                : .default
            controller = WorkspaceLayoutController(
                layoutStore: store.layoutStore,
                initialLayoutID: resolvedInitialLayoutID
            )
        }
        controller.onPanesClosed = { [weak pool, weak store] ids in
            pool?.evict(paneIDs: ids)
            store?.pluginHost.notifyPanesClosed(ids)
        }
        controller.onDuplicatePluginPaneForSplit = { [weak store] paneID, descriptor in
            store?.pluginHost.duplicateDescriptorForSplit(sourcePaneID: paneID, descriptor: descriptor)
        }
        return controller
    }
    #endif

    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    #if targetEnvironment(macCatalyst)
    @Environment(\.openWindow) var openWindow
    #endif

    @StateObject var webViewPool: WorkspaceWebViewPool
    @StateObject var layoutController: WorkspaceLayoutController
    @State var iosRootWebPaneID = UUID()
    @State var macPaneFrames: [UUID: CGRect] = [:]
    @State var macSplitContainerSize: CGSize = .zero

    @State var layoutEditorPresentation: LayoutEditorPresentation? = nil
    @State var pendingLayoutEditorCompletion: (@MainActor (WorkspaceLayoutDefinition?) -> Void)? = nil
    @State var pendingPluginSheetDismiss: (@MainActor () -> Void)? = nil
    @State var pendingDeleteLayoutID: WorkspaceLayoutID? = nil
    @State var showingTreeSheet = false
    @State var confirmingResetAllHotkeys = false
    @State var compactSidebarFocusPath: String? = nil
    @State var compactNavPath: [WorkspaceDestination] = []
    @State var splitDetailNavPath: [WorkspaceDestination] = []
    @State var sidebarSelection: WorkspaceSidebarSelection? = nil
    @State var sidebarHistory: [WorkspaceHistoryEntry] = []
    @State var sidebarHistoryIndex = 0
    @State var isNavigatingSidebarHistory = false
    @State var pendingAutoFocusPath: String?
    @State var launcherSession = LauncherSessionController()
    var isLauncherOpen: Bool { launcherSession.isOpen }
    @State var pendingLauncherAction: (@MainActor () -> Void)? = nil
    @State var commandPaletteToast: String? = nil
    @State var commandPaletteToastTask: Task<Void, Never>? = nil
    @State var commandPalettePageSettingsPath: String? = nil
    @State var canInsertDocumentBlockInScene = false
    @State var documentBlockRequests = PassthroughSubject<DocumentBlockRequest, Never>()
    @State var drawerPathSettingsTarget: SettingsPathTarget? = nil
    @State var commandPaletteDeletePath: String? = nil
    @State var commandPaletteAlertMessage: String? = nil
    @State var newContactTarget: CreationDirectoryTarget? = nil
    @State var pendingContactPickerDirectory: String? = nil
    @State var pendingContactPickerCompletion: (@MainActor (CreatedNoteResult?) -> Void)? = nil
    @State var pendingContactPickerDisposition: OpenDisposition? = nil
    @State var pendingContactPickerSourcePaneID: UUID? = nil
    @State var showingWorkspaceContactPicker = false
    @State var newViewTarget: CreationDirectoryTarget? = nil
    @State var newViewErrorMessage: String? = nil
    @State var pendingTemplateLaunch: PendingTemplateLaunch? = nil
    @State var searchQuery = ""
    @State var searchSelectedTags: Set<String> = []
    @State var pendingSearchFocus = false

    var body: some View {
        let capabilities = commandMenuCapabilities
        let _ = editorCapabilitiesRevision
        let resolvedSceneID = ActiveSceneTracker.registrationID(for: windowSceneID)
        let _ = {
            launcherSession.captureInvocationSnapshot = {
                capturePipelineContext(.interactive())
            }
            activeEditorTarget.onStateChanged = {
                editorCapabilitiesRevision &+= 1
            }
            commandBridge.dispatchHandler = { target, input in
                await dispatchCommandTargetAsync(target, input: input)
            }
            commandBridge.dismissLauncherHandler = {
                launcherSession.dismiss()
            }
            commandBridge.catalogHandler = { target in
                makeCommandDispatcher().catalog.resolveCatalogInfo(for: target)
            }
            commandBridge.commandPluginHost = store.pluginHost
            let sceneOpenPath: (String, PluginOpenDisposition?) -> Void = { logicalPath, disposition in
                openPluginLogicalPath(logicalPath, disposition: disposition)
            }
            let sceneOpenURL: (URL) -> Void = { url in
                openPluginExternalURL(url)
            }
            let sceneOpenPluginTarget: (PluginNavigationTarget, PluginOpenDisposition?, Bool) -> String? = { target, disposition, revealIfOpen in
                openPluginTarget(target, disposition: disposition, revealIfOpen: revealIfOpen)
            }
            commandBridge.onOpenPluginPath = sceneOpenPath
            commandBridge.onOpenPluginURL = sceneOpenURL
            commandBridge.onOpenPluginTarget = sceneOpenPluginTarget
            commandBridge.onUpdatePluginPane = { paneID, title, payloadJSON in
                #if targetEnvironment(macCatalyst)
                layoutController.updatePluginPane(id: paneID, title: title, payloadJSON: payloadJSON)
                #endif
            }
            commandBridge.onOwnsPane = { paneID in
                #if targetEnvironment(macCatalyst)
                layoutController.tabs.contains { $0.root.pane(id: paneID) != nil }
                #else
                false
                #endif
            }
            commandBridge.onSelectedLogicalPath = {
                currentSelectedLogicalPath()
            }
            commandBridge.onPresentPluginSheet = { sheet in
                let previous = pendingPluginSheetDismiss
                pendingPluginSheetDismiss = sheet.onDismiss
                presentedPluginSheet = sheet
                previous?()
            }
            commandBridge.onDismissPluginSheet = {
                presentedPluginSheet = nil
                let dismiss = pendingPluginSheetDismiss
                pendingPluginSheetDismiss = nil
                dismiss?()
            }
            sceneNavigationBox.onOpenPath = sceneOpenPath
            sceneNavigationBox.onOpenURL = sceneOpenURL
            sceneNavigationBox.onOpenPluginTarget = sceneOpenPluginTarget
            compactNavigationBox.onOpenPath = { logicalPath, _ in
                switch store.resolveTarget(forLogicalPath: logicalPath) {
                case .root:
                    if let startPath = store.resolvedStartPageStoragePath {
                        compactNavPath.append(.file(path: startPath, autoFocus: false))
                    }
                case .virtualPlugin(let path):
                    compactNavPath.append(.file(path: path, autoFocus: false))
                case .note(let storagePath, _):
                    compactNavPath.append(.file(path: storagePath, autoFocus: false))
                case .folder, .missing, .storageCollision, .invalidPath:
                    break
                }
            }
            compactNavigationBox.onOpenURL = sceneOpenURL
            compactNavigationBox.onOpenPluginTarget = sceneOpenPluginTarget
        }()

        let layoutWorkspace = Group {
            #if DEBUG && targetEnvironment(simulator)
            let _ = IdleRenderReview.record("workspace")
            #endif
            if usesSidebarNavigation {
                WorkspaceSplitView(
                    store: store,
                    sync: sync,
                    joinedGroups: joinedGroups,
                    activeGroupLocation: activeGroupLocation,
                    selection: macSyncedSelectionBinding,
                    detailNavPath: $splitDetailNavPath,
                    pendingAutoFocusPath: $pendingAutoFocusPath,
                    searchQuery: $searchQuery,
                    searchSelectedTags: $searchSelectedTags,
                    pendingSearchFocus: $pendingSearchFocus,
                    onShowSettings: openSettings,
                    onShowSearch: openSearch(tag:focusField:),
                    onOpenLauncher: {
                        launcherSession.open()
                    },
                    onOpenEntry: { _ = openEntry($0) },
                    onCreateNote: { createNewNote(inDirectory: $0) },
                    onCreateContact: presentNewContact(inDirectory:),
                    onCreateView: presentNewView(inDirectory:),
                    onRunPinnedCommand: { resolved, notePath, paneID in
                        makeCommandDispatcher().executePinnedCommand(resolved, contextNotePath: notePath, sourcePaneID: paneID)
                    },
                    onSelectHistoryTarget: navigateSidebar(to:),
                    canGoBack: canGoBack,
                    canGoForward: canGoForward,
                    onGoBack: { _ = goBackInSidebar() },
                    onGoForward: { _ = goForwardInSidebar() },
                    layoutController: macLayoutController,
                    onPaneFramesChange: { macPaneFrames = $0 },
                    onSplitContainerSizeChange: { macSplitContainerSize = $0 },
                    showsSidebar: showsSidebar,
                    windowSceneID: windowSceneID,
                    iosWebPaneID: iosRootWebPaneID,
                    onOpenInNewWindow: macOpenInNewWindowHandler,
                    activeLayoutID: layoutController.activeLayoutID,
                    onSelectLayout: { selectLayout($0) },
                    onCreateLayout: { presentNewLayoutSheet(initialRootPath: nil) },
                    onEditLayout: { layoutEditorPresentation = LayoutEditorPresentation(existingLayout: $0, initialRootPath: nil) },
                    onAddRootToLayout: { rootPath, layoutID in
                        try? store.addRootPath(rootPath, to: layoutID)
                    },
                    onOpenFolderInNewLayout: { rootPath in
                        presentNewLayoutSheet(initialRootPath: rootPath)
                    }
                )
                .environment(\.workspaceWebViewPool, webViewPool)
                .environment(\.documentBlockRequests, documentBlockRequests)
                .environment(\.activeEditorTarget, activeEditorTarget)
                .environment(\.activeWorkspaceLayoutID, layoutController.activeLayoutID)
                .environment(\.workspaceWindowSceneID, windowSceneID)
            } else {
                ZStack {
                    compactUnifiedView
                        .environment(\.workspaceWebViewPool, webViewPool)
                        .environment(\.documentBlockRequests, documentBlockRequests)
                        .environment(\.activeEditorTarget, activeEditorTarget)
                        .environment(\.activeWorkspaceLayoutID, layoutController.activeLayoutID)
                        .environment(\.workspaceWindowSceneID, windowSceneID)
                        .environment(\.workspaceRunPinnedCommand, { resolved, notePath in
                            makeCommandDispatcher().executePinnedCommand(resolved, contextNotePath: notePath)
                        })
                        .environment(\.workspacePullDownQuickOpen, {
                            guard !showingTreeSheet,
                                  !isLauncherOpen,
                                  sidebarSelection != .search,
                                  compactNavPath.last != .search else { return }
                            launcherSession.open()
                        })
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 20, coordinateSpace: .global)
                                .onEnded { value in
                                    guard !showingTreeSheet,
                                          isAtCompactRoot,
                                          value.startLocation.x < 28,
                                          value.translation.width > 64,
                                          abs(value.translation.width) > abs(value.translation.height) * 1.4 else {
                                        return
                                    }
                                    showingTreeSheet = true
                                }
                        )

                    WorkspaceSidebarDrawerOverlay(
                        isPresented: $showingTreeSheet,
                        store: store,
                        download: sync.download,
                        fallbackGroupName: store.groupName,
                        currentSelection: compactDrawerSelection,
                        onSelectDestination: { destination in
                            let current = compactDrawerSelection
                            showingTreeSheet = false
                            if destination == current {
                                return
                            }
                            compactNavPath = []
                            navigateSidebar(to: destination)
                        },
                        onCreateNote: { directory in
                            createNewNote(inDirectory: directory)
                        },
                        onCreateContact: { directory in
                            presentNewContact(inDirectory: directory)
                        },
                        onCreateView: { directory in
                            presentNewView(inDirectory: directory)
                        },
                        onRunPinnedCommand: { resolved, notePath in
                            makeCommandDispatcher().executePinnedCommand(resolved, contextNotePath: notePath)
                        },
                        onOpenAppearance: { path, title in
                            drawerPathSettingsTarget = LayeredSettingsResolver.target(
                                forNotePath: path,
                                title: title,
                                in: store.pathCatalog
                            )
                        },
                        onOpenLauncher: {
                            launcherSession.open()
                        },
                        onOpenSettings: {
                            showingTreeSheet = false
                            openSettings()
                        },
                        activeLayoutID: layoutController.activeLayoutID,
                        onCreateLayout: {
                            showingTreeSheet = false
                            presentNewLayoutSheet(initialRootPath: nil)
                        },
                        onEditLayout: { layout in
                            showingTreeSheet = false
                            layoutEditorPresentation = LayoutEditorPresentation(existingLayout: layout, initialRootPath: nil)
                        },
                        onSwitchToDefaultLayout: {
                            selectLayout(.default)
                        }
                    )
                }
            }
        }
        .sheet(item: $layoutEditorPresentation, onDismiss: {
            let pending = pendingLayoutEditorCompletion
            pendingLayoutEditorCompletion = nil
            pending?(nil)
        }) { presentation in
            let initialRootNode: WorkspaceSidebarNode? = presentation.initialRootPath.flatMap { rootPath in
                WorkspaceSidebarTree.node(forLogicalPath: rootPath, in: store.sidebarTree)
            }
            let initialName: String? = presentation.initialRootPath.map { rootPath in
                initialRootNode?.title
                    ?? WorkspacePath.displayName(forDirectory: CanonicalLogicalPath(rootPath).relativeDirectoryPath)
            }
            let initialRoots: [String] = presentation.initialRootPath.map { [$0] } ?? []
            LayoutEditorSheet(
                existingLayout: presentation.existingLayout,
                initialName: initialName,
                initialRootPaths: initialRoots,
                nextOrder: store.nextCustomLayoutOrder,
                sidebarTree: store.sidebarTree,
                folderIconImage: { store.folderIconImage(forDirectory: $0) },
                noteIconImage: { store.noteIconImage(forPath: $0, frontmatterIcon: $1) },
                onSave: { definition in
                    saveLayoutDefinition(definition, switchAfterCreate: presentation.existingLayout == nil)
                    let pending = pendingLayoutEditorCompletion
                    pendingLayoutEditorCompletion = nil
                    pending?(definition)
                },
                onDelete: presentation.existingLayout.map { _ in
                    { id in
                        performDeleteLayout(id: id)
                        let pending = pendingLayoutEditorCompletion
                        pendingLayoutEditorCompletion = nil
                        pending?(nil)
                    }
                }
            )
        }
        .confirmationDialog(
            "Delete Current Layout?",
            isPresented: Binding(
                get: { pendingDeleteLayoutID != nil },
                set: { if !$0 { pendingDeleteLayoutID = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Layout", role: .destructive) {
                if let id = pendingDeleteLayoutID {
                    pendingDeleteLayoutID = nil
                    performDeleteLayout(id: id)
                }
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteLayoutID = nil
            }
        } message: {
            Text("Closes its saved tabs and panes on this device and removes this layout.")
        }
        .onAppear {
            KeymapStore.shared.syncDynamicLayoutCommands(store.layouts)
            onActiveLayoutChanged?(layoutController.activeLayoutID)
        }
        .onChange(of: store.layouts) { _, updated in
            KeymapStore.shared.syncDynamicLayoutCommands(updated)
            if !updated.contains(where: { $0.id == layoutController.activeLayoutID }) {
                _ = layoutController.deleteLayout(id: layoutController.activeLayoutID)
                onActiveLayoutChanged?(layoutController.activeLayoutID)
                sidebarSelection = layoutController.activeSelection
            }
        }
        .onChange(of: showingTreeSheet) { _, presented in
            if !presented {
                compactSidebarFocusPath = nil
            }
        }
        .onChange(of: sidebarSelection) { _, newValue in
            guard let newValue else { return }
            recordSidebarHistoryIfNeeded(newValue)
        }
        #if targetEnvironment(macCatalyst)
        .onChange(of: layoutController.activeSelection) { _, next in
            if sidebarSelection != next {
                sidebarSelection = next
            }
            publishDetachedTitleIfNeeded()
        }
        .onChange(of: layoutController.activePane.webTitle) { _, _ in
            publishDetachedTitleIfNeeded()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                layoutController.flushAllPanes()
                layoutController.persistImmediately()
            } else {
                openPendingWhatsNewTabIfNeeded()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .spitiFlushBeforeRestart)) { _ in
            layoutController.flushAllPanes()
            layoutController.persistImmediately()
        }
        .onReceive(MacRestartCoordinator.shared.$pendingWhatsNewMarkdown) { markdown in
            guard markdown != nil, scenePhase == .active else { return }
            openPendingWhatsNewTabIfNeeded()
        }
        .onReceive(EditorPreferencesStore.shared.$toolbarPlacement.dropFirst()) { _ in
            editorCapabilitiesRevision &+= 1
        }
        .task {
            guard ProcessInfo.isBenchmarkIsolated && LauncherPerfProbe.shared.isEnabled else { return }
            try? await Task.sleep(for: .milliseconds(800))
            if !launcherSession.isOpen {
                launcherSession.open()
            }
        }
        #endif
        .onChange(of: usesSidebarNavigation) { _, isSidebar in
            if isSidebar {
                splitDetailNavPath = compactNavPath
            } else {
                compactNavPath = splitDetailNavPath
            }
        }
        .onPreferenceChange(CanInsertDocumentBlock.self) { canInsertDocumentBlockInScene = $0 }
        .onChange(of: compactNavPath) { oldPath, newPath in
            let remainingWebIDs = Set(newPath.compactMap { destination -> UUID? in
                if case .web(let id, _) = destination { return id }
                return nil
            })
            let poppedWebIDs = oldPath.compactMap { destination -> UUID? in
                if case .web(let id, _) = destination, !remainingWebIDs.contains(id) { return id }
                return nil
            }
            if !poppedWebIDs.isEmpty {
                webViewPool.evict(paneIDs: poppedWebIDs)
            }
        }
        .onDisappear {
            #if targetEnvironment(macCatalyst)
            layoutController.flushAllPanes()
            layoutController.persistImmediately()
            #endif
            webViewPool.evictAll()
            let dismiss = pendingPluginSheetDismiss; pendingPluginSheetDismiss = nil; dismiss?()
            let layoutDone = pendingLayoutEditorCompletion; pendingLayoutEditorCompletion = nil; layoutDone?(nil)
            let contactDone = pendingContactPickerCompletion; pendingContactPickerCompletion = nil; contactDone?(nil)
            newContactTarget?.onComplete?(nil); newViewTarget?.onComplete?(nil)
            let registered = commandBridge.registeredSceneID ?? ActiveSceneTracker.registrationID(for: windowSceneID)
            WorkspaceCommandRouter.shared.unregister(sceneID: registered, token: commandBridge.commandToken)
            store.pluginHost.unregisterScene(sceneID: registered, token: commandBridge.pluginToken)
            commandBridge.registeredSceneID = nil
        }
        .onAppear {
            syncSceneRegistrations(sceneID: resolvedSceneID, capabilities: capabilities)
            #if targetEnvironment(macCatalyst)
            if initialDetachedTarget?.draft == nil {
                layoutController.sanitizeAgainstStore(store)
            }
            sidebarSelection = layoutController.activeSelection
            publishDetachedTitleIfNeeded()
            if scenePhase == .active {
                openPendingWhatsNewTabIfNeeded()
            }
            #endif
            consumePendingDeepLink()
        }
        .onChange(of: resolvedSceneID) { _, newSceneID in
            syncSceneRegistrations(sceneID: newSceneID, capabilities: capabilities)
        }
        .onChange(of: capabilities) { _, newCapabilities in
            syncSceneRegistrations(sceneID: resolvedSceneID, capabilities: newCapabilities)
        }
        .environment(\.pluginNavigation, sceneNavigationBox)
        .sheet(item: $presentedPluginSheet, onDismiss: {
            let dismiss = pendingPluginSheetDismiss
            pendingPluginSheetDismiss = nil
            dismiss?()
        }) { sheet in
            sheet.view
                .environment(\.pluginNavigation, sceneNavigationBox)
        }
        #if targetEnvironment(macCatalyst)
        .onChange(of: store.revisionTick) { _, _ in
            layoutController.reconcileDeletedNotes(against: store)
            if sidebarSelection != layoutController.activeSelection {
                sidebarSelection = layoutController.activeSelection
            }
            publishDetachedTitleIfNeeded()
        }
        #endif
        .onChange(of: pendingDeepLink) { _, _ in
            consumePendingDeepLink()
        }

        let presentedWorkspace = layoutWorkspace
            .sheet(isPresented: compactLauncherSheetBinding, onDismiss: {
                let action = pendingLauncherAction
                pendingLauncherAction = nil
                action?()
            }) {
                launcherContent()
            }
            .modifier(
                WorkspaceCreationSheetsModifier(
                    store: store,
                    activeNewNoteDirectory: activeNewNoteDirectory,
                    newContactTarget: $newContactTarget,
                    pendingContactPickerDirectory: $pendingContactPickerDirectory,
                    pendingContactPickerCompletion: $pendingContactPickerCompletion,
                    pendingContactPickerDisposition: $pendingContactPickerDisposition,
                    pendingContactPickerSourcePaneID: $pendingContactPickerSourcePaneID,
                    showingWorkspaceContactPicker: $showingWorkspaceContactPicker,
                    newViewTarget: $newViewTarget,
                    newViewErrorMessage: $newViewErrorMessage,
                    pendingTemplateLaunch: $pendingTemplateLaunch,
                    onFinishTemplateLaunch: { launch, values in
                        _ = finishTemplateLaunch(launch, variableValues: values)
                    },
                    onOpenEntry: { path, disposition, sourcePaneID in
                        openEntry(path, disposition: disposition, sourcePaneID: sourcePaneID)
                    }
                )
            )
            .sheet(isPresented: Binding(
                get: { drawerPathSettingsTarget != nil },
                set: { if !$0 { drawerPathSettingsTarget = nil } }
            )) {
                if let target = drawerPathSettingsTarget {
                    PathSettingsSheet(
                        store: store,
                        sync: sync,
                        target: target,
                        contributedSections: PathSettingsSectionItem.noteSections(store: store, sync: sync, target: target)
                    )
                }
            }
            .sheet(isPresented: commandPalettePageSettingsBinding) {
                if let path = commandPalettePageSettingsPath {
                    commandPalettePageSettings(for: path)
                        .environment(\.activeWorkspaceLayoutID, layoutController.activeLayoutID)
                }
            }

        return presentedWorkspace
            .confirmationDialog(
                "Delete this note?",
                isPresented: Binding(
                    get: { commandPaletteDeletePath != nil },
                    set: { if !$0 { commandPaletteDeletePath = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("Delete Note", role: .destructive) {
                    guard let path = commandPaletteDeletePath else { return }
                    commandPaletteDeletePath = nil
                    do {
                        try store.softDelete(path)
                        #if targetEnvironment(macCatalyst)
                        layoutController.handleDeletedNotes([path])
                        #endif
                        if case .file(let detailPath, _, _) = splitDetailNavPath.last,
                           detailPath.caseInsensitiveCompare(path) == .orderedSame {
                            splitDetailNavPath.removeLast()
                        }
                        if case .note(let activePath) = sidebarSelection,
                           activePath.caseInsensitiveCompare(path) == .orderedSame {
                            sidebarSelection = store.defaultSelection
                        }
                        if !usesSidebarNavigation, !compactNavPath.isEmpty {
                            compactNavPath.removeLast()
                        }
                    } catch {
                        commandPaletteAlertMessage = error.localizedDescription
                    }
                }
            } message: {
                Text("Linked notes will stay in the workspace.")
            }
            .alert("Reset All Hotkeys?", isPresented: $confirmingResetAllHotkeys) {
                Button("Reset All", role: .destructive) {
                    KeymapStore.shared.resetAll()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("All customized keyboard shortcuts and navigation modifiers will be restored to their defaults.")
            }
            .alert(
                "Couldn’t run command",
                isPresented: Binding(
                    get: { commandPaletteAlertMessage != nil },
                    set: { if !$0 { commandPaletteAlertMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(commandPaletteAlertMessage ?? "")
            }
            .overlay {
                floatingPaletteOverlay
            }
            .overlay(alignment: .bottom) {
                if let toast = commandPaletteToast {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.accentColor)
                            .accessibilityHidden(true)
                        Text(toast)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color(uiColor: .secondarySystemBackground))
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(Color(uiColor: .separator).opacity(0.6), lineWidth: 0.5)
                            )
                            .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                    )
                    .padding(.bottom, 24)
                    .allowsHitTesting(false)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    .accessibilityIdentifier("command-palette-toast")
                }
            }
    }

    private var commandPalettePageSettingsBinding: Binding<Bool> {
        Binding(
            get: { commandPalettePageSettingsPath != nil },
            set: { if !$0 { commandPalettePageSettingsPath = nil } }
        )
    }

    private func commandPalettePageSettings(for path: String) -> PathSettingsSheet {
        let shellTarget = PathActionPolicy.target(for: path, in: store)
        let capabilities = PathActionPolicy.capabilities(for: shellTarget, in: store)
        switch shellTarget {
        case .virtualPlugin(let resolvedPath, let resourceKind, let available):
            let title = WorkspacePath.displayName(for: resolvedPath)
            let target = SettingsPathTarget(
                scopePath: LayeredSettingsResolver.normalizePath(resolvedPath),
                isDirectory: true,
                displayTitle: title
            )
            let pluginSections = available
                ? store.pluginHost.pathSettingsSections(for: resourceKind, logicalPath: resolvedPath)
                    .map { PathSettingsSectionItem(pluginSection: $0) }
                : []
            return PathSettingsSheet(
                store: store,
                sync: sync,
                target: target,
                notePath: nil,
                noteTitle: title,
                capabilities: capabilities,
                contributedSections: pluginSections
            )
        case .view(let viewPath, _):
            let title = store.view(at: viewPath)?.title ?? WorkspacePath.displayName(for: viewPath)
            let target = LayeredSettingsResolver.target(forNotePath: viewPath, title: title, in: store.pathCatalog)
            return PathSettingsSheet(
                store: store,
                sync: sync,
                target: target,
                notePath: viewPath,
                noteTitle: title,
                capabilities: capabilities,
                contributedSections: PathSettingsSectionItem.standaloneViewSections(
                    for: viewPath,
                    store: store,
                    sync: sync
                ),
                onRestoredVersion: {
                    commandPalettePageSettingsPath = nil
                }
            )
        case .note, .draft:
            let title = NoteSummary.explicitTitle(from: store.text(for: path))
                ?? WorkspacePath.displayName(for: path)
            let target = LayeredSettingsResolver.target(forNotePath: path, title: title, in: store.pathCatalog)
            return PathSettingsSheet(
                store: store,
                sync: sync,
                target: target,
                notePath: path,
                noteTitle: title,
                capabilities: capabilities,
                contributedSections: PathSettingsSectionItem.noteSections(store: store, sync: sync, target: target),
                onRestoredVersion: {
                    commandPalettePageSettingsPath = nil
                }
            )
        }
    }

    private var compactLauncherSheetBinding: Binding<Bool> {
        Binding(
            get: { !usesSidebarNavigation && launcherSession.isOpen },
            set: { isPresented in
                if !isPresented {
                    launcherSession.dismiss()
                }
            }
        )
    }

    private struct LauncherPresentationHost<Content: View>: View {
        @Bindable var session: LauncherSessionController
        let content: (Binding<LauncherPresentationState>) -> Content

        var body: some View {
            content($session.presentation)
        }
    }

    @ViewBuilder
    private var floatingPaletteOverlay: some View {
        if usesSidebarNavigation && isLauncherOpen {
            FloatingPaletteOverlay(
                idealWidth: 600,
                idealHeight: 480,
                onDismiss: { launcherSession.dismiss() }
            ) {
                launcherContent()
            }
        }
    }

    @ViewBuilder
    private func launcherContent() -> some View {
        LauncherPresentationHost(session: launcherSession) { presentationBinding in
            LauncherView(
                store: store,
                pinStore: store.launcherPins,
                historyStore: store.launcherHistory,
                activeFolder: activeQuickOpenFolder,
                layoutScope: activeLayoutScope,
                layoutName: activeLayoutDefinition.name,
                presentation: presentationBinding,
                onOpenNote: { path, disposition in
                    launcherSession.dismiss()
                    openEntry(path, disposition: disposition)
                },
                onCreateNote: { path, disposition in
                    launcherSession.dismiss()
                    if let normalized = WorkspacePath.normalize(path),
                       let existing = store.paths.first(where: { $0.caseInsensitiveCompare(normalized) == .orderedSame }) {
                        openEntry(existing, disposition: disposition)
                    } else if let draft = store.prepareNewNoteDraft(atPath: path) {
                        openNewDraft(draft, disposition: disposition)
                    }
                },
                onOpenURLAction: { action, disposition, completion in
                    WorkspaceNavigator.openResolvedURL(
                        action.target,
                        externally: action.operation == .openExternally || disposition == .externalApp,
                        openURL: openURL,
                        openBrowser: { url in
                            if usesSidebarNavigation {
                                openInAppBrowser(url: url, disposition: disposition)
                            } else {
                                pendingLauncherAction = { openInAppBrowser(url: url, disposition: disposition) }
                            }
                            return true
                        },
                        openPluginPane: { pane in
                            openPluginTarget(
                                pane.navigationTarget,
                                disposition: disposition?.pluginOpenDisposition,
                                revealIfOpen: false
                            )
                        },
                        completion: completion
                    )
                },
                globalCommandsProvider: {
                    makeCommandDispatcher().catalog.buildGlobalLauncherCommands()
                },
                scopedCommandsProvider: { scope in
                    makeCommandDispatcher().catalog.buildPathTargetCommands(
                        scope: scope,
                        activeNotePath: nil,
                        includeScopedCreation: true
                    )
                },
                resolveCommandForTarget: { target in
                    makeCommandDispatcher().catalog.resolveLauncherCommand(for: target)
                },
                onRunCommand: { command, typedTitle, disposition in
                    let keepsLauncherOpen: Bool = {
                        if case .launcherPreset = command.target { return true }
                        return store.commandCatalog.isParameterized(command.target)
                    }()
                    if usesSidebarNavigation {
                        if keepsLauncherOpen {
                            command.perform(typedTitle, disposition)
                        } else {
                            launcherSession.dismiss()
                            command.perform(typedTitle, disposition)
                        }
                    } else if keepsLauncherOpen {
                        command.perform(typedTitle, disposition)
                    } else {
                        pendingLauncherAction = {
                            command.perform(typedTitle, disposition)
                        }
                        launcherSession.dismiss()
                    }
                },
                onRunComposedCommand: { composition, disposition in
                    if usesSidebarNavigation {
                        launcherSession.dismiss()
                        makeCommandDispatcher().executeComposedPluginCommand(composition, disposition: disposition)
                    } else {
                        pendingLauncherAction = {
                            makeCommandDispatcher().executeComposedPluginCommand(composition, disposition: disposition)
                        }
                        launcherSession.dismiss()
                    }
                },
                onDismiss: { launcherSession.dismiss() }
            )
        }
    }

    @ViewBuilder
    private var compactUnifiedView: some View {
        let current = sidebarSelection ?? (store.defaultSelection)
        NavigationStack(path: $compactNavPath) {
            compactRootDestination(for: current)
                .navigationDestination(for: WorkspaceDestination.self) { destination in
                    WorkspaceDestinationRouter(
                        destination: destination,
                        store: store,
                        sync: sync,
                        searchQuery: $searchQuery,
                        searchSelectedTags: $searchSelectedTags,
                        pendingSearchFocus: $pendingSearchFocus,
                        onNavigate: { compactNavPath.append($0) },
                        onNavigateBack: {
                            if !compactNavPath.isEmpty { compactNavPath.removeLast() }
                        },
                        onJumpToHierarchy: handleJumpToHierarchy,
                        onOpenTagSearch: { tag in openSearch(tag: tag, focusField: false) },
                        onOpenTreeSheet: { showingTreeSheet = true },
                        onOpenPluginSettings: openSettings,
                        onViewCreated: { created in
                            compactNavPath = []
                            navigateSidebar(to: .note(path: created.id))
                        }
                    )
                }
        }
        .environment(\.workspaceOpenCompactSidebar) { focusPath in
            compactSidebarFocusPath = focusPath
            showingTreeSheet = true
        }
        .environment(\.pluginNavigation, compactNavigationBox)
    }

    @ViewBuilder
    private func compactRootDestination(for selection: WorkspaceSidebarSelection) -> some View {
        WorkspaceSelectionContentView(
            surface: .compactRoot,
            selection: selection,
            store: store,
            sync: sync,
            searchQuery: $searchQuery,
            searchSelectedTags: $searchSelectedTags,
            pendingSearchFocus: $pendingSearchFocus,
            layoutScope: activeLayoutScope,
            layoutName: activeLayoutDefinition.name,
            autoFocusPath: pendingAutoFocusPath,
            iosWebPaneID: iosRootWebPaneID,
            onOpenNewWebURL: { targetURL in
                compactNavPath.append(.web(id: UUID(), url: targetURL.absoluteString))
            },
            onNewBrowserTab: {
                openInAppBrowser(url: WorkspacePath.blankBrowserURL)
            },
            onNavigate: { compactNavPath.append($0) },
            onNavigateBack: { navigateSidebar(to: store.defaultSelection) },
            onJumpToHierarchy: handleJumpToHierarchy,
            onOpenTagSearch: { tag in openSearch(tag: tag, focusField: false) },
            onDraftCommitted: { createdPath in
                pendingAutoFocusPath = createdPath
                navigateSidebar(to: .note(path: createdPath))
            },
            onOpenPluginSettings: openSettings,
            onSelectSearchPath: { selectedPath in
                compactNavPath.append(.file(path: selectedPath, autoFocus: false))
            },
            onViewCreated: { created in
                compactNavPath = []
                navigateSidebar(to: .note(path: created.id))
            },
            onOpenTreeSheet: { showingTreeSheet = true }
        )
    }
}
