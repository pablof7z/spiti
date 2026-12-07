import SwiftUI

struct HomeTabView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    var showsTopBarUtilities: Bool = true
    let onShowSettings: () -> Void
    let onShowSearch: (String?) -> Void
    let onJumpToNotes: () -> Void
    let onOpenEntry: (String) -> Void

    private var deviceLabel: String {
        DevicePlatform.deviceName
    }

    var body: some View {
        let _ = store.revisionTick
        let index = store.index
        let upcoming = index.upcomingDueItems(withinDays: 7)
        let recent = index.recentItems(limit: 25)

        NavigationStack {
            Group {
                if upcoming.isEmpty && recent.isEmpty {
                    ContentUnavailableView {
                        Label("Welcome Home", systemImage: "house")
                    } description: {
                        Text("Recent notes, contacts, and items due in the next week will appear here.")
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
                                    .foregroundStyle(HighContrastTint.secondaryText)
                            }
                        }

                        Section {
                            ForEach(recent) { entry in
                                Button {
                                    onOpenEntry(entry.path)
                                } label: {
                                    WorkspaceEntryRow(entry: entry, showRelativeDate: true, showsDueBadge: true)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("home-recent-\(entry.path)")
                            }
                        } header: {
                            Text("Recently Modified")
                                .foregroundStyle(HighContrastTint.secondaryText)
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Home")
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
