import SwiftUI

enum WorkspaceSidebarSelection: Hashable {
    case home
    case agent
    case savedView(id: String)
    case search
    case note(path: String)
    case newDraft(directory: String)
    case web(url: String)

    var activeNotePath: String? {
        switch self {
        case .home:
            return WorkspacePath.rootReadme
        case .note(let path):
            return path
        case .agent, .savedView, .search, .newDraft, .web:
            return nil
        }
    }

    var isWeb: Bool {
        if case .web = self { return true }
        return false
    }

    var webURLString: String? {
        if case .web(let url) = self { return url }
        return nil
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
    var layoutController: WorkspaceLayoutController? = nil
    var onPaneFramesChange: (([UUID: CGRect]) -> Void)? = nil
    var onSplitContainerSizeChange: ((CGSize) -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.openURL) private var openURL
    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceWebViewPool) private var webViewPool
    #endif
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
    @State private var macSplitContainerSize: CGSize = .zero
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
            #if targetEnvironment(macCatalyst)
            if let layoutController {
                macDetailContainer(controller: layoutController)
            } else {
                detailPane
                    .environment(\.workspaceBreadcrumbTitle, macBreadcrumbView(for: rootBreadcrumbDestination))
            }
            #else
            detailPane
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
        #if targetEnvironment(macCatalyst)
        .onReceive(NotificationCenter.default.publisher(for: .spitiToggleSidebar)) { _ in
            toggleMacSidebar()
        }
        #endif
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
            showsAgent: agentStore.isEnabled,
            folderIconImage: { store.folderIconImage(forDirectory: $0) },
            noteIconImage: { store.noteIconImage(forPath: $0, frontmatterIcon: $1) },
            selection: $selection,
            expandedNodeIDs: $expandedNodeIDs,
            onSelect: { target in
                #if targetEnvironment(macCatalyst)
                if handleMacModifiedOpen(target: target, sourcePaneID: nil) { return }
                #endif
                onSelectHistoryTarget(target)
            },
            onDeleteSavedView: { view in
                if view.scope == .household {
                    try? sync.deleteHouseholdSavedView(id: view.id)
                } else {
                    store.deletePersonalSavedView(id: view.id)
                }
                layoutController?.handleDeletedSavedView(id: view.id)
                if selection == .savedView(id: view.id) {
                    onSelectHistoryTarget(.home)
                }
            },
            onOpenPinned: { entry in
                #if targetEnvironment(macCatalyst)
                if handleMacModifiedOpen(target: .note(path: entry.path), sourcePaneID: nil) { return }
                #endif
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
            onOpenInSplit: layoutController.map { controller in
                { target, axis in
                    #if targetEnvironment(macCatalyst)
                    let size = macSplitContainerSize.width > 0 ? macSplitContainerSize : nil
                    #else
                    let size: CGSize? = nil
                    #endif
                    controller.splitActivePane(axis: axis, opening: target, availableSize: size)
                }
            },
            onOpenInNewTab: layoutController.map { controller in
                { target in
                    controller.createTab(opening: target)
                }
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
                    toggleMacSidebar()
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 15, weight: .regular))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("Toggle Sidebar (⇧⌘B)")
                .accessibilityLabel("Toggle Sidebar")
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

    private func measuredBreadcrumbWidth(_ breadcrumbs: [Breadcrumb], maxWidth: CGFloat) -> CGFloat {
        var total: CGFloat = 12 // horizontal padding + breathing room
        for (index, crumb) in breadcrumbs.enumerated() {
            if index > 0 {
                total += 6 + 8 + 6 // spacing + chevron + spacing
            }
            let isCurrent = (index == breadcrumbs.count - 1)
            let font = UIFont.systemFont(ofSize: 13, weight: isCurrent ? .semibold : .regular)
            let textWidth = ceil((crumb.title as NSString).size(withAttributes: [.font: font]).width)
            let hasIcon = crumb.iconImage != nil || (crumb.icon.map { !$0.isEmpty && !WorkspacePath.isSupportedImagePath($0) } ?? false)
            total += textWidth + (hasIcon ? 19 : 0) + 2
        }
        return min(max(total, 64), maxWidth)
    }

