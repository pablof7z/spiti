import SwiftUI
import UIKit

struct WorkspaceSidebarDrawerButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Sidebar", systemImage: "sidebar.left")
        }
        .accessibilityLabel("Open sidebar")
        .accessibilityHint("Opens workspace sidebar drawer and settings")
        .accessibilityIdentifier("scope-title-button")
    }
}

struct EmptyCompactWorkspaceView: View {
    let openSidebar: () -> Void

    var body: some View {
        NativeUnavailableMessage(
            title: "No Notes Yet",
            message: "Create a note to get started.",
            systemImage: "doc.text"
        )
        .accessibilityIdentifier("empty-workspace-view")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                WorkspaceSidebarDrawerButton(action: openSidebar)
            }
        }
    }
}

struct WorkspaceSidebarDrawerOverlay: View {
    @Binding var isPresented: Bool
    let store: WorkspaceStore
    let download: WorkspaceDownload
    let fallbackGroupName: String?
    let currentSelection: WorkspaceSidebarSelection
    let onSelectDestination: (WorkspaceSidebarSelection) -> Void
    let onCreateNote: (String) -> Void
    var onCreateContact: ((String) -> Void)? = nil
    var onCreateView: ((String) -> Void)? = nil
    var onRunPinnedCommand: ((ResolvedPinnedCommand, String) -> Void)? = nil
    var onOpenAppearance: ((String, String) -> Void)? = nil
    var onOpenLauncher: (() -> Void)? = nil
    let onOpenSettings: () -> Void
    var activeLayoutID: WorkspaceLayoutID = .default
    var onSelectLayout: ((WorkspaceLayoutID) -> Void)? = nil
    var onDeleteLayout: ((WorkspaceLayoutID) -> Void)? = nil
    var onOpenFolderInNewLayout: ((String) -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expandedNodeIDs: Set<String> = []
    @State private var hoistState = WorkspaceSidebarHoistState()
    @State private var scrollToSelectionToken = 0
    @State private var dragOffset: CGFloat = 0
    @State private var isDraggingHorizontally = false
    @State private var pendingDeletePaths: [String] = []
    @State private var deleteErrorMessage: String?
    @State private var bottomBarHeight: CGFloat = 0

    private var drawerAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.88)
    }

    private var groupTitle: String {
        let trimmed = store.groupName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { return trimmed }
        let fallback = fallbackGroupName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return fallback.isEmpty ? "Spiti+" : fallback
    }

    private var profileDisplayName: String {
        let local = store.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !local.isEmpty { return local }
        let rosterName = store.roster?.currentMember?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return rosterName.isEmpty ? "Household Member" : rosterName
    }

    private var pinnedPathsLower: Set<String> {
        Set(store.pinnedEntries(for: activeLayoutID).map { $0.path.lowercased() })
    }

    private var drawerSelection: Binding<WorkspaceSidebarSelection?> {
        Binding(
            get: { currentSelection },
            set: { newValue in
                guard let newValue else { return }
                onSelectDestination(newValue)
            }
        )
    }

    var body: some View {
        let _ = store.revisionTick
        let tree = store.sidebarTree
        let activeLayout = store.layout(id: activeLayoutID)
        let projection = WorkspaceSidebarTree.project(
            tree: tree,
            rootPath: activeLayout.rootPath,
            hoistState: hoistState
        )
        let startPagePath = store.resolvedStartPageStoragePath
        let startPageIcon = startPagePath.flatMap { store.linkMetadataEntry(forPath: $0)?.icon }
        let activeIcon: ResolvedLayoutIcon? = activeLayout.id.isDefault
            ? SidebarSwitcherLayoutPresentation.resolvedDefaultIcon(
                startPagePath: startPagePath,
                startPageIcon: startPageIcon,
                folderIconImage: { store.folderIconImage(forDirectory: $0) },
                noteIconImage: { store.noteIconImage(forPath: $0, frontmatterIcon: $1) }
            )
            : SidebarSwitcherLayoutPresentation.resolvedIcon(
                for: activeLayout,
                sidebarTree: tree,
                folderIconImage: { store.folderIconImage(forDirectory: $0) },
                noteIconImage: { store.noteIconImage(forPath: $0, frontmatterIcon: $1) }
            )
        let headerState = SidebarLayoutHeaderState(
            groupTitle: groupTitle,
            activeLayout: activeLayout,
            allLayouts: store.layouts,
            rootNotePath: activeLayout.id.isDefault ? startPagePath : projection.scopedRootNotePath,
            activeIcon: activeIcon
        )

        GeometryReader { geo in
            let drawerWidth = min(max(geo.size.width * 0.84, 280), 330)
            let progress: CGFloat = {
                if !isPresented { return 0 }
                let clamped = max(-drawerWidth, min(0, dragOffset))
                return max(0, min(1, 1 + clamped / drawerWidth))
            }()

            ZStack(alignment: .leading) {
                Color.black
                    .opacity(0.32 * progress)
                    .ignoresSafeArea()
                    .allowsHitTesting(isPresented)
                    .onTapGesture {
                        dismissDrawer()
                    }
                    .accessibilityHidden(!isPresented)
                    .accessibilityLabel("Close sidebar")
                    .accessibilityAddTraits(.isButton)

                WorkspaceSidebarOutlineView(
                    mode: .compactDrawer,
                    groupTitle: groupTitle,
                    tree: projection.nodes,
                    pinnedViewSummariesByPath: store.sidebarPinnedViewSummariesByPath,
                    pinnedViewSummariesPublisher: store.pinnedViewSummariesSubject.eraseToAnyPublisher(),
                    pinnedViewSummariesPublisherID: ObjectIdentifier(store.pinnedViewSummariesSubject),
                    pinnedItems: store.pinnedEntries(for: activeLayoutID),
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
                                title: store.commandCatalog.displayTitle(for: resolved),
                                systemImage: store.commandCatalog.displayIcon(for: resolved)
                            )
                        }
                    },
                    selection: drawerSelection,
                    expandedNodeIDs: $expandedNodeIDs,
                    scrollToSelectionToken: scrollToSelectionToken,
                    projectionKind: projection.kind,
                    emptyRootsLayoutName: projection.isMissingConfiguredRoot ? activeLayout.name : nil,
                    layoutHeaderState: headerState,
                    fullTreeForLayoutIcons: tree,
                    onActivateLayoutHeader: { activateLayoutHeader(projection: projection) },
                    onSelectLayout: onSelectLayout,
                    onDeleteLayout: onDeleteLayout,
                    onSwitchToDefaultLayout: projection.isMissingConfiguredRoot ? { onSelectLayout?(.default) } : nil,
                    onOpenFolderInNewLayout: onOpenFolderInNewLayout,
                    hoistRootPath: projection.hoistRootPath,
                    onSelectHoistRoot: { targetRootPath in
                        guard !projection.isCustomScoped else { return }
                        hoistState.applyNavigation(
                            selection: currentSelection,
                            origin: .breadcrumbOverride(targetRootPath),
                            tree: tree
                        )
                        if let notePath = currentSelection.activeNotePath {
                            let ancestors = WorkspaceSidebarTree.ancestorIDs(
                                forNotePath: notePath,
                                in: tree
                            )
                            expandedNodeIDs.formUnion(ancestors)
                        }
                    },
                    onSelect: { target in
                        if !projection.isCustomScoped {
                            hoistState.applyNavigation(
                                selection: target,
                                origin: .sidebar,
                                tree: tree
                            )
                        }
                        onSelectDestination(target)
                    },
                    onOpenPinned: { entry in
                        let target: WorkspaceSidebarSelection = .note(path: entry.path)
                        if !projection.isCustomScoped {
                            hoistState.applyNavigation(
                                selection: target,
                                origin: .sidebar,
                                tree: tree
                            )
                        }
                        onSelectDestination(target)
                    },
                    onSetPinned: { path, isPinned in
                        try? store.setPinned(isPinned, path: path, in: activeLayoutID)
                    },
                    onCreateNote: { directory in
                        dismissDrawer()
                        onCreateNote(directory)
                    },
                    onCreateContact: onCreateContact.map { handler in
                        { directory in
                            dismissDrawer()
                            handler(directory)
                        }
                    },
                    onCreateView: onCreateView.map { handler in
                        { directory in
                            dismissDrawer()
                            handler(directory)
                        }
                    },
                    onDeleteNotes: { paths in
                        let existing = paths.filter { store.canDeletePath($0) }
                        if !existing.isEmpty {
                            pendingDeletePaths = existing
                        }
                    },
                    onMoveNode: { _, _, _ in },
                    onMarkSeen: { paths in
                        store.markNotesSeen(paths: paths)
                    },
                    onOpenAppearance: onOpenAppearance.map { handler in
                        { path, title in
                            dismissDrawer()
                            handler(path, title)
                        }
                    },
                    onRunPinnedCommand: onRunPinnedCommand.map { handler in
                        { resolved, notePath in
                            dismissDrawer()
                            handler(resolved, notePath)
                        }
                    },
                    extraContentInsets: UIEdgeInsets(top: 0, left: 0, bottom: bottomBarHeight, right: 0)
                )
                .ignoresSafeArea(edges: .bottom)
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
                .safeAreaBar(edge: .bottom, spacing: 0) {
                    drawerFooterBar
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomBarHeight = $0 }
                }
                .frame(width: drawerWidth)
                .frame(maxHeight: .infinity)
                .background(Color(.secondarySystemBackground).ignoresSafeArea())
                .overlay(alignment: .trailing) {
                    Rectangle()
                        .fill(Color(.separator).opacity(0.35))
                        .frame(width: 0.5)
                        .ignoresSafeArea()
                }
                .shadow(color: Color.black.opacity(isPresented ? 0.14 : 0), radius: 18, x: 4, y: 0)
                .offset(x: isPresented ? min(0, dragOffset) : -drawerWidth - 32)
                .allowsHitTesting(isPresented)
                .accessibilityHidden(!isPresented)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("workspace-sidebar-drawer")
            }
            .animation(isDraggingHorizontally ? nil : drawerAnimation, value: isPresented)
            .animation(isDraggingHorizontally ? nil : drawerAnimation, value: dragOffset)
            .simultaneousGesture(
                DragGesture(minimumDistance: 14, coordinateSpace: .global)
                    .onChanged { value in
                        guard isPresented else { return }
                        let tx = value.translation.width
                        let ty = value.translation.height
                        if !isDraggingHorizontally {
                            guard tx < -10, abs(tx) > abs(ty) * 1.25 else { return }
                            isDraggingHorizontally = true
                        }
                        dragOffset = min(0, tx)
                    }
                    .onEnded { value in
                        guard isDraggingHorizontally else { return }
                        let shouldDismiss = dragOffset < -drawerWidth * 0.28
                            || value.predictedEndTranslation.width < -drawerWidth * 0.45
                        isDraggingHorizontally = false
                        dragOffset = 0
                        if shouldDismiss {
                            dismissDrawer()
                        }
                    }
            )
            .onChange(of: isPresented) { _, presented in
                dragOffset = 0
                isDraggingHorizontally = false
                if presented {
                    UIApplication.shared.sendAction(
                        #selector(UIResponder.resignFirstResponder),
                        to: nil,
                        from: nil,
                        for: nil
                    )
                    if let notePath = currentSelection.activeNotePath {
                        let ancestors = WorkspaceSidebarTree.ancestorIDs(
                            forNotePath: notePath,
                            in: tree
                        )
                        expandedNodeIDs.formUnion(ancestors)
                    }
                    hoistState.reconcile(
                        tree: tree,
                        currentSelectionNotePath: currentSelection.activeNotePath
                    )
                    hoistState.applyNavigation(
                        selection: currentSelection,
                        origin: .detailNavigation,
                        tree: tree
                    )
                    scrollToSelectionToken += 1
                }
            }
            .onChange(of: store.groupID) { _, _ in
                hoistState.reset()
            }
            .onChange(of: store.revisionTick) { _, _ in
                hoistState.reconcile(
                    tree: store.sidebarTree,
                    currentSelectionNotePath: currentSelection.activeNotePath
                )
            }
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
                    performDrawerDelete(pathsToDelete)
                }
            } message: {
                if pendingDeletePaths.allSatisfy({ store.pluginHost.mountPoint(at: $0) != nil && !store.exists($0) }) {
                    Text("This removes the mounted path from this workspace.")
                } else {
                    Text("Linked notes will stay in the workspace.")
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
        }
    }

    private func dismissDrawer() {
        withAnimation(drawerAnimation) {
            isPresented = false
        }
    }

    private func activateLayoutHeader(projection: WorkspaceSidebarTree.SidebarTreeProjection) {
        if let rootNotePath = projection.scopedRootNotePath {
            onSelectDestination(.note(path: rootNotePath))
            return
        }
        let tree = store.sidebarTree
        var state = hoistState
        state.applyNavigation(
            selection: currentSelection,
            origin: .breadcrumbOverride(nil),
            tree: tree
        )
        hoistState = state
        if let startPath = store.resolvedStartPageStoragePath {
            onSelectDestination(.note(path: startPath))
        } else if let notePath = currentSelection.activeNotePath {
            expandedNodeIDs.formUnion(
                WorkspaceSidebarTree.ancestorIDs(forNotePath: notePath, in: tree)
            )
        }
    }

    private var drawerFooterBar: some View {
        HStack(spacing: 4) {
            WorkspaceDownloadIndicator(download: download)
            Spacer(minLength: 0)

            if let onOpenLauncher {
                Button {
                    dismissDrawer()
                    onOpenLauncher()
                } label: {
                    Image(systemName: "command")
                        .font(.body)
                        .foregroundStyle(Color(.secondaryLabel))
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Launcher")
                .accessibilityIdentifier("sidebar-drawer-launcher-button")
            }

            Button(action: onOpenSettings) {
                Image(systemName: "gearshape")
                    .font(.body)
                    .foregroundStyle(Color(.secondaryLabel))
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings, \(groupTitle)")
            .accessibilityIdentifier("tree-sheet-settings-button")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func performDrawerDelete(_ paths: [String]) {
        do {
            try store.softDelete(paths)
            let deletedLower = Set(paths.map { $0.lowercased() })
            if let activePath = currentSelection.activeNotePath,
               deletedLower.contains(activePath.lowercased())
                || (!store.exists(activePath) && !store.pluginHost.isKnownVirtualOrUnavailablePath(activePath)) {
                onSelectDestination(store.defaultSelection)
            }
        } catch {
            deleteErrorMessage = error.localizedDescription
        }
    }
}
