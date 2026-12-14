import SwiftUI

enum WorkspaceSidebarSelection: Hashable {
    case home
    case agent
    case savedView(id: String)
    case search
    case note(path: String)
    case newDraft(directory: String)

    var activeNotePath: String? {
        switch self {
        case .home:
            return WorkspacePath.rootReadme
        case .note(let path):
            return path
        case .agent, .savedView, .search, .newDraft:
            return nil
        }
    }
}

struct WorkspaceSplitView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    @ObservedObject var agentStore: AgentStore
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation
    let onSwitchGroup: (JoinedGroupEntry) async throws -> Void
    @Binding var selection: WorkspaceSidebarSelection?
    @Binding var detailNavPath: [WorkspaceDestination]
    @Binding var contactsNavPath: [WorkspaceDestination]
    @Binding var pendingAutoFocusPath: String?
    @Binding var searchQuery: String
    @Binding var searchSelectedTags: Set<String>
    @Binding var pendingSearchFocus: Bool
    let onShowSettings: () -> Void
    let onShowSearch: (String?, Bool) -> Void
    let onOpenEntry: (String) -> Void
    let onCreateNote: (String) -> Void
    let onSelectHistoryTarget: (WorkspaceSidebarSelection) -> Void
    let canGoBack: Bool
    let canGoForward: Bool
    let onGoBack: () -> Void
    let onGoForward: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var expandedNodeIDs: Set<String> = []
    @State private var pendingDeletePaths: [String] = []
    @State private var appearanceTarget: SettingsPathTarget?
    @State private var deleteErrorMessage: String?
    @State private var switchGroupErrorMessage: String?
    @State private var isSwitchingGroup = false
    @State private var agentNavPath: [AgentSessionsView.AgentSessionRoute] = []
    #if targetEnvironment(macCatalyst)
    @State private var macTopBarHeight: CGFloat = 0
    @State private var macBottomBarHeight: CGFloat = 0
    #endif

    var body: some View {
        let _ = store.revisionTick
        let tree = store.sidebarTree

        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar(tree: tree)
                .navigationSplitViewColumnWidth(
                    min: typeSize.isAccessibilitySize ? 280 : 220,
                    ideal: typeSize.isAccessibilitySize ? 320 : 260,
                    max: 400
                )
        } detail: {
            detailPane
                #if targetEnvironment(macCatalyst)
                .environment(\.workspaceBreadcrumbTitle, macBreadcrumbView(for: rootBreadcrumbDestination))
                #endif
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: selection) { _, newValue in
            detailNavPath = []
            agentNavPath = []
            expandAncestorsIfNeeded(for: newValue, in: tree)
        }
        .onChange(of: store.revisionTick) { _, _ in
            expandAncestorsIfNeeded(for: selection, in: tree)
        }
        .onAppear {
            expandAncestorsIfNeeded(for: selection, in: tree)
        }
        .confirmationDialog(
            pendingDeletePaths.count == 1
                ? "Delete “\(WorkspacePath.displayName(for: pendingDeletePaths[0]))”?"
                : "Delete \(pendingDeletePaths.count) notes?",
            isPresented: Binding(
                get: { !pendingDeletePaths.isEmpty },
                set: { if !$0 { pendingDeletePaths = [] } }
            ),
            titleVisibility: .visible
        ) {
            Button(
                pendingDeletePaths.count == 1 ? "Delete Note" : "Delete \(pendingDeletePaths.count) Notes",
                role: .destructive
            ) {
                let pathsToDelete = pendingDeletePaths
                pendingDeletePaths = []
                performSidebarDelete(pathsToDelete)
            }
        } message: {
            Text("Linked notes will stay in the workspace.")
        }
        .sheet(isPresented: Binding(
            get: { appearanceTarget != nil },
            set: { if !$0 { appearanceTarget = nil } }
        )) {
            if let target = appearanceTarget {
                PathAppearanceSheet(
                    store: store,
                    sync: sync,
                    target: target,
                    defaultScope: .everyoneInGroup
                )
            }
        }
        .alert("Couldn’t delete notes", isPresented: Binding(
            get: { deleteErrorMessage != nil },
            set: { if !$0 { deleteErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deleteErrorMessage ?? "")
        }
        .alert("Couldn’t switch groups", isPresented: Binding(
            get: { switchGroupErrorMessage != nil },
            set: { if !$0 { switchGroupErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(switchGroupErrorMessage ?? "")
        }
    }

    private var toolbarGroupSelectionBinding: Binding<WorkspaceLocation?> {
        Binding(
            get: { activeGroupLocation },
            set: { newLocation in
                guard let newLocation,
                      newLocation != activeGroupLocation,
                      !isSwitchingGroup,
                      let entry = joinedGroups.first(where: { $0.location == newLocation }) else {
                    return
                }
                Task { @MainActor in
                    isSwitchingGroup = true
                    defer { isSwitchingGroup = false }
                    do {
                        try await onSwitchGroup(entry)
                    } catch {
                        switchGroupErrorMessage = error.localizedDescription
                    }
                }
            }
        )
    }

    private var resolvedGroupTitle: String {
        let trimmed = store.groupName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { return trimmed }
        if let active = joinedGroups.first(where: { $0.location == activeGroupLocation }) {
            let name = active.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { return name }
        }
        if let folderName = store.folder?.url.lastPathComponent, !folderName.isEmpty {
            return folderName
        }
        return "Spiti+"
    }

    #if targetEnvironment(macCatalyst)
    private var profileDisplayName: String {
        let local = store.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !local.isEmpty { return local }
        let rosterName = store.roster?.currentMember?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return rosterName.isEmpty ? "Household Member" : rosterName
    }

    private var macProfileSettingsFooter: some View {
        Button(action: onShowSettings) {
            HStack(spacing: 10) {
                if let avatar = WorkspaceMedia.avatarImage(for: store.avatarData) {
                    Image(uiImage: avatar)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 26, height: 26)
                        .clipShape(Circle())
                        .accessibilityHidden(true)
                } else {
                    ContactAvatarBadge(name: profileDisplayName, size: 26)
                }

                Text(profileDisplayName)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color(.label))
                    .lineLimit(1)

                Spacer(minLength: 8)

                Image(systemName: "gearshape")
                    .font(.subheadline)
                    .foregroundStyle(Color(.secondaryLabel))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .hoverEffect(.highlight)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .accessibilityLabel("Settings, \(profileDisplayName), \(resolvedGroupTitle)")
        .accessibilityIdentifier("sidebar-settings-button")
    }
    #endif

    @ViewBuilder
    private func sidebar(tree: [WorkspaceSidebarNode]) -> some View {
        let rootIcon = store.index.iconsByPath[WorkspacePath.rootReadme.lowercased()]
        let isRootUnseen = store.unseenPaths.contains(WorkspacePath.rootReadme.lowercased())

        #if targetEnvironment(macCatalyst)
        let extraInsets = UIEdgeInsets(top: macTopBarHeight, left: 0, bottom: macBottomBarHeight, right: 0)
        #else
        let extraInsets: UIEdgeInsets = .zero
        #endif

        let outline = WorkspaceSidebarOutlineView(
            tree: tree,
            savedViews: store.savedViewSidebarSummaries,
            pinnedItems: store.index.pinnedItems,
            rootIcon: rootIcon,
            assetRevisionTick: store.assetRevisionTick,
            unseenPaths: store.unseenPaths,
            hasUnseenContacts: store.hasUnseenContacts,
            showsAgent: agentStore.isEnabled,
            folderIconImage: { store.folderIconImage(forDirectory: $0) },
            noteIconImage: { store.noteIconImage(forPath: $0, frontmatterIcon: $1) },
            selection: $selection,
            expandedNodeIDs: $expandedNodeIDs,
            onSelect: { target in
                onSelectHistoryTarget(target)
            },
            onDeleteSavedView: { view in
                if view.scope == .household {
                    try? sync.deleteHouseholdSavedView(id: view.id)
                } else {
                    store.deletePersonalSavedView(id: view.id)
                }
                if selection == .savedView(id: view.id) {
                    onSelectHistoryTarget(.home)
                }
            },
            onOpenPinned: { entry in
                onOpenEntry(entry.path)
            },
            onSetPinned: { path, isPinned in
                if let updated = try? NoteDocument(store.text(for: path)).settingPinned(isPinned) {
                    store.edit(path, text: updated)
                }
            },
            onCreateNote: onCreateNote,
            onDeleteNotes: { paths in
                let existing = paths.filter { store.exists($0) }
                if !existing.isEmpty {
                    pendingDeletePaths = existing
                }
            },
            onMoveNode: { sourceNode, destinationDirectory, targetNodeID in
                handleMoveNode(sourceNode, toDirectory: destinationDirectory, expandTargetID: targetNodeID)
            },
            onMarkSeen: { paths in
                store.markNotesSeen(paths: paths)
            },
            onOpenAppearance: { path, title in
                appearanceTarget = LayeredSettingsResolver.target(forNotePath: path, title: title)
            },
            extraContentInsets: extraInsets
        )

        #if targetEnvironment(macCatalyst)
        outline
            .ignoresSafeArea()
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            .safeAreaBar(edge: .top, spacing: 0) {
                SidebarGroupSwitcherView(
                    groupTitle: resolvedGroupTitle,
                    rootIcon: rootIcon,
                    joinedGroups: joinedGroups,
                    activeGroupLocation: activeGroupLocation,
                    hasUnreadRoot: isRootUnseen,
                    style: .macHeader,
                    accessibilityID: "sidebar-group-switcher",
                    onSwitchGroup: onSwitchGroup,
                    onOpenSettings: onShowSettings
                )
                .padding(.horizontal, 8)
                .padding(.top, 2)
                .padding(.bottom, 4)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { macTopBarHeight = $0 }
            }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                macProfileSettingsFooter
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { macBottomBarHeight = $0 }
            }
            .toolbar(removing: .sidebarToggle)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    withAnimation {
                        columnVisibility = .detailOnly
                    }
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("Hide Sidebar")
                .accessibilityLabel("Hide Sidebar")
                .accessibilityIdentifier("mac-sidebar-toggle")
            }
            .sharedBackgroundVisibility(.hidden)
        }
        #else
        outline
            .ignoresSafeArea(edges: .bottom)
            .navigationTitle(resolvedGroupTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarTitleMenu {
                if !joinedGroups.isEmpty {
                    ForEach(joinedGroups) { entry in
                        Button {
                            toolbarGroupSelectionBinding.wrappedValue = entry.location
                        } label: {
                            if entry.location == activeGroupLocation {
                                Label(entry.name, systemImage: "checkmark")
                            } else {
                                Text(entry.name)
                            }
                        }
                    }
                } else {
                    Text(resolvedGroupTitle)
                }
                Divider()
                Button(action: onShowSettings) {
                    Label("Manage Groups…", systemImage: "gearshape")
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onShowSettings) {
                        Label("Settings", systemImage: "gearshape")
                    }
                    .accessibilityIdentifier("sidebar-settings-button")
                }
            }
        #endif
    }

    #if targetEnvironment(macCatalyst)
    private struct Breadcrumb {
        let title: String
        let icon: String?
        let iconImage: UIImage?
        let open: (() -> Void)?

        init(title: String, icon: String? = nil, iconImage: UIImage? = nil, open: (() -> Void)? = nil) {
            self.title = title
            self.icon = icon
            self.iconImage = iconImage
            self.open = open
        }
    }

    private var rootBreadcrumbDestination: WorkspaceDestination? {
        if case .newDraft(let directory) = selection { return .newDraft(directory: directory) }
        guard let path = (selection ?? .home).activeNotePath else { return nil }
        return .file(path: path, autoFocus: false)
    }

    private func macBreadcrumbView(for destination: WorkspaceDestination?) -> AnyView? {
        guard let destination else { return nil }
        let path: String?
        let draftDirectory: String?
        let draftTitle: String?
        switch destination {
        case .file(let destinationPath, _, let pending):
            path = destinationPath
            draftDirectory = nil
            draftTitle = store.exists(destinationPath) ? nil : pending?.title
        case .newDraft(let directory):
            path = nil
            draftDirectory = directory
            draftTitle = "New Note"
        case .search:
            return nil
        }

        let index = store.index
        let _ = store.assetRevisionTick
        let rootPath = WorkspacePath.rootReadme
        let rootEntry = index.entry(forPath: rootPath)
        let rootTitle = rootEntry?.title ?? "Home"
        var crumbs = [Breadcrumb(
            title: rootTitle,
            icon: rootEntry?.icon,
            iconImage: store.noteIconImage(forPath: rootPath, frontmatterIcon: rootEntry?.icon)
        ) { onOpenEntry(rootPath) }]
        if path?.caseInsensitiveCompare(rootPath) == .orderedSame { return AnyView(macBreadcrumbTitle(crumbs)) }

        let hierarchy = WorkspaceSidebarTree.navigationHierarchy(
            forPath: path,
            draftDirectory: draftDirectory,
            in: index,
            sidebarTree: store.sidebarTree
        )
        crumbs += hierarchy.parents.map { parent in
            let parentImage: UIImage? = {
                if case .note(let parentPath) = parent.target {
                    return store.noteIconImage(forPath: parentPath, frontmatterIcon: parent.icon)
                }
                return nil
            }()
            return Breadcrumb(title: parent.title, icon: parent.icon, iconImage: parentImage) {
                // The ancestor may already be selected behind a pushed note.
                detailNavPath = []
                handleJumpToHierarchy(parent.target)
            }
        }
        if let draftTitle {
            crumbs.append(Breadcrumb(title: draftTitle, open: nil))
        } else if let path {
            let entry = index.entry(forPath: path)
            let title = hierarchy.siblings.first(where: \.isCurrent)?.title
                ?? entry?.title
                ?? WorkspacePath.displayName(for: path)
            let icon = hierarchy.siblings.first(where: \.isCurrent)?.icon ?? entry?.icon
            let iconImage = store.noteIconImage(forPath: path, frontmatterIcon: icon)
            crumbs.append(Breadcrumb(title: title, icon: icon, iconImage: iconImage) { onOpenEntry(path) })
        }
        return AnyView(macBreadcrumbTitle(crumbs))
    }

    @ViewBuilder
    private func breadcrumbLabel(_ crumb: Breadcrumb, isCurrent: Bool) -> some View {
        HStack(spacing: 5) {
            if let iconImage = crumb.iconImage {
                Image(uiImage: iconImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 14, height: 14)
            } else if let icon = crumb.icon, !icon.isEmpty, !WorkspacePath.isSupportedImagePath(icon) {
                Text(icon)
                    .font(.system(size: 13))
            }
            Text(crumb.title)
                .fontWeight(isCurrent ? .semibold : .regular)
                .foregroundStyle(isCurrent ? Color.primary : Color.secondary)
        }
    }

    private func macBreadcrumbTitle(_ breadcrumbs: [Breadcrumb]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                ForEach(breadcrumbs.indices, id: \.self) { index in
                    if index > 0 {
                        Image(systemName: "chevron.forward")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    let crumb = breadcrumbs[index]
                    let isCurrent = (index == breadcrumbs.count - 1)
                    if let open = crumb.open {
                        Button(action: open) {
                            breadcrumbLabel(crumb, isCurrent: isCurrent)
                        }
                        .buttonStyle(.plain)
                        .help(crumb.title)
                    } else {
                        breadcrumbLabel(crumb, isCurrent: true)
                    }
                }
            }
            .padding(.horizontal, 4)
            .fixedSize(horizontal: true, vertical: false)

            Menu {
                ForEach(breadcrumbs.indices, id: \.self) { index in
                    let crumb = breadcrumbs[index]
                    if let open = crumb.open {
                        Button(crumb.title, action: open)
                    }
                }
            } label: {
                Text(breadcrumbs.last?.title ?? "Home")
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Current path")
            .accessibilityValue(breadcrumbs.map(\.title).joined(separator: ", "))
        }
        .lineLimit(1)
    }
    #endif

    private var detailHistoryToolbarModifier: DetailHistoryToolbarModifier {
        DetailHistoryToolbarModifier(
            showsSidebarToggle: columnVisibility == .detailOnly,
            onShowSidebar: {
                withAnimation {
                    columnVisibility = .all
                }
            },
            canGoBack: canGoBack,
            canGoForward: canGoForward,
            onGoBack: onGoBack,
            onGoForward: onGoForward
        )
    }

    @ViewBuilder
    private var detailPane: some View {
        switch selection ?? .home {
        case .home:
            NavigationStack(path: $detailNavPath) {
                WorkspaceDocumentScreen(
                    path: WorkspacePath.rootReadme,
                    isRoot: true,
                    autoFocus: pendingAutoFocusPath == WorkspacePath.rootReadme,
                    showsBackButton: false,
                    store: store,
                    sync: sync,
                    onNavigate: handleDocumentNavigate,
                    onNavigateBack: onGoBack,
                    onJumpToHierarchy: handleJumpToHierarchy,
                    onOpenTagSearch: { tag in onShowSearch(tag, false) }
                )
                .id(WorkspacePath.rootReadme)
                .modifier(detailHistoryToolbarModifier)
                .navigationDestination(for: WorkspaceDestination.self) { destination in
                    detailDestinationRouter(for: destination)
                }
            }

        case .agent:
            NavigationStack(path: $agentNavPath) {
                AgentSessionsView(
                    agentStore: agentStore,
                    groupName: store.groupName,
                    onOpenNote: onOpenEntry,
                    onShowSettings: nil,
                    onOpenSession: { route in
                        agentNavPath.append(route)
                    }
                )
                .modifier(detailHistoryToolbarModifier)
                .navigationDestination(for: AgentSessionsView.AgentSessionRoute.self) { route in
                    AgentChatView(
                        agentStore: agentStore,
                        initialSessionID: {
                            if case .existing(let id) = route { return id }
                            return nil
                        }(),
                        onOpenNote: onOpenEntry
                    )
                }
            }

        case .savedView(let id):
            NavigationStack(path: $detailNavPath) {
                SavedViewDetailView(
                    store: store,
                    sync: sync,
                    viewID: id,
                    onOpenPage: { path in
                        detailNavPath.append(.file(path: path, autoFocus: false))
                    },
                    onOpenSubNote: { draft in
                        detailNavPath.append(.file(
                            path: store.proposedSubNotePath(for: draft),
                            autoFocus: true,
                            pendingSubNote: draft
                        ))
                    },
                    onJumpToHome: {
                        detailNavPath = []
                        onSelectHistoryTarget(.home)
                    },
                    onOpenTagSearch: { tag in onShowSearch(tag, false) },
                    onOpenTreeSheet: nil,
                    onOpenSearch: nil
                )
                .id(id)
                .modifier(detailHistoryToolbarModifier)
                .navigationDestination(for: WorkspaceDestination.self) { destination in
                    detailDestinationRouter(for: destination)
                }
            }

        case .search:
            NavigationStack(path: $detailNavPath) {
                WorkspaceSearchView(
                    store: store,
                    sync: sync,
                    query: $searchQuery,
                    selectedTags: $searchSelectedTags,
                    pendingFocus: $pendingSearchFocus,
                    usesBottomSearchTabPlacement: false,
                    onSelectPath: onOpenEntry,
                    onSavedViewCreated: { created in
                        onSelectHistoryTarget(.savedView(id: created.id))
                    }
                )
                .modifier(detailHistoryToolbarModifier)
                .navigationDestination(for: WorkspaceDestination.self) { destination in
                    detailDestinationRouter(for: destination)
                }
            }

        case .note(let path):
            NavigationStack(path: $detailNavPath) {
                WorkspaceDocumentScreen(
                    path: path,
                    isRoot: false,
                    autoFocus: pendingAutoFocusPath == path,
                    showsBackButton: false,
                    store: store,
                    sync: sync,
                    onNavigate: handleDocumentNavigate,
                    onNavigateBack: onGoBack,
                    onJumpToHierarchy: handleJumpToHierarchy,
                    onOpenTagSearch: { tag in onShowSearch(tag, false) }
                )
                .id(path)
                .modifier(detailHistoryToolbarModifier)
                .navigationDestination(for: WorkspaceDestination.self) { destination in
                    detailDestinationRouter(for: destination)
                }
            }

        case .newDraft(let directory):
            NavigationStack(path: $detailNavPath) {
                WorkspaceDocumentScreen(
                    path: nil,
                    draftDirectory: directory,
                    isRoot: false,
                    autoFocus: true,
                    showsBackButton: false,
                    store: store,
                    sync: sync,
                    onNavigate: handleDocumentNavigate,
                    onNavigateBack: onGoBack,
                    onJumpToHierarchy: handleJumpToHierarchy,
                    onOpenTagSearch: { tag in onShowSearch(tag, false) },
                    onDraftCommitted: { createdPath in
                        pendingAutoFocusPath = createdPath
                        onSelectHistoryTarget(.note(path: createdPath))
                    }
                )
                .id("draft::\(directory)")
                .modifier(detailHistoryToolbarModifier)
                .navigationDestination(for: WorkspaceDestination.self) { destination in
                    detailDestinationRouter(for: destination)
                }
            }
        }
    }

    @ViewBuilder
    private func detailDestinationRouter(for destination: WorkspaceDestination) -> some View {
        WorkspaceDestinationRouter(
            destination: destination,
            store: store,
            sync: sync,
            onNavigate: { next in
                detailNavPath.append(next)
            },
            onNavigateBack: {
                if !detailNavPath.isEmpty { detailNavPath.removeLast() }
            },
            onReplaceTop: { replacement in
                if !detailNavPath.isEmpty {
                    detailNavPath[detailNavPath.count - 1] = replacement
                } else {
                    detailNavPath.append(replacement)
                }
            },
            onJumpToHierarchy: handleJumpToHierarchy,
            onOpenTagSearch: { tag in onShowSearch(tag, false) }
        )
        #if targetEnvironment(macCatalyst)
        .environment(\.workspaceBreadcrumbTitle, macBreadcrumbView(for: destination))
        #endif
    }

    private func handleJumpToHierarchy(_ target: WorkspaceHierarchyTarget) {
        switch target {
        case .note(let path):
            onOpenEntry(path)
        case .contactsRoot:
            onSelectHistoryTarget(.savedView(id: SavedView.defaultContactsID))
        }
    }

    private func handleDocumentNavigate(_ destination: WorkspaceDestination) {
        switch destination {
        case .file(_, _, .some):
            detailNavPath.append(destination)
        case .file(let path, let autoFocus, nil):
            pendingAutoFocusPath = autoFocus ? path : nil
            if path.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame {
                onSelectHistoryTarget(.home)
            } else {
                onSelectHistoryTarget(.note(path: path))
            }
        case .newDraft(let directory):
            onCreateNote(directory)
        case .search:
            onShowSearch(nil, true)
        }
    }

    private func expandAncestorsIfNeeded(for current: WorkspaceSidebarSelection?, in tree: [WorkspaceSidebarNode]) {
        guard case .note(let path) = current else { return }
        let ancestors = WorkspaceSidebarTree.ancestorIDs(forNotePath: path, in: tree)
        if !ancestors.isSubset(of: expandedNodeIDs) {
            expandedNodeIDs.formUnion(ancestors)
        }
    }

    private func handleMoveNode(
        _ sourceNode: WorkspaceSidebarNode,
        toDirectory destinationDirectory: String,
        expandTargetID: String?
    ) {
        guard let result = store.moveNode(sourceNode, toDirectory: destinationDirectory) else { return }
        let mappedByLower = Dictionary(
            result.pathMapping.map { ($0.key.lowercased(), $0.value) },
            uniquingKeysWith: { _, latest in latest }
        )

        var updatedExpanded = Set<String>()
        for id in expandedNodeIDs {
            if let remapped = mappedByLower[id.lowercased()] {
                updatedExpanded.insert(remapped)
            } else {
                updatedExpanded.insert(id)
            }
        }
        if let expandTargetID {
            updatedExpanded.insert(expandTargetID)
        }
        expandedNodeIDs = updatedExpanded

        if case .note(let activePath) = selection,
           let movedActive = mappedByLower[activePath.lowercased()] {
            selection = .note(path: movedActive)
        }
    }

    private func performSidebarDelete(_ paths: [String]) {
        do {
            try store.softDelete(paths)
            let deletedLower = Set(paths.map { $0.lowercased() })
            if case .note(let activePath) = selection, deletedLower.contains(activePath.lowercased()) {
                selection = .home
            }
        } catch {
            deleteErrorMessage = error.localizedDescription
        }
    }
}

