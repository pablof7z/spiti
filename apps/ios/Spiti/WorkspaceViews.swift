import NotesPeer
import PhotosUI
import SwiftUI

enum WorkspaceDestination: Hashable {
    case file(path: String, autoFocus: Bool, pendingSubNote: PendingSubNote? = nil)
    case newDraft(directory: String)
}

struct PendingSubNote: Hashable {
    let parentPath: String
    let block: MarkdownBlock

    var title: String {
        block.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var initialBody: String { "# \(title)\n" }
}

enum WorkspaceTab: Hashable, CaseIterable {
    case home
    case todos
    case calendar
    case contacts
    case search

    var title: String {
        switch self {
        case .home: return "Notes"
        case .todos: return "Todos"
        case .calendar: return "Calendar"
        case .contacts: return "Contacts"
        case .search: return "Search"
        }
    }

    var systemImage: String {
        switch self {
        case .home: return "doc.text"
        case .todos: return "checklist"
        case .calendar: return "calendar"
        case .contacts: return "person.crop.circle"
        case .search: return "magnifyingglass"
        }
    }

    static func tab(for sidebarSelection: WorkspaceSidebarSelection) -> WorkspaceTab {
        switch sidebarSelection {
        case .home, .agent, .note, .newDraft:
            return .home
        case .calendar:
            return .calendar
        case .todos:
            return .todos
        case .contacts:
            return .contacts
        case .search:
            return .search
        }
    }

    var defaultSidebarSelection: WorkspaceSidebarSelection {
        switch self {
        case .home: return .home
        case .calendar: return .calendar
        case .todos: return .todos
        case .contacts: return .contacts
        case .search: return .search
        }
    }
}

struct WorkspaceRootView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    @ObservedObject var agentStore: AgentStore
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation?
    let fallbackGroupName: String?
    let changeFolder: (URL?) throws -> Void
    let switchGroup: (JoinedGroupEntry) async throws -> Void
    let createGroup: (String, String) throws -> Void
    let joinGroup: (NotesInvite) async throws -> Void
    let unlink: () async throws -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var selectedTab: WorkspaceTab = .home
    @State private var activeScopePath: String = WorkspacePath.rootReadme
    @State private var showingTreeSheet = false
    @State private var showingAgentSheet = false
    @State private var homeNavPath: [WorkspaceDestination] = []
    @State private var calendarNavPath: [WorkspaceDestination] = []
    @State private var todosNavPath: [WorkspaceDestination] = []
    @State private var splitDetailNavPath: [WorkspaceDestination] = []
    @State private var contactsNavPath: [WorkspaceDestination] = []
    @State private var searchNavPath: [WorkspaceDestination] = []
    @State private var sidebarSelection: WorkspaceSidebarSelection? = .home
    @State private var sidebarHistory: [WorkspaceSidebarSelection] = [.home]
    @State private var sidebarHistoryIndex = 0
    @State private var isNavigatingSidebarHistory = false
    @State private var pendingAutoFocusPath: String?
    @State private var showingSettings = false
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

    private var canGoBack: Bool {
        usesSidebarNavigation && sidebarHistoryIndex > 0
    }

    private var canGoForward: Bool {
        usesSidebarNavigation && sidebarHistoryIndex < sidebarHistory.count - 1
    }

    private var isAtCompactTabRoot: Bool {
        switch selectedTab {
        case .home: return homeNavPath.isEmpty
        case .todos: return todosNavPath.isEmpty
        case .calendar: return calendarNavPath.isEmpty
        case .contacts: return contactsNavPath.isEmpty
        case .search: return searchNavPath.isEmpty
        }
    }

    private var effectiveCompactScope: WorkspaceScope {
        for destination in homeNavPath.reversed() {
            if case .file(let path, _, let pending) = destination,
               pending == nil || store.exists(path) {
                return WorkspaceScope(rootPath: path)
            }
        }
        return WorkspaceScope(rootPath: activeScopePath)
    }

    private var activeNewNoteDirectory: String {
        if usesSidebarNavigation {
            switch sidebarSelection ?? .home {
            case .note(let path):
                return WorkspacePath.companionDirectory(for: path)
            case .newDraft(let directory):
                return directory
            case .home, .agent, .calendar, .todos, .contacts, .search:
                return ""
            }
        }
        let activeCompactPath: [WorkspaceDestination]
        switch selectedTab {
        case .home: activeCompactPath = homeNavPath
        case .calendar: activeCompactPath = calendarNavPath
        case .todos: activeCompactPath = todosNavPath
        case .contacts, .search: activeCompactPath = []
        }
        if let last = activeCompactPath.last {
            switch last {
            case .file(let path, _, _):
                return WorkspacePath.companionDirectory(for: path)
            case .newDraft(let directory):
                return directory
            }
        }
        return effectiveCompactScope.companionDirectory
    }

