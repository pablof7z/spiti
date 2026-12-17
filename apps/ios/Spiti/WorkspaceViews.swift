import NotesPeer
import PhotosUI
import SwiftUI

struct NewNoteDraft: Codable, Hashable, Sendable {
    let id: UUID
    let directory: String
    /// Optional explicit target path (e.g., from Quick Open "Create `projects/foo.md`").
    /// When nil, the path is derived on commit from the typed title or `fallbackSlug`.
    let explicitPath: String?
    /// Fallback filename slug when no explicit title is present (e.g., `"item"` or `"note"`).
    let fallbackSlug: String
    /// Initial full markdown (frontmatter + optional template body).
    let initialMarkdown: String
    /// Display title for pane/tab/breadcrumb chrome before the draft is committed.
    let displayTitle: String

    init(
        id: UUID = UUID(),
        directory: String,
        explicitPath: String? = nil,
        fallbackSlug: String = "note",
        initialMarkdown: String = "",
        displayTitle: String = "New Note"
    ) {
        self.id = id
        self.directory = directory
        self.explicitPath = explicitPath
        self.fallbackSlug = fallbackSlug
        self.initialMarkdown = initialMarkdown
        self.displayTitle = displayTitle
    }

    static func blank(inDirectory directory: String) -> NewNoteDraft {
        NewNoteDraft(directory: directory)
    }

    static func normalizedComparableBody(_ body: String) -> String {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "#" {
            return ""
        }
        return trimmed
    }

    static func extractedTitle(fromBody body: String) -> String {
        let summary = NoteSummary(text: body, pending: false, blocked: false, showsApproval: false)
        if !summary.isUntitled { return summary.title }
        return body
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty && $0 != "#" }) ?? ""
    }

    static func shouldCommit(initialMarkdown: String, currentMarkdown: String) -> Bool {
        if currentMarkdown == initialMarkdown {
            return false
        }
        let initialDoc = NoteDocument(initialMarkdown)
        let currentDoc = NoteDocument(currentMarkdown)
        if currentDoc.propertiesSource != initialDoc.propertiesSource {
            return true
        }
        let normalizedInitialBody = normalizedComparableBody(initialDoc.body)
        let normalizedCurrentBody = normalizedComparableBody(currentDoc.body)
        guard normalizedCurrentBody != normalizedInitialBody else {
            return false
        }
        if normalizedInitialBody.isEmpty {
            return !normalizedCurrentBody.isEmpty
        }
        return true
    }
}

private struct CreationDirectoryTarget: Identifiable, Hashable {
    let id = UUID()
    let directory: String
    var initialTitle: String = ""
}

private struct WorkspaceCreationSheetsModifier: ViewModifier {
    let store: WorkspaceStore
    let activeNewNoteDirectory: String
    @Binding var newContactTarget: CreationDirectoryTarget?
    @Binding var pendingContactPickerDirectory: String?
    @Binding var showingWorkspaceContactPicker: Bool
    @Binding var newViewTarget: CreationDirectoryTarget?
    @Binding var newViewErrorMessage: String?
    let onOpenEntry: (String) -> Void

