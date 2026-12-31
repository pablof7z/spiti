import SpitiCaptureKit
import SwiftUI
import SpitiCore

/// Bridges host-level workspace tree loading and App Group snapshot publishing into `QuickCaptureSettingsView`.
struct QuickCaptureSettingsHost {
    let loadStore: (WorkspaceLocation) async -> WorkspaceStore?
    let onChanged: () -> Void

    @MainActor
    static func make(pool: WorkspacePool) -> Self {
        Self(
            loadStore: { (try? await pool.openSession(for: $0))?.store },
            onChanged: { CaptureIndexPublisher.publish(from: pool) }
        )
    }
}

/// Configures the default Quick Share destination by reusing `WorkspaceSidebarOutlineView`
/// (`.pathMultiPicker` with single-selection semantics) rather than a custom path picker.
struct QuickCaptureSettingsView: View {
    let store: WorkspaceStore
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation?
    @ObservedObject var preferences: QuickCapturePreferences
    var host: QuickCaptureSettingsHost? = nil

    @State private var selectedWorkspaceID: CaptureWorkspaceID?
    @State private var selectedLogicalPath: String
    @State private var activeTreeStore: WorkspaceStore?
    @State private var isLoadingWorkspaceTree = false
    @State private var searchText = ""
    @State private var expandedTreeNodeIDs: Set<String> = []
    @State private var dummySelection: WorkspaceSidebarSelection?

    init(
        store: WorkspaceStore,
        joinedGroups: [JoinedGroupEntry],
        activeGroupLocation: WorkspaceLocation?,
        preferences: QuickCapturePreferences,
        host: QuickCaptureSettingsHost? = nil
    ) {
        self.store = store
        self.joinedGroups = joinedGroups
        self.activeGroupLocation = activeGroupLocation
        self.preferences = preferences
        self.host = host

        let initialWorkspaceID: CaptureWorkspaceID?
        if let saved = preferences.defaultDestination?.workspaceID {
            initialWorkspaceID = saved
        } else if let active = activeGroupLocation {
            initialWorkspaceID = CaptureWorkspaceID(rawValue: active.storageIdentifier)
        } else if let first = joinedGroups.first(where: { !$0.location.isLocalFolder }) {
            initialWorkspaceID = CaptureWorkspaceID(rawValue: first.location.storageIdentifier)
        } else {
            initialWorkspaceID = nil
        }
        _selectedWorkspaceID = State(initialValue: initialWorkspaceID)
        _selectedLogicalPath = State(initialValue: preferences.defaultDestination?.logicalFolderPath ?? "/")
    }

    private var availableWorkspaces: [(id: CaptureWorkspaceID, location: WorkspaceLocation, name: String)] {
        let synced = joinedGroups.filter { !$0.location.isLocalFolder }
        if !synced.isEmpty {
            return synced.map {
                (CaptureWorkspaceID(rawValue: $0.location.storageIdentifier), $0.location, $0.name)
            }
        }
        if let active = activeGroupLocation {
            return [(CaptureWorkspaceID(rawValue: active.storageIdentifier), active, store.groupName ?? "Personal")]
        }
        return []
    }

    private var displayedStore: WorkspaceStore {
        activeTreeStore ?? store
    }

    private var selectedFilterPaths: Set<String> {
        let canonical = CanonicalLogicalPath(selectedLogicalPath)
        return canonical.isRoot ? [] : [canonical.authoredPath]
    }

