import AVFoundation
import NotesPeer
import PhotosUI
import SpitiCaptureKit
import SpitiPluginKit
import SwiftUI
import UniformTypeIdentifiers

enum AvatarInitials {
    static func from(_ name: String) -> String {
        let tokens = name
            .split(whereSeparator: \.isWhitespace)
            .map { token in
                String(token.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
            }
            .filter { !$0.isEmpty }
        guard let first = tokens.first?.first else { return "?" }
        if tokens.count >= 2, let last = tokens.last?.first {
            return String([first, last]).uppercased()
        }
        return String(first).uppercased()
    }
}

enum SettingsDestination: Hashable {
    case profile
    case editor
    case quickCapture // iOS only
    case groups
    case storage // Mac Catalyst only
    case hooks // Mac Catalyst only
    case nostr
    case plugin(String)
    case advanced
}

struct SettingsView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation?
    let changeFolder: (URL?) throws -> Void
    let switchGroup: (JoinedGroupEntry) async throws -> Void
    let createGroup: (String, String) async throws -> Void
    let joinGroup: (NotesInvite) async throws -> Void
    let leaveGroup: (JoinedGroupEntry) async throws -> Void
    var onQuickCaptureSettingsChanged: (() -> Void)? = nil
    let pairingCoordinator: DevicePairingCoordinator
    let acceptPairingLink: (DevicePairingLink) async throws -> Int
    var promoteLocalWorkspace: ((String, String) async throws -> Void)? = nil
    var openLocalFolder: (() -> Void)? = nil

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.dismiss) private var dismiss
    @State private var selection: SettingsDestination?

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
        Group {
            if usesSplitLayout {
                splitBody
            } else {
                compactBody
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

    private var splitBody: some View {
        NavigationSplitView {
            List(selection: $selection) {
                Section {
                    NavigationLink(value: SettingsDestination.profile) {
                        HStack(spacing: SettingsSidebarMetrics.rowSpacing) {
                            MemberAvatarView(
                                name: effectiveDisplayName,
                                avatarData: store.avatarData,
                                size: 38
                            )
                            VStack(alignment: .leading, spacing: 1) {
                                Text(effectiveDisplayName)
                                    .font(.headline)
                                    .foregroundStyle(Color(.label))
                                    .lineLimit(1)
                                Text(sync.sharingEnabled ? "Name, Avatar & Devices" : "Name & Avatar")
                                    .font(.caption)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                    .settingsSidebarRowInsets()
                    .accessibilityIdentifier("settings-profile-row")
                }

                Section {
                    if sync.sharingEnabled {
                        NavigationLink(value: SettingsDestination.groups) {
                            HStack(spacing: SettingsSidebarMetrics.rowSpacing) {
                                SettingsIconBadge(
                                    systemImage: "house.fill",
                                    color: Color(.secondaryLabel),
                                    size: SettingsSidebarMetrics.iconBadgeSize
                                )
                                Text("Workspaces")
                                    .foregroundStyle(Color(.label))
                                Spacer(minLength: 8)
                                Text(activeGroupName)
                                    .font(.subheadline)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                                    .lineLimit(1)
                            }
                        }
                        .settingsSidebarRowInsets()
                        .accessibilityIdentifier("settings-groups-row")
                    }

                    NavigationLink(value: SettingsDestination.editor) {
                        HStack(spacing: SettingsSidebarMetrics.rowSpacing) {
                            SettingsIconBadge(
                                systemImage: "square.and.pencil",
                                color: .purple,
                                size: SettingsSidebarMetrics.iconBadgeSize
                            )
                            Text("Editor")
                                .foregroundStyle(Color(.label))
                        }
                    }
                    .settingsSidebarRowInsets()
                    .accessibilityIdentifier("settings-editor-row")

                    if !DevicePlatform.isMac {
                        NavigationLink(value: SettingsDestination.quickCapture) {
                            HStack(spacing: SettingsSidebarMetrics.rowSpacing) {
                                SettingsIconBadge(
                                    systemImage: "square.and.arrow.down.on.square",
                                    color: .teal,
                                    size: SettingsSidebarMetrics.iconBadgeSize
                                )
                                Text("Quick Share")
                                    .foregroundStyle(Color(.label))
                            }
                        }
                        .settingsSidebarRowInsets()
                        .accessibilityIdentifier("settings-quick-capture-row")
                    }

                    if DevicePlatform.isMac {
                        NavigationLink(value: SettingsDestination.storage) {
                            HStack(spacing: SettingsSidebarMetrics.rowSpacing) {
                                SettingsIconBadge(
                                    systemImage: "folder.fill",
                                    color: .orange,
                                    size: SettingsSidebarMetrics.iconBadgeSize
                                )
                                Text("Storage")
                                    .foregroundStyle(Color(.label))
                            }
                        }
                        .settingsSidebarRowInsets()
                        .accessibilityIdentifier("settings-storage-row")

                        NavigationLink(value: SettingsDestination.hooks) {
                            HStack(spacing: SettingsSidebarMetrics.rowSpacing) {
                                SettingsIconBadge(
                                    systemImage: "bolt.horizontal.fill",
                                    color: .teal,
                                    size: SettingsSidebarMetrics.iconBadgeSize
                                )
                                Text("Hooks")
                                    .foregroundStyle(Color(.label))
                            }
                        }
                        .settingsSidebarRowInsets()
                        .accessibilityIdentifier("settings-hooks-row")
                    }

                    NavigationLink(value: SettingsDestination.nostr) {
                        HStack(spacing: SettingsSidebarMetrics.rowSpacing) {
                            SettingsIconBadge(
                                systemImage: "key.fill",
                                color: .purple,
                                size: SettingsSidebarMetrics.iconBadgeSize
                            )
                            Text("Nostr")
                                .foregroundStyle(Color(.label))
                        }
                    }
                    .settingsSidebarRowInsets()
                    .accessibilityIdentifier("settings-nostr-row")

                    ForEach(store.pluginHost.appSettingsEntries()) { entry in
                        NavigationLink(value: SettingsDestination.plugin(entry.id)) {
                            HStack(spacing: SettingsSidebarMetrics.rowSpacing) {
                                SettingsIconBadge(
                                    systemImage: entry.systemImage,
                                    color: entry.badgeTint,
                                    size: SettingsSidebarMetrics.iconBadgeSize
                                )
                                Text(entry.title)
                                    .foregroundStyle(Color(.label))
                            }
                        }
                        .settingsSidebarRowInsets()
                        .accessibilityIdentifier("settings-plugin-\(entry.id)-row")
                    }

                    NavigationLink(value: SettingsDestination.advanced) {
                        HStack(spacing: SettingsSidebarMetrics.rowSpacing) {
                            SettingsIconBadge(
                                systemImage: "gearshape.2.fill",
                                color: Color(.secondaryLabel),
                                size: SettingsSidebarMetrics.iconBadgeSize
                            )
                            Text("Advanced")
                                .foregroundStyle(Color(.label))
                        }
                    }
                    .settingsSidebarRowInsets()
                    .accessibilityIdentifier("settings-advanced-row")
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
            NavigationStack {
                detailContent(for: selection ?? (sync.sharingEnabled ? .groups : .editor))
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
    }

    @ViewBuilder
    private func detailContent(for destination: SettingsDestination) -> some View {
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
                onChanged: onQuickCaptureSettingsChanged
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
            .id(store.groupID)
        case .storage:
            StorageSettingsView(store: store, changeFolder: changeFolder)
        case .hooks:
            #if targetEnvironment(macCatalyst)
            MacHooksSettingsView(
                defaultGroup: activeGroupName,
                pluginHost: store.pluginHost
            )
            #else
            EmptyView()
            #endif
        case .nostr:
            NostrSettingsView(localStore: store.pluginHost.localStore)
        case .plugin(let pluginID):
            if let entry = store.pluginHost.appSettingsEntries().first(where: { $0.id == pluginID }) {
                entry.content
                    .id("\(store.groupID):\(pluginID)")
            } else {
                ContentUnavailableView("Unavailable", systemImage: "gearshape")
            }
        case .advanced:
            AdvancedSettingsView()
        }
    }

    // MARK: - iPhone Compact Sheet

    private var compactBody: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        ProfileSettingsView(
                            store: store,
                            sync: sync,
                            joinedGroups: joinedGroups,
                            activeGroupLocation: activeGroupLocation,
                            pairingCoordinator: pairingCoordinator,
                            acceptPairingLink: acceptPairingLink
                        )
                    } label: {
                        HStack(spacing: 14) {
                            MemberAvatarView(
                                name: effectiveDisplayName,
                                avatarData: store.avatarData,
                                size: 52
                            )
                            VStack(alignment: .leading, spacing: 2) {
                                Text(effectiveDisplayName)
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(sync.sharingEnabled ? "Name, Avatar & Devices" : "Name & Avatar")
                                    .font(.subheadline)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .accessibilityIdentifier("settings-profile-row")
                }

                Section {
                    if sync.sharingEnabled {
                        NavigationLink {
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
                        } label: {
                            HStack(spacing: 12) {
                                SettingsIconBadge(systemImage: "house.fill", color: Color(.secondaryLabel))
                                if dynamicTypeSize.isAccessibilitySize {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Workspaces")
                                            .font(.body)
                                            .foregroundStyle(.primary)
                                        Text(activeGroupName)
                                            .font(.body)
                                            .foregroundStyle(HighContrastTint.secondaryText)
                                    }
                                    .padding(.vertical, 2)
                                } else {
                                    Text("Workspaces")
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                        .padding(.vertical, 2)
                                    Spacer(minLength: 8)
                                    Text(activeGroupName)
                                        .font(.body)
                                        .foregroundStyle(HighContrastTint.secondaryText)
                                }
                            }
                        }
                        .accessibilityIdentifier("settings-groups-row")
                    }

                    NavigationLink {
                        EditorSettingsView(store: store, sync: sync, preferences: .shared, keymap: .shared)
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemImage: "square.and.pencil", color: .purple)
                            Text("Editor")
                                .font(.body)
                                .foregroundStyle(.primary)
                                .padding(.vertical, 2)
                        }
                    }
                    .accessibilityIdentifier("settings-editor-row")

                    if !DevicePlatform.isMac {
                        NavigationLink {
                            QuickCaptureSettingsView(
                                store: store,
                                joinedGroups: joinedGroups,
                                activeGroupLocation: activeGroupLocation,
                                preferences: .shared,
                                onChanged: onQuickCaptureSettingsChanged
                            )
                        } label: {
                            HStack(spacing: 12) {
                                SettingsIconBadge(systemImage: "square.and.arrow.down.on.square", color: .teal)
                                Text("Quick Share")
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .padding(.vertical, 2)
                            }
                        }
                        .accessibilityIdentifier("settings-quick-capture-row")
                    }

                    NavigationLink {
                        NostrSettingsView(localStore: store.pluginHost.localStore)
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemImage: "key.fill", color: .purple)
                            Text("Nostr")
                                .font(.body)
                                .foregroundStyle(.primary)
                                .padding(.vertical, 2)
                        }
                    }
                    .accessibilityIdentifier("settings-nostr-row")

                    ForEach(store.pluginHost.appSettingsEntries()) { entry in
                        NavigationLink {
                            entry.content
                        } label: {
                            HStack(spacing: 12) {
                                SettingsIconBadge(systemImage: entry.systemImage, color: entry.badgeTint)
                                Text(entry.title)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .padding(.vertical, 2)
                            }
                        }
                        .accessibilityIdentifier("settings-plugin-\(entry.id)-row")
                    }

                    NavigationLink {
                        AdvancedSettingsView()
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemImage: "gearshape.2.fill", color: Color(.secondaryLabel))
                            Text("Advanced")
                                .font(.body)
                                .foregroundStyle(.primary)
                                .padding(.vertical, 2)
                        }
                    }
                    .accessibilityIdentifier("settings-advanced-row")
                }
            }
            .listStyle(.insetGrouped)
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
}

