import NotesPeer
import PhotosUI
import SwiftUI

enum WorkspaceDestination: Hashable {
    case file(path: String, autoFocus: Bool, pendingSubNote: PendingSubNote? = nil)
    case newDraft(directory: String)
    case search
}

struct PendingSubNote: Hashable {
    let parentPath: String
    let block: MarkdownBlock

    var title: String {
        block.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var initialBody: String { "# \(title)\n" }
}

extension Notification.Name {
    static let spitiCreateNewNote = Notification.Name("app.pfer.spiti.createNewNote")
    static let spitiToggleSidebar = Notification.Name("app.pfer.spiti.toggleSidebar")
    static let spitiOpenCommandPalette = Notification.Name("app.pfer.spiti.openCommandPalette")
    static let spitiSaveActiveNote = Notification.Name("app.pfer.spiti.saveActiveNote")
}

struct WorkspaceRootView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    @ObservedObject var agentStore: AgentStore
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation
    let switchGroup: (JoinedGroupEntry) async throws -> Void
    let openSettings: () -> Void
    var openGroupInNewWindow: ((JoinedGroupEntry) -> Void)? = nil
    var windowSceneID: String? = nil
    @Binding var pendingDeepLink: SpitiNoteDeepLink?
    var onDeepLinkNoteMissing: (() -> Void)? = nil
    @State private var commandActionsBox = WorkspaceCommandActionsBox()

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        agentStore: AgentStore,
        joinedGroups: [JoinedGroupEntry],
        activeGroupLocation: WorkspaceLocation,
        switchGroup: @escaping (JoinedGroupEntry) async throws -> Void,
        openSettings: @escaping () -> Void,
        openGroupInNewWindow: ((JoinedGroupEntry) -> Void)? = nil,
        windowSceneID: String? = nil,
        pendingDeepLink: Binding<SpitiNoteDeepLink?> = .constant(nil),
        onDeepLinkNoteMissing: (() -> Void)? = nil
    ) {
        self.store = store
        self.sync = sync
        self.agentStore = agentStore
        self.joinedGroups = joinedGroups
        self.activeGroupLocation = activeGroupLocation
        self.switchGroup = switchGroup
        self.openSettings = openSettings
        self.openGroupInNewWindow = openGroupInNewWindow
        self.windowSceneID = windowSceneID
        self._pendingDeepLink = pendingDeepLink
        self.onDeepLinkNoteMissing = onDeepLinkNoteMissing
        #if targetEnvironment(macCatalyst)
        let pool = WorkspaceWebViewPool()
        let controller = WorkspaceLayoutController(layoutStore: store.layoutStore)
        controller.onPanesClosed = { [weak pool] ids in
            pool?.evict(paneIDs: ids)
        }
        self._webViewPool = StateObject(wrappedValue: pool)
        self._layoutController = StateObject(wrappedValue: controller)
        self._sidebarSelection = State(initialValue: controller.activeSelection)
        #else
        self._layoutController = StateObject(wrappedValue: WorkspaceLayoutController(layoutStore: nil))
        #endif
    }

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if targetEnvironment(macCatalyst)
    @Environment(\.openWindow) private var openWindow
    #endif

    #if targetEnvironment(macCatalyst)
    @StateObject private var webViewPool: WorkspaceWebViewPool
    #endif
    @StateObject private var layoutController: WorkspaceLayoutController
    @State private var macPaneFrames: [UUID: CGRect] = [:]
    @State private var macSplitContainerSize: CGSize = .zero

    @State private var showingTreeSheet = false
    @State private var showingAgentSheet = false
    @State private var compactNavPath: [WorkspaceDestination] = []
    @State private var splitDetailNavPath: [WorkspaceDestination] = []
    @State private var sidebarSelection: WorkspaceSidebarSelection? = .home
    @State private var sidebarAttachedViewID: String? = nil
    @State private var sidebarHistory: [WorkspaceHistoryEntry] = [WorkspaceHistoryEntry(selection: .home)]
    @State private var sidebarHistoryIndex = 0
    @State private var isNavigatingSidebarHistory = false
    @State private var pendingAutoFocusPath: String?
    @State private var showingQuickOpen = false
    @State private var showingCommandPalette = false
    @State private var pendingCommandPaletteAction: (@MainActor () -> Void)? = nil
    @State private var commandPaletteToast: String? = nil
    @State private var commandPaletteToastTask: Task<Void, Never>? = nil
    @State private var commandPalettePageSettingsPath: String? = nil
    @State private var commandPaletteDeletePath: String? = nil
    @State private var commandPaletteAlertMessage: String? = nil
    @State private var searchQuery = ""
    @State private var searchSelectedTags: Set<String> = []
    @State private var pendingSearchFocus = false

    private var usesSidebarNavigation: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        horizontalSizeClass == .regular
        #endif
    }

    private var activeAttachedViewID: String? {
        #if targetEnvironment(macCatalyst)
        layoutController.activeAttachedViewID
        #else
        sidebarAttachedViewID
        #endif
    }

    private var canGoBack: Bool {
        #if targetEnvironment(macCatalyst)
        let _ = webViewPool.navigationRevision
        if layoutController.activeSelection.isWeb,
           webViewPool.existingSession(for: layoutController.activePaneID)?.canGoBack == true {
            return true
        }
        return layoutController.canGoBackInActivePane
        #else
        usesSidebarNavigation && sidebarHistoryIndex > 0
        #endif
    }

    private var canGoForward: Bool {
        #if targetEnvironment(macCatalyst)
        let _ = webViewPool.navigationRevision
        if layoutController.activeSelection.isWeb,
           webViewPool.existingSession(for: layoutController.activePaneID)?.canGoForward == true {
            return true
        }
        return layoutController.canGoForwardInActivePane
        #else
        usesSidebarNavigation && sidebarHistoryIndex < sidebarHistory.count - 1
        #endif
    }

    private var isAtCompactRoot: Bool {
        compactNavPath.isEmpty
    }

    private var activeNewNoteDirectory: String {
        if !usesSidebarNavigation, let last = compactNavPath.last {
            switch last {
            case .file(let path, _, _):
                return WorkspacePath.companionDirectory(for: path, in: store.index.pathCatalog)
            case .newDraft(let directory):
                return directory
            case .search:
                return ""
            }
        }
        switch sidebarSelection ?? .home {
        case .note(let path):
            return WorkspacePath.companionDirectory(for: path, in: store.index.pathCatalog)
        case .newDraft(let directory):
            return directory
        case .home, .agent, .search, .web:
            return ""
        }
    }

    var body: some View {
        let commandActions = WorkspaceCommandActions(
            openQuickSwitcher: {
                showingQuickOpen = true
            },
            openCommandPalette: {
                guard !showingQuickOpen else { return }
                showingCommandPalette = true
            },
            showHome: {
                splitDetailNavPath = []
                compactNavPath = []
                navigateSidebar(to: .home)
            },
            showAgent: agentStore.isEnabled ? {
                if usesSidebarNavigation {
                    splitDetailNavPath = []
                    navigateSidebar(to: .agent)
                } else {
                    showingAgentSheet = true
                }
            } : nil,
            newNote: {
                createNewNote(inDirectory: activeNewNoteDirectory)
            },
            saveNote: {
                saveActiveNote()
            },
            showSearch: {
                openSearch(tag: nil, focusField: true)
            },
            showSettings: openSettings,
            goBack: canGoBack ? goBackInSidebar : nil,
            goForward: canGoForward ? goForwardInSidebar : nil,
            newTab: macNewTabAction,
            newBrowserTab: macNewBrowserTabAction,
            splitVertically: macSplitVerticallyAction,
            splitHorizontally: macSplitHorizontallyAction,
            closePaneOrTab: macClosePaneOrTabAction,
            focusPane: macFocusPaneAction,
            previousTab: macPreviousTabAction,
            nextTab: macNextTabAction,
            selectTabAtIndex: macSelectTabAtIndexAction,
            toggleSidebar: macToggleSidebarAction,
            focusLocationBar: macFocusLocationBarAction
        )
        let focusedCommands = FocusedWorkspaceCommands(box: commandActionsBox, actions: commandActions)
        #if targetEnvironment(macCatalyst)
        let resolvedSceneID = windowSceneID ?? "default"
        let _ = { MacWorkspaceCommandRouter.shared.register(actions: commandActions, forSceneID: resolvedSceneID) }()
        #endif

        return Group {
            #if DEBUG && targetEnvironment(simulator)
            let _ = IdleRenderReview.record("workspace")
            #endif
            if usesSidebarNavigation {
                WorkspaceSplitView(
                    store: store,
                    sync: sync,
                    agentStore: agentStore,
                    joinedGroups: joinedGroups,
                    activeGroupLocation: activeGroupLocation,
                    onSwitchGroup: { entry in
                        #if targetEnvironment(macCatalyst)
                        layoutController.flushAllPanes()
                        layoutController.persistImmediately()
                        webViewPool.evictAll()
                        #endif
                        try await switchGroup(entry)
                    },
                    onOpenGroupInNewWindow: openGroupInNewWindow,
                    selection: macSyncedSelectionBinding,
                    detailNavPath: $splitDetailNavPath,
                    pendingAutoFocusPath: $pendingAutoFocusPath,
                    searchQuery: $searchQuery,
                    searchSelectedTags: $searchSelectedTags,
                    pendingSearchFocus: $pendingSearchFocus,
                    onShowSettings: openSettings,
                    onShowSearch: openSearch(tag:focusField:),
                    onOpenEntry: openEntry,
                    onCreateNote: createNewNote(inDirectory:),
                    onRunQuickAction: { resolved, paneID in
                        executeAndOpenQuickAction(resolved, sourcePaneID: paneID)
                    },
                    onSelectHistoryTarget: navigateSidebar(to:),
                    selectedAttachedViewID: activeAttachedViewID,
                    onSelectAttachedView: { nextID, recordHistory in
                        setSidebarAttachedView(nextID, recordHistory: recordHistory)
                    },
                    canGoBack: canGoBack,
                    canGoForward: canGoForward,
                    onGoBack: goBackInSidebar,
                    onGoForward: goForwardInSidebar,
                    layoutController: macLayoutController,
                    onPaneFramesChange: { macPaneFrames = $0 },
                    onSplitContainerSizeChange: { macSplitContainerSize = $0 }
                )
                #if targetEnvironment(macCatalyst)
                .environment(\.workspaceWebViewPool, webViewPool)
                #endif
            } else {
                ZStack {
                    compactUnifiedView
                        .environment(\.workspaceRunQuickAction, { resolved in
                            executeAndOpenQuickAction(resolved)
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
                        fallbackGroupName: store.groupName,
                        joinedGroups: joinedGroups,
                        activeGroupLocation: activeGroupLocation,
                        showsAgent: agentStore.isEnabled,
                        currentSelection: sidebarSelection ?? .home,
                        onSelectDestination: { destination in
                            showingTreeSheet = false
                            if destination == .agent {
                                showingAgentSheet = agentStore.isEnabled
                            } else {
                                compactNavPath = []
                                navigateSidebar(to: destination)
                            }
                        },
                        onSwitchGroup: switchGroup,
                        onCreateNote: { directory in
                            createNewNote(inDirectory: directory)
                        },
                        onRunQuickAction: { resolved in
                            executeAndOpenQuickAction(resolved)
                        },
                        onOpenSettings: {
                            showingTreeSheet = false
                            openSettings()
                        }
                    )
                }
            }
        }
        .onChange(of: sidebarSelection) { _, newValue in
            guard let newValue else { return }
            if let notePath = newValue.activeNotePath {
                store.quickOpenHistory.recordOpen(path: notePath)
            }
            recordSidebarHistoryIfNeeded(newValue)
        }
        .onChange(of: agentStore.isEnabled) { _, enabled in
            guard !enabled else { return }
            showingAgentSheet = false
            #if targetEnvironment(macCatalyst)
            layoutController.handleAgentDisabled()
            sidebarSelection = layoutController.activeSelection
            #else
            let previousAgentEntries = sidebarHistory.prefix(sidebarHistoryIndex + 1).filter { $0.selection == .agent }
            sidebarHistory.removeAll { $0.selection == .agent }
            if sidebarHistory.isEmpty {
                sidebarHistory = [WorkspaceHistoryEntry(selection: .home)]
                sidebarHistoryIndex = 0
            } else {
                sidebarHistoryIndex = min(sidebarHistory.count - 1, max(0, sidebarHistoryIndex - previousAgentEntries.count))
            }
            if sidebarSelection == .agent {
                navigateSidebar(to: .home)
            }
            #endif
        }
        #if targetEnvironment(macCatalyst)
        .onChange(of: layoutController.activeSelection) { _, next in
            if sidebarSelection != next {
                sidebarSelection = next
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active {
                layoutController.flushAllPanes()
                layoutController.persistImmediately()
            }
        }
        #endif
        .onChange(of: usesSidebarNavigation) { _, isSidebar in
            if isSidebar {
                if showingAgentSheet {
                    showingAgentSheet = false
                    sidebarSelection = .agent
                }
                splitDetailNavPath = compactNavPath
            } else {
                compactNavPath = splitDetailNavPath
            }
        }
        .focusedSceneValue(\.workspaceCommands, focusedCommands)
        .sheet(isPresented: $showingAgentSheet) {
            NavigationStack {
                AgentSessionsView(
                    agentStore: agentStore,
                    groupName: store.groupName,
                    onOpenNote: { path in
                        showingAgentSheet = false
                        openEntry(path)
                    },
                    onShowSettings: nil,
                    onDismiss: { showingAgentSheet = false }
                )
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .spitiCreateNewNote)) { notification in
            if let targetSceneID = notification.object as? String,
               let windowSceneID,
               targetSceneID != windowSceneID {
                return
            }
            createNewNote(inDirectory: activeNewNoteDirectory)
        }
        #if targetEnvironment(macCatalyst)
        .onDisappear {
            if let windowSceneID {
                MacWorkspaceCommandRouter.shared.unregister(sceneID: windowSceneID)
            }
        }
        #endif
        .onAppear {
            #if targetEnvironment(macCatalyst)
            let isLocalFolderOnly = !sync.isLinked && store.folder != nil
            let initialAgentEnabled = !isLocalFolderOnly
                && store.groupID.map { AgentPreferences.isEnabled(for: $0, in: store.localSettings) } == true
            layoutController.sanitizeAgainstStore(store, agentEnabled: initialAgentEnabled || agentStore.isEnabled)
            sidebarSelection = layoutController.activeSelection
            #endif
            consumePendingDeepLink()
        }
        #if targetEnvironment(macCatalyst)
        .onChange(of: store.revisionTick) { _, _ in
            layoutController.reconcileDeletedNotes(against: store)
            if sidebarSelection != layoutController.activeSelection {
                sidebarSelection = layoutController.activeSelection
            }
        }
        #endif
        .onChange(of: pendingDeepLink) { _, _ in
            consumePendingDeepLink()
        }
        .sheet(isPresented: $showingQuickOpen) {
            QuickOpenView(
                store: store,
                historyStore: store.quickOpenHistory,
                activeFolder: activeQuickOpenFolder,
                onOpenNote: { path in
                    showingQuickOpen = false
                    openEntry(path)
                },
                onCreateNote: { path in
                    showingQuickOpen = false
                    if let created = store.createNote(atPath: path) {
                        openCreatedEntry(created)
                    }
                },
                onTogglePin: { path, isPinned in
                    try? sync.setPinned(isPinned, path: path)
                },
                onDismiss: { showingQuickOpen = false }
            )
        }
        .sheet(isPresented: $showingCommandPalette, onDismiss: {
            let action = pendingCommandPaletteAction
            pendingCommandPaletteAction = nil
            action?()
        }) {
            CommandPaletteView(
                items: buildCommandPaletteItems(),
                historyStore: .shared,
                onExecute: { item in
                    CommandPaletteHistoryStore.shared.recordExecution(id: item.id)
                    pendingCommandPaletteAction = item.perform
                    showingCommandPalette = false
                },
                onDismiss: { showingCommandPalette = false }
            )
        }
        .sheet(isPresented: Binding(
            get: { commandPalettePageSettingsPath != nil },
            set: { if !$0 { commandPalettePageSettingsPath = nil } }
        )) {
            if let path = commandPalettePageSettingsPath {
                let title = NoteSummary.explicitTitle(from: store.text(for: path))
                    ?? WorkspacePath.displayName(for: path)
                let directory = WorkspacePath.parentDirectory(of: path)
                PageSettingsSheet(
                    store: store,
                    sync: sync,
                    path: path,
                    title: title,
                    currentDirectory: directory,
                    onToggleLock: {
                        toggleLockFromCommandPalette(at: path)
                    },
                    onSaveAttachedViews: { updatedSpecs in
                        let updated = try NoteDocument(store.text(for: path)).settingAttachedViews(updatedSpecs)
                        store.edit(path, text: updated)
                        if store.didFailSave(path) { throw WorkspaceError.Save }
                    },
                    onRestoredVersion: {
                        commandPalettePageSettingsPath = nil
                    }
                )
            }
        }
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
                        sidebarSelection = .home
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
        .onReceive(NotificationCenter.default.publisher(for: .spitiOpenCommandPalette)) { _ in
            #if targetEnvironment(macCatalyst)
            if let windowSceneID {
                let keySceneID = UIApplication.shared.connectedScenes
                    .compactMap { $0 as? UIWindowScene }
                    .first(where: { $0.activationState == .foregroundActive && $0.windows.contains(where: \.isKeyWindow) })?
                    .session.persistentIdentifier
                if let keySceneID, keySceneID != windowSceneID {
                    return
                }
            }
            #endif
            guard !showingQuickOpen else { return }
            showingCommandPalette = true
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

    @ViewBuilder
    private var compactUnifiedView: some View {
        let current = sidebarSelection ?? .home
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
                        onOpenSearch: { openSearch(tag: nil, focusField: true) },
                        onSavedViewCreated: { created in
                            compactNavPath = []
                            navigateSidebar(to: .note(path: created.id))
                        }
                    )
                }
        }
    }

    @ViewBuilder
    private func compactRootDestination(for selection: WorkspaceSidebarSelection) -> some View {
        switch selection {
        case .home, .agent:
            WorkspaceDocumentScreen(
                path: WorkspacePath.rootReadme,
                isRoot: true,
                autoFocus: pendingAutoFocusPath == WorkspacePath.rootReadme,
                showsBackButton: false,
                store: store,
                sync: sync,
                onNavigate: { compactNavPath.append($0) },
                onNavigateBack: {},
                onJumpToHierarchy: handleJumpToHierarchy,
                onOpenTagSearch: { tag in openSearch(tag: tag, focusField: false) },
                onOpenTreeSheet: { showingTreeSheet = true },
                onOpenSearch: { openSearch(tag: nil, focusField: true) },
                externalAttachedViewID: sidebarAttachedViewID,
                onSelectAttachedView: { nextID, recordHistory in
                    setSidebarAttachedView(nextID, recordHistory: recordHistory)
                }
            )
            .id("compact-home")

        case .search:
            WorkspaceSearchView(
                store: store,
                sync: sync,
                query: $searchQuery,
                selectedTags: $searchSelectedTags,
                pendingFocus: $pendingSearchFocus,
                activeScope: .home,
                onSelectPath: { selectedPath in
                    compactNavPath.append(.file(path: selectedPath, autoFocus: false))
                },
                onOpenTreeSheet: { showingTreeSheet = true },
                onSavedViewCreated: { created in
                    compactNavPath = []
                    navigateSidebar(to: .note(path: created.id))
                }
            )
            .id("compact-search")

        case .note(let path):
            WorkspaceDocumentScreen(
                path: path,
                isRoot: path.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame,
                autoFocus: pendingAutoFocusPath == path,
                showsBackButton: false,
                store: store,
                sync: sync,
                onNavigate: { compactNavPath.append($0) },
                onNavigateBack: { navigateSidebar(to: .home) },
                onJumpToHierarchy: handleJumpToHierarchy,
                onOpenTagSearch: { tag in openSearch(tag: tag, focusField: false) },
                onOpenTreeSheet: { showingTreeSheet = true },
                onOpenSearch: { openSearch(tag: nil, focusField: true) },
                externalAttachedViewID: sidebarAttachedViewID,
                onSelectAttachedView: { nextID, recordHistory in
                    setSidebarAttachedView(nextID, recordHistory: recordHistory)
                }
            )
            .id("compact-note-\(path)")

        case .newDraft(let directory):
            WorkspaceDocumentScreen(
                path: nil,
                draftDirectory: directory,
                isRoot: false,
                autoFocus: true,
                showsBackButton: false,
                store: store,
                sync: sync,
                onNavigate: { compactNavPath.append($0) },
                onNavigateBack: {
                    navigateSidebar(to: .home)
                },
                onJumpToHierarchy: handleJumpToHierarchy,
                onOpenTagSearch: { tag in openSearch(tag: tag, focusField: false) },
                onDraftCommitted: { createdPath in
                    pendingAutoFocusPath = createdPath
                    navigateSidebar(to: .note(path: createdPath))
                },
                onOpenTreeSheet: { showingTreeSheet = true },
                onOpenSearch: { openSearch(tag: nil, focusField: true) }
            )
            .id("compact-draft-\(directory)")
        case .web:
            EmptyView()
        }
    }

    private func openSearch(tag: String?, focusField: Bool) {
        if let tag {
            searchSelectedTags = [tag]
            searchQuery = ""
        }
        if focusField {
            pendingSearchFocus = true
        }
        if usesSidebarNavigation {
            splitDetailNavPath = []
            navigateSidebar(to: .search)
        } else {
            if compactNavPath.last != .search {
                compactNavPath.append(.search)
            }
        }
    }

    private var activeQuickOpenFolder: String? {
        guard let path = (sidebarSelection ?? .home).activeNotePath else { return nil }
        let dir = WorkspacePath.parentDirectory(of: path)
        return dir.isEmpty ? nil : dir
    }

    private func consumePendingDeepLink() {
        guard let deepLink = pendingDeepLink else { return }
        if let targetGroupID = deepLink.groupID, targetGroupID != store.groupID {
            // Wait until the target group's WorkspaceRootView mounts.
            return
        }
        pendingDeepLink = nil
        guard let existing = store.paths.first(where: { $0.caseInsensitiveCompare(deepLink.path) == .orderedSame })
        else {
            onDeepLinkNoteMissing?()
            return
        }
        showingTreeSheet = false
        showingAgentSheet = false
        showingQuickOpen = false
        showingCommandPalette = false
        openEntry(existing)
    }

    private func openEntry(_ selectedPath: String) {
        pendingAutoFocusPath = nil
        splitDetailNavPath = []
        compactNavPath = []
        if selectedPath.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame {
            navigateSidebar(to: .home)
        } else {
            navigateSidebar(to: .note(path: selectedPath))
        }
    }

    private func openCreatedEntry(_ createdPath: String) {
        pendingAutoFocusPath = createdPath
        splitDetailNavPath = []
        compactNavPath = []
        if createdPath.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame {
            navigateSidebar(to: .home)
        } else {
            navigateSidebar(to: .note(path: createdPath))
        }
    }

    private func handleJumpToHierarchy(_ target: WorkspaceHierarchyTarget) {
        switch target {
        case .note(let path):
            openEntry(path)
        case .contactsRoot:
            splitDetailNavPath = []
            compactNavPath = []
            navigateSidebar(to: .note(path: SavedView.defaultContactsPath))
        }
    }

    private func createNewNote(inDirectory directory: String) {
        if usesSidebarNavigation {
            navigateSidebar(to: .newDraft(directory: directory))
        } else {
            compactNavPath.append(.newDraft(directory: directory))
        }
    }

    private var macLayoutController: WorkspaceLayoutController? {
        #if targetEnvironment(macCatalyst)
        layoutController
        #else
        nil
        #endif
    }

    private var macSyncedSelectionBinding: Binding<WorkspaceSidebarSelection?> {
        #if targetEnvironment(macCatalyst)
        Binding(
            get: { layoutController.activeSelection },
            set: { newValue in
                guard let newValue else { return }
                navigateSidebar(to: newValue)
            }
        )
        #else
        $sidebarSelection
        #endif
    }

    private var macNewTabAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        {
            layoutController.createTab(opening: .home)
            sidebarSelection = layoutController.activeSelection
        }
        #else
        nil
        #endif
    }

    private var macNewBrowserTabAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        {
            layoutController.createTab(opening: .web(url: WorkspacePath.blankBrowserURLString))
            sidebarSelection = layoutController.activeSelection
        }
        #else
        nil
        #endif
    }

    private var macSplitVerticallyAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        {
            let size = macSplitContainerSize.width > 0 ? macSplitContainerSize : nil
            if layoutController.splitActivePane(axis: .vertical, availableSize: size) {
                sidebarSelection = layoutController.activeSelection
            }
        }
        #else
        nil
        #endif
    }

    private var macSplitHorizontallyAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        {
            let size = macSplitContainerSize.height > 0 ? macSplitContainerSize : nil
            if layoutController.splitActivePane(axis: .horizontal, availableSize: size) {
                sidebarSelection = layoutController.activeSelection
            }
        }
        #else
        nil
        #endif
    }

    private var macClosePaneOrTabAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        layoutController.canClosePaneOrTab ? {
            if layoutController.closeActivePaneOrTab() {
                sidebarSelection = layoutController.activeSelection
            }
        } : nil
        #else
        nil
        #endif
    }

    private var macFocusPaneAction: ((SplitDirection) -> Void)? {
        #if targetEnvironment(macCatalyst)
        layoutController.hasMultiplePanesInActiveTab ? { direction in
            if layoutController.focusPane(in: direction, rects: macPaneFrames) {
                sidebarSelection = layoutController.activeSelection
            }
        } : nil
        #else
        nil
        #endif
    }

    private var macPreviousTabAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        layoutController.hasMultipleTabs ? {
            layoutController.selectAdjacentTab(delta: -1)
            sidebarSelection = layoutController.activeSelection
        } : nil
        #else
        nil
        #endif
    }

    private var macNextTabAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        layoutController.hasMultipleTabs ? {
            layoutController.selectAdjacentTab(delta: 1)
            sidebarSelection = layoutController.activeSelection
        } : nil
        #else
        nil
        #endif
    }

    private var macSelectTabAtIndexAction: ((Int) -> Void)? {
        #if targetEnvironment(macCatalyst)
        layoutController.hasMultipleTabs ? { index in
            layoutController.selectTab(at: index)
            sidebarSelection = layoutController.activeSelection
        } : nil
        #else
        nil
        #endif
    }

    private var macToggleSidebarAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        {
            NotificationCenter.default.post(name: .spitiToggleSidebar, object: nil)
        }
        #else
        nil
        #endif
    }

    private var macFocusLocationBarAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        guard layoutController.activeSelection.isWeb,
              let session = webViewPool.existingSession(for: layoutController.activePaneID) else {
            return nil
        }
        return {
            session.requestFocusLocationBar()
        }
        #else
        nil
        #endif
    }

    private func navigateSidebar(to target: WorkspaceSidebarSelection) {
        if target.activeNotePath != pendingAutoFocusPath {
            pendingAutoFocusPath = nil
        }
        #if targetEnvironment(macCatalyst)
        layoutController.navigateActivePane(to: target)
        sidebarSelection = layoutController.activeSelection
        #else
        sidebarAttachedViewID = nil
        sidebarSelection = target
        #endif
    }

    private func setSidebarAttachedView(_ nextID: String?, recordHistory: Bool = true) {
        #if targetEnvironment(macCatalyst)
        layoutController.setAttachedView(nextID, inPane: layoutController.activePaneID, recordHistory: recordHistory)
        #else
        let currentSelection = sidebarSelection ?? .home
        guard currentSelection.activeNotePath != nil else { return }
        guard sidebarAttachedViewID != nextID else { return }
        sidebarAttachedViewID = nextID
        let entry = WorkspaceHistoryEntry(selection: currentSelection, attachedViewID: nextID)
        if !recordHistory {
            if sidebarHistoryIndex < sidebarHistory.count, sidebarHistory[sidebarHistoryIndex].selection == currentSelection {
                sidebarHistory[sidebarHistoryIndex] = entry
            }
            return
        }
        if sidebarHistoryIndex < sidebarHistory.count, sidebarHistory[sidebarHistoryIndex] == entry {
            return
        }
        if sidebarHistoryIndex < sidebarHistory.count - 1 {
            sidebarHistory.removeSubrange((sidebarHistoryIndex + 1)...)
        }
        sidebarHistory.append(entry)
        sidebarHistoryIndex = sidebarHistory.count - 1
        #endif
    }

    private func recordSidebarHistoryIfNeeded(_ target: WorkspaceSidebarSelection) {
        guard !isNavigatingSidebarHistory else { return }
        if case .newDraft = target { return }
        let attachedID = target.activeNotePath != nil ? sidebarAttachedViewID : nil
        let entry = WorkspaceHistoryEntry(selection: target, attachedViewID: attachedID)
        if sidebarHistoryIndex < sidebarHistory.count, sidebarHistory[sidebarHistoryIndex] == entry {
            return
        }
        if sidebarHistoryIndex < sidebarHistory.count - 1 {
            sidebarHistory.removeSubrange((sidebarHistoryIndex + 1)...)
        }
        sidebarHistory.append(entry)
        sidebarHistoryIndex = sidebarHistory.count - 1
    }

    private func goBackInSidebar() {
        pendingAutoFocusPath = nil
        #if targetEnvironment(macCatalyst)
        if layoutController.activeSelection.isWeb,
           webViewPool.existingSession(for: layoutController.activePaneID)?.goBack() == true {
            return
        }
        if layoutController.goBackInActivePane() {
            sidebarSelection = layoutController.activeSelection
        }
        #else
        if sidebarHistoryIndex > 0 {
            isNavigatingSidebarHistory = true
            sidebarHistoryIndex -= 1
            let entry = sidebarHistory[sidebarHistoryIndex]
            sidebarAttachedViewID = entry.attachedViewID
            sidebarSelection = entry.selection
            isNavigatingSidebarHistory = false
        } else if sidebarSelection != .home || sidebarAttachedViewID != nil {
            isNavigatingSidebarHistory = true
            sidebarHistory = [WorkspaceHistoryEntry(selection: .home)]
            sidebarHistoryIndex = 0
            sidebarAttachedViewID = nil
            sidebarSelection = .home
            isNavigatingSidebarHistory = false
        }
        #endif
    }

    private func goForwardInSidebar() {
        #if targetEnvironment(macCatalyst)
        pendingAutoFocusPath = nil
        if layoutController.activeSelection.isWeb,
           webViewPool.existingSession(for: layoutController.activePaneID)?.goForward() == true {
            return
        }
        if layoutController.goForwardInActivePane() {
            sidebarSelection = layoutController.activeSelection
        }
        #else
        guard sidebarHistoryIndex < sidebarHistory.count - 1 else { return }
        pendingAutoFocusPath = nil
        isNavigatingSidebarHistory = true
        sidebarHistoryIndex += 1
        let entry = sidebarHistory[sidebarHistoryIndex]
        sidebarAttachedViewID = entry.attachedViewID
        sidebarSelection = entry.selection
        isNavigatingSidebarHistory = false
        #endif
    }

    private var activeNotePathForCommands: String? {
        if !usesSidebarNavigation {
            if let last = compactNavPath.last {
                switch last {
                case .file(let path, _, _):
                    return store.exists(path) ? path : nil
                case .newDraft, .search:
                    return nil
                }
            }
            switch sidebarSelection ?? .home {
            case .home:
                return store.exists(WorkspacePath.rootReadme) ? WorkspacePath.rootReadme : nil
            case .note(let path):
                return store.exists(path) ? path : nil
            case .newDraft, .search, .agent, .web:
                return nil
            }
        }

        if let last = splitDetailNavPath.last {
            switch last {
            case .file(let path, _, _):
                return store.exists(path) ? path : nil
            case .newDraft, .search:
                return nil
            }
        }

        let currentSelection: WorkspaceSidebarSelection
        #if targetEnvironment(macCatalyst)
        currentSelection = layoutController.activeSelection
        #else
        currentSelection = sidebarSelection ?? .home
        #endif

        switch currentSelection {
        case .home:
            return store.exists(WorkspacePath.rootReadme) ? WorkspacePath.rootReadme : nil
        case .note(let path):
            return store.exists(path) ? path : nil
        case .newDraft, .search, .agent, .web:
            return nil
        }
    }

    private var isShowingNewDraftForCommands: Bool {
        if !usesSidebarNavigation {
            if let last = compactNavPath.last {
                if case .newDraft = last { return true }
                return false
            }
            if case .newDraft = (sidebarSelection ?? .home) { return true }
            return false
        }
        if let last = splitDetailNavPath.last {
            if case .newDraft = last { return true }
            return false
        }
        let currentSelection: WorkspaceSidebarSelection
        #if targetEnvironment(macCatalyst)
        currentSelection = layoutController.activeSelection
        #else
        currentSelection = sidebarSelection ?? .home
        #endif
        if case .newDraft = currentSelection { return true }
        return false
    }

    private func saveActiveNote() {
        if let activePath = activeNotePathForCommands {
            NotificationCenter.default.post(
                name: .spitiSaveActiveNote,
                object: store,
                userInfo: ["path": activePath]
            )
            showCommandPaletteToast("Saved")
        } else if isShowingNewDraftForCommands {
            NotificationCenter.default.post(
                name: .spitiSaveActiveNote,
                object: store
            )
            if activeNotePathForCommands != nil {
                showCommandPaletteToast("Saved")
            }
        }
    }

    private func showCommandPaletteToast(_ message: String) {
        commandPaletteToastTask?.cancel()
        UIAccessibility.post(notification: .announcement, argument: message)
        if reduceMotion {
            commandPaletteToast = message
        } else {
            withAnimation(.easeOut(duration: 0.2)) {
                commandPaletteToast = message
            }
        }
        commandPaletteToastTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1800))
            guard !Task.isCancelled else { return }
            if reduceMotion {
                commandPaletteToast = nil
            } else {
                withAnimation(.easeIn(duration: 0.2)) {
                    commandPaletteToast = nil
                }
            }
        }
    }

    private func toggleLockFromCommandPalette(at path: String) {
        let document = NoteDocument(store.text(for: path))
        guard document.canBeUnlocked(by: store.roster, displayName: store.displayName) else { return }
        let nextLocked = !document.isLocked
        let locker = nextLocked ? store.currentMemberReference : nil
        do {
            let updated = try document.settingLocked(nextLocked, by: locker)
            store.edit(path, text: updated)
            if store.didFailSave(path) {
                commandPaletteAlertMessage = WorkspaceError.Save.localizedDescription
            } else {
                showCommandPaletteToast(nextLocked ? "Note locked" : "Note unlocked")
            }
        } catch {
            commandPaletteAlertMessage = error.localizedDescription
        }
    }

    private func executeAndOpenQuickAction(
        _ resolved: ResolvedPathQuickAction,
        sourcePaneID: UUID? = nil
    ) {
        do {
            let createdPath = try store.executeQuickAction(resolved)
            #if targetEnvironment(macCatalyst)
            if usesSidebarNavigation {
                let target: WorkspaceSidebarSelection = createdPath.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
                    ? .home
                    : .note(path: createdPath)
                let paneID = sourcePaneID ?? layoutController.activePaneID
                let size = macSplitContainerSize.width > 0 ? macSplitContainerSize : nil
                switch resolved.action.openMode {
                case .splitRight:
                    if !layoutController.splitPane(
                        id: paneID,
                        axis: .vertical,
                        opening: target,
                        autoFocus: true,
                        availableSize: size
                    ) {
                        pendingAutoFocusPath = createdPath
                        layoutController.updatePane(id: paneID) {
                            $0.pendingAutoFocusPath = createdPath
                        }
                        layoutController.navigatePane(id: paneID, to: target)
                    }
                case .splitBelow:
                    if !layoutController.splitPane(
                        id: paneID,
                        axis: .horizontal,
                        opening: target,
                        autoFocus: true,
                        availableSize: size
                    ) {
                        pendingAutoFocusPath = createdPath
                        layoutController.updatePane(id: paneID) {
                            $0.pendingAutoFocusPath = createdPath
                        }
                        layoutController.navigatePane(id: paneID, to: target)
                    }
                case .newTab:
                    layoutController.createTab(opening: target, autoFocus: true)
                case .currentPane:
                    pendingAutoFocusPath = createdPath
                    layoutController.updatePane(id: paneID) {
                        $0.pendingAutoFocusPath = createdPath
                    }
                    layoutController.navigatePane(id: paneID, to: target)
                }
                return
            }
            #endif
            if usesSidebarNavigation {
                pendingAutoFocusPath = createdPath
                splitDetailNavPath = []
                navigateSidebar(to: .note(path: createdPath))
            } else {
                compactNavPath.append(.file(path: createdPath, autoFocus: true))
            }
        } catch {
            commandPaletteAlertMessage = error.localizedDescription
        }
    }

    private func buildCommandPaletteItems() -> [WorkspaceCommandItem] {
        var items: [WorkspaceCommandItem] = []

        // Contextual path-specific Quick Actions
        let contextualQuickActions = store.resolvedQuickActions(
            forNotePath: activeNotePathForCommands,
            surface: .commandPalette
        )
        for resolved in contextualQuickActions {
            let propKeywords = resolved.action.properties.flatMap { spec -> [String] in
                var tokens = [spec.key]
                if let val = spec.defaultValue { tokens.append(val) }
                return tokens
            }
            items.append(WorkspaceCommandItem(
                id: "quick-action.\(resolved.definedAtScopePath.lowercased()).\(resolved.action.id.lowercased())",
                title: resolved.action.name,
                subtitle: resolved.displayTargetPath,
                category: .quickActions,
                systemImage: resolved.action.icon,
                keywords: ["quick action", "new", "create", resolved.action.targetPath] + propKeywords,
                perform: {
                    executeAndOpenQuickAction(resolved)
                }
            ))
        }

        // Contextual active-note commands
        if let activePath = activeNotePathForCommands {
            let relativePath = CommandPalettePathFormatter.relativePath(for: activePath)
            let fullPath = CommandPalettePathFormatter.fullFilePath(
                for: activePath,
                mirrorFolderURL: store.markdownFolderURL
            )
            let wikilink = CommandPalettePathFormatter.wikilink(for: activePath)
            let spitiLink = CommandPalettePathFormatter.spitiLink(for: activePath, groupID: store.groupID)
            let pinned = store.isPinned(path: activePath)
            let document = NoteDocument(store.text(for: activePath))
            let isLocked = document.isLocked
            let canUnlock = document.canBeUnlocked(by: store.roster, displayName: store.displayName)

            items.append(WorkspaceCommandItem(
                id: "note.save",
                title: "Save Note",
                subtitle: relativePath,
                category: .note,
                systemImage: "square.and.arrow.down",
                keywords: ["save", "note", "flush", "sync", "hook"],
                hotkeyAction: .saveNote,
                perform: {
                    saveActiveNote()
                }
            ))

            items.append(WorkspaceCommandItem(
                id: "copy-relative-path",
                title: "Copy Relative File Path",
                subtitle: relativePath,
                category: .clipboard,
                systemImage: "doc.on.doc",
                keywords: ["copy", "path", "relative", "file", "markdown"],
                perform: {
                    UIPasteboard.general.string = relativePath
                    showCommandPaletteToast("Copied relative path")
                }
            ))

            items.append(WorkspaceCommandItem(
                id: "copy-full-path",
                title: "Copy Full File Path",
                subtitle: fullPath,
                category: .clipboard,
                systemImage: "doc.on.clipboard",
                keywords: ["copy", "full", "absolute", "path", "mirror", "disk", "file"],
                perform: {
                    UIPasteboard.general.string = fullPath
                    showCommandPaletteToast("Copied full file path")
                }
            ))

            items.append(WorkspaceCommandItem(
                id: "copy-wikilink",
                title: "Copy Wikilink",
                subtitle: wikilink,
                category: .clipboard,
                systemImage: "link",
                keywords: ["copy", "wiki", "wikilink", "link", "reference"],
                perform: {
                    UIPasteboard.general.string = wikilink
                    showCommandPaletteToast("Copied wikilink")
                }
            ))

            items.append(WorkspaceCommandItem(
                id: "copy-spiti-link",
                title: "Copy Spiti Link",
                subtitle: "spiti://note?…",
                category: .clipboard,
                systemImage: "link.circle",
                keywords: ["copy", "spiti", "deep link", "url", "uri", "link"],
                perform: {
                    UIPasteboard.general.string = spitiLink
                    showCommandPaletteToast("Copied Spiti link")
                }
            ))

            items.append(WorkspaceCommandItem(
                id: "copy-markdown",
                title: "Copy Markdown Content",
                subtitle: relativePath,
                category: .clipboard,
                systemImage: "doc.plaintext",
                keywords: ["copy", "markdown", "md", "content", "source", "text"],
                perform: {
                    UIPasteboard.general.string = store.text(for: activePath)
                    showCommandPaletteToast("Copied Markdown content")
                }
            ))

            items.append(WorkspaceCommandItem(
                id: "toggle-pin-note",
                title: pinned ? "Unpin Note" : "Pin Note",
                subtitle: relativePath,
                category: .note,
                systemImage: pinned ? "pin.slash" : "pin",
                keywords: ["pin", "unpin", "favorite", "sidebar"],
                perform: {
                    do {
                        try sync.setPinned(!pinned, path: activePath)
                    } catch {
                        commandPaletteAlertMessage = error.localizedDescription
                    }
                }
            ))

            if !isLocked || canUnlock {
                items.append(WorkspaceCommandItem(
                    id: "toggle-lock-note",
                    title: isLocked ? "Unlock Note" : "Lock Note",
                    subtitle: relativePath,
                    category: .note,
                    systemImage: isLocked ? "lock.open" : "lock",
                    keywords: ["lock", "unlock", "protect", "readonly"],
                    perform: {
                        toggleLockFromCommandPalette(at: activePath)
                    }
                ))
            }

            items.append(WorkspaceCommandItem(
                id: "page-settings",
                title: "Page Settings",
                subtitle: relativePath,
                category: .note,
                systemImage: "slider.horizontal.3",
                keywords: ["page", "settings", "properties", "views", "versions", "history"],
                perform: {
                    commandPalettePageSettingsPath = activePath
                }
            ))

            if !isLocked && activePath.caseInsensitiveCompare(WorkspacePath.rootReadme) != .orderedSame {
                items.append(WorkspaceCommandItem(
                    id: "delete-note",
                    title: "Delete Note",
                    subtitle: relativePath,
                    category: .note,
                    systemImage: "trash",
                    keywords: ["delete", "remove", "trash"],
                    isDestructive: true,
                    perform: {
                        commandPaletteDeletePath = activePath
                    }
                ))
            }
        }

        // Global workspace commands
        items.append(WorkspaceCommandItem(
            id: "new-note",
            title: "New Note",
            subtitle: activeNewNoteDirectory.isEmpty ? "In workspace root" : "In \(activeNewNoteDirectory)",
            category: .note,
            systemImage: "square.and.pencil",
            keywords: ["create", "draft", "document", "add"],
            hotkeyAction: .newNote,
            perform: {
                createNewNote(inDirectory: activeNewNoteDirectory)
            }
        ))

        items.append(WorkspaceCommandItem(
            id: "new-note-root",
            title: "New Note in Root",
            subtitle: "Create at top level",
            category: .note,
            systemImage: "doc.badge.plus",
            keywords: ["create", "root", "top level", "draft"],
            perform: {
                createNewNote(inDirectory: "")
            }
        ))

        items.append(WorkspaceCommandItem(
            id: "quick-open",
            title: "Quick Open",
            subtitle: "Jump to or create a note",
            category: .navigation,
            systemImage: "bolt.horizontal.circle",
            keywords: ["open", "jump", "switcher", "file"],
            hotkeyAction: .quickOpen,
            perform: {
                showingQuickOpen = true
            }
        ))

        items.append(WorkspaceCommandItem(
            id: "search-workspace",
            title: "Search Workspace",
            subtitle: "Find across all notes",
            category: .navigation,
            systemImage: "magnifyingglass",
            keywords: ["search", "find", "grep", "query"],
            hotkeyAction: .searchWorkspace,
            perform: {
                openSearch(tag: nil, focusField: true)
            }
        ))

        items.append(WorkspaceCommandItem(
            id: "go-home",
            title: "Go to Home",
            subtitle: WorkspacePath.rootReadme,
            category: .navigation,
            systemImage: "house",
            keywords: ["home", "readme", "root", "start"],
            hotkeyAction: .goHome,
            perform: {
                splitDetailNavPath = []
                compactNavPath = []
                navigateSidebar(to: .home)
            }
        ))

        // Saved Views (Todos, Calendar, Contacts, custom views)
        for view in store.allSavedViews {
            let viewPath = view.id
            items.append(WorkspaceCommandItem(
                id: "saved-view-\(viewPath)",
                title: "Open \(view.title)",
                subtitle: viewPath,
                category: .views,
                systemImage: view.systemIcon,
                keywords: ["view", "saved view", view.title, view.viewAs.rawValue],
                perform: {
                    openEntry(viewPath)
                }
            ))
        }

        if agentStore.isEnabled {
            items.append(WorkspaceCommandItem(
                id: "open-agent",
                title: "Open Agent",
                category: .navigation,
                systemImage: "sparkles",
                keywords: ["agent", "ai", "assistant", "chat"],
                hotkeyAction: .goAgent,
                perform: {
                    if usesSidebarNavigation {
                        splitDetailNavPath = []
                        navigateSidebar(to: .agent)
                    } else {
                        showingAgentSheet = true
                    }
                }
            ))
        }

        if canGoBack {
            items.append(WorkspaceCommandItem(
                id: "go-back",
                title: "Go Back",
                category: .navigation,
                systemImage: "chevron.left",
                keywords: ["back", "previous", "history"],
                hotkeyAction: .back,
                perform: {
                    goBackInSidebar()
                }
            ))
        }

        if canGoForward {
            items.append(WorkspaceCommandItem(
                id: "go-forward",
                title: "Go Forward",
                category: .navigation,
                systemImage: "chevron.right",
                keywords: ["forward", "next", "history"],
                hotkeyAction: .forward,
                perform: {
                    goForwardInSidebar()
                }
            ))
        }

        items.append(WorkspaceCommandItem(
            id: "open-settings",
            title: "Open Settings",
            category: .settings,
            systemImage: "gearshape",
            keywords: DevicePlatform.supportsHotkeysUI
                ? ["settings", "preferences", "hotkeys", "sync", "account"]
                : ["settings", "preferences", "sync", "account"],
            hotkeyAction: .settings,
            perform: openSettings
        ))

        // Group switching
        for entry in joinedGroups where entry.location != activeGroupLocation {
            items.append(WorkspaceCommandItem(
                id: "switch-group-\(entry.id)",
                title: "Switch Group: \(entry.name)",
                subtitle: "Switch active workspace",
                category: .groups,
                systemImage: "person.2",
                keywords: ["group", "switch", "workspace", "household", entry.name],
                perform: {
                    Task {
                        #if targetEnvironment(macCatalyst)
                        layoutController.flushAllPanes()
                        layoutController.persistImmediately()
                        webViewPool.evictAll()
                        #endif
                        do {
                            try await switchGroup(entry)
                        } catch {
                            commandPaletteAlertMessage = error.localizedDescription
                        }
                    }
                }
            ))
        }

        // Mac Catalyst layout & window commands
        #if targetEnvironment(macCatalyst)
        if let toggleSidebar = macToggleSidebarAction {
            items.append(WorkspaceCommandItem(
                id: "toggle-sidebar",
                title: "Toggle Sidebar",
                category: .window,
                systemImage: "sidebar.left",
                keywords: ["sidebar", "hide", "show", "navigation"],
                hotkeyAction: .toggleSidebar,
                perform: toggleSidebar
            ))
        }

        if let newTab = macNewTabAction {
            items.append(WorkspaceCommandItem(
                id: "new-tab",
                title: "New Tab",
                category: .window,
                systemImage: "plus.square.on.square",
                keywords: ["tab", "open", "new"],
                hotkeyAction: .newTab,
                perform: newTab
            ))
        }

        if let newBrowserTab = macNewBrowserTabAction {
            items.append(WorkspaceCommandItem(
                id: "open-browser-tab",
                title: "Open Browser Tab",
                subtitle: "Open a new in-app browser tab",
                category: .window,
                systemImage: "globe",
                keywords: ["browser", "web", "url", "tab", "open", "new", "safari", "http"],
                hotkeyAction: .newBrowserTab,
                perform: newBrowserTab
            ))
        }

        if let splitRight = macSplitVerticallyAction {
            items.append(WorkspaceCommandItem(
                id: "split-right",
                title: "Split Right",
                subtitle: "Split vertically",
                category: .window,
                systemImage: "rectangle.split.2x1",
                keywords: ["split", "right", "vertical", "pane"],
                hotkeyAction: .splitVertically,
                perform: splitRight
            ))
        }

        if let splitDown = macSplitHorizontallyAction {
            items.append(WorkspaceCommandItem(
                id: "split-down",
                title: "Split Down",
                subtitle: "Split horizontally",
                category: .window,
                systemImage: "rectangle.split.1x2",
                keywords: ["split", "down", "horizontal", "pane"],
                hotkeyAction: .splitHorizontally,
                perform: splitDown
            ))
        }

        if let closePaneOrTab = macClosePaneOrTabAction {
            items.append(WorkspaceCommandItem(
                id: "close-pane-or-tab",
                title: "Close Pane or Tab",
                category: .window,
                systemImage: "xmark.square",
                keywords: ["close", "pane", "tab"],
                hotkeyAction: .close,
                perform: closePaneOrTab
            ))
        }

        if let nextTab = macNextTabAction {
            items.append(WorkspaceCommandItem(
                id: "next-tab",
                title: "Next Tab",
                category: .window,
                systemImage: "arrow.right.square",
                keywords: ["tab", "next", "switch"],
                hotkeyAction: .nextTab,
                perform: nextTab
            ))
        }

        if let previousTab = macPreviousTabAction {
            items.append(WorkspaceCommandItem(
                id: "previous-tab",
                title: "Previous Tab",
                category: .window,
                systemImage: "arrow.left.square",
                keywords: ["tab", "previous", "switch"],
                hotkeyAction: .previousTab,
                perform: previousTab
            ))
        }

        items.append(WorkspaceCommandItem(
            id: "new-window",
            title: "New Window",
            category: .window,
            systemImage: "macwindow.badge.plus",
            keywords: ["window", "new", "open"],
            perform: {
                openWindow(id: "workspace")
            }
        ))
        #endif

        return items
    }
}

