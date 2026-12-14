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
    let fallbackGroupName: String?
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation
    let showsAgent: Bool
    let currentSelection: WorkspaceSidebarSelection
    let onSelectDestination: (WorkspaceSidebarSelection) -> Void
    let onSwitchGroup: (JoinedGroupEntry) async throws -> Void
    let onDeleteSavedView: (SavedView) -> Void
    let onCreateNote: (String) -> Void
    let onOpenSettings: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expandedNodeIDs: Set<String> = []
    @State private var dragOffset: CGFloat = 0
    @State private var isDraggingHorizontally = false
    @State private var pendingDeletePaths: [String] = []
    @State private var deleteErrorMessage: String?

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
        let rootIcon = store.index.iconsByPath[WorkspacePath.rootReadme.lowercased()]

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

                GlassEffectContainer(spacing: 12) {
                    VStack(spacing: 0) {
                        drawerHeader(rootIcon: rootIcon)
                            .padding(.horizontal, 12)
                            .padding(.top, 12)
                            .padding(.bottom, 6)

                        WorkspaceSidebarOutlineView(
                            mode: .compactDrawer,
                            tree: tree,
                            savedViews: store.savedViewSidebarSummaries,
                            pinnedItems: store.index.pinnedItems,
                            rootIcon: rootIcon,
                            assetRevisionTick: store.assetRevisionTick,
                            unseenPaths: store.unseenPaths,
                            hasUnseenContacts: store.hasUnseenContacts,
                            showsAgent: showsAgent,
                            folderIconImage: { store.folderIconImage(forDirectory: $0) },
                            noteIconImage: { store.noteIconImage(forPath: $0, frontmatterIcon: $1) },
                            selection: drawerSelection,
                            expandedNodeIDs: $expandedNodeIDs,
                            onSelect: { target in
                                onSelectDestination(target)
                            },
                            onDeleteSavedView: onDeleteSavedView,
                            onOpenPinned: { entry in
                                onSelectDestination(.note(path: entry.path))
                            },
                            onSetPinned: { path, isPinned in
                                if let updated = try? NoteDocument(store.text(for: path)).settingPinned(isPinned) {
                                    store.edit(path, text: updated)
                                }
                            },
                            onCreateNote: { directory in
                                dismissDrawer()
                                onCreateNote(directory)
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
                            }
                        )

                        profileSettingsFooter
                    }
                    .frame(width: drawerWidth)
                    .frame(maxHeight: .infinity)
                    .glassEffect(
                        .regular.tint(Color(.systemBackground).opacity(0.32)),
                        in: RoundedRectangle(cornerRadius: 32, style: .continuous)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
                    .shadow(color: Color.black.opacity(isPresented ? 0.16 : 0), radius: 22, x: 0, y: 8)
                    .padding(.leading, 8)
                    .padding(.vertical, 6)
                }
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
                       notePath.caseInsensitiveCompare(WorkspacePath.rootReadme) != .orderedSame {
                        let ancestors = WorkspaceSidebarTree.ancestorIDs(
                            forNotePath: notePath,
                            in: tree
                        )
                        expandedNodeIDs.formUnion(ancestors)
                    }
                }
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
        let isRootUnseen = store.unseenPaths.contains(WorkspacePath.rootReadme.lowercased())
        return SidebarGroupSwitcherView(
            groupTitle: groupTitle,
            rootIcon: rootIcon,
            joinedGroups: joinedGroups,
            activeGroupLocation: activeGroupLocation,
            hasUnreadRoot: isRootUnseen,
            accessibilityID: "sidebar-drawer-header",
            onSwitchGroup: onSwitchGroup,
            onOpenSettings: onOpenSettings
        )
    }

    private var profileSettingsFooter: some View {
        Button(action: onOpenSettings) {
            HStack(spacing: 10) {
                if let avatar = WorkspaceMedia.avatarImage(for: store.avatarData) {
                    Image(uiImage: avatar)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 30, height: 30)
                        .clipShape(Circle())
                        .accessibilityHidden(true)
                } else {
                    ContactAvatarBadge(name: profileDisplayName, size: 30)
                }

                Text(profileDisplayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(.label))
                    .lineLimit(1)

                Spacer(minLength: 8)

                Image(systemName: "gearshape")
                    .font(.body.weight(.medium))
                    .foregroundStyle(Color(.secondaryLabel))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .glassEffect(.regular.interactive(), in: .capsule)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 12)
        .accessibilityLabel("Settings, \(profileDisplayName), \(groupTitle)")
        .accessibilityIdentifier("tree-sheet-settings-button")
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