    @ViewBuilder
    private func breadcrumbLabel(_ crumb: Breadcrumb, isCurrent: Bool) -> some View {
        HStack(spacing: 5) {
            if let iconImage = crumb.iconImage {
                Image(uiImage: iconImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 14, height: 14)
                    .fixedSize()
            } else if let icon = crumb.icon, !icon.isEmpty, !WorkspacePath.isSupportedImagePath(icon) {
                Text(icon)
                    .font(.system(size: 13))
                    .fixedSize()
            }
            Text(crumb.title)
                .font(.system(size: 13, weight: isCurrent ? .semibold : .regular))
                .foregroundStyle(isCurrent ? Color.primary : Color.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private func macBreadcrumbTitle(_ breadcrumbs: [Breadcrumb], maxWidth: CGFloat = 520) -> some View {
        let width = measuredBreadcrumbWidth(breadcrumbs, maxWidth: maxWidth)
        return HStack(spacing: 6) {
            ForEach(breadcrumbs.indices, id: \.self) { index in
                if index > 0 {
                    Image(systemName: "chevron.forward")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .accessibilityHidden(true)
                }
                let crumb = breadcrumbs[index]
                let isCurrent = (index == breadcrumbs.count - 1)
                if !isCurrent, let open = crumb.open {
                    breadcrumbLabel(crumb, isCurrent: false)
                        .contentShape(Rectangle())
                        .onTapGesture(perform: open)
                        .help(crumb.title)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { open() }
                        .layoutPriority(0)
                } else {
                    breadcrumbLabel(crumb, isCurrent: isCurrent)
                        .layoutPriority(1)
                }
            }
        }
        .padding(.horizontal, 4)
        .lineLimit(1)
        .frame(width: width, height: 32, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Current path")
        .accessibilityValue(breadcrumbs.map(\.title).joined(separator: ", "))
    }
    #endif

    private var detailHistoryToolbarModifier: DetailHistoryToolbarModifier {
        DetailHistoryToolbarModifier(
            showsSidebarToggle: columnVisibility == .detailOnly,
            onShowSidebar: {
                #if targetEnvironment(macCatalyst)
                toggleMacSidebar()
                #else
                withAnimation(.easeInOut(duration: 0.2)) {
                    columnVisibility = .all
                }
                #endif
            },
            canGoBack: canGoBack,
            canGoForward: canGoForward,
            onGoBack: onGoBack,
            onGoForward: onGoForward
        )
    }

    @ViewBuilder
    private var detailPane: some View {
        if case .agent = selection {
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
        } else {
            NavigationStack(path: $detailNavPath) {
                detailRootContent
                    .modifier(detailHistoryToolbarModifier)
                    .navigationDestination(for: WorkspaceDestination.self) { destination in
                        detailDestinationRouter(for: destination)
                    }
            }
        }
    }

    @ViewBuilder
    private var detailRootContent: some View {
        switch selection ?? .home {
        case .home, .note, .newDraft:
            let documentRoute: (path: String?, draftDirectory: String?, isRoot: Bool, autoFocus: Bool, onDraftCommitted: ((String) -> Void)?) = {
                switch selection ?? .home {
                case .home:
                    return (
                        WorkspacePath.rootReadme,
                        nil,
                        true,
                        pendingAutoFocusPath == WorkspacePath.rootReadme,
                        nil
                    )
                case .note(let path):
                    return (
                        path,
                        nil,
                        false,
                        pendingAutoFocusPath == path,
                        nil
                    )
                case .newDraft(let directory):
                    return (
                        nil,
                        directory,
                        false,
                        true,
                        { createdPath in
                            pendingAutoFocusPath = createdPath
                            onSelectHistoryTarget(.note(path: createdPath))
                        }
                    )
                default:
                    return (WorkspacePath.rootReadme, nil, true, false, nil)
                }
            }()
            WorkspaceDocumentScreen(
                path: documentRoute.path,
                draftDirectory: documentRoute.draftDirectory,
                isRoot: documentRoute.isRoot,
                autoFocus: documentRoute.autoFocus,
                showsBackButton: false,
                store: store,
                sync: sync,
                onNavigate: handleDocumentNavigate,
                onNavigateBack: onGoBack,
                onJumpToHierarchy: handleJumpToHierarchy,
                onOpenTagSearch: { tag in onShowSearch(tag, false) },
                onDraftCommitted: documentRoute.onDraftCommitted,
                onRegisterFlush: layoutController.map { controller in
                    let paneID = controller.activePaneID
                    return { token, handler in
                        controller.registerFlushHandler(for: paneID, token: token, handler: handler)
                    }
                },
                onUnregisterFlush: layoutController.map { controller in
                    let paneID = controller.activePaneID
                    return { token in
                        controller.unregisterFlushHandler(for: paneID, token: token)
                    }
                },
                shouldKeepPresenceOpen: layoutController.map { controller in
                    { path in
                        controller.activeSelection.activeNotePath?.caseInsensitiveCompare(path) == .orderedSame
                    }
                }
            )

        case .savedView(let id):
            SavedViewDetailView(
                store: store,
                sync: sync,
                viewID: id,
                onOpenPage: { path in
                    #if targetEnvironment(macCatalyst)
                    let target: WorkspaceSidebarSelection = path.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
                        ? .home
                        : .note(path: path)
                    if handleMacModifiedOpen(target: target, sourcePaneID: nil) { return }
                    #endif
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
                onOpenTreeSheet: nil
            )

        case .search:
            WorkspaceSearchView(
                store: store,
                sync: sync,
                query: $searchQuery,
                selectedTags: $searchSelectedTags,
                pendingFocus: $pendingSearchFocus,
                onSelectPath: onOpenEntry,
                onSavedViewCreated: { created in
                    onSelectHistoryTarget(.savedView(id: created.id))
                }
            )

        case .agent:
            EmptyView()

        case .web(let urlString):
            #if targetEnvironment(macCatalyst)
            if let controller = layoutController,
               let validURL = WorkspacePath.webURL(from: urlString) {
                macWebPaneContent(
                    pane: controller.activePane,
                    url: validURL,
                    isActive: true,
                    controller: controller
                )
            } else {
                EmptyView()
            }
            #else
            EmptyView()
            #endif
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
        #if targetEnvironment(macCatalyst)
        let modifiedTarget: WorkspaceSidebarSelection = {
            switch destination {
            case .file(let path, _, _):
                return path.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
                    ? .home
                    : .note(path: path)
            case .newDraft(let directory):
                return .newDraft(directory: directory)
            case .search:
                return .search
            }
        }()
        if handleMacModifiedOpen(target: modifiedTarget, sourcePaneID: nil) { return }
        #endif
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

        layoutController?.remapMovedPaths(result.pathMapping)
        if case .note(let activePath) = selection,
           let movedActive = mappedByLower[activePath.lowercased()] {
            selection = .note(path: movedActive)
        }
    }

    private func performSidebarDelete(_ paths: [String]) {
        do {
            try store.softDelete(paths)
            layoutController?.handleDeletedNotes(Set(paths))
            let deletedLower = Set(paths.map { $0.lowercased() })
            if case .note(let activePath) = selection, deletedLower.contains(activePath.lowercased()) {
                selection = .home
            }
        } catch {
            deleteErrorMessage = error.localizedDescription
        }
    }

    #if targetEnvironment(macCatalyst)
    private func handleMacOpenWebLink(
        url: URL,
        mode: WorkspaceLinkOpenMode,
        sourcePaneID: UUID?
    ) {
        guard let validURL = WorkspacePath.webURL(from: url.absoluteString) else { return }
        if mode == .externalBrowser {
            openURL(validURL)
            return
        }
        guard let layoutController else {
            openURL(validURL)
            return
        }
        let targetSelection = WorkspaceSidebarSelection.web(url: validURL.absoluteString)
        let size = macSplitContainerSize.width > 0 ? macSplitContainerSize : nil
        let paneID = sourcePaneID ?? layoutController.activePaneID
        switch mode {
        case .externalBrowser:
            openURL(validURL)
        case .backgroundTab:
            layoutController.createBackgroundTab(opening: targetSelection)
        case .newTab:
            layoutController.createTab(opening: targetSelection)
        case .splitVertical:
            if !layoutController.splitPane(id: paneID, axis: .vertical, opening: targetSelection, availableSize: size) {
                layoutController.createTab(opening: targetSelection)
            }
        case .splitHorizontal:
            if !layoutController.splitPane(id: paneID, axis: .horizontal, opening: targetSelection, availableSize: size) {
                layoutController.createTab(opening: targetSelection)
            }
        }
    }

    private func handleMacLinkOpen(
        target: String,
        mode: WorkspaceLinkOpenMode,
        fromPath: String,
        sourcePaneID: UUID?,
        controller: WorkspaceLayoutController
    ) {
        if let webURL = WorkspacePath.webURL(from: target) {
            handleMacOpenWebLink(url: webURL, mode: mode, sourcePaneID: sourcePaneID)
            return
        }
        guard let resolved = WorkspacePath.resolveLink(target, from: fromPath) else { return }
        let targetSelection: WorkspaceSidebarSelection = resolved.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
            ? .home
            : .note(path: resolved)
        let size = macSplitContainerSize.width > 0 ? macSplitContainerSize : nil
        let paneID = sourcePaneID ?? controller.activePaneID
        switch mode {
        case .splitVertical:
            controller.splitPane(id: paneID, axis: .vertical, opening: targetSelection, availableSize: size)
        case .splitHorizontal:
            controller.splitPane(id: paneID, axis: .horizontal, opening: targetSelection, availableSize: size)
        case .newTab:
            controller.createTab(opening: targetSelection)
        case .backgroundTab:
            controller.createBackgroundTab(opening: targetSelection)
        case .externalBrowser:
            break
        }
    }

    private func handleMacModifiedOpen(
        target: WorkspaceSidebarSelection,
        sourcePaneID: UUID?
    ) -> Bool {
        guard let layoutController else { return false }
        if MacKeyModifiers.isCommandPressed {
            MacKeyModifiers.clear()
            layoutController.createBackgroundTab(opening: target)
            return true
        }
        if MacKeyModifiers.isShiftPressed {
            MacKeyModifiers.clear()
            let size = macSplitContainerSize.width > 0 ? macSplitContainerSize : nil
            let paneID = sourcePaneID ?? layoutController.activePaneID
            return layoutController.splitPane(id: paneID, axis: .vertical, opening: target, availableSize: size)
        }
        return false
    }

    private func toggleMacSidebar() {
        let shouldShow = columnVisibility == .detailOnly
        withAnimation {
            columnVisibility = shouldShow ? .all : .detailOnly
        }
        if let splitVC = Self.findActiveSplitViewController() {
            if shouldShow {
                splitVC.show(.primary)
            } else {
                splitVC.hide(.primary)
            }
        }
    }

    private static func findActiveSplitViewController() -> UISplitViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        let keyWindow = activeScene?.windows.first(where: \.isKeyWindow) ?? activeScene?.windows.first
        guard let root = keyWindow?.rootViewController else { return nil }
        return findSplitViewController(in: root)
    }

    private static func findSplitViewController(in controller: UIViewController) -> UISplitViewController? {
        if let split = controller as? UISplitViewController {
            return split
        }
        for child in controller.children {
            if let found = findSplitViewController(in: child) {
                return found
            }
        }
        if let presented = controller.presentedViewController,
           let found = findSplitViewController(in: presented) {
            return found
        }
        return nil
    }

    private func macTabIcon(
        for selection: WorkspaceSidebarSelection
    ) -> (systemImage: String, emoji: String?, image: UIImage?, cacheKey: String?) {
        let _ = store.assetRevisionTick
        switch selection {
        case .home:
            let path = WorkspacePath.rootReadme
            let rawIcon = store.index.entry(forPath: path)?.icon
            let img = store.noteIconImage(forPath: path, frontmatterIcon: rawIcon)
            let emoji = (img == nil && rawIcon.map { !$0.isEmpty && !WorkspacePath.isSupportedImagePath($0) } == true) ? rawIcon : nil
            return ("house", emoji, img, rawIcon)
        case .agent:
            return ("sparkles", nil, nil, nil)
        case .search:
            return ("magnifyingglass", nil, nil, nil)
        case .savedView(let id):
            let view = store.savedView(id: id)
            return (view?.systemIcon ?? "line.3.horizontal.decrease.circle", nil, nil, view?.icon)
        case .note(let path):
            let rawIcon = store.index.entry(forPath: path)?.icon
            let img = store.noteIconImage(forPath: path, frontmatterIcon: rawIcon)
            let emoji = (img == nil && rawIcon.map { !$0.isEmpty && !WorkspacePath.isSupportedImagePath($0) } == true) ? rawIcon : nil
            return ("doc.text", emoji, img, rawIcon)
        case .newDraft:
            return ("doc.text", nil, nil, nil)
        case .web:
            return ("globe", nil, nil, nil)
        }
    }

    @ViewBuilder
    private func macDetailContainer(controller: WorkspaceLayoutController) -> some View {
        let tabs = controller.tabs
        let tabItems = tabs.enumerated().map { index, tab in
            let isActive = tab.id == controller.activeTabID
            let nextIsActive = (index + 1 < tabs.count) && (tabs[index + 1].id == controller.activeTabID)
            let isLast = index == tabs.count - 1
            let resolvedIcon = macTabIcon(for: tab.activePane.selection)
            return WorkspaceTabStripItem(
                id: tab.id,
                title: tab.displayTitle(using: store),
                systemImage: resolvedIcon.systemImage,
                emojiIcon: resolvedIcon.emoji,
                iconImage: resolvedIcon.image,
                iconCacheKey: resolvedIcon.cacheKey,
                isActive: isActive,
                showsTrailingSeparator: !isActive && !nextIsActive && !isLast
            )
        }
        let activePane = controller.activePane
        let activeCrumbs = macBreadcrumbDestination(for: activePane.selection).flatMap {
            macBreadcrumbs(for: $0, inPane: activePane.id, controller: controller)
        }
        let containerWidth = macSplitContainerSize.width > 0 ? macSplitContainerSize.width : 900
        let maxBreadcrumbWidth: CGFloat = controller.hasMultipleTabs
            ? min(340, max(160, containerWidth * 0.35))
            : min(520, max(200, containerWidth - 220))
        let breadcrumbWidth: CGFloat = activeCrumbs.map {
            measuredBreadcrumbWidth($0, maxWidth: maxBreadcrumbWidth)
        } ?? 0
        let leadingButtonsWidth: CGFloat = (columnVisibility == .detailOnly ? 44 : 0)
            + ((controller.canGoBackInActivePane || controller.canGoForwardInActivePane) ? 76 : 0)
        let trailingReserveWidth: CGFloat = controller.hasMultipleTabs ? 180 : 120
        let breadcrumbTabGap: CGFloat = (activeCrumbs != nil && controller.hasMultipleTabs) ? 17 : 0
        let availableForTabs = max(188, containerWidth - breadcrumbWidth - leadingButtonsWidth - trailingReserveWidth - breadcrumbTabGap)
        let desiredTabsWidth = CGFloat(tabs.count) * 180 + 12
        let stripWidth = controller.hasMultipleTabs ? min(desiredTabsWidth, availableForTabs) : 0
        let totalLeadingWidth = breadcrumbWidth + breadcrumbTabGap + stripWidth

        Group {
            if controller.isSingleTabSinglePane {
                detailPane
                    .environment(\.workspaceBreadcrumbTitle, macBreadcrumbView(for: rootBreadcrumbDestination))
                    .environment(\.workspaceOpenLinkInSplit) { target, mode in
                        let fromPath = selection?.activeNotePath ?? WorkspacePath.rootReadme
                        handleMacLinkOpen(
                            target: target,
                            mode: mode,
                            fromPath: fromPath,
                            sourcePaneID: controller.activePaneID,
                            controller: controller
                        )
                    }
                    .environment(\.workspaceOpenWebLink) { url, mode in
                        handleMacOpenWebLink(url: url, mode: mode, sourcePaneID: controller.activePaneID)
                    }
            } else {
                // Enclosing NavigationStack owns the macOS window chrome (NSToolbar):
                // [Sidebar Toggle] [Back/Forward] [Active Breadcrumbs + Tabs...] ... [+] [View Actions]
                NavigationStack {
                    Group {
                        if controller.hasMultiplePanesInActiveTab {
                            WorkspaceSplitTreeView(
                                node: controller.activeTab.root,
                                activePaneID: controller.activePaneID,
                                showsFocusIndicator: true,
                                onFocusPane: { paneID in
                                    controller.focusPane(id: paneID)
                                },
                                onUpdateRatio: { splitID, ratio in
                                    controller.updateSplitRatio(splitID: splitID, ratio: ratio)
                                },
                                onSwapPanes: { firstID, secondID in
                                    controller.swapPanes(firstID, secondID)
                                },
                                leafContent: { pane, isActive in
                                    macSplitLeafView(pane: pane, isActive: isActive, controller: controller)
                                }
                            )
                            .coordinateSpace(name: "workspace-split-tree")
                            .onPreferenceChange(WorkspacePaneFramesPreferenceKey.self) { frames in
                                onPaneFramesChange?(frames)
                            }
                        } else {
                            macSinglePaneInMultiTabContent(pane: activePane, controller: controller)
                        }
                    }
                    .toolbar(removing: .sidebarToggle)
                    .toolbar {
                        if columnVisibility == .detailOnly {
                            ToolbarItem(placement: .topBarLeading) {
                                Button {
                                    toggleMacSidebar()
                                } label: {
                                    Image(systemName: "sidebar.left")
                                        .font(.system(size: 15, weight: .regular))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 28, height: 28)
                                }
                                .buttonStyle(.plain)
                                .help("Show Sidebar (⇧⌘B)")
                                .accessibilityLabel("Show Sidebar")
                                .accessibilityIdentifier("mac-sidebar-toggle")
                            }
                            .sharedBackgroundVisibility(.hidden)
                        }

                        if canGoBack || canGoForward {
                            ToolbarItemGroup(placement: .topBarLeading) {
                                if canGoBack {
                                    Button {
                                        onGoBack()
                                    } label: {
                                        Label("Back", systemImage: "chevron.backward")
                                    }
                                    .accessibilityIdentifier("mac-history-back")
                                }
                                if canGoForward {
                                    Button {
                                        onGoForward()
                                    } label: {
                                        Label("Forward", systemImage: "chevron.forward")
                                    }
                                    .accessibilityIdentifier("mac-history-forward")
                                }
                            }
                        }

                        if activeCrumbs != nil || controller.hasMultipleTabs {
                            if columnVisibility == .detailOnly || controller.canGoBackInActivePane || controller.canGoForwardInActivePane {
                                ToolbarSpacer(.fixed, placement: .topBarLeading)
                            }
                            ToolbarItem(placement: .topBarLeading) {
                                HStack(spacing: 8) {
                                    if let activeCrumbs {
                                        macBreadcrumbTitle(activeCrumbs, maxWidth: maxBreadcrumbWidth)
                                    }
                                    if activeCrumbs != nil && controller.hasMultipleTabs {
                                        Rectangle()
                                            .fill(Color(.separator).opacity(0.6))
                                            .frame(width: 1, height: 16)
                                    }
                                    if controller.hasMultipleTabs {
                                        WorkspaceTabStripView(
                                            items: tabItems,
                                            onSelectTab: { controller.selectTab(id: $0) },
                                            onCloseTab: { _ = controller.closeTab(id: $0) },
                                            onCloseOtherTabs: { controller.closeOtherTabs(keeping: $0) }
                                        )
                                        .frame(width: stripWidth, height: 32)
                                    }
                                }
                                .frame(width: totalLeadingWidth, height: 32, alignment: .leading)
                            }
                            .sharedBackgroundVisibility(.hidden)
                        }

                        if controller.hasMultipleTabs {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button {
                                    controller.createTab(opening: .home)
                                } label: {
                                    Label("New Tab", systemImage: "plus")
                                }
                                .help("New Tab (⌘T)")
                                .accessibilityIdentifier("workspace-new-tab-button")
                            }
                        }
                    }
                }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            macSplitContainerSize = size
            onSplitContainerSizeChange?(size)
        }
    }

    @ViewBuilder
    private func macSinglePaneInMultiTabContent(
        pane: WorkspacePaneState,
        controller: WorkspaceLayoutController
    ) -> some View {
        let perPaneLinkHandler: (String, WorkspaceLinkOpenMode) -> Void = { target, mode in
            let fromPath = pane.selection.activeNotePath ?? WorkspacePath.rootReadme
            handleMacLinkOpen(
                target: target,
                mode: mode,
                fromPath: fromPath,
                sourcePaneID: pane.id,
                controller: controller
            )
        }
        let perPaneWebLinkHandler: (URL, WorkspaceLinkOpenMode) -> Void = { url, mode in
            handleMacOpenWebLink(url: url, mode: mode, sourcePaneID: pane.id)
        }

        Group {
            if case .agent = pane.selection {
                AgentSessionsView(
                    agentStore: agentStore,
                    groupName: store.groupName,
                    onOpenNote: { path in
                        let target: WorkspaceSidebarSelection = path.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
                            ? .home
                            : .note(path: path)
                        if handleMacModifiedOpen(target: target, sourcePaneID: pane.id) { return }
                        controller.navigatePane(id: pane.id, to: target)
                    },
                    onShowSettings: nil,
                    onOpenSession: { route in
                        controller.focusPane(id: pane.id)
                        controller.updatePane(id: pane.id) { $0.agentNavPath.append(route) }
                    }
                )
            } else {
                macSplitLeafRootContent(pane: pane, isActive: true, controller: controller)
            }
        }
        .environment(\.workspaceOpenLinkInSplit, perPaneLinkHandler)
        .environment(\.workspaceOpenWebLink, perPaneWebLinkHandler)
        .navigationDestination(for: WorkspaceDestination.self) { destination in
            WorkspaceDestinationRouter(
                destination: destination,
                store: store,
                sync: sync,
                onNavigate: { next in
                    if case .file(let path, _, _) = next {
                        let target: WorkspaceSidebarSelection = path.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
                            ? .home
                            : .note(path: path)
                        if handleMacModifiedOpen(target: target, sourcePaneID: pane.id) { return }
                    }
                    controller.updatePane(id: pane.id) { $0.detailNavPath.append(next) }
                },
                onNavigateBack: {
                    controller.updatePane(id: pane.id) {
                        if !$0.detailNavPath.isEmpty { $0.detailNavPath.removeLast() }
                    }
                },
                onJumpToHierarchy: { target in
                    switch target {
                    case .note(let path):
                        controller.navigatePane(id: pane.id, to: .note(path: path))
                    case .contactsRoot:
                        controller.navigatePane(id: pane.id, to: .savedView(id: SavedView.defaultContactsID))
                    }
                },
                onOpenTagSearch: { tag in
                    onShowSearch(tag, false)
                }
            )
        }
        .id(pane.id)
    }

    @ViewBuilder
    private func macPaneHeaderLeading(
        pane: WorkspacePaneState,
        controller: WorkspaceLayoutController
    ) -> some View {
        let isFirstLeaf = pane.id == controller.activeTab.root.firstLeafID
        let showsSidebarToggle = isFirstLeaf && columnVisibility == .detailOnly
        HStack(spacing: 6) {
            if showsSidebarToggle {
                Button {
                    withAnimation { columnVisibility = .all }
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help("Show Sidebar")
                .accessibilityLabel("Show Sidebar")
                .accessibilityIdentifier("mac-sidebar-toggle")
            }
            if pane.canGoBack || pane.canGoForward {
                HStack(spacing: 2) {
                    Button {
                        _ = controller.goBack(inPane: pane.id)
                    } label: {
                        Image(systemName: "chevron.backward")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 20, height: 22)
                    }
                    .buttonStyle(.plain)
                    .disabled(!pane.canGoBack)
                    .foregroundStyle(pane.canGoBack ? .primary : .quaternary)
                    .help("Back")

                    Button {
                        _ = controller.goForward(inPane: pane.id)
                    } label: {
                        Image(systemName: "chevron.forward")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 20, height: 22)
                    }
                    .buttonStyle(.plain)
                    .disabled(!pane.canGoForward)
                    .foregroundStyle(pane.canGoForward ? .primary : .quaternary)
                    .help("Forward")
                }
            }
            if let destination = macBreadcrumbDestination(for: pane.selection),
               let crumbs = macBreadcrumbs(for: destination, inPane: pane.id, controller: controller) {
                macBreadcrumbTitle(crumbs)
                    .font(.footnote)
            } else {
                Text(pane.displayTitle(using: store))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
        }
    }

    private func macBreadcrumbDestination(for selection: WorkspaceSidebarSelection) -> WorkspaceDestination? {
        if case .newDraft(let directory) = selection { return .newDraft(directory: directory) }
        guard let path = selection.activeNotePath else { return nil }
        return .file(path: path, autoFocus: false)
    }

    private func macBreadcrumbs(
        for destination: WorkspaceDestination,
        inPane paneID: UUID,
        controller: WorkspaceLayoutController
    ) -> [Breadcrumb]? {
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
        ) { controller.navigatePane(id: paneID, to: .home) }]
        if path?.caseInsensitiveCompare(rootPath) == .orderedSame { return crumbs }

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
                switch parent.target {
                case .note(let parentPath):
                    controller.navigatePane(id: paneID, to: .note(path: parentPath))
                case .contactsRoot:
                    controller.navigatePane(id: paneID, to: .savedView(id: SavedView.defaultContactsID))
                }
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
            crumbs.append(Breadcrumb(title: title, icon: icon, iconImage: iconImage) {
                controller.navigatePane(id: paneID, to: .note(path: path))
            })
        }
        return crumbs
    }

    @ViewBuilder
    private func macGenericPaneHeaderBar(
        pane: WorkspacePaneState,
        isActive: Bool,
        controller: WorkspaceLayoutController
    ) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                macPaneHeaderLeading(pane: pane, controller: controller)
                Spacer(minLength: 8)
                if controller.hasMultiplePanesInActiveTab {
                    Button {
                        controller.closePane(id: pane.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help("Close Pane")
                    .accessibilityLabel("Close Pane")
                    .accessibilityIdentifier("pane-close-\(pane.id.uuidString)")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(isActive ? Color(.secondarySystemBackground) : Color(.systemBackground))
            .draggable(pane.id.uuidString)
            Divider()
        }
    }

    @ViewBuilder
    private func macSplitLeafView(
        pane: WorkspacePaneState,
        isActive: Bool,
        controller: WorkspaceLayoutController
    ) -> some View {
        let navPathBinding = Binding<[WorkspaceDestination]>(
            get: { controller.activeTab.root.pane(id: pane.id)?.detailNavPath ?? [] },
            set: { updated in
                controller.updatePane(id: pane.id) { $0.detailNavPath = updated }
            }
        )
        let agentPathBinding = Binding<[AgentSessionsView.AgentSessionRoute]>(
            get: { controller.activeTab.root.pane(id: pane.id)?.agentNavPath ?? [] },
            set: { updated in
                controller.updatePane(id: pane.id) { $0.agentNavPath = updated }
            }
        )
        let isMultiPane = controller.hasMultiplePanesInActiveTab
        let paneTitle = pane.displayTitle(using: store)
        let perPaneLinkHandler: (String, WorkspaceLinkOpenMode) -> Void = { target, mode in
            let fromPath = pane.selection.activeNotePath ?? WorkspacePath.rootReadme
            handleMacLinkOpen(
                target: target,
                mode: mode,
                fromPath: fromPath,
                sourcePaneID: pane.id,
                controller: controller
            )
        }
        let perPaneWebLinkHandler: (URL, WorkspaceLinkOpenMode) -> Void = { url, mode in
            handleMacOpenWebLink(url: url, mode: mode, sourcePaneID: pane.id)
        }

        if case .agent = pane.selection {
            NavigationStack(path: agentPathBinding) {
                AgentSessionsView(
                    agentStore: agentStore,
                    groupName: store.groupName,
                    onOpenNote: { path in
                        let target: WorkspaceSidebarSelection = path.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
                            ? .home
                            : .note(path: path)
                        if handleMacModifiedOpen(target: target, sourcePaneID: pane.id) { return }
                        controller.navigatePane(id: pane.id, to: target)
                    },
                    onShowSettings: nil,
                    onOpenSession: { route in
                        controller.focusPane(id: pane.id)
                        controller.updatePane(id: pane.id) { $0.agentNavPath.append(route) }
                    }
                )
                .navigationTitle(paneTitle)
                .navigationBarTitleDisplayMode(.inline)
                .safeAreaBar(edge: .top, spacing: 0) {
                    if isMultiPane {
                        macGenericPaneHeaderBar(pane: pane, isActive: isActive, controller: controller)
                    }
                }
                .navigationDestination(for: AgentSessionsView.AgentSessionRoute.self) { route in
                    AgentChatView(
                        agentStore: agentStore,
                        initialSessionID: {
                            if case .existing(let id) = route { return id }
                            return nil
                        }(),
                        onOpenNote: { path in
                            let target: WorkspaceSidebarSelection = path.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
                                ? .home
                                : .note(path: path)
                            if handleMacModifiedOpen(target: target, sourcePaneID: pane.id) { return }
                            controller.navigatePane(id: pane.id, to: target)
                        }
                    )
                }
            }
            .environment(\.workspaceOpenLinkInSplit, perPaneLinkHandler)
        .environment(\.workspaceOpenWebLink, perPaneWebLinkHandler)
            .id(pane.id)
        } else {
            let isDocumentPane: Bool = {
                switch pane.selection {
                case .home, .note, .newDraft, .web: return true
                case .savedView, .search, .agent: return false
                }
            }()
            NavigationStack(path: navPathBinding) {
                macSplitLeafRootContent(pane: pane, isActive: isActive, controller: controller)
                    .navigationTitle(paneTitle)
                    .navigationBarTitleDisplayMode(.inline)
                    .safeAreaBar(edge: .top, spacing: 0) {
                        if isMultiPane && !isDocumentPane {
                            macGenericPaneHeaderBar(pane: pane, isActive: isActive, controller: controller)
                        }
                    }
                    .navigationDestination(for: WorkspaceDestination.self) { destination in
                        WorkspaceDestinationRouter(
                            destination: destination,
                            store: store,
                            sync: sync,
                            onNavigate: { next in
                                controller.focusPane(id: pane.id)
                                if case .file(let path, _, _) = next {
                                    let target: WorkspaceSidebarSelection = path.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
                                        ? .home
                                        : .note(path: path)
                                    if handleMacModifiedOpen(target: target, sourcePaneID: pane.id) { return }
                                }
                                controller.updatePane(id: pane.id) { $0.detailNavPath.append(next) }
                            },
                            onNavigateBack: {
                                controller.updatePane(id: pane.id) {
                                    if !$0.detailNavPath.isEmpty { $0.detailNavPath.removeLast() }
                                }
                            },
                            onJumpToHierarchy: { target in
                                switch target {
                                case .note(let path):
                                    controller.navigatePane(id: pane.id, to: .note(path: path))
                                case .contactsRoot:
                                    controller.navigatePane(id: pane.id, to: .savedView(id: SavedView.defaultContactsID))
                                }
                            },
                            onOpenTagSearch: { tag in
                                controller.focusPane(id: pane.id)
                                onShowSearch(tag, false)
                            }
                        )
                    }
            }
            .environment(\.workspaceOpenLinkInSplit, perPaneLinkHandler)
        .environment(\.workspaceOpenWebLink, perPaneWebLinkHandler)
            .id(pane.id)
        }
    }

    @ViewBuilder
    private func macSplitLeafRootContent(
        pane: WorkspacePaneState,
        isActive: Bool,
        controller: WorkspaceLayoutController
    ) -> some View {
        switch pane.selection {
        case .home, .note, .newDraft:
            let route: (path: String?, draftDirectory: String?, isRoot: Bool, autoFocus: Bool, onDraftCommitted: ((String) -> Void)?) = {
                switch pane.selection {
                case .home:
                    return (WorkspacePath.rootReadme, nil, true, pane.pendingAutoFocusPath == WorkspacePath.rootReadme, nil)
                case .note(let path):
                    return (path, nil, false, pane.pendingAutoFocusPath == path, nil)
                case .newDraft(let directory):
                    return (
                        nil,
                        directory,
                        false,
                        true,
                        { createdPath in
                            controller.updatePane(id: pane.id) { $0.pendingAutoFocusPath = createdPath }
                            controller.navigatePane(id: pane.id, to: .note(path: createdPath))
                        }
                    )
                default:
                    return (WorkspacePath.rootReadme, nil, true, false, nil)
                }
            }()
            WorkspaceDocumentScreen(
                path: route.path,
                draftDirectory: route.draftDirectory,
                isRoot: route.isRoot,
                autoFocus: route.autoFocus,
                showsBackButton: false,
                store: store,
                sync: sync,
                onNavigate: { destination in
                    let modifiedTarget: WorkspaceSidebarSelection = {
                        switch destination {
                        case .file(let path, _, _):
                            return path.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
                                ? .home
                                : .note(path: path)
                        case .newDraft(let directory):
                            return .newDraft(directory: directory)
                        case .search:
                            return .search
                        }
                    }()
                    if handleMacModifiedOpen(target: modifiedTarget, sourcePaneID: pane.id) { return }
                    controller.focusPane(id: pane.id)
                    switch destination {
                    case .file(_, _, .some):
                        controller.updatePane(id: pane.id) { $0.detailNavPath.append(destination) }
                    case .file(let path, let autoFocus, nil):
                        controller.updatePane(id: pane.id) { $0.pendingAutoFocusPath = autoFocus ? path : nil }
                        if path.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame {
                            controller.navigatePane(id: pane.id, to: .home)
                        } else {
                            controller.navigatePane(id: pane.id, to: .note(path: path))
                        }
                    case .newDraft(let directory):
                        controller.navigatePane(id: pane.id, to: .newDraft(directory: directory))
                    case .search:
                        controller.navigatePane(id: pane.id, to: .search)
                    }
                },
                onNavigateBack: { _ = controller.goBack(inPane: pane.id) },
                onJumpToHierarchy: { target in
                    switch target {
                    case .note(let path):
                        controller.navigatePane(id: pane.id, to: .note(path: path))
                    case .contactsRoot:
                        controller.navigatePane(id: pane.id, to: .savedView(id: SavedView.defaultContactsID))
                    }
                },
                onOpenTagSearch: { tag in
                    controller.focusPane(id: pane.id)
                    onShowSearch(tag, false)
                },
                onDraftCommitted: route.onDraftCommitted,
                isActivePane: isActive,
                embedsToolbarInPaneHeader: controller.hasMultiplePanesInActiveTab,
                paneDragID: controller.hasMultiplePanesInActiveTab ? pane.id.uuidString : nil,
                paneHeaderLeading: controller.hasMultiplePanesInActiveTab
                    ? AnyView(macPaneHeaderLeading(pane: pane, controller: controller))
                    : nil,
                onClosePane: controller.hasMultiplePanesInActiveTab
                    ? { controller.closePane(id: pane.id) }
                    : nil,
                onRegisterFlush: { token, handler in
                    controller.registerFlushHandler(for: pane.id, token: token, handler: handler)
                },
                onUnregisterFlush: { token in
                    controller.unregisterFlushHandler(for: pane.id, token: token)
                },
                shouldKeepPresenceOpen: { path in
                    controller.activeSelection.activeNotePath?.caseInsensitiveCompare(path) == .orderedSame
                },
                onRequestFocusPane: {
                    controller.focusPane(id: pane.id)
                }
            )

        case .savedView(let id):
            SavedViewDetailView(
                store: store,
                sync: sync,
                viewID: id,
                onOpenPage: { path in
                    let target: WorkspaceSidebarSelection = path.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
                        ? .home
                        : .note(path: path)
                    if handleMacModifiedOpen(target: target, sourcePaneID: pane.id) { return }
                    controller.focusPane(id: pane.id)
                    controller.updatePane(id: pane.id) {
                        $0.detailNavPath.append(.file(path: path, autoFocus: false))
                    }
                },
                onOpenSubNote: { draft in
                    controller.focusPane(id: pane.id)
                    controller.updatePane(id: pane.id) {
                        $0.detailNavPath.append(.file(
                            path: store.proposedSubNotePath(for: draft),
                            autoFocus: true,
                            pendingSubNote: draft
                        ))
                    }
                },
                onJumpToHome: {
                    controller.navigatePane(id: pane.id, to: .home)
                },
                onOpenTagSearch: { tag in
                    controller.focusPane(id: pane.id)
                    onShowSearch(tag, false)
                },
                onOpenTreeSheet: nil
            )

        case .search:
            WorkspaceSearchView(
                store: store,
                sync: sync,
                query: $searchQuery,
                selectedTags: $searchSelectedTags,
                pendingFocus: $pendingSearchFocus,
                onSelectPath: { path in
                    let target: WorkspaceSidebarSelection = path.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
                        ? .home
                        : .note(path: path)
                    if handleMacModifiedOpen(target: target, sourcePaneID: pane.id) { return }
                    controller.navigatePane(id: pane.id, to: target)
                },
                onSavedViewCreated: { created in
                    controller.navigatePane(id: pane.id, to: .savedView(id: created.id))
                }
            )

        case .agent:
            EmptyView()

        case .web(let urlString):
            if let validURL = WorkspacePath.webURL(from: urlString) {
                macWebPaneContent(
                    pane: pane,
                    url: validURL,
                    isActive: isActive,
                    controller: controller
                )
            } else {
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private func macWebPaneContent(
        pane: WorkspacePaneState,
        url: URL,
        isActive: Bool,
        controller: WorkspaceLayoutController
    ) -> some View {
        let protectedIDs = Set(controller.activeTab.root.allLeaves.map(\.id))
        let session = (webViewPool ?? WorkspaceWebViewPool()).session(
            for: pane.id,
            initialURL: url,
            initialTitle: pane.webTitle,
            protectedPaneIDs: protectedIDs
        )
        WorkspaceWebPaneView(
            paneID: pane.id,
            url: url,
            initialTitle: pane.webTitle,
            isActive: isActive,
            isMultiPane: controller.hasMultiplePanesInActiveTab,
            canGoBackInPaneHistory: pane.canGoBack,
            canGoForwardInPaneHistory: pane.canGoForward,
            session: session,
            onGoBackPaneHistory: { _ = controller.goBack(inPane: pane.id) },
            onGoForwardPaneHistory: { _ = controller.goForward(inPane: pane.id) },
            onOpenExternalBrowser: { externalURL in
                openURL(externalURL)
            },
            onOpenWebLink: { targetURL, mode in
                handleMacOpenWebLink(url: targetURL, mode: mode, sourcePaneID: pane.id)
            },
            onClosePane: controller.hasMultiplePanesInActiveTab
                ? { controller.closePane(id: pane.id) }
                : nil,
            onFocusPane: {
                controller.focusPane(id: pane.id)
            },
            onMetadataChange: { updatedURL, updatedTitle in
                controller.updateWebPane(id: pane.id, url: updatedURL, title: updatedTitle)
            }
        )
    }
    #endif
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
                    if showsSidebarToggle || canGoBack || canGoForward {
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