struct WorkspaceDestinationRouter: View {
    let destination: WorkspaceDestination
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    var searchQuery: Binding<String> = .constant("")
    var searchSelectedTags: Binding<Set<String>> = .constant([])
    var pendingSearchFocus: Binding<Bool> = .constant(false)
    let onNavigate: (WorkspaceDestination) -> Void
    let onNavigateBack: () -> Void
    let onJumpToHierarchy: (WorkspaceHierarchyTarget) -> Void
    let onOpenTagSearch: (String) -> Void
    var onOpenTreeSheet: (() -> Void)? = nil
    var onOpenSearch: (() -> Void)? = nil
    var onSavedViewCreated: ((SavedView) -> Void)? = nil

    var body: some View {
        switch destination {
        case .file(let path, let autoFocus, let pendingSubNote):
            WorkspaceDocumentScreen(
                path: path,
                pendingSubNote: pendingSubNote,
                isRoot: false,
                autoFocus: autoFocus,
                store: store,
                sync: sync,
                onNavigate: onNavigate,
                onNavigateBack: onNavigateBack,
                onJumpToHierarchy: onJumpToHierarchy,
                onOpenTagSearch: onOpenTagSearch,
                onOpenTreeSheet: onOpenTreeSheet,
                onOpenSearch: onOpenSearch
            )
            .id(destination)
        case .newDraft(let directory):
            WorkspaceDocumentScreen(
                path: nil,
                draftDirectory: directory,
                isRoot: false,
                autoFocus: true,
                store: store,
                sync: sync,
                onNavigate: onNavigate,
                onNavigateBack: onNavigateBack,
                onJumpToHierarchy: onJumpToHierarchy,
                onOpenTagSearch: onOpenTagSearch,
                onOpenTreeSheet: onOpenTreeSheet
            )
            .id(destination)
        case .search:
            WorkspaceSearchView(
                store: store,
                sync: sync,
                query: searchQuery,
                selectedTags: searchSelectedTags,
                pendingFocus: pendingSearchFocus,
                activeScope: .home,
                onSelectPath: { selectedPath in
                    onNavigate(.file(path: selectedPath, autoFocus: false))
                },
                onOpenTreeSheet: nil,
                onSavedViewCreated: onSavedViewCreated
            )
            .id(destination)
        }
    }
}

