import SwiftUI
import UIKit

struct WorkspaceScopeTitleButton: View {
    let title: String
    let isFilenameFallback: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .font(isFilenameFallback ? .subheadline.weight(.semibold).monospaced() : .headline)
                    .foregroundStyle(Color(.label))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(title), open pages")
        .accessibilityHint("Opens workspace sidebar drawer and settings")
        .accessibilityIdentifier("scope-title-button")
    }
}

struct WorkspaceSidebarDrawerOverlay: View {
    @Binding var isPresented: Bool
    @ObservedObject var store: WorkspaceStore
    let fallbackGroupName: String?
    let activeScope: WorkspaceScope
    let onSelectPath: (String) -> Void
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
            get: {
                activeScope.isHome ? nil : .note(path: activeScope.rootPath)
            },
            set: { newValue in
                guard let newValue else { return }
                switch newValue {
                case .home:
                    onSelectPath(WorkspacePath.rootReadme)
                case .note(let path):
                    onSelectPath(path)
                case .agent, .calendar, .todos, .contacts, .search, .newDraft:
                    break
                }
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

                VStack(spacing: 0) {
                    drawerHeader(rootIcon: rootIcon)

                    WorkspaceSidebarOutlineView(
                        mode: .compactDrawer,
                        tree: tree,
                        pinnedItems: store.index.pinnedItems,
                        rootIcon: rootIcon,
                        assetRevisionTick: store.assetRevisionTick,
                        unseenPaths: store.unseenPaths,
                        hasUnseenContacts: store.hasUnseenContacts,
                        folderIconImage: { store.folderIconImage(forDirectory: $0) },
                        noteIconImage: { store.noteIconImage(forPath: $0, frontmatterIcon: $1) },
                        selection: drawerSelection,
                        expandedNodeIDs: $expandedNodeIDs,
                        onSelect: { target in
                            switch target {
                            case .home:
                                onSelectPath(WorkspacePath.rootReadme)
                            case .note(let path):
                                onSelectPath(path)
                            case .agent, .calendar, .todos, .contacts, .search, .newDraft:
                                break
                            }
                        },
                        onOpenPinned: { entry in
                            onSelectPath(entry.path)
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
                .background(.thickMaterial)
                .overlay(alignment: .trailing) {
                    Rectangle()
                        .fill(Color(.separator).opacity(0.45))
                        .frame(width: 0.5)
                        .ignoresSafeArea()
                }
                .shadow(color: Color.black.opacity(isPresented ? 0.18 : 0), radius: 18, x: 4, y: 0)
                .offset(x: isPresented ? min(0, dragOffset) : -drawerWidth - 24)
                .allowsHitTesting(isPresented)
                .accessibilityHidden(!isPresented)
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
                    if !activeScope.isHome {
                        let ancestors = WorkspaceSidebarTree.ancestorIDs(
                            forNotePath: activeScope.rootPath,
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
        return Button {
            onSelectPath(WorkspacePath.rootReadme)
        } label: {
            HStack(spacing: 10) {
                if let rootIcon {
                    Text(rootIcon)
                        .font(.title3)
                        .accessibilityHidden(true)
                }
                Text(groupTitle)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(Color(.label))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                if isRootUnseen {
                    Circle()
                        .fill(Color.spitiAccent)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                }
                if !activeScope.isHome {
                    Text("All")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.spitiAccent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.spitiAccent.opacity(0.14), in: Capsule())
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(activeScope.isHome ? groupTitle : "\(groupTitle), show all notes")
        .accessibilityValue(isRootUnseen ? "Unread changes" : "")
        .accessibilityHint("Resets scope to root workspace")
        .accessibilityIdentifier("sidebar-drawer-header")
    }

    private var profileSettingsFooter: some View {
        VStack(spacing: 0) {
            Divider()
                .opacity(0.55)
            HStack(spacing: 12) {
                Button(action: onOpenSettings) {
                    HStack(spacing: 12) {
                        if let avatar = WorkspaceMedia.avatarImage(for: store.avatarData) {
                            Image(uiImage: avatar)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 34, height: 34)
                                .clipShape(Circle())
                                .accessibilityHidden(true)
                        } else {
                            ContactAvatarBadge(name: profileDisplayName, size: 34)
                        }

                        VStack(alignment: .leading, spacing: 1) {
                            Text(profileDisplayName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color(.label))
                                .lineLimit(1)
                            Text(groupTitle)
                                .font(.caption)
                                .foregroundStyle(HighContrastTint.secondaryText)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 8)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button(action: onOpenSettings) {
                    Image(systemName: "gearshape")
                        .font(.title3)
                        .foregroundStyle(Color(.secondaryLabel))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Settings")
                .accessibilityIdentifier("tree-sheet-settings-button")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private func performDrawerDelete(_ paths: [String]) {
        do {
            try store.softDelete(paths)
            let deletedLower = Set(paths.map { $0.lowercased() })
            if !activeScope.isHome, deletedLower.contains(activeScope.rootPath.lowercased()) {
                onSelectPath(WorkspacePath.rootReadme)
            }
        } catch {
            deleteErrorMessage = error.localizedDescription
        }
    }
}
