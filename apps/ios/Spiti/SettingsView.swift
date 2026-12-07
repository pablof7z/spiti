import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let changeFolder: (URL?) throws -> Void
    let unlink: () async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var folderError: String?

    private var effectiveDisplayName: String {
        let local = store.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !local.isEmpty { return local }
        let rosterName = store.roster?.currentMember?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return rosterName.isEmpty ? "Set Your Name" : rosterName
    }

    private var memberCount: Int {
        store.roster?.choices.count ?? 0
    }

    private var folderLocation: String {
        guard let url = store.folder?.url else { return "App storage" }
        return DevicePlatform.isMac ? url.path : url.lastPathComponent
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

                if sync.sharingEnabled, sync.isLinked {
                    Section {
                        NavigationLink {
                            GroupSettingsView(
                                store: store,
                                sync: sync,
                                unlink: unlink,
                                onUnlinked: { dismiss() }
                            )
                        } label: {
                            HStack(spacing: 12) {
                                SettingsIconBadge(systemImage: "person.2.fill", color: .blue)
                                Text(store.groupName ?? "Group")
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                if memberCount > 0 {
                                    Text("\(memberCount)")
                                        .foregroundStyle(HighContrastTint.secondaryText)
                                }
                            }
                        }
                        .accessibilityIdentifier("settings-group-row")
                    } header: {
                        Text("Group")
                            .foregroundStyle(HighContrastTint.secondaryText)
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
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("settings-done-button")
                }
            }
        }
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
    let unlink: () async throws -> Void
    let onUnlinked: () -> Void
    @State private var confirmingUnlink = false
    @State private var unlinking = false
    @State private var unlinkFailed = false

    private var members: [HouseholdMember] {
        store.roster?.choices ?? []
    }

    private var groupTitle: String {
        store.groupName ?? "Group"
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
                .accessibilityIdentifier("group-unlink-button")
            } footer: {
                Text("Stops syncing with \(groupTitle) and returns to setup. A private copy of your notes stays backed up on this \(DevicePlatform.deviceName).")
                    .foregroundStyle(HighContrastTint.secondaryText)
            }
        }
        .disabled(unlinking)
        .interactiveDismissDisabled(unlinking)
        .navigationTitle(groupTitle)
        .navigationBarTitleDisplayMode(.inline)
        .alert("Unlink this \(DevicePlatform.deviceName)?", isPresented: $confirmingUnlink) {
            Button("Unlink This \(DevicePlatform.deviceName)", role: .destructive) {
                Task { await unlinkGroup() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This \(DevicePlatform.deviceName) will stop sharing with \(groupTitle) and return to setup. A private copy of its notes stays backed up locally.")
        }
        .alert("Couldn’t unlink this \(DevicePlatform.deviceName)", isPresented: $unlinkFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again after checking that this \(DevicePlatform.deviceName) has enough free storage.")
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
            if sync.canIssueInvite {
                Section {
                    NavigationLink {
                        ShareInviteView(issue: sync.issueInvite)
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemImage: "person.badge.plus", color: .blue)
                            Text("Invite Member")
                                .foregroundStyle(.tint)
                        }
                    }
                    .accessibilityIdentifier("members-invite-button")
                }
            }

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
                } header: {
                    Text(membersHeader)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            }
        }
        .navigationTitle("Members")
        .navigationBarTitleDisplayMode(.inline)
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