    var body: some View {
        Group {
            #if DEBUG && targetEnvironment(simulator)
            let _ = IdleRenderReview.record("workspace")
            #endif
            if usesSidebarNavigation {
                WorkspaceSplitView(
                    store: store,
                    sync: sync,
                    agentStore: agentStore,
                    selection: $sidebarSelection,
                    detailNavPath: $splitDetailNavPath,
                    contactsNavPath: $contactsNavPath,
                    pendingAutoFocusPath: $pendingAutoFocusPath,
                    searchQuery: $searchQuery,
                    searchSelectedTags: $searchSelectedTags,
                    pendingSearchFocus: $pendingSearchFocus,
                    onShowSettings: { showingSettings = true },
                    onShowSearch: openSearch(tag:focusField:),
                    onOpenEntry: openEntry,
                    onCreateNote: createNewNote(inDirectory:),
                    onSelectHistoryTarget: navigateSidebar(to:),
                    canGoBack: canGoBack,
                    canGoForward: canGoForward,
                    onGoBack: goBackInSidebar,
                    onGoForward: goForwardInSidebar
                )
            } else {
                ZStack {
                    compactTabView
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 20, coordinateSpace: .global)
                                .onEnded { value in
                                    guard !showingTreeSheet,
                                          isAtCompactTabRoot,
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
                        fallbackGroupName: fallbackGroupName,
                        activeScope: effectiveCompactScope,
                        onSelectPath: { selectedPath in
                            selectCompactScope(selectedPath)
                        },
                        onCreateNote: { directory in
                            createNewNote(inDirectory: directory)
                        },
                        onOpenSettings: {
                            showingTreeSheet = false
                            showingSettings = true
                        }
                    )
                }
            }
        }
        .onChange(of: sidebarSelection) { _, newValue in
            guard let newValue else { return }
            recordSidebarHistoryIfNeeded(newValue)
            syncCompactState(from: newValue)
        }
        .onChange(of: usesSidebarNavigation) { _, isSidebar in
            if isSidebar {
                syncSidebarStateFromCompact()
            }
        }
        .focusedSceneValue(\.workspaceActions, WorkspaceCommandActions(
            showHome: {
                if usesSidebarNavigation {
                    splitDetailNavPath = []
                    navigateSidebar(to: .home)
                } else {
                    activeScopePath = WorkspacePath.rootReadme
                    homeNavPath = []
                    selectedTab = .home
                }
            },
            showAgent: {
                if usesSidebarNavigation {
                    splitDetailNavPath = []
                    navigateSidebar(to: .agent)
                } else {
                    showingAgentSheet = true
                }
            },
            showCalendar: {
                if usesSidebarNavigation {
                    splitDetailNavPath = []
                    navigateSidebar(to: .calendar)
                } else {
                    calendarNavPath = []
                    selectedTab = .calendar
                }
            },
            showTodos: {
                if usesSidebarNavigation {
                    splitDetailNavPath = []
                    navigateSidebar(to: .todos)
                } else {
                    todosNavPath = []
                    selectedTab = .todos
                }
            },
            showContacts: {
                if usesSidebarNavigation {
                    navigateSidebar(to: .contacts)
                } else {
                    selectedTab = .contacts
                }
            },
            newNote: {
                createNewNote(inDirectory: activeNewNoteDirectory)
            },
            showSearch: {
                openSearch(tag: nil, focusField: true)
            },
            showSettings: {
                showingSettings = true
            },
            goBack: canGoBack ? goBackInSidebar : nil,
            goForward: canGoForward ? goForwardInSidebar : nil
        ))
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
        .sheet(isPresented: $showingSettings) {
            SettingsView(
                store: store,
                sync: sync,
                agentStore: agentStore,
                joinedGroups: joinedGroups,
                activeGroupLocation: activeGroupLocation,
                fallbackGroupName: fallbackGroupName,
                changeFolder: changeFolder,
                switchGroup: switchGroup,
                createGroup: createGroup,
                joinGroup: joinGroup,
                unlink: unlink
            )
        }
    }

    @ViewBuilder
    private var compactTabView: some View {
        let _ = store.revisionTick
        let scope = effectiveCompactScope
        let index = store.index
        let headerTitle = scope.headerTitle(in: index, textForPath: { store.text(for: $0) })
        let todosBadgeCount = index.todoOutline(filter: .init(), sort: .mostRecent, scope: scope).openCount
        let calendarBadgeCount = index.calendar.filtered(by: .init(), scope: scope).count
        let contactsBadgeCount = index.contacts(in: scope).count

        TabView(selection: $selectedTab) {
            Tab(WorkspaceTab.home.title, systemImage: WorkspaceTab.home.systemImage, value: WorkspaceTab.home) {
                compactHomeTab
            }
            Tab(WorkspaceTab.todos.title, systemImage: WorkspaceTab.todos.systemImage, value: WorkspaceTab.todos) {
                compactTodosTab(scope: scope, headerTitle: headerTitle)
            }
            .badge(todosBadgeCount)
            Tab(WorkspaceTab.calendar.title, systemImage: WorkspaceTab.calendar.systemImage, value: WorkspaceTab.calendar) {
                compactCalendarTab(scope: scope, headerTitle: headerTitle)
            }
            .badge(calendarBadgeCount)
            Tab(WorkspaceTab.contacts.title, systemImage: WorkspaceTab.contacts.systemImage, value: WorkspaceTab.contacts) {
                compactContactsTab(scope: scope, headerTitle: headerTitle)
            }
            .badge(contactsBadgeCount)
            Tab(value: WorkspaceTab.search, role: .search) {
                compactSearchTab(scope: scope, headerTitle: headerTitle)
            }
        }
    }

    private func selectCompactScope(_ selectedPath: String) {
        let normalized = WorkspaceScope(rootPath: selectedPath).rootPath
        activeScopePath = normalized
        homeNavPath = []
        todosNavPath = []
        calendarNavPath = []
        contactsNavPath = []
        searchNavPath = []
        showingTreeSheet = false
    }

    private var compactHomeTab: some View {
        NavigationStack(path: $homeNavPath) {
            WorkspaceDocumentScreen(
                path: activeScopePath,
                isRoot: true,
                autoFocus: false,
                showsBackButton: false,
                showsRootUtilities: false,
                store: store,
                sync: sync,
                onNavigate: { homeNavPath.append($0) },
                onNavigateBack: {},
                onJumpToHierarchy: handleJumpToHierarchy,
                onOpenTagSearch: { tag in openSearch(tag: tag, focusField: false) },
                onOpenTreeSheet: { showingTreeSheet = true }
            )
            .id(activeScopePath)
            .navigationDestination(for: WorkspaceDestination.self) { destination in
                WorkspaceDestinationRouter(
                    destination: destination,
                    store: store,
                    sync: sync,
                    onNavigate: { homeNavPath.append($0) },
                    onNavigateBack: {
                        if !homeNavPath.isEmpty { homeNavPath.removeLast() }
                    },
                    onReplaceTop: { replacement in
                        if !homeNavPath.isEmpty {
                            homeNavPath[homeNavPath.count - 1] = replacement
                        } else {
                            homeNavPath.append(replacement)
                        }
                    },
                    onJumpToHierarchy: handleJumpToHierarchy,
                    onOpenTagSearch: { tag in openSearch(tag: tag, focusField: false) },
                    onOpenTreeSheet: { showingTreeSheet = true }
                )
            }
        }
    }

    private func compactCalendarTab(
        scope: WorkspaceScope,
        headerTitle: (title: String, isFilenameFallback: Bool)
    ) -> some View {
        NavigationStack(path: $calendarNavPath) {
            CalendarView(
                store: store,
                sync: sync,
                activeScope: scope,
                onOpenPage: { path in
                    calendarNavPath.append(.file(path: path, autoFocus: false))
                },
                onJumpToHome: {
                    homeNavPath = []
                    selectedTab = .home
                },
                onOpenTreeSheet: { showingTreeSheet = true },
                scopeHeaderTitle: headerTitle
            )
            .navigationDestination(for: WorkspaceDestination.self) { destination in
                WorkspaceDestinationRouter(
                    destination: destination,
                    store: store,
                    sync: sync,
                    onNavigate: { calendarNavPath.append($0) },
                    onNavigateBack: {
                        if !calendarNavPath.isEmpty { calendarNavPath.removeLast() }
                    },
                    onReplaceTop: { replacement in
                        if !calendarNavPath.isEmpty {
                            calendarNavPath[calendarNavPath.count - 1] = replacement
                        } else {
                            calendarNavPath.append(replacement)
                        }
                    },
                    onJumpToHierarchy: handleJumpToHierarchy,
                    onOpenTagSearch: { tag in openSearch(tag: tag, focusField: false) },
                    onOpenTreeSheet: { showingTreeSheet = true }
                )
            }
        }
    }

    private func compactTodosTab(
        scope: WorkspaceScope,
        headerTitle: (title: String, isFilenameFallback: Bool)
    ) -> some View {
        NavigationStack(path: $todosNavPath) {
            TodosView(
                store: store,
                sync: sync,
                activeScope: scope,
                onOpenPage: { path in
                    todosNavPath.append(.file(path: path, autoFocus: false))
                },
                onOpenSubNote: { draft in
                    todosNavPath.append(.file(
                        path: store.proposedSubNotePath(for: draft),
                        autoFocus: true,
                        pendingSubNote: draft
                    ))
                },
                onJumpToNotes: {
                    homeNavPath = []
                    selectedTab = .home
                },
                onOpenTreeSheet: { showingTreeSheet = true },
                scopeHeaderTitle: headerTitle
            )
            .navigationDestination(for: WorkspaceDestination.self) { destination in
                WorkspaceDestinationRouter(
                    destination: destination,
                    store: store,
                    sync: sync,
                    onNavigate: { todosNavPath.append($0) },
                    onNavigateBack: {
                        if !todosNavPath.isEmpty { todosNavPath.removeLast() }
                    },
                    onReplaceTop: { replacement in
                        if !todosNavPath.isEmpty {
                            todosNavPath[todosNavPath.count - 1] = replacement
                        } else {
                            todosNavPath.append(replacement)
                        }
                    },
                    onJumpToHierarchy: handleJumpToHierarchy,
                    onOpenTagSearch: { tag in openSearch(tag: tag, focusField: false) },
                    onOpenTreeSheet: { showingTreeSheet = true }
                )
            }
        }
    }

    private func compactContactsTab(
        scope: WorkspaceScope,
        headerTitle: (title: String, isFilenameFallback: Bool)
    ) -> some View {
        ContactsTabView(
            store: store,
            sync: sync,
            navPath: $contactsNavPath,
            activeScope: scope,
            onOpenTagSearch: { tag in openSearch(tag: tag, focusField: false) },
            onOpenTreeSheet: { showingTreeSheet = true },
            scopeHeaderTitle: headerTitle
        )
    }

    private func compactSearchTab(
        scope: WorkspaceScope,
        headerTitle: (title: String, isFilenameFallback: Bool)
    ) -> some View {
        NavigationStack(path: $searchNavPath) {
            WorkspaceSearchView(
                store: store,
                query: $searchQuery,
                selectedTags: $searchSelectedTags,
                pendingFocus: $pendingSearchFocus,
                usesBottomSearchTabPlacement: true,
                activeScope: scope,
                onSelectPath: { selectedPath in
                    searchNavPath.append(.file(path: selectedPath, autoFocus: false))
                },
                onOpenTreeSheet: { showingTreeSheet = true },
                scopeHeaderTitle: headerTitle
            )
            .navigationDestination(for: WorkspaceDestination.self) { destination in
                WorkspaceDestinationRouter(
                    destination: destination,
                    store: store,
                    sync: sync,
                    onNavigate: { searchNavPath.append($0) },
                    onNavigateBack: {
                        if !searchNavPath.isEmpty { searchNavPath.removeLast() }
                    },
                    onReplaceTop: { replacement in
                        if !searchNavPath.isEmpty {
                            searchNavPath[searchNavPath.count - 1] = replacement
                        } else {
                            searchNavPath.append(replacement)
                        }
                    },
                    onJumpToHierarchy: handleJumpToHierarchy,
                    onOpenTagSearch: { tag in openSearch(tag: tag, focusField: false) },
                    onOpenTreeSheet: { showingTreeSheet = true }
                )
            }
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
            searchNavPath = []
            selectedTab = .search
        }
    }

    private func openEntry(_ selectedPath: String) {
        if usesSidebarNavigation {
            pendingAutoFocusPath = nil
            if store.index.isContact(path: selectedPath) {
                contactsNavPath = [.file(path: selectedPath, autoFocus: false)]
                navigateSidebar(to: .contacts)
            } else if selectedPath.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame {
                splitDetailNavPath = []
                navigateSidebar(to: .home)
            } else {
                navigateSidebar(to: .note(path: selectedPath))
            }
            return
        }
        if store.index.isContact(path: selectedPath) {
            contactsNavPath = [.file(path: selectedPath, autoFocus: false)]
            selectedTab = .contacts
            return
        }
        activeScopePath = WorkspacePath.rootReadme
        let trail = WorkspacePath.navigationTrail(to: selectedPath, existingPaths: Set(store.paths))
        homeNavPath = trail.map { .file(path: $0, autoFocus: false) }
        selectedTab = .home
    }

    private func handleJumpToHierarchy(_ target: WorkspaceHierarchyTarget) {
        switch target {
        case .note(let path):
            openEntry(path)
        case .contactsRoot:
            contactsNavPath = []
            if usesSidebarNavigation {
                navigateSidebar(to: .contacts)
            } else {
                selectedTab = .contacts
            }
        }
    }

    private func createNewNote(inDirectory directory: String) {
        if usesSidebarNavigation {
            navigateSidebar(to: .newDraft(directory: directory))
        } else {
            selectedTab = .home
            homeNavPath.append(.newDraft(directory: directory))
        }
    }

    private func navigateSidebar(to target: WorkspaceSidebarSelection) {
        sidebarSelection = target
    }

    private func recordSidebarHistoryIfNeeded(_ target: WorkspaceSidebarSelection) {
        guard !isNavigatingSidebarHistory else { return }
        if case .newDraft = target { return }
        if sidebarHistoryIndex < sidebarHistory.count, sidebarHistory[sidebarHistoryIndex] == target {
            return
        }
        if sidebarHistoryIndex < sidebarHistory.count - 1 {
            sidebarHistory.removeSubrange((sidebarHistoryIndex + 1)...)
        }
        sidebarHistory.append(target)
        sidebarHistoryIndex = sidebarHistory.count - 1
    }

    private func goBackInSidebar() {
        guard sidebarHistoryIndex > 0 else { return }
        isNavigatingSidebarHistory = true
        sidebarHistoryIndex -= 1
        sidebarSelection = sidebarHistory[sidebarHistoryIndex]
        isNavigatingSidebarHistory = false
    }

    private func goForwardInSidebar() {
        guard sidebarHistoryIndex < sidebarHistory.count - 1 else { return }
        isNavigatingSidebarHistory = true
        sidebarHistoryIndex += 1
        sidebarSelection = sidebarHistory[sidebarHistoryIndex]
        isNavigatingSidebarHistory = false
    }

    private func syncCompactState(from selection: WorkspaceSidebarSelection) {
        selectedTab = WorkspaceTab.tab(for: selection)
        switch selection {
        case .home:
            activeScopePath = WorkspacePath.rootReadme
            homeNavPath = []
        case .calendar:
            calendarNavPath = []
        case .todos:
            todosNavPath = []
        case .agent:
            if !usesSidebarNavigation {
                showingAgentSheet = true
            }
        case .contacts, .search:
            break
        case .note(let path):
            let trail = WorkspacePath.navigationTrail(to: path, existingPaths: Set(store.paths))
            homeNavPath = trail.map { .file(path: $0, autoFocus: false) }
        case .newDraft(let directory):
            homeNavPath = [.newDraft(directory: directory)]
        }
    }

    private func syncSidebarStateFromCompact() {
        if showingAgentSheet {
            showingAgentSheet = false
            sidebarSelection = .agent
            return
        }
        switch selectedTab {
        case .calendar:
            sidebarSelection = .calendar
            splitDetailNavPath = calendarNavPath
        case .todos:
            sidebarSelection = .todos
            splitDetailNavPath = todosNavPath
        case .contacts:
            sidebarSelection = .contacts
        case .search:
            sidebarSelection = .search
            splitDetailNavPath = searchNavPath
        case .home:
            if let last = homeNavPath.last {
                switch last {
                case .file(let path, _, let pendingSubNote):
                    let isPending = pendingSubNote != nil && !store.exists(path)
                    let sidebarPath = isPending ? (pendingSubNote?.parentPath ?? path) : path
                    sidebarSelection = sidebarPath.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
                        ? .home
                        : .note(path: sidebarPath)
                    if isPending { splitDetailNavPath = [last] }
                case .newDraft(let directory):
                    sidebarSelection = .newDraft(directory: directory)
                }
            } else if activeScopePath.caseInsensitiveCompare(WorkspacePath.rootReadme) != .orderedSame {
                sidebarSelection = .note(path: activeScopePath)
            } else {
                sidebarSelection = .home
            }
        }
    }
}

