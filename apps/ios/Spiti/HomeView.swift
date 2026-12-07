import SwiftUI

enum HomeDestination: Hashable {
    case todos
    case workspace(WorkspaceDestination)
}

struct HomeTabView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    var showsTopBarUtilities: Bool = true
    let onShowSettings: () -> Void
    let onShowSearch: (String?) -> Void
    let onJumpToNotes: () -> Void
    let onOpenEntry: (String) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var navPath: [HomeDestination] = []

    private var deviceLabel: String {
        DevicePlatform.deviceName
    }

    var body: some View {
        let _ = store.revisionTick
        let index = store.index
        let pinned = index.pinnedItems
        let upcoming = index.upcomingDueItems(withinDays: 7).filter { !$0.isPinned }
        let recent = index.recentItems(limit: 25, excludingPinned: true, excludingCRM: true)
        let openTodoCount = index.todos.totalOpenCount

        NavigationStack(path: $navPath) {
            Group {
                if pinned.isEmpty && upcoming.isEmpty && recent.isEmpty && openTodoCount == 0 {
                    ContentUnavailableView {
                        Label("Welcome Home", systemImage: "house")
                    } description: {
                        Text("Recent notes, pinned items, and items due in the next week will appear here.")
                    } actions: {
                        Button("Open Notes", action: onJumpToNotes)
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    List {
                        if store.folderUnavailable || sync.status == .approvalRequired {
                            Section {
                                Label(
                                    store.folderUnavailable
                                        ? "Notes folder unavailable. Reconnect it or choose a folder in Settings."
                                        : "Sharing paused. Unlink this \(deviceLabel) in Settings to join again.",
                                    systemImage: "exclamationmark.triangle.fill"
                                )
                                .font(.footnote)
                                .foregroundStyle(.primary)
                                .accessibilityIdentifier("sync-status")
                            }
                        }

                        Section {
                            NavigationLink(value: HomeDestination.todos) {
                                if typeSize.isAccessibilitySize {
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 10) {
                                            Image(systemName: "checklist")
                                                .font(.body.weight(.medium))
                                                .foregroundStyle(Color.spitiAccent)
                                                .accessibilityHidden(true)

                                            Text("Todos")
                                                .font(.body.weight(.medium))
                                                .foregroundStyle(.primary)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                        Text("\(openTodoCount) open")
                                            .font(.subheadline)
                                            .foregroundStyle(HighContrastTint.secondaryText)
                                    }
                                    .padding(.vertical, 2)
                                } else {
                                    HStack(spacing: 12) {
                                        Image(systemName: "checklist")
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(Color.spitiAccent)
                                            .accessibilityHidden(true)

                                        Text("Todos")
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .fixedSize(horizontal: false, vertical: true)

                                        Spacer(minLength: 8)

                                        Text("\(openTodoCount)")
                                            .font(.subheadline)
                                            .foregroundStyle(HighContrastTint.secondaryText)
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                            .accessibilityLabel("Todos")
                            .accessibilityValue("\(openTodoCount) open")
                            .accessibilityHint("Opens all unchecked items grouped by page")
                            .accessibilityIdentifier("home-view-todos")
                        } header: {
                            Text("Views")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(HighContrastTint.secondaryText)
                        }

                        if !pinned.isEmpty {
                            Section {
                                ForEach(pinned) { entry in
                                    Button {
                                        onOpenEntry(entry.path)
                                    } label: {
                                        WorkspaceEntryRow(entry: entry, showRelativeDate: false)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("home-pinned-\(entry.path)")
                                }
                            } header: {
                                Text("Pinned")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(HighContrastTint.secondaryText)
                            }
                        }

                        if !upcoming.isEmpty {
                            Section {
                                ForEach(upcoming) { entry in
                                    Button {
                                        onOpenEntry(entry.path)
                                    } label: {
                                        WorkspaceEntryRow(entry: entry, showRelativeDate: false, showsDueBadge: true)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("home-due-\(entry.path)")
                                }
                            } header: {
                                Text("Due This Week")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(HighContrastTint.secondaryText)
                            }
                        }

                        if !recent.isEmpty {
                            Section {
                                ForEach(recent) { entry in
                                    Button {
                                        onOpenEntry(entry.path)
                                    } label: {
                                        WorkspaceEntryRow(entry: entry)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("home-recent-\(entry.path)")
                                }
                            } header: {
                                Text("Recently Modified")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(HighContrastTint.secondaryText)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Home")
            .navigationDestination(for: HomeDestination.self) { destination in
                switch destination {
                case .todos:
                    TodosView(
                        store: store,
                        sync: sync,
                        onOpenPage: { path in
                            navPath.append(.workspace(.file(path: path, autoFocus: false)))
                        },
                        onJumpToNotes: onJumpToNotes
                    )
                case .workspace(let workspaceDestination):
                    WorkspaceDestinationRouter(
                        destination: workspaceDestination,
                        store: store,
                        sync: sync,
                        onNavigate: { navPath.append(.workspace($0)) },
                        onNavigateBack: {
                            if !navPath.isEmpty { navPath.removeLast() }
                        },
                        onReplaceTop: { replacement in
                            if !navPath.isEmpty {
                                navPath[navPath.count - 1] = .workspace(replacement)
                            } else {
                                navPath.append(.workspace(replacement))
                            }
                        },
                        onJumpToHierarchy: { target in
                            switch target {
                            case .note(let path):
                                navPath.append(.workspace(.file(path: path, autoFocus: false)))
                            case .contactsRoot:
                                onOpenEntry("\(WorkspacePath.crmDirectory)/README.md")
                            }
                        },
                        onOpenTagSearch: { tag in onShowSearch(tag) }
                    )
                }
            }
            .toolbar {
                if showsTopBarUtilities {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button {
                            onShowSearch(nil)
                        } label: {
                            Label("Search", systemImage: "magnifyingglass")
                        }
                        .keyboardShortcut("f", modifiers: .command)
                        .accessibilityIdentifier("home-search-button")

                        Button(action: onShowSettings) {
                            Label("Settings", systemImage: "gearshape")
                        }
                        .keyboardShortcut(",", modifiers: .command)
                        .accessibilityIdentifier("home-settings-button")
                    }
                }
            }
        }
    }
}
