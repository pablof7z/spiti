import SwiftUI

enum WorkspaceSidebarSelection: Hashable {
    case home
    case contacts
    case search
    case note(path: String)
    case newDraft(directory: String)

    var activeNotePath: String? {
        switch self {
        case .home:
            return WorkspacePath.rootReadme
        case .note(let path):
            return path
        case .contacts, .search, .newDraft:
            return nil
        }
    }
}

struct WorkspaceSplitView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    @Binding var selection: WorkspaceSidebarSelection?
    @Binding var detailNavPath: [WorkspaceDestination]
    @Binding var contactsNavPath: [WorkspaceDestination]
    @Binding var pendingAutoFocusPath: String?
    @Binding var searchQuery: String
    @Binding var searchSelectedTag: String?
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
            detailNavPath = []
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
            pinnedItems: store.index.pinnedItems,
            rootIcon: store.index.iconsByPath[WorkspacePath.rootReadme.lowercased()],
            selection: $selection,
            expandedNodeIDs: $expandedNodeIDs,
            onSelect: { target in
                onSelectHistoryTarget(target)
            },
            onOpenPinned: { entry in
                onOpenEntry(entry.path)
            },
            onSetPinned: { path, isPinned in
                if let updated = try? NoteDocument(store.text(for: path)).settingPinned(isPinned) {
                    store.edit(path, text: updated)
                }
            },
            onCreateNote: onCreateNote,
            onMoveNode: { sourceNode, destinationDirectory, targetNodeID in
                handleMoveNode(sourceNode, toDirectory: destinationDirectory, expandTargetID: targetNodeID)
            }
        )
        .ignoresSafeArea(edges: .bottom)
        .navigationTitle("Spiti+")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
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
            NavigationStack(path: $detailNavPath) {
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
                    onOpenTagSearch: { tag in onShowSearch(tag, false) }
                )
                .id(WorkspacePath.rootReadme)
                .modifier(DetailHistoryToolbarModifier(
                    canGoBack: canGoBack,
                    canGoForward: canGoForward,
                    onGoBack: onGoBack,
                    onGoForward: onGoForward
                ))
                .navigationDestination(for: WorkspaceDestination.self) { destination in
                    detailDestinationRouter(for: destination)
                }
            }

        case .contacts:
            ContactsTabView(
                store: store,
                sync: sync,
                navPath: $contactsNavPath,
                onOpenTagSearch: { tag in onShowSearch(tag, false) }
            )

        case .search:
            NavigationStack(path: $detailNavPath) {
                WorkspaceSearchView(
                    store: store,
                    query: $searchQuery,
                    selectedTag: $searchSelectedTag,
                    pendingFocus: $pendingSearchFocus,
                    usesBottomSearchTabPlacement: false,
                    onSelectPath: onOpenEntry,
                    onOpenTodos: {
                        detailNavPath.append(.todos(.unfiltered))
                    }
                )
                .modifier(DetailHistoryToolbarModifier(
                    canGoBack: canGoBack,
                    canGoForward: canGoForward,
                    onGoBack: onGoBack,
                    onGoForward: onGoForward
                ))
                .navigationDestination(for: WorkspaceDestination.self) { destination in
                    detailDestinationRouter(for: destination)
                }
            }

        case .note(let path):
            NavigationStack(path: $detailNavPath) {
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
                    onOpenTagSearch: { tag in onShowSearch(tag, false) }
                )
                .id(path)
                .modifier(DetailHistoryToolbarModifier(
                    canGoBack: canGoBack,
                    canGoForward: canGoForward,
                    onGoBack: onGoBack,
                    onGoForward: onGoForward
                ))
                .navigationDestination(for: WorkspaceDestination.self) { destination in
                    detailDestinationRouter(for: destination)
                }
            }

        case .newDraft(let directory):
            NavigationStack(path: $detailNavPath) {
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
                    onOpenTagSearch: { tag in onShowSearch(tag, false) },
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
                .navigationDestination(for: WorkspaceDestination.self) { destination in
                    detailDestinationRouter(for: destination)
                }
            }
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
            onReplaceTop: { replacement in
                if !detailNavPath.isEmpty {
                    detailNavPath[detailNavPath.count - 1] = replacement
                } else {
                    detailNavPath.append(replacement)
                }
            },
            onJumpToHierarchy: handleJumpToHierarchy,
            onOpenTagSearch: { tag in onShowSearch(tag, false) },
            onJumpToHome: {
                detailNavPath = []
                onSelectHistoryTarget(.home)
            }
        )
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
                onSelectHistoryTarget(.home)
            } else {
                onSelectHistoryTarget(.note(path: path))
            }
        case .newDraft(let directory):
            onCreateNote(directory)
        case .todos(let launch):
            detailNavPath.append(.todos(launch))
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