// MARK: - Groups List

struct GroupsListView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation?
    let switchGroup: (JoinedGroupEntry) async throws -> Void
    let createGroup: (String, String) async throws -> Void
    let joinGroup: (NotesInvite) async throws -> Void
    let leaveGroup: (JoinedGroupEntry) async throws -> Void
    var promoteLocalWorkspace: ((String, String) async throws -> Void)? = nil
    var openLocalFolder: (() -> Void)? = nil

    @State private var showingCreateGroup = false
    @State private var showingQRScanner = false
    @State private var joiningGroup = false
    @State private var switchingLocation: WorkspaceLocation?
    @State private var leavingLocation: WorkspaceLocation?
    @State private var pendingLeaveGroup: JoinedGroupEntry?
    @State private var groupActionError: String?

    private var defaultNewGroupDisplayName: String {
        let local = store.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !local.isEmpty { return local }
        return store.roster?.currentMember?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var activeMemberCount: Int {
        store.roster?.choices.count ?? 0
    }

    private func memberCountLabel(_ count: Int) -> String {
        count == 1 ? "1 member" : "\(count) members"
    }

    private func activeGroupSubtitle(count: Int) -> String {
        count > 0 ? "Active · \(memberCountLabel(count))" : "Active"
    }

    var body: some View {
        List {
            Section {
                ForEach(joinedGroups) { entry in
                    let isActive = entry.location == activeGroupLocation
                    Group {
                        if isActive {
                            let activeName = store.groupName ?? entry.name
                            let activeCount = activeMemberCount > 0 ? activeMemberCount : entry.memberCount
                            let subtitle = entry.isLocalOnly
                                ? "Active · Local folder"
                                : activeGroupSubtitle(count: activeCount)
                            NavigationLink {
                                GroupSettingsView(
                                    store: store,
                                    sync: sync,
                                    promoteLocalWorkspace: promoteLocalWorkspace
                                )
                                .id(store.groupID)
                            } label: {
                                groupRowContent(
                                    name: activeName,
                                    subtitle: subtitle,
                                    isActive: true,
                                    isLocalOnly: entry.isLocalOnly,
                                    isBusy: leavingLocation == entry.location
                                )
                            }
                            .accessibilityIdentifier("settings-group-row")
                        } else {
                            let subtitle: String? = entry.isLocalOnly
                                ? "Local folder"
                                : (entry.memberCount > 0 ? memberCountLabel(entry.memberCount) : nil)
                            Button {
                                Task { await selectInactiveGroup(entry) }
                            } label: {
                                groupRowContent(
                                    name: entry.name,
                                    subtitle: subtitle,
                                    isActive: false,
                                    isLocalOnly: entry.isLocalOnly,
                                    isBusy: switchingLocation == entry.location || leavingLocation == entry.location
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(switchingLocation != nil || joiningGroup || leavingLocation != nil)
                            .accessibilityIdentifier("settings-inactive-group-row-\(entry.location.storageIdentifier)")
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(entry.isLocalOnly ? "Remove" : "Leave", role: .destructive) {
                            pendingLeaveGroup = entry
                        }
                        .accessibilityIdentifier("settings-leave-group-\(entry.location.storageIdentifier)")
                    }
                    .contextMenu {
                        if !isActive {
                            Button {
                                Task { await selectInactiveGroup(entry) }
                            } label: {
                                Label("Switch to \(entry.name)", systemImage: "checkmark.circle")
                            }
                        }
                        Button(role: .destructive) {
                            pendingLeaveGroup = entry
                        } label: {
                            Label(
                                entry.isLocalOnly ? "Remove from Spiti+" : "Leave Workspace",
                                systemImage: entry.isLocalOnly ? "trash" : "rectangle.portrait.and.arrow.right"
                            )
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Workspaces")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if DevicePlatform.isMac, let openLocalFolder {
                        Button {
                            openLocalFolder()
                        } label: {
                            Label("Open Folder…", systemImage: "folder.badge.plus")
                        }
                        .accessibilityIdentifier("settings-menu-open-folder")
                    }

                    Button {
                        showingCreateGroup = true
                    } label: {
                        Label("Create a Workspace", systemImage: "plus.circle")
                    }
                    .accessibilityIdentifier("settings-menu-create-group")

                    Button {
                        showingQRScanner = true
                    } label: {
                        Label("Join a Workspace", systemImage: "qrcode.viewfinder")
                    }
                    .accessibilityIdentifier("settings-menu-join-group")
                } label: {
                    Label("Add Workspace", systemImage: "plus")
                }
                .disabled(joiningGroup || switchingLocation != nil || leavingLocation != nil)
                .accessibilityLabel("Add Workspace")
                .accessibilityIdentifier("settings-add-group-button")
            }
        }
        .sheet(isPresented: $showingCreateGroup) {
            NavigationStack {
                CreateGroupView(
                    existingProfileName: defaultNewGroupDisplayName,
                    create: createGroup,
                    onCreated: { showingCreateGroup = false }
                )
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showingCreateGroup = false }
                    }
                }
            }
        }
        .fullScreenCover(isPresented: Binding(
            get: { showingQRScanner && !DevicePlatform.isMac },
            set: { showingQRScanner = $0 }
        )) {
            DirectQRScannerSheet(accept: acceptJoinFromSettings)
        }
        .sheet(isPresented: Binding(
            get: { showingQRScanner && DevicePlatform.isMac },
            set: { showingQRScanner = $0 }
        )) {
            DirectQRScannerSheet(accept: acceptJoinFromSettings)
        }
        .alert(
            "Leave \(pendingLeaveGroup?.name ?? "Workspace")?",
            isPresented: Binding(
                get: { pendingLeaveGroup != nil },
                set: { if !$0 { pendingLeaveGroup = nil } }
            )
        ) {
            Button("Leave", role: .destructive) {
                if let entry = pendingLeaveGroup {
                    pendingLeaveGroup = nil
                    Task { await performLeaveGroup(entry) }
                }
            }
            Button("Cancel", role: .cancel) {
                pendingLeaveGroup = nil
            }
        }
        .alert("Workspace", isPresented: Binding(
            get: { groupActionError != nil },
            set: { if !$0 { groupActionError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(groupActionError ?? "")
        }
    }

    private func groupRowContent(
        name: String,
        subtitle: String?,
        isActive: Bool,
        isLocalOnly: Bool = false,
        isBusy: Bool
    ) -> some View {
        HStack(spacing: 12) {
            SettingsIconBadge(
                systemImage: isLocalOnly ? "folder.fill" : "house.fill",
                color: isActive ? Color(.secondaryLabel) : Color(.systemGray)
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.body.weight(isActive ? .semibold : .regular))
                    .foregroundStyle(.primary)
                if let subtitle {
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            }
            .padding(.vertical, 2)
            Spacer(minLength: 8)
            if isBusy {
                ProgressView()
            }
        }
    }

    private func selectInactiveGroup(_ entry: JoinedGroupEntry) async {
        switchingLocation = entry.location
        defer { switchingLocation = nil }
        do {
            try await switchGroup(entry)
            UISelectionFeedbackGenerator().selectionChanged()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            groupActionError = error.localizedDescription
        }
    }

    private func performLeaveGroup(_ entry: JoinedGroupEntry) async {
        leavingLocation = entry.location
        defer { leavingLocation = nil }
        do {
            try await leaveGroup(entry)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            groupActionError = error.localizedDescription
        }
    }

    @discardableResult
    private func acceptJoinFromSettings(_ url: URL) -> Bool {
        guard !joiningGroup else { return false }
        guard let invite = NotesInvite(url: url) else {
            groupActionError = "This code isn’t a Spiti+ invite."
            return false
        }
        if let info = inspectInvite(token: invite.token),
           let groupID = UUID(uuidString: info.groupId),
           let existing = joinedGroups.first(where: { $0.groupID == groupID }) {
            if existing.location == activeGroupLocation {
                groupActionError = "You’re already in “\(existing.name)”."
                return false
            }
            Task { await selectInactiveGroup(existing) }
            return true
        }
        joiningGroup = true
        Task {
            defer { joiningGroup = false }
            do {
                try await joinGroup(invite)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch WorkspaceError.InvalidInvite {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                groupActionError = "This invite is for a different workspace."
            } catch WorkspaceError.ApprovalRequired {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                groupActionError = "This invite may have been removed from the workspace. Try again when a member is online."
            } catch let switchError as GroupSwitchError {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                groupActionError = switchError.errorDescription
            } catch {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                groupActionError = "Couldn’t reach anyone in this workspace. Try again when a member has Spiti+ open."
            }
        }
        return true
    }
}

// MARK: - Storage (Mac Only, Single Tappable Location Row)

struct StorageSettingsView: View {
    @ObservedObject var store: WorkspaceStore
    let changeFolder: (URL?) throws -> Void
    @State private var choosingFolder = false
    @State private var folderError: String?

    private var folderLocation: String {
        guard let url = store.folder?.url else { return "App Storage" }
        return DevicePlatform.isMac ? url.path : url.lastPathComponent
    }

    var body: some View {
        Form {
            Section {
                Button {
                    choosingFolder = true
                } label: {
                    LabeledContent("Location") {
                        HStack(spacing: 6) {
                            Text(folderLocation)
                                .foregroundStyle(HighContrastTint.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .accessibilityIdentifier("current-notes-folder")
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("storage-location-row")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Storage")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            do {
                let folder = try result.get()
                try changeFolder(folder)
            } catch {
                if (error as? CocoaError)?.code == .userCancelled { return }
                folderError = (error as? NotesFolderError)?.errorDescription
                    ?? NotesFolderError.unavailable.errorDescription
            }
        }
        .alert("Storage", isPresented: Binding(
            get: { folderError != nil },
            set: { if !$0 { folderError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(folderError ?? "")
        }
    }
}

// MARK: - App Advanced Settings

struct AdvancedSettingsView: View {
    @Environment(\.openWindow) private var openWindow
    @State private var hitchWatchdogEnabled: Bool = MainThreadHitchWatchdog.shared.isEnabled
    @State private var reportCount: Int = MainThreadHitchWatchdog.shared.reportFiles().count
    @State private var diagnosticsBadge: String = ""
    @State private var diagnosticsTrend: PerformanceTrend?
    @State private var copiedLogsPath = false

    private var logsPath: String {
        MainThreadHitchWatchdog.shared.reportsDirectoryURL.path
    }

    private func openPerformanceDashboardWindow() {
        #if targetEnvironment(macCatalyst)
        MacSceneActivator.activateOrOpen(sceneID: "performance-dashboard", openWindow: openWindow)
        #endif
    }

    var body: some View {
        Form {
            Section {
                Toggle("Main-Thread Hitch Watchdog", isOn: $hitchWatchdogEnabled)
                    .accessibilityIdentifier("advanced-hitch-watchdog-toggle")
                    .onChange(of: hitchWatchdogEnabled) { _, enabled in
                        MainThreadHitchWatchdog.shared.setEnabled(enabled)
                        refreshDiagnosticsState()
                    }

                if DevicePlatform.isMac {
                    Button {
                        openPerformanceDashboardWindow()
                    } label: {
                        LabeledContent("Performance Diagnostics") {
                            HStack(spacing: 6) {
                                Text(diagnosticsBadge)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                                if let trend = diagnosticsTrend, let trendBadge = trend.compactBadgeText {
                                    Text(trendBadge)
                                        .font(.subheadline.weight(.medium).monospacedDigit())
                                        .foregroundStyle(trend.direction == .regressing ? Color.red : Color.green)
                                }
                                Image(systemName: "arrow.up.forward.square")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("advanced-performance-diagnostics-row")
                } else {
                    NavigationLink {
                        PerformanceDiagnosticsView()
                    } label: {
                        LabeledContent("Performance Diagnostics") {
                            HStack(spacing: 6) {
                                Text(diagnosticsBadge)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                                if let trend = diagnosticsTrend, let trendBadge = trend.compactBadgeText {
                                    Text(trendBadge)
                                        .font(.subheadline.weight(.medium).monospacedDigit())
                                        .foregroundStyle(trend.direction == .regressing ? Color.red : Color.green)
                                }
                            }
                        }
                    }
                    .accessibilityIdentifier("advanced-performance-diagnostics-row")
                }

                if hitchWatchdogEnabled || reportCount > 0 {
                    if DevicePlatform.isMac {
                        Button {
                            UIPasteboard.general.string = logsPath
                            copiedLogsPath = true
                        } label: {
                            LabeledContent("Hitch Logs") {
                                Text(copiedLogsPath ? "Copied Path" : "Copy Path")
                                    .foregroundStyle(HighContrastTint.secondaryText)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("advanced-copy-hitch-logs-path")
                    }

                    if reportCount > 0 {
                        Button("Clear Hitch Logs", role: .destructive) {
                            MainThreadHitchWatchdog.shared.clearReports()
                            refreshDiagnosticsState()
                        }
                        .accessibilityIdentifier("advanced-clear-hitch-logs")
                    }
                }
            } header: {
                Text("Diagnostics")
            } footer: {
                Text("Monitors main-thread responsiveness and saves a stack snapshot whenever the UI stalls for more than \(MainThreadHitchWatchdog.defaultThresholdMs) ms. Disabled by default.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Advanced")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            hitchWatchdogEnabled = MainThreadHitchWatchdog.shared.isEnabled
            refreshDiagnosticsState()
            copiedLogsPath = false
        }
    }

    private func refreshDiagnosticsState() {
        let watchdog = MainThreadHitchWatchdog.shared
        let reports = watchdog.loadReports()
        let history = watchdog.loadHistory()
        reportCount = reports.count
        let summary = PerformanceDiagnosticsAnalyzer.analyze(
            reports: reports,
            activeMonitoredSeconds: watchdog.activeMonitoredSeconds,
            currentBuildNumber: MainThreadHitchWatchdog.currentBuildNumber,
            history: history
        )
        diagnosticsTrend = summary.trend
        let countLabel = reportCount == 1 ? "1 hitch" : "\(reportCount) hitches"
        if let ratio = summary.hitchTimeRatioMsPerSec, reportCount > 0 {
            diagnosticsBadge = "\(countLabel) · \(PerformanceDiagnosticsAnalyzer.formattedHitchRatio(ratio))"
        } else if let band = summary.healthBand, reportCount == 0 {
            diagnosticsBadge = band.label
        } else {
            diagnosticsBadge = countLabel
        }
    }
}

// MARK: - Nostr Settings

struct NostrSettingsView: View {
    @ObservedObject var localStore: SpitiLocalStore
    @State private var savedRelay: String
    @State private var relayDraft: String
    @State private var savedNsec: String
    @State private var nsecDraft: String
    @State private var errorMessage: String?

    @MainActor
    init(localStore: SpitiLocalStore) {
        self.localStore = localStore
        let existingRelay = localStore.string(forKey: SpitiLocalStore.Keys.nostrRelay) ?? ""
        let existingNsec = localStore.secret(forKey: SpitiLocalStore.Keys.nostrNsec) ?? ""
        _savedRelay = State(initialValue: existingRelay)
        _relayDraft = State(initialValue: existingRelay)
        _savedNsec = State(initialValue: existingNsec)
        _nsecDraft = State(initialValue: existingNsec)
    }

    private var trimmedRelayDraft: String {
        relayDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedNsecDraft: String {
        nsecDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasUnsavedChanges: Bool {
        trimmedRelayDraft != savedRelay || trimmedNsecDraft != savedNsec
    }

    var body: some View {
        Form {
            Section {
                TextField("Relay URL (wss://…)", text: $relayDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.done)
                    .onSubmit(save)
                    .onChange(of: relayDraft) { _, _ in errorMessage = nil }
                    .accessibilityIdentifier("nostr-settings-relay-field")

                SecureField("Signing Key (nsec1… or 64-char hex)", text: $nsecDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(save)
                    .onChange(of: nsecDraft) { _, _ in errorMessage = nil }
                    .accessibilityIdentifier("nostr-settings-nsec-field")

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            } header: {
                Text("Nostr")
            } footer: {
                Text("Shared with Nostr plugins such as Mosaico. Stored only on this device.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Nostr")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save)
                    .disabled(!hasUnsavedChanges)
                    .accessibilityIdentifier("nostr-settings-save-button")
            }
        }
        .onAppear {
            let currentRelay = localStore.string(forKey: SpitiLocalStore.Keys.nostrRelay) ?? ""
            let currentNsec = localStore.secret(forKey: SpitiLocalStore.Keys.nostrNsec) ?? ""
            savedRelay = currentRelay
            relayDraft = currentRelay
            savedNsec = currentNsec
            nsecDraft = currentNsec
        }
    }

    private func save() {
        let trimmedRelay = trimmedRelayDraft
        let trimmedNsec = trimmedNsecDraft
        guard SpitiLocalStore.isValidRelayURL(trimmedRelay) else {
            errorMessage = SpitiLocalStoreError.invalidRelayURL.errorDescription
            return
        }
        guard SpitiLocalStore.isValidNsec(trimmedNsec) else {
            errorMessage = SpitiLocalStoreError.invalidNsec.errorDescription
            return
        }
        do {
            localStore.set(trimmedRelay.isEmpty ? nil : trimmedRelay, forKey: SpitiLocalStore.Keys.nostrRelay)
            try localStore.setSecret(trimmedNsec.isEmpty ? nil : trimmedNsec, forKey: SpitiLocalStore.Keys.nostrNsec)
            savedRelay = trimmedRelay
            relayDraft = trimmedRelay
            savedNsec = trimmedNsec
            nsecDraft = trimmedNsec
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Profile Settings

struct ProfileSettingsView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation?
    let pairingCoordinator: DevicePairingCoordinator
    let acceptPairingLink: (DevicePairingLink) async throws -> Int
    @Environment(\.openURL) private var openURL
    @State private var draftName: String
    @State private var draftAvatarData: Data?
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showingPhotoPicker = false
    @State private var showingCamera = false
    @State private var showingFileImporter = false
    @State private var loadingAvatar = false
    @State private var nameError: String?
    @State private var avatarError: String?
    @State private var cameraProblem: String?
    @State private var canOpenCameraSettings = false
    @FocusState private var isNameFocused: Bool

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        joinedGroups: [JoinedGroupEntry],
        activeGroupLocation: WorkspaceLocation?,
        pairingCoordinator: DevicePairingCoordinator,
        acceptPairingLink: @escaping (DevicePairingLink) async throws -> Int
    ) {
        self.store = store
        self.sync = sync
        self.joinedGroups = joinedGroups
        self.activeGroupLocation = activeGroupLocation
        self.pairingCoordinator = pairingCoordinator
        self.acceptPairingLink = acceptPairingLink
        let initial = store.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (store.roster?.currentMember?.name ?? "")
            : store.displayName
        _draftName = State(initialValue: initial)
        _draftAvatarData = State(initialValue: store.avatarData)
    }

    private var savedName: String {
        let local = store.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !local.isEmpty { return local }
        return store.roster?.currentMember?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var savedAvatarData: Data? {
        store.avatarData
    }

    private var trimmedName: String {
        draftName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var nameTooLong: Bool {
        trimmedName.utf8.count > NotesInvite.maxNameUTF8Bytes
    }

    private var hasEdits: Bool {
        trimmedName != savedName || draftAvatarData != savedAvatarData
    }

    private var previewName: String {
        trimmedName.isEmpty ? (savedName.isEmpty ? "?" : savedName) : trimmedName
    }

    private var canTakePhoto: Bool {
        #if !targetEnvironment(macCatalyst)
        UIImagePickerController.isSourceTypeAvailable(.camera)
        #else
        false
        #endif
    }

    private var usesPhotoMenu: Bool {
        draftAvatarData != nil || canTakePhoto || DevicePlatform.isMac
    }

    private var avatarActionTitle: String {
        draftAvatarData == nil ? "Add Photo" : "Edit Photo"
    }

    @ViewBuilder
    private var avatarPhotoMenuItems: some View {
        Button {
            avatarError = nil
            showingPhotoPicker = true
        } label: {
            Label("Choose Photo", systemImage: "photo.on.rectangle")
        }
        .accessibilityIdentifier("profile-avatar-choose-photo")

        #if !targetEnvironment(macCatalyst)
        if canTakePhoto {
            Button {
                avatarError = nil
                Task { await openCamera() }
            } label: {
                Label("Take Photo", systemImage: "camera")
            }
            .accessibilityIdentifier("profile-avatar-take-photo")
        }
        #endif

        if DevicePlatform.isMac {
            Button {
                avatarError = nil
                showingFileImporter = true
            } label: {
                Label("Choose File…", systemImage: "folder")
            }
            .accessibilityIdentifier("profile-avatar-choose-file")
        }

        if draftAvatarData != nil {
            Divider()
            Button(role: .destructive) {
                draftAvatarData = nil
                avatarError = nil
                saveIfValid()
            } label: {
                Label("Remove Photo", systemImage: "trash")
            }
            .accessibilityIdentifier("profile-avatar-remove-photo")
        }
    }

    @ViewBuilder
    private var avatarCircleContent: some View {
        ZStack {
            MemberAvatarView(name: previewName, avatarData: draftAvatarData, size: 96)
            if loadingAvatar {
                Circle()
                    .fill(Color.black.opacity(0.35))
                    .frame(width: 96, height: 96)
                ProgressView()
                    .tint(.white)
            }
        }
        .frame(width: 96, height: 96)
        .contentShape(Circle())
    }

    @ViewBuilder
    private var avatarControl: some View {
        if usesPhotoMenu {
            Menu {
                avatarPhotoMenuItems
            } label: {
                avatarCircleContent
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(loadingAvatar)
            .accessibilityLabel(draftAvatarData == nil ? "Add profile photo" : "Edit profile photo")
            .accessibilityIdentifier("profile-avatar-button")
        } else {
            Button {
                avatarError = nil
                showingPhotoPicker = true
            } label: {
                avatarCircleContent
            }
            .buttonStyle(.plain)
            .fixedSize()
            .disabled(loadingAvatar)
            .accessibilityLabel("Add profile photo")
            .accessibilityIdentifier("profile-avatar-button")
        }
    }

    @ViewBuilder
    private var avatarSubtitleControl: some View {
        if usesPhotoMenu {
            Menu {
                avatarPhotoMenuItems
            } label: {
                Text(avatarActionTitle)
                    .font(.subheadline)
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(loadingAvatar)
        } else {
            Button {
                avatarError = nil
                showingPhotoPicker = true
            } label: {
                Text(avatarActionTitle)
                    .font(.subheadline)
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .disabled(loadingAvatar)
        }
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 8) {
                    avatarControl
                    VStack(spacing: -6) {
                        Text(previewName)
                            .font(.title2.bold())
                            .foregroundStyle(Color(.label))
                            .multilineTextAlignment(.center)
                        avatarSubtitleControl
                    }
                    if let avatarError {
                        Text(avatarError)
                            .font(.footnote)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
                .padding(.bottom, 0)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))

            Section {
                LabeledContent("Name") {
                    TextField("Display name", text: $draftName)
                        .multilineTextAlignment(DevicePlatform.isMac ? .trailing : .leading)
                        .textContentType(.name)
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                        .focused($isNameFocused)
                        .onSubmit { saveIfValid() }
                        .onChange(of: isNameFocused) { _, focused in
                            if !focused { saveIfValid() }
                        }
                        .onChange(of: draftName) { _, _ in nameError = nil }
                        .accessibilityLabel("Display name")
                        .accessibilityIdentifier("profile-display-name-field")
                }
                if nameTooLong {
                    Text("Shorten your display name to save.")
                        .font(.footnote)
                        .foregroundStyle(HighContrastTint.secondaryText)
                } else if let nameError {
                    Text(nameError)
                        .font(.footnote)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            }

            if sync.sharingEnabled {
                ProfileDevicesSection(
                    store: store,
                    sync: sync,
                    joinedGroups: joinedGroups,
                    activeGroupLocation: activeGroupLocation,
                    pairingCoordinator: pairingCoordinator,
                    acceptPairingLink: acceptPairingLink
                )
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Profile")
        .navigationBarTitleDisplayMode(.inline)
        .photosPicker(
            isPresented: $showingPhotoPicker,
            selection: $selectedPhotoItem,
            matching: .images,
            photoLibrary: .shared()
        )
        .onChange(of: selectedPhotoItem) { _, item in
            guard let item else { return }
            selectedPhotoItem = nil
            Task { await loadPickedPhoto(item) }
        }
        #if !targetEnvironment(macCatalyst)
        .fullScreenCover(isPresented: $showingCamera) {
            CameraPhotoPicker { image in
                applyCapturedImage(image)
            }
            .ignoresSafeArea()
        }
        #endif
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.image]
        ) { result in
            handleImportedFile(result)
        }
        .alert("Can’t open camera", isPresented: Binding(
            get: { cameraProblem != nil },
            set: { if !$0 { cameraProblem = nil } }
        )) {
            if canOpenCameraSettings,
               let settings = URL(string: UIApplication.openSettingsURLString) {
                Button("Open Settings") { openURL(settings) }
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text(cameraProblem ?? "")
        }
    }

    @MainActor
    private func loadPickedPhoto(_ item: PhotosPickerItem) async {
        loadingAvatar = true
        avatarError = nil
        defer { loadingAvatar = false }
        do {
            guard let raw = try await item.loadTransferable(type: Data.self),
                  let image = UIImage(data: raw),
                  let prepared = WorkspaceMedia.prepareAvatarJPEGData(from: image) else {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                avatarError = "Couldn’t use that photo. Try another image."
                return
            }
            draftAvatarData = prepared
            saveIfValid()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            avatarError = "Couldn’t load that photo. Try another image."
        }
    }

    private func applyCapturedImage(_ image: UIImage) {
        avatarError = nil
        guard let prepared = WorkspaceMedia.prepareAvatarJPEGData(from: image) else {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            avatarError = "Couldn’t use that photo. Try another image."
            return
        }
        draftAvatarData = prepared
        saveIfValid()
    }

    private func handleImportedFile(_ result: Result<URL, Error>) {
        avatarError = nil
        switch result {
        case .success(let url):
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url),
                  let image = UIImage(data: data),
                  let prepared = WorkspaceMedia.prepareAvatarJPEGData(from: image) else {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                avatarError = "Couldn’t use that image. Try a JPEG or PNG file."
                return
            }
            draftAvatarData = prepared
            saveIfValid()
        case .failure(let error):
            if (error as? CocoaError)?.code == .userCancelled { return }
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            avatarError = "Couldn’t open that file. Try another image."
        }
    }

    #if !targetEnvironment(macCatalyst)
    @MainActor
    private func openCamera() async {
        canOpenCameraSettings = false
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            cameraProblem = "No camera is available on this device."
            return
        }
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .restricted {
            cameraProblem = "Camera access is restricted on this device."
            return
        }
        if status == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .video)
        }
        let latest = AVCaptureDevice.authorizationStatus(for: .video)
        guard latest == .authorized else {
            canOpenCameraSettings = (latest == .denied)
            cameraProblem = latest == .restricted
                ? "Camera access is restricted on this device."
                : "Allow camera access in Settings."
            return
        }
        showingCamera = true
    }
    #endif

    private func saveIfValid() {
        guard hasEdits else { return }
        guard !trimmedName.isEmpty else {
            nameError = "Enter a display name."
            return
        }
        guard !nameTooLong else {
            nameError = "Shorten your display name to save."
            return
        }
        do {
            try sync.updateProfile(displayName: trimmedName, avatarData: draftAvatarData)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            nameError = "Couldn’t save your profile. Try again."
        }
    }
}

// MARK: - Active Group Settings (Name, Members >, [Appearance slot], Advanced >)

struct GroupSettingsView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    var promoteLocalWorkspace: ((String, String) async throws -> Void)? = nil
    @State private var draftGroupName: String
    @State private var groupNameError: String?
    @State private var showingPromoteSheet = false
    @State private var promoteName: String = ""
    @State private var isPromoting = false
    @State private var promoteError: String?
    @FocusState private var isGroupNameFocused: Bool

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        promoteLocalWorkspace: ((String, String) async throws -> Void)? = nil
    ) {
        self.store = store
        self.sync = sync
        self.promoteLocalWorkspace = promoteLocalWorkspace
        _draftGroupName = State(initialValue: store.groupName ?? store.folder?.url.lastPathComponent ?? "")
    }

    private var isLocalOnlyFolder: Bool {
        !sync.isLinked && store.folder != nil
    }

    private var activeMembersCount: Int {
        store.roster?.choices.count ?? 0
    }

    private var savedGroupName: String {
        (store.groupName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var groupTitle: String {
        savedGroupName.isEmpty ? "Workspace" : savedGroupName
    }

    private var trimmedGroupName: String {
        draftGroupName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var groupNameTooLong: Bool {
        trimmedGroupName.utf8.count > NotesInvite.maxNameUTF8Bytes
    }

    private var hasGroupNameEdits: Bool {
        trimmedGroupName != savedGroupName
    }

    var body: some View {
        Form {
            if sync.status == .approvalRequired {
                Section {
                    Label(
                        "Sharing paused. Leave this workspace to join again.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.footnote)
                    .foregroundStyle(.primary)
                }
            }

            Section {
                LabeledContent("Name") {
                    TextField("Workspace name", text: $draftGroupName)
                        .multilineTextAlignment(DevicePlatform.isMac ? .trailing : .leading)
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                        .focused($isGroupNameFocused)
                        .disabled(!sync.canRenameGroup)
                        .onSubmit(saveGroupName)
                        .onChange(of: isGroupNameFocused) { _, focused in
                            if !focused { saveGroupName() }
                        }
                        .onChange(of: draftGroupName) { _, _ in groupNameError = nil }
                        .accessibilityLabel("Workspace name")
                        .accessibilityIdentifier("group-name-field")
                }
                if groupNameTooLong {
                    Text("Shorten the workspace name to save.")
                        .font(.footnote)
                        .foregroundStyle(HighContrastTint.secondaryText)
                } else if let groupNameError {
                    Text(groupNameError)
                        .font(.footnote)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            }

            if isLocalOnlyFolder {
                Section {
                    if let folderPath = store.folder?.url.path {
                        LabeledContent("Folder") {
                            Text((folderPath as NSString).abbreviatingWithTildeInPath)
                                .foregroundStyle(HighContrastTint.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    LabeledContent("Sync") {
                        Text("Local only")
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                    if promoteLocalWorkspace != nil {
                        Button {
                            promoteName = store.folder?.url.lastPathComponent ?? "Workspace"
                            promoteError = nil
                            showingPromoteSheet = true
                        } label: {
                            Label("Turn on Sync / Share…", systemImage: "icloud.and.arrow.up")
                        }
                        .accessibilityIdentifier("workspace-turn-on-sync-button")
                    }
                }
            }

            Section {
                if !isLocalOnlyFolder {
                    NavigationLink {
                        GroupMembersView(store: store, sync: sync)
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemImage: "person.2.fill", color: .green, size: 26)
                            Text("Members")
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                            Spacer(minLength: 8)
                            Text("\(activeMembersCount)")
                                .foregroundStyle(HighContrastTint.secondaryText)
                        }
                    }
                    .accessibilityIdentifier("group-members-row")
                }

                NavigationLink {
                    PathAppearanceContentView(
                        store: store,
                        sync: sync,
                        target: SettingsPathTarget(
                            scopePath: "/",
                            isDirectory: true,
                            displayTitle: groupTitle
                        )
                    )
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemImage: "textformat.size", color: .purple, size: 26)
                        Text("Appearance")
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
                .accessibilityIdentifier("group-appearance-row")

                NavigationLink {
                    GroupAdvancedView(store: store, sync: sync)
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemImage: "gearshape.2.fill", color: .gray, size: 26)
                        Text("Advanced")
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
                .accessibilityIdentifier("group-advanced-row")
            }
        }
        .formStyle(.grouped)
        .navigationTitle(groupTitle)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.groupName) { _, updated in
            if !isGroupNameFocused, let updated {
                draftGroupName = updated
            }
        }
        .sheet(isPresented: $showingPromoteSheet) {
            NavigationStack {
                Form {
                    Section("Workspace") {
                        TextField("Workspace name", text: $promoteName)
                            .textInputAutocapitalization(.words)
                            .disabled(isPromoting)
                            .accessibilityIdentifier("promote-workspace-name-field")
                    }
                    Section("What Gets Shared") {
                        Label("Markdown notes and non-ignored attachments in this folder sync in place.", systemImage: "doc.text")
                            .font(.footnote)
                        Label("Files matching ~/.spiti/ignore and .gitignore, plus symlinks, stay excluded.", systemImage: "eye.slash")
                            .font(.footnote)
                        Label("Your local folder and existing edits remain untouched.", systemImage: "folder")
                            .font(.footnote)
                    }
                    if let promoteError {
                        Section {
                            Text(promoteError)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }
                }
                .formStyle(.grouped)
                .navigationTitle("Turn on Sync")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { showingPromoteSheet = false }
                            .disabled(isPromoting)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(isPromoting ? "Starting…" : "Turn on Sync") {
                            Task { await performPromoteToSync() }
                        }
                        .disabled(isPromoting || promoteName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("promote-workspace-confirm-button")
                    }
                }
            }
        }
    }

    private func performPromoteToSync() async {
        guard let promoteLocalWorkspace else { return }
        let trimmed = promoteName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isPromoting = true
        promoteError = nil
        defer { isPromoting = false }
        do {
            let displayName = store.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            try await promoteLocalWorkspace(trimmed, displayName)
            draftGroupName = store.groupName ?? trimmed
            showingPromoteSheet = false
        } catch {
            promoteError = error.localizedDescription
        }
    }

    private func saveGroupName() {
        guard sync.canRenameGroup, hasGroupNameEdits else { return }
        guard !trimmedGroupName.isEmpty else {
            groupNameError = "Enter a workspace name."
            return
        }
        guard !groupNameTooLong else {
            groupNameError = "Shorten the workspace name to save."
            return
        }
        do {
            try sync.renameGroup(trimmedGroupName)
            draftGroupName = trimmedGroupName
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            groupNameError = "Couldn’t save the workspace name. Try again."
        }
    }
}

// MARK: - Group Members (+ Top-Right, Swipe-to-Hide/Remove, Long-Press + to Toggle Hidden)

struct GroupMembersView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    @State private var showingInvite = false
    @State private var showingHiddenMembers = false
    @State private var pendingRemoveMember: HouseholdMember?
    @State private var memberError: String?

    private var roster: HouseholdRoster? {
        store.roster
    }

    private var members: [HouseholdMember] {
        showingHiddenMembers ? (roster?.allActiveMembers ?? []) : (roster?.choices ?? [])
    }

    var body: some View {
        List {
            if let roster, !members.isEmpty {
                Section {
                    ForEach(members) { member in
                        let isCurrent = member.id == roster.currentMemberID
                        let avatar = (isCurrent ? store.avatarData : nil) ?? member.avatarData
                        HStack(spacing: 12) {
                            MemberAvatarView(name: member.name, avatarData: avatar, size: 36)
                            Text(member.choiceLabel(in: roster))
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            if member.hidden {
                                Text("Hidden")
                                    .font(.subheadline)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                            }
                            if isCurrent {
                                Text("You")
                                    .font(.subheadline)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier(isCurrent ? "member-row-current" : "member-row-\(member.name)")
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if sync.canRenameGroup {
                                if !isCurrent {
                                    Button("Remove", role: .destructive) {
                                        pendingRemoveMember = member
                                    }
                                }
                                Button(member.hidden ? "Unhide" : "Hide") {
                                    toggleHidden(member)
                                }
                                .tint(member.hidden ? .secondary : .indigo)
                            }
                        }
                        .contextMenu {
                            if sync.canRenameGroup {
                                Button {
                                    toggleHidden(member)
                                } label: {
                                    Label(
                                        member.hidden ? "Unhide" : "Hide",
                                        systemImage: member.hidden ? "eye" : "eye.slash"
                                    )
                                }
                                if !isCurrent {
                                    Button(role: .destructive) {
                                        pendingRemoveMember = member
                                    } label: {
                                        Label("Remove", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Members")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showingInvite) {
            ShareInviteView(issue: sync.issueInvite)
        }
        .toolbar {
            if sync.canIssueInvite {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            showingHiddenMembers.toggle()
                        } label: {
                            Label(
                                showingHiddenMembers ? "Hide Hidden Members" : "Show Hidden Members",
                                systemImage: showingHiddenMembers ? "eye.slash" : "eye"
                            )
                        }
                    } label: {
                        Label("Add Member", systemImage: "plus")
                    } primaryAction: {
                        showingInvite = true
                    }
                    .accessibilityLabel("Add Member")
                    .accessibilityIdentifier("members-invite-button")
                }
            }
        }
        .alert(
            "Remove \(pendingRemoveMember?.name ?? "Member")?",
            isPresented: Binding(
                get: { pendingRemoveMember != nil },
                set: { if !$0 { pendingRemoveMember = nil } }
            )
        ) {
            Button("Remove", role: .destructive) {
                if let member = pendingRemoveMember {
                    pendingRemoveMember = nil
                    removeMember(member)
                }
            }
            Button("Cancel", role: .cancel) {
                pendingRemoveMember = nil
            }
        }
        .alert("Members", isPresented: Binding(
            get: { memberError != nil },
            set: { if !$0 { memberError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(memberError ?? "")
        }
    }

    private func toggleHidden(_ member: HouseholdMember) {
        do {
            try sync.setMemberHidden(personID: member.id.uuidString, hidden: !member.hidden)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            memberError = "Couldn’t update \(member.name). Try again."
        }
    }

    private func removeMember(_ member: HouseholdMember) {
        do {
            try sync.removeMember(personID: member.id.uuidString)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            memberError = "Couldn’t remove \(member.name). Try again."
        }
    }
}

// MARK: - Group Advanced (Properties >, Hidden Paths >)

struct GroupAdvancedView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    GroupPropertiesSettingsView(store: store, sync: sync)
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemImage: "list.bullet.rectangle", color: .indigo, size: 26)
                        Text("Properties")
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Text("\(store.autoHidePropertyKeys.count)")
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                }
                .accessibilityIdentifier("group-properties-row")

                NavigationLink {
                    GroupHiddenPathsSettingsView(store: store, sync: sync)
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemImage: "eye.slash.fill", color: .gray, size: 26)
                        Text("Hidden Paths")
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        let hiddenCount = store.explicitHiddenPathOverrides.count
                        if hiddenCount > 0 {
                            Text("\(hiddenCount)")
                                .foregroundStyle(HighContrastTint.secondaryText)
                        }
                    }
                }
                .accessibilityIdentifier("group-hidden-paths-row")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Advanced")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct GroupHiddenPathsSettingsView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    @State private var errorMessage: String?

    private var hiddenOverrides: [LayeredSettingsResolver.HiddenPathOverride] {
        store.explicitHiddenPathOverrides
    }

    var body: some View {
        List {
            Section {
                Toggle("Show Hidden Paths", isOn: $store.showHiddenPaths)
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("settings-show-hidden-paths-toggle")
            }

            if hiddenOverrides.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("No Hidden Paths", systemImage: "eye.slash")
                    } description: {
                        Text("Open Settings → Advanced on any note or folder to hide it from listings.")
                    }
                    .listRowBackground(Color.clear)
                }
            } else {
                Section("Hidden Paths") {
                    ForEach(hiddenOverrides) { entry in
                        let isDir = isScopePathDirectory(entry.scopePath)
                        let target = SettingsPathTarget(
                            scopePath: entry.scopePath,
                            isDirectory: isDir,
                            displayTitle: entry.scopePath
                        )
                        NavigationLink {
                            PathAdvancedContentView(
                                store: store,
                                sync: sync,
                                target: target
                            )
                        } label: {
                            Text(entry.scopePath)
                                .foregroundStyle(.primary)
                        }
                        .accessibilityIdentifier("hidden-path-row-\(entry.scopePath)")
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button("Unhide") {
                                unhide(entry, target: target)
                            }
                            .tint(.secondary)
                        }
                    }
                }
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Hidden Paths")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func scopeLabel(for entry: LayeredSettingsResolver.HiddenPathOverride) -> String {
        if entry.isPersonalHidden && !entry.isSharedHidden {
            return "Only for Me"
        }
        return "Shared"
    }

    private func isScopePathDirectory(_ scopePath: String) -> Bool {
        if scopePath == "/" { return true }
        let normalized = LayeredSettingsResolver.normalizePath(scopePath).lowercased()
        if store.sharedPathSettings.keys.contains(where: {
            LayeredSettingsResolver.normalizePath($0).lowercased() == normalized
        }) {
            return true
        }
        let dirPrefix = normalized.dropFirst() + "/"
        return store.paths.contains { $0.lowercased().hasPrefix(dirPrefix) }
    }

    private func unhide(_ entry: LayeredSettingsResolver.HiddenPathOverride, target: SettingsPathTarget) {
        errorMessage = nil
        do {
            if entry.isPersonalHidden {
                try store.setPersonalPathHidden(false, forScopePath: entry.scopePath)
            }
            if entry.isSharedHidden {
                try sync.setSharedPathHidden(false, for: target)
            }
            UISelectionFeedbackGenerator().selectionChanged()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            errorMessage = "Couldn’t unhide \(entry.scopePath)."
        }
    }
}

// MARK: - Workspace Properties

struct GroupPropertiesSettingsView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    @State private var newKey = ""
    @State private var showSaveError = false
    @FocusState private var isAddFieldFocused: Bool

    private var canEdit: Bool {
        sync.canRenameGroup
    }

    private var keys: [String] {
        store.autoHidePropertyKeys
    }

    private var trimmedNewKey: String {
        newKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var newKeyTooLong: Bool {
        trimmedNewKey.utf8.count > NotesInvite.maxNameUTF8Bytes
    }

    private var newKeyAlreadyExists: Bool {
        let id = NoteDocument.normalizedKey(trimmedNewKey)
        return keys.contains { NoteDocument.normalizedKey($0) == id }
    }

    private var canAddTypedKey: Bool {
        canEdit && !trimmedNewKey.isEmpty && !newKeyTooLong && !newKeyAlreadyExists
    }

    private var visiblePropertyKeys: [String] {
        let hidden = Set(keys.map(NoteDocument.normalizedKey))
        return store.index.summaryPropertyKeys.filter { key in
            !hidden.contains(NoteDocument.normalizedKey(key))
        }
    }

    var body: some View {
        Form {
            Section("Auto-Hide") {
                if keys.isEmpty {
                    Text("No auto-hidden properties")
                        .foregroundStyle(HighContrastTint.secondaryText)
                } else {
                    ForEach(keys, id: \.self) { key in
                        HStack(spacing: 12) {
                            Text(key)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            if canEdit {
                                Button {
                                    removeKey(key)
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .foregroundStyle(HighContrastTint.overdueText)
                                        .imageScale(.medium)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove \(key)")
                                .accessibilityIdentifier("auto-hide-remove-\(key)")
                            }
                        }
                    }
                    .onDelete { offsets in
                        guard canEdit else { return }
                        var updated = keys
                        updated.remove(atOffsets: offsets)
                        saveKeys(updated)
                    }
                }

                if canEdit {
                    HStack(spacing: 12) {
                        TextField("Add property key", text: $newKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .focused($isAddFieldFocused)
                            .onSubmit(addTypedKey)
                            .accessibilityIdentifier("auto-hide-add-field")
                        Button(action: addTypedKey) {
                            Image(systemName: "plus.circle.fill")
                                .foregroundStyle(canAddTypedKey ? Color.accentColor : Color(.tertiaryLabel))
                                .imageScale(.medium)
                        }
                        .buttonStyle(.plain)
                        .disabled(!canAddTypedKey)
                        .accessibilityLabel("Add property key")
                        .accessibilityIdentifier("auto-hide-add-button")
                    }
                }

                if newKeyTooLong {
                    Text("Shorten the property name to add it.")
                        .font(.footnote)
                        .foregroundStyle(HighContrastTint.secondaryText)
                } else if newKeyAlreadyExists {
                    Text("“\(trimmedNewKey)” is already auto-hidden.")
                        .font(.footnote)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            }

            Section("Used in This Workspace") {
                let propertyKeys = visiblePropertyKeys
                if propertyKeys.isEmpty {
                    Text("No other keys found")
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
                ForEach(propertyKeys, id: \.self) { key in
                    if canEdit {
                        Button {
                            addKey(key)
                        } label: {
                            HStack(spacing: 12) {
                                Text(key)
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                Image(systemName: "plus.circle.fill")
                                    .foregroundStyle(Color.accentColor)
                                    .imageScale(.medium)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Auto-hide \(key)")
                        .accessibilityIdentifier("auto-hide-suggest-\(key)")
                    } else {
                        Text(key)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Properties")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Couldn’t save auto-hide properties", isPresented: $showSaveError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
    }

    private func addTypedKey() {
        guard canAddTypedKey else { return }
        if addKey(trimmedNewKey) {
            newKey = ""
        }
    }

    @discardableResult
    private func addKey(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = NoteDocument.normalizedKey(trimmed)
        guard !id.isEmpty, !keys.contains(where: { NoteDocument.normalizedKey($0) == id }) else {
            return false
        }
        return saveKeys(keys + [trimmed])
    }

    private func removeKey(_ key: String) {
        let id = NoteDocument.normalizedKey(key)
        let updated = keys.filter { NoteDocument.normalizedKey($0) != id }
        saveKeys(updated)
    }

    @discardableResult
    private func saveKeys(_ updated: [String]) -> Bool {
        do {
            try sync.setAutoHideProperties(updated)
            UISelectionFeedbackGenerator().selectionChanged()
            return true
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            showSaveError = true
            return false
        }
    }
}

// MARK: - Shared Badges & Folder Picker

enum SettingsSidebarMetrics {
    static var iconBadgeSize: CGFloat {
        DevicePlatform.isMac ? 20 : 24
    }

    static var rowSpacing: CGFloat {
        DevicePlatform.isMac ? 8 : 10
    }

    static var minRowHeight: CGFloat? {
        DevicePlatform.isMac ? 32 : nil
    }

    static var rowInsets: EdgeInsets? {
        DevicePlatform.isMac ? EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8) : nil
    }
}

extension View {
    @ViewBuilder
    func settingsSidebarRowInsets() -> some View {
        if let insets = SettingsSidebarMetrics.rowInsets {
            listRowInsets(insets)
        } else {
            self
        }
    }

    @ViewBuilder
    func settingsSidebarRowHeight() -> some View {
        if let minHeight = SettingsSidebarMetrics.minRowHeight {
            environment(\.defaultMinListRowHeight, minHeight)
        } else {
            self
        }
    }
}

struct SettingsIconBadge: View {
    let systemImage: String
    let color: Color
    var size: CGFloat = 29
    @ScaledMetric(relativeTo: .body) private var scaledDelta: CGFloat = 0

    private var clampedSize: CGFloat {
        let floor = min(size, 24)
        return min(max(size + scaledDelta, floor), 40)
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: clampedSize * 0.24, style: .continuous)
                .fill(color)
            Image(systemName: systemImage)
                .resizable()
                .scaledToFit()
                .frame(width: clampedSize * 0.56, height: clampedSize * 0.56)
                .foregroundStyle(.white)
        }
        .frame(width: clampedSize, height: clampedSize)
        .accessibilityHidden(true)
    }
}

struct MemberAvatarView: View {
    let name: String
    var avatarData: Data? = nil
    let size: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    private var initials: String {
        AvatarInitials.from(name)
    }

    private func renderedAvatar() -> UIImage {
        let style: UIUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        let traits = UITraitCollection(userInterfaceStyle: style)
        let color = CollaboratorColor.forName(name)
        let labelColor = UIColor.label.resolvedColor(with: traits)
        let bounds = CGRect(origin: .zero, size: CGSize(width: size, height: size))
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: bounds.size, format: format)
        return renderer.image { _ in
            let circle = UIBezierPath(ovalIn: bounds.insetBy(dx: 0.75, dy: 0.75))
            color.withAlphaComponent(0.20).setFill()
            circle.fill()
            color.withAlphaComponent(0.45).setStroke()
            circle.lineWidth = 1.25
            circle.stroke()

            let baseDescriptor = UIFont.systemFont(ofSize: size * 0.40, weight: .semibold).fontDescriptor
            let descriptor = baseDescriptor.withDesign(.rounded) ?? baseDescriptor
            let font = UIFont(descriptor: descriptor, size: size * 0.40)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: labelColor,
            ]
            let text = initials as NSString
            let textSize = text.size(withAttributes: attrs)
            let origin = CGPoint(
                x: bounds.midX - textSize.width / 2,
                y: bounds.midY - textSize.height / 2
            )
            text.draw(at: origin, withAttributes: attrs)
        }
    }

    var body: some View {
        if let photo = WorkspaceMedia.avatarImage(for: avatarData) {
            Image(uiImage: photo)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(Circle())
                .overlay(
                    Circle()
                        .strokeBorder(Color(.separator).opacity(0.35), lineWidth: 0.75)
                )
                .accessibilityHidden(true)
        } else {
            Image(uiImage: renderedAvatar())
                .resizable()
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

struct ChooseNotesFolderButton: View {
    var title: String = "Choose Folder…"
    let action: (Result<URL?, Error>) -> Void
    @State private var isChoosing = false

    var body: some View {
        Button(title) { isChoosing = true }
            .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.folder]) {
                action($0.map(Optional.some))
            }
    }
}

struct EditorSettingsView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    @ObservedObject var preferences: EditorPreferencesStore
    @ObservedObject var keymap: KeymapStore
    @State private var errorMessage: String?

    #if targetEnvironment(macCatalyst)
    private static let navigationModifierChordChoices: [NavigationModifiers?] = [
        nil,
        [.command],
        [.shift],
        [.option],
        [.control],
        [.command, .shift],
        [.command, .option],
        [.shift, .option],
        [.control, .shift],
        [.control, .option],
    ]
    #endif

    private var currentAppFont: FontSetting {
        store.appFontSetting
    }

    private var currentAppHeadingFont: HeadingFontSetting {
        store.appHeadingFontSetting
    }

    private var currentAppFontSize: FontSizeSetting {
        store.appFontSizeSetting
    }

    private struct PathOverrideEntry: Identifiable {
        let scopePath: String
        let resolved: ResolvedAppearance
        var id: String { scopePath }
    }

    private var activePathOverrideScopes: [PathOverrideEntry] {
        var scopes = Set<String>()
        for (dirPath, node) in store.sharedPathSettings {
            let normDir = LayeredSettingsResolver.normalizePath(dirPath)
            if node.hasAppearanceOverrides {
                scopes.insert(normDir)
            }
            for (stem, child) in node.childrenMap where child.hasAppearanceOverrides {
                let childPath = normDir == "/" ? "/\(stem)" : "\(normDir)/\(stem)"
                scopes.insert(LayeredSettingsResolver.normalizePath(childPath))
            }
        }
        return scopes.sorted().map { scope in
            PathOverrideEntry(scopePath: scope, resolved: store.resolvedAppearance(forScopePath: scope))
        }
    }

    var body: some View {
        List {
            Section {
                NavigationLink {
                    FontPickerView(title: "Body Font", selectedFont: currentAppFont) { font in
                        errorMessage = nil
                        do {
                            try store.setAppFont(font)
                        } catch {
                            errorMessage = "Couldn’t save font."
                        }
                    }
                } label: {
                    LabeledContent("Body Font", value: currentAppFont.displayName)
                }
                .accessibilityIdentifier("appearance-font-picker")

                NavigationLink {
                    HeadingFontPickerView(selectedFont: currentAppHeadingFont, bodyFont: currentAppFont) { headingFont in
                        errorMessage = nil
                        do {
                            try store.setAppHeadingFont(headingFont)
                        } catch {
                            errorMessage = "Couldn’t save heading font."
                        }
                    }
                } label: {
                    LabeledContent("Heading Font", value: currentAppHeadingFont.displayName)
                }
                .accessibilityIdentifier("appearance-heading-font-picker")

                FontSizeMenuRow(selection: Binding(
                    get: { currentAppFontSize },
                    set: { newSize in
                        errorMessage = nil
                        do {
                            try store.setAppFontSize(newSize)
                            UISelectionFeedbackGenerator().selectionChanged()
                        } catch {
                            errorMessage = "Couldn’t save font size."
                        }
                    }
                ))
            }

            AppearancePreviewSection(appearance: store.appAppearanceSettings)

            if !activePathOverrideScopes.isEmpty {
                Section("Overrides") {
                    ForEach(activePathOverrideScopes) { entry in
                        let isDir = isScopePathDirectory(entry.scopePath)
                        NavigationLink {
                            PathAppearanceContentView(
                                store: store,
                                sync: sync,
                                target: SettingsPathTarget(
                                    scopePath: entry.scopePath,
                                    isDirectory: isDir,
                                    displayTitle: entry.scopePath == "/" ? (store.groupName ?? "Workspace") : entry.scopePath
                                )
                            )
                        } label: {
                            HStack(spacing: 12) {
                                Text(entry.scopePath == "/" ? (store.groupName ?? "Workspace") : entry.scopePath)
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                Text(overrideSummary(for: entry.resolved))
                                    .foregroundStyle(HighContrastTint.secondaryText)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }

            #if targetEnvironment(macCatalyst)
            Section("Toolbar") {
                Picker("Mac Editor Toolbar", selection: $preferences.toolbarPlacement) {
                    ForEach(MacEditorToolbarPlacement.allCases) { placement in
                        Text(placement.displayName).tag(placement)
                    }
                }
                .accessibilityIdentifier("settings-editor-toolbar-picker")
            }

            Section("Navigation Modifiers") {
                ForEach(NavigationModifierAction.allCases) { action in
                    navigationModifierRow(for: action)
                }
                if keymap.hasCustomizedNavigationModifiers {
                    Button("Reset Navigation Modifiers") {
                        keymap.resetNavigationModifiers()
                    }
                    .accessibilityIdentifier("hotkeys-reset-navigation-modifiers")
                }
            }
            #endif

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Editor")
        .navigationBarTitleDisplayMode(.inline)
    }

    #if targetEnvironment(macCatalyst)
    @ViewBuilder
    private func navigationModifierRow(for action: NavigationModifierAction) -> some View {
        let current = keymap.navigationModifiers.modifiers(for: action)
        let choices: [NavigationModifiers?] = {
            if let current, !Self.navigationModifierChordChoices.contains(current) {
                return Self.navigationModifierChordChoices + [current]
            }
            return Self.navigationModifierChordChoices
        }()
        let selection = Binding<NavigationModifiers?>(
            get: { keymap.navigationModifiers.modifiers(for: action) },
            set: { keymap.setNavigationModifiers($0, for: action) }
        )

        Picker(selection: selection) {
            ForEach(choices, id: \.self) { choice in
                if let choice {
                    Text(choice.displaySymbols)
                        .tag(Optional(choice))
                } else {
                    Text("None")
                        .tag(Optional<NavigationModifiers>.none)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(action.title)
                    if current != action.defaultModifiers {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                            .accessibilityLabel("Customized")
                    }
                }
                Text("Open \(action.feedforwardSuffix)")
                    .font(.caption)
                    .foregroundStyle(HighContrastTint.secondaryText)
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("hotkey-nav-modifier-\(action.rawValue)")
    }
    #endif

    private func isScopePathDirectory(_ scopePath: String) -> Bool {
        if scopePath == "/" { return true }
        let normalized = LayeredSettingsResolver.normalizePath(scopePath).lowercased()
        if store.sharedPathSettings.keys.contains(where: {
            LayeredSettingsResolver.normalizePath($0).lowercased() == normalized
        }) {
            return true
        }
        let dirPrefix = normalized.dropFirst() + "/"
        return store.paths.contains { $0.lowercased().hasPrefix(dirPrefix) }
    }

    private func overrideSummary(for resolved: ResolvedAppearance) -> String {
        var parts: [String] = []
        if let body = resolved.bodyFont.explicitShared {
            parts.append(body.displayName)
        }
        if let heading = resolved.headingFont.explicitShared {
            parts.append("Headings: \(heading.displayName)")
        }
        if let size = resolved.fontSize.explicitShared {
            parts.append(size.displayName)
        }
        return parts.joined(separator: " · ")
    }
}

struct FontSizeMenuRow: View {
    @Binding var selection: FontSizeSetting

    var body: some View {
        Menu {
            Picker("Font Size", selection: $selection) {
                ForEach(FontSizeSetting.allCases) { size in
                    Text(size.displayName).tag(size)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            LabeledContent {
                HStack(spacing: 4) {
                    Text(selection.displayName)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote.weight(.semibold))
                }
                .foregroundStyle(HighContrastTint.secondaryText)
            } label: {
                Text("Font Size")
                    .foregroundStyle(.primary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Font Size")
        .accessibilityValue(selection.displayName)
        .accessibilityIdentifier("appearance-font-size-picker")
    }
}

struct AppearancePreviewSection: View {
    let appearance: AppearanceSettings

    var body: some View {
        Section("Preview") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Heading")
                    .font(Font(AppearanceTypography.headingUIFont(for: appearance, level: 2)))
                    .foregroundStyle(.primary)
                Text("The quick brown fox jumps over the lazy dog.")
                    .font(AppearanceTypography.swiftUIFont(
                        for: appearance.bodyFont,
                        textStyle: .body,
                        fontSize: appearance.fontSize
                    ))
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("appearance-preview")
        }
    }
}

struct FontPickerView: View {
    var title: String = "Body Font"
    let selectedFont: FontSetting
    let onSelect: (FontSetting) -> Void
    @State private var searchText = ""

    private var installedFamilies: [String] {
        let all = AppearanceTypography.installedFontFamilies()
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return all }
        return all.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    private var filteredBuiltIns: [FontSetting] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return FontSetting.presets }
        return FontSetting.presets.filter { $0.displayName.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        List {
            Section {
                ForEach(filteredBuiltIns, id: \.self) { font in
                    fontRow(font)
                }
                ForEach(installedFamilies, id: \.self) { family in
                    fontRow(.custom(family))
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $searchText, prompt: "Search")
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func fontRow(_ font: FontSetting) -> some View {
        let isSelected = (selectedFont == font)
        return Button {
            onSelect(font)
        } label: {
            HStack(spacing: 12) {
                Text(font.displayName)
                    .font(AppearanceTypography.swiftUIFont(for: font, textStyle: .body))
                    .foregroundStyle(.primary)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("app-font-option-\(font.rawValue)")
    }
}

struct HeadingFontPickerView: View {
    let selectedFont: HeadingFontSetting
    let bodyFont: FontSetting
    let onSelect: (HeadingFontSetting) -> Void
    @State private var searchText = ""

    private var matchesSameAsBody: Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        return HeadingFontSetting.sameAsBody.displayName.localizedCaseInsensitiveContains(query)
    }

    private var installedFamilies: [String] {
        let all = AppearanceTypography.installedFontFamilies()
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return all }
        return all.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    private var filteredBuiltIns: [FontSetting] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return FontSetting.presets }
        return FontSetting.presets.filter { $0.displayName.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        List {
            if matchesSameAsBody {
                Section {
                    headingRow(.sameAsBody, previewFont: bodyFont)
                }
            }
            Section {
                ForEach(filteredBuiltIns, id: \.self) { font in
                    headingRow(.font(font), previewFont: font)
                }
                ForEach(installedFamilies, id: \.self) { family in
                    let font = FontSetting.custom(family)
                    headingRow(.font(font), previewFont: font)
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $searchText, prompt: "Search")
        .navigationTitle("Heading Font")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func headingRow(_ option: HeadingFontSetting, previewFont: FontSetting) -> some View {
        let isSelected = (selectedFont == option)
        return Button {
            onSelect(option)
        } label: {
            HStack(spacing: 12) {
                Text(option.displayName)
                    .font(AppearanceTypography.swiftUIFont(for: previewFont, textStyle: .body, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("heading-font-option-\(option.rawValue)")
    }
}
