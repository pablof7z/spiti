import Combine
import SpitiDesignSystem
import SpitiExtensionPoints
import SpitiPlatform
import SwiftUI
import SpitiCore

struct WorkspaceRootView: View {
    @Environment(\.openURL) var openURL
    let store: WorkspaceStore
    let sync: WorkspaceSyncCoordinator
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation
    let switchGroup: (JoinedGroupEntry) async throws -> Void
    let openSettings: () -> Void
    let closeSettingsForNavigation: (() -> Void)?
    var openAddDevice: (() -> Void)? = nil
    var openGroupInNewWindow: ((JoinedGroupEntry) -> Void)? = nil
    var openLayoutInNewWindow: ((WorkspaceLayoutID) -> Void)? = nil
    var windowSceneID: String? = nil
    var initialLayoutID: WorkspaceLayoutID? = nil
    @Binding var pendingDeepLink: SpitiNoteDeepLink?
    var onDeepLinkNoteMissing: (() -> Void)? = nil
    let onOpenOwnedURI: ((WorkspaceOwnedURI, Disposition?, Bool) async -> CommandDispatchResult)?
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
        openLayoutInNewWindow: ((WorkspaceLayoutID) -> Void)? = nil,
        windowSceneID: String? = nil,
        initialLayoutID: WorkspaceLayoutID? = nil,
        pendingDeepLink: Binding<SpitiNoteDeepLink?> = .constant(nil),
        onDeepLinkNoteMissing: (() -> Void)? = nil,
        onOpenOwnedURI: ((WorkspaceOwnedURI, Disposition?, Bool) async -> CommandDispatchResult)? = nil,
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
        self.openLayoutInNewWindow = openLayoutInNewWindow
        self.windowSceneID = windowSceneID
        self.initialLayoutID = initialLayoutID
        self._pendingDeepLink = pendingDeepLink
        self.onDeepLinkNoteMissing = onDeepLinkNoteMissing
        self.onOpenOwnedURI = onOpenOwnedURI
        self.showsSidebar = showsSidebar
        self.initialDetachedTarget = initialDetachedTarget
        self.onDetachedTitleChange = onDetachedTitleChange
        #if targetEnvironment(macCatalyst)
        let detachedTarget = initialDetachedTarget
        let initialController = Self.makeInitialLayoutController(
            store: store,
            initialLayoutID: initialLayoutID,
            initialDetachedTarget: detachedTarget
        )
        let initialSelection = initialController.activeSelection
        self._layoutController = StateObject(wrappedValue: initialController)
        self._sidebarSelection = State(initialValue: initialSelection)
        #else
        let layoutStore = store.layoutStore
        let preferredLayoutID = initialLayoutID ?? layoutStore.loadActiveLayoutID()
        let resolvedInitialLayoutID = store.layouts.contains(where: { $0.id == preferredLayoutID })
            ? preferredLayoutID
            : .default
        let fallbackSelection = Self.fallbackSelection(for: resolvedInitialLayoutID, in: store)
        self._layoutController = StateObject(
            wrappedValue: WorkspaceLayoutController(
                layoutStore: layoutStore,
                initialLayoutID: resolvedInitialLayoutID,
                initialSelection: fallbackSelection
            )
        )
        #endif
    }

    #if targetEnvironment(macCatalyst)
    private static func makeInitialLayoutController(
        store: WorkspaceStore,
        initialLayoutID: WorkspaceLayoutID?,
        initialDetachedTarget: DetachedWindowTarget?
    ) -> WorkspaceLayoutController {
        let controller: WorkspaceLayoutController
        if let detached = initialDetachedTarget {
            controller = WorkspaceLayoutController(
                layoutStore: nil,
                initialSelection: detached.resolvedSidebarSelection,
                initialAutoFocus: detached.autoFocus
            )
        } else {
            let preferredLayoutID = initialLayoutID ?? store.layoutStore.loadActiveLayoutID()
            let resolvedInitialLayoutID = store.layouts.contains(where: { $0.id == preferredLayoutID })
                ? preferredLayoutID
                : .default
            let fallbackSelection = Self.fallbackSelection(for: resolvedInitialLayoutID, in: store)
            controller = WorkspaceLayoutController(
                layoutStore: store.layoutStore,
                initialLayoutID: resolvedInitialLayoutID,
                initialSelection: fallbackSelection
            )
        }
        controller.onPanesClosed = { [weak store] ids in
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

    @StateObject var layoutController: WorkspaceLayoutController
    @State var iosRootPluginPaneID = UUID()
    @State var macPaneFrames: [UUID: CGRect] = [:]
    @State var macSplitContainerSize: CGSize = .zero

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
    @State var pendingContactPickerDisposition: Disposition? = nil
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
            commandBridge.launcherSession = launcherSession
            commandBridge.catalogHandler = { target in
                makeCommandDispatcher().catalog.resolveCatalogInfo(for: target)
            }
            let sceneOpenPath: (String, Disposition?) -> Void = { logicalPath, disposition in
                openPluginLogicalPath(logicalPath, disposition: disposition)
            }
            let sceneOpenURL: (URL) -> Void = { url in
                openPluginExternalURL(url)
            }
            let sceneOpenPluginTarget: (ExtensionNavigationTarget, Disposition?, Bool) -> String? = { target, disposition, revealIfOpen in
                openPluginTarget(target, disposition: disposition, revealIfOpen: revealIfOpen)
            }
            commandBridge.onOpenPluginPath = sceneOpenPath
            commandBridge.onOpenPluginURL = sceneOpenURL
            commandBridge.onOpenSystemURL = { url in
                openURL(url)
            }
            commandBridge.onOpenPluginTarget = sceneOpenPluginTarget
            commandBridge.onOpenResolvedURI = { uri, disposition, dismissOverlays in
                await executeOpenResolvedURI(uri, disposition: disposition, dismissNavigationOverlays: dismissOverlays)
            }
            commandBridge.onUpdatePluginPane = { paneID, title in
                #if targetEnvironment(macCatalyst)
                layoutController.updatePluginPane(id: paneID, title: title)
                #endif
            }
            commandBridge.onUpdatePluginPanePayload = { paneID, payloadJSON in
                #if targetEnvironment(macCatalyst)
                layoutController.updatePluginPanePayload(id: paneID, payloadJSON: payloadJSON)
                #endif
            }
            commandBridge.onClosePluginPane = { paneID in
                #if targetEnvironment(macCatalyst)
                layoutController.closePane(id: paneID)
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
                    iosPluginPaneID: iosRootPluginPaneID,
                    onOpenInNewWindow: macOpenInNewWindowHandler,
                    activeLayoutID: layoutController.activeLayoutID,
                    onSelectLayout: { selectLayout($0) },
                    onSelectGroup: { entry in
                        Task { try? await switchGroup(entry) }
                    },
                    onDeleteLayout: { pendingDeleteLayoutID = $0 },
                    onOpenFolderInNewLayout: { openFolderInLayout($0) }
                )
                .environment(\.documentBlockRequests, documentBlockRequests)
                .environment(\.activeEditorTarget, activeEditorTarget)
                .environment(\.activeWorkspaceLayoutID, layoutController.activeLayoutID)
                .environment(\.activeWorkspaceLayoutScope, activeLayoutScope)
                .environment(\.workspaceWindowSceneID, windowSceneID)
            } else {
                ZStack {
                    compactUnifiedView
                        .environment(\.documentBlockRequests, documentBlockRequests)
                        .environment(\.activeEditorTarget, activeEditorTarget)
                        .environment(\.activeWorkspaceLayoutID, layoutController.activeLayoutID)
                .environment(\.activeWorkspaceLayoutScope, activeLayoutScope)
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
                        joinedGroups: joinedGroups,
                        activeGroupLocation: activeGroupLocation,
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
                        onSelectLayout: {
                            selectLayout($0)
                        },
                        onSelectGroup: { entry in
                            Task { try? await switchGroup(entry) }
                        },
                        onDeleteLayout: {
                            showingTreeSheet = false
                            pendingDeleteLayoutID = $0
                        },
                        onOpenFolderInNewLayout: { rootPath in
                            openFolderInLayout(rootPath)
                        }
                    )
                }
            }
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
        }
        .onChange(of: store.layouts) { _, updated in
            KeymapStore.shared.syncDynamicLayoutCommands(updated)
            if !updated.contains(where: { $0.id == layoutController.activeLayoutID }) {
                _ = layoutController.deleteLayout(id: layoutController.activeLayoutID)
                sidebarSelection = layoutController.activeSelection
            }
        }
        .onChange(of: showingTreeSheet) { _, presented in
            if !presented {
                compactSidebarFocusPath = nil
            }
        }
        .onChange(of: sidebarSelection) { oldValue, newValue in
            #if !targetEnvironment(macCatalyst)
            if oldValue?.isPluginPane == true && newValue?.isPluginPane != true {
                store.pluginHost.notifyPanesClosed([iosRootPluginPaneID])
            }
            #endif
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
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                layoutController.flushAllPanes()
                layoutController.persistImmediately()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .spitiFlushBeforeRestart)) { _ in
            layoutController.flushAllPanes()
            layoutController.persistImmediately()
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
            let remainingPaneIDs = Set(newPath.compactMap { destination -> UUID? in
                if case .pluginPane(let id, _) = destination { return id }
                return nil
            })
            let poppedPaneIDs = oldPath.compactMap { destination -> UUID? in
                if case .pluginPane(let id, _) = destination, !remainingPaneIDs.contains(id) { return id }
                return nil
            }
            if !poppedPaneIDs.isEmpty {
                store.pluginHost.notifyPanesClosed(poppedPaneIDs)
            }
        }
        .onChange(of: splitDetailNavPath) { oldPath, newPath in
            let remainingPaneIDs = Set(newPath.compactMap { destination -> UUID? in
                if case .pluginPane(let id, _) = destination { return id }
                return nil
            })
            let poppedPaneIDs = oldPath.compactMap { destination -> UUID? in
                if case .pluginPane(let id, _) = destination, !remainingPaneIDs.contains(id) { return id }
                return nil
            }
            if !poppedPaneIDs.isEmpty {
                store.pluginHost.notifyPanesClosed(poppedPaneIDs)
            }
        }
        .onDisappear {
            #if targetEnvironment(macCatalyst)
            layoutController.flushAllPanes()
            layoutController.persistImmediately()
            let closingPaneIDs = layoutController.tabs.flatMap { $0.root.allLeaves.map(\.id) }
            store.pluginHost.notifyPanesClosed(closingPaneIDs)
            #else
            var closingPaneIDs: [UUID] = [iosRootPluginPaneID]
            closingPaneIDs.append(contentsOf: compactNavPath.compactMap { destination -> UUID? in
                if case .pluginPane(let id, _) = destination { return id }
                return nil
            })
            closingPaneIDs.append(contentsOf: splitDetailNavPath.compactMap { destination -> UUID? in
                if case .pluginPane(let id, _) = destination { return id }
                return nil
            })
            store.pluginHost.notifyPanesClosed(closingPaneIDs)
            #endif
            let dismiss = pendingPluginSheetDismiss; pendingPluginSheetDismiss = nil; dismiss?()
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
            #endif
            consumePendingDeepLink()
        }
        .onChange(of: resolvedSceneID) { _, newSceneID in
            syncSceneRegistrations(sceneID: newSceneID, capabilities: capabilities)
        }
        .onChange(of: capabilities) { _, newCapabilities in
            syncSceneRegistrations(sceneID: resolvedSceneID, capabilities: newCapabilities)
        }
        .environment(\.extensionNavigation, sceneNavigationBox)
        .sheet(item: $presentedPluginSheet, onDismiss: {
            let dismiss = pendingPluginSheetDismiss
            pendingPluginSheetDismiss = nil
            dismiss?()
        }) { sheet in
            sheet.view
                .environment(\.extensionNavigation, sceneNavigationBox)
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
                .environment(\.activeWorkspaceLayoutScope, activeLayoutScope)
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
                ? store.pluginHost.pathSettingsSections(for: .virtual(resourceKind), logicalPath: resolvedPath)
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
            let title = SpitiCore.NoteSummary.explicitTitle(from: store.text(for: path))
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
        let content: (Binding<LauncherPresentationState>, Bool) -> Content

        var body: some View {
            content($session.presentation, session.isOpen)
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
        #if targetEnvironment(macCatalyst)
        let liveTargets = LauncherLiveTargetsSnapshot.capture(from: layoutController, store: store)
        #else
        let liveTargets = LauncherLiveTargetsSnapshot.empty
        #endif
        LauncherPresentationHost(session: launcherSession) { presentationBinding, isOpen in
            LauncherView(
                store: store,
                pinStore: store.launcherPins,
                historyStore: store.launcherHistory,
                activeFolder: activeQuickOpenFolder,
                layoutScope: activeLayoutScope,
                layoutName: activeLayoutDefinition.name,
                liveTargets: liveTargets,
                isPresented: isOpen,
                presentation: presentationBinding,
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
                onDispatch: { request in
                    await handleLauncherDispatch(request)
                },
                onDismiss: { launcherSession.dismiss() }
            )
        }
    }

    func handleLauncherDispatch(_ request: LauncherDispatchRequest) async -> LauncherDispatchOutcome {
        let dispatcher = makeCommandDispatcher()
        let tokenBefore = launcherSession.presentation.selectionToken
        let outcome: LauncherDispatchOutcome
        switch request {
        case .command(let target, let arguments, _):
            let result = await dispatcher.routeWorkspaceCommand(
                target,
                input: .interactive(arguments: arguments)
            )
            switch result {
            case .executed:
                if launcherSession.isOpen,
                   launcherSession.presentation.selectionToken != tokenBefore {
                    outcome = .prompt(launcherSession.presentation)
                } else {
                    outcome = .dismissed
                }
            case .failed(let reason), .unavailable(let reason):
                outcome = .failed(reason)
            case .staleTarget(let label):
                outcome = .failed("Target unavailable: \(label)")
            }

        case .pipeline(let steps, let snapshot, let validate):
            let effectiveSnapshot = snapshot ?? capturePipelineContext(.interactive())
            let result = await executePipelineSteps(steps, snapshot: effectiveSnapshot, validatePipeline: validate)
            switch result {
            case .executed:
                if launcherSession.isOpen,
                   launcherSession.presentation.selectionToken != tokenBefore {
                    outcome = .prompt(launcherSession.presentation)
                } else {
                    outcome = .dismissed
                }
            case .failed(let reason), .unavailable(let reason):
                outcome = .failed(reason)
            case .staleTarget(let label):
                outcome = .failed("Target unavailable: \(label)")
            }
        }
        return outcome.deliver(isLauncherOpen: launcherSession.isOpen, showToast: showCommandPaletteToast)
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
        .environment(\.extensionNavigation, compactNavigationBox)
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
            iosPluginPaneID: iosRootPluginPaneID,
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