struct WorkspaceDestinationRouter: View {
    let destination: WorkspaceDestination
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let onNavigate: (WorkspaceDestination) -> Void
    let onNavigateBack: () -> Void
    let onReplaceTop: (WorkspaceDestination) -> Void
    let onJumpToHierarchy: (WorkspaceHierarchyTarget) -> Void
    let onOpenTagSearch: (String) -> Void
    var onOpenTreeSheet: (() -> Void)? = nil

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
                onOpenTreeSheet: onOpenTreeSheet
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

struct WorkspaceDocumentScreen: View {
    let initialPath: String?
    let draftDirectory: String?
    let pendingSubNote: PendingSubNote?
    let isRoot: Bool
    let autoFocus: Bool
    let showsBackButton: Bool
    let showsRootUtilities: Bool
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let onNavigate: (WorkspaceDestination) -> Void
    let onNavigateBack: () -> Void
    let onJumpToHierarchy: (WorkspaceHierarchyTarget) -> Void
    let onOpenTagSearch: (String) -> Void
    let onShowSettings: (() -> Void)?
    let onDraftCommitted: ((String) -> Void)?
    let onOpenTreeSheet: (() -> Void)?

    @State private var activePath: String?
    @State private var draftBody: String
    @State private var pendingDraftSaveTask: Task<Void, Never>?
    @State private var focusTitleTrigger = 0
    @State private var focusEditorTrigger = 0
    @State private var pendingSelectionToken = 0
    @State private var pendingSelectionRange: NSRange?
    @State private var isEditingOnCompact: Bool
    @State private var reconciledUnlinkedPath: String?
    @State private var isEditorFocused = false
    @State private var showsProperties = false
    @State private var showsIconEditor = false
    @State private var showsChanges = false
    @State private var confirmsDelete = false
    @State private var noteActionIssue: String?
    @State private var lockToggleTrigger = 0
    @State private var saveErrorTrigger = 0
    @State private var saveRecoveredTrigger = 0

