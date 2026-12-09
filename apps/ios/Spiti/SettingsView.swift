import NotesPeer
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation?
    let fallbackGroupName: String?
    let changeFolder: (URL?) throws -> Void
    let switchGroup: (JoinedGroupEntry) async throws -> Void
    let createGroup: (String, String) throws -> Void
    let joinGroup: (NotesInvite) async throws -> Void
    let unlink: () async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var folderError: String?
    @State private var showingCreateGroup = false
    @State private var showingJoinGroup = false
    @State private var joiningGroup = false
    @State private var switchingLocation: WorkspaceLocation?
    @State private var groupActionError: String?

    private var effectiveDisplayName: String {
        let local = store.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !local.isEmpty { return local }
        let rosterName = store.roster?.currentMember?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return rosterName.isEmpty ? "Set Your Name" : rosterName
    }

    private var defaultNewGroupDisplayName: String {
        let local = store.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !local.isEmpty { return local }
        return store.roster?.currentMember?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var memberCount: Int {
        store.roster?.choices.count ?? 0
    }

    private var folderLocation: String {
        guard let url = store.folder?.url else { return "App storage" }
        return DevicePlatform.isMac ? url.path : url.lastPathComponent
    }

    private func memberCountLabel(_ count: Int) -> String {
        count == 1 ? "1 member" : "\(count) members"
    }

    private func activeGroupSubtitle(count: Int) -> String {
        count > 0 ? "Active · \(memberCountLabel(count))" : "Active"
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        ProfileSettingsView(store: store, sync: sync)
                    } label: {
                        HStack(spacing: 14) {
                            MemberAvatarView(name: effectiveDisplayName, size: 54)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(effectiveDisplayName)
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("Profile & Display Name")
                                    .font(.subheadline)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .accessibilityIdentifier("settings-profile-row")
                }

                if sync.sharingEnabled {
                    Section {
                        if !joinedGroups.isEmpty {
                            ForEach(joinedGroups) { entry in
                                let isActive = (entry.location == activeGroupLocation) && (store.folder == nil)
                                if isActive {
                                    let activeName = store.groupName ?? entry.name
                                    let activeCount = memberCount > 0 ? memberCount : entry.memberCount
                                    activeGroupRow(name: activeName, count: activeCount)
                                } else {
                                    inactiveGroupRow(entry)
                                }
                            }
                        } else if sync.isLinked {
                            activeGroupRow(name: store.groupName ?? "Group", count: memberCount)
                        }
                    } header: {
                        HStack(spacing: 8) {
                            Text("Groups")
                                .foregroundStyle(HighContrastTint.secondaryText)
                            Spacer(minLength: 8)
                            Menu {
                                Button {
                                    showingCreateGroup = true
                                } label: {
                                    Label("Create a Group", systemImage: "plus.circle")
                                }
                                .accessibilityIdentifier("settings-menu-create-group")

                                Button {
                                    showingJoinGroup = true
                                } label: {
                                    Label("Join a Group", systemImage: "qrcode.viewfinder")
                                }
                                .accessibilityIdentifier("settings-menu-join-group")
                            } label: {
                                Image(systemName: "plus")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(Color.accentColor)
                                    .frame(minWidth: 44, minHeight: 28, alignment: .trailing)
                                    .contentShape(Rectangle())
                            }
                            .textCase(nil)
                            .disabled(joiningGroup || switchingLocation != nil)
                            .accessibilityLabel("Add Group")
                            .accessibilityHint("Create or join a household group")
                            .accessibilityIdentifier("settings-add-group-button")
                        }
                    }
                }

                if DevicePlatform.isMac {
                    Section {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemImage: "folder.fill", color: .orange)
                            Text(folderLocation)
                                .foregroundStyle(HighContrastTint.secondaryText)
                                .accessibilityIdentifier("current-notes-folder")
                        }
                        ChooseNotesFolderButton(action: changeNotesFolder)
                        if store.folder != nil {
                            Button("Use App Storage") { changeNotesFolder(.success(nil)) }
                        }
                        if let folderError {
                            Text(folderError)
                                .font(.footnote)
                                .foregroundStyle(HighContrastTint.secondaryText)
                        }
                    } header: {
                        Text("Notes Folder")
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.large)
            .navigationDestination(isPresented: $showingCreateGroup) {
                CreateGroupView(
                    displayName: defaultNewGroupDisplayName,
                    create: createGroup,
                    onCreated: { dismiss() }
                )
            }
            .navigationDestination(isPresented: $showingJoinGroup) {
                InviteWelcomeView(
                    accept: acceptJoinFromSettings,
                    onInvalidPaste: {
                        groupActionError = "Clipboard doesn’t contain a Spiti+ invite link."
                    }
                )
                .disabled(joiningGroup)
                .safeAreaInset(edge: .bottom) {
                    if joiningGroup {
                        ProgressView("Joining group…")
                            .padding()
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("settings-done-button")
                }
            }
            .alert("Group", isPresented: Binding(
                get: { groupActionError != nil },
                set: { if !$0 { groupActionError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(groupActionError ?? "")
            }
        }
    }

    private func activeGroupRow(name: String, count: Int) -> some View {
        NavigationLink {
            GroupSettingsView(
                store: store,
                sync: sync,
                fallbackGroupName: fallbackGroupName,
                unlink: unlink,
                onUnlinked: { dismiss() }
            )
        } label: {
            HStack(spacing: 12) {
                SettingsIconBadge(systemImage: "house.fill", color: .blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(activeGroupSubtitle(count: count))
                        .font(.footnote)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
                .padding(.vertical, 2)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens group settings")
        .accessibilityIdentifier("settings-group-row")
    }

    private func inactiveGroupRow(_ entry: JoinedGroupEntry) -> some View {
        Button {
            Task { await selectInactiveGroup(entry) }
        } label: {
            HStack(spacing: 12) {
                SettingsIconBadge(systemImage: "house.fill", color: Color(.systemGray))
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name)
                        .foregroundStyle(.primary)
                    if entry.memberCount > 0 {
                        Text(memberCountLabel(entry.memberCount))
                            .font(.footnote)
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                }
                .padding(.vertical, 2)
                Spacer(minLength: 8)
                if switchingLocation == entry.location {
                    ProgressView()
                }
            }
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
        .disabled(switchingLocation != nil || joiningGroup)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Switches to this group")
        .accessibilityIdentifier("settings-inactive-group-row-\(entry.location.storageIdentifier)")
    }

    private func selectInactiveGroup(_ entry: JoinedGroupEntry) async {
        switchingLocation = entry.location
        defer { switchingLocation = nil }
        do {
            try await switchGroup(entry)
            UISelectionFeedbackGenerator().selectionChanged()
            dismiss()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            groupActionError = error.localizedDescription
        }
    }

    @discardableResult
    private func acceptJoinFromSettings(_ url: URL) -> Bool {
        guard !joiningGroup else { return false }
        guard let invite = NotesInvite(url: url) else {
            groupActionError = "This code or link isn’t a Spiti+ invite."
            return false
        }
        if let info = inspectInvite(token: invite.token),
           let groupID = UUID(uuidString: info.groupId),
           let existing = joinedGroups.first(where: { $0.groupID == groupID }) {
            if existing.location == activeGroupLocation && store.folder == nil {
                groupActionError = "You’re already in “\(existing.name)”."
                return false
            }
            Task {
                await selectInactiveGroup(existing)
            }
            return true
        }
        joiningGroup = true
        Task {
            defer { joiningGroup = false }
            do {
                try await joinGroup(invite)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                dismiss()
            } catch WorkspaceError.InvalidInvite {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                groupActionError = "This invite is for a different workspace."
            } catch WorkspaceError.ApprovalRequired {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                groupActionError = "This invite may have been removed from the group. Try again when a group member is online."
            } catch let switchError as GroupSwitchError {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                groupActionError = switchError.errorDescription
            } catch {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                groupActionError = "Couldn’t reach a peer in this group. Try again when a member has Spiti+ open."
            }
        }
        return true
    }

    private func changeNotesFolder(_ result: Result<URL?, Error>) {
        do {
            let folder = try result.get()
            try changeFolder(folder)
            dismiss()
        } catch {
            folderError = (error as? NotesFolderError)?.errorDescription
                ?? NotesFolderError.unavailable.errorDescription
        }
    }
}

struct ProfileSettingsView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    @Environment(\.dismiss) private var dismiss
    @State private var draftName: String
    @State private var nameError: String?
    @FocusState private var isNameFocused: Bool

    init(store: WorkspaceStore, sync: WorkspaceSyncCoordinator) {
        self.store = store
        self.sync = sync
        let initial = store.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (store.roster?.currentMember?.name ?? "")
            : store.displayName
        _draftName = State(initialValue: initial)
    }

    private var savedName: String {
        let local = store.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !local.isEmpty { return local }
        return store.roster?.currentMember?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var trimmedName: String {
        draftName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var nameTooLong: Bool {
        trimmedName.utf8.count > NotesInvite.maxNameUTF8Bytes
    }

    private var hasEdits: Bool {
        trimmedName != savedName
    }

    private var canSave: Bool {
        hasEdits && !trimmedName.isEmpty && !nameTooLong
    }

    private var previewName: String {
        trimmedName.isEmpty ? (savedName.isEmpty ? "?" : savedName) : trimmedName
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 10) {
                    MemberAvatarView(name: previewName, size: 76)
                    Text(trimmedName.isEmpty ? "Your Name" : trimmedName)
                        .font(.headline)
                        .foregroundStyle(trimmedName.isEmpty ? .secondary : .primary)
                        .multilineTextAlignment(.center)
                    Text("This \(DevicePlatform.deviceName)")
                        .font(.subheadline)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .listRowBackground(Color.clear)

            Section {
                TextField("Display name", text: $draftName)
                    .textContentType(.name)
                    .textInputAutocapitalization(.words)
                    .submitLabel(.done)
                    .focused($isNameFocused)
                    .onSubmit(save)
                    .onChange(of: draftName) { _, _ in nameError = nil }
                    .accessibilityLabel("Display name")
                    .accessibilityIdentifier("profile-display-name-field")
                if nameTooLong {
                    Text("Shorten your display name to save.")
                        .font(.footnote)
                        .foregroundStyle(HighContrastTint.secondaryText)
                } else if let nameError {
                    Text(nameError)
                        .font(.footnote)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            } header: {
                Text("Display Name")
                    .foregroundStyle(HighContrastTint.secondaryText)
            } footer: {
                Text("Shown to household members in the group roster and while editing notes together.")
                    .foregroundStyle(HighContrastTint.secondaryText)
            }
        }
        .navigationTitle("Profile")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if canSave {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .accessibilityIdentifier("profile-save-button")
                }
            }
        }
    }

    private func save() {
        guard !trimmedName.isEmpty else {
            nameError = "Enter a display name."
            isNameFocused = true
            return
        }
        guard !nameTooLong else {
            nameError = "Shorten your display name to save."
            return
        }
        guard hasEdits else {
            dismiss()
            return
        }
        do {
            try sync.updateDisplayName(trimmedName)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            dismiss()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            nameError = "Couldn’t save your display name. Try again."
        }
    }
}

struct GroupSettingsView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let fallbackGroupName: String?
    let unlink: () async throws -> Void
    let onUnlinked: () -> Void
    @State private var draftGroupName: String
    @State private var groupNameError: String?
    @State private var confirmingUnlink = false
    @State private var unlinking = false
    @State private var unlinkFailed = false
    @FocusState private var isGroupNameFocused: Bool

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        fallbackGroupName: String?,
        unlink: @escaping () async throws -> Void,
        onUnlinked: @escaping () -> Void
    ) {
        self.store = store
        self.sync = sync
        self.fallbackGroupName = fallbackGroupName
        self.unlink = unlink
        self.onUnlinked = onUnlinked
        _draftGroupName = State(initialValue: store.groupName ?? "")
    }

    private var members: [HouseholdMember] {
        store.roster?.choices ?? []
    }

    private var savedGroupName: String {
        (store.groupName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var groupTitle: String {
        savedGroupName.isEmpty ? "Group" : savedGroupName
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

    private var canSaveGroupName: Bool {
        sync.canRenameGroup && hasGroupNameEdits && !trimmedGroupName.isEmpty && !groupNameTooLong
    }

    private var unlinkFooterText: String {
        if let fallbackGroupName {
            return "Stops syncing with \(groupTitle) and switches to \(fallbackGroupName). A private copy of your notes stays backed up on this \(DevicePlatform.deviceName)."
        }
        return "Stops syncing with \(groupTitle) and returns to setup. A private copy of your notes stays backed up on this \(DevicePlatform.deviceName)."
    }

    private var unlinkAlertMessage: String {
        if let fallbackGroupName {
            return "This \(DevicePlatform.deviceName) will stop sharing with \(groupTitle) and switch to \(fallbackGroupName). A private copy of its notes stays backed up locally."
        }
        return "This \(DevicePlatform.deviceName) will stop sharing with \(groupTitle) and return to setup. A private copy of its notes stays backed up locally."
    }

    var body: some View {
        Form {
            if sync.status == .approvalRequired {
                Section {
                    Label(
                        "Sharing paused. Unlink this \(DevicePlatform.deviceName) to join again.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.footnote)
                    .foregroundStyle(.primary)
                }
            }

            Section {
                TextField("Group name", text: $draftGroupName)
                    .textInputAutocapitalization(.words)
                    .submitLabel(.done)
                    .focused($isGroupNameFocused)
                    .disabled(!sync.canRenameGroup)
                    .onSubmit(saveGroupName)
                    .onChange(of: draftGroupName) { _, _ in groupNameError = nil }
                    .accessibilityLabel("Group name")
                    .accessibilityIdentifier("group-name-field")
                if groupNameTooLong {
                    Text("Shorten the group name to save.")
                        .font(.footnote)
                        .foregroundStyle(HighContrastTint.secondaryText)
                } else if let groupNameError {
                    Text(groupNameError)
                        .font(.footnote)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            } header: {
                Text("Group Name")
                    .foregroundStyle(HighContrastTint.secondaryText)
            } footer: {
                Text("Visible to all members of this group.")
                    .font(.footnote)
                    .foregroundStyle(HighContrastTint.secondaryText)
            }

            Section {
                NavigationLink {
                    GroupMembersView(store: store, sync: sync)
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemImage: "person.2.fill", color: .green)
                        Text("Members")
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Text("\(members.count)")
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                }
                .accessibilityIdentifier("group-members-row")
            }

            Section {
                Button("Unlink This \(DevicePlatform.deviceName)", role: .destructive) {
                    confirmingUnlink = true
                }
                .foregroundStyle(HighContrastTint.overdueText)
                .accessibilityIdentifier("group-unlink-button")
            } footer: {
                Text(unlinkFooterText)
                    .font(.footnote)
                    .foregroundStyle(HighContrastTint.secondaryText)
            }
        }
        .disabled(unlinking)
        .interactiveDismissDisabled(unlinking)
        .navigationTitle(groupTitle)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: store.groupName) { _, updated in
            if !isGroupNameFocused, let updated {
                draftGroupName = updated
            }
        }
        .toolbar {
            if canSaveGroupName {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: saveGroupName)
                        .accessibilityIdentifier("group-name-save-button")
                }
            }
        }
        .alert("Unlink this \(DevicePlatform.deviceName)?", isPresented: $confirmingUnlink) {
            Button("Unlink This \(DevicePlatform.deviceName)", role: .destructive) {
                Task { await unlinkGroup() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(unlinkAlertMessage)
        }
        .alert("Couldn’t unlink this \(DevicePlatform.deviceName)", isPresented: $unlinkFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again after checking that this \(DevicePlatform.deviceName) has enough free storage.")
        }
    }

    private func saveGroupName() {
        guard sync.canRenameGroup else { return }
        guard !trimmedGroupName.isEmpty else {
            groupNameError = "Enter a group name."
            isGroupNameFocused = true
            return
        }
        guard !groupNameTooLong else {
            groupNameError = "Shorten the group name to save."
            return
        }
        guard hasGroupNameEdits else {
            isGroupNameFocused = false
            return
        }
        do {
            try sync.renameGroup(trimmedGroupName)
            draftGroupName = trimmedGroupName
            isGroupNameFocused = false
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            groupNameError = "Couldn’t save the group name. Try again."
        }
    }

    private func unlinkGroup() async {
        unlinking = true
        defer { unlinking = false }
        do {
            try await unlink()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onUnlinked()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            unlinkFailed = true
        }
    }
}

struct GroupMembersView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    @State private var showingInvite = false

    private var roster: HouseholdRoster? {
        store.roster
    }

    private var members: [HouseholdMember] {
        roster?.choices ?? []
    }

    private var membersHeader: String {
        members.count == 1 ? "1 Member" : "\(members.count) Members"
    }

    var body: some View {
        Form {
            if let roster, !members.isEmpty {
                Section {
                    ForEach(members) { member in
                        let isCurrent = member.id == roster.currentMemberID
                        HStack(spacing: 12) {
                            MemberAvatarView(name: member.name, size: 36)
                            Text(member.choiceLabel(in: roster))
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            if isCurrent {
                                Text("You")
                                    .font(.subheadline)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier(isCurrent ? "member-row-current" : "member-row-\(member.name)")
                    }
                } footer: {
                    Text(membersHeader)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            }
        }
        .navigationTitle("Members")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showingInvite) {
            ShareInviteView(issue: sync.issueInvite)
        }
        .toolbar {
            if sync.canIssueInvite {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingInvite = true
                    } label: {
                        Label("Invite Member", systemImage: "plus")
                    }
                    .accessibilityIdentifier("members-invite-button")
                }
            }
        }
    }
}

struct SettingsIconBadge: View {
    let systemImage: String
    let color: Color
    @ScaledMetric(relativeTo: .body) private var badgeSize: CGFloat = 29

    private var clampedSize: CGFloat {
        min(max(badgeSize, 26), 40)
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
    let size: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    private var initials: String {
        let parts = name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
        guard let first = parts.first?.first else { return "?" }
        if parts.count >= 2, let last = parts.last?.first {
            return String([first, last]).uppercased()
        }
        return String(first).uppercased()
    }

    private func renderedAvatar() -> UIImage {
        let style: UIUserInterfaceStyle = colorScheme == .dark ? .dark : .light
        let traits = UITraitCollection(userInterfaceStyle: style)
        let color = CollaboratorColor.forName(name.isEmpty ? "?" : name).resolvedColor(with: traits)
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
        Image(uiImage: renderedAvatar())
            .resizable()
            .frame(width: size, height: size)
            .accessibilityHidden(true)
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