    func body(content: Content) -> some View {
        content
            .sheet(item: $newContactTarget, onDismiss: {
                if pendingContactPickerDirectory != nil {
                    showingWorkspaceContactPicker = true
                }
            }) { target in
                NewContactSheet(
                    initialName: target.initialTitle,
                    onImportFromContacts: {
                        pendingContactPickerDirectory = target.directory
                    },
                    onCreate: { name, phone, email, role, notes in
                        let createdPath = store.createContact(
                            name: name,
                            phone: phone,
                            email: email,
                            role: role,
                            notes: notes,
                            inDirectory: target.directory
                        )
                        onOpenEntry(createdPath)
                    }
                )
            }
            .background(
                ContactPickerPresenter(isPresented: $showingWorkspaceContactPicker) { imported in
                    let directory = pendingContactPickerDirectory ?? activeNewNoteDirectory
                    pendingContactPickerDirectory = nil
                    let createdPath = store.createContact(
                        name: imported.name,
                        phone: imported.phone,
                        email: imported.email,
                        role: imported.role,
                        address: imported.address,
                        notes: imported.notes,
                        inDirectory: directory
                    )
                    onOpenEntry(createdPath)
                }
            )
            .sheet(item: $newViewTarget) { target in
                NewViewSheet(directory: target.directory, initialTitle: target.initialTitle) { view, pinToSidebar in
                    do {
                        let createdPath = try store.createViewNote(
                            view,
                            folder: target.directory,
                            pinForMe: pinToSidebar
                        )
                        onOpenEntry(createdPath)
                    } catch {
                        newViewErrorMessage = error.localizedDescription
                    }
                }
            }
            .alert(
                "Couldn’t Create View",
                isPresented: Binding(
                    get: { newViewErrorMessage != nil },
                    set: { if !$0 { newViewErrorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(newViewErrorMessage ?? "Please try again.")
            }
    }
}

enum WorkspaceDestination: Hashable {
    case file(path: String, autoFocus: Bool, pendingSubNote: PendingSubNote? = nil)
    case newDraft(NewNoteDraft)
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

private struct WorkspacePullDownQuickOpenKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    var workspacePullDownQuickOpen: (() -> Void)? {
        get { self[WorkspacePullDownQuickOpenKey.self] }
        set { self[WorkspacePullDownQuickOpenKey.self] = newValue }
    }
}

struct PullDownQuickOpenModifier: ViewModifier {
    let isEnabled: Bool
    @Environment(\.workspacePullDownQuickOpen) private var onPullDownQuickOpen
    @State private var overscroll: CGFloat = 0
    @State private var didTrigger = false

    private let cueStartOffset: CGFloat = 24
    private let triggerThreshold: CGFloat = 136

    private var progress: CGFloat {
        guard isEnabled, onPullDownQuickOpen != nil else { return 0 }
        let span = max(1, triggerThreshold - cueStartOffset)
        return min(1, max(0, (overscroll - cueStartOffset) / span))
    }

    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        content
        #else
        content
            .onScrollGeometryChange(for: CGFloat.self) { geo in
                max(0, -(geo.contentOffset.y + geo.contentInsets.top))
            } action: { _, nextOverscroll in
                overscroll = nextOverscroll
                guard isEnabled, let onPullDownQuickOpen else {
                    if nextOverscroll < 8 { didTrigger = false }
                    return
                }
                if nextOverscroll >= triggerThreshold && !didTrigger {
                    didTrigger = true
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    onPullDownQuickOpen()
                } else if nextOverscroll < 12 {
                    didTrigger = false
                }
            }
            .overlay(alignment: .top) {
                if progress > 0.02 {
                    let armed = progress >= 1 || didTrigger
                    HStack(spacing: 8) {
                        ZStack {
                            Circle()
                                .stroke(Color(.tertiaryLabel).opacity(0.35), lineWidth: 2)
                                .frame(width: 24, height: 24)
                            Circle()
                                .trim(from: 0, to: progress)
                                .stroke(
                                    armed ? Color(.label) : Color(.secondaryLabel),
                                    style: StrokeStyle(lineWidth: 2, lineCap: .round)
                                )
                                .rotationEffect(.degrees(-90))
                                .frame(width: 24, height: 24)
                            Image(systemName: "arrow.up.right.square")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(armed ? Color(.label) : Color(.secondaryLabel))
                        }
                        Text(armed ? "Quick Open" : "Pull for Quick Open")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(armed ? Color(.label) : Color(.secondaryLabel))
                    }
                    .scaleEffect(0.86 + 0.14 * progress)
                    .opacity(min(1, progress * 1.4))
                    .padding(.top, min(28, max(8, (overscroll - cueStartOffset) * 0.28)))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        #endif
    }
}

extension Notification.Name {
    static let spitiCreateNewNote = Notification.Name("app.pfer.spiti.createNewNote")
    static let spitiToggleSidebar = Notification.Name("app.pfer.spiti.toggleSidebar")
    static let spitiToggleProperties = Notification.Name("app.pfer.spiti.toggleProperties")
    static let spitiOpenCommandPalette = Notification.Name("app.pfer.spiti.openCommandPalette")
    static let spitiSaveActiveNote = Notification.Name("app.pfer.spiti.saveActiveNote")
}

struct WorkspaceRootView: View {
    @Environment(\.openURL) private var openURL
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
    var showsSidebar: Bool = true
    var initialDetachedTarget: DetachedWindowTarget? = nil
    var onDetachedTitleChange: ((String) -> Void)? = nil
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
        onDeepLinkNoteMissing: (() -> Void)? = nil,
        showsSidebar: Bool = true,
        initialDetachedTarget: DetachedWindowTarget? = nil,
        onDetachedTitleChange: ((String) -> Void)? = nil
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
        self.showsSidebar = showsSidebar
        self.initialDetachedTarget = initialDetachedTarget
        self.onDetachedTitleChange = onDetachedTitleChange
        #if targetEnvironment(macCatalyst)
        let pool = WorkspaceWebViewPool()
        let controller: WorkspaceLayoutController
        if let detached = initialDetachedTarget {
            controller = WorkspaceLayoutController(
                layoutStore: nil,
                initialSelection: detached.resolvedSidebarSelection,
                initialAttachedViewID: detached.attachedViewID,
                initialWebTitle: detached.selection.persistedWebTitle,
                initialAutoFocus: detached.autoFocus
            )
        } else {
            controller = WorkspaceLayoutController(layoutStore: store.layoutStore)
        }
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
    @State private var drawerPathSettingsTarget: SettingsPathTarget? = nil
    @State private var commandPaletteDeletePath: String? = nil
    @State private var commandPaletteAlertMessage: String? = nil
    @State private var newContactTarget: CreationDirectoryTarget? = nil
    @State private var pendingContactPickerDirectory: String? = nil
    @State private var showingWorkspaceContactPicker = false
    @State private var newViewTarget: CreationDirectoryTarget? = nil
    @State private var newViewErrorMessage: String? = nil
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
            case .newDraft(let draft):
                return draft.directory
            case .search:
                return ""
            }
        }
        switch sidebarSelection ?? .home {
        case .note(let path):
            return WorkspacePath.companionDirectory(for: path, in: store.index.pathCatalog)
        case .newDraft(let draft):
            return draft.directory
        case .home, .agent, .search, .web, .whatsNew, .pendingUpdates:
            return ""
        }
    }

    var body: some View {
        let commandActions = WorkspaceCommandActions(
            openQuickSwitcher: {
                if showingQuickOpen {
                    showingQuickOpen = false
                } else {
                    showingCommandPalette = false
                    showingQuickOpen = true
                }
            },
            openCommandPalette: {
                if showingCommandPalette {
                    showingCommandPalette = false
                } else {
                    showingQuickOpen = false
                    showingCommandPalette = true
                }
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
            newContact: {
                presentNewContact(inDirectory: activeNewNoteDirectory)
            },
            newView: {
                presentNewView(inDirectory: activeNewNoteDirectory)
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
            toggleProperties: macTogglePropertiesAction,
            toggleHiddenPaths: {
                store.toggleShowHiddenPaths()
            },
            isShowingHiddenPaths: store.showHiddenPaths,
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
                    onOpenQuickOpen: {
                        showingCommandPalette = false
                        showingQuickOpen = true
                    },
                    onOpenCommandPalette: {
                        showingQuickOpen = false
                        showingCommandPalette = true
                    },
                    onOpenEntry: openEntry,
                    onCreateNote: createNewNote(inDirectory:),
                    onCreateContact: presentNewContact(inDirectory:),
                    onCreateView: presentNewView(inDirectory:),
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
                    onSplitContainerSizeChange: { macSplitContainerSize = $0 },
                    showsSidebar: showsSidebar,
                    windowSceneID: windowSceneID,
                    onOpenInNewWindow: macOpenInNewWindowHandler
                )
                #if targetEnvironment(macCatalyst)
                .environment(\.workspaceWebViewPool, webViewPool)
                .environment(\.workspaceWindowSceneID, windowSceneID)
                #endif
            } else {
                ZStack {
                    compactUnifiedView
                        .environment(\.workspaceRunQuickAction, { resolved in
                            executeAndOpenQuickAction(resolved)
                        })
                        .environment(\.workspacePullDownQuickOpen, {
                            guard !showingTreeSheet,
                                  !showingQuickOpen,
                                  !showingCommandPalette,
                                  sidebarSelection != .search,
                                  compactNavPath.last != .search else { return }
                            showingQuickOpen = true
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
                        onCreateContact: { directory in
                            presentNewContact(inDirectory: directory)
                        },
                        onCreateView: { directory in
                            presentNewView(inDirectory: directory)
                        },
                        onRunQuickAction: { resolved in
                            executeAndOpenQuickAction(resolved)
                        },
                        onOpenAppearance: { path, title in
                            drawerPathSettingsTarget = LayeredSettingsResolver.target(forNotePath: path, title: title)
                        },
                        onOpenSearch: {
                            openSearch(tag: nil, focusField: false)
                        },
                        onOpenQuickOpen: {
                            showingCommandPalette = false
                            showingQuickOpen = true
                        },
                        onOpenCommandPalette: {
                            showingQuickOpen = false
                            showingCommandPalette = true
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
            layoutController.flushAllPanes()
            layoutController.persistImmediately()
            webViewPool.evictAll()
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
            if initialDetachedTarget?.draft == nil {
                layoutController.sanitizeAgainstStore(store, agentEnabled: initialAgentEnabled || agentStore.isEnabled)
            }
            sidebarSelection = layoutController.activeSelection
            publishDetachedTitleIfNeeded()
            if scenePhase == .active {
                openPendingWhatsNewTabIfNeeded()
            }
            #endif
            consumePendingDeepLink()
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
        .sheet(isPresented: compactQuickOpenSheetBinding) {
            quickOpenContent()
        }
        .sheet(isPresented: compactCommandPaletteSheetBinding, onDismiss: {
            let action = pendingCommandPaletteAction
            pendingCommandPaletteAction = nil
            action?()
        }) {
            commandPaletteContent()
        }
        .modifier(
            WorkspaceCreationSheetsModifier(
                store: store,
                activeNewNoteDirectory: activeNewNoteDirectory,
                newContactTarget: $newContactTarget,
                pendingContactPickerDirectory: $pendingContactPickerDirectory,
                showingWorkspaceContactPicker: $showingWorkspaceContactPicker,
                newViewTarget: $newViewTarget,
                newViewErrorMessage: $newViewErrorMessage,
                onOpenEntry: openEntry
            )
        )
        .sheet(isPresented: Binding(
            get: { drawerPathSettingsTarget != nil },
            set: { if !$0 { drawerPathSettingsTarget = nil } }
        )) {
            if let target = drawerPathSettingsTarget {
                PathAppearanceSheet(
                    store: store,
                    sync: sync,
                    target: target
                )
            }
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
            if showingCommandPalette {
                showingCommandPalette = false
            } else {
                showingQuickOpen = false
                showingCommandPalette = true
            }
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

    private var compactQuickOpenSheetBinding: Binding<Bool> {
        Binding(
            get: { !usesSidebarNavigation && showingQuickOpen },
            set: { showingQuickOpen = $0 }
        )
    }

    private var compactCommandPaletteSheetBinding: Binding<Bool> {
        Binding(
            get: { !usesSidebarNavigation && showingCommandPalette },
            set: { showingCommandPalette = $0 }
        )
    }

    @ViewBuilder
    private var floatingPaletteOverlay: some View {
        if usesSidebarNavigation {
            if showingQuickOpen {
                FloatingPaletteOverlay(
                    idealWidth: 600,
                    idealHeight: 480,
                    onDismiss: { showingQuickOpen = false }
                ) {
                    quickOpenContent()
                }
            } else if showingCommandPalette {
                FloatingPaletteOverlay(
                    idealWidth: 580,
                    idealHeight: 460,
                    onDismiss: { showingCommandPalette = false }
                ) {
                    commandPaletteContent()
                }
            }
        }
    }

    @ViewBuilder
    private func quickOpenContent() -> some View {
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
                if let normalized = WorkspacePath.normalize(path),
                   let existing = store.paths.first(where: { $0.caseInsensitiveCompare(normalized) == .orderedSame }) {
                    openEntry(existing)
                } else if let draft = store.prepareNewNoteDraft(atPath: path) {
                    openNewDraft(draft)
                }
            },
            onTogglePin: { path, isPinned in
                try? sync.setPinned(isPinned, path: path)
            },
            scopedActionsProvider: { scopeDirectory, scopeNotePath in
                buildQuickOpenScopedActions(scopeDirectory: scopeDirectory, scopeNotePath: scopeNotePath)
            },
            onDismiss: { showingQuickOpen = false }
        )
    }

    private func buildQuickOpenScopedActions(
        scopeDirectory: String,
        scopeNotePath: String?
    ) -> [QuickOpenScopedAction] {
        var actions: [QuickOpenScopedAction] = []
        let scopePath = "/\(scopeDirectory.trimmingCharacters(in: CharacterSet(charactersIn: "/")))"

        // 1. Path Quick Actions resolved for this scope (including inherited actions)
        let quickActions = store.resolvedQuickActions(
            forScopePath: scopePath,
            surface: .commandPalette
        )
        for resolved in quickActions {
            let propKeywords = resolved.action.properties.flatMap { spec -> [String] in
                var tokens = [spec.key]
                if let val = spec.defaultValue { tokens.append(val) }
                return tokens
            }
            let descriptor = QuickOpenActionDescriptor(
                id: "quick-action.\(resolved.definedAtScopePath.lowercased()).\(resolved.action.id.lowercased())",
                title: resolved.action.name,
                subtitle: resolved.displayTargetPath,
                systemImage: resolved.action.icon,
                keywords: ["quick action", "new", "create", resolved.action.targetPath] + propKeywords,
                category: .quickAction,
                acceptsTypedTitle: true,
                footerVerb: "run",
                footerTarget: resolved.action.name
            )
            actions.append(QuickOpenScopedAction(descriptor: descriptor) { typedTitle in
                showingQuickOpen = false
                executeAndOpenQuickAction(resolved, initialTitle: typedTitle)
            })
        }

        // 2. Path-scoped creation actions
        actions.append(QuickOpenScopedAction(
            descriptor: QuickOpenActionDescriptor(
                id: "scoped-create.note",
                title: "New Note",
                subtitle: nil,
                systemImage: "square.and.pencil",
                keywords: ["new", "create", "note", "page"],
                category: .create,
                acceptsTypedTitle: false,
                footerVerb: "create",
                footerTarget: "New Note"
            )
        ) { _ in
            showingQuickOpen = false
            createNewNote(inDirectory: scopeDirectory)
        })

        actions.append(QuickOpenScopedAction(
            descriptor: QuickOpenActionDescriptor(
                id: "scoped-create.view",
                title: "New View",
                subtitle: nil,
                systemImage: "rectangle.grid.1x2",
                keywords: ["new", "create", "view", "saved view", "kanban", "table", "list", "calendar"],
                category: .create,
                acceptsTypedTitle: true,
                footerVerb: "create",
                footerTarget: "New View"
            )
        ) { typedTitle in
            showingQuickOpen = false
            newViewTarget = CreationDirectoryTarget(directory: scopeDirectory, initialTitle: typedTitle ?? "")
        })

        actions.append(QuickOpenScopedAction(
            descriptor: QuickOpenActionDescriptor(
                id: "scoped-create.contact",
                title: "New Contact",
                subtitle: nil,
                systemImage: "person.crop.circle.badge.plus",
                keywords: ["new", "create", "contact", "person", "people"],
                category: .create,
                acceptsTypedTitle: true,
                footerVerb: "create",
                footerTarget: "New Contact"
            )
        ) { typedTitle in
            showingQuickOpen = false
            newContactTarget = CreationDirectoryTarget(directory: scopeDirectory, initialTitle: typedTitle ?? "")
        })

        // 3. Path-aware commands for the scoped note
        if let notePath = scopeNotePath {
            let relativePath = CommandPalettePathFormatter.relativePath(for: notePath)
            let fullPath = CommandPalettePathFormatter.fullFilePath(
                for: notePath,
                mirrorFolderURL: store.markdownFolderURL
            )
            let wikilink = CommandPalettePathFormatter.wikilink(for: notePath)
            let spitiLink = CommandPalettePathFormatter.spitiLink(for: notePath, groupID: store.groupID)
            let pinned = store.isPinned(path: notePath)

            #if targetEnvironment(macCatalyst)
            actions.append(QuickOpenScopedAction(
                descriptor: QuickOpenActionDescriptor(
                    id: "scoped-cmd.open-new-window",
                    title: "Open in New Window",
                    subtitle: nil,
                    systemImage: "macwindow.badge.plus",
                    keywords: ["window", "detached", "new window", "open"],
                    category: .command,
                    acceptsTypedTitle: false,
                    footerVerb: "open",
                    footerTarget: "in New Window"
                )
            ) { _ in
                showingQuickOpen = false
                openTargetInDetachedWindow(.selection(.note(path: notePath), autoFocus: false))
            })

            actions.append(QuickOpenScopedAction(
                descriptor: QuickOpenActionDescriptor(
                    id: "scoped-cmd.open-split-right",
                    title: "Open in Vertical Split",
                    subtitle: nil,
                    systemImage: "rectangle.split.2x1",
                    keywords: ["split", "vertical", "pane", "side by side"],
                    category: .command,
                    acceptsTypedTitle: false,
                    footerVerb: "open",
                    footerTarget: "in Vertical Split"
                )
            ) { _ in
                showingQuickOpen = false
                WorkspaceNavigator.execute(
                    target: .selection(.note(path: notePath), autoFocus: false),
                    disposition: .split(.right),
                    sourcePaneID: nil,
                    controller: layoutController,
                    availableSize: macSplitContainerSize,
                    openExternalURL: { openURL($0) },
                    openInNewWindow: { openTargetInDetachedWindow($0) }
                )
            })

            actions.append(QuickOpenScopedAction(
                descriptor: QuickOpenActionDescriptor(
                    id: "scoped-cmd.open-new-tab",
                    title: "Open in New Tab",
                    subtitle: nil,
                    systemImage: "plus.square.on.square",
                    keywords: ["tab", "new tab", "open"],
                    category: .command,
                    acceptsTypedTitle: false,
                    footerVerb: "open",
                    footerTarget: "in New Tab"
                )
            ) { _ in
                showingQuickOpen = false
                WorkspaceNavigator.execute(
                    target: .selection(.note(path: notePath), autoFocus: false),
                    disposition: .newTab,
                    sourcePaneID: nil,
                    controller: layoutController,
                    availableSize: macSplitContainerSize,
                    openExternalURL: { openURL($0) },
                    openInNewWindow: { openTargetInDetachedWindow($0) }
                )
            })
            #endif

            actions.append(QuickOpenScopedAction(
                descriptor: QuickOpenActionDescriptor(
                    id: "scoped-cmd.toggle-pin",
                    title: pinned ? "Unpin Note" : "Pin Note",
                    subtitle: nil,
                    systemImage: pinned ? "pin.slash" : "pin",
                    keywords: ["pin", "unpin", "favorite", "sidebar"],
                    category: .command,
                    acceptsTypedTitle: false,
                    footerVerb: pinned ? "unpin" : "pin",
                    footerTarget: relativePath
                )
            ) { _ in
                showingQuickOpen = false
                do {
                    try sync.setPinned(!pinned, path: notePath)
                    showCommandPaletteToast(pinned ? "Note unpinned" : "Note pinned")
                } catch {
                    commandPaletteAlertMessage = error.localizedDescription
                }
            })

            actions.append(QuickOpenScopedAction(
                descriptor: QuickOpenActionDescriptor(
                    id: "scoped-cmd.page-settings",
                    title: "Page Settings",
                    subtitle: nil,
                    systemImage: "slider.horizontal.3",
                    keywords: ["settings", "page", "quick actions", "icon", "appearance"],
                    category: .command,
                    acceptsTypedTitle: false,
                    footerVerb: "open",
                    footerTarget: "Page Settings"
                )
            ) { _ in
                showingQuickOpen = false
                commandPalettePageSettingsPath = notePath
            })

            actions.append(QuickOpenScopedAction(
                descriptor: QuickOpenActionDescriptor(
                    id: "scoped-cmd.copy-relative-path",
                    title: "Copy Relative File Path",
                    subtitle: relativePath,
                    systemImage: "doc.on.doc",
                    keywords: ["copy", "path", "relative", "file"],
                    category: .command,
                    acceptsTypedTitle: false,
                    footerVerb: "copy",
                    footerTarget: relativePath
                )
            ) { _ in
                showingQuickOpen = false
                UIPasteboard.general.string = relativePath
                showCommandPaletteToast("Copied relative path")
            })

            actions.append(QuickOpenScopedAction(
                descriptor: QuickOpenActionDescriptor(
                    id: "scoped-cmd.copy-full-path",
                    title: "Copy Full File Path",
                    subtitle: fullPath,
                    systemImage: "doc.on.clipboard",
                    keywords: ["copy", "full", "absolute", "path", "mirror"],
                    category: .command,
                    acceptsTypedTitle: false,
                    footerVerb: "copy",
                    footerTarget: "Full File Path"
                )
            ) { _ in
                showingQuickOpen = false
                UIPasteboard.general.string = fullPath
                showCommandPaletteToast("Copied full file path")
            })

            actions.append(QuickOpenScopedAction(
                descriptor: QuickOpenActionDescriptor(
                    id: "scoped-cmd.copy-wikilink",
                    title: "Copy Wikilink",
                    subtitle: wikilink,
                    systemImage: "link",
                    keywords: ["copy", "wikilink", "link"],
                    category: .command,
                    acceptsTypedTitle: false,
                    footerVerb: "copy",
                    footerTarget: wikilink
                )
            ) { _ in
                showingQuickOpen = false
                UIPasteboard.general.string = wikilink
                showCommandPaletteToast("Copied wikilink")
            })

            actions.append(QuickOpenScopedAction(
                descriptor: QuickOpenActionDescriptor(
                    id: "scoped-cmd.copy-spiti-link",
                    title: "Copy Spiti Link",
                    subtitle: spitiLink,
                    systemImage: "link.badge.plus",
                    keywords: ["copy", "spiti", "url", "deep link"],
                    category: .command,
                    acceptsTypedTitle: false,
                    footerVerb: "copy",
                    footerTarget: "Spiti Link"
                )
            ) { _ in
                showingQuickOpen = false
                UIPasteboard.general.string = spitiLink
                showCommandPaletteToast("Copied Spiti link")
            })

            let isArchived = store.isDirectlyArchived(path: notePath)
            let isLocked = NoteDocument(store.text(for: notePath)).isLocked
            if store.canArchive(path: notePath) {
                actions.append(QuickOpenScopedAction(
                    descriptor: QuickOpenActionDescriptor(
                        id: "scoped-cmd.archive-note",
                        title: isArchived ? "Unarchive Note" : "Archive Note",
                        subtitle: nil,
                        systemImage: isArchived ? "tray.and.arrow.up" : "archivebox",
                        keywords: isArchived ? ["unarchive", "restore", "archive"] : ["archive", "hide", "done"],
                        category: .command,
                        acceptsTypedTitle: false,
                        footerVerb: isArchived ? "unarchive" : "archive",
                        footerTarget: relativePath
                    )
                ) { _ in
                    showingQuickOpen = false
                    do {
                        try sync.setArchived(!isArchived, path: notePath)
                        showCommandPaletteToast(isArchived ? "Note unarchived" : "Note archived")
                    } catch {
                        commandPaletteAlertMessage = error.localizedDescription
                    }
                })
            }

            if !isLocked && notePath.caseInsensitiveCompare(WorkspacePath.rootReadme) != .orderedSame {
                actions.append(QuickOpenScopedAction(
                    descriptor: QuickOpenActionDescriptor(
                        id: "scoped-cmd.delete-note",
                        title: "Delete Note",
                        subtitle: nil,
                        systemImage: "trash",
                        keywords: ["delete", "remove", "trash"],
                        category: .command,
                        acceptsTypedTitle: false,
                        isDestructive: true,
                        footerVerb: "delete",
                        footerTarget: relativePath
                    )
                ) { _ in
                    showingQuickOpen = false
                    commandPaletteDeletePath = notePath
                })
            }
        }

        return actions
    }

    @ViewBuilder
    private func commandPaletteContent() -> some View {
        CommandPaletteView(
            items: buildCommandPaletteItems(),
            historyStore: .shared,
            onExecute: { item in
                CommandPaletteHistoryStore.shared.recordExecution(id: item.id)
                if usesSidebarNavigation {
                    showingCommandPalette = false
                    item.perform()
                } else {
                    pendingCommandPaletteAction = item.perform
                    showingCommandPalette = false
                }
            },
            onDismiss: { showingCommandPalette = false }
        )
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
                        onOpenSearch: nil,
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
                onOpenSearch: nil,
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
                onOpenSearch: nil,
                externalAttachedViewID: sidebarAttachedViewID,
                onSelectAttachedView: { nextID, recordHistory in
                    setSidebarAttachedView(nextID, recordHistory: recordHistory)
                }
            )
            .id("compact-note-\(path)")

        case .newDraft(let draft):
            WorkspaceDocumentScreen(
                path: nil,
                draft: draft,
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
                onOpenSearch: nil
            )
            .id("compact-draft-\(draft.id.uuidString)")
        case .web, .whatsNew, .pendingUpdates:
            EmptyView()
        }
    }

    #if targetEnvironment(macCatalyst)
    private func openPendingWhatsNewTabIfNeeded() {
        guard showsSidebar else { return }
        guard let markdown = MacRestartCoordinator.shared.takePendingWhatsNew() else { return }
        layoutController.createTab(opening: .whatsNew(markdown: markdown))
        sidebarSelection = layoutController.activeSelection
    }

    private func publishDetachedTitleIfNeeded() {
        guard !showsSidebar else { return }
        onDetachedTitleChange?(layoutController.activePane.displayTitle(using: store))
    }

    private func openTargetInDetachedWindow(
        _ target: NavigationTarget,
        attachedViewID: String? = nil,
        webTitle: String? = nil
    ) {
        layoutController.flushPane(id: layoutController.activePaneID)
        let request = DetachedWindowTarget(
            location: activeGroupLocation,
            sidebarSelection: target.sidebarSelection,
            attachedViewID: attachedViewID,
            webTitle: webTitle,
            autoFocus: target.autoFocus
        )
        openWindow(id: "detached", value: request)
    }

    private var macOpenInNewWindowHandler: ((NavigationTarget, String?, String?) -> Void)? {
        { target, attachedViewID, webTitle in
            openTargetInDetachedWindow(target, attachedViewID: attachedViewID, webTitle: webTitle)
        }
    }
    #else
    private var macOpenInNewWindowHandler: ((WorkspaceSidebarSelection, String?, String?) -> Void)? {
        nil
    }
    #endif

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
        let target: WorkspaceSidebarSelection = selectedPath.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
            ? .home
            : .note(path: selectedPath)
        #if targetEnvironment(macCatalyst)
        if usesSidebarNavigation {
            let modifiers = MacKeyModifiers.consumeCurrent()
            let disposition = WorkspaceNavigationPolicy.resolve(
                target: .selection(target),
                surface: .quickOpen,
                modifiers: modifiers
            )
            if disposition != .currentPane {
                WorkspaceNavigator.execute(
                    target: .selection(target),
                    disposition: disposition,
                    sourcePaneID: nil,
                    controller: layoutController,
                    availableSize: macSplitContainerSize,
                    openExternalURL: { openURL($0) },
                    openInNewWindow: { openTargetInDetachedWindow($0) }
                )
                return
            }
        }
        #endif
        pendingAutoFocusPath = nil
        splitDetailNavPath = []
        compactNavPath = []
        navigateSidebar(to: target)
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
        openNewDraft(.blank(inDirectory: directory))
    }

    private func presentNewContact(inDirectory directory: String) {
        newContactTarget = CreationDirectoryTarget(directory: directory)
    }

    private func presentNewView(inDirectory directory: String) {
        newViewTarget = CreationDirectoryTarget(directory: directory)
    }

    private func openNewDraft(_ draft: NewNoteDraft) {
        if usesSidebarNavigation {
            splitDetailNavPath = []
            compactNavPath = []
            navigateSidebar(to: .newDraft(draft))
        } else {
            compactNavPath.append(.newDraft(draft))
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
        let canClose = showsSidebar ? layoutController.canClosePaneOrTab : !layoutController.isSingleTabSinglePane
        return canClose ? {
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
        showsSidebar ? {
            NotificationCenter.default.post(name: .spitiToggleSidebar, object: windowSceneID)
        } : nil
        #else
        nil
        #endif
    }

    private var macTogglePropertiesAction: (() -> Void)? {
        #if targetEnvironment(macCatalyst)
        {
            NotificationCenter.default.post(name: .spitiToggleProperties, object: windowSceneID)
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
            case .newDraft, .search, .agent, .web, .whatsNew, .pendingUpdates:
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
        case .newDraft, .search, .agent, .web, .whatsNew, .pendingUpdates:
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
        initialTitle: String? = nil,
        sourcePaneID: UUID? = nil
    ) {
        let draft = store.prepareQuickActionDraft(resolved, initialTitle: initialTitle)
        let target: WorkspaceSidebarSelection = .newDraft(draft)
        #if targetEnvironment(macCatalyst)
        if usesSidebarNavigation {
            WorkspaceNavigator.execute(
                target: .selection(target, autoFocus: true),
                disposition: resolved.action.openMode.openDisposition,
                sourcePaneID: sourcePaneID,
                controller: layoutController,
                availableSize: macSplitContainerSize,
                openExternalURL: { openURL($0) },
                openInNewWindow: { openTargetInDetachedWindow($0) }
            )
            return
        }
        #endif
        if usesSidebarNavigation {
            splitDetailNavPath = []
            navigateSidebar(to: target)
        } else {
            compactNavPath.append(.newDraft(draft))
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

            if store.canArchive(path: activePath) {
                let isArchived = store.isDirectlyArchived(path: activePath)
                items.append(WorkspaceCommandItem(
                    id: "archive-note",
                    title: isArchived ? "Unarchive Note" : "Archive Note",
                    subtitle: relativePath,
                    category: .note,
                    systemImage: isArchived ? "tray.and.arrow.up" : "archivebox",
                    keywords: isArchived ? ["unarchive", "restore", "archive"] : ["archive", "hide", "done"],
                    perform: {
                        do {
                            try sync.setArchived(!isArchived, path: activePath)
                            showCommandPaletteToast(isArchived ? "Note unarchived" : "Note archived")
                        } catch {
                            commandPaletteAlertMessage = error.localizedDescription
                        }
                    }
                ))
            }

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
            id: "new-contact",
            title: "New Contact",
            subtitle: activeNewNoteDirectory.isEmpty ? "In workspace root" : "In \(activeNewNoteDirectory)",
            category: .note,
            systemImage: "person.badge.plus",
            keywords: ["create", "person", "contact", "add"],
            perform: {
                presentNewContact(inDirectory: activeNewNoteDirectory)
            }
        ))

        items.append(WorkspaceCommandItem(
            id: "new-view",
            title: "New View",
            subtitle: activeNewNoteDirectory.isEmpty ? "In workspace root" : "In \(activeNewNoteDirectory)",
            category: .views,
            systemImage: "doc.text.magnifyingglass",
            keywords: ["create", "saved view", "kanban", "calendar", "todos", "contacts", "add"],
            perform: {
                presentNewView(inDirectory: activeNewNoteDirectory)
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
            id: "toggle-hidden-paths",
            title: store.showHiddenPaths ? "Hide Hidden Paths" : "Show Hidden Paths",
            subtitle: store.showHiddenPaths ? "Hide paths marked as hidden" : "Temporarily show paths marked as hidden",
            category: .views,
            systemImage: store.showHiddenPaths ? "eye.slash" : "eye",
            keywords: ["hidden", "paths", "views", "dotfiles", "show", "hide", "sidebar", "quick open"],
            hotkeyAction: .toggleHiddenPaths,
            perform: {
                store.toggleShowHiddenPaths()
            }
        ))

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

        // Group switching (primary workspace windows only)
        if showsSidebar {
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

        if let toggleProperties = macTogglePropertiesAction {
            items.append(WorkspaceCommandItem(
                id: "toggle-properties",
                title: "Toggle Properties",
                category: .window,
                systemImage: "sidebar.right",
                keywords: ["properties", "inspector", "metadata", "frontmatter", "sidebar", "hide", "show"],
                hotkeyAction: .toggleProperties,
                perform: toggleProperties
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
            id: "open-in-new-window",
            title: "Open in New Window",
            subtitle: "Open current view in a detached window",
            category: .window,
            systemImage: "macwindow.badge.plus",
            keywords: ["window", "detach", "detached", "pop out", "independent", "open", "new"],
            perform: {
                let pane = layoutController.activePane
                openTargetInDetachedWindow(
                    .selection(pane.selection),
                    attachedViewID: pane.attachedViewID,
                    webTitle: pane.webTitle
                )
            }
        ))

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
        case .newDraft(let draft):
            WorkspaceDocumentScreen(
                path: nil,
                draft: draft,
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
    let draft: NewNoteDraft?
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
    let sharesWindowInspectorState: Bool
    let onRegisterFlush: ((UUID, @escaping () -> Void) -> Void)?
    let onUnregisterFlush: ((UUID) -> Void)?
    let shouldKeepPresenceOpen: ((String) -> Bool)?
    let onRequestFocusPane: (() -> Void)?
    let externalAttachedViewID: String?
    let onSelectAttachedView: ((String?, Bool) -> Void)?
    let onOpenInSplit: ((String, Bool) -> Void)?

    @State private var activePath: String?
    @State private var draftSource: String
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
    @State private var inspectorRegistrationToken = UUID()
    @State private var isEditorFocused = false
    @AppStorage("spiti.notePropertiesInspectorOpen") private var persistedInspectorOpen = false
    @State private var localPropertiesOpen = false
    @Environment(WorkspacePropertiesInspectorController.self) private var workspaceInspectorController: WorkspacePropertiesInspectorController?
    private let initialAutoExpandProperties: Bool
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
    @Environment(\.workspaceOpenInNewWindow) private var openInNewWindow
    @Environment(\.workspaceOpenWebLink) private var openWebLink
    @Environment(\.workspaceWindowSceneID) private var windowSceneID
    #endif
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        path: String?,
        draft: NewNoteDraft? = nil,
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
        sharesWindowInspectorState: Bool = true,
        onRegisterFlush: ((UUID, @escaping () -> Void) -> Void)? = nil,
        onUnregisterFlush: ((UUID) -> Void)? = nil,
        shouldKeepPresenceOpen: ((String) -> Bool)? = nil,
        onRequestFocusPane: (() -> Void)? = nil,
        externalAttachedViewID: String? = nil,
        onSelectAttachedView: ((String?, Bool) -> Void)? = nil,
        onOpenInSplit: ((String, Bool) -> Void)? = nil
    ) {
        self.initialPath = path
        self.draft = draft
        self.pendingSubNote = pendingSubNote
        self.isRoot = isRoot
        #if DEBUG
        let effectiveAutoFocus = autoFocus || (ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_SCENARIO"] == "typing-perf-large" && isRoot)
        #else
        let effectiveAutoFocus = autoFocus
        #endif
        self.autoFocus = effectiveAutoFocus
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
        self.sharesWindowInspectorState = sharesWindowInspectorState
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
        let initialDraftSource = pendingSubNote?.initialBody ?? draft?.initialMarkdown ?? ""
        let initialAutoExpandProperties: Bool = {
            guard autoFocus else { return false }
            let probePath: String
            let doc: NoteDocument
            if let resolvedInitialPath, store.exists(resolvedInitialPath) {
                probePath = resolvedInitialPath
                doc = NoteDocument(store.text(for: resolvedInitialPath))
            } else if let draft {
                probePath = draft.explicitPath ?? (draft.directory.isEmpty ? "__draft__.md" : "\(draft.directory)/__draft__.md")
                doc = NoteDocument(draft.initialMarkdown)
            } else {
                return false
            }
            guard !doc.isLocked, !doc.isView else { return false }
            let allowed = store.allowedPropertyValues(forNotePath: probePath, noteType: doc.noteType)
            guard !allowed.isEmpty else { return false }
            return doc.customProperties.contains { prop in
                allowed[prop.id] != nil && prop.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }()
        _activePath = State(initialValue: resolvedInitialPath)
        _draftSource = State(initialValue: initialDraftSource)
        _isEditing = State(initialValue: effectiveAutoFocus || path == nil || isUnwrittenSubNote)
        self.initialAutoExpandProperties = initialAutoExpandProperties
    }

    private var usesInspectorSidebar: Bool {
        #if targetEnvironment(macCatalyst)
        return true
        #else
        return horizontalSizeClass == .regular
        #endif
    }

    private var usesNativeWindowInspector: Bool {
        workspaceInspectorController != nil && usesInspectorSidebar
    }

    private var usesPersistedInspectorState: Bool {
        usesInspectorSidebar && sharesWindowInspectorState
    }

    private var isPropertiesPresented: Bool {
        if usesNativeWindowInspector, let workspaceInspectorController {
            return workspaceInspectorController.isPresented
        }
        return usesPersistedInspectorState ? persistedInspectorOpen : localPropertiesOpen
    }

    private func setPropertiesPresented(_ presented: Bool) {
        if usesNativeWindowInspector, let workspaceInspectorController {
            workspaceInspectorController.setPresented(presented)
        } else if usesPersistedInspectorState {
            persistedInspectorOpen = presented
        } else {
            localPropertiesOpen = presented
        }
    }

    private func metadataBaseSource(for path: String) -> String {
        let existing = store.text(for: path)
        guard !store.exists(path),
              !store.didFailSave(path),
              existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return existing
        }
        let descendants = store.index.directoryCards(
            forDocumentPath: path,
            excludingLinkedInBody: nil,
            includeHidden: store.showHiddenPaths
        )
        return descendants.isEmpty
            ? existing
            : NoteMarkdown.synthesizedDirectoryBody(forDocumentPath: path, descendants: descendants)
    }

    private func handlePropertyChange(_ change: NotePropertiesView.Change) throws {
        if let activePath {
            editorFlushHandle.flush?()
            let baseSource = metadataBaseSource(for: activePath)
            try saveMetadata(change.applying(to: baseSource), at: activePath)
        } else if draft != nil {
            draftSource = try change.applying(to: draftSource)
            hasEditedSinceLastExplicitSave = true
        }
    }

    private func handleIconSave(_ icon: String?) throws {
        try handlePropertyChange(.setIcon(icon))
    }

    private var draftDirectory: String? {
        draft?.directory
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
        if let explicit = draft?.explicitPath { return explicit }
        let dir = draftDirectory ?? ""
        return dir.isEmpty ? "__draft__.md" : "\(dir)/__draft__.md"
    }

    private var isDraft: Bool {
        activePath == nil
    }

    private var currentSource: String {
        guard let activePath else { return draftSource }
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
        let draftID: UUID?
        let pendingSubNoteParentPath: String?
        let pendingSubNoteTitle: String?
    }

    struct SavedDocumentPresence: Equatable {
        let activePath: String?
        let hasSavedDocument: Bool

        enum Transition: Equatable {
            case none
            case created(path: String)
            case deleted(path: String)
        }

        static func transition(from previous: Self, to current: Self) -> Transition {
            if !previous.hasSavedDocument, current.hasSavedDocument, let path = current.activePath {
                return .created(path: path)
            }
            if previous.hasSavedDocument,
               !current.hasSavedDocument,
               let previousPath = previous.activePath,
               let currentPath = current.activePath,
               previousPath.caseInsensitiveCompare(currentPath) == .orderedSame {
                return .deleted(path: currentPath)
            }
            return .none
        }
    }

    private var documentRouteKey: DocumentRouteKey {
        DocumentRouteKey(
            initialPath: initialPath,
            draftID: draft?.id,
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
        let fallback = draft?.displayTitle ?? "New Note"
        return (summary.isUntitled ? fallback : summary.title, false)
    }

    private func navTitle(for summary: NoteSummary, isContact: Bool) -> String {
        guard let path = activePath ?? initialPath else { return draft?.displayTitle ?? "New Note" }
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
        if !usesPersistedInspectorState {
            localPropertiesOpen = false
        }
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
        let nextDraftSource = pendingSubNote?.initialBody ?? draft?.initialMarkdown ?? ""
        let nextDocument: NoteDocument? = {
            if let nextActivePath {
                return NoteDocument(store.text(for: nextActivePath))
            }
            if let draft {
                return NoteDocument(draft.initialMarkdown)
            }
            return nil
        }()
        let nextIsLocked = nextDocument?.isLocked ?? false
        let nextIsView = nextDocument?.isView ?? false
        let nextIsEditing = !nextIsLocked && !nextIsView && (autoFocus || initialPath == nil || isUnwrittenSubNote)
        let shouldAutoExpandProperties: Bool = {
            guard autoFocus, !nextIsLocked, !nextIsView, let nextDocument else { return false }
            let probePath: String
            if let nextActivePath {
                probePath = nextActivePath
            } else if let draft {
                probePath = draft.explicitPath ?? (draft.directory.isEmpty ? "__draft__.md" : "\(draft.directory)/__draft__.md")
            } else {
                return false
            }
            let allowed = store.allowedPropertyValues(forNotePath: probePath, noteType: nextDocument.noteType)
            guard !allowed.isEmpty else { return false }
            return nextDocument.customProperties.contains { prop in
                allowed[prop.id] != nil && prop.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }()

        activePath = nextActivePath
        draftSource = nextDraftSource
        isEditing = nextIsEditing
        if shouldAutoExpandProperties && usesInspectorSidebar {
            setPropertiesPresented(true)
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
            return store.index.directoryCards(
                forDocumentPath: activePath,
                excludingLinkedInBody: nil,
                includeHidden: store.showHiddenPaths
            )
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
        let allowsEditing = !isLocked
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

        let resolvedAppearance = store.resolvedAppearance(forNotePath: activePath ?? effectivePath).effective
        let hasCustomLargeTitleTypography = resolvedAppearance.effectiveHeadingFont != .default || resolvedAppearance.fontSize != .default
        let viewSwitcher: HostNoteViewSwitcher? = attachedViews.isEmpty ? nil : HostNoteViewSwitcher(
            views: attachedViews,
            selectedID: effectiveAttachedViewID,
            onSelect: { nextID in
                selectAttachedView(nextID, recordHistory: true)
            }
        )
        let supportsProperties = activePath != nil || draft != nil
        let canShowPropertiesInspector = supportsProperties && activeAttachedSpec == nil
        let compactPropertiesSheetBinding = Binding<Bool>(
            get: { !usesNativeWindowInspector && canShowPropertiesInspector && isPropertiesPresented },
            set: { newValue in
                if !usesNativeWindowInspector {
                    setPropertiesPresented(newValue)
                }
            }
        )
        let inspectorSyncKey = WorkspacePropertiesInspectorSyncKey(
            isActivePane: isActivePane,
            canShow: usesNativeWindowInspector && canShowPropertiesInspector,
            path: effectivePath,
            source: document.propertiesSource,
            icon: document.icon,
            isLocked: isLocked,
            isContact: documentIsContact,
            noteType: document.noteType
        )
        let publishInspectorTarget: () -> Void = {
            guard let workspaceInspectorController else { return }
            if inspectorSyncKey.isActivePane && inspectorSyncKey.canShow {
                workspaceInspectorController.update(
                    target: WorkspacePropertiesInspectorController.Target(
                        token: inspectorRegistrationToken,
                        path: effectivePath,
                        source: document.propertiesSource,
                        isContact: documentIsContact,
                        isReadOnly: isLocked,
                        allowsArchiving: effectivePath.caseInsensitiveCompare(WorkspacePath.rootReadme) != .orderedSame,
                        pageIcon: document.icon,
                        pageIconImage: pageIconImage,
                        noteType: document.noteType,
                        onSaveIcon: handleIconSave,
                        onChange: handlePropertyChange
                    )
                )
            } else {
                workspaceInspectorController.clear(token: inspectorRegistrationToken)
            }
        }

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
                    hostViewSwitcher: viewSwitcher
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
                    body: editorBody, allowsEditing: allowsEditing, document: document,
                    hasSavedDocument: hasSavedDocument, hasSyntheticBody: !unlinkedForMissingFile.isEmpty,
                    showsDocumentTitle: !usesNativeLargeTitle
                )
                .ignoresSafeArea(.container, edges: .bottom)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .toolbar {
            if isActivePane {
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
                                Button {
                                    if usesInspectorSidebar {
                                        setPropertiesPresented(!isPropertiesPresented)
                                    } else {
                                        withAnimation {
                                            setPropertiesPresented(!isPropertiesPresented)
                                        }
                                    }
                                } label: {
                                    Label(
                                        usesInspectorSidebar
                                            ? (isPropertiesPresented ? "Hide Properties" : "Show Properties")
                                            : "Properties",
                                        systemImage: usesInspectorSidebar ? "sidebar.right" : "info.circle"
                                    )
                                }
                                .accessibilityIdentifier("note-properties-toggle")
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
                        } else if draft != nil {
                            Menu {
                                Button {
                                    if usesInspectorSidebar {
                                        setPropertiesPresented(!isPropertiesPresented)
                                    } else {
                                        withAnimation {
                                            setPropertiesPresented(!isPropertiesPresented)
                                        }
                                    }
                                } label: {
                                    Label(
                                        usesInspectorSidebar
                                            ? (isPropertiesPresented ? "Hide Properties" : "Show Properties")
                                            : "Properties",
                                        systemImage: usesInspectorSidebar ? "sidebar.right" : "info.circle"
                                    )
                                }
                                .accessibilityIdentifier("note-properties-toggle")
                            } label: {
                                Label("Note Actions", systemImage: "ellipsis")
                            }
                            .accessibilityIdentifier("note-actions")
                        }
                    }
                }
            }
        }
        .sheet(isPresented: compactPropertiesSheetBinding) {
            NotePropertiesInspectorView(
                source: document.propertiesSource,
                roster: store.roster,
                isContact: documentIsContact,
                isReadOnly: isLocked,
                allowsArchiving: effectivePath.caseInsensitiveCompare(WorkspacePath.rootReadme) != .orderedSame,
                pageIcon: document.icon,
                pageIconImage: pageIconImage,
                workspacePropertyKeys: store.index.allPropertyKeys,
                allowedPropertyValues: store.allowedPropertyValues(
                    forNotePath: effectivePath,
                    noteType: document.noteType
                ),
                isSheetPresentation: true,
                onSaveIcon: handleIconSave,
                onChange: handlePropertyChange,
                onDismiss: {
                    setPropertiesPresented(false)
                }
            )
        }
        .onAppear {
            publishInspectorTarget()
        }
        .onChange(of: inspectorSyncKey) { _, _ in
            publishInspectorTarget()
        }
        .onDisappear {
            workspaceInspectorController?.clear(token: inspectorRegistrationToken)
        }
        .onReceive(NotificationCenter.default.publisher(for: .spitiToggleProperties)) { notification in
            #if targetEnvironment(macCatalyst)
            if let targetSceneID = notification.object as? String,
               let windowSceneID,
               targetSceneID != windowSceneID {
                return
            }
            #endif
            guard isActivePane, canShowPropertiesInspector else { return }
            setPropertiesPresented(!isPropertiesPresented)
        }
        .sheet(isPresented: $showsIconEditor) {
            NoteIconEditor(icon: document.icon, onSave: handleIconSave)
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
        .onReceive(NotificationCenter.default.publisher(for: .spitiFlushBeforeRestart)) { _ in
            editorFlushHandle.flush?()
            if isDraft { commitDraftIfReady(force: true) }
        }
        .onAppear {
            onRegisterFlush?(flushRegistrationToken) {
                editorFlushHandle.flush?()
                if isDraft { commitDraftIfReady(force: true) }
            }
            reconcileUnlinkedDescendants()
            if initialAutoExpandProperties && usesInspectorSidebar {
                setPropertiesPresented(true)
            }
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
        .onChange(of: SavedDocumentPresence(activePath: activePath, hasSavedDocument: hasSavedDocument)) { previous, current in
            switch SavedDocumentPresence.transition(from: previous, to: current) {
            case .created(let path):
                if pendingSubNote != nil, !isLocked {
                    sync.showNote(path, editing: isEditorFocused)
                }
            case .deleted(let path):
                sync.hideNote(path)
                if !isRoot { onNavigateBack() }
            case .none:
                break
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
        allowsEditing: Bool,
        document: NoteDocument,
        hasSavedDocument: Bool,
        hasSyntheticBody: Bool,
        showsDocumentTitle: Bool = true
    ) -> some View {
        let isLocked = document.isLocked
        let isArchivedNote = activePath.map { store.isArchived(path: $0) } ?? false
        let supportsProperties = activePath != nil || draft != nil
        let showsInlineProperties = supportsProperties && document.isContact
        return SegmentedNoteEditor(
            store: store,
            sync: sync,
            path: effectivePath,
            bodyText: editorBody,
            allowsEditing: allowsEditing,
            autoFocus: autoFocus && !isLocked,
            focusTitleTrigger: focusTitleTrigger,
            focusEditorTrigger: focusEditorTrigger,
            liveMarkers: (isDraft || isLocked) ? [] : sync.liveMarkers,
            liveHighlights: (isDraft || isLocked) ? [] : sync.liveHighlights,
            pendingInsertToken: pendingInsertToken,
            pendingInsertText: pendingInsertText,
            flushHandle: editorFlushHandle,
            showsProperties: showsInlineProperties,
            canShowProperties: supportsProperties && document.isContact,
            propertiesSource: document.propertiesSource,
            workspacePropertyKeys: showsInlineProperties ? store.index.allPropertyKeys : [],
            autoHiddenPropertyKeys: store.autoHidePropertyKeys,
            appearance: store.resolvedAppearance(forNotePath: activePath ?? effectivePath).effective,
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
                withAnimation {
                    setPropertiesPresented(true)
                }
            },
            onHideProperties: {},
            onPropertyChange: handlePropertyChange,
            imageProvider: { store.image(for: $0, relativeTo: effectivePath) },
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
            onOpenWorkspacePage: { targetPath in
                onNavigate(.file(path: targetPath, autoFocus: false))
            },
            onOpenCreatedPage: { target in
                guard let resolved = WorkspacePath.resolveLink(target, from: effectivePath, in: store.index.pathCatalog) else { return }
                onNavigate(.file(path: resolved, autoFocus: true))
            },
            onOpenPendingSubNote: handleCreateOrOpenSubNote,
            onOpenSubNote: { draft in
                onNavigate(.file(
                    path: store.proposedSubNotePath(for: draft),
                    autoFocus: true,
                    pendingSubNote: draft
                ))
            },
            onOpenTag: onOpenTagSearch,
            onArchiveLink: { targetPath in
                performNoteAction {
                    try sync.setArchived(true, path: targetPath)
                }
            },
            onTapImage: { target, alt in
                let resolved = store.resolveAssetPath(target, relativeTo: effectivePath) ?? target
                lightboxItem = PhotoLightboxItem(assetPath: resolved, alt: alt)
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
                editorFlushHandle.flush?()
                let updated = try NoteDocument(metadataBaseSource(for: path)).settingAttachedViews(updatedSpecs)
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
        let document = NoteDocument(metadataBaseSource(for: path))
        guard document.canBeUnlocked(by: store.roster, displayName: store.displayName) else { return }
        let nextLocked = !document.isLocked
        let locker = nextLocked ? store.currentMemberReference : nil
        do {
            try saveMetadata(document.settingLocked(nextLocked, by: locker), at: path)
            if nextLocked {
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
                if let draft,
                   let created = try? store.commitNewNoteDraft(draft, markdown: draftSource) {
                    activePath = created
                    isEditing = true
                    sync.showNote(created, editing: isEditorFocused)
                    onDraftCommitted?(created)
                } else {
                    activePath = store.createNote(inDirectory: currentDirectory, title: "Photo", body: NoteDocument(draftSource).body)
                }
            }
        }
        guard let markdown = store.savePhoto(image, forNotePath: effectivePath) else { return }
        pendingInsertText = markdown
        pendingInsertToken += 1
    }

    private func handleBodyEdit(_ newBody: String) {
        if let pendingSubNote, isDraft {
            draftSource = newBody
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
        // Deferred draft mode: preserve any template/quick-action frontmatter and only create the file
        // once the user has written real content (or modified metadata).
        let updatedSource = NoteDocument(draftSource).replacingBody(with: newBody)
        draftSource = updatedSource
        hasEditedSinceLastExplicitSave = true
        pendingDraftSaveTask?.cancel()
        guard let draft,
              NewNoteDraft.shouldCommit(initialMarkdown: draft.initialMarkdown, currentMarkdown: updatedSource) else {
            return
        }
        let initialBodyEmpty = NewNoteDraft.normalizedComparableBody(NoteDocument(draft.initialMarkdown).body).isEmpty
        if initialBodyEmpty && newBody.contains("\n") {
            commitDraftIfReady(force: false)
            return
        }
        pendingDraftSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(750))
            guard !Task.isCancelled else { return }
            commitDraftIfReady(force: false)
        }
    }

    private func commitDraftIfReady(force: Bool) {
        guard isDraft, pendingSubNote == nil, let draft else { return }
        guard NewNoteDraft.shouldCommit(initialMarkdown: draft.initialMarkdown, currentMarkdown: draftSource) else {
            return
        }
        let body = NoteDocument(draftSource).body
        let initialBodyEmpty = NewNoteDraft.normalizedComparableBody(NoteDocument(draft.initialMarkdown).body).isEmpty
        if !force && draft.explicitPath == nil && initialBodyEmpty {
            let title = NewNoteDraft.extractedTitle(fromBody: body)
            if title.count < 2 && !body.contains("\n") { return }
        }
        guard let created = try? store.commitNewNoteDraft(draft, markdown: draftSource) else { return }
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
            if let webURL = WorkspacePath.webURL(from: target),
               WorkspaceNavigator.handleModifiedWebURLClick(webURL, surface: .note, openWebLink: openWebLink) {
                return
            }
            #endif
            openURL(url)
            return
        }
        guard let resolved = WorkspacePath.resolveLink(target, from: effectivePath, in: store.index.pathCatalog) else { return }
        let exists = store.exists(resolved)
        let isSynthesizedDirectory = !exists && !store.index.directoryCards(
            forDocumentPath: resolved,
            excludingLinkedInBody: nil,
            includeHidden: store.showHiddenPaths
        ).isEmpty
        onNavigate(.file(path: resolved, autoFocus: !exists && !isSynthesizedDirectory))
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
