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

struct WorkspaceSidebarDrawerOverlay: View {
    @Binding var isPresented: Bool
    @ObservedObject var store: WorkspaceStore
    let download: WorkspaceDownload
    let fallbackGroupName: String?
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation
    let currentSelection: WorkspaceSidebarSelection
    let onSelectDestination: (WorkspaceSidebarSelection) -> Void
    let onSwitchGroup: (JoinedGroupEntry) async throws -> Void
    let onCreateNote: (String) -> Void
    var onCreateContact: ((String) -> Void)? = nil
    var onCreateView: ((String) -> Void)? = nil
    var onRunQuickAction: ((ResolvedPathQuickAction) -> Void)? = nil
    var onOpenAppearance: ((String, String) -> Void)? = nil
    var onOpenSearch: (() -> Void)? = nil
    var onOpenLauncher: (() -> Void)? = nil
    let onOpenSettings: () -> Void
    var activeLayoutID: WorkspaceLayoutID = .default
    var onSelectLayout: ((WorkspaceLayoutID) -> Void)? = nil
    var onCreateLayout: (() -> Void)? = nil
    var onEditLayout: ((WorkspaceLayoutDefinition) -> Void)? = nil
    var onSwitchToDefaultLayout: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expandedNodeIDs: Set<String> = []
    @State private var hoistState = WorkspaceSidebarHoistState()
    @State private var scrollToSelectionToken = 0
    @State private var dragOffset: CGFloat = 0
    @State private var isDraggingHorizontally = false
    @State private var pendingDeletePaths: [String] = []
    @State private var deleteErrorMessage: String?
    @State private var topBarHeight: CGFloat = 0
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
            rootPaths: activeLayout.rootPaths,
            hoistState: hoistState
        )
        let rootIcon = store.rootNoteIcon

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
                    tree: projection.nodes,
                    pinnedViewSummariesByPath: store.sidebarPinnedViewSummariesByPath,
                    pinnedItems: store.pinnedEntries(for: activeLayoutID),
                    rootIcon: rootIcon,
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
                    selection: drawerSelection,
                    expandedNodeIDs: $expandedNodeIDs,
                    scrollToSelectionToken: scrollToSelectionToken,
                    isMultiRoot: projection.isMultiRoot,
                    emptyRootsLayoutName: projection.isMissingAllConfiguredRoots ? activeLayout.name : nil,
                    onAddRootsForEmptyLayout: onEditLayout.map { handler in
                        { handler(activeLayout) }
                    },
                    onSwitchToDefaultLayout: onSwitchToDefaultLayout,
                    hoistRootPath: projection.hoistRootPath,
                    onSelectHoistRoot: { targetRootPath in
                        guard !projection.isMultiRoot else { return }
                        hoistState.applyNavigation(
                            selection: currentSelection,
                            origin: .breadcrumbOverride(targetRootPath),
                            tree: tree,
                            pinnedPathsLower: pinnedPathsLower
                        )
                        if let notePath = currentSelection.activeNotePath,
                           !WorkspacePath.isRoot(notePath) {
                            let ancestors = WorkspaceSidebarTree.ancestorIDs(
                                forNotePath: notePath,
                                in: tree
                            )
                            expandedNodeIDs.formUnion(ancestors)
                        }
                    },
                    onSelect: { target in
                        if !projection.isMultiRoot {
                            hoistState.applyNavigation(
                                selection: target,
                                origin: .sidebar,
                                tree: tree,
                                pinnedPathsLower: pinnedPathsLower
                            )
                        }
                        onSelectDestination(target)
                    },
                    onOpenPinned: { entry in
                        let target: WorkspaceSidebarSelection = WorkspacePath.isRoot(entry.path)
                            ? .home
                            : .note(path: entry.path)
                        if !projection.isMultiRoot {
                            hoistState.applyNavigation(
                                selection: target,
                                origin: .sidebar,
                                tree: tree,
                                pinnedPathsLower: pinnedPathsLower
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
                        let existing = paths.filter { store.exists($0) }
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
                    onRunQuickAction: onRunQuickAction.map { handler in
                        { resolved in
                            dismissDrawer()
                            handler(resolved)
                        }
                    },
                    extraContentInsets: UIEdgeInsets(top: topBarHeight, left: 0, bottom: bottomBarHeight, right: 0)
                )
                .ignoresSafeArea()
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
                .safeAreaBar(edge: .top, spacing: 0) {
                    drawerHeader(rootIcon: rootIcon)
                        .padding(.top, 4)
                        .padding(.bottom, 2)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { topBarHeight = $0 }
                }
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
                    if let notePath = currentSelection.activeNotePath,
                       !WorkspacePath.isRoot(notePath) {
                        let ancestors = WorkspaceSidebarTree.ancestorIDs(
                            forNotePath: notePath,
                            in: tree
                        )
                        expandedNodeIDs.formUnion(ancestors)
                    }
                    hoistState.reconcile(
                        tree: tree,
                        pinnedPathsLower: pinnedPathsLower,
                        currentSelectionNotePath: currentSelection.activeNotePath
                    )
                    hoistState.applyNavigation(
                        selection: currentSelection,
                        origin: .detailNavigation,
                        tree: tree,
                        pinnedPathsLower: pinnedPathsLower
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
                    pinnedPathsLower: pinnedPathsLower,
                    currentSelectionNotePath: currentSelection.activeNotePath
                )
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
                    performDrawerDelete(pathsToDelete)
                }
            } message: {
                Text("Linked notes will stay in the workspace.")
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

    private func drawerHeader(rootIcon: String?) -> some View {
        let isRootUnseen = store.unseenPaths.contains(WorkspacePath.rootStoragePath.lowercased())
        return SidebarGroupSwitcherView(
            groupTitle: groupTitle,
            rootIcon: rootIcon,
            joinedGroups: joinedGroups,
            activeGroupLocation: activeGroupLocation,
            hasUnreadRoot: isRootUnseen,
            accessibilityID: "sidebar-drawer-header",
            layouts: store.layouts,
            activeLayoutID: activeLayoutID,
            onSelectLayout: onSelectLayout,
            onCreateLayout: onCreateLayout,
            onEditLayout: onEditLayout,
            onSwitchGroup: onSwitchGroup,
            onOpenSettings: onOpenSettings
        )
    }

    private var drawerFooterBar: some View {
        HStack(spacing: 4) {
            WorkspaceDownloadIndicator(download: download)
            Spacer(minLength: 0)

            if let onOpenSearch {
                Button {
                    dismissDrawer()
                    onOpenSearch()
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.body)
                        .foregroundStyle(Color(.secondaryLabel))
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Search")
                .accessibilityIdentifier("sidebar-drawer-search-button")
            }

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
               deletedLower.contains(activePath.lowercased()) {
                onSelectDestination(.home)
            }
        } catch {
            deleteErrorMessage = error.localizedDescription
        }
    }
}