private struct WorkspaceDownloadStatus: View {
    @ObservedObject var download: WorkspaceDownload

    var body: some View {
        if let status = download.status {
            Group {
                if let notes = status.notes {
                    DisclosureGroup {
                        ProgressView(value: Double(notes.received), total: Double(notes.total))
                            .accessibilityLabel("Note download progress")
                        Text("\(notes.received) of \(notes.total) notes downloaded")
                            .accessibilityIdentifier("sync-download-count")
                    } label: {
                        heading(receiving: status.isReceiving)
                    }
                } else {
                    heading(receiving: status.isReceiving)
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color(.systemBackground))
        }
    }

    private func heading(receiving: Bool) -> some View {
        HStack(spacing: 8) {
            if receiving {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityHidden(true)
            }
            Text(receiving ? "Syncing group" : "Waiting to sync")
                .accessibilityIdentifier("sync-download-status")
        }
    }
}

enum NoteArchiveMenuAction: Equatable {
    case none
    case archive
    case unarchive
    case openArchivedParent(String)

    static func resolve(
        path: String,
        hasSavedDocument: Bool,
        isLocked: Bool,
        isDirectlyArchived: Bool,
        archivedAncestorPath: String?
    ) -> NoteArchiveMenuAction {
        guard hasSavedDocument,
              !isLocked,
              path.caseInsensitiveCompare(WorkspacePath.rootReadme) != .orderedSame else {
            return .none
        }
        if isDirectlyArchived {
            return .unarchive
        }
        if let ancestor = archivedAncestorPath {
            return .openArchivedParent(ancestor)
        }
        return .archive
    }
}

struct ArchivedNoteStatusBar: View {
    let isDirectlyArchived: Bool
    let ancestorTitle: String?
    let canUnarchive: Bool
    let onUnarchive: () -> Void
    let onOpenAncestor: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label(
                    isDirectlyArchived
                        ? "This item is archived."
                        : "Archived via \(ancestorTitle ?? "parent folder").",
                    systemImage: "archivebox"
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(2)

                Spacer(minLength: 8)

                if isDirectlyArchived && canUnarchive {
                    Button("Unarchive", action: onUnarchive)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("Unarchive")
                        .accessibilityIdentifier("archived-note-unarchive-button")
                } else if !isDirectlyArchived, let onOpenAncestor {
                    Button("Open \(ancestorTitle ?? "Parent")", action: onOpenAncestor)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel("Open \(ancestorTitle ?? "Parent")")
                        .accessibilityIdentifier("archived-note-open-ancestor-button")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemGroupedBackground))
            Divider()
        }
        .accessibilityIdentifier("archived-note-status-bar")
    }
}