#if targetEnvironment(macCatalyst)
extension EnvironmentValues {
    @Entry var workspaceBreadcrumbTitle: AnyView? = nil
}
#endif

private struct DetailHistoryToolbarModifier: ViewModifier {
    let showsSidebarToggle: Bool
    let onShowSidebar: () -> Void
    let canGoBack: Bool
    let canGoForward: Bool
    let onGoBack: () -> Void
    let onGoForward: () -> Void

    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceBreadcrumbTitle) private var breadcrumbTitle
    #endif

    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        content
            .toolbar(removing: .sidebarToggle)
            .toolbar {
                if showsSidebarToggle {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: onShowSidebar) {
                            Image(systemName: "sidebar.left")
                                .font(.system(size: 15, weight: .regular))
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 28)
                                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help("Show Sidebar")
                        .accessibilityLabel("Show Sidebar")
                        .accessibilityIdentifier("mac-sidebar-toggle")
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
                if canGoBack || canGoForward {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        if canGoBack {
                            Button(action: onGoBack) {
                                Label("Back", systemImage: "chevron.backward")
                            }
                            .accessibilityIdentifier("mac-history-back")
                        }

                        if canGoForward {
                            Button(action: onGoForward) {
                                Label("Forward", systemImage: "chevron.forward")
                            }
                            .accessibilityIdentifier("mac-history-forward")
                        }
                    }
                }
                if let breadcrumbTitle {
                    if canGoBack || canGoForward {
                        ToolbarSpacer(.fixed, placement: .topBarLeading)
                    }
                    ToolbarItem(placement: .topBarLeading) { breadcrumbTitle }
                        .sharedBackgroundVisibility(.hidden)
                }
            }
        #else
        content
        #endif
    }
}
