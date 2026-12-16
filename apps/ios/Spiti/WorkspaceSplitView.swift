import SwiftUI

enum WorkspaceSidebarSelection: Hashable {
    case home
    case agent
    case search
    case note(path: String)
    case newDraft(NewNoteDraft)
    case web(url: String)
    case whatsNew(markdown: String)
    case pendingUpdates

    var activeNotePath: String? {
        switch self {
        case .home:
            return WorkspacePath.rootReadme
        case .note(let path):
            return path
        case .agent, .search, .newDraft, .web, .whatsNew, .pendingUpdates:
            return nil
        }
    }

    var isWeb: Bool {
        if case .web = self { return true }
        return false
    }

    var isTransientWhatsNew: Bool {
        if case .whatsNew = self { return true }
        return false
    }

    var isTransientUpdatePane: Bool {
        switch self {
        case .whatsNew, .pendingUpdates:
            return true
        case .home, .agent, .search, .note, .newDraft, .web:
            return false
        }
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
    var onOpenGroupInNewWindow: ((JoinedGroupEntry) -> Void)? = nil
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
    var onCreateContact: ((String) -> Void)? = nil
    var onCreateView: ((String) -> Void)? = nil
    var onRunQuickAction: ((ResolvedPathQuickAction, UUID?) -> Void)? = nil
    let onSelectHistoryTarget: (WorkspaceSidebarSelection) -> Void
    var selectedAttachedViewID: String? = nil
    var onSelectAttachedView: ((String?, Bool) -> Void)? = nil
    let canGoBack: Bool
    let canGoForward: Bool
    let onGoBack: () -> Void
    let onGoForward: () -> Void
    var layoutController: WorkspaceLayoutController? = nil
    var onPaneFramesChange: (([UUID: CGRect]) -> Void)? = nil
    var onSplitContainerSizeChange: ((CGSize) -> Void)? = nil
    var showsSidebar: Bool = true
    var windowSceneID: String? = nil
    #if targetEnvironment(macCatalyst)
    var onOpenInNewWindow: ((NavigationTarget, String?, String?) -> Void)? = nil
    #else
    var onOpenInNewWindow: ((WorkspaceSidebarSelection, String?, String?) -> Void)? = nil
    #endif

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.openURL) private var openURL
    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceWebViewPool) private var webViewPool
    #endif
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @AppStorage("spiti.notePropertiesInspectorOpen") private var persistedInspectorOpen = false
    @State private var propertiesInspector = WorkspacePropertiesInspectorController()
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

        let inspectorPresentedBinding = Binding<Bool>(
            get: { propertiesInspector.canPresent && propertiesInspector.isPresented },
            set: { newValue in
                propertiesInspector.setPresented(newValue)
            }
        )

        Group {
            if showsSidebar {
                NavigationSplitView(columnVisibility: $columnVisibility) {
                    sidebar(tree: tree)
                        .navigationSplitViewColumnWidth(
                            min: typeSize.isAccessibilitySize ? 280 : 220,
                            ideal: typeSize.isAccessibilitySize ? 320 : 260,
                            max: 400
                        )
                        #if targetEnvironment(macCatalyst)
                        .toolbar(removing: .sidebarToggle)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button {
                                    toggleMacSidebar()
                                } label: {
                                    Image(systemName: "sidebar.left")
                                        .font(.system(size: 16, weight: .regular))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Toggle Sidebar (⌥⌘S)")
                                .accessibilityLabel("Hide Sidebar")
                                .accessibilityIdentifier("mac-sidebar-toggle")
                            }
                            .sharedBackgroundVisibility(.hidden)
                        }
                        #endif
                } detail: {
                    splitDetailContent
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                splitDetailContent
            }
        }
        .environment(propertiesInspector)
        .inspector(isPresented: inspectorPresentedBinding) {
            if let target = propertiesInspector.activeTarget {
                NotePropertiesInspectorView(
                    source: target.source,
                    roster: store.roster,
                    isContact: target.isContact,
                    isReadOnly: target.isReadOnly,
                    allowsArchiving: target.allowsArchiving,
                    pageIcon: target.pageIcon,
                    pageIconImage: target.pageIconImage,
                    workspacePropertyKeys: store.index.allPropertyKeys,
                    allowedPropertyValues: store.allowedPropertyValues(
                        forNotePath: target.path,
                        noteType: target.noteType
                    ),
                    isSheetPresentation: false,
                    onSaveIcon: target.onSaveIcon,
                    onChange: target.onChange,
                    onDismiss: {
                        propertiesInspector.setPresented(false)
                    }
                )
                .inspectorColumnWidth(
                    min: typeSize.isAccessibilitySize ? 280 : 250,
                    ideal: typeSize.isAccessibilitySize ? 330 : 300,
                    max: 420
                )
            }
        }
        .onChange(of: selection) { _, newValue in
            detailNavPath = []
            agentNavPath = []
            if showsSidebar {
                expandAncestorsIfNeeded(for: newValue, in: tree)
            }
        }
        .onChange(of: store.revisionTick) { _, _ in
            if showsSidebar {
                expandAncestorsIfNeeded(for: selection, in: tree)
            }
        }
        .onAppear {
            propertiesInspector.configurePersistence(
                initialValue: showsSidebar ? persistedInspectorOpen : false,
                onPersist: showsSidebar ? { persistedInspectorOpen = $0 } : nil
            )
            if showsSidebar {
                expandAncestorsIfNeeded(for: selection, in: tree)
            }
        }
        #if targetEnvironment(macCatalyst)
        .onReceive(NotificationCenter.default.publisher(for: .spitiToggleSidebar)) { notification in
            guard showsSidebar else { return }
            if let targetSceneID = notification.object as? String,
               let windowSceneID,
               targetSceneID != windowSceneID {
                return
            }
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
                    target: target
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

    @ViewBuilder
    private var splitDetailContent: some View {
        #if targetEnvironment(macCatalyst)
        if let layoutController {
            MacWorkspaceDetailObserver(controller: layoutController) { observedController in
                macDetailContainer(controller: observedController)
            }
        } else {
            detailPane
                .environment(\.workspaceBreadcrumbTitle, macBreadcrumbView(for: rootBreadcrumbDestination))
        }
        #else
        detailPane
        #endif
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
        let rootIcon = store.rootReadmeIcon
        let isRootUnseen = store.unseenPaths.contains(WorkspacePath.rootReadme.lowercased())

        #if targetEnvironment(macCatalyst)
        let extraInsets = UIEdgeInsets(top: macTopBarHeight, left: 0, bottom: macBottomBarHeight, right: 0)
        #else
        let extraInsets: UIEdgeInsets = .zero
        #endif

        let outline = WorkspaceSidebarOutlineView(
            tree: tree,
            pinnedViewSummariesByPath: store.sidebarPinnedViewSummariesByPath,
            pinnedItems: store.pinnedEntries,
            rootIcon: rootIcon,
            assetRevisionTick: store.assetRevisionTick,
            quickActionsRevisionTick: store.quickActionsRevisionTick,
            unseenPaths: store.activeUnseenPaths,
            showsAgent: agentStore.isEnabled,
            showsHiddenPaths: store.showHiddenPaths,
            hasHiddenPaths: store.hasAnyHiddenPaths,
            folderIconImage: { store.folderIconImage(forDirectory: $0) },
            noteIconImage: { store.noteIconImage(forPath: $0, frontmatterIcon: $1) },
            quickActionsForPath: { path in
                store.resolvedQuickActions(forNotePath: path, surface: .sidebarRow)
            },
            selection: $selection,
            expandedNodeIDs: $expandedNodeIDs,
            onSelect: { target in
                #if targetEnvironment(macCatalyst)
                if handleMacModifiedOpen(target: target, sourcePaneID: nil) { return }
                #endif
                onSelectHistoryTarget(target)
            },
            onOpenPinned: { entry in
                #if targetEnvironment(macCatalyst)
                if handleMacModifiedOpen(target: .note(path: entry.path), sourcePaneID: nil) { return }
                #endif
                onOpenEntry(entry.path)
            },
            onSetPinned: { path, isPinned in
                try? sync.setPinned(isPinned, path: path)
            },
            onCreateNote: onCreateNote,
            onCreateContact: onCreateContact,
            onCreateView: onCreateView,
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
            onRunQuickAction: onRunQuickAction.map { handler in
                { resolved in
                    handler(resolved, nil)
                }
            },
            onOpenInSplit: layoutController.map { controller in
                { target, axis in
                    #if targetEnvironment(macCatalyst)
                    WorkspaceNavigator.execute(
                        target: .selection(target),
                        disposition: .split(axis == .vertical ? .right : .down),
                        sourcePaneID: nil,
                        controller: controller,
                        availableSize: macSplitContainerSize,
                        openExternalURL: { openURL($0) },
                        openInNewWindow: onOpenInNewWindow.map { handler in { handler($0, nil, nil) } }
                    )
                    #else
                    controller.splitActivePane(axis: axis, opening: target, availableSize: nil)
                    #endif
                }
            },
            onOpenInNewTab: layoutController.map { controller in
                { target in
                    controller.createTab(opening: target)
                }
            },
            onOpenInNewWindow: {
                #if targetEnvironment(macCatalyst)
                return onOpenInNewWindow.map { handler in
                    { target in
                        handler(.selection(target), nil, nil)
                    }
                }
                #else
                return nil
                #endif
            }(),
            onToggleShowHiddenPaths: {
                store.toggleShowHiddenPaths()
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
                    onOpenSettings: onShowSettings,
                    onOpenGroupInNewWindow: onOpenGroupInNewWindow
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
                                Label {
                                    Text(entry.name)
                                    if entry.memberCount > 0 {
                                        Text(entry.memberCount == 1 ? "1 member" : "\(entry.memberCount) members")
                                    }
                                } icon: {
                                    Image(systemName: "checkmark")
                                }
                            } else {
                                Text(entry.name)
                                if entry.memberCount > 0 {
                                    Text(entry.memberCount == 1 ? "1 member" : "\(entry.memberCount) members")
                                }
                            }
                        }
                    }
                } else {
                    Text(resolvedGroupTitle)
                }
                if let onOpenGroupInNewWindow, !joinedGroups.isEmpty {
                    Divider()
                    Menu {
                        ForEach(joinedGroups) { entry in
                            Button(entry.name) {
                                onOpenGroupInNewWindow(entry)
                            }
                        }
                    } label: {
                        Label("Open in New Window", systemImage: "macwindow.badge.plus")
                    }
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
    struct MacBreadcrumb {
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

    private var macMaxBreadcrumbWidth: CGFloat {
        let containerWidth = macSplitContainerSize.width > 0 ? macSplitContainerSize.width : (showsSidebar ? 900 : 760)
        return max(showsSidebar ? 240 : 160, containerWidth - (showsSidebar ? 260 : 280))
    }

    private var rootBreadcrumbDestination: WorkspaceDestination? {
        if case .newDraft(let draft) = selection { return .newDraft(draft) }
        guard let path = (selection ?? .home).activeNotePath else { return nil }
        return .file(path: path, autoFocus: false)
    }

    private func buildMacBreadcrumbs(
        for destination: WorkspaceDestination,
        onOpenParent: @escaping (WorkspaceHierarchyTarget) -> Void,
        onOpenPath: @escaping (String) -> Void
    ) -> [MacBreadcrumb]? {
        let path: String?
        let draftDirectory: String?
        let draftTitle: String?
        switch destination {
        case .file(let destinationPath, _, let pending):
            path = destinationPath
            draftDirectory = nil
            draftTitle = store.exists(destinationPath) ? nil : pending?.title
        case .newDraft(let draft):
            path = nil
            draftDirectory = draft.directory
            draftTitle = draft.displayTitle
        case .search:
            return nil
        }

        // Never show the group name / root README in breadcrumbs.
        if path?.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame {
            return nil
        }

        let index = store.index
        let _ = store.assetRevisionTick
        var crumbs: [MacBreadcrumb] = []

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
            return MacBreadcrumb(title: parent.title, icon: parent.icon, iconImage: parentImage) {
                onOpenParent(parent.target)
            }
        }
        if let draftTitle {
            crumbs.append(MacBreadcrumb(title: draftTitle, open: nil))
        } else if let path {
            let entry = index.entry(forPath: path)
            let rawTitle = hierarchy.siblings.first(where: \.isCurrent)?.title
                ?? entry?.title
                ?? WorkspacePath.displayName(for: path)
            let title = WorkspaceArchiveDisplay.titled(rawTitle, isArchived: entry?.isArchived ?? false)
            let icon = hierarchy.siblings.first(where: \.isCurrent)?.icon ?? entry?.icon
            let iconImage = store.noteIconImage(forPath: path, frontmatterIcon: icon)
            crumbs.append(MacBreadcrumb(title: title, icon: icon, iconImage: iconImage) {
                onOpenPath(path)
            })
        }
        return crumbs.isEmpty ? nil : crumbs
    }

    private func macBreadcrumbView(for destination: WorkspaceDestination?) -> EquatableToolbarContent? {
        guard let destination,
              let crumbs = buildMacBreadcrumbs(
                  for: destination,
                  onOpenParent: { target in
                      detailNavPath = []
                      handleJumpToHierarchy(target)
                  },
                  onOpenPath: { onOpenEntry($0) }
              )
        else {
            return nil
        }
        let targetIdentity: String = {
            switch destination {
            case .file(let p, _, _): return p
            case .newDraft(let d): return d.directory
            case .search: return ""
            }
        }()
        let identity = "crumb|\(targetIdentity)|" + crumbs.map { "\($0.title)|\($0.icon ?? "")" }.joined(separator: "/") + "|w=\(Int(macMaxBreadcrumbWidth))|a=\(store.assetRevisionTick)"
        return EquatableToolbarContent(
            identity: identity,
            view: AnyView(macBreadcrumbTitle(crumbs, maxWidth: macMaxBreadcrumbWidth))
        )
    }

    static func measuredBreadcrumbWidth(_ breadcrumbs: [MacBreadcrumb], maxWidth: CGFloat) -> CGFloat {
        var total: CGFloat = 16 // 8pt horizontal padding + 8pt breathing room
        let emojiFont = UIFont.systemFont(ofSize: 13)
        for (index, crumb) in breadcrumbs.enumerated() {
            if index > 0 {
                total += 6 + 10 + 6 // spacing + chevron + spacing
            }
            let isCurrent = (index == breadcrumbs.count - 1)
            let font = UIFont.systemFont(ofSize: 13, weight: isCurrent ? .semibold : .regular)
            let textWidth = ceil((crumb.title as NSString).size(withAttributes: [.font: font]).width)
            let iconWidth: CGFloat
            if crumb.iconImage != nil {
                iconWidth = 14 + 5
            } else if let icon = crumb.icon, !icon.isEmpty, !WorkspacePath.isSupportedImagePath(icon) {
                let measuredIcon = ceil((icon as NSString).size(withAttributes: [.font: emojiFont]).width)
                iconWidth = max(18, measuredIcon) + 5
            } else {
                iconWidth = 0
            }
            total += textWidth + iconWidth + 4
        }
        return min(max(total, 64), maxWidth)
    }

    @ViewBuilder
    private static func breadcrumbLabel(_ crumb: MacBreadcrumb, isCurrent: Bool) -> some View {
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

    static func macBreadcrumbRow(_ breadcrumbs: [MacBreadcrumb]) -> some View {
        HStack(spacing: 6) {
            ForEach(breadcrumbs.indices, id: \.self) { index in
                if index > 0 {
                    Image(systemName: "chevron.forward")
                        .font(.system(size: 10, weight: .semibold))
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
    }

    @ViewBuilder
    private func macBreadcrumbTitle(
        _ breadcrumbs: [MacBreadcrumb],
        maxWidth: CGFloat? = nil
    ) -> some View {
        let row = Self.macBreadcrumbRow(breadcrumbs)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Current path")
            .accessibilityValue(breadcrumbs.map(\.title).joined(separator: ", "))
        if let maxWidth {
            let width = Self.measuredBreadcrumbWidth(breadcrumbs, maxWidth: maxWidth)
            row.frame(width: width, height: 32, alignment: .leading)
        } else {
            row.frame(maxWidth: .infinity, minHeight: 28, maxHeight: 32, alignment: .leading)
        }
    }
    #endif

    private var detailHistoryToolbarModifier: DetailHistoryToolbarModifier {
        DetailHistoryToolbarModifier(
            showsCollapsedSidebarToggle: showsSidebar && columnVisibility == .detailOnly,
            onToggleSidebar: {
                #if targetEnvironment(macCatalyst)
                toggleMacSidebar()
                #endif
            },
            canGoBack: canGoBack,
            canGoForward: canGoForward,
            onGoBack: onGoBack,
            onGoForward: onGoForward,
            onOpenPendingChanges: openPendingChangesPane
        )
    }

    private func openPendingChangesPane() {
        #if targetEnvironment(macCatalyst)
        guard let controller = layoutController else {
            selection = .pendingUpdates
            return
        }
        if let existingPane = controller.activeTab.root.allLeaves.first(where: { $0.selection == .pendingUpdates }) {
            controller.focusPane(id: existingPane.id)
            selection = controller.activeSelection
            return
        }
        if let existingTab = controller.tabs.first(where: { tab in
            tab.root.allLeaves.contains(where: { $0.selection == .pendingUpdates })
        }) {
            controller.selectTab(id: existingTab.id)
            if let existingPane = existingTab.root.allLeaves.first(where: { $0.selection == .pendingUpdates }) {
                controller.focusPane(id: existingPane.id)
            }
            selection = controller.activeSelection
            return
        }
        let openedInSplit = controller.splitActivePane(
            axis: .vertical,
            placement: .after,
            opening: .pendingUpdates,
            availableSize: macSplitContainerSize
        )
        if !openedInSplit {
            controller.createTab(opening: .pendingUpdates)
        }
        selection = controller.activeSelection
        #endif
    }

    @ViewBuilder
    private var detailPane: some View {
        if case .agent = selection {
            NavigationStack(path: $agentNavPath) {
                AgentSessionsView(
                    agentStore: agentStore,
                    groupName: store.groupName,
                    onOpenNote: handleEntryOpen,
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
                        onOpenNote: handleEntryOpen
                    )
                    #if targetEnvironment(macCatalyst)
                    .modifier(MacRestartToolbarModifier(onOpenPendingChanges: openPendingChangesPane))
                    #endif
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
            .environment(\.workspaceRunQuickAction, onRunQuickAction.map { handler in
                { resolved in handler(resolved, nil) }
            })
            .environment(\.workspaceConsumeAutoFocus, { path in
                if pendingAutoFocusPath?.caseInsensitiveCompare(path) == .orderedSame {
                    pendingAutoFocusPath = nil
                }
                if let controller = layoutController,
                   controller.activePane.pendingAutoFocusPath?.caseInsensitiveCompare(path) == .orderedSame {
                    controller.updatePane(id: controller.activePaneID) { $0.pendingAutoFocusPath = nil }
                }
            })
        }
    }

    @ViewBuilder
    private var detailRootContent: some View {
        switch selection ?? .home {
        case .home, .note, .newDraft:
            let documentRoute: (path: String?, draft: NewNoteDraft?, isRoot: Bool, autoFocus: Bool, onDraftCommitted: ((String) -> Void)?) = {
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
                case .newDraft(let draft):
                    return (
                        nil,
                        draft,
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
                draft: documentRoute.draft,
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
                sharesWindowInspectorState: showsSidebar,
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
                },
                externalAttachedViewID: layoutController?.activeAttachedViewID ?? selectedAttachedViewID,
                onSelectAttachedView: onSelectAttachedView,
                onOpenInSplit: layoutController.map { controller in
                    { targetPath, autoFocus in
                        let target: WorkspaceSidebarSelection = targetPath.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
                            ? .home
                            : .note(path: targetPath)
                        #if targetEnvironment(macCatalyst)
                        WorkspaceNavigator.execute(
                            target: .selection(target, autoFocus: autoFocus),
                            disposition: .split(.right),
                            sourcePaneID: controller.activePaneID,
                            controller: controller,
                            availableSize: macSplitContainerSize,
                            openExternalURL: { openURL($0) },
                            openInNewWindow: onOpenInNewWindow.map { handler in { handler($0, nil, nil) } }
                        )
                        #else
                        let paneID = controller.activePaneID
                        if !controller.splitPane(
                            id: paneID,
                            axis: .vertical,
                            opening: target,
                            autoFocus: autoFocus,
                            availableSize: nil
                        ) {
                            controller.updatePane(id: paneID) {
                                $0.pendingAutoFocusPath = autoFocus ? targetPath : nil
                            }
                            controller.navigatePane(id: paneID, to: target)
                        }
                        #endif
                    }
                }
            )
            .environment(\.workspaceRunQuickAction, onRunQuickAction.map { handler in
                { resolved in handler(resolved, nil) }
            })

        case .search:
            WorkspaceSearchView(
                store: store,
                sync: sync,
                query: $searchQuery,
                selectedTags: $searchSelectedTags,
                pendingFocus: $pendingSearchFocus,
                onSelectPath: handleEntryOpen,
                onSavedViewCreated: { created in
                    onSelectHistoryTarget(.note(path: created.id))
                }
            )

        case .agent:
            EmptyView()

        case .web(let urlString):
            #if targetEnvironment(macCatalyst)
            if let controller = layoutController,
               let validURL = WorkspacePath.browserPaneURL(from: urlString) {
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

        case .whatsNew(let markdown):
            #if targetEnvironment(macCatalyst)
            MacWhatsNewTabView(markdown: markdown, store: store)
            #else
            EmptyView()
            #endif

        case .pendingUpdates:
            #if targetEnvironment(macCatalyst)
            MacPendingUpdatesPaneView(store: store)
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
        .modifier(MacRestartToolbarModifier(onOpenPendingChanges: openPendingChangesPane))
        #endif
    }

    private func handleJumpToHierarchy(_ target: WorkspaceHierarchyTarget) {
        switch target {
        case .note(let path):
            onOpenEntry(path)
        case .contactsRoot:
            onSelectHistoryTarget(.note(path: SavedView.defaultContactsPath))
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
            case .newDraft(let draft):
                return .newDraft(draft)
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
        case .newDraft(let draft):
            onSelectHistoryTarget(.newDraft(draft))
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

    private func handleEntryOpen(_ path: String) {
        #if targetEnvironment(macCatalyst)
        let target: WorkspaceSidebarSelection = path.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
            ? .home
            : .note(path: path)
        if handleMacModifiedOpen(target: target, sourcePaneID: nil) { return }
        #endif
        onOpenEntry(path)
    }

    #if targetEnvironment(macCatalyst)
    private func handleMacOpenWebLink(
        url: URL,
        disposition: OpenDisposition,
        sourcePaneID: UUID?
    ) {
        guard let validURL = WorkspacePath.webURL(from: url.absoluteString) else { return }
        guard let layoutController else {
            openURL(validURL)
            return
        }
        WorkspaceNavigator.execute(
            target: .webURL(validURL),
            disposition: disposition,
            sourcePaneID: sourcePaneID,
            controller: layoutController,
            availableSize: macSplitContainerSize,
            openExternalURL: { openURL($0) },
            openInNewWindow: onOpenInNewWindow.map { handler in { handler($0, nil, nil) } }
        )
    }

    private func handleMacLinkOpen(
        target: String,
        disposition: OpenDisposition,
        fromPath: String,
        sourcePaneID: UUID?,
        controller: WorkspaceLayoutController
    ) {
        if let webURL = WorkspacePath.webURL(from: target) {
            handleMacOpenWebLink(url: webURL, disposition: disposition, sourcePaneID: sourcePaneID)
            return
        }
        guard let resolved = WorkspacePath.resolveLink(target, from: fromPath, in: store.index.pathCatalog) else { return }
        let targetSelection: WorkspaceSidebarSelection = resolved.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
            ? .home
            : .note(path: resolved)
        let attachedViewID: String? = {
            guard disposition == .newWindow,
                  let sourcePaneID,
                  let sourcePane = controller.activeTab.root.pane(id: sourcePaneID),
                  sourcePane.selection == targetSelection else {
                return nil
            }
            return sourcePane.attachedViewID
        }()
        WorkspaceNavigator.execute(
            target: .selection(targetSelection),
            disposition: disposition,
            sourcePaneID: sourcePaneID,
            controller: controller,
            availableSize: macSplitContainerSize,
            openExternalURL: { openURL($0) },
            openInNewWindow: onOpenInNewWindow.map { handler in { handler($0, attachedViewID, nil) } }
        )
    }

    private func handleMacModifiedOpen(
        target: WorkspaceSidebarSelection,
        sourcePaneID: UUID?
    ) -> Bool {
        guard let layoutController else { return false }
        let modifiers = MacKeyModifiers.consumeCurrent()
        let disposition = WorkspaceNavigationPolicy.resolve(
            target: .selection(target),
            surface: .note,
            modifiers: modifiers
        )
        guard disposition != .currentPane else { return false }
        return WorkspaceNavigator.execute(
            target: .selection(target),
            disposition: disposition,
            sourcePaneID: sourcePaneID,
            controller: layoutController,
            availableSize: macSplitContainerSize,
            openExternalURL: { openURL($0) },
            openInNewWindow: onOpenInNewWindow.map { handler in { handler($0, nil, nil) } }
        )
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
        case .note(let path):
            if let view = store.savedView(at: path) {
                return (view.systemIcon, view.emojiIcon, nil, view.icon)
            }
            let rawIcon = store.index.entry(forPath: path)?.icon
            let img = store.noteIconImage(forPath: path, frontmatterIcon: rawIcon)
            let emoji = (img == nil && rawIcon.map { !$0.isEmpty && !WorkspacePath.isSupportedImagePath($0) } == true) ? rawIcon : nil
            return ("doc.text", emoji, img, rawIcon)
        case .newDraft:
            return ("doc.text", nil, nil, nil)
        case .web:
            return ("globe", nil, nil, nil)
        case .whatsNew:
            return ("sparkles", nil, nil, nil)
        case .pendingUpdates:
            return ("arrow.trianglehead.2.clockwise", nil, nil, nil)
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
        let maxBreadcrumbWidth = macMaxBreadcrumbWidth

        Group {
            if controller.isSingleTabSinglePane {
                detailPane
                    .environment(
                        \.workspaceBreadcrumbTitle,
                        macLeadingToolbarView(for: activePane, controller: controller, maxWidth: maxBreadcrumbWidth)
                    )
                    .environment(\.workspaceOpenLinkInSplit) { target, disposition in
                        let fromPath = selection?.activeNotePath ?? WorkspacePath.rootReadme
                        handleMacLinkOpen(
                            target: target,
                            disposition: disposition,
                            fromPath: fromPath,
                            sourcePaneID: controller.activePaneID,
                            controller: controller
                        )
                    }
                    .environment(\.workspaceOpenWebLink) { url, disposition in
                        handleMacOpenWebLink(url: url, disposition: disposition, sourcePaneID: controller.activePaneID)
                    }
                    .environment(\.workspaceOpenInNewWindow, onOpenInNewWindow.map { handler in
                        { targetSelection, attachedViewID in
                            handler(.selection(targetSelection), attachedViewID, nil)
                        }
                    })
            } else {
                // Row 1 (NSToolbar): always strictly the current view's controls —
                // [Sidebar Toggle] [Back/Forward] [Active Breadcrumbs] ... [View Actions].
                // Row 2 (.safeAreaBar(edge: .top)): tab strip + [+] only when 2+ tabs exist.
                let outerNavPathBinding = Binding<[WorkspaceDestination]>(
                    get: {
                        controller.hasMultiplePanesInActiveTab ? [] : (controller.activeTab.root.pane(id: activePane.id)?.detailNavPath ?? [])
                    },
                    set: { newPath in
                        guard !controller.hasMultiplePanesInActiveTab else { return }
                        controller.updatePane(id: activePane.id) { $0.detailNavPath = newPath }
                    }
                )
                NavigationStack(path: outerNavPathBinding) {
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
                    .safeAreaBar(edge: .top, spacing: 0) {
                        if controller.hasMultipleTabs {
                            VStack(spacing: 0) {
                                HStack(spacing: 0) {
                                    WorkspaceTabStripView(
                                        items: tabItems,
                                        onSelectTab: { controller.selectTab(id: $0) },
                                        onCloseTab: { _ = controller.closeTab(id: $0) },
                                        onCloseOtherTabs: { controller.closeOtherTabs(keeping: $0) },
                                        onOpenTabInNewWindow: onOpenInNewWindow.map { handler in
                                            { tabID in
                                                guard let tab = controller.tabs.first(where: { $0.id == tabID }) else { return }
                                                let pane = tab.activePane
                                                handler(.selection(pane.selection), pane.attachedViewID, pane.webTitle)
                                            }
                                        }
                                    )
                                    .padding(.leading, 6)
                                    .padding(.vertical, 2)

                                    Divider()
                                        .frame(height: 16)
                                        .padding(.horizontal, 4)

                                    Button {
                                        controller.createTab(opening: .home)
                                    } label: {
                                        Image(systemName: "plus")
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 28, height: 28)
                                    }
                                    .buttonStyle(.plain)
                                    .padding(.trailing, 6)
                                    .help("New Tab (⌘T)")
                                    .accessibilityLabel("New Tab")
                                    .accessibilityIdentifier("workspace-new-tab-button")
                                }
                                Divider()
                            }
                        }
                    }
                    .toolbar {
                        if showsSidebar && columnVisibility == .detailOnly {
                            ToolbarItem(placement: .topBarLeading) {
                                Button {
                                    toggleMacSidebar()
                                } label: {
                                    Image(systemName: "sidebar.left")
                                        .font(.system(size: 16, weight: .regular))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .help("Toggle Sidebar (⌥⌘S)")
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

                        if let activeWebURL = activePane.selection.webURLString.flatMap({ WorkspacePath.browserPaneURL(from: $0) }) {
                            if canGoBack || canGoForward {
                                ToolbarSpacer(.fixed, placement: .topBarLeading)
                            }
                            ToolbarItem(placement: .topBarLeading) {
                                macWebLocationBar(
                                    for: activePane,
                                    url: activeWebURL,
                                    controller: controller,
                                    maxWidth: maxBreadcrumbWidth
                                )
                            }
                            .sharedBackgroundVisibility(.hidden)
                        } else if let activeCrumbs {
                            if canGoBack || canGoForward {
                                ToolbarSpacer(.fixed, placement: .topBarLeading)
                            }
                            ToolbarItem(placement: .topBarLeading) {
                                macBreadcrumbTitle(activeCrumbs, maxWidth: maxBreadcrumbWidth)
                            }
                            .sharedBackgroundVisibility(.hidden)
                        }
                    }
                    .modifier(MacRestartToolbarModifier(onOpenPendingChanges: openPendingChangesPane))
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
        let perPaneLinkHandler: (String, OpenDisposition) -> Void = { target, disposition in
            let fromPath = pane.selection.activeNotePath ?? WorkspacePath.rootReadme
            handleMacLinkOpen(
                target: target,
                disposition: disposition,
                fromPath: fromPath,
                sourcePaneID: pane.id,
                controller: controller
            )
        }
        let perPaneWebLinkHandler: (URL, OpenDisposition) -> Void = { url, disposition in
            handleMacOpenWebLink(url: url, disposition: disposition, sourcePaneID: pane.id)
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
                    onOpenSession: nil
                )
            } else {
                macSplitLeafRootContent(pane: pane, isActive: true, controller: controller)
            }
        }
        .environment(\.workspaceOpenLinkInSplit, perPaneLinkHandler)
        .environment(\.workspaceOpenWebLink, perPaneWebLinkHandler)
        .environment(\.workspaceOpenInNewWindow, onOpenInNewWindow.map { handler in
            { targetSelection, attachedViewID in
                handler(.selection(targetSelection), attachedViewID, nil)
            }
        })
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
                        controller.navigatePane(id: pane.id, to: .note(path: SavedView.defaultContactsPath))
                    }
                },
                onOpenTagSearch: { tag in
                    onShowSearch(tag, false)
                }
            )
            .modifier(MacRestartToolbarModifier(onOpenPendingChanges: openPendingChangesPane))
        }
        .id(pane.id)
    }

    @ViewBuilder
    private func macPaneHeaderLeading(
        pane: WorkspacePaneState,
        controller: WorkspaceLayoutController
    ) -> some View {
        HStack(spacing: 6) {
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
        if case .newDraft(let draft) = selection { return .newDraft(draft) }
        guard let path = selection.activeNotePath else { return nil }
        return .file(path: path, autoFocus: false)
    }

    private func macBreadcrumbs(
        for destination: WorkspaceDestination,
        inPane paneID: UUID,
        controller: WorkspaceLayoutController
    ) -> [MacBreadcrumb]? {
        buildMacBreadcrumbs(
            for: destination,
            onOpenParent: { target in
                switch target {
                case .note(let parentPath):
                    controller.navigatePane(id: paneID, to: .note(path: parentPath))
                case .contactsRoot:
                    controller.navigatePane(id: paneID, to: .note(path: SavedView.defaultContactsPath))
                }
            },
            onOpenPath: { path in
                controller.navigatePane(id: paneID, to: .note(path: path))
            }
        )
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
        let perPaneLinkHandler: (String, OpenDisposition) -> Void = { target, disposition in
            let fromPath = pane.selection.activeNotePath ?? WorkspacePath.rootReadme
            handleMacLinkOpen(
                target: target,
                disposition: disposition,
                fromPath: fromPath,
                sourcePaneID: pane.id,
                controller: controller
            )
        }
        let perPaneWebLinkHandler: (URL, OpenDisposition) -> Void = { url, disposition in
            handleMacOpenWebLink(url: url, disposition: disposition, sourcePaneID: pane.id)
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
            .environment(\.isActiveWorkspacePane, isActive)
            .environment(\.workspaceOpenLinkInSplit, perPaneLinkHandler)
            .environment(\.workspaceOpenWebLink, perPaneWebLinkHandler)
            .environment(\.workspaceOpenInNewWindow, onOpenInNewWindow.map { handler in
                { targetSelection, attachedViewID in
                    handler(.selection(targetSelection), attachedViewID, nil)
                }
            })
            .id(pane.id)
        } else {
            let showsGenericPaneHeader = isMultiPane && !pane.selection.isWeb
            NavigationStack(path: navPathBinding) {
                macSplitLeafRootContent(pane: pane, isActive: isActive, controller: controller)
                    .navigationTitle(paneTitle)
                    .navigationBarTitleDisplayMode(.inline)
                    .safeAreaBar(edge: .top, spacing: 0) {
                        if showsGenericPaneHeader {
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
                                    controller.navigatePane(id: pane.id, to: .note(path: SavedView.defaultContactsPath))
                                }
                            },
                            onOpenTagSearch: { tag in
                                controller.focusPane(id: pane.id)
                                onShowSearch(tag, false)
                            }
                        )
                    }
            }
            .environment(\.isActiveWorkspacePane, isActive)
            .environment(\.workspaceOpenLinkInSplit, perPaneLinkHandler)
            .environment(\.workspaceOpenWebLink, perPaneWebLinkHandler)
            .environment(\.workspaceOpenInNewWindow, onOpenInNewWindow.map { handler in
                { targetSelection, attachedViewID in
                    handler(.selection(targetSelection), attachedViewID, nil)
                }
            })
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
            let route: (path: String?, draft: NewNoteDraft?, isRoot: Bool, autoFocus: Bool, onDraftCommitted: ((String) -> Void)?) = {
                switch pane.selection {
                case .home:
                    return (WorkspacePath.rootReadme, nil, true, pane.pendingAutoFocusPath == WorkspacePath.rootReadme, nil)
                case .note(let path):
                    return (path, nil, false, pane.pendingAutoFocusPath == path, nil)
                case .newDraft(let draft):
                    return (
                        nil,
                        draft,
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
                draft: route.draft,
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
                        case .newDraft(let draft):
                            return .newDraft(draft)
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
                    case .newDraft(let draft):
                        controller.navigatePane(id: pane.id, to: .newDraft(draft))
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
                        controller.navigatePane(id: pane.id, to: .note(path: SavedView.defaultContactsPath))
                    }
                },
                onOpenTagSearch: { tag in
                    controller.focusPane(id: pane.id)
                    onShowSearch(tag, false)
                },
                onDraftCommitted: route.onDraftCommitted,
                isActivePane: isActive,
                sharesWindowInspectorState: showsSidebar && !controller.hasMultiplePanesInActiveTab,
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
                },
                externalAttachedViewID: pane.attachedViewID,
                onSelectAttachedView: { nextID, recordHistory in
                    controller.setAttachedView(nextID, inPane: pane.id, recordHistory: recordHistory)
                },
                onOpenInSplit: { targetPath, autoFocus in
                    let target: WorkspaceSidebarSelection = targetPath.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame
                        ? .home
                        : .note(path: targetPath)
                    WorkspaceNavigator.execute(
                        target: .selection(target, autoFocus: autoFocus),
                        disposition: .split(.right),
                        sourcePaneID: pane.id,
                        controller: controller,
                        availableSize: macSplitContainerSize,
                        openExternalURL: { openURL($0) },
                        openInNewWindow: onOpenInNewWindow.map { handler in { handler($0, nil, nil) } }
                    )
                }
            )
            .environment(\.workspaceRunQuickAction, onRunQuickAction.map { handler in
                { resolved in handler(resolved, pane.id) }
            })
            .environment(\.workspaceConsumeAutoFocus, { path in
                if pendingAutoFocusPath?.caseInsensitiveCompare(path) == .orderedSame {
                    pendingAutoFocusPath = nil
                }
                if pane.pendingAutoFocusPath?.caseInsensitiveCompare(path) == .orderedSame {
                    controller.updatePane(id: pane.id) { $0.pendingAutoFocusPath = nil }
                }
            })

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
                    controller.navigatePane(id: pane.id, to: .note(path: created.id))
                }
            )

        case .agent:
            EmptyView()

        case .web(let urlString):
            if let validURL = WorkspacePath.browserPaneURL(from: urlString) {
                macWebPaneContent(
                    pane: pane,
                    url: validURL,
                    isActive: isActive,
                    controller: controller
                )
            } else {
                EmptyView()
            }

        case .whatsNew(let markdown):
            MacWhatsNewTabView(markdown: markdown, store: store)

        case .pendingUpdates:
            MacPendingUpdatesPaneView(store: store)
        }
    }

    private func macLeadingToolbarView(
        for pane: WorkspacePaneState,
        controller: WorkspaceLayoutController,
        maxWidth: CGFloat
    ) -> EquatableToolbarContent? {
        if let webURL = pane.selection.webURLString.flatMap({ WorkspacePath.browserPaneURL(from: $0) }) {
            let identity = "web|\(pane.id.uuidString)|\(webURL.absoluteString)|\(pane.webTitle ?? "")|w=\(Int(maxWidth))"
            return EquatableToolbarContent(
                identity: identity,
                view: AnyView(
                    macWebLocationBar(
                        for: pane,
                        url: webURL,
                        controller: controller,
                        maxWidth: maxWidth
                    )
                )
            )
        }
        if let crumbs = macBreadcrumbView(for: rootBreadcrumbDestination) {
            return crumbs
        }
        guard !showsSidebar else { return nil }
        let title = pane.displayTitle(using: store)
        let identity = "detached-title|\(title)|w=\(Int(maxWidth))"
        return EquatableToolbarContent(
            identity: identity,
            view: AnyView(macBreadcrumbTitle([MacBreadcrumb(title: title, open: nil)], maxWidth: maxWidth))
        )
    }

    private func macWebLocationBar(
        for pane: WorkspacePaneState,
        url: URL,
        controller: WorkspaceLayoutController,
        maxWidth: CGFloat
    ) -> some View {
        let protectedIDs = Set(controller.activeTab.root.allLeaves.map(\.id))
        let session = (webViewPool ?? WorkspaceWebViewPool()).session(
            for: pane.id,
            initialURL: url,
            initialTitle: pane.webTitle,
            protectedPaneIDs: protectedIDs
        )
        let width = min(max(240, maxWidth - 120), 540)
        return WorkspaceWebLocationBar(
            session: session,
            width: width,
            onFocusPane: {
                controller.focusPane(id: pane.id)
            },
            onSubmitURL: { nextURL in
                controller.focusPane(id: pane.id)
                session.navigateToUserInput(nextURL)
            }
        )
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
                handleMacOpenWebLink(url: targetURL, disposition: mode, sourcePaneID: pane.id)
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
private struct MacWorkspaceDetailObserver<Content: View>: View {
    @ObservedObject var controller: WorkspaceLayoutController
    let content: (WorkspaceLayoutController) -> Content

    var body: some View {
        content(controller)
    }
}

struct EquatableToolbarContent: Equatable {
    let identity: String
    let view: AnyView

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.identity == rhs.identity
    }
}

extension EnvironmentValues {
    @Entry var workspaceBreadcrumbTitle: EquatableToolbarContent? = nil
    @Entry var workspaceWindowSceneID: String? = nil
}
#endif

extension EnvironmentValues {
    /// Whether this view belongs to the currently active workspace pane.
    /// Defaults to `true` for single-pane layouts and modal sheets; inactive
    /// split panes set this to `false` so only the active pane populates the
    /// shared window toolbar.
    @Entry var isActiveWorkspacePane: Bool = true
}

private struct DetailHistoryToolbarModifier: ViewModifier {
    let showsCollapsedSidebarToggle: Bool
    let onToggleSidebar: () -> Void
    let canGoBack: Bool
    let canGoForward: Bool
    let onGoBack: () -> Void
    let onGoForward: () -> Void
    let onOpenPendingChanges: () -> Void

    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceBreadcrumbTitle) private var breadcrumbTitle
    #endif

    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        content
            .toolbar {
                if showsCollapsedSidebarToggle {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: onToggleSidebar) {
                            Image(systemName: "sidebar.left")
                                .font(.system(size: 16, weight: .regular))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Toggle Sidebar (⌥⌘S)")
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
                    ToolbarItem(placement: .topBarLeading) { breadcrumbTitle.view }
                        .sharedBackgroundVisibility(.hidden)
                }
            }
            .modifier(MacRestartToolbarModifier(onOpenPendingChanges: onOpenPendingChanges))
        #else
        content
        #endif
    }
}

struct WorkspacePropertiesInspectorSyncKey: Equatable {
    let isActivePane: Bool
    let canShow: Bool
    let path: String
    let source: String
    let icon: String?
    let isLocked: Bool
    let isContact: Bool
    let noteType: String?
}

@MainActor
@Observable
final class WorkspacePropertiesInspectorController {
    struct Target {
        let token: UUID
        let path: String
        let source: String
        let isContact: Bool
        let isReadOnly: Bool
        let allowsArchiving: Bool
        let pageIcon: String?
        let pageIconImage: UIImage?
        let noteType: String?
        let onSaveIcon: (String?) throws -> Void
        let onChange: (NotePropertiesView.Change) throws -> Void
    }

    var isPresented: Bool = false
    var activeTarget: Target?

    @ObservationIgnored private var onPersist: ((Bool) -> Void)?
    @ObservationIgnored private var hasConfiguredPersistence = false

    var canPresent: Bool {
        activeTarget != nil
    }

    func configurePersistence(initialValue: Bool, onPersist: ((Bool) -> Void)?) {
        self.onPersist = onPersist
        if !hasConfiguredPersistence {
            hasConfiguredPersistence = true
            isPresented = initialValue
        }
    }

    func setPresented(_ presented: Bool) {
        if isPresented != presented {
            isPresented = presented
        }
        onPersist?(presented)
    }

    func update(target: Target) {
        activeTarget = target
    }

    func clear(token: UUID) {
        if activeTarget?.token == token {
            activeTarget = nil
        }
    }
}