    // In-place Outline Mode state
    @State private var outlineSession: OutlineSessionSnapshot?
    @State private var outlineBuffer = ""
    @State private var confirmsDiscardOutline = false
    @State private var outlineConflict: OutlineConflict?
    @State private var outlineSaveError: String?
    @State private var outlineCommitSuccessTrigger = 0

    // Photo capture & insertion state
    @State private var showingPhotoOptions = false
    @State private var showingPhotosPicker = false
    @State private var showingCamera = false
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var pendingInsertToken = 0
    @State private var pendingInsertText: String?
    @State private var lightboxItem: PhotoLightboxItem?
    @State private var configuringWidget: EmbeddedWidgetEditTarget?
    @State private var editingWidgetSource: EmbeddedWidgetEditTarget?
    @State private var widgetSourceDraft = ""

    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceBreadcrumbTitle) private var breadcrumbTitle
    #endif

    @Environment(\.openURL) private var openURL
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var typeSize

    init(
        path: String?,
        draftDirectory: String? = nil,
        pendingSubNote: PendingSubNote? = nil,
        isRoot: Bool,
        autoFocus: Bool,
        showsBackButton: Bool = true,
        showsRootUtilities: Bool = false,
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        onNavigate: @escaping (WorkspaceDestination) -> Void,
        onNavigateBack: @escaping () -> Void,
        onJumpToHierarchy: @escaping (WorkspaceHierarchyTarget) -> Void,
        onOpenTagSearch: @escaping (String) -> Void,
        onShowSettings: (() -> Void)? = nil,
        onDraftCommitted: ((String) -> Void)? = nil,
        onOpenTreeSheet: (() -> Void)? = nil
    ) {
        self.initialPath = path
        self.draftDirectory = draftDirectory
        self.pendingSubNote = pendingSubNote
        self.isRoot = isRoot
        self.autoFocus = autoFocus
        self.showsBackButton = showsBackButton
        self.showsRootUtilities = showsRootUtilities
        self.store = store
        self.sync = sync
        self.onNavigate = onNavigate
        self.onNavigateBack = onNavigateBack
        self.onJumpToHierarchy = onJumpToHierarchy
        self.onOpenTagSearch = onOpenTagSearch
        self.onShowSettings = onShowSettings
        self.onDraftCommitted = onDraftCommitted
        self.onOpenTreeSheet = onOpenTreeSheet
        let isUnwrittenSubNote = pendingSubNote != nil
            && !(path.map { store.exists($0) || store.didFailSave($0) } ?? false)
        _activePath = State(initialValue: isUnwrittenSubNote ? nil : path)
        _draftBody = State(initialValue: pendingSubNote?.initialBody ?? "")
        _showsProperties = State(initialValue: path.map { NoteDocument(store.text(for: $0)).isContact } ?? false)
        _isEditingOnCompact = State(initialValue: autoFocus || path == nil || pendingSubNote != nil)
    }

