import NotesPeer
import SwiftUI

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

// MARK: - Active Group Settings (Name, Members >, Appearance >, Advanced >)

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
