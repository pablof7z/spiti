import SwiftUI
import UIKit

/// Adds a tappable page title in the compact iPhone navigation bar (`ToolbarItem(placement: .principal)`)
/// that opens a focused subtree sheet anchored at the current page using `WorkspaceSidebarOutlineView`.
/// Selecting any descendant pushes onto the active navigation stack so Back returns to the current page.
struct CompactPageHeaderModifier: ViewModifier {
    let title: String
    let icon: String?
    let iconImage: UIImage?
    let focusPath: String?
    let isActivePane: Bool
    @ObservedObject var store: WorkspaceStore
    var onWillOpen: (() -> Void)? = nil
    let onNavigate: ((WorkspaceDestination) -> Void)?

    #if !targetEnvironment(macCatalyst)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var isSubtreePresented = false

    private var showsCompactHeader: Bool {
        horizontalSizeClass == .compact && isActivePane
    }

    private var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled" : trimmed
    }
    #endif

    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        content
        #else
        content
            .toolbar {
                if showsCompactHeader {
                    ToolbarItem(placement: .principal) {
                        Button {
                            UIApplication.shared.sendAction(
                                #selector(UIResponder.resignFirstResponder),
                                to: nil,
                                from: nil,
                                for: nil
                            )
                            onWillOpen?()
                            isSubtreePresented = true
                        } label: {
                            Text(displayTitle)
                                .font(.headline)
                                .foregroundStyle(Color(.label))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(displayTitle)
                        .accessibilityHint("Opens child pages")
                        .accessibilityIdentifier("compact-page-header-button")
                    }
                }
            }
            .onChange(of: focusPath) { _, _ in
                isSubtreePresented = false
            }
            .sheet(isPresented: $isSubtreePresented) {
                FocusedSubtreeSheetView(
                    title: displayTitle,
                    icon: icon,
                    iconImage: iconImage,
                    focusPath: focusPath,
                    store: store,
                    onNavigate: onNavigate
                )
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
        #endif
    }
}

extension View {
    func compactPageHeader(
        title: String,
        icon: String? = nil,
        iconImage: UIImage? = nil,
        focusPath: String?,
        isActivePane: Bool = true,
        store: WorkspaceStore,
        onWillOpen: (() -> Void)? = nil,
        onNavigate: ((WorkspaceDestination) -> Void)?
    ) -> some View {
        modifier(
            CompactPageHeaderModifier(
                title: title,
                icon: icon,
                iconImage: iconImage,
                focusPath: focusPath,
                isActivePane: isActivePane,
                store: store,
                onWillOpen: onWillOpen,
                onNavigate: onNavigate
            )
        )
    }
}

/// Focused navigation tree sheet scoped strictly to the children of `focusPath`.
/// Reuses `WorkspaceSidebarOutlineView` (`.focusedSubtree`) with all children starting collapsed
/// and expandable in place; tapping any item dismisses and pushes onto the navigation stack.
struct FocusedSubtreeSheetView: View {
    let title: String
    let icon: String?
    let iconImage: UIImage?
    let focusPath: String?
    @ObservedObject var store: WorkspaceStore
    let onNavigate: ((WorkspaceDestination) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspaceRunQuickAction) private var runQuickAction
    @State private var expandedNodeIDs: Set<String> = []
    @State private var pendingDeletePaths: [String] = []
    @State private var deleteErrorMessage: String?

    private var isPluginPath: Bool {
        guard let focusPath else { return false }
        return store.pluginHost.isKnownVirtualOrUnavailablePath(focusPath)
    }

