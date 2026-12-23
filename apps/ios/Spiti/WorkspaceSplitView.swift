import SpitiPluginKit
import SwiftUI

enum WorkspaceSidebarSelection: Hashable {
    case empty
    case search
    case note(path: String)
    case newDraft(NewNoteDraft)
    case web(url: String)
    case pluginPane(PluginPaneDescriptor)
    case whatsNew(markdown: String)
    case pendingUpdates

    var activeNotePath: String? {
        switch self {
        case .note(let path):
            return path
        case .empty, .search, .newDraft, .web, .pluginPane, .whatsNew, .pendingUpdates:
            return nil
        }
    }

    var isWeb: Bool {
        if case .web = self { return true }
        return false
    }

    var isPluginPane: Bool {
        if case .pluginPane = self { return true }
        return false
    }

    var pluginPaneDescriptor: PluginPaneDescriptor? {
        if case .pluginPane(let descriptor) = self { return descriptor }
        return nil
    }

    var isTransientWhatsNew: Bool {
        if case .whatsNew = self { return true }
        return false
    }

    var isTransientUpdatePane: Bool {
        switch self {
        case .whatsNew, .pendingUpdates:
            return true
        case .empty, .search, .note, .newDraft, .web, .pluginPane:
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
    var onOpenLauncher: (() -> Void)? = nil
    let onOpenEntry: (String) -> Void
    let onCreateNote: (String) -> Void
    var onCreateContact: ((String) -> Void)? = nil
    var onCreateView: ((String) -> Void)? = nil
    var onRunQuickAction: ((ResolvedPathQuickAction, UUID?) -> Void)? = nil
    let onSelectHistoryTarget: (WorkspaceSidebarSelection) -> Void
    let canGoBack: Bool
    let canGoForward: Bool
    let onGoBack: () -> Void
    let onGoForward: () -> Void
    var layoutController: WorkspaceLayoutController? = nil
    var onPaneFramesChange: (([UUID: CGRect]) -> Void)? = nil
    var onSplitContainerSizeChange: ((CGSize) -> Void)? = nil
    var showsSidebar: Bool = true
    var windowSceneID: String? = nil
    var iosWebPaneID: UUID = UUID()
    var onOpenInNewWindow: ((WorkspaceSidebarSelection, Bool, String?) -> Void)? = nil
    var activeLayoutID: WorkspaceLayoutID = .default
    var onSelectLayout: ((WorkspaceLayoutID) -> Void)? = nil
    var onCreateLayout: (() -> Void)? = nil
    var onEditLayout: ((WorkspaceLayoutDefinition) -> Void)? = nil
    var onAddRootToLayout: ((String, WorkspaceLayoutID) -> Void)? = nil
    var onOpenFolderInNewLayout: ((String) -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.openURL) private var openURL
    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceWebViewPool) private var webViewPool
    #endif
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @AppStorage("spiti.notePropertiesInspectorOpen") private var persistedInspectorOpen = false
    @State private var propertiesInspector = WorkspacePropertiesInspectorController()
    @State private var hoverPreviewController = NavigationHoverPreviewController()
    @State private var expandedNodeIDs: Set<String> = []
    @State private var hoistState = WorkspaceSidebarHoistState()
    @State private var pendingSidebarNavigationTarget: WorkspaceSidebarSelection?
    @State private var pendingDeletePaths: [String] = []
    @State private var appearanceTarget: SettingsPathTarget?
    @State private var deleteErrorMessage: String?
    @State private var switchGroupErrorMessage: String?
    @State private var isSwitchingGroup = false
    @State private var toolbarActions = WorkspaceSplitToolbarActionsBox()
    #if targetEnvironment(macCatalyst)
    @State private var macTopBarHeight: CGFloat = 0
    @State private var macBottomAccessoryHeight: CGFloat = 0
    @State private var macSplitContainerSize: CGSize = .zero
    @StateObject private var hookErrorMonitor = MacHookErrorMonitor()
    #endif

    private var resolvedActiveLayoutID: WorkspaceLayoutID {
        layoutController?.activeLayoutID ?? activeLayoutID
    }

    private var activeLayoutDefinition: WorkspaceLayoutDefinition {
        store.layout(id: resolvedActiveLayoutID)
    }

    private var activeLayoutScope: WorkspaceLayoutScope {
        activeLayoutDefinition.scope
    }

    private var sidebarExpandedBinding: Binding<Set<String>> {
        if let layoutController {
            return Binding(
                get: { layoutController.expandedNodeIDs },
                set: { layoutController.setExpandedNodeIDs($0) }
            )
        }
        return $expandedNodeIDs
    }

    private var pinnedPathsLower: Set<String> {
        Set(store.pinnedEntries(for: resolvedActiveLayoutID).map { $0.path.lowercased() })
    }

    var body: some View {
        let _ = store.revisionTick
        let tree = store.sidebarTree
        let _ = {
            toolbarActions.onShowSettings = onShowSettings
            toolbarActions.onGoBack = onGoBack
            toolbarActions.onGoForward = onGoForward
            toolbarActions.onToggleSidebar = {
                withAnimation(.easeInOut(duration: 0.2)) {
                    columnVisibility = (columnVisibility == .detailOnly) ? .all : .detailOnly
                }
            }
        }()

        Group {
            if showsSidebar {
                NavigationSplitView(columnVisibility: $columnVisibility) {
                    sidebar(tree: tree)
                        .navigationSplitViewColumnWidth(
                            min: typeSize.isAccessibilitySize ? 280 : 220,
                            ideal: typeSize.isAccessibilitySize ? 320 : 260,
                            max: 400
                        )
                } detail: {
                    splitDetailContent
                        #if targetEnvironment(macCatalyst)
                        .navigationHoverPreviewHost(controller: hoverPreviewController, containerSize: macSplitContainerSize)
                        #endif
                        .inspector(isPresented: inspectorPresentedBinding()) {
                            propertiesInspectorContent
                        }
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                splitDetailContent
                    #if targetEnvironment(macCatalyst)
                    .navigationHoverPreviewHost(controller: hoverPreviewController, containerSize: macSplitContainerSize)
                    #endif
            }
        }
        .environment(propertiesInspector)
        .environment(\.navigationHoverPreview, hoverPreviewController)
        .onChange(of: selection) { _, newValue in
            #if targetEnvironment(macCatalyst)
            hoverPreviewController.clear()
            #endif
            detailNavPath = []
            if showsSidebar {
                let handledBySidebar = pendingSidebarNavigationTarget == newValue
                pendingSidebarNavigationTarget = nil
                if !handledBySidebar && activeLayoutScope.isFullVault {
                    hoistState.applyNavigation(
                        selection: newValue,
                        origin: .detailNavigation,
                        tree: tree
                    )
                }
                expandAncestorsIfNeeded(for: newValue, in: tree)
            }
        }
        .onChange(of: store.revisionTick) { _, _ in
            if showsSidebar {
                hoistState.reconcile(
                    tree: tree,
                    currentSelectionNotePath: selection?.activeNotePath
                )
                expandAncestorsIfNeeded(for: selection, in: tree)
            }
        }
        .onAppear {
            propertiesInspector.configurePersistence(
                initialValue: showsSidebar ? persistedInspectorOpen : false,
                onPersist: showsSidebar ? { persistedInspectorOpen = $0 } : nil
            )
            if showsSidebar {
                hoistState.applyNavigation(
                    selection: selection,
                    origin: .sidebar,
                    tree: tree
                )
                expandAncestorsIfNeeded(for: selection, in: tree)
            }
        }
        #if targetEnvironment(macCatalyst)
        .safeAreaInset(edge: .top, spacing: 0) {
            if showsSidebar, !hookErrorMonitor.visibleErrors.isEmpty {
                MacHookFailureBanner(errors: hookErrorMonitor.visibleErrors) {
                    hookErrorMonitor.dismissAll()
                }
            }
        }
        .onAppear {
            if showsSidebar {
                hookErrorMonitor.start()
            }
        }
        .onDisappear {
            if showsSidebar {
                hookErrorMonitor.stop()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            hoverPreviewController.clear()
        }
        .onChange(of: layoutController?.activeTabID) { _, _ in
            hoverPreviewController.clear()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if showsSidebar {
                hookErrorMonitor.refresh()
            }
        }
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
                : "Delete \(pendingDeletePaths.count) items?",
            isPresented: Binding(
                get: { !pendingDeletePaths.isEmpty },
                set: { if !$0 { pendingDeletePaths = [] } }
            ),
            titleVisibility: .visible
        ) {
            let singleIsMount = pendingDeletePaths.count == 1
                && store.pluginHost.mountPoint(at: pendingDeletePaths[0]) != nil
            let allAreNotes = pendingDeletePaths.allSatisfy { store.exists($0) }
            Button(
                pendingDeletePaths.count == 1
                    ? (singleIsMount ? "Delete Path" : "Delete Note")
                    : (allAreNotes ? "Delete \(pendingDeletePaths.count) Notes" : "Delete \(pendingDeletePaths.count) Items"),
                role: .destructive
            ) {
                let pathsToDelete = pendingDeletePaths
                pendingDeletePaths = []
                performSidebarDelete(pathsToDelete)
            }
        } message: {
            if pendingDeletePaths.allSatisfy({ store.pluginHost.mountPoint(at: $0) != nil && !store.exists($0) }) {
                Text("This removes the mounted path from this workspace.")
            } else {
                Text("Linked notes will stay in the workspace.")
            }
        }
        .sheet(isPresented: Binding(
            get: { appearanceTarget != nil },
            set: { if !$0 { appearanceTarget = nil } }
        )) {
            if let target = appearanceTarget {
                PathSettingsSheet(
                    store: store,
                    sync: sync,
                    target: target,
                    contributedSections: PathSettingsSectionItem.noteSections(store: store, sync: sync, target: target)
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
        .alert("Couldn’t switch workspaces", isPresented: Binding(
            get: { switchGroupErrorMessage != nil },
            set: { if !$0 { switchGroupErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(switchGroupErrorMessage ?? "")
        }
        .onChange(of: store.groupID) { _, _ in
            hoistState.reset()
            if showsSidebar {
                hoistState.applyNavigation(
                    selection: selection,
                    origin: .sidebar,
                    tree: store.sidebarTree
                )
            }
        }
        .onChange(of: expandedNodeIDs) { _, updated in
            for id in updated {
                if let virtualPath = WorkspaceSidebarNode.pluginVirtualPath(forNodeID: id) {
                    store.pluginHost.loadVirtualChildrenIfNeeded(for: virtualPath)
                }
            }
        }
    }

    private func inspectorPresentedBinding(isActive: Bool = true) -> Binding<Bool> {
        Binding<Bool>(
            get: { isActive && propertiesInspector.canPresent && propertiesInspector.isPresented },
            set: { newValue in
                guard isActive else { return }
                propertiesInspector.setPresented(newValue)
            }
        )
    }

    @ViewBuilder
    private var propertiesInspectorContent: some View {
        if let target = propertiesInspector.activeTarget {
            let logicalPath = store.pathCatalog.logicalPath(forStorage: target.path)
            InspectorTabHostView(
                store: store,
                logicalPath: logicalPath,
                storagePath: target.path,
                source: target.source,
                isContact: target.isContact,
                allowsArchiving: target.allowsArchiving,
                pageIcon: target.pageIcon,
                pageIconImage: target.pageIconImage,
                isSheetPresentation: false,
                selectedTabID: Binding(
                    get: { propertiesInspector.selectedTabID },
                    set: { propertiesInspector.selectedTabID = $0 }
                ),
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

    @ViewBuilder
    private var splitDetailContent: some View {
        #if targetEnvironment(macCatalyst)
        if let layoutController {
            MacWorkspaceDetailObserver(controller: layoutController) { observedController in
                macDetailContainer(controller: observedController)
            }
        } else {
            detailPane(leadingToolbar: macBreadcrumbView(for: rootBreadcrumbDestination))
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

    @ViewBuilder
    private func sidebar(tree: [WorkspaceSidebarNode]) -> some View {
        let activeLayout = activeLayoutDefinition
        let projection = WorkspaceSidebarTree.project(
            tree: tree,
            rootPaths: activeLayout.rootPaths,
            hoistState: hoistState
        )
        let customLayouts = store.layouts.filter { !$0.id.isDefault }

        #if targetEnvironment(macCatalyst)
        let extraInsets = UIEdgeInsets(top: macTopBarHeight, left: 0, bottom: macBottomAccessoryHeight, right: 0)
        #else
        let extraInsets: UIEdgeInsets = .zero
        #endif

        let outline = WorkspaceSidebarOutlineView(
            groupTitle: resolvedGroupTitle,
            tree: projection.nodes,
            pinnedViewSummariesByPath: store.sidebarPinnedViewSummariesByPath,
            pinnedItems: store.pinnedEntries(for: resolvedActiveLayoutID),
            assetRevisionTick: store.assetRevisionTick,
            quickActionsRevisionTick: store.quickActionsRevisionTick,
            unseenPaths: store.activeUnseenPaths,
            recentlyOpenedAtByPath: store.recentlyOpenedNoteDates(),
            collapseWindowForDirectory: { dir in
                let scope = dir.isEmpty ? "/" : "/\(dir)"
                return store.folderCollapseWindow(forScopePath: scope)
            },
            liveUpdatedAtForPath: { store.modifiedAt(for: $0) },
            folderIconImage: { store.folderIconImage(forDirectory: $0) },
            noteIconImage: { store.noteIconImage(forPath: $0, frontmatterIcon: $1) },
            quickActionsForPath: { path in
                store.resolvedQuickActions(forNotePath: path, surface: .sidebarRow)
            },
            selection: $selection,
            expandedNodeIDs: sidebarExpandedBinding,
            projectionKind: projection.kind,
            emptyRootsLayoutName: projection.isMissingAllConfiguredRoots ? activeLayout.name : nil,
            onAddRootsForEmptyLayout: projection.isMissingAllConfiguredRoots ? { onEditLayout?(activeLayout) } : nil,
            onSwitchToDefaultLayout: projection.isMissingAllConfiguredRoots ? { onSelectLayout?(.default) } : nil,
            customLayoutsForMenu: customLayouts,
            onAddFolderToLayout: onAddRootToLayout,
            onOpenFolderInNewLayout: onOpenFolderInNewLayout,
            hoistRootPath: projection.hoistRootPath,
            onSelectHoistRoot: { targetRootPath in
                guard !projection.isCustomScoped else { return }
                hoistState.applyNavigation(
                    selection: selection,
                    origin: .breadcrumbOverride(targetRootPath),
                    tree: tree
                )
                expandAncestorsIfNeeded(for: selection, in: tree)
            },
            onSelect: { target in
                pendingSidebarNavigationTarget = selection == target ? nil : target
                if !projection.isCustomScoped {
                    hoistState.applyNavigation(
                        selection: target,
                        origin: .sidebar,
                        tree: tree
                    )
                }
                onSelectHistoryTarget(target)
            },
            onOpenPinned: { entry in
                let target: WorkspaceSidebarSelection = .note(path: entry.path)
                pendingSidebarNavigationTarget = selection == target ? nil : target
                if !projection.isCustomScoped {
                    hoistState.applyNavigation(
                        selection: target,
                        origin: .sidebar,
                        tree: tree
                    )
                }
                onOpenEntry(entry.path)
            },
            onSetPinned: { path, isPinned in
                try? store.setPinned(isPinned, path: path, in: resolvedActiveLayoutID)
            },
            onCreateNote: onCreateNote,
            onCreateContact: onCreateContact,
            onCreateView: onCreateView,
            onDeleteNotes: { paths in
                let existing = paths.filter { store.canDeletePath($0) }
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
                appearanceTarget = LayeredSettingsResolver.target(
                    forNotePath: path,
                    title: title,
                    in: store.pathCatalog
                )
            },
            onRunQuickAction: onRunQuickAction.map { handler in
                { resolved in
                    handler(resolved, nil)
                }
            },
            onOpenWithDisposition: {
                #if targetEnvironment(macCatalyst)
                guard let controller = layoutController else { return nil }
                return { target, disposition in
                    handleMacOpenSelection(target, disposition: disposition, sourcePaneID: nil, controller: controller)
                }
                #else
                return nil
                #endif
            }(),
            pathCatalog: store.pathCatalog,
            extraContentInsets: extraInsets
        )

        #if targetEnvironment(macCatalyst)
        outline
            .ignoresSafeArea()
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            .toolbar(removing: .sidebarToggle)
            .modifier(
                MacSidebarToolbarModifier(
                    groupTitle: resolvedGroupTitle,
                    actions: toolbarActions
                )
            )
            .safeAreaBar(edge: .top, spacing: 0) {
                SidebarGroupSwitcherView(
                    groupTitle: resolvedGroupTitle,
                    joinedGroups: joinedGroups,
                    activeGroupLocation: activeGroupLocation,
                    style: .macHeader,
                    accessibilityID: "sidebar-group-switcher",
                    layouts: store.layouts,
                    activeLayoutID: resolvedActiveLayoutID,
                    sidebarTree: tree,
                    folderIconImage: { store.folderIconImage(forDirectory: $0) },
                    noteIconImage: { store.noteIconImage(forPath: $0, frontmatterIcon: $1) },
                    onSelectLayout: onSelectLayout,
                    onSwitchGroup: onSwitchGroup,
                    onOpenSettings: onShowSettings,
                    onOpenGroupInNewWindow: onOpenGroupInNewWindow
                )
                .padding(.trailing, 32)
                .overlay(alignment: .trailing) {
                    WorkspaceDownloadIndicator(download: sync.download)
                }
                .padding(.horizontal, 8)
                .padding(.top, 2)
                .padding(.bottom, 4)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { macTopBarHeight = $0 }
            }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                SidebarAccessoriesHostView(
                    pluginHost: store.pluginHost,
                    onHeightChange: { macBottomAccessoryHeight = $0 }
                )
            }
        #else
        outline
            .safeAreaInset(edge: .bottom, spacing: 0) {
                WorkspaceDownloadIndicator(download: sync.download)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
            }
            .navigationTitle(
                SidebarSwitcherLayoutPresentation.headerTitle(
                    groupTitle: resolvedGroupTitle,
                    layouts: store.layouts,
                    activeLayoutID: resolvedActiveLayoutID,
                    hasSelectHandler: onSelectLayout != nil
                )
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbarTitleMenu {
                if SidebarSwitcherLayoutPresentation.showsLayoutsSection(
                    layouts: store.layouts,
                    hasSelectHandler: onSelectLayout != nil
                ), let onSelectLayout {
                    SidebarLayoutsMenuSection(
                        layouts: store.layouts,
                        activeLayoutID: resolvedActiveLayoutID,
                        sidebarTree: tree,
                        folderIconImage: { store.folderIconImage(forDirectory: $0) },
                        noteIconImage: { store.noteIconImage(forPath: $0, frontmatterIcon: $1) },
                        onSelectLayout: onSelectLayout
                    )
                }
                if !joinedGroups.isEmpty {
                    ForEach(joinedGroups) { entry in
                        Button {
                            if entry.location == activeGroupLocation {
                                if !resolvedActiveLayoutID.isDefault {
                                    onSelectLayout?(.default)
                                }
                            } else {
                                toolbarGroupSelectionBinding.wrappedValue = entry.location
                            }
                        } label: {
                            if entry.location == activeGroupLocation && resolvedActiveLayoutID.isDefault {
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
                Divider()
                Button(action: onShowSettings) {
                    Label("Manage Workspaces…", systemImage: "gearshape")
                }
            }
            .modifier(SidebarSettingsToolbarModifier(actions: toolbarActions))
        #endif
    }

    #if targetEnvironment(macCatalyst)
    struct MacBreadcrumb {
        let title: String
        let icon: String?
        let iconImage: UIImage?
        let systemImage: String?
        let hidesTitle: Bool
        let hoverTarget: NavigationHoverTarget?
        let open: ((OpenDisposition) -> Void)?

        init(
            title: String,
            icon: String? = nil,
            iconImage: UIImage? = nil,
            systemImage: String? = nil,
            hidesTitle: Bool = false,
            hoverTarget: NavigationHoverTarget? = nil,
            open: ((OpenDisposition) -> Void)? = nil
        ) {
            self.title = title
            self.icon = icon
            self.iconImage = iconImage
            self.systemImage = systemImage
            self.hidesTitle = hidesTitle
            self.hoverTarget = hoverTarget
            self.open = open
        }
    }

    /// Elides ancestors strictly above `hoistRootPath` when the document belongs to that hoisted
    /// subtree (matched by exact case-insensitive path identity, never raw string prefix).
    static func hoistAdjustedParents(
        parents: [WorkspaceHierarchyItem],
        currentPath: String?,
        hoistRootPath: String?
    ) -> (isHoistedMatch: Bool, parents: [WorkspaceHierarchyItem]) {
        guard let hoistRootPath, !hoistRootPath.isEmpty else {
            return (false, parents)
        }
        if let currentPath, currentPath.caseInsensitiveCompare(hoistRootPath) == .orderedSame {
            return (true, [])
        }
        if let matchIndex = parents.firstIndex(where: { parent in
            if case .note(let parentPath) = parent.target {
                return parentPath.caseInsensitiveCompare(hoistRootPath) == .orderedSame
            }
            return false
        }) {
            return (true, Array(parents[matchIndex...]))
        }
        return (false, parents)
    }

    private var macMaxBreadcrumbWidth: CGFloat {
        let containerWidth = macSplitContainerSize.width > 0 ? macSplitContainerSize.width : (showsSidebar ? 900 : 760)
        return max(showsSidebar ? 240 : 160, containerWidth - (showsSidebar ? 260 : 280))
    }

    private var rootBreadcrumbDestination: WorkspaceDestination? {
        macBreadcrumbDestination(for: selection ?? (store.defaultSelection))
    }

    private func buildMacBreadcrumbs(
        for destination: WorkspaceDestination,
        onOpenHome: @escaping (OpenDisposition) -> Void,
        onOpenParent: @escaping (WorkspaceHierarchyTarget, OpenDisposition) -> Void,
        onOpenPath: @escaping (String, OpenDisposition) -> Void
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
        case .search, .web:
            return nil
        }

        let _ = store.linkMetadataTick
        let _ = store.directoryTopologyRevision
        let _ = store.assetRevisionTick
        var crumbs: [MacBreadcrumb] = []

        let entry = path.flatMap { store.linkMetadataEntry(forPath: $0) }
        let hierarchy = WorkspaceSidebarTree.navigationHierarchy(
            forPath: path,
            draftDirectory: draftDirectory,
            isContact: entry?.isContact ?? false,
            contacts: store.linkMetadataContacts,
            pathCatalog: store.pathCatalog,
            entriesForFallback: store.linkMetadata.entries,
            sidebarTree: store.sidebarTree
        )
        let activeHoistRootPath = showsSidebar
            ? hoistState.activeContext(in: store.sidebarTree, groupTitle: resolvedGroupTitle)?.rootNode.notePath
            : nil
        let adjusted = Self.hoistAdjustedParents(
            parents: hierarchy.parents,
            currentPath: path,
            hoistRootPath: activeHoistRootPath
        )
        if adjusted.isHoistedMatch {
            crumbs.append(MacBreadcrumb(
                title: resolvedGroupTitle,
                icon: nil,
                iconImage: nil,
                systemImage: "house",
                hidesTitle: true,
                hoverTarget: .sidebarSelection(
                    id: "breadcrumb-home",
                    selection: store.defaultSelection,
                    catalog: store.pathCatalog,
                    surface: .breadcrumb,
                    visibility: .modifiersOnly
                ),
                open: onOpenHome
            ))
        }
        crumbs += adjusted.parents.map { parent in
            let parentImage: UIImage? = {
                if case .note(let parentPath) = parent.target {
                    return store.noteIconImage(forPath: parentPath, frontmatterIcon: parent.icon)
                }
                return nil
            }()
            let parentHoverTarget: NavigationHoverTarget? = {
                switch parent.target {
                case .note(let parentPath):
                    return .note(
                        id: "breadcrumb-parent-\(parentPath)",
                        storagePath: parentPath,
                        catalog: store.pathCatalog,
                        surface: .breadcrumb,
                        visibility: .modifiersOnly
                    )
                case .contactsRoot:
                    return contactsViewPath.map {
                        .note(
                            id: "breadcrumb-contacts-\($0)",
                            storagePath: $0,
                            catalog: store.pathCatalog,
                            surface: .breadcrumb,
                            visibility: .modifiersOnly
                        )
                    }
                }
            }()
            return MacBreadcrumb(
                title: parent.title,
                icon: parent.icon,
                iconImage: parentImage,
                hoverTarget: parentHoverTarget
            ) { disposition in
                onOpenParent(parent.target, disposition)
            }
        }
        if let draftTitle {
            crumbs.append(MacBreadcrumb(title: draftTitle, open: nil))
        } else if let path {
            let currentSibling = hierarchy.siblings.first(where: \.isCurrent)
            let rawTitle = currentSibling?.title
                ?? entry?.title
                ?? WorkspacePath.displayName(for: path)
            let title = WorkspaceArchiveDisplay.titled(rawTitle, isArchived: entry?.isArchived ?? false)
            let icon = currentSibling?.icon ?? entry?.icon
            let iconImage = store.noteIconImage(forPath: path, frontmatterIcon: icon)
            crumbs.append(MacBreadcrumb(
                title: title,
                icon: icon,
                iconImage: iconImage,
                hoverTarget: .note(
                    id: "breadcrumb-current-\(path)",
                    storagePath: path,
                    catalog: store.pathCatalog,
                    surface: .breadcrumb,
                    visibility: .modifiersOnly
                )
            ) { disposition in
                onOpenPath(path, disposition)
            })
        }
        return crumbs.isEmpty ? nil : crumbs
    }

    private func macBreadcrumbTargetIdentity(for destination: WorkspaceDestination) -> String {
        let hoistSuffix = showsSidebar ? (hoistState.hoistRootPath ?? "") : ""
        switch destination {
        case .file(let p, _, _): return "\(p)|\(hoistSuffix)"
        case .newDraft(let d): return "\(d.directory)|\(hoistSuffix)"
        case .search, .web: return ""
        }
    }

    private func macBreadcrumbView(for destination: WorkspaceDestination?) -> EquatableToolbarContent? {
        guard let destination,
              let crumbs = buildMacBreadcrumbs(
                  for: destination,
                  onOpenHome: { disposition in
                      if disposition != .currentPane, let layoutController {
                          handleMacOpenSelection(store.defaultSelection, disposition: disposition, sourcePaneID: nil, controller: layoutController)
                          return
                      }
                      detailNavPath = []
                      selection = store.defaultSelection
                  },
                  onOpenParent: { target, disposition in
                      if disposition != .currentPane, let layoutController {
                          switch target {
                          case .note(let parentPath):
                              handleMacResolvedNoteOpen(
                                  WorkspaceResolvedNoteTarget(path: parentPath),
                                  disposition: disposition,
                                  sourcePaneID: nil,
                                  controller: layoutController
                              )
                              return
                          case .contactsRoot:
                              if let contactsViewPath {
                                  handleMacResolvedNoteOpen(
                                      WorkspaceResolvedNoteTarget(path: contactsViewPath),
                                      disposition: disposition,
                                      sourcePaneID: nil,
                                      controller: layoutController
                                  )
                                  return
                              }
                          }
                      }
                      detailNavPath = []
                      handleJumpToHierarchy(target)
                  },
                  onOpenPath: { path, disposition in
                      if disposition != .currentPane, let layoutController {
                          handleMacResolvedNoteOpen(
                              WorkspaceResolvedNoteTarget(path: path),
                              disposition: disposition,
                              sourcePaneID: nil,
                              controller: layoutController
                          )
                          return
                      }
                      onOpenEntry(path)
                  }
              )
        else {
            return nil
        }
        return macBreadcrumbToolbarContent(
            crumbs,
            paneID: nil,
            targetIdentity: macBreadcrumbTargetIdentity(for: destination),
            maxWidth: macMaxBreadcrumbWidth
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
            let textWidth: CGFloat = crumb.hidesTitle
                ? 0
                : ceil((crumb.title as NSString).size(withAttributes: [.font: font]).width)
            let iconWidth: CGFloat
            if crumb.iconImage != nil {
                iconWidth = 14 + (crumb.hidesTitle ? 0 : 5)
            } else if let icon = crumb.icon, !icon.isEmpty, WorkspacePath.attachmentKind(for: icon) != .image {
                let measuredIcon = ceil((icon as NSString).size(withAttributes: [.font: emojiFont]).width)
                iconWidth = max(18, measuredIcon) + (crumb.hidesTitle ? 0 : 5)
            } else if let systemImage = crumb.systemImage, !systemImage.isEmpty {
                iconWidth = 16 + (crumb.hidesTitle ? 0 : 5)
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
            } else if let icon = crumb.icon, !icon.isEmpty, WorkspacePath.attachmentKind(for: icon) != .image {
                Text(icon)
                    .font(.system(size: 13))
                    .fixedSize()
            } else if let systemImage = crumb.systemImage, !systemImage.isEmpty {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(isCurrent ? Color.primary : Color.secondary)
                    .fixedSize()
            }
            if !crumb.hidesTitle {
                Text(crumb.title)
                    .font(.system(size: 13, weight: isCurrent ? .semibold : .regular))
                    .foregroundStyle(isCurrent ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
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
                    Group {
                        if let hoverTarget = crumb.hoverTarget {
                            NavigationTargetButton(target: hoverTarget, action: open) {
                                breadcrumbLabel(crumb, isCurrent: false)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Button {
                                open(.currentPane)
                            } label: {
                                breadcrumbLabel(crumb, isCurrent: false)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .help(crumb.title)
                    .accessibilityLabel(crumb.title)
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

    #if targetEnvironment(macCatalyst)
    @ViewBuilder
    private func detailPane(leadingToolbar: EquatableToolbarContent? = nil) -> some View {
        detailPaneNavigationStack {
            detailRootContent
                .modifier(
                    MacDetailLeadingToolbarModifier(
                        showsSidebarToggle: showsSidebar && columnVisibility == .detailOnly,
                        canGoBack: canGoBack,
                        canGoForward: canGoForward,
                        showsLeadingSpacer: canGoBack || canGoForward,
                        leadingToolbar: leadingToolbar,
                        actions: toolbarActions
                    )
                )
        }
    }
    #else
    @ViewBuilder
    private var detailPane: some View {
        detailPaneNavigationStack {
            detailRootContent
        }
    }
    #endif

    @State private var detailPaneNavBox = PluginNavigationBox()
    #if targetEnvironment(macCatalyst)
    @State private var macPaneNavBoxes = PluginNavigationPaneBoxRegistry()
    #endif

    private func configuredDetailPaneNavigationBox() -> PluginNavigationBox {
        #if targetEnvironment(macCatalyst)
        if let controller = layoutController {
            return configuredMacPaneNavigationBox(for: controller.activePaneID, controller: controller)
        }
        #endif
        detailPaneNavBox.onOpenPath = { logicalPath, _ in
            switch store.resolveTarget(forLogicalPath: logicalPath) {
            case .root:
                if let startPath = store.resolvedStartPageStoragePath {
                    detailNavPath.append(.file(path: startPath, autoFocus: false))
                }
            case .virtualPlugin(let path):
                detailNavPath.append(.file(path: path, autoFocus: false))
            case .note(let storagePath, _):
                detailNavPath.append(.file(path: storagePath, autoFocus: false))
            case .folder, .missing, .storageCollision, .invalidPath:
                break
            }
        }
        detailPaneNavBox.onOpenURL = { url in
            WorkspaceNavigator.openExternalURL(
                url,
                surface: .note,
                pluginHost: store.pluginHost,
                pluginNavigation: detailPaneNavBox,
                openURL: openURL
            )
        }
        detailPaneNavBox.onOpenPluginTarget = { target, _, _ in
            onSelectHistoryTarget(.pluginPane(target.descriptor))
        }
        return detailPaneNavBox
    }

    #if targetEnvironment(macCatalyst)
    private func configuredMacPaneNavigationBox(
        for paneID: UUID,
        controller: WorkspaceLayoutController
    ) -> PluginNavigationBox {
        let activePaneIDs = Set(controller.tabs.flatMap { $0.root.allLeaves.map(\.id) })
        macPaneNavBoxes.prune(keeping: activePaneIDs.union([paneID]))
        let box = macPaneNavBoxes.box(for: paneID)
        box.onOpenPath = { logicalPath, disposition in
            let target: WorkspaceSidebarSelection
            switch store.resolveTarget(forLogicalPath: logicalPath) {
            case .root:
                target = store.defaultSelection
            case .virtualPlugin(let path):
                target = .note(path: path)
            case .note(let storagePath, _):
                target = .note(path: storagePath)
            case .folder, .missing, .storageCollision, .invalidPath:
                return
            }
            let modifiers = disposition == nil ? MacKeyModifiers.consumeCurrent() : []
            let resolvedDisposition = WorkspaceNavigationPolicy.resolve(
                selection: target,
                surface: .note,
                modifiers: modifiers,
                modifierMap: KeymapStore.shared.navigationModifiers,
                explicitDisposition: disposition?.openDisposition
            )
            WorkspaceNavigator.execute(
                selection: target,
                disposition: resolvedDisposition,
                sourcePaneID: paneID,
                controller: controller,
                availableSize: macSplitContainerSize.width > 0 ? macSplitContainerSize : nil,
                openExternalURL: { openURL($0) },
                openInNewWindow: onOpenInNewWindow.map { handler in
                    { sel, autoFocus in handler(sel, autoFocus, nil) }
                }
            )
            selection = controller.activeSelection
        }
        box.onOpenURL = { url in
            WorkspaceNavigator.openExternalURL(
                url,
                surface: .note,
                pluginHost: store.pluginHost,
                pluginNavigation: box,
                openURL: openURL,
                openWebLink: { webURL, disposition in
                    handleMacOpenWebLink(url: webURL, disposition: disposition, sourcePaneID: paneID)
                }
            )
        }
        box.onOpenPluginTarget = { target, disposition, revealIfOpen in
            WorkspaceNavigator.openPluginTarget(
                target,
                disposition: disposition,
                revealIfOpen: revealIfOpen,
                surface: .note,
                sourcePaneID: paneID,
                controller: controller,
                availableSize: macSplitContainerSize.width > 0 ? macSplitContainerSize : nil,
                openExternalURL: { openURL($0) },
                openInNewWindow: onOpenInNewWindow.map { handler in
                    { sel, autoFocus in handler(sel, autoFocus, nil) }
                }
            )
            selection = controller.activeSelection
        }
        return box
    }
    #endif

    @ViewBuilder
    private func detailPaneNavigationStack<Root: View>(
        @ViewBuilder root: () -> Root
    ) -> some View {
        let paneNavBox = configuredDetailPaneNavigationBox()
        NavigationStack(path: $detailNavPath) {
            if showsSidebar {
                root()
                    .navigationDestination(for: WorkspaceDestination.self) { destination in
                        detailDestinationRouter(for: destination)
                    }
            } else {
                root()
                    .inspector(isPresented: inspectorPresentedBinding(isActive: detailNavPath.isEmpty)) {
                        propertiesInspectorContent
                    }
                    .navigationDestination(for: WorkspaceDestination.self) { destination in
                        detailDestinationRouter(for: destination)
                            .inspector(isPresented: inspectorPresentedBinding(isActive: detailNavPath.last == destination)) {
                                propertiesInspectorContent
                            }
                    }
            }
        }
        .environment(\.pluginNavigation, paneNavBox)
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

    @ViewBuilder
    private var detailRootContent: some View {
        let effectiveSelection = selection ?? (store.defaultSelection)
        switch effectiveSelection {
        case .note(let path) where store.pluginHost.isKnownVirtualOrUnavailablePath(path):
            WorkspacePluginContentView(
                logicalPath: path,
                store: store,
                sync: sync,
                pluginHost: store.pluginHost,
                onOpenPluginSettings: onShowSettings
            )
        case .note, .newDraft:
            let documentRoute: (path: String?, draft: NewNoteDraft?, autoFocus: Bool, onDraftCommitted: ((String) -> Void)?) = {
                switch effectiveSelection {
                case .note(let path):
                    return (
                        path,
                        nil,
                        pendingAutoFocusPath == path,
                        nil
                    )
                case .newDraft(let draft):
                    return (
                        nil,
                        draft,
                        true,
                        { createdPath in
                            pendingAutoFocusPath = createdPath
                            onSelectHistoryTarget(.note(path: createdPath))
                        }
                    )
                default:
                    let fallbackPath = store.resolvedStartPageStoragePath ?? ""
                    return (fallbackPath, nil, false, nil)
                }
            }()
            WorkspaceDocumentScreen(
                path: documentRoute.path,
                draft: documentRoute.draft,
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
                onOpenInSplit: layoutController.map { controller in
                    { targetPath, autoFocus in
                        let target: WorkspaceSidebarSelection = .note(path: targetPath)
                        #if targetEnvironment(macCatalyst)
                        WorkspaceNavigator.execute(
                            selection: target,
                            autoFocus: autoFocus,
                            disposition: .split(.right),
                            sourcePaneID: controller.activePaneID,
                            controller: controller,
                            availableSize: macSplitContainerSize,
                            openExternalURL: { openURL($0) },
                            openInNewWindow: onOpenInNewWindow.map { handler in { sel, focus in handler(sel, focus, nil) } }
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
                layoutScope: activeLayoutScope,
                layoutName: activeLayoutDefinition.name,
                onSelectPath: handleEntryOpen,
                onViewCreated: { created in
                    onSelectHistoryTarget(.note(path: created.id))
                }
            )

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
            if let validURL = WorkspacePath.browserPaneURL(from: urlString) {
                WorkspaceStandaloneWebBrowserView(
                    paneID: iosWebPaneID,
                    url: validURL,
                    canGoBackHistory: canGoBack,
                    canGoForwardHistory: canGoForward,
                    onGoBackHistory: onGoBack,
                    onGoForwardHistory: onGoForward,
                    onOpenNewWebURL: { targetURL in
                        onSelectHistoryTarget(.web(url: targetURL.absoluteString))
                    },
                    onOpenTreeSheet: nil,
                    onNewBrowserTab: {
                        onSelectHistoryTarget(.web(url: WorkspacePath.blankBrowserURLString))
                    }
                )
                .id("ipad-web-\(iosWebPaneID.uuidString)")
            } else {
                EmptyView()
            }
            #endif

        case .pluginPane(let descriptor):
            #if targetEnvironment(macCatalyst)
            if let controller = layoutController {
                pluginPaneContent(
                    paneID: controller.activePaneID,
                    descriptor: descriptor,
                    isActive: true
                )
            } else {
                UnavailablePluginView(
                    pluginID: descriptor.pluginID,
                    logicalPath: descriptor.title
                )
            }
            #else
            UnavailablePluginView(
                pluginID: descriptor.pluginID,
                logicalPath: descriptor.title
            )
            #endif

        case .empty:
            ContentUnavailableView(
                "No Notes Yet",
                systemImage: "doc.text",
                description: Text("Create a note to get started.")
            )
            .accessibilityIdentifier("empty-workspace-view")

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
            onOpenTagSearch: { tag in onShowSearch(tag, false) },
            onOpenPluginSettings: onShowSettings
        )
        #if targetEnvironment(macCatalyst)
        .modifier(
            MacDetailLeadingToolbarModifier(
                canGoBack: false,
                canGoForward: false,
                showsLeadingSpacer: true,
                leadingToolbar: macBreadcrumbView(for: destination),
                actions: nil
            )
        )
        #endif
    }

    private var contactsViewPath: String? {
        store.allViews.first(where: { $0.viewAs == .contacts })?.id
    }

    private func handleJumpToHierarchy(_ target: WorkspaceHierarchyTarget) {
        switch target {
        case .note(let path):
            onOpenEntry(path)
        case .contactsRoot:
            if let contactsViewPath {
                onSelectHistoryTarget(.note(path: contactsViewPath))
            }
        }
    }

    private func handleDocumentNavigate(_ destination: WorkspaceDestination) {
        switch destination {
        case .file(_, _, .some):
            detailNavPath.append(destination)
        case .file(let path, let autoFocus, nil):
            pendingAutoFocusPath = autoFocus ? path : nil
            onSelectHistoryTarget(.note(path: path))
        case .newDraft(let draft):
            onSelectHistoryTarget(.newDraft(draft))
        case .search:
            onShowSearch(nil, true)
        case .web(_, let url):
            onSelectHistoryTarget(.web(url: url))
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
        hoistState.remapMovedPaths(result.pathMapping)
        hoistState.reconcile(
            tree: store.sidebarTree,
            currentSelectionNotePath: selection?.activeNotePath
        )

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
            layoutController?.reconcileDeletedNotes(against: store)
            let deletedLower = Set(paths.map { $0.lowercased() })
            if case .note(let activePath) = selection,
               deletedLower.contains(activePath.lowercased())
                || (!store.exists(activePath) && !store.pluginHost.isKnownVirtualOrUnavailablePath(activePath)) {
                selection = store.defaultSelection
            }
        } catch {
            deleteErrorMessage = error.localizedDescription
        }
    }

    private func handleEntryOpen(_ path: String) {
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
            selection: .web(url: validURL.absoluteString),
            disposition: disposition,
            sourcePaneID: sourcePaneID,
            controller: layoutController,
            availableSize: macSplitContainerSize,
            openExternalURL: { openURL($0) },
            openInNewWindow: onOpenInNewWindow.map { handler in { sel, focus in handler(sel, focus, nil) } }
        )
    }

    private func handleMacLinkOpen(
        target: String,
        disposition: OpenDisposition,
        fromPath: String,
        sourcePaneID: UUID?,
        controller: WorkspaceLayoutController
    ) {
        let navBox = configuredMacPaneNavigationBox(
            for: sourcePaneID ?? controller.activePaneID,
            controller: controller
        )
        WorkspaceNavigator.openWorkspaceLink(
            target,
            from: fromPath,
            store: store,
            surface: .note,
            disposition: disposition,
            pluginNavigation: navBox,
            openURL: openURL,
            onOpenWebURL: { webURL in
                handleMacOpenWebLink(url: webURL, disposition: disposition, sourcePaneID: sourcePaneID)
                return true
            },
            onOpenNote: { resolved, resolvedDisposition in
                handleMacResolvedNoteOpen(
                    WorkspaceResolvedNoteTarget(path: resolved), disposition: resolvedDisposition,
                    sourcePaneID: sourcePaneID, controller: controller
                )
            }
        )
    }

    private func handleMacOpenSelection(
        _ selection: WorkspaceSidebarSelection,
        disposition: OpenDisposition,
        sourcePaneID: UUID?,
        controller: WorkspaceLayoutController
    ) {
        WorkspaceNavigator.execute(
            selection: selection,
            disposition: disposition,
            sourcePaneID: sourcePaneID,
            controller: controller,
            availableSize: macSplitContainerSize,
            openExternalURL: { openURL($0) },
            openInNewWindow: onOpenInNewWindow.map { handler in { sel, focus in handler(sel, focus, nil) } }
        )
    }

    private func handleMacResolvedNoteOpen(
        _ target: WorkspaceResolvedNoteTarget,
        disposition: OpenDisposition,
        sourcePaneID: UUID?,
        controller: WorkspaceLayoutController
    ) {
        handleMacOpenSelection(target.selection, disposition: disposition, sourcePaneID: sourcePaneID, controller: controller)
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

    @ViewBuilder
    private func macDetailContainer(controller: WorkspaceLayoutController) -> some View {
        let activePane = controller.activePane
        let maxBreadcrumbWidth = macMaxBreadcrumbWidth
        let activeLeadingToolbar = macLeadingToolbarView(
            for: activePane,
            controller: controller,
            maxWidth: maxBreadcrumbWidth
        )

        Group {
            if controller.isSingleTabSinglePane {
                detailPane(leadingToolbar: activeLeadingToolbar)
                    .environment(\.workspaceOpenLinkInSplit) { target, disposition in
                        let fromPath = selection?.activeNotePath ?? (store.resolvedStartPageStoragePath ?? "")
                        handleMacLinkOpen(
                            target: target,
                            disposition: disposition,
                            fromPath: fromPath,
                            sourcePaneID: controller.activePaneID,
                            controller: controller
                        )
                    }
                    .environment(\.workspaceOpenResolvedNote) { target, disposition in
                        handleMacResolvedNoteOpen(target, disposition: disposition, sourcePaneID: controller.activePaneID, controller: controller)
                    }
                    .environment(\.workspaceOpenWebLink) { url, disposition in
                        handleMacOpenWebLink(url: url, disposition: disposition, sourcePaneID: controller.activePaneID)
                    }
                    .environment(\.workspaceOpenInNewWindow, onOpenInNewWindow.map { handler in
                        { targetSelection in
                            handler(targetSelection, false, nil)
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
                            MacWorkspaceTabStripBar(
                                controller: controller,
                                store: store,
                                faviconStore: WebFaviconStore.shared,
                                onOpenInNewWindow: onOpenInNewWindow
                            )
                        }
                    }
                    .modifier(
                        MacDetailLeadingToolbarModifier(
                            showsSidebarToggle: showsSidebar && columnVisibility == .detailOnly,
                            canGoBack: canGoBack,
                            canGoForward: canGoForward,
                            showsLeadingSpacer: canGoBack || canGoForward,
                            leadingToolbar: activeLeadingToolbar,
                            actions: toolbarActions
                        )
                    )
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
            let fromPath = pane.selection.activeNotePath ?? (store.resolvedStartPageStoragePath ?? "")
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

        let paneNavBox = configuredMacPaneNavigationBox(for: pane.id, controller: controller)
        macSplitLeafRootContent(pane: pane, isActive: true, controller: controller)
        .environment(\.pluginNavigation, paneNavBox)
        .environment(\.workspaceOpenLinkInSplit, perPaneLinkHandler)
        .environment(\.workspaceOpenResolvedNote) { target, disposition in
            handleMacResolvedNoteOpen(target, disposition: disposition, sourcePaneID: pane.id, controller: controller)
        }
        .environment(\.workspaceOpenWebLink, perPaneWebLinkHandler)
        .environment(\.workspaceOpenInNewWindow, onOpenInNewWindow.map { handler in
            { targetSelection in
                handler(targetSelection, false, nil)
            }
        })
        .navigationDestination(for: WorkspaceDestination.self) { destination in
            WorkspaceDestinationRouter(
                destination: destination,
                store: store,
                sync: sync,
                onNavigate: { next in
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
                        if let contactsViewPath {
                            controller.navigatePane(id: pane.id, to: .note(path: contactsViewPath))
                        }
                    }
                },
                onOpenTagSearch: { tag in
                    onShowSearch(tag, false)
                },
                onOpenPluginSettings: onShowSettings
            )
            .environment(\.pluginNavigation, paneNavBox)
            .modifier(
                MacDetailLeadingToolbarModifier(
                    canGoBack: false,
                    canGoForward: false,
                    showsLeadingSpacer: true,
                    leadingToolbar: macBreadcrumbs(for: destination, inPane: pane.id, controller: controller).map { crumbs in
                        macBreadcrumbToolbarContent(
                            crumbs,
                            paneID: pane.id,
                            targetIdentity: macBreadcrumbTargetIdentity(for: destination),
                            maxWidth: macMaxBreadcrumbWidth
                        )
                    },
                    actions: nil
                )
            )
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
            } else if let descriptor = pane.selection.pluginPaneDescriptor {
                let presentation = store.pluginHost.panePresentation(paneID: pane.id, descriptor: descriptor)
                MacPaneTitleRow(
                    title: descriptor.title,
                    subtitle: presentation.subtitle,
                    icon: presentation.icon
                )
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
            onOpenHome: { disposition in
                if disposition != .currentPane {
                    handleMacOpenSelection(store.defaultSelection, disposition: disposition, sourcePaneID: paneID, controller: controller)
                    return
                }
                controller.navigatePane(id: paneID, to: store.defaultSelection)
            },
            onOpenParent: { target, disposition in
                switch target {
                case .note(let parentPath):
                    if disposition != .currentPane {
                        handleMacResolvedNoteOpen(
                            WorkspaceResolvedNoteTarget(path: parentPath),
                            disposition: disposition,
                            sourcePaneID: paneID,
                            controller: controller
                        )
                        return
                    }
                    controller.navigatePane(id: paneID, to: .note(path: parentPath))
                case .contactsRoot:
                    if let contactsViewPath {
                        if disposition != .currentPane {
                            handleMacResolvedNoteOpen(
                                WorkspaceResolvedNoteTarget(path: contactsViewPath),
                                disposition: disposition,
                                sourcePaneID: paneID,
                                controller: controller
                            )
                            return
                        }
                        controller.navigatePane(id: paneID, to: .note(path: contactsViewPath))
                    }
                }
            },
            onOpenPath: { path, disposition in
                if disposition != .currentPane {
                    handleMacResolvedNoteOpen(
                        WorkspaceResolvedNoteTarget(path: path),
                        disposition: disposition,
                        sourcePaneID: paneID,
                        controller: controller
                    )
                    return
                }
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
        let isMultiPane = controller.hasMultiplePanesInActiveTab
        let paneTitle = pane.displayTitle(using: store)
        let perPaneLinkHandler: (String, OpenDisposition) -> Void = { target, disposition in
            let fromPath = pane.selection.activeNotePath ?? (store.resolvedStartPageStoragePath ?? "")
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
                                if let contactsViewPath {
                                    controller.navigatePane(id: pane.id, to: .note(path: contactsViewPath))
                                }
                            }
                        },
                        onOpenTagSearch: { tag in
                            controller.focusPane(id: pane.id)
                            onShowSearch(tag, false)
                        },
                        onOpenPluginSettings: onShowSettings
                    )
                }
        }
        .environment(\.isActiveWorkspacePane, isActive)
        .environment(\.pluginNavigation, configuredMacPaneNavigationBox(for: pane.id, controller: controller))
        .environment(\.workspaceOpenLinkInSplit, perPaneLinkHandler)
        .environment(\.workspaceOpenResolvedNote) { target, disposition in
            handleMacResolvedNoteOpen(target, disposition: disposition, sourcePaneID: pane.id, controller: controller)
        }
        .environment(\.workspaceOpenWebLink, perPaneWebLinkHandler)
        .environment(\.workspaceOpenInNewWindow, onOpenInNewWindow.map { handler in
            { targetSelection in
                handler(targetSelection, false, nil)
            }
        })
        .id(pane.id)
    }

    @ViewBuilder
    private func macSplitLeafRootContent(
        pane: WorkspacePaneState,
        isActive: Bool,
        controller: WorkspaceLayoutController
    ) -> some View {
        switch pane.selection {
        case .empty:
            Color(.systemBackground)
                .ignoresSafeArea()
                .navigationTitle("")
                .accessibilityIdentifier("workspace-empty-detail")
        case .note(let path) where store.pluginHost.isKnownVirtualOrUnavailablePath(path):
            WorkspacePluginContentView(
                logicalPath: path,
                store: store,
                sync: sync,
                pluginHost: store.pluginHost,
                onOpenPluginSettings: onShowSettings
            )
        case .note, .newDraft:
            let route: (path: String?, draft: NewNoteDraft?, autoFocus: Bool, onDraftCommitted: ((String) -> Void)?) = {
                switch pane.selection {
                case .note(let path):
                    return (path, nil, pane.pendingAutoFocusPath == path, nil)
                case .newDraft(let draft):
                    return (
                        nil,
                        draft,
                        true,
                        { createdPath in
                            controller.updatePane(id: pane.id) { $0.pendingAutoFocusPath = createdPath }
                            controller.navigatePane(id: pane.id, to: .note(path: createdPath))
                        }
                    )
                default:
                    let fallbackPath = store.resolvedStartPageStoragePath ?? ""
                    return (fallbackPath, nil, false, nil)
                }
            }()
            WorkspaceDocumentScreen(
                path: route.path,
                draft: route.draft,
                autoFocus: route.autoFocus,
                showsBackButton: false,
                store: store,
                sync: sync,
                onNavigate: { destination in
                    controller.focusPane(id: pane.id)
                    switch destination {
                    case .file(_, _, .some):
                        controller.updatePane(id: pane.id) { $0.detailNavPath.append(destination) }
                    case .file(let path, let autoFocus, nil):
                        controller.updatePane(id: pane.id) { $0.pendingAutoFocusPath = autoFocus ? path : nil }
                        controller.navigatePane(id: pane.id, to: .note(path: path))
                    case .newDraft(let draft):
                        controller.navigatePane(id: pane.id, to: .newDraft(draft))
                    case .search:
                        controller.navigatePane(id: pane.id, to: .search)
                    case .web(_, let url):
                        controller.navigatePane(id: pane.id, to: .web(url: url))
                    }
                },
                onNavigateBack: { _ = controller.goBack(inPane: pane.id) },
                onJumpToHierarchy: { target in
                    switch target {
                    case .note(let path):
                        controller.navigatePane(id: pane.id, to: .note(path: path))
                    case .contactsRoot:
                        if let contactsViewPath {
                            controller.navigatePane(id: pane.id, to: .note(path: contactsViewPath))
                        }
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
                onOpenInSplit: { targetPath, autoFocus in
                    let target: WorkspaceSidebarSelection = .note(path: targetPath)
                    WorkspaceNavigator.execute(
                        selection: target,
                        autoFocus: autoFocus,
                        disposition: .split(.right),
                        sourcePaneID: pane.id,
                        controller: controller,
                        availableSize: macSplitContainerSize,
                        openExternalURL: { openURL($0) },
                        openInNewWindow: onOpenInNewWindow.map { handler in { sel, focus in handler(sel, focus, nil) } }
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
                layoutScope: activeLayoutScope,
                layoutName: activeLayoutDefinition.name,
                onSelectPath: { path in
                    let target: WorkspaceSidebarSelection = .note(path: path)
                    controller.navigatePane(id: pane.id, to: target)
                },
                onViewCreated: { created in
                    controller.navigatePane(id: pane.id, to: .note(path: created.id))
                }
            )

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

        case .pluginPane(let descriptor):
            pluginPaneContent(
                paneID: pane.id,
                descriptor: descriptor,
                isActive: isActive
            )

        case .empty:
            ContentUnavailableView(
                "No Notes Yet",
                systemImage: "doc.text",
                description: Text("Create a note to get started.")
            )
            .accessibilityIdentifier("empty-workspace-view")

        case .whatsNew(let markdown):
            MacWhatsNewTabView(markdown: markdown, store: store)

        case .pendingUpdates:
            MacPendingUpdatesPaneView(store: store)
        }
    }

    private func macWebLocationToolbarContent(
        for pane: WorkspacePaneState,
        url: URL,
        controller: WorkspaceLayoutController,
        maxWidth: CGFloat
    ) -> EquatableToolbarContent {
        let identity = "web|\(pane.id.uuidString)|\(url.absoluteString)|\(pane.webTitle ?? "")|w=\(Int(maxWidth))"
        return EquatableToolbarContent(
            identity: identity,
            view: AnyView(
                macWebLocationBar(
                    for: pane,
                    url: url,
                    controller: controller,
                    maxWidth: maxWidth
                )
            )
        )
    }

    private func macBreadcrumbToolbarContent(
        _ crumbs: [MacBreadcrumb],
        paneID: UUID?,
        targetIdentity: String,
        maxWidth: CGFloat
    ) -> EquatableToolbarContent {
        let paneScope = paneID?.uuidString ?? "single"
        let crumbSummary = crumbs.map { "\($0.title)|\($0.icon ?? "")" }.joined(separator: "/")
        let identity = "crumb|\(paneScope)|\(targetIdentity)|\(crumbSummary)|w=\(Int(maxWidth))|a=\(store.assetRevisionTick)"
        return EquatableToolbarContent(
            identity: identity,
            view: AnyView(macBreadcrumbTitle(crumbs, maxWidth: maxWidth))
        )
    }

    private func macLeadingToolbarView(
        for pane: WorkspacePaneState,
        controller: WorkspaceLayoutController,
        maxWidth: CGFloat
    ) -> EquatableToolbarContent? {
        if let webURL = pane.selection.webURLString.flatMap({ WorkspacePath.browserPaneURL(from: $0) }) {
            return macWebLocationToolbarContent(
                for: pane,
                url: webURL,
                controller: controller,
                maxWidth: maxWidth
            )
        }
        if let descriptor = pane.selection.pluginPaneDescriptor {
            let presentation = store.pluginHost.panePresentation(
                paneID: pane.id,
                descriptor: descriptor
            )
            let subtitleKey = presentation.subtitle ?? ""
            let identity = "pluginPane|\(pane.id.uuidString)|\(descriptor.pluginID)|\(descriptor.title)|\(subtitleKey)|\(presentation.icon.cacheKey)|w=\(Int(maxWidth))"
            return EquatableToolbarContent(
                identity: identity,
                view: AnyView(
                    MacPaneTitleRow(
                        title: descriptor.title,
                        subtitle: presentation.subtitle,
                        icon: presentation.icon,
                        maxWidth: maxWidth
                    )
                )
            )
        }
        if let destination = macBreadcrumbDestination(for: pane.selection),
           let crumbs = macBreadcrumbs(for: destination, inPane: pane.id, controller: controller)
        {
            return macBreadcrumbToolbarContent(
                crumbs,
                paneID: pane.id,
                targetIdentity: macBreadcrumbTargetIdentity(for: destination),
                maxWidth: maxWidth
            )
        }
        guard !showsSidebar else { return nil }
        let title = pane.displayTitle(using: store)
        return macBreadcrumbToolbarContent(
            [MacBreadcrumb(title: title, open: nil)],
            paneID: pane.id,
            targetIdentity: "detached-title",
            maxWidth: maxWidth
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
    private func pluginPaneContent(
        paneID: UUID,
        descriptor: PluginPaneDescriptor,
        isActive: Bool
    ) -> some View {
        if let view = store.pluginHost.makePaneView(
            paneID: paneID,
            descriptor: descriptor,
            isActive: isActive
        ) {
            view
        } else {
            UnavailablePluginView(
                pluginID: descriptor.pluginID,
                logicalPath: descriptor.title
            )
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
struct MacWorkspaceTabStripBar: View {
    @ObservedObject var controller: WorkspaceLayoutController
    @ObservedObject var store: WorkspaceStore
    let faviconStore: WebFaviconStore
    let onOpenInNewWindow: ((WorkspaceSidebarSelection, Bool, String?) -> Void)?

    private func resolvedIcon(
        for selection: WorkspaceSidebarSelection,
        paneID: UUID
    ) -> (systemImage: String, emoji: String?, image: UIImage?, cacheKey: String?) {
        let _ = store.assetRevisionTick
        switch selection {
        case .search:
            return ("magnifyingglass", nil, nil, nil)
        case .note(let path):
            if let view = store.view(at: path) {
                return (view.systemIcon, view.emojiIcon, nil, view.icon)
            }
            let rawIcon = store.linkMetadataEntry(forPath: path)?.icon
            let img = store.noteIconImage(forPath: path, frontmatterIcon: rawIcon)
            let emoji = (img == nil && rawIcon.map { !$0.isEmpty && WorkspacePath.attachmentKind(for: $0) != .image } == true) ? rawIcon : nil
            return ("doc.text", emoji, img, rawIcon)
        case .newDraft:
            return ("doc.text", nil, nil, nil)
        case .web(let urlString):
            let _ = faviconStore.revision
            if let url = WorkspacePath.browserPaneURL(from: urlString),
               !WorkspacePath.isBlankBrowserURL(url),
               let favicon = faviconStore.favicon(for: url) {
                return ("globe", nil, favicon.image, favicon.cacheKey)
            }
            return ("globe", nil, nil, nil)
        case .pluginPane(let descriptor):
            let presentation = store.pluginHost.panePresentation(paneID: paneID, descriptor: descriptor)
            switch presentation.icon {
            case .systemSymbol(let name):
                return (name, nil, nil, presentation.icon.cacheKey)
            case .text(let emoji):
                return (descriptor.systemImage, emoji, nil, presentation.icon.cacheKey)
            case .image(_, let img):
                return (descriptor.systemImage, nil, img, presentation.icon.cacheKey)
            }
        case .empty:
            return ("doc.text", nil, nil, nil)
        case .whatsNew:
            return ("sparkles", nil, nil, nil)
        case .pendingUpdates:
            return ("arrow.trianglehead.2.clockwise", nil, nil, nil)
        }
    }

    var body: some View {
        let tabs = controller.tabs
        let tabItems = tabs.enumerated().map { index, tab in
            let isActive = tab.id == controller.activeTabID
            let nextIsActive = (index + 1 < tabs.count) && (tabs[index + 1].id == controller.activeTabID)
            let isLast = index == tabs.count - 1
            let icon = resolvedIcon(for: tab.activePane.selection, paneID: tab.activePane.id)
            return WorkspaceTabStripItem(
                id: tab.id,
                title: tab.displayTitle(using: store),
                systemImage: icon.systemImage,
                emojiIcon: icon.emoji,
                iconImage: icon.image,
                iconCacheKey: icon.cacheKey,
                isActive: isActive,
                showsTrailingSeparator: !isActive && !nextIsActive && !isLast
            )
        }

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
                            handler(pane.selection, false, pane.webTitle)
                        }
                    }
                )
                .padding(.leading, 6)
                .padding(.vertical, 2)

                Divider()
                    .frame(height: 16)
                    .padding(.horizontal, 4)

                Button {
                    controller.createTab(opening: store.defaultSelection)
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

@MainActor
private final class WorkspaceSplitToolbarActionsBox {
    var onShowSettings: () -> Void = {}
    var onGoBack: () -> Void = {}
    var onGoForward: () -> Void = {}
    var onToggleSidebar: () -> Void = {}
}

#if targetEnvironment(macCatalyst)
private struct MacSidebarToolbarModifier: ViewModifier {
    let groupTitle: String
    let actions: WorkspaceSplitToolbarActionsBox

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(action: { actions.onShowSettings() }) {
                    Label("Settings", systemImage: "gearshape")
                }
                .buttonStyle(.plain)
                .help("Settings (⌘,)")
                .accessibilityLabel("Settings, \(groupTitle)")
                .accessibilityIdentifier("sidebar-settings-button")

                Button(action: { actions.onToggleSidebar() }) {
                    Label("Toggle Sidebar", systemImage: "sidebar.left")
                }
                .buttonStyle(.plain)
                .help("Toggle Sidebar")
                .accessibilityLabel("Toggle Sidebar")
                .accessibilityIdentifier("mac-toggle-sidebar-button")
            }
            .sharedBackgroundVisibility(.hidden)
        }
    }
}
#endif

private struct SidebarSettingsToolbarModifier: ViewModifier {
    let actions: WorkspaceSplitToolbarActionsBox

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: { actions.onShowSettings() }) {
                    Label("Settings", systemImage: "gearshape")
                }
                .accessibilityIdentifier("sidebar-settings-button")
            }
        }
    }
}

#if targetEnvironment(macCatalyst)
private struct MacDetailLeadingToolbarModifier: ViewModifier {
    var showsSidebarToggle: Bool = false
    let canGoBack: Bool
    let canGoForward: Bool
    let showsLeadingSpacer: Bool
    let leadingToolbar: EquatableToolbarContent?
    let actions: WorkspaceSplitToolbarActionsBox?

    func body(content: Content) -> some View {
        content
            .toolbar {
                if showsSidebarToggle, let actions {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: { actions.onToggleSidebar() }) {
                            Label("Toggle Sidebar", systemImage: "sidebar.left")
                        }
                        .buttonStyle(.plain)
                        .help("Toggle Sidebar")
                        .accessibilityLabel("Toggle Sidebar")
                        .accessibilityIdentifier("mac-toggle-sidebar-button")
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
                if let actions, canGoBack || canGoForward {
                    ToolbarItemGroup(placement: .topBarLeading) {
                        if canGoBack {
                            Button(action: { actions.onGoBack() }) {
                                Label("Back", systemImage: "chevron.backward")
                            }
                            .accessibilityIdentifier("mac-history-back")
                        }

                        if canGoForward {
                            Button(action: { actions.onGoForward() }) {
                                Label("Forward", systemImage: "chevron.forward")
                            }
                            .accessibilityIdentifier("mac-history-forward")
                        }
                    }
                }
                if let leadingToolbar {
                    if showsLeadingSpacer {
                        ToolbarSpacer(.fixed, placement: .topBarLeading)
                    }
                    ToolbarItem(placement: .topBarLeading) { leadingToolbar.view }
                        .sharedBackgroundVisibility(.hidden)
                }
            }
            .modifier(MacRestartToolbarModifier())
    }
}
#endif

struct WorkspacePropertiesInspectorSyncKey: Equatable {
    let isActivePane: Bool
    let canShow: Bool
    let path: String
    let source: String
    let icon: String?
    let isContact: Bool
}

@MainActor
@Observable
final class WorkspacePropertiesInspectorController {
    struct Target {
        let token: UUID
        let path: String
        let source: String
        let isContact: Bool
        let allowsArchiving: Bool
        let pageIcon: String?
        let pageIconImage: UIImage?
        let onSaveIcon: (String?) throws -> Void
        let onChange: (WorkspacePropertyMutation) throws -> NotePropertiesView.ChangeReceipt
    }

    var isPresented: Bool = false
    var activeTarget: Target?
    var selectedTabID: String = "info"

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

struct InspectorTabHostView: View {
    @ObservedObject var store: WorkspaceStore
    let logicalPath: String
    let storagePath: String
    let source: String
    let isContact: Bool
    let allowsArchiving: Bool
    let pageIcon: String?
    let pageIconImage: UIImage?
    let isSheetPresentation: Bool
    @Binding var selectedTabID: String
    let onSaveIcon: (String?) throws -> Void
    let onChange: (WorkspacePropertyMutation) throws -> NotePropertiesView.ChangeReceipt
    let onDismiss: () -> Void

    var body: some View {
        let pluginTabs = store.pluginHost.inspectorTabs(for: logicalPath)
        let activeTab = selectedTabID == "info"
            ? nil
            : pluginTabs.first(where: { $0.id == selectedTabID })
        let content = VStack(spacing: 0) {
            if !pluginTabs.isEmpty {
                Picker("Inspector", selection: $selectedTabID) {
                    Text("Info").tag("info")
                    ForEach(pluginTabs) { tab in
                        Text(tab.title).tag(tab.id)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                Divider()
            }
            if let activeTab {
                activeTab.content
            } else {
                NotePropertiesInspectorView(
                    source: source,
                    roster: store.roster,
                    isContact: isContact,
                    allowsArchiving: allowsArchiving,
                    pageIcon: pageIcon,
                    pageIconImage: pageIconImage,
                    workspacePropertyKeys: store.linkMetadataAllPropertyKeys,
                    hiddenEditablePropertyKeys: store.pluginHost.pluginOwnedPropertyKeys,
                    propertyRegistry: store.propertyRegistry,
                    workspacePaths: store.allLogicalPaths,
                    readOnlyMetadataFields: store.readOnlyMetadataFields(for: storagePath),
                    isSheetPresentation: false,
                    onChangePropertyType: { key, type in
                        try? store.setPropertyType(type, forKey: key)
                    },
                    onOpenPath: nil,
                    onSaveIcon: onSaveIcon,
                    onChange: onChange,
                    onDismiss: onDismiss
                )
            }
        }

        if isSheetPresentation {
            NavigationStack {
                content
                    .navigationTitle(activeTab?.title ?? "Info")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done", action: onDismiss)
                        }
                    }
            }
        } else {
            content
        }
    }
}

#if targetEnvironment(macCatalyst)
/// Shared host-owned pane title row matching `macBreadcrumbRow`'s typography and icon metrics,
/// used by both `macLeadingToolbarView` and split-pane `macPaneHeaderLeading`.
private struct MacPaneTitleRow: View {
    let title: String
    let subtitle: String?
    let icon: PluginIcon
    var maxWidth: CGFloat? = nil

    var body: some View {
        let row = HStack(spacing: 6) {
            iconView
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            if let subtitle, !subtitle.isEmpty, subtitle != title {
                Text(subtitle)
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(0)
            }
        }
        .padding(.horizontal, 4)

        if let maxWidth {
            row.frame(maxWidth: maxWidth, minHeight: 28, maxHeight: 32, alignment: .leading)
        } else {
            row.frame(maxWidth: .infinity, minHeight: 28, maxHeight: 32, alignment: .leading)
        }
    }

    @ViewBuilder
    private var iconView: some View {
        switch icon {
        case .image(_, let image):
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: 16, height: 16)
                .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                .accessibilityHidden(true)
        case .text(let emoji):
            Text(emoji)
                .font(.system(size: 13))
                .accessibilityHidden(true)
        case .systemSymbol(let name):
            Image(systemName: name)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
        }
    }
}

/// Isolated leaf view subscribing to `SpitiPluginHost.sidebarAccessoriesSubject` (non-`@Published`)
/// so high-frequency updates (such as audio playback progress) never re-render `WorkspaceSplitView`
/// or note editors.
private struct SidebarAccessoriesHostView: View {
    let pluginHost: SpitiPluginHost
    let onHeightChange: (CGFloat) -> Void

    @Environment(\.pluginNavigation) private var pluginNavigation
    @State private var accessories: [HostSidebarAccessory] = []

    var body: some View {
        Group {
            if !accessories.isEmpty {
                VStack(spacing: 6) {
                    ForEach(accessories) { item in
                        SidebarAccessoryCardView(
                            accessory: item.accessory,
                            onPrimaryTap: {
                                if let target = item.accessory.primaryTarget {
                                    pluginNavigation.openPluginTarget(target, disposition: nil, revealIfOpen: true)
                                }
                            }
                        )
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeightChange($0) }
            } else {
                Color.clear
                    .frame(height: 0)
                    .onAppear { onHeightChange(0) }
            }
        }
        .onReceive(pluginHost.sidebarAccessoriesSubject) { next in
            accessories = next
            if next.isEmpty {
                onHeightChange(0)
            }
        }
        .task(id: ObjectIdentifier(pluginHost)) {
            pluginHost.acquireSidebarAccessoryObserver()
            defer { pluginHost.releaseSidebarAccessoryObserver() }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3600))
            }
        }
    }
}

private struct SidebarAccessoryCardView: View {
    let accessory: PluginSidebarAccessory
    let onPrimaryTap: () -> Void
    @Environment(\.pluginNavigation) private var pluginNavigation

    var body: some View {
        let primaryButton = Button(action: onPrimaryTap) {
            HStack(spacing: 8) {
                accessoryIcon
                VStack(alignment: .leading, spacing: 1) {
                    Text(accessory.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let subtitle = accessory.subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(accessory.primaryTarget == nil)

        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let target = accessory.primaryTarget {
                    primaryButton
                        .navigationHoverTarget(
                            NavigationHoverTarget.pluginTarget(
                                id: "sidebar-accessory-\(accessory.id)",
                                title: accessory.title,
                                support: target.dispositionSupport.dispositionSupport,
                                surface: .sidebar,
                                visibility: .modifiersOnly
                            )
                        )
                        .contextMenu {
                            OpenDispositionContextMenuButtons(
                                dispositions: [.split(.right), .split(.down), .newTab, .newWindow],
                                surface: .sidebar,
                                support: target.dispositionSupport.dispositionSupport
                            ) { disposition in
                                pluginNavigation.openPluginTarget(
                                    target,
                                    disposition: disposition.pluginOpenDisposition,
                                    revealIfOpen: false
                                )
                            }
                        }
                } else {
                    primaryButton
                }

                ForEach(Array(accessory.actions.prefix(2))) { action in
                    Button(action: action.perform) {
                        Image(systemName: action.systemImage)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(action.accessibilityLabel)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            if let progress = accessory.progress {
                GeometryReader { geo in
                    let clamped = min(max(progress, 0), 1)
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(Color.primary.opacity(0.08))
                        Rectangle()
                            .fill(Color.primary.opacity(0.4))
                            .frame(width: geo.size.width * clamped)
                    }
                }
                .frame(height: 2)
            }
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sidebar-accessory-\(accessory.id)")
    }

    @ViewBuilder
    private var accessoryIcon: some View {
        switch accessory.icon {
        case .image(_, let image):
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: 26, height: 26)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        case .text(let emoji):
            Text(emoji)
                .font(.system(size: 16))
                .frame(width: 26, height: 26)
        case .systemSymbol(let name):
            Image(systemName: name)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 26)
        }
    }
}
#endif
