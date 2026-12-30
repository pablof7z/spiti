import NotesPeer
import SpitiCaptureKit
import SpitiPluginKit
import SwiftUI

enum SettingsDestinationScope: Equatable {
    case app
    case workspace
    case workspacePlugin(String)
}

enum SettingsDestination: Hashable {
    case profile
    case editor
    case quickCapture // iOS only
    case groups
    case storage // Mac Catalyst only
    case hooks // Mac Catalyst only
    case browser // Mac Catalyst only
    case nostr
    case plugin(String)
    case advanced

    var scope: SettingsDestinationScope {
        switch self {
        case .groups:
            return .workspace
        case .plugin(let id):
            return .workspacePlugin(id)
        case .profile, .editor, .quickCapture, .storage, .hooks, .browser, .nostr, .advanced:
            return .app
        }
    }
}

enum SettingsRowPresentation {
    case profile(name: String, subtitle: String, avatarData: Data?)
    case icon(
        systemImage: String,
        color: Color,
        title: String,
        trailingDetail: String? = nil,
        stacksDetailAtAccessibilitySize: Bool = false
    )
}

struct SettingsRowDescriptor: Identifiable {
    let destination: SettingsDestination
    let accessibilityIdentifier: String
    let presentation: SettingsRowPresentation

    var id: SettingsDestination { destination }
}

struct SettingsSectionDescriptor: Identifiable {
    let id: String
    let rows: [SettingsRowDescriptor]
}

enum SettingsCatalog {
    static func defaultSelection(sharingEnabled: Bool) -> SettingsDestination {
        sharingEnabled ? .groups : .editor
    }

    static func sections(
        sharingEnabled: Bool,
        isMac: Bool,
        displayName: String,
        avatarData: Data?,
        activeGroupName: String,
        pluginEntries: [PluginAppSettingsEntry]
    ) -> [SettingsSectionDescriptor] {
        let profileSection = SettingsSectionDescriptor(
            id: "profile",
            rows: [
                SettingsRowDescriptor(
                    destination: .profile,
                    accessibilityIdentifier: "settings-profile-row",
                    presentation: .profile(
                        name: displayName,
                        subtitle: sharingEnabled ? "Name, Avatar & Devices" : "Name & Avatar",
                        avatarData: avatarData
                    )
                ),
            ]
        )

        var generalRows: [SettingsRowDescriptor] = []

        if sharingEnabled {
            generalRows.append(
                SettingsRowDescriptor(
                    destination: .groups,
                    accessibilityIdentifier: "settings-groups-row",
                    presentation: .icon(
                        systemImage: "house.fill",
                        color: Color(.secondaryLabel),
                        title: "Workspaces",
                        trailingDetail: activeGroupName,
                        stacksDetailAtAccessibilitySize: true
                    )
                )
            )
        }

        generalRows.append(
            SettingsRowDescriptor(
                destination: .editor,
                accessibilityIdentifier: "settings-editor-row",
                presentation: .icon(
                    systemImage: "square.and.pencil",
                    color: .purple,
                    title: "Editor"
                )
            )
        )

        if !isMac {
            generalRows.append(
                SettingsRowDescriptor(
                    destination: .quickCapture,
                    accessibilityIdentifier: "settings-quick-capture-row",
                    presentation: .icon(
                        systemImage: "square.and.arrow.down.on.square",
                        color: .teal,
                        title: "Quick Share"
                    )
                )
            )
        }

        if isMac {
            generalRows.append(
                SettingsRowDescriptor(
                    destination: .storage,
                    accessibilityIdentifier: "settings-storage-row",
                    presentation: .icon(
                        systemImage: "folder.fill",
                        color: .orange,
                        title: "Storage"
                    )
                )
            )
            generalRows.append(
                SettingsRowDescriptor(
                    destination: .hooks,
                    accessibilityIdentifier: "settings-hooks-row",
                    presentation: .icon(
                        systemImage: "bolt.horizontal.fill",
                        color: .teal,
                        title: "Hooks"
                    )
                )
            )
            generalRows.append(
                SettingsRowDescriptor(
                    destination: .browser,
                    accessibilityIdentifier: "settings-browser-row",
                    presentation: .icon(
                        systemImage: "globe",
                        color: .blue,
                        title: "Browser"
                    )
                )
            )
        }

        generalRows.append(
            SettingsRowDescriptor(
                destination: .nostr,
                accessibilityIdentifier: "settings-nostr-row",
                presentation: .icon(
                    systemImage: "key.fill",
                    color: .purple,
                    title: "Nostr"
                )
            )
        )

        for entry in pluginEntries {
            generalRows.append(
                SettingsRowDescriptor(
                    destination: .plugin(entry.id),
                    accessibilityIdentifier: "settings-plugin-\(entry.id)-row",
                    presentation: .icon(
                        systemImage: entry.systemImage,
                        color: entry.badgeTint,
                        title: entry.title
                    )
                )
            )
        }

        generalRows.append(
            SettingsRowDescriptor(
                destination: .advanced,
                accessibilityIdentifier: "settings-advanced-row",
                presentation: .icon(
                    systemImage: "gearshape.2.fill",
                    color: Color(.secondaryLabel),
                    title: "Advanced"
                )
            )
        )

        return [
            profileSection,
            SettingsSectionDescriptor(id: "general", rows: generalRows),
        ]
    }
}