    var body: some View {
        let filtered = WorkspaceSidebarTree.filtered(displayedStore.sidebarTree, matching: searchText)
        let effectiveExpanded = searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? expandedTreeNodeIDs
            : expandedTreeNodeIDs.union(filtered.expandedIDs)

        VStack(spacing: 0) {
            VStack(spacing: 10) {
                if availableWorkspaces.count > 1 {
                    HStack {
                        Text("Workspace")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("Workspace", selection: Binding(
                            get: { selectedWorkspaceID ?? availableWorkspaces[0].id },
                            set: { newID in
                                selectedWorkspaceID = newID
                                selectedLogicalPath = "/"
                                commitSelection()
                            }
                        )) {
                            ForEach(availableWorkspaces, id: \.id) { workspace in
                                Text(workspace.name).tag(workspace.id)
                            }
                        }
                        .labelsHidden()
                        .accessibilityIdentifier("quick-capture-workspace-picker")
                    }
                }

                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search folders & notes", text: $searchText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("quick-capture-search-field")
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))

                HStack(spacing: 8) {
                    Label(
                        selectedLogicalPath == "/" ? "Workspace Root (/)" : selectedLogicalPath,
                        systemImage: selectedLogicalPath == "/" ? "house" : "folder"
                    )
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("quick-capture-selected-path")
                    Spacer(minLength: 4)
                    if selectedLogicalPath != "/" {
                        Button("Use Root") {
                            selectedLogicalPath = "/"
                            commitSelection()
                        }
                        .font(.footnote)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if isLoadingWorkspaceTree {
                ProgressView("Loading folders…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filtered.nodes.isEmpty {
                ContentUnavailableView(
                    "No Matching Folders",
                    systemImage: "folder",
                    description: Text("Try a different search term.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                WorkspaceSidebarOutlineView(
                    mode: .pathMultiPicker,
                    tree: filtered.nodes,
                    pinnedItems: [],
                    assetRevisionTick: displayedStore.assetRevisionTick,
                    unseenPaths: [],
                    hasUnseenContacts: false,
                    folderIconImage: { displayedStore.folderIconImage(forDirectory: $0) },
                    noteIconImage: { displayedStore.noteIconImage(forPath: $0, frontmatterIcon: $1) },
                    selection: $dummySelection,
                    expandedNodeIDs: Binding(
                        get: { effectiveExpanded },
                        set: { expandedTreeNodeIDs = $0 }
                    ),
                    selectedFilterPaths: selectedFilterPaths,
                    onToggleFilterPath: { canonicalPath in
                        let normalized = CanonicalLogicalPath(canonicalPath).authoredPath
                        if CanonicalLogicalPath(selectedLogicalPath) == CanonicalLogicalPath(normalized) {
                            selectedLogicalPath = "/"
                        } else {
                            selectedLogicalPath = normalized
                        }
                        commitSelection()
                    },
                    onSelect: { _ in },
                    onOpenPinned: { _ in },
                    onSetPinned: { _, _ in },
                    onCreateNote: { _ in },
                    onDeleteNotes: { _ in },
                    onMoveNode: { _, _, _ in }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("quick-capture-path-tree")
            }
        }
        .background(Color(uiColor: .systemBackground))
        .navigationTitle("Quick Share")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: selectedWorkspaceID) {
            await loadSelectedWorkspaceStore()
        }
        .onAppear {
            expandAncestorsForSelection()
        }
    }

    private func loadSelectedWorkspaceStore() async {
        guard let selectedWorkspaceID else {
            activeTreeStore = store
            expandAncestorsForSelection()
            return
        }
        if activeGroupLocation?.storageIdentifier == selectedWorkspaceID.rawValue {
            activeTreeStore = store
            expandAncestorsForSelection()
            return
        }
        guard let targetLocation = availableWorkspaces.first(where: { $0.id == selectedWorkspaceID })?.location,
              let loader = host?.loadStore else {
            activeTreeStore = store
            expandAncestorsForSelection()
            return
        }
        isLoadingWorkspaceTree = true
        let loaded = await loader(targetLocation)
        activeTreeStore = loaded ?? store
        isLoadingWorkspaceTree = false
        expandAncestorsForSelection()
    }

    private func expandAncestorsForSelection() {
        let selected = selectedFilterPaths
        guard !selected.isEmpty else { return }
        expandedTreeNodeIDs.formUnion(
            WorkspaceSidebarTree.ancestorIDs(forFilterPaths: selected, in: displayedStore.sidebarTree)
        )
    }

    private func commitSelection() {
        let normalized = CanonicalLogicalPath(selectedLogicalPath).authoredPath
        if selectedLogicalPath != normalized {
            selectedLogicalPath = normalized
        }
        guard let workspaceID = selectedWorkspaceID ?? availableWorkspaces.first?.id else {
            return
        }
        preferences.defaultDestination = CaptureDestination(
            workspaceID: workspaceID,
            logicalFolderPath: normalized
        )
        host?.onChanged()
    }
}