struct WorkspaceDocumentScreen: View {
    let initialPath: String?
    let draftDirectory: String?
    let pendingSubNote: PendingSubNote?
    let isRoot: Bool
    let autoFocus: Bool
    let showsBackButton: Bool
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let onNavigate: (WorkspaceDestination) -> Void
    let onNavigateBack: () -> Void
    let onJumpToHierarchy: (WorkspaceHierarchyTarget) -> Void
    let onOpenTagSearch: (String) -> Void
    let onDraftCommitted: ((String) -> Void)?
    let onOpenTreeSheet: (() -> Void)?
    let onOpenSearch: (() -> Void)?
    let isActivePane: Bool
    let embedsToolbarInPaneHeader: Bool
    let paneDragID: String?
    let paneHeaderLeading: AnyView?
    let onClosePane: (() -> Void)?
    let onRegisterFlush: ((UUID, @escaping () -> Void) -> Void)?
    let onUnregisterFlush: ((UUID) -> Void)?
    let shouldKeepPresenceOpen: ((String) -> Bool)?
    let onRequestFocusPane: (() -> Void)?
    let externalAttachedViewID: String?
    let onSelectAttachedView: ((String?, Bool) -> Void)?
    let onOpenInSplit: ((String, Bool) -> Void)?

    @State private var activePath: String?
    @State private var draftBody: String
    @State private var pendingDraftSaveTask: Task<Void, Never>?
    @State private var pendingBeginViewingTask: Task<Void, Never>?
    @State private var focusTitleTrigger = 0
    @State private var focusEditorTrigger = 0
    @State private var editorFlushHandle = EditorFlushHandle()
    @State private var hasEditedSinceLastExplicitSave = false
    @State private var isEditing: Bool
    @State private var reconciledUnlinkedPath: String?
    @State private var viewVisibilityToken = UUID()
    @State private var flushRegistrationToken = UUID()
    @State private var isEditorFocused = false
    @State private var showsProperties = false
    @State private var showsIconEditor = false
    @State private var showsPageSettings = false
    @State private var selectedAttachedViewID: String? = nil
    @State private var confirmsDelete = false
    @State private var noteActionIssue: String?
    @State private var pageLockIssue: String?
    @State private var lockToggleTrigger = 0
    @State private var saveErrorTrigger = 0
    @State private var saveRecoveredTrigger = 0