    var body: some View {
        let _ = store.revisionTick
        let _ = store.assetRevisionTick
        let subtree = WorkspaceSidebarTree.focusedSubtree(
            forNotePath: focusPath,
            in: store.sidebarTree,
            pathCatalog: store.pathCatalog
        )

        VStack(spacing: 0) {
            headerBar
            Divider()

            if subtree.children.isEmpty {
                emptyState(subtree: subtree)
            } else {
                WorkspaceSidebarOutlineView(
                    mode: .focusedSubtree,
                    tree: subtree.children,
                    pinnedItems: [],
                    rootIcon: nil,
                    assetRevisionTick: store.assetRevisionTick,
                    quickActionsRevisionTick: store.quickActionsRevisionTick,
                    unseenPaths: store.activeUnseenPaths,
                    recentlyOpenedAtByPath: store.recentlyOpenedNoteDates(),
                    folderIconImage: { store.folderIconImage(forDirectory: $0) },
                    noteIconImage: { store.noteIconImage(forPath: $0, frontmatterIcon: $1) },
                    quickActionsForPath: { path in
                        store.resolvedQuickActions(forNotePath: path, surface: .sidebarRow)
                    },
                    selection: .constant(nil),
                    expandedNodeIDs: $expandedNodeIDs,
                    onSelect: { selection in
                        handleSelect(selection)
                    },
                    onOpenPinned: { _ in },
                    onSetPinned: { path, isPinned in
                        try? store.setPinned(isPinned, path: path)
                    },
                    onCreateNote: { directory in
                        dismiss()
                        onNavigate?(.newDraft(.blank(inDirectory: directory)))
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
                    onRunQuickAction: runQuickAction.map { handler in
                        { resolved in
                            dismiss()
                            handler(resolved)
                        }
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("focused-subtree-tree")
            }
        }
        .background(Color(.secondarySystemBackground).ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("focused-subtree-sheet")
        .onAppear {
            if let focusPath, store.pluginHost.isKnownVirtualOrUnavailablePath(focusPath) {
                store.pluginHost.loadVirtualChildrenIfNeeded(for: focusPath)
            }
        }
        .onChange(of: expandedNodeIDs) { _, updated in
            for id in updated {
                if let virtualPath = WorkspaceSidebarNode.pluginVirtualPath(forNodeID: id) {
                    store.pluginHost.loadVirtualChildrenIfNeeded(for: virtualPath)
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
                do {
                    for path in pathsToDelete where store.exists(path) {
                        try store.softDelete(path)
                    }
                } catch {
                    deleteErrorMessage = error.localizedDescription
                }
            }
        } message: {
            Text("Linked notes will stay in the workspace.")
        }
        .alert("Couldn’t delete note", isPresented: Binding(
            get: { deleteErrorMessage != nil },
            set: { if !$0 { deleteErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deleteErrorMessage ?? "")
        }
    }

    private var headerBar: some View {
        HStack(alignment: .center, spacing: 10) {
            if let iconImage {
                Image(uiImage: iconImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 28, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .accessibilityHidden(true)
            } else if let icon, !icon.isEmpty, WorkspacePath.attachmentKind(for: icon) != .image {
                Text(icon)
                    .font(.title2)
                    .accessibilityHidden(true)
            }

            Text(title)
                .font(.title2.bold())
                .foregroundStyle(Color(.label))
                .lineLimit(2)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("focused-subtree-title")

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color(.secondaryLabel))
                    .frame(width: 30, height: 30)
                    .background(Color(.tertiarySystemFill), in: Circle())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("focused-subtree-close")
        }
        .padding(.leading, 20)
        .padding(.trailing, 10)
        .padding(.top, 16)
        .padding(.bottom, 10)
    }

    private func emptyState(subtree: WorkspaceSidebarTree.FocusedSubtree) -> some View {
        ContentUnavailableView {
            Label("No Subpages", systemImage: "doc.text")
        } description: {
            Text("Pages inside \(title) will appear here.")
        } actions: {
            if let onNavigate, focusPath != nil, !isPluginPath {
                Button("New Subpage") {
                    dismiss()
                    onNavigate(.newDraft(.blank(inDirectory: subtree.childDirectory)))
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.spitiAccent)
                .accessibilityIdentifier("focused-subtree-new-subpage")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func handleSelect(_ selection: WorkspaceSidebarSelection) {
        guard case .note(let selectedPath) = selection else { return }
        dismiss()
        onNavigate?(.file(path: selectedPath, autoFocus: false))
    }
}