struct SettingsView: View {
    let store: WorkspaceStore
    let sync: WorkspaceSyncCoordinator
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation?
    var changeFolder: ((URL?) throws -> Void)? = nil
    let switchGroup: (JoinedGroupEntry) async throws -> Void
    let createGroup: (String, String) async throws -> Void
    let joinGroup: (NotesInvite) async throws -> Void
    let leaveGroup: (JoinedGroupEntry) async throws -> Void
    var quickCaptureHost: QuickCaptureSettingsHost? = nil
    let pairingCoordinator: DevicePairingCoordinator
    let acceptPairingLink: (DevicePairingLink) async throws -> Int
    var promoteLocalWorkspace: ((String, String) async throws -> Void)? = nil
    var openLocalFolder: (() -> Void)? = nil

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.dismiss) private var dismiss
    @State private var selection: SettingsDestination?
    @State private var detailNavPath = NavigationPath()

    private var usesSplitLayout: Bool {
        DevicePlatform.isMac || horizontalSizeClass == .regular
    }

    private var effectiveDisplayName: String {
        let local = store.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !local.isEmpty { return local }
        let rosterName = store.roster?.currentMember?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return rosterName.isEmpty ? "Set Your Name" : rosterName
    }

    private var activeGroupName: String {
        if let name = store.groupName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let active = joinedGroups.first(where: { $0.location == activeGroupLocation }) {
            return active.name
        }
        return "Workspace"
    }

    var body: some View {
        let pluginEntries = store.pluginHost.appSettingsEntries()
        let pluginEntriesByID = Dictionary(
            pluginEntries.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let sections = SettingsCatalog.sections(
            sharingEnabled: sync.sharingEnabled,
            isMac: DevicePlatform.isMac,
            displayName: effectiveDisplayName,
            avatarData: store.avatarData,
            activeGroupName: activeGroupName,
            pluginEntries: pluginEntries
        )

        Group {
            if usesSplitLayout {
                splitBody(sections: sections, pluginEntriesByID: pluginEntriesByID)
            } else {
                compactBody(sections: sections, pluginEntriesByID: pluginEntriesByID)
            }
        }
        .onAppear {
            MainThreadHitchWatchdog.shared.recordBreadcrumb(
                category: "settings",
                detail: "Opened Settings"
            )
        }
    }

    // MARK: - Mac & iPad Split (System Settings Style)

    private func splitBody(
        sections: [SettingsSectionDescriptor],
        pluginEntriesByID: [String: PluginAppSettingsEntry]
    ) -> some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(sections) { section in
                    Section {
                        ForEach(section.rows) { row in
                            NavigationLink(value: row.destination) {
                                splitRowLabel(for: row.presentation)
                            }
                            .settingsSidebarRowInsets()
                            .accessibilityIdentifier(row.accessibilityIdentifier)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .settingsSidebarRowHeight()
            .tint(Color(.secondarySystemFill))
            .toolbar(removing: .sidebarToggle)
            .navigationSplitViewColumnWidth(min: 220, ideal: 240, max: 280)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
        } detail: {
            NavigationStack(path: $detailNavPath) {
                destinationView(
                    selection ?? SettingsCatalog.defaultSelection(sharingEnabled: sync.sharingEnabled),
                    pluginEntriesByID: pluginEntriesByID
                )
                .toolbar {
                    if !DevicePlatform.isMac {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                dismiss()
                            } label: {
                                Label("Close", systemImage: "xmark")
                            }
                            .accessibilityLabel("Close")
                            .accessibilityIdentifier("settings-done-button")
                        }
                    }
                }
            }
        }
        .onChange(of: selection) { _, _ in
            detailNavPath = NavigationPath()
        }
    }

    // MARK: - iPhone Compact Sheet

    private func compactBody(
        sections: [SettingsSectionDescriptor],
        pluginEntriesByID: [String: PluginAppSettingsEntry]
    ) -> some View {
        NavigationStack {
            List {
                ForEach(sections) { section in
                    Section {
                        ForEach(section.rows) { row in
                            NavigationLink(value: row.destination) {
                                compactRowLabel(for: row.presentation)
                            }
                            .accessibilityIdentifier(row.accessibilityIdentifier)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationDestination(for: SettingsDestination.self) { destination in
                destinationView(destination, pluginEntriesByID: pluginEntriesByID)
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Label("Close", systemImage: "xmark")
                    }
                    .accessibilityLabel("Close")
                    .accessibilityIdentifier("settings-done-button")
                }
            }
        }
    }

    // MARK: - Row Presentations

    @ViewBuilder
    private func splitRowLabel(for presentation: SettingsRowPresentation) -> some View {
        switch presentation {
        case .profile(let name, let subtitle, let avatarData):
            HStack(spacing: SettingsSidebarMetrics.rowSpacing) {
                MemberAvatarView(name: name, avatarData: avatarData, size: 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name)
                        .font(.headline)
                        .foregroundStyle(Color(.label))
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            }
            .padding(.vertical, 3)

        case .icon(let systemImage, let color, let title, let trailingDetail, _):
            HStack(spacing: SettingsSidebarMetrics.rowSpacing) {
                SettingsIconBadge(
                    systemImage: systemImage,
                    color: color,
                    size: SettingsSidebarMetrics.iconBadgeSize
                )
                Text(title)
                    .foregroundStyle(Color(.label))
                if let trailingDetail {
                    Spacer(minLength: 8)
                    Text(trailingDetail)
                        .font(.subheadline)
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .lineLimit(1)
                }
            }
        }
    }

    @ViewBuilder
    private func compactRowLabel(for presentation: SettingsRowPresentation) -> some View {
        switch presentation {
        case .profile(let name, let subtitle, let avatarData):
            HStack(spacing: 14) {
                MemberAvatarView(name: name, avatarData: avatarData, size: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
                .padding(.vertical, 2)
            }

        case .icon(let systemImage, let color, let title, let trailingDetail, let stacksDetailAtAccessibilitySize):
            HStack(spacing: 12) {
                SettingsIconBadge(systemImage: systemImage, color: color)
                if let trailingDetail {
                    if stacksDetailAtAccessibilitySize && dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                                .font(.body)
                                .foregroundStyle(.primary)
                            Text(trailingDetail)
                                .font(.body)
                                .foregroundStyle(HighContrastTint.secondaryText)
                        }
                        .padding(.vertical, 2)
                    } else {
                        Text(title)
                            .font(.body)
                            .foregroundStyle(.primary)
                            .padding(.vertical, 2)
                        Spacer(minLength: 8)
                        Text(trailingDetail)
                            .font(.body)
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                } else {
                    Text(title)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .padding(.vertical, 2)
                }
            }
        }
    }

    // MARK: - Single Destination Router

    @ViewBuilder
    private func destinationView(
        _ destination: SettingsDestination,
        pluginEntriesByID: [String: PluginAppSettingsEntry]
    ) -> some View {
        switch destination.scope {
        case .app:
            rawDestinationView(destination, pluginEntriesByID: pluginEntriesByID)
        case .workspace:
            rawDestinationView(destination, pluginEntriesByID: pluginEntriesByID)
                .id(store.groupID)
        case .workspacePlugin(let id):
            rawDestinationView(destination, pluginEntriesByID: pluginEntriesByID)
                .id("\(store.groupID):\(id)")
        }
    }

    @ViewBuilder
    private func rawDestinationView(
        _ destination: SettingsDestination,
        pluginEntriesByID: [String: PluginAppSettingsEntry]
    ) -> some View {
        switch destination {
        case .profile:
            ProfileSettingsView(
                store: store,
                sync: sync,
                joinedGroups: joinedGroups,
                activeGroupLocation: activeGroupLocation,
                pairingCoordinator: pairingCoordinator,
                acceptPairingLink: acceptPairingLink
            )
        case .editor:
            EditorSettingsView(store: store, sync: sync, preferences: .shared, keymap: .shared)
        case .quickCapture:
            QuickCaptureSettingsView(
                store: store,
                joinedGroups: joinedGroups,
                activeGroupLocation: activeGroupLocation,
                preferences: .shared,
                host: quickCaptureHost
            )
        case .groups:
            GroupsListView(
                store: store,
                sync: sync,
                joinedGroups: joinedGroups,
                activeGroupLocation: activeGroupLocation,
                switchGroup: switchGroup,
                createGroup: createGroup,
                joinGroup: joinGroup,
                leaveGroup: leaveGroup,
                promoteLocalWorkspace: promoteLocalWorkspace,
                openLocalFolder: openLocalFolder
            )
        case .storage:
            #if targetEnvironment(macCatalyst)
            if let changeFolder {
                StorageSettingsView(store: store, changeFolder: changeFolder)
            } else {
                EmptyView()
            }
            #else
            EmptyView()
            #endif
        case .hooks:
            #if targetEnvironment(macCatalyst)
            MacHooksSettingsView(
                defaultGroup: activeGroupName,
                pluginHost: store.pluginHost
            )
            #else
            EmptyView()
            #endif
        case .browser:
            #if targetEnvironment(macCatalyst)
            BrowserSettingsView()
            #else
            EmptyView()
            #endif
        case .nostr:
            NostrSettingsView(localStore: store.pluginHost.localStore)
        case .plugin(let pluginID):
            if let entry = pluginEntriesByID[pluginID] {
                entry.content
            } else {
                ContentUnavailableView("Unavailable", systemImage: "gearshape")
            }
        case .advanced:
            AdvancedSettingsView()
        }
    }
}