    // Photo capture & insertion state
    @State private var showingPhotoOptions = false
    @State private var showingPhotosPicker = false
    @State private var showingCamera = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var pendingInsertToken = 0
    @State private var pendingInsertText: String?
    @State private var lightboxItem: PhotoLightboxItem?

    @Environment(\.workspaceRunQuickAction) private var runQuickAction
    @Environment(\.workspaceConsumeAutoFocus) private var consumeAutoFocus
    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceBreadcrumbTitle) private var breadcrumbTitle
    #endif

    @Environment(\.openURL) private var openURL
    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceOpenWebLink) private var openWebLink
    #endif
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize

    init(
        path: String?,
        draftDirectory: String? = nil,
        pendingSubNote: PendingSubNote? = nil,
        isRoot: Bool,
        autoFocus: Bool,
        showsBackButton: Bool = true,
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        onNavigate: @escaping (WorkspaceDestination) -> Void,
        onNavigateBack: @escaping () -> Void,
        onJumpToHierarchy: @escaping (WorkspaceHierarchyTarget) -> Void,
        onOpenTagSearch: @escaping (String) -> Void,
        onDraftCommitted: ((String) -> Void)? = nil,
        onOpenTreeSheet: (() -> Void)? = nil,
        onOpenSearch: (() -> Void)? = nil,
        isActivePane: Bool = true,
        embedsToolbarInPaneHeader: Bool = false,
        paneDragID: String? = nil,
        paneHeaderLeading: AnyView? = nil,
        onClosePane: (() -> Void)? = nil,
        onRegisterFlush: ((UUID, @escaping () -> Void) -> Void)? = nil,
        onUnregisterFlush: ((UUID) -> Void)? = nil,
        shouldKeepPresenceOpen: ((String) -> Bool)? = nil,
        onRequestFocusPane: (() -> Void)? = nil,
        externalAttachedViewID: String? = nil,
        onSelectAttachedView: ((String?, Bool) -> Void)? = nil,
        onOpenInSplit: ((String, Bool) -> Void)? = nil
    ) {
        self.initialPath = path
        self.draftDirectory = draftDirectory
        self.pendingSubNote = pendingSubNote
        self.isRoot = isRoot
        self.autoFocus = autoFocus
        self.showsBackButton = showsBackButton
        self.store = store
        self.sync = sync
        self.onNavigate = onNavigate
        self.onNavigateBack = onNavigateBack
        self.onJumpToHierarchy = onJumpToHierarchy
        self.onOpenTagSearch = onOpenTagSearch
        self.onDraftCommitted = onDraftCommitted
        self.onOpenTreeSheet = onOpenTreeSheet
        self.onOpenSearch = onOpenSearch
        self.isActivePane = isActivePane
        self.embedsToolbarInPaneHeader = embedsToolbarInPaneHeader
        self.paneDragID = paneDragID
        self.paneHeaderLeading = paneHeaderLeading
        self.onClosePane = onClosePane
        self.onRegisterFlush = onRegisterFlush
        self.onUnregisterFlush = onUnregisterFlush
        self.shouldKeepPresenceOpen = shouldKeepPresenceOpen
        self.onRequestFocusPane = onRequestFocusPane
        self.externalAttachedViewID = externalAttachedViewID
        self.onSelectAttachedView = onSelectAttachedView
        self.onOpenInSplit = onOpenInSplit
        let isUnwrittenSubNote = pendingSubNote != nil
            && !(path.map { store.exists($0) || store.didFailSave($0) } ?? false)
        let resolvedInitialPath = isUnwrittenSubNote ? nil : path
        let initialAutoExpandProperties: Bool = {
            guard autoFocus, let resolvedInitialPath, store.exists(resolvedInitialPath) else { return false }
            let doc = NoteDocument(store.text(for: resolvedInitialPath))
            guard !doc.isLocked, !doc.isView else { return false }
            let allowed = store.allowedPropertyValues(forNotePath: resolvedInitialPath, noteType: doc.noteType)
            guard !allowed.isEmpty else { return false }
            return doc.customProperties.contains { prop in
                allowed[prop.id] != nil && prop.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }()
        _activePath = State(initialValue: resolvedInitialPath)
        _draftBody = State(initialValue: pendingSubNote?.initialBody ?? "")
        _isEditing = State(initialValue: autoFocus || path == nil || isUnwrittenSubNote)
        _showsProperties = State(initialValue: initialAutoExpandProperties)
    }

    private var canCapturePhotoWithCamera: Bool {
        #if !targetEnvironment(macCatalyst)
        UIImagePickerController.isSourceTypeAvailable(.camera)
        #else
        false
        #endif
    }

    private var deviceLabel: String {
        (ProcessInfo.processInfo.isiOSAppOnMac || ProcessInfo.processInfo.isMacCatalystApp) ? "Mac" : "iPhone"
    }

    private var effectivePath: String {
        if let activePath { return activePath }
        if let initialPath { return initialPath }
        let dir = draftDirectory ?? ""
        return dir.isEmpty ? "__draft__.md" : "\(dir)/__draft__.md"
    }

    private var isDraft: Bool {
        activePath == nil
    }

    private var currentSource: String {
        guard let activePath else { return draftBody }
        return store.text(for: activePath)
    }

    private var isContact: Bool {
        guard activePath != nil else { return false }
        return NoteDocument(currentSource).isContact
    }

    private var currentDirectory: String {
        if let path = activePath ?? initialPath {
            return WorkspacePath.companionDirectory(for: path)
        }
        return draftDirectory ?? ""
    }

    private struct DocumentRouteKey: Equatable {
        let initialPath: String?
        let draftDirectory: String?
        let pendingSubNoteParentPath: String?
        let pendingSubNoteTitle: String?
    }

    private var documentRouteKey: DocumentRouteKey {
        DocumentRouteKey(
            initialPath: initialPath,
            draftDirectory: draftDirectory,
            pendingSubNoteParentPath: pendingSubNote?.parentPath,
            pendingSubNoteTitle: pendingSubNote?.title
        )
    }

    private func documentScopeHeader(for summary: NoteSummary) -> (title: String, isFilenameFallback: Bool) {
        if let activePath {
            let scope = WorkspaceScope(rootPath: activePath)
            if scope.isHome {
                return (summary.isUntitled ? "Home" : summary.title, false)
            }
            if !summary.isUntitled {
                return (summary.title, false)
            }
            let fallback = store.index.entry(forPath: scope.rootPath)?.title
                ?? WorkspacePath.displayName(for: scope.rootPath)
            return (fallback, false)
        }
        if let pendingSubNote {
            let fallback = pendingSubNote.title.isEmpty ? "New Note" : pendingSubNote.title
            return (summary.isUntitled ? fallback : summary.title, false)
        }
        return (summary.isUntitled ? "New Note" : summary.title, false)
    }

    private func navTitle(for summary: NoteSummary, isContact: Bool) -> String {
        guard let path = activePath ?? initialPath else { return "New Note" }
        if isRoot || isContact {
            if !summary.isUntitled {
                return summary.title.count > 24 ? String(summary.title.prefix(23)) + "…" : summary.title
            }
            return WorkspacePath.displayName(for: path)
        }
        let stem = WorkspacePath.fileStem(for: path)
        return stem.count > 24 ? String(stem.prefix(23)) + "…" : stem
    }

    private func scheduleBeginViewing(path: String) {
        pendingBeginViewingTask?.cancel()
        let token = viewVisibilityToken
        pendingBeginViewingTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            store.beginViewing(token: token, path: path)
        }
    }

    private func cancelPendingBeginViewing() {
        pendingBeginViewingTask?.cancel()
        pendingBeginViewingTask = nil
    }

    var body: some View {
        #if DEBUG && targetEnvironment(simulator)
        let _ = IdleRenderReview.record(isRoot ? "home" : "note")
        #endif
        let _ = store.revisionTick
        let assetTick = store.assetRevisionTick
        let document = NoteDocument(currentSource)
        Group {
            if let activePath, document.isView {
                SavedViewDetailView(
                    store: store,
                    sync: sync,
                    viewID: activePath,
                    onOpenPage: { targetPath in
                        onNavigate(.file(path: targetPath, autoFocus: false))
                    },
                    onOpenPageInEditMode: { targetPath in
                        onNavigate(.file(path: targetPath, autoFocus: true))
                    },
                    onOpenPageInSplit: onOpenInSplit,
                    onOpenSubNote: { draft in
                        onNavigate(.file(
                            path: store.proposedSubNotePath(for: draft),
                            autoFocus: true,
                            pendingSubNote: draft
                        ))
                    },
                    onJumpToHome: {
                        onJumpToHierarchy(.note(path: WorkspacePath.rootReadme))
                    },
                    onOpenTagSearch: onOpenTagSearch,
                    onOpenTreeSheet: onOpenTreeSheet
                )
                .id(activePath)
            } else {
                regularDocumentBody(document: document, assetTick: assetTick)
            }
        }
        .onChange(of: documentRouteKey) { _, _ in
            handleDocumentRouteChange()
        }
        .onReceive(NotificationCenter.default.publisher(for: .spitiSaveActiveNote)) { notification in
            if let senderStore = notification.object as? WorkspaceStore, senderStore !== store {
                return
            }
            #if targetEnvironment(macCatalyst)
            guard isActivePane else { return }
            #endif
            let requestedPath = notification.userInfo?["path"] as? String
            if let requestedPath {
                guard activePath == requestedPath else { return }
            } else if !isDraft {
                return
            }
            editorFlushHandle.flush?()
            if isDraft { commitDraftIfReady(force: true) }
            if let activePath {
                markExplicitSave(for: activePath, force: true)
            }
        }
    }

    private func markExplicitSave(for path: String, force: Bool) {
        guard force || hasEditedSinceLastExplicitSave else { return }
        editorFlushHandle.flush?()
        if isDraft { commitDraftIfReady(force: true) }
        store.markNoteSaved(path)
        hasEditedSinceLastExplicitSave = false
    }

    private func handleDocumentRouteChange() {
        // If we just committed a draft to `initialPath`, `activePath` already matches it.
        if let targetPath = initialPath, activePath == targetPath {
            return
        }
        editorFlushHandle.flush?()
        pendingDraftSaveTask?.cancel()
        pendingDraftSaveTask = nil
        if isDraft { commitDraftIfReady(force: true) }
        if let oldPath = activePath {
            markExplicitSave(for: oldPath, force: false)
            sync.hideNote(oldPath)
        }
        showsProperties = false
        showsIconEditor = false
        if onSelectAttachedView == nil {
            selectedAttachedViewID = nil
        }
        showsPageSettings = false
        confirmsDelete = false
        reconciledUnlinkedPath = nil

        let isUnwrittenSubNote = pendingSubNote != nil
            && !(initialPath.map { store.exists($0) || store.didFailSave($0) } ?? false)
        let nextActivePath = isUnwrittenSubNote ? nil : initialPath
        let nextDraftBody = pendingSubNote?.initialBody ?? ""
        let nextDocument = nextActivePath.map { NoteDocument(store.text(for: $0)) }
        let nextIsLocked = nextDocument?.isLocked ?? false
        let nextIsView = nextDocument?.isView ?? false
        let nextIsEditing = !nextIsLocked && !nextIsView && (autoFocus || initialPath == nil || isUnwrittenSubNote)
        let shouldAutoExpandProperties: Bool = {
            guard autoFocus, !nextIsLocked, !nextIsView, let nextActivePath, let nextDocument else { return false }
            let allowed = store.allowedPropertyValues(forNotePath: nextActivePath, noteType: nextDocument.noteType)
            guard !allowed.isEmpty else { return false }
            return nextDocument.customProperties.contains { prop in
                allowed[prop.id] != nil && prop.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }()

        activePath = nextActivePath
        draftBody = nextDraftBody
        isEditing = nextIsEditing
        if shouldAutoExpandProperties {
            showsProperties = true
        }
        hasEditedSinceLastExplicitSave = false
        if let nextActivePath, isActivePane, !nextIsLocked, !nextIsView {
            sync.showNote(nextActivePath, editing: false)
        }
        if autoFocus && !nextIsLocked && !nextIsView {
            if let nextActivePath {
                focusEditorTrigger += 1
                consumeAutoFocus?(nextActivePath)
            } else {
                focusTitleTrigger += 1
            }
        }
        if !nextIsView {
            onRegisterFlush?(flushRegistrationToken) {
                editorFlushHandle.flush?()
                if isDraft { commitDraftIfReady(force: true) }
            }
        }
    }

    private var effectiveAttachedViewID: String? {
        onSelectAttachedView != nil ? externalAttachedViewID : selectedAttachedViewID
    }

    private func selectAttachedView(_ nextID: String?, recordHistory: Bool = true) {
        if let onSelectAttachedView {
            onSelectAttachedView(nextID, recordHistory)
        } else {
            selectedAttachedViewID = nextID
        }
    }

    @ViewBuilder
    private func regularDocumentBody(document: NoteDocument, assetTick: Int) -> some View {
        let attachedViews = activePath != nil ? document.attachedViews : []
        let activeAttachedSpec = attachedViews.first { $0.id == effectiveAttachedViewID }
        let pageQuickActions: [ResolvedPathQuickAction] = {
            guard let activePath, !isDraft, activeAttachedSpec == nil else { return [] }
            return store.resolvedQuickActions(forNotePath: activePath, surface: .pageHeader)
        }()
        let isLocked = document.isLocked
        let documentIsContact = activePath != nil && document.isContact
        let summary = NoteSummary(text: document.body, pending: false, blocked: false, showsApproval: false)
        let titleText = navTitle(for: summary, isContact: documentIsContact)
        let saveFailed = activePath.map { store.didFailSave($0) } ?? false
        let hasSavedDocument = activePath.map { store.exists($0) } ?? false
        let unlinkedForMissingFile: [WorkspaceEntrySummary] = {
            guard let activePath,
                  !hasSavedDocument,
                  !saveFailed,
                  !documentIsContact else {
                return []
            }
            return store.index.directoryCards(forDocumentPath: activePath, excludingLinkedInBody: nil)
        }()
        let editorBody: String = {
            if let activePath, !unlinkedForMissingFile.isEmpty {
                return NoteMarkdown.synthesizedDirectoryBody(
                    forDocumentPath: activePath,
                    descendants: unlinkedForMissingFile
                )
            }
            return document.body
        }()
        let showsContactRenderer = documentIsContact && !isEditing && !isDraft && activeAttachedSpec == nil
        let interactionMode: EditorInteractionMode = {
            if isLocked { return .locked }
            return .editing
        }()
        let usesNativeLargeTitle = false
        let scopeHeader = documentScopeHeader(for: summary)
        let pageIconImage = store.noteIconImage(forPath: effectivePath, frontmatterIcon: document.icon)
        let inlinePageIconText: String? = {
            guard pageIconImage == nil,
                  let icon = document.icon,
                  !icon.isEmpty,
                  !WorkspacePath.isSupportedImagePath(icon) else {
                return nil
            }
            return icon
        }()

        let resolvedAppearance = store.resolvedAppearance(forNotePath: activePath).effective
        let hasCustomLargeTitleTypography = resolvedAppearance.effectiveHeadingFont != .default || resolvedAppearance.fontSize != .default
        let viewSwitcher: HostNoteViewSwitcher? = attachedViews.isEmpty ? nil : HostNoteViewSwitcher(
            views: attachedViews,
            selectedID: effectiveAttachedViewID,
            onSelect: { nextID in
                selectAttachedView(nextID, recordHistory: true)
            }
        )
        Group {
            if let activePath, let activeAttachedSpec {
                SavedViewDetailView(
                    store: store,
                    sync: sync,
                    source: .attached(hostPath: activePath, spec: activeAttachedSpec),
                    onOpenPage: { targetPath in
                        onNavigate(.file(path: targetPath, autoFocus: false))
                    },
                    onOpenPageInEditMode: { targetPath in
                        onNavigate(.file(path: targetPath, autoFocus: true))
                    },
                    onOpenPageInSplit: onOpenInSplit,
                    onOpenSubNote: { draft in
                        onNavigate(.file(
                            path: store.proposedSubNotePath(for: draft),
                            autoFocus: true,
                            pendingSubNote: draft
                        ))
                    },
                    onJumpToHome: {
                        onJumpToHierarchy(.note(path: WorkspacePath.rootReadme))
                    },
                    onOpenTagSearch: onOpenTagSearch,
                    onOpenTreeSheet: onOpenTreeSheet,
                    hostViewSwitcher: embedsToolbarInPaneHeader ? nil : viewSwitcher
                )
            } else if showsContactRenderer {
                ContactDetailView(
                    store: store,
                    path: effectivePath,
                    document: document,
                    appearance: resolvedAppearance,
                    isLocked: isLocked,
                    pageIconImage: pageIconImage,
                    liveMarkers: isLocked ? [] : sync.liveMarkers,
                    liveHighlights: isLocked ? [] : sync.liveHighlights,
                    onOpenLinkedTarget: handleOpenLinkedTarget,
                    onOpenTag: onOpenTagSearch,
                    onRequestEdit: {
                        guard !isLocked else { return }
                        isEditing = true
                        focusEditorTrigger += 1
                    }
                )
            } else {
                segmentedEditor(
                    body: editorBody, interactionMode: interactionMode, document: document,
                    hasSavedDocument: hasSavedDocument, hasSyntheticBody: !unlinkedForMissingFile.isEmpty,
                    showsDocumentTitle: !usesNativeLargeTitle
                )
                .ignoresSafeArea(.container, edges: .bottom)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if saveFailed {
                    saveFailureBanner
                } else if isRoot && (store.folderUnavailable || sync.status == .approvalRequired) {
                    Label(store.folderUnavailable
                          ? "Notes folder unavailable. Reconnect it or choose a folder in Settings."
                          : "Sharing paused. Leave this group in Settings to join again.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color(.systemBackground))
                        .overlay(alignment: .bottom) { Divider() }
                        .accessibilityIdentifier("sync-status")
                } else if isRoot {
                    WorkspaceDownloadStatus(download: sync.download)
                }
                if let path = activePath, store.isArchived(path: path) {
                    let isDirect = store.isDirectlyArchived(path: path)
                    let ancestorPath = store.archivedAncestorPath(for: path)
                    let ancestorTitle = ancestorPath.map {
                        store.index.entry(forPath: $0)?.title ?? WorkspacePath.displayName(for: $0)
                    }
                    ArchivedNoteStatusBar(
                        isDirectlyArchived: isDirect,
                        ancestorTitle: ancestorTitle,
                        canUnarchive: !isLocked,
                        onUnarchive: {
                            performNoteAction {
                                try sync.setArchived(false, path: path)
                            }
                        },
                        onOpenAncestor: ancestorPath.map { target in
                            { onNavigate(.file(path: target, autoFocus: false)) }
                        }
                    )
                }
            }
        }
        .navigationTitle(usesNativeLargeTitle
            ? WorkspaceArchiveDisplay.titled(
                scopeHeader.title,
                isArchived: activePath.map { store.isArchived(path: $0) } ?? false
            )
            : "")
        .navigationBarTitleDisplayMode(usesNativeLargeTitle ? .large : .inline)
        .navigationBarBackButtonHidden(!isRoot && showsBackButton)
        #if !targetEnvironment(macCatalyst)
        .background {
            if !isRoot && showsBackButton {
                WorkspaceInteractiveBack()
            }
        }
        #endif
        .safeAreaBar(edge: .top, spacing: 0) {
            if embedsToolbarInPaneHeader {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        if let paneHeaderLeading {
                            paneHeaderLeading
                        }
                        Spacer(minLength: 8)
                        if !pageQuickActions.isEmpty, let runQuickAction {
                            QuickActionsToolbarControl(
                                actions: pageQuickActions,
                                compactStyle: true,
                                onRun: runQuickAction
                            )
                            .buttonStyle(.plain)
                        }
                        if let viewSwitcher {
                            HostNoteViewSwitcherMenu(switcher: viewSwitcher)
                                .menuStyle(.button)
                                .controlSize(.small)
                        }
                        if !isDraft && !isLocked && !sync.collaborators.isEmpty {
                            peopleMenu
                        }
                        if !isLocked && !isDraft && (isEditorFocused || (documentIsContact && isEditing)) {
                            Button("Done") {
                                editorFlushHandle.flush?()
                                if let activePath {
                                    markExplicitSave(for: activePath, force: true)
                                }
                                editorFlushHandle.dismissEditing?()
                                isEditing = false
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(Color.spitiAccent)
                            .controlSize(.small)
                            .accessibilityIdentifier("note-edit-toggle")
                        }
                        if let path = activePath {
                            Menu {
                                if documentIsContact && !isLocked && !isDraft && !isEditing {
                                    Button {
                                        isEditing = true
                                        focusEditorTrigger += 1
                                    } label: {
                                        Label("Edit", systemImage: "pencil")
                                    }
                                    .accessibilityIdentifier("note-edit-toggle")
                                }
                                if !pageQuickActions.isEmpty, let runQuickAction {
                                    ForEach(pageQuickActions) { resolved in
                                        Button {
                                            runQuickAction(resolved)
                                        } label: {
                                            Label(resolved.action.name, systemImage: resolved.action.icon)
                                        }
                                    }
                                    Divider()
                                }
                                let pinned = store.isPinned(path: path)
                                Button {
                                    performNoteAction {
                                        try sync.setPinned(!pinned, path: path)
                                    }
                                } label: {
                                    Label(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin")
                                }
                                archiveMenuItem(for: path, isLocked: isLocked, hasSavedDocument: hasSavedDocument)
                                Button { showsPageSettings = true } label: {
                                    Label("Settings", systemImage: "gearshape")
                                }
                                .accessibilityIdentifier("note-settings-action")
                                Button {
                                    NotificationCenter.default.post(name: .spitiOpenCommandPalette, object: nil)
                                } label: {
                                    Label("Command Palette…", systemImage: "command")
                                }
                                .accessibilityIdentifier("note-command-palette-action")
                                if hasSavedDocument && !isLocked {
                                    Divider()
                                    Button(role: .destructive) { confirmsDelete = true } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24, height: 24)
                            }
                            .menuStyle(.button)
                            .menuIndicator(.hidden)
                            .buttonStyle(.plain)
                            .tint(.primary)
                            .accessibilityLabel("Note Actions")
                            .accessibilityValue(isLocked ? "Locked" : "")
                            .accessibilityIdentifier("note-actions")
                        }
                        if let onClosePane {
                            Button(action: onClosePane) {
                                Image(systemName: "xmark")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24, height: 24)
                            }
                            .buttonStyle(.plain)
                            .help("Close Pane")
                            .accessibilityLabel("Close Pane")
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(isActivePane ? Color(.secondarySystemBackground) : Color(.systemBackground))
                    .draggable(paneDragID ?? "")
                    Divider()
                }
            }
        }
        .toolbar {
            if !embedsToolbarInPaneHeader {
            if usesNativeLargeTitle, (pageIconImage != nil || inlinePageIconText != nil || hasCustomLargeTitleTypography) {
                ToolbarItem(placement: .largeTitle) {
                    HStack(alignment: .center, spacing: 10) {
                        if let pageIconImage {
                            Image(uiImage: pageIconImage)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 34, height: 34)
                                .accessibilityHidden(true)
                        } else if let inlinePageIconText {
                            Text(inlinePageIconText)
                                .font(.system(size: 30))
                                .accessibilityHidden(true)
                        }
                        Text(scopeHeader.title)
                            .font(AppearanceTypography.titleSwiftUIFont(for: resolvedAppearance))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if !isRoot && showsBackButton {
                    let hierarchy = WorkspaceSidebarTree.navigationHierarchy(
                        forPath: activePath,
                        draftDirectory: draftDirectory,
                        in: store.index,
                        sidebarTree: store.sidebarTree
                    )
                    ToolbarItem(placement: .topBarLeading) {
                        BackHierarchyButton(
                            hierarchy: hierarchy.isEmpty ? nil : hierarchy,
                            onBack: {
                                if isDraft { commitDraftIfReady(force: true) }
                                onNavigateBack()
                            },
                            onSelectHierarchy: { target in
                                if isDraft { commitDraftIfReady(force: true) }
                                onJumpToHierarchy(target)
                            }
                        )
                    }
                } else if let onOpenTreeSheet {
                    ToolbarItem(placement: .topBarLeading) {
                        WorkspaceSidebarDrawerButton(action: onOpenTreeSheet)
                    }
                }
                #if targetEnvironment(macCatalyst)
                if showsBackButton, let breadcrumbTitle {
                    ToolbarSpacer(.fixed, placement: .topBarLeading)
                    ToolbarItem(placement: .topBarLeading) { breadcrumbTitle.view }
                        .sharedBackgroundVisibility(.hidden)
                }
                #endif
                if activeAttachedSpec == nil, !pageQuickActions.isEmpty, let runQuickAction {
                    ToolbarItem(placement: .topBarTrailing) {
                        QuickActionsToolbarControl(
                            actions: pageQuickActions,
                            compactStyle: false,
                            onRun: runQuickAction
                        )
                    }
                }
                if activeAttachedSpec == nil, let viewSwitcher {
                    ToolbarItem(placement: .topBarTrailing) {
                        HostNoteViewSwitcherMenu(switcher: viewSwitcher)
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if activeAttachedSpec == nil {
                        if !isDraft && !isLocked && !sync.collaborators.isEmpty {
                            peopleMenu
                        }
                        if let onOpenSearch, !isEditorFocused, !isDraft {
                            Button(action: onOpenSearch) {
                                Label("Search", systemImage: "magnifyingglass")
                            }
                            .accessibilityIdentifier("open-search-button")
                        }
                        if !isLocked && !isDraft && (isEditorFocused || (documentIsContact && isEditing)) {
                            Button("Done") {
                                editorFlushHandle.flush?()
                                if let activePath {
                                    markExplicitSave(for: activePath, force: true)
                                }
                                editorFlushHandle.dismissEditing?()
                                isEditing = false
                            }
                            .buttonStyle(.glassProminent)
                            .accessibilityIdentifier("note-edit-toggle")
                        }
                        if let path = activePath {
                            Menu {
                                #if DEBUG && targetEnvironment(simulator)
                                let _ = IdleRenderReview.record("note-actions")
                                #endif
                                if documentIsContact && !isLocked && !isDraft && !isEditing {
                                    Button {
                                        isEditing = true
                                        focusEditorTrigger += 1
                                    } label: {
                                        Label("Edit", systemImage: "pencil")
                                    }
                                    .accessibilityIdentifier("note-edit-toggle")
                                }
                                if !pageQuickActions.isEmpty, let runQuickAction {
                                    ForEach(pageQuickActions) { resolved in
                                        Button {
                                            runQuickAction(resolved)
                                        } label: {
                                            Label(resolved.action.name, systemImage: resolved.action.icon)
                                        }
                                    }
                                    Divider()
                                }
                                let pinned = store.isPinned(path: path)
                                Button {
                                    performNoteAction {
                                        try sync.setPinned(!pinned, path: path)
                                    }
                                } label: {
                                    Label(pinned ? "Unpin" : "Pin", systemImage: pinned ? "pin.slash" : "pin")
                                }
                                archiveMenuItem(for: path, isLocked: isLocked, hasSavedDocument: hasSavedDocument)
                                Button { showsPageSettings = true } label: {
                                    Label("Settings", systemImage: "gearshape")
                                }
                                .accessibilityIdentifier("note-settings-action")
                                Button {
                                    NotificationCenter.default.post(name: .spitiOpenCommandPalette, object: nil)
                                } label: {
                                    Label("Command Palette…", systemImage: "command")
                                }
                                .accessibilityIdentifier("note-command-palette-action")
                                if hasSavedDocument && !isLocked {
                                    Divider()
                                    Button(role: .destructive) { confirmsDelete = true } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                            } label: {
                                Label("Note Actions", systemImage: "ellipsis")
                            }
                            .accessibilityValue(isLocked ? "Locked" : "")
                            .accessibilityIdentifier("note-actions")
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $showsIconEditor) {
            NoteIconEditor(icon: document.icon) { icon in
                guard let activePath else { return }
                try saveMetadata(NotePropertiesView.Change.setIcon(icon).applying(to: currentSource), at: activePath)
            }
        }
        .sheet(isPresented: $showsPageSettings) {
            if let activePath {
                pageSettings(for: activePath, title: titleText)
            }
        }
        .confirmationDialog("Delete this note?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete Note", role: .destructive) {
                guard let activePath else { return }
                performNoteAction { try store.softDelete(activePath) }
            }
        } message: {
            Text("Linked notes will stay in the workspace.")
        }
        .alert("Couldn’t change note", isPresented: Binding(
            get: { noteActionIssue != nil },
            set: { if !$0 { noteActionIssue = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(noteActionIssue ?? "")
        }
        .confirmationDialog("Insert Photo", isPresented: $showingPhotoOptions, titleVisibility: .visible) {
            Button("Choose from Library") { showingPhotosPicker = true }
            if canCapturePhotoWithCamera {
                Button("Take Photo") { showingCamera = true }
            }
            Button("Cancel", role: .cancel) {}
        }
        .photosPicker(isPresented: $showingPhotosPicker, selection: $selectedPhotoItem, matching: .images)
        .onChange(of: selectedPhotoItem) { _, item in
            guard let item else { return }
            selectedPhotoItem = nil
            loadSelectedPhoto(item)
        }
        #if !targetEnvironment(macCatalyst)
        .fullScreenCover(isPresented: $showingCamera) {
            CameraPhotoPicker { image in
                attachImage(image)
            }
            .ignoresSafeArea()
        }
        #endif
        .fullScreenCover(item: $lightboxItem) { item in
            PhotoLightboxView(image: store.image(for: item.assetPath), title: item.alt)
        }
        .onAppear {
            onRegisterFlush?(flushRegistrationToken) {
                editorFlushHandle.flush?()
                if isDraft { commitDraftIfReady(force: true) }
            }
            reconcileUnlinkedDescendants()
            if let activePath {
                scheduleBeginViewing(path: activePath)
                if isActivePane && !isLocked {
                    sync.showNote(activePath, editing: isEditorFocused)
                }
                if autoFocus, let consumeAutoFocus {
                    let pathToConsume = activePath
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        consumeAutoFocus(pathToConsume)
                    }
                }
            }
        }
        .onChange(of: isActivePane) { _, active in
            if active {
                if let activePath, !isLocked {
                    sync.showNote(activePath, editing: isEditorFocused)
                }
            } else {
                editorFlushHandle.flush?()
                if isDraft { commitDraftIfReady(force: true) }
                if let activePath {
                    markExplicitSave(for: activePath, force: false)
                    if shouldKeepPresenceOpen?(activePath) != true {
                        sync.hideNote(activePath)
                    }
                }
            }
        }
        .onChange(of: activePath) { oldPath, newPath in
            if oldPath != nil && newPath != nil && oldPath != newPath && !autoFocus {
                isEditing = false
            }
            if let newPath {
                scheduleBeginViewing(path: newPath)
            } else {
                cancelPendingBeginViewing()
                store.endViewing(token: viewVisibilityToken)
            }
            reconcileUnlinkedDescendants(for: newPath)
        }
        .onChange(of: isLocked) { _, locked in
            if locked {
                isEditing = false
            }
            guard let activePath else { return }
            if locked {
                sync.hideNote(activePath)
            } else if isActivePane {
                sync.showNote(activePath, editing: isEditorFocused)
            }
        }
        .onChange(of: autoFocus) { _, shouldFocus in
            if shouldFocus && !isLocked {
                isEditing = true
                focusEditorTrigger += 1
            }
        }
        .onChange(of: isEditing) { _, editing in
            if !editing && !isContact {
                showsProperties = false
            }
        }
        .onDisappear {
            editorFlushHandle.flush?()
            onUnregisterFlush?(flushRegistrationToken)
            cancelPendingBeginViewing()
            store.endViewing(token: viewVisibilityToken)
            reconciledUnlinkedPath = nil
            isEditing = false
            pendingDraftSaveTask?.cancel()
            if isDraft { commitDraftIfReady(force: true) }
            if let activePath {
                markExplicitSave(for: activePath, force: false)
                if shouldKeepPresenceOpen?(activePath) != true {
                    sync.hideNote(activePath)
                }
            }
        }
        .onChange(of: saveFailed) { oldValue, newValue in
            if newValue && !oldValue { saveErrorTrigger += 1 }
            else if !newValue && oldValue { saveRecoveredTrigger += 1 }
        }
        .onChange(of: hasSavedDocument) { hadDocument, hasDocument in
            if !hadDocument && hasDocument, let activePath, pendingSubNote != nil, !isLocked {
                sync.showNote(activePath, editing: isEditorFocused)
            }
            if hadDocument && !hasDocument {
                if let activePath { sync.hideNote(activePath) }
                if !isRoot { onNavigateBack() }
            }
        }
        .sensoryFeedback(.selection, trigger: lockToggleTrigger)
        .sensoryFeedback(.error, trigger: saveErrorTrigger)
        .sensoryFeedback(.success, trigger: saveRecoveredTrigger)
    }

    private func loadSelectedPhoto(_ item: PhotosPickerItem) {
        Task { @MainActor in
            if let data = try? await item.loadTransferable(type: Data.self),
               let image = UIImage(data: data) {
                attachImage(image)
            }
        }
    }

    @ViewBuilder
    private func archiveMenuItem(for path: String, isLocked: Bool, hasSavedDocument: Bool) -> some View {
        let action = NoteArchiveMenuAction.resolve(
            path: path,
            hasSavedDocument: hasSavedDocument,
            isLocked: isLocked,
            isDirectlyArchived: store.isDirectlyArchived(path: path),
            archivedAncestorPath: store.archivedAncestorPath(for: path)
        )
        switch action {
        case .none:
            EmptyView()
        case .archive:
            Button {
                performNoteAction {
                    try sync.setArchived(true, path: path)
                }
            } label: {
                Label("Archive", systemImage: "archivebox")
            }
            .accessibilityIdentifier("note-archive-action")
        case .unarchive:
            Button {
                performNoteAction {
                    try sync.setArchived(false, path: path)
                }
            } label: {
                Label("Unarchive", systemImage: "tray.and.arrow.up")
            }
            .accessibilityIdentifier("note-unarchive-action")
        case .openArchivedParent(let ancestor):
            Button {
                onNavigate(.file(path: ancestor, autoFocus: false))
            } label: {
                Label("Open Archived Parent", systemImage: "arrow.up.forward.square")
            }
            .accessibilityIdentifier("note-open-archived-parent-action")
        }
    }

    private func segmentedEditor(
        body editorBody: String,
        interactionMode: EditorInteractionMode,
        document: NoteDocument,
        hasSavedDocument: Bool,
        hasSyntheticBody: Bool,
        showsDocumentTitle: Bool = true
    ) -> some View {
        let isLocked = document.isLocked
        let isArchivedNote = activePath.map { store.isArchived(path: $0) } ?? false
        let showsInlineProperties = !isDraft && (document.isContact || (showsProperties && !isLocked))
        return SegmentedNoteEditor(
            store: store,
            path: effectivePath,
            bodyText: editorBody,
            interactionMode: interactionMode,
            autoFocus: autoFocus && !isLocked,
            focusTitleTrigger: focusTitleTrigger,
            focusEditorTrigger: focusEditorTrigger,
            liveMarkers: (isDraft || isLocked) ? [] : sync.liveMarkers,
            liveHighlights: (isDraft || isLocked) ? [] : sync.liveHighlights,
            pendingInsertToken: pendingInsertToken,
            pendingInsertText: pendingInsertText,
            flushHandle: editorFlushHandle,
            showsProperties: showsInlineProperties,
            canShowProperties: !isDraft,
            propertiesSource: document.propertiesSource,
            workspacePropertyKeys: showsInlineProperties ? store.index.allPropertyKeys : [],
            autoHiddenPropertyKeys: store.autoHidePropertyKeys,
            appearance: store.resolvedAppearance(forNotePath: activePath).effective,
            roster: store.roster,
            isContact: document.isContact,
            pageIcon: document.icon,
            pageIconImage: store.noteIconImage(forPath: effectivePath, frontmatterIcon: document.icon),
            showsDocumentTitle: showsDocumentTitle,
            isArchived: isArchivedNote,
            onTapIcon: {
                if !isLocked { showsIconEditor = true }
            },
            onShowProperties: {
                if !isLocked { showsProperties = true }
            },
            onHideProperties: {
                showsProperties = false
            },
            onPropertyChange: { change in
                guard let activePath else { return }
                try saveMetadata(change.applying(to: currentSource), at: activePath)
            },
            imageProvider: { store.image(for: $0) },
            onEdit: { original, body in
                let latest = NoteDocument(currentSource)
                guard !latest.isLocked, !hasSavedDocument || store.exists(effectivePath) else { return false }
                guard latest.body.utf16.elementsEqual(original.utf16) ||
                    (!hasSavedDocument && hasSyntheticBody && editorBody.utf16.elementsEqual(original.utf16)) else {
                    noteActionIssue = "This note changed during editing. Please try that edit again."
                    return false
                }
                handleBodyEdit(body)
                return true
            },
            onOpenLinkedTarget: handleOpenLinkedTarget,
            onOpenCreatedPage: { target in
                guard let resolved = WorkspacePath.resolveLink(target, from: effectivePath, in: store.index.pathCatalog) else { return }
                onNavigate(.file(path: resolved, autoFocus: true))
            },
            onOpenPendingSubNote: handleCreateOrOpenSubNote,
            onOpenTag: onOpenTagSearch,
            onArchiveLink: { targetPath in
                performNoteAction {
                    try sync.setArchived(true, path: targetPath)
                }
            },
            onTapImage: { assetPath, alt in
                lightboxItem = PhotoLightboxItem(assetPath: assetPath, alt: alt)
            },
            onInsertPhoto: {
                guard !isLocked else { return }
                commitDraftIfReady(force: true)
                if canCapturePhotoWithCamera {
                    showingPhotoOptions = true
                } else {
                    showingPhotosPicker = true
                }
            },
            onDismissKeyboard: {
                if isEditing {
                    isEditing = false
                }
            },
            onRequestEdit: {
                guard !isLocked, !isDraft, !isEditing else { return }
                isEditing = true
                focusEditorTrigger += 1
            },
            onFocusChange: { focused in
                isEditorFocused = focused
                if focused {
                    onRequestFocusPane?()
                }
                if !focused && isDraft {
                    commitDraftIfReady(force: true)
                }
                if let activePath, isActivePane, !isLocked {
                    sync.showNote(activePath, editing: focused)
                }
            },
            onSelectionChange: { selection in
                if let activePath, !isLocked {
                    sync.updateLocalSelection(selection, for: activePath)
                }
            }
        )
    }

    private func reconcileUnlinkedDescendants(for path: String? = nil) {
        let targetPath = path ?? activePath
        guard let targetPath,
              reconciledUnlinkedPath != targetPath,
              store.exists(targetPath),
              !store.didFailSave(targetPath) else {
            return
        }
        let doc = NoteDocument(store.text(for: targetPath))
        guard !doc.isLocked, !doc.isContact else { return }

        reconciledUnlinkedPath = targetPath
        let unlinked = store.index.directoryCards(forDocumentPath: targetPath, excludingLinkedInBody: doc.body)
        guard !unlinked.isEmpty else { return }

        let links = unlinked.map { NoteMarkdown.directoryLinkItem(from: targetPath, entry: $0) }
        let result = NoteMarkdown.appendItems(links, toLastListIn: doc.body)
        let updatedSource = doc.replacingBody(with: result.markdown)
        if updatedSource != store.text(for: targetPath) {
            store.edit(targetPath, text: updatedSource)
        }
    }

    private func pageSettings(for path: String, title: String) -> some View {
        PageSettingsSheet(
            store: store,
            sync: sync,
            path: path,
            title: title,
            currentDirectory: currentDirectory,
            onToggleLock: {
                togglePageLock(at: path)
            },
            onSaveAttachedViews: { updatedSpecs in
                let updated = try NoteDocument(store.text(for: path)).settingAttachedViews(updatedSpecs)
                try saveMetadata(updated, at: path)
                if let currentSelected = effectiveAttachedViewID,
                   !updatedSpecs.contains(where: { $0.id == currentSelected }) {
                    selectAttachedView(nil, recordHistory: false)
                }
            },
            onRestoredVersion: {
                showsPageSettings = false
            }
        )
        .alert("Couldn’t change note", isPresented: Binding(
            get: { pageLockIssue != nil },
            set: { if !$0 { pageLockIssue = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(pageLockIssue ?? "")
        }
    }

    private func togglePageLock(at path: String) {
        editorFlushHandle.flush?()
        let document = NoteDocument(store.text(for: path))
        guard document.canBeUnlocked(by: store.roster, displayName: store.displayName) else { return }
        let nextLocked = !document.isLocked
        let locker = nextLocked ? store.currentMemberReference : nil
        do {
            try saveMetadata(document.settingLocked(nextLocked, by: locker), at: path)
            if nextLocked {
                if !document.isContact { showsProperties = false }
                isEditing = false
            }
            lockToggleTrigger += 1
        } catch {
            pageLockIssue = error.localizedDescription
        }
    }

    private func saveMetadata(_ source: String, at path: String) throws {
        store.edit(path, text: source)
        if store.didFailSave(path) { throw WorkspaceError.Save }
        hasEditedSinceLastExplicitSave = true
    }

    private func performNoteAction(_ action: () throws -> Void) {
        do { try action() }
        catch { noteActionIssue = error.localizedDescription }
    }

    private func attachImage(_ image: UIImage) {
        if isDraft && pendingSubNote == nil {
            commitDraftIfReady(force: true)
            if activePath == nil {
                activePath = store.createNote(inDirectory: currentDirectory, title: "Photo", body: draftBody)
            }
        }
        guard let markdown = store.savePhoto(image, forNotePath: effectivePath) else { return }
        pendingInsertText = markdown
        pendingInsertToken += 1
    }

    private func handleBodyEdit(_ newBody: String) {
        if let pendingSubNote, isDraft {
            draftBody = newBody
            let content = newBody.trimmingCharacters(in: .whitespacesAndNewlines)
            let prefilledTitle = pendingSubNote.initialBody.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty, content != prefilledTitle else { return }
            let target = store.proposedSubNotePath(for: pendingSubNote)
            activePath = target
            isEditing = true
            store.promotePendingSubNote(
                parentPath: pendingSubNote.parentPath,
                block: pendingSubNote.block,
                targetPath: target,
                initialText: newBody
            )
            hasEditedSinceLastExplicitSave = true
            return
        }
        if let activePath {
            let doc = NoteDocument(currentSource)
            if let promoted = doc.promotingLeadingInlineProperty(
                in: newBody,
                previousBody: doc.body,
                isContact: isContact,
                roster: store.roster
            ) {
                let promotedDoc = NoteDocument(promoted.source)
                sync.recordLocalBodyEdit(from: doc.body, to: promotedDoc.body, for: activePath)
                store.edit(activePath, text: promoted.source)
                hasEditedSinceLastExplicitSave = true
                return
            }
            sync.recordLocalBodyEdit(from: doc.body, to: newBody, for: activePath)
            store.edit(activePath, text: doc.replacingBody(with: newBody))
            hasEditedSinceLastExplicitSave = true
            return
        }
        // Deferred draft mode: save to `<currentDirectory>/<sluggified-title>.md` as soon as the title line is finished.
        draftBody = newBody
        hasEditedSinceLastExplicitSave = true
        if newBody.contains("\n") {
            pendingDraftSaveTask?.cancel()
            commitDraftIfReady(force: false)
            return
        }
        pendingDraftSaveTask?.cancel()
        let title = extractedDraftTitle(from: newBody)
        guard !title.isEmpty else { return }
        pendingDraftSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled else { return }
            commitDraftIfReady(force: false)
        }
    }

    private func commitDraftIfReady(force: Bool) {
        guard isDraft, pendingSubNote == nil else { return }
        let title = extractedDraftTitle(from: draftBody)
        guard !title.isEmpty else { return }
        if !force && title.count < 2 && !draftBody.contains("\n") { return }
        let created = store.createNote(inDirectory: currentDirectory, title: title, body: draftBody)
        var current = store.text(for: created)
        let createdDoc = NoteDocument(current)
        if let promoted = createdDoc.promotingLeadingInlineProperty(
            in: createdDoc.body,
            previousBody: "",
            isContact: false,
            roster: store.roster
        ) {
            current = promoted.source
            store.edit(created, text: current)
        }
        activePath = created
        isEditing = true
        sync.showNote(created, editing: isEditorFocused)
        onDraftCommitted?(created)
    }

    private func extractedDraftTitle(from text: String) -> String {
        let summary = NoteSummary(text: text, pending: false, blocked: false, showsApproval: false)
        if !summary.isUntitled { return summary.title }
        return text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? ""
    }

    private func handleCreateOrOpenSubNote(_ block: MarkdownBlock) {
        if isDraft { commitDraftIfReady(force: true) }
        guard let activePath, !NoteDocument(currentSource).isLocked else { return }
        let draft = PendingSubNote(parentPath: activePath, block: block)
        guard !draft.title.isEmpty else { return }
        onNavigate(.file(path: store.proposedSubNotePath(for: draft), autoFocus: true, pendingSubNote: draft))
    }

    private func handleOpenLinkedTarget(_ target: String, _ isExternal: Bool) {
        if isExternal, let url = URL(string: target) {
            #if targetEnvironment(macCatalyst)
            if let webURL = WorkspacePath.webURL(from: target), let openWebLink {
                if MacKeyModifiers.isCommandPressed {
                    MacKeyModifiers.clear()
                    openWebLink(webURL, .backgroundTab)
                    return
                }
                if MacKeyModifiers.isShiftPressed {
                    MacKeyModifiers.clear()
                    openWebLink(webURL, .splitVertical)
                    return
                }
            }
            #endif
            openURL(url)
            return
        }
        guard let resolved = WorkspacePath.resolveLink(target, from: effectivePath, in: store.index.pathCatalog) else { return }
        onNavigate(.file(path: resolved, autoFocus: !store.exists(resolved)))
    }

    private var saveFailureBanner: some View {
        let showDetailLine = !(typeSize.isAccessibilitySize && isEditorFocused)
        let message = VStack(alignment: .leading, spacing: 4) {
            Label("Couldn’t save changes", systemImage: "exclamationmark.triangle.fill")
                .font(typeSize.isAccessibilitySize ? .footnote.weight(.semibold) : .subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            if showDetailLine {
                Text("Your text is still here. Retry to save it to this device.")
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        let retryButton = Button("Retry") {
            guard let activePath else { return }
            store.retrySave(activePath)
        }
        .buttonStyle(.borderedProminent)
        .tint(HighContrastTint.accent)

        return Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    message
                    retryButton
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    message
                    Spacer(minLength: 8)
                    retryButton
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(.systemBackground))
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("save-failure-banner")
    }

    private var peopleMenu: some View {
        let peers = sync.collaborators
        let avatarFor: (PeerPresence) -> UIImage? = { peer in
            let data = store.roster?.avatarData(forPeerEndpoint: peer.endpoint, fallbackName: peer.name)
            return WorkspaceMedia.avatarImage(for: data)
        }
        let participants = peers.prefix(2).map { (name: $0.name, avatar: avatarFor($0)) }
        return Menu {
            ForEach(peers, id: \.endpoint) { peer in
                Label {
                    Text(peer.editing ? "\(peer.name), editing" : peer.name)
                } icon: {
                    Image(uiImage: CollaboratorColor.swatchImage(
                        for: peer.name,
                        avatar: avatarFor(peer)
                    ))
                }
            }
        } label: {
            Image(uiImage: CollaboratorColor.avatarStripImage(
                participants: participants,
                overflow: max(0, peers.count - participants.count),
                colorScheme: colorScheme
            ))
        }
        .accessibilityLabel("People in this note")
    }
}

#if !targetEnvironment(macCatalyst)
private struct WorkspaceInteractiveBack: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        private weak var edgeSwipe: UIGestureRecognizer?
        private weak var originalDelegate: (any UIGestureRecognizerDelegate)?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let gesture = navigationController?.interactivePopGestureRecognizer,
                  gesture.delegate !== self else { return }
            // UIKit disables swipe-to-pop when SwiftUI hides the system Back button.
            // The workspace supplies its own Back button with a page hierarchy menu.
            edgeSwipe = gesture
            originalDelegate = gesture.delegate
            gesture.delegate = self
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            if edgeSwipe?.delegate === self {
                edgeSwipe?.delegate = originalDelegate
            }
            edgeSwipe = nil
            originalDelegate = nil
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let navigationController, let topViewController = navigationController.topViewController,
                  navigationController.viewControllers.count > 1,
                  navigationController.transitionCoordinator == nil else { return false }
            return view.isDescendant(of: topViewController.view)
        }
    }
}
#endif

private struct BackHierarchyButton: View {
    let hierarchy: WorkspaceNavigationHierarchy?
    let onBack: () -> Void
    let onSelectHierarchy: (WorkspaceHierarchyTarget) -> Void

    @State private var showingHierarchy = false
    @State private var didTriggerLongPress = false

    var body: some View {
        Button {
            if showingHierarchy || didTriggerLongPress {
                didTriggerLongPress = false
                return
            }
            onBack()
        } label: {
            Image(systemName: "chevron.backward")
                .font(.body.weight(.semibold))
        }
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.4)
                .onEnded { _ in
                    guard hierarchy != nil else { return }
                    didTriggerLongPress = true
                    showingHierarchy = true
                }
        )
        .sensoryFeedback(.selection, trigger: showingHierarchy) { _, isPresented in
            isPresented
        }
        .onChange(of: showingHierarchy) { _, isPresented in
            if !isPresented {
                didTriggerLongPress = false
            }
        }
        .accessibilityLabel("Back")
        .accessibilityHint(hierarchy == nil ? "" : "Long press to view page hierarchy")
        .accessibilityIdentifier("nav-back-button")
        .accessibilityActions {
            if hierarchy != nil {
                Button("Show page hierarchy") {
                    showingHierarchy = true
                }
            }
        }
        .popover(isPresented: $showingHierarchy, arrowEdge: .top) {
            if let hierarchy {
                HierarchyTreePopover(hierarchy: hierarchy) { target in
                    showingHierarchy = false
                    if let target {
                        onSelectHierarchy(target)
                    }
                }
                .presentationCompactAdaptation(.popover)
            }
        }
    }
}

private struct HierarchyTreePopover: View {
    let hierarchy: WorkspaceNavigationHierarchy
    let onFinish: (WorkspaceHierarchyTarget?) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var iconWidth: CGFloat = 20

    private struct TreeRow: Identifiable {
        let id: String
        let item: WorkspaceHierarchyItem
        let depth: Int
    }

    private var rows: [TreeRow] {
        var result: [TreeRow] = []
        for (index, parent) in hierarchy.parents.enumerated() {
            result.append(TreeRow(id: "parent-\(index)-\(parent.title)", item: parent, depth: index))
        }
        let siblingDepth = hierarchy.parents.count
        for (index, sibling) in hierarchy.siblings.enumerated() {
            result.append(TreeRow(id: "sibling-\(index)-\(sibling.title)", item: sibling, depth: siblingDepth))
        }
        return result
    }

    var body: some View {
        let indentStep: CGFloat = typeSize.isAccessibilitySize ? 14 : 18
        let maxHeight: CGFloat = typeSize.isAccessibilitySize ? 420 : 340

        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(rows) { row in
                    let indent = CGFloat(min(row.depth, 5)) * indentStep
                    Button {
                        onFinish(row.item.isCurrent ? nil : row.item.target)
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            rowIcon(for: row.item)
                            Text(row.item.title)
                                .font(.body.weight(row.item.isCurrent ? .semibold : .regular))
                                .foregroundStyle(Color(.label))
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            if row.item.isCurrent {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(.leading, 12 + indent)
                        .padding(.trailing, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(row.item.isCurrent ? Color(.secondarySystemFill) : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(row.item.title)
                    .accessibilityValue(row.item.isCurrent ? "Current page, level \(row.depth + 1)" : "Level \(row.depth + 1)")
                    .accessibilityAddTraits(row.item.isCurrent ? .isSelected : [])
                }
            }
            .padding(8)
        }
        .frame(
            minWidth: typeSize.isAccessibilitySize ? 280 : 250,
            idealWidth: typeSize.isAccessibilitySize ? 320 : 280,
            maxWidth: 360
        )
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func rowIcon(for item: WorkspaceHierarchyItem) -> some View {
        if let icon = item.icon {
            Text(icon)
                .font(.body)
                .accessibilityHidden(true)
        } else {
            Image(systemName: item.systemImage)
                .font(.subheadline)
                .foregroundStyle(item.isCurrent ? Color(.label) : .secondary)
                .frame(minWidth: iconWidth, alignment: .center)
                .accessibilityHidden(true)
        }
    }
}
