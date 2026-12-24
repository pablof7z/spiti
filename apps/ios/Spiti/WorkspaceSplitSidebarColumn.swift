import SpitiPluginKit
import SwiftUI

struct WorkspaceSplitSidebarColumn: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let tree: [WorkspaceSidebarNode]
    let resolvedGroupTitle: String
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation
    let onSwitchGroup: (JoinedGroupEntry) async throws -> Void
    let onOpenGroupInNewWindow: ((JoinedGroupEntry) -> Void)?
    let resolvedActiveLayoutID: WorkspaceLayoutID
    let activeLayoutDefinition: WorkspaceLayoutDefinition
    @Binding var selection: WorkspaceSidebarSelection?
    @Binding var expandedNodeIDs: Set<String>
    @Binding var hoistState: WorkspaceSidebarHoistState
    @Binding var pendingSidebarNavigationTarget: WorkspaceSidebarSelection?
    let toolbarActions: WorkspaceSplitToolbarActionsBox
    let layoutController: WorkspaceLayoutController?
    let onShowSettings: () -> Void
    let onOpenEntry: (String) -> Void
    let onCreateNote: (String) -> Void
    let onCreateContact: ((String) -> Void)?
    let onCreateView: ((String) -> Void)?
    let onRunPinnedCommand: ((ResolvedPinnedCommand, String?, UUID?) -> Void)?
    let onSelectHistoryTarget: (WorkspaceSidebarSelection) -> Void
    let onSelectLayout: ((WorkspaceLayoutID) -> Void)?
    let onEditLayout: ((WorkspaceLayoutDefinition) -> Void)?
    let onAddRootToLayout: ((String, WorkspaceLayoutID) -> Void)?
    let onOpenFolderInNewLayout: ((String) -> Void)?
    let onExpandAncestors: (WorkspaceSidebarSelection?, [WorkspaceSidebarNode]) -> Void
    let onOpenWithDisposition: ((WorkspaceSidebarSelection, OpenDisposition) -> Void)?

    @State private var pendingDeletePaths: [String] = []
    @State private var appearanceTarget: SettingsPathTarget?
    @State private var deleteErrorMessage: String?
    @State private var switchGroupErrorMessage: String?
    @State private var isSwitchingGroup = false
    #if targetEnvironment(macCatalyst)
    @State private var macTopBarHeight: CGFloat = 0
    @State private var macBottomAccessoryHeight: CGFloat = 0
    #endif

    private var sidebarExpandedBinding: Binding<Set<String>> {
        if let layoutController {
            return Binding(
                get: { layoutController.expandedNodeIDs },
                set: { layoutController.setExpandedNodeIDs($0) }
            )
        }
        return $expandedNodeIDs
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

    var body: some View {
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
            pinnedViewSummariesPublisher: store.pinnedViewSummariesSubject.eraseToAnyPublisher(),
            pinnedViewSummariesPublisherID: ObjectIdentifier(store.pinnedViewSummariesSubject),
            pinnedItems: store.pinnedEntries(for: resolvedActiveLayoutID),
            assetRevisionTick: store.assetRevisionTick,
            pinnedCommandsRevisionTick: store.pinnedCommandsRevisionTick,
            unseenPaths: store.activeUnseenPaths,
            recentlyOpenedAtByPath: store.recentlyOpenedNoteDates(),
            collapseWindowForDirectory: { dir in
                let scope = dir.isEmpty ? "/" : "/\(dir)"
                return store.folderCollapseWindow(forScopePath: scope)
            },
            liveUpdatedAtForPath: { store.modifiedAt(for: $0) },
            folderIconImage: { store.folderIconImage(forDirectory: $0) },
            noteIconImage: { store.noteIconImage(forPath: $0, frontmatterIcon: $1) },
            pinnedCommandsForPath: { path in
                store.resolvedPinnedCommands(forNotePath: path).map { resolved in
                    SidebarPinnedCommandItem(
                        resolved: resolved,
                        title: store.commandCatalog.displayTitle(for: resolved.pin),
                        systemImage: store.commandCatalog.displayIcon(for: resolved.pin)
                    )
                }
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
                onExpandAncestors(selection, tree)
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
            onRunPinnedCommand: onRunPinnedCommand.map { handler in
                { resolved, notePath in
                    handler(resolved, notePath, nil)
                }
            },
            onOpenWithDisposition: {
                #if targetEnvironment(macCatalyst)
                return onOpenWithDisposition
                #else
                return nil
                #endif
            }(),
            pathCatalog: store.pathCatalog,
            extraContentInsets: extraInsets
        )

        sidebarChrome(outline: outline)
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
    }

    @ViewBuilder
    private func sidebarChrome(outline: WorkspaceSidebarOutlineView) -> some View {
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
}
