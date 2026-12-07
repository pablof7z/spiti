import SwiftUI

enum WorkspaceSidebarSelection: Hashable {
    case home
    case notesRoot
    case contacts
    case note(path: String)
    case newDraft(directory: String)

    var activeNotePath: String? {
        switch self {
        case .notesRoot:
            return WorkspacePath.rootReadme
        case .note(let path):
            return path
        case .home, .contacts, .newDraft:
            return nil
        }
    }
}

struct WorkspaceSplitView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    @Binding var selection: WorkspaceSidebarSelection?
    @Binding var contactsNavPath: [WorkspaceDestination]
    @Binding var pendingAutoFocusPath: String?
    let onShowSettings: () -> Void
    let onShowSearch: (String?) -> Void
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

    var body: some View {
        let _ = store.revisionTick
        let tree = WorkspaceSidebarTree.build(from: store.index.entries, textForPath: { store.text(for: $0) })

        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar(tree: tree)
                .navigationSplitViewColumnWidth(
                    min: typeSize.isAccessibilitySize ? 280 : 220,
                    ideal: typeSize.isAccessibilitySize ? 320 : 260,
                    max: 400
                )
        } detail: {
            detailPane
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: selection) { _, newValue in
            expandAncestorsIfNeeded(for: newValue, in: tree)
        }
        .onChange(of: store.revisionTick) { _, _ in
            expandAncestorsIfNeeded(for: selection, in: tree)
        }
        .onAppear {
            expandAncestorsIfNeeded(for: selection, in: tree)
        }
    }

    private func sidebar(tree: [WorkspaceSidebarNode]) -> some View {
        WorkspaceSidebarOutlineView(
            tree: tree,
            rootIcon: store.index.iconsByPath[WorkspacePath.rootReadme.lowercased()],
            selection: $selection,
            expandedNodeIDs: $expandedNodeIDs,
            onSelect: { target in
                onSelectHistoryTarget(target)
            },
            onCreateNote: onCreateNote,
            onMoveNode: { sourceNode, destinationDirectory, targetNodeID in
                handleMoveNode(sourceNode, toDirectory: destinationDirectory, expandTargetID: targetNodeID)
            }
        )
        .ignoresSafeArea(edges: .bottom)
        .navigationTitle("Spiti+")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    onShowSearch(nil)
                } label: {
                    Label("Search", systemImage: "magnifyingglass")
                }
                .accessibilityIdentifier("sidebar-search-button")

                Button(action: onShowSettings) {
                    Label("Settings", systemImage: "gearshape")
                }
                .accessibilityIdentifier("sidebar-settings-button")
            }
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        switch selection ?? .home {
        case .home:
            HomeTabView(
                store: store,
                sync: sync,
                showsTopBarUtilities: false,
                onShowSettings: onShowSettings,
                onShowSearch: onShowSearch,
                onJumpToNotes: { onSelectHistoryTarget(.notesRoot) },
                onOpenEntry: onOpenEntry
            )

        case .notesRoot:
            NavigationStack {
                WorkspaceDocumentScreen(
                    path: WorkspacePath.rootReadme,
                    isRoot: true,
                    autoFocus: false,
                    showsBackButton: false,
                    store: store,
                    sync: sync,
                    onNavigate: handleDocumentNavigate,
                    onNavigateBack: onGoBack,
                    onJumpToHierarchy: handleJumpToHierarchy,
                    onOpenTagSearch: { tag in onShowSearch(tag) }
                )
                .id(WorkspacePath.rootReadme)
                .modifier(DetailHistoryToolbarModifier(
                    canGoBack: canGoBack,
                    canGoForward: canGoForward,
                    onGoBack: onGoBack,
                    onGoForward: onGoForward
                ))
            }

        case .contacts:
            ContactsTabView(
                store: store,
                sync: sync,
                navPath: $contactsNavPath,
                onOpenTagSearch: { tag in onShowSearch(tag) }
            )

        case .note(let path):
            NavigationStack {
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
                    onOpenTagSearch: { tag in onShowSearch(tag) }
                )
                .id(path)
                .modifier(DetailHistoryToolbarModifier(
                    canGoBack: canGoBack,
                    canGoForward: canGoForward,
                    onGoBack: onGoBack,
                    onGoForward: onGoForward
                ))
            }

        case .newDraft(let directory):
            NavigationStack {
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
                    onOpenTagSearch: { tag in onShowSearch(tag) },
                    onDraftCommitted: { createdPath in
                        onSelectHistoryTarget(.note(path: createdPath))
                    }
                )
                .id("draft::\(directory)")
                .modifier(DetailHistoryToolbarModifier(
                    canGoBack: canGoBack,
                    canGoForward: canGoForward,
                    onGoBack: onGoBack,
                    onGoForward: onGoForward
                ))
            }
        }
    }

    private func handleJumpToHierarchy(_ target: WorkspaceHierarchyTarget) {
        switch target {
        case .note(let path):
            onOpenEntry(path)
        case .contactsRoot:
            contactsNavPath = []
            onSelectHistoryTarget(.contacts)
        }
    }

    private func handleDocumentNavigate(_ destination: WorkspaceDestination) {
        switch destination {
        case .file(let path, let autoFocus):
            pendingAutoFocusPath = autoFocus ? path : nil
            if WorkspacePath.isCRMPath(path) {
                contactsNavPath = [.file(path: path, autoFocus: autoFocus)]
                onSelectHistoryTarget(.contacts)
            } else if path.caseInsensitiveCompare(WorkspacePath.rootReadme) == .orderedSame {
                onSelectHistoryTarget(.notesRoot)
            } else {
                onSelectHistoryTarget(.note(path: path))
            }
        case .newDraft(let directory):
            onCreateNote(directory)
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
}

private struct DetailHistoryToolbarModifier: ViewModifier {
    let canGoBack: Bool
    let canGoForward: Bool
    let onGoBack: () -> Void
    let onGoForward: () -> Void

    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        content.toolbar {
            ToolbarItemGroup(placement: .topBarLeading) {
                Button(action: onGoBack) {
                    Label("Back", systemImage: "chevron.backward")
                }
                .disabled(!canGoBack)
                .accessibilityIdentifier("mac-history-back")

                Button(action: onGoForward) {
                    Label("Forward", systemImage: "chevron.forward")
                }
                .disabled(!canGoForward)
                .accessibilityIdentifier("mac-history-forward")
            }
        }
        #else
        content
        #endif
    }
}