    private var requiresExplicitEditMode: Bool {
        #if targetEnvironment(macCatalyst)
        false
        #else
        UIDevice.current.userInterfaceIdiom == .phone
        #endif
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

    private var isOutlineMode: Bool {
        outlineSession != nil
    }

    private var hasOutlineChanges: Bool {
        guard let outlineSession else { return false }
        return outlineBuffer != outlineSession.initialBuffer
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

    private func documentScopeHeader(for summary: NoteSummary) -> (title: String, isFilenameFallback: Bool) {
        if let activePath {
            return WorkspaceScope(rootPath: activePath).headerTitle(
                in: store.index,
                textForPath: { $0 == activePath ? currentSource : store.text(for: $0) }
            )
        }
        if let pendingSubNote {
            let fallback = pendingSubNote.title.isEmpty ? "New Note" : pendingSubNote.title
            return (summary.isUntitled ? fallback : summary.title, false)
        }
        return (summary.isUntitled ? "New Note" : summary.title, false)
    }

    private func navTitle(for summary: NoteSummary) -> String {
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

    var body: some View {
        #if DEBUG && targetEnvironment(simulator)
        let _ = IdleRenderReview.record(isRoot ? "home" : "note")
        #endif
        let _ = store.revisionTick
        let assetTick = store.assetRevisionTick
        let document = NoteDocument(currentSource)
        let isLocked = document.isLocked
        let summary = NoteSummary(text: document.body, pending: false, blocked: false, showsApproval: false)
        let titleText = navTitle(for: summary)
        let saveFailed = activePath.map { store.didFailSave($0) } ?? false
        let hasSavedDocument = activePath.map { store.exists($0) } ?? false
        let unlinkedForMissingFile: [WorkspaceEntrySummary] = {
            guard let activePath,
                  !hasSavedDocument,
                  !saveFailed,
                  !isOutlineMode,
                  !isContact else {
                return []
            }
            return store.index.directoryCards(forDocumentPath: activePath, excludingLinkedInBody: nil)
        }()
        let editorBody: String = {
            if isOutlineMode { return outlineBuffer }
            if let activePath, !unlinkedForMissingFile.isEmpty {
                return NoteMarkdown.synthesizedDirectoryBody(
                    forDocumentPath: activePath,
                    descendants: unlinkedForMissingFile
                )
            }
            return document.body
        }()
        let interactionMode: EditorInteractionMode = {
            if isLocked && !isOutlineMode { return .locked }
            if isOutlineMode || !requiresExplicitEditMode || isEditingOnCompact || isDraft {
                return .editing
            }
            return .reading
        }()

        Group {
            if isOutlineMode {
                outlineEditor(body: editorBody, interactionMode: interactionMode, document: document, assetTick: assetTick)
            } else {
                segmentedEditor(
                    body: editorBody, interactionMode: interactionMode, document: document,
                    hasSavedDocument: hasSavedDocument, hasSyntheticBody: !unlinkedForMissingFile.isEmpty
                )
            }
        }
        .ignoresSafeArea(.container, edges: .bottom)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if isOutlineMode {
                    if let outlineSaveError {
                        outlineSaveFailureBanner(message: outlineSaveError)
                    }
                } else {
                    if saveFailed {
                        saveFailureBanner
                    } else if isRoot && (store.folderUnavailable || sync.status == .approvalRequired) {
                        Label(store.folderUnavailable
                              ? "Notes folder unavailable. Reconnect it or choose a folder in Settings."
                              : "Sharing paused. Unlink this \(deviceLabel) in Settings to join again.",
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
                }
            }
        }
        .navigationTitle(isOutlineMode ? titleText : "")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isOutlineMode || (!isRoot && showsBackButton))
        .modifier(OutlineModeTitleModifier(isOutlineMode: isOutlineMode))
        .toolbar {
            if isOutlineMode {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Cancel") {
                        handleCancelOutline()
                    }
                    .accessibilityIdentifier("outline-cancel-button")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        commitOutline(forceOverwriteConflicts: false)
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("outline-done-button")
                    .accessibilityHint("Saves outline and creates nested pages")
                }
            } else {
                if let onOpenTreeSheet {
                    let header = documentScopeHeader(for: summary)
                    ToolbarItem(placement: .principal) {
                        WorkspaceScopeTitleButton(
                            title: header.title,
                            isFilenameFallback: header.isFilenameFallback,
                            action: onOpenTreeSheet
                        )
                    }
                }
                if isRoot && showsRootUtilities, let onShowSettings {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: onShowSettings) {
                            Label("Settings", systemImage: "gearshape")
                        }
                        .keyboardShortcut(",", modifiers: .command)
                        .accessibilityIdentifier("home-settings-button")
                    }
                } else if !isRoot && showsBackButton {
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
                }
                #if targetEnvironment(macCatalyst)
                if showsBackButton, let breadcrumbTitle {
                    ToolbarItem(placement: .topBarLeading) { breadcrumbTitle }
                        .sharedBackgroundVisibility(.hidden)
                }
                #endif
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !isDraft && !isLocked && !sync.collaborators.isEmpty {
                        peopleMenu
                    }
                    if requiresExplicitEditMode && !isLocked && !isOutlineMode && !isDraft {
                        if isEditingOnCompact {
                            Button("Done") {
                                isEditingOnCompact = false
                            }
                            .fontWeight(.semibold)
                            .accessibilityIdentifier("note-edit-toggle")
                        } else {
                            Button {
                                isEditingOnCompact = true
                                focusEditorTrigger += 1
                            } label: {
                                Label("Edit", systemImage: "pencil")
                            }
                            .accessibilityIdentifier("note-edit-toggle")
                        }
                    }
                    if let path = activePath {
                        Menu {
                            #if DEBUG && targetEnvironment(simulator)
                            let _ = IdleRenderReview.record("note-actions")
                            #endif
                            Button {
                                performNoteAction {
                                    try saveMetadata(NoteDocument(currentSource).settingPinned(!document.isPinned), at: path)
                                }
                            } label: {
                                Label(document.isPinned ? "Unpin" : "Pin", systemImage: document.isPinned ? "pin.slash" : "pin")
                            }
                            Button {
                                performNoteAction {
                                    let nextLocked = !isLocked
                                    try saveMetadata(NoteDocument(currentSource).settingLocked(nextLocked), at: path)
                                    if nextLocked && !isContact {
                                        showsProperties = false
                                    }
                                    lockToggleTrigger += 1
                                }
                            } label: {
                                Label(isLocked ? "Unlock" : "Lock", systemImage: isLocked ? "lock.open" : "lock")
                            }
                            .accessibilityIdentifier("note-lock-toggle")
                            if hasSavedDocument && store.supportsChangeHistory {
                                Button { showsChanges = true } label: {
                                    Label("Changes", systemImage: "clock.arrow.circlepath")
                                }
                                .accessibilityIdentifier("note-changes")
                            }
                            if !isContact && !isLocked {
                                Button {
                                    enterOutlineMode(for: path)
                                } label: {
                                    Label("Outline Mode", systemImage: "list.bullet.indent")
                                }
                                .accessibilityIdentifier("note-outline-mode")

                                Menu {
                                    Button {
                                        insertSnippet(EmbeddedWidgetKind.pinned.defaultSnippet)
                                    } label: {
                                        Label("Pinned Widget", systemImage: "pin")
                                    }
                                    Button {
                                        insertSnippet(EmbeddedWidgetKind.recent.defaultSnippet)
                                    } label: {
                                        Label("Recent Widget", systemImage: "clock")
                                    }
                                    Button {
                                        insertSnippet(EmbeddedWidgetKind.due.defaultSnippet)
                                    } label: {
                                        Label("Due Soon Widget", systemImage: "calendar")
                                    }
                                } label: {
                                    Label("Insert", systemImage: "plus.square.on.square")
                                }
                                .accessibilityIdentifier("note-insert-menu")
                            }
                            if !isLocked {
                                Button { showsProperties.toggle() } label: {
                                    Label(
                                        showsProperties ? "Hide Properties" : "Properties",
                                        systemImage: "list.bullet.rectangle"
                                    )
                                }
                                .accessibilityIdentifier("note-properties")
                            }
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
                    if !isContact && !isDraft && !isLocked {
                        Button {
                            addItemToLastList()
                        } label: {
                            Label("Add item", systemImage: "plus")
                        }
                        .accessibilityIdentifier("new-note-button")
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
        .sheet(isPresented: $showsChanges) {
            if let activePath {
                NoteChangesSheet(
                    store: store,
                    path: activePath,
                    noteTitle: titleText,
                    isLocked: isLocked
                ) { restored in
                    try store.restoreVersion(of: activePath, markdown: restored)
                }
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
        .confirmationDialog("Discard outline changes?", isPresented: $confirmsDiscardOutline, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive) {
                exitOutlineMode()
            }
            Button("Keep Editing", role: .cancel) {}
        } message: {
            Text("Your unsaved outline edits will be lost.")
        }
        .alert("Pages changed outside Outline Mode", isPresented: Binding(
            get: { outlineConflict != nil },
            set: { if !$0 { outlineConflict = nil } }
        )) {
            Button("Keep Editing", role: .cancel) {}
            Button("Overwrite with Outline", role: .destructive) {
                commitOutline(forceOverwriteConflicts: true)
            }
        } message: {
            let names = (outlineConflict?.changedPaths ?? [])
                .map { WorkspacePath.displayName(for: $0) }
                .joined(separator: ", ")
            Text("Updated elsewhere since you opened Outline Mode: \(names).")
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
        .sheet(item: $editingWidgetSource) { target in
            NavigationStack {
                TextEditor(text: $widgetSourceDraft)
                    .font(.body.monospaced())
                    .accessibilityLabel("Widget source")
                    .navigationTitle("Widget Source")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { editingWidgetSource = nil }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") {
                                applyWidgetSourceUpdate(target: target, replacement: widgetSourceDraft)
                                editingWidgetSource = nil
                            }
                        }
                    }
            }
        }
        .sheet(item: $configuringWidget) { target in
            RecentWidgetConfigSheet(
                block: target.block,
                availableTags: store.index.allTags,
                roster: store.roster
            ) { updatedConfig in
                applyWidgetConfigUpdate(target: target, config: updatedConfig)
            }
        }
        .onAppear {
            reconcileUnlinkedDescendants()
            if let activePath, !isLocked {
                sync.showNote(activePath, editing: isEditorFocused)
            }
        }
        .onChange(of: activePath) { _, newPath in
            reconcileUnlinkedDescendants(for: newPath)
        }
        .onChange(of: isLocked) { _, locked in
            if locked {
                isEditingOnCompact = false
            }
            guard let activePath else { return }
            if locked {
                sync.hideNote(activePath)
            } else {
                sync.showNote(activePath, editing: isEditorFocused)
            }
        }
        .onDisappear {
            reconciledUnlinkedPath = nil
            if requiresExplicitEditMode && !isOutlineMode {
                isEditingOnCompact = false
            }
            pendingDraftSaveTask?.cancel()
            if isOutlineMode && hasOutlineChanges {
                commitOutline(forceOverwriteConflicts: false, silentOnDisappear: true)
            }
            if isDraft { commitDraftIfReady(force: true) }
            if let activePath {
                sync.hideNote(activePath)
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
        .sensoryFeedback(.success, trigger: outlineCommitSuccessTrigger)
    }

    private func loadSelectedPhoto(_ item: PhotosPickerItem) {
        Task { @MainActor in
            if let data = try? await item.loadTransferable(type: Data.self),
               let image = UIImage(data: data) {
                attachImage(image)
            }
        }
    }

    private func outlineEditor(
        body editorBody: String, interactionMode: EditorInteractionMode, document: NoteDocument, assetTick: Int
    ) -> some View {
        let isLocked = document.isLocked
        return BlockNoteEditor(
            path: effectivePath,
            body: editorBody,
            mode: .outline,
            interactionMode: interactionMode,
            autoFocus: autoFocus && !isLocked,
            focusTitleTrigger: focusTitleTrigger,
            focusEditorTrigger: focusEditorTrigger,
            assetRevisionTick: assetTick,
            pendingInsertToken: pendingInsertToken,
            pendingInsertText: pendingInsertText,
            pendingSelectionToken: pendingSelectionToken,
            pendingSelectionRange: pendingSelectionRange,
            liveMarkers: (isDraft || isOutlineMode || isLocked) ? [] : sync.liveMarkers,
            liveHighlights: (isDraft || isOutlineMode || isLocked) ? [] : sync.liveHighlights,
            localCollaboratorColor: CollaboratorColor.forName(store.displayName.isEmpty ? "Me" : store.displayName),
            linkIcons: store.index.iconsByPath,
            linkedListNote: { store.index.checklistLinkedNote($0, from: effectivePath) },
            workspaceRevisionTick: store.revisionTick,
            pageIcon: document.icon,
            showsProperties: !isDraft && showsProperties && (!isLocked || isContact),
            canShowProperties: !isDraft,
            propertiesSource: document.propertiesSource,
            workspacePropertyKeys: store.index.allPropertyKeys,
            roster: store.roster,
            isContact: isContact,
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
            widgetContentProvider: { block, hasPinned in
                EmbeddedWidgetEvaluator.content(
                    for: block,
                    in: store.index,
                    roster: store.roster,
                    hostingPath: activePath,
                    documentHasPinnedWidget: hasPinned
                )
            },
            onEdit: { body in
                outlineBuffer = body
                outlineSaveError = nil
            },
            onCreateOrOpenSubNote: handleCreateOrOpenSubNote,
            onOpenLinkedTarget: handleOpenLinkedTarget,
            onOpenTag: onOpenTagSearch,
            onOpenWidgetEntry: { targetPath in
                onNavigate(.file(path: targetPath, autoFocus: false))
            },
            onToggleWidgetTodo: { row in
                _ = store.setTodoChecked(
                    pagePath: row.pagePath,
                    lineLocation: row.item.lineLocation,
                    expectedRawLine: row.item.rawLineText,
                    displayText: row.item.displayText,
                    checked: true
                )
            },
            onConfigureWidget: { block in
                guard !isLocked else { return }
                configuringWidget = EmbeddedWidgetEditTarget(block: block, body: NoteDocument(currentSource).body)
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
                if requiresExplicitEditMode {
                    isEditingOnCompact = false
                }
            },
            onFocusChange: { focused in
                isEditorFocused = focused
                if focused && requiresExplicitEditMode && !isLocked && !isOutlineMode {
                    isEditingOnCompact = true
                }
                if !focused && isDraft {
                    commitDraftIfReady(force: true)
                }
                if let activePath, !isOutlineMode, !isLocked {
                    sync.showNote(activePath, editing: focused)
                }
            },
            onSelectionChange: { selection in
                if let activePath, !isOutlineMode, !isLocked {
                    sync.updateLocalSelection(selection, for: activePath)
                }
            }
        )
    }

    private func segmentedEditor(
        body editorBody: String,
        interactionMode: EditorInteractionMode,
        document: NoteDocument,
        hasSavedDocument: Bool,
        hasSyntheticBody: Bool
    ) -> some View {
        let isLocked = document.isLocked
        return SegmentedNoteEditor(
            store: store,
            path: effectivePath,
            bodyText: editorBody,
            interactionMode: interactionMode,
            autoFocus: autoFocus && !isLocked,
            focusTitleTrigger: focusTitleTrigger,
            focusEditorTrigger: focusEditorTrigger,
            pendingSelectionRange: pendingSelectionRange,
            liveMarkers: (isDraft || isLocked) ? [] : sync.liveMarkers,
            liveHighlights: (isDraft || isLocked) ? [] : sync.liveHighlights,
            focusLastItemTrigger: pendingSelectionToken,
            pendingInsertToken: pendingInsertToken,
            pendingInsertText: pendingInsertText,
            showsProperties: !isDraft && showsProperties && (!isLocked || isContact),
            canShowProperties: !isDraft,
            propertiesSource: document.propertiesSource,
            workspacePropertyKeys: store.index.allPropertyKeys,
            roster: store.roster,
            isContact: isContact,
            pageIcon: document.icon,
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
            widgetContentProvider: { block, hasPinned in
                EmbeddedWidgetEvaluator.content(
                    for: block,
                    in: store.index,
                    roster: store.roster,
                    hostingPath: activePath,
                    documentHasPinnedWidget: hasPinned
                )
            },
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
            onOpenPendingSubNote: handleCreateOrOpenSubNote,
            onOpenTag: onOpenTagSearch,
            onOpenWidgetEntry: { targetPath in
                onNavigate(.file(path: targetPath, autoFocus: false))
            },
            onToggleWidgetTodo: { row in
                _ = store.setTodoChecked(
                    pagePath: row.pagePath,
                    lineLocation: row.item.lineLocation,
                    expectedRawLine: row.item.rawLineText,
                    displayText: row.item.displayText,
                    checked: true
                )
            },
            onConfigureWidget: { block in
                guard !isLocked else { return }
                configuringWidget = EmbeddedWidgetEditTarget(block: block, body: NoteDocument(currentSource).body)
            },
            onEditWidgetSource: { block, fence in
                if let target = EmbeddedWidgetEditTarget(block: block, body: NoteDocument(currentSource).body) {
                    widgetSourceDraft = fence
                    editingWidgetSource = target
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
                if requiresExplicitEditMode {
                    isEditingOnCompact = false
                }
            },
            onFocusChange: { focused in
                isEditorFocused = focused
                if focused && requiresExplicitEditMode && !isLocked && !isOutlineMode {
                    isEditingOnCompact = true
                }
                if !focused && isDraft {
                    commitDraftIfReady(force: true)
                }
                if let activePath, !isOutlineMode, !isLocked {
                    sync.showNote(activePath, editing: focused)
                }
            },
            onSelectionChange: { selection in
                if let activePath, !isOutlineMode, !isLocked {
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
              !store.didFailSave(targetPath),
              !isOutlineMode else {
            return
        }
        let doc = NoteDocument(store.text(for: targetPath))
        guard !doc.isLocked, !doc.isContact else { return }
        let suppressesRootCards = isRoot && EmbeddedWidgetParser.containsRecentWidget(in: doc.body)
        guard !suppressesRootCards else { return }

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

    private func addItemToLastList() {
        guard !isContact, !isDraft, !isOutlineMode else { return }
        let targetPath = activePath ?? initialPath ?? WorkspacePath.rootReadme
        let currentText = store.text(for: targetPath)
        let existingDoc = NoteDocument(currentText)
        guard !existingDoc.isLocked else { return }

        let baseBody: String
        let hadSavedOrDraft = store.exists(targetPath) || store.didFailSave(targetPath)
        if hadSavedOrDraft {
            baseBody = existingDoc.body
        } else {
            let unlinked = store.index.directoryCards(forDocumentPath: targetPath, excludingLinkedInBody: nil)
            if !unlinked.isEmpty {
                baseBody = NoteMarkdown.synthesizedDirectoryBody(
                    forDocumentPath: targetPath,
                    descendants: unlinked
                )
            } else if targetPath.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame {
                baseBody = ""
            } else {
                baseBody = "# \(WorkspacePath.displayName(for: targetPath))"
            }
        }

        let result = NoteMarkdown.appendItems([""], toLastListIn: baseBody, defaultKind: .bullet)
        let updatedSource = hadSavedOrDraft ? existingDoc.replacingBody(with: result.markdown) : result.markdown
        if updatedSource != currentText {
            if hadSavedOrDraft {
                sync.recordLocalBodyEdit(from: existingDoc.body, to: result.markdown, for: targetPath)
            }
            store.edit(targetPath, text: updatedSource)
        }
        activePath = targetPath
        if requiresExplicitEditMode {
            isEditingOnCompact = true
        }
        pendingSelectionRange = result.selection
        pendingSelectionToken += 1
    }

    private func enterOutlineMode(for path: String) {
        let snapshot = PageOutlineEngine.hydrate(
            rootPath: path,
            existingPaths: Set(store.paths),
            textForPath: { store.text(for: $0) }
        )
        outlineSession = snapshot
        outlineBuffer = snapshot.initialBuffer
        outlineSaveError = nil
        outlineConflict = nil
        sync.updateLocalSelection(nil, for: path)
    }

    private func handleCancelOutline() {
        if hasOutlineChanges {
            confirmsDiscardOutline = true
        } else {
            exitOutlineMode()
        }
    }

    private func exitOutlineMode() {
        outlineSession = nil
        outlineBuffer = ""
        outlineSaveError = nil
        outlineConflict = nil
        confirmsDiscardOutline = false
    }

    private func commitOutline(forceOverwriteConflicts: Bool, silentOnDisappear: Bool = false) {
        guard let session = outlineSession else { return }
        let plan = PageOutlineEngine.planCommit(
            buffer: outlineBuffer,
            snapshot: session,
            existingPaths: Set(store.paths),
            textForPath: { store.text(for: $0) },
            creatorReference: store.roster?.currentMember?.reference
        )
        let result = store.applyOutlineCommit(
            writes: plan.writes,
            expectedSources: session.originalSources,
            forceOverwriteConflicts: forceOverwriteConflicts
        )
        switch result {
        case .committed:
            outlineCommitSuccessTrigger += 1
            exitOutlineMode()
        case .noChanges:
            exitOutlineMode()
        case .conflict(let conflict):
            if !silentOnDisappear {
                outlineConflict = conflict
                saveErrorTrigger += 1
            }
        case .failed(let message):
            if !silentOnDisappear {
                outlineSaveError = message
                saveErrorTrigger += 1
            }
        }
    }

    private func outlineSaveFailureBanner(message detail: String) -> some View {
        let summary = VStack(alignment: .leading, spacing: 4) {
            Label("Couldn’t save outline", systemImage: "exclamationmark.triangle.fill")
                .font(typeSize.isAccessibilitySize ? .footnote.weight(.semibold) : .subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Text(detail.isEmpty ? "Your outline is still here. Retry to save all pages." : detail)
                .font(.footnote)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        let retryButton = Button("Retry") {
            commitOutline(forceOverwriteConflicts: false)
        }
        .buttonStyle(.borderedProminent)
        .tint(HighContrastTint.accent)
        .accessibilityIdentifier("outline-retry-button")

        return Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    summary
                    retryButton
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    summary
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
        .accessibilityIdentifier("outline-save-failure-banner")
    }

    private func saveMetadata(_ source: String, at path: String) throws {
        store.edit(path, text: source)
        if store.didFailSave(path) { throw WorkspaceError.Save }
    }

    private func performNoteAction(_ action: () throws -> Void) {
        do { try action() }
        catch { noteActionIssue = error.localizedDescription }
    }

    private func insertSnippet(_ snippet: String) {
        if requiresExplicitEditMode {
            isEditingOnCompact = true
        }
        pendingInsertText = snippet
        pendingInsertToken += 1
    }

    private func applyWidgetConfigUpdate(target: EmbeddedWidgetEditTarget, config: EmbeddedWidgetConfig) {
        applyWidgetSourceUpdate(target: target, replacement: config.serializedMarkdown(kind: target.block.kind))
    }

    private func applyWidgetSourceUpdate(target: EmbeddedWidgetEditTarget, replacement: String) {
        let doc = NoteDocument(currentSource)
        guard !doc.isLocked, let updated = target.updating(doc.body, replacement: replacement) else {
            noteActionIssue = "This widget changed while its settings were open. Open its settings again to retry."
            return
        }
        handleBodyEdit(updated)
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
            if requiresExplicitEditMode {
                isEditingOnCompact = true
            }
            store.promotePendingSubNote(
                parentPath: pendingSubNote.parentPath,
                block: pendingSubNote.block,
                targetPath: target,
                initialText: newBody
            )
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
                return
            }
            sync.recordLocalBodyEdit(from: doc.body, to: newBody, for: activePath)
            store.edit(activePath, text: doc.replacingBody(with: newBody))
            return
        }
        // Deferred draft mode: save to `<currentDirectory>/<sluggified-title>.md` as soon as the title line is finished.
        draftBody = newBody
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
        if requiresExplicitEditMode {
            isEditingOnCompact = true
        }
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
            openURL(url)
            return
        }
        guard let resolved = WorkspacePath.resolveLink(target, from: effectivePath) else { return }
        onNavigate(.file(path: resolved, autoFocus: !store.exists(resolved)))
    }

    private var saveFailureBanner: some View {
        let fileConflict = activePath.map { store.hasFileConflict($0) } ?? false
        let showDetailLine = !(typeSize.isAccessibilitySize && isEditorFocused)
        let message = VStack(alignment: .leading, spacing: 4) {
            Label("Couldn’t save changes", systemImage: "exclamationmark.triangle.fill")
                .font(typeSize.isAccessibilitySize ? .footnote.weight(.semibold) : .subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            if showDetailLine || fileConflict {
                Text(fileConflict
                     ? "This file changed outside Spiti+. Save your edits in a copy."
                     : "Your text is still here. Retry to save it to this device.")
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        let retryButton = Button(fileConflict ? "Save a copy" : "Retry") {
            guard let activePath else { return }
            if fileConflict { store.saveDraftCopy(activePath) } else { store.retrySave(activePath) }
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
                        avatar: avatarFor(peer),
                        colorScheme: colorScheme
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

private struct OutlineModeTitleModifier: ViewModifier {
    let isOutlineMode: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isOutlineMode {
            content.navigationSubtitle("Outline Mode")
        } else {
            content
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
                                .foregroundStyle(row.item.isCurrent ? HighContrastTint.accent : Color(.label))
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            if row.item.isCurrent {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(HighContrastTint.accent)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(.leading, 12 + indent)
                        .padding(.trailing, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(row.item.isCurrent ? HighContrastTint.accent.opacity(0.12) : Color.clear)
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
                .foregroundStyle(item.isCurrent ? HighContrastTint.accent : Color.spitiAccent)
                .frame(minWidth: iconWidth, alignment: .center)
                .accessibilityHidden(true)
        }
    }
}
