import AVFoundation
import NotesPeer
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    var agentStore: AgentStore? = nil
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
                            MemberAvatarView(
                                name: effectiveDisplayName,
                                avatarData: store.avatarData,
                                size: 54
                            )
                            VStack(alignment: .leading, spacing: 2) {
                                Text(effectiveDisplayName)
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("Name & Avatar")
                                    .font(.subheadline)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .accessibilityIdentifier("settings-profile-row")
                }

                Section {
                    NavigationLink {
                        AppearanceSettingsView(store: store, sync: sync)
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconBadge(systemImage: "textformat", color: .blue)
                            Text("Appearance")
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            Text(store.appFontSetting.displayName)
                                .foregroundStyle(HighContrastTint.secondaryText)
                        }
                    }
                    .accessibilityIdentifier("settings-appearance-row")
                }

                if sync.sharingEnabled {
                    Section {
                        if !joinedGroups.isEmpty {
                            ForEach(joinedGroups) { entry in
                                let isActive = entry.location == activeGroupLocation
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
                    existingProfileName: defaultNewGroupDisplayName,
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
                agentStore: agentStore,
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
            if existing.location == activeGroupLocation {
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

    init(store: WorkspaceStore, sync: WorkspaceSyncCoordinator) {
        self.store = store
        self.sync = sync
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

    private var canSave: Bool {
        hasEdits && !trimmedName.isEmpty && !nameTooLong && !loadingAvatar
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
        draftAvatarData == nil ? "Add Photo" : "Edit"
    }

    @ViewBuilder
    private var avatarHeaderControl: some View {
        let label = VStack(spacing: 8) {
            ZStack {
                MemberAvatarView(name: previewName, avatarData: draftAvatarData, size: 80)
                if loadingAvatar {
                    Circle()
                        .fill(Color.black.opacity(0.35))
                        .frame(width: 80, height: 80)
                    ProgressView()
                        .tint(.white)
                }
            }
            Text(avatarActionTitle)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .frame(minWidth: 44, minHeight: 32)
                .background(
                    Color(.secondarySystemGroupedBackground),
                    in: Capsule()
                )
        }
        .contentShape(Rectangle())

        if usesPhotoMenu {
            Menu {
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
                        UISelectionFeedbackGenerator().selectionChanged()
                    } label: {
                        Label("Remove Photo", systemImage: "trash")
                    }
                    .accessibilityIdentifier("profile-avatar-remove-photo")
                }
            } label: {
                label
            }
            .disabled(loadingAvatar)
            .accessibilityLabel(draftAvatarData == nil ? "Add profile photo" : "Edit profile photo")
            .accessibilityHint(draftAvatarData == nil ? "Choose a photo for your profile" : "Change or remove your profile photo")
            .accessibilityIdentifier("profile-avatar-button")
        } else {
            Button {
                avatarError = nil
                showingPhotoPicker = true
            } label: {
                label
            }
            .buttonStyle(.plain)
            .disabled(loadingAvatar)
            .accessibilityLabel("Add profile photo")
            .accessibilityHint("Choose a photo for your profile")
            .accessibilityIdentifier("profile-avatar-button")
        }
    }

    var body: some View {
        Form {
            Section {
                VStack(spacing: 8) {
                    avatarHeaderControl
                    if let avatarError {
                        Text(avatarError)
                            .font(.footnote)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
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
                Text("Used across all your groups.")
                    .font(.footnote)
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
            UISelectionFeedbackGenerator().selectionChanged()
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
        UISelectionFeedbackGenerator().selectionChanged()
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
            UISelectionFeedbackGenerator().selectionChanged()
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
            cameraProblem = "No camera is available on this device. Choose a photo from your library instead."
            return
        }
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .restricted {
            cameraProblem = "Camera access is restricted on this device. Choose a photo from your library instead."
            return
        }
        if status == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .video)
        }
        let latest = AVCaptureDevice.authorizationStatus(for: .video)
        guard latest == .authorized else {
            canOpenCameraSettings = (latest == .denied)
            cameraProblem = latest == .restricted
                ? "Camera access is restricted on this device. Choose a photo from your library instead."
                : "Allow camera access in Settings, or choose a photo from your library."
            return
        }
        showingCamera = true
    }
    #endif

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
            try sync.updateProfile(displayName: trimmedName, avatarData: draftAvatarData)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            dismiss()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            nameError = "Couldn’t save your profile. Try again."
        }
    }
}

struct GroupSettingsView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    var agentStore: AgentStore? = nil
    let fallbackGroupName: String?
    let unlink: () async throws -> Void
    let onUnlinked: () -> Void
    @State private var draftGroupName: String
    @State private var draftAgentEndpoint: String = ""
    @State private var groupNameError: String?
    @State private var confirmingUnlink = false
    @State private var showingGroupAppearance = false
    @State private var unlinking = false
    @State private var unlinkFailed = false
    @FocusState private var isGroupNameFocused: Bool

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        agentStore: AgentStore? = nil,
        fallbackGroupName: String?,
        unlink: @escaping () async throws -> Void,
        onUnlinked: @escaping () -> Void
    ) {
        self.store = store
        self.sync = sync
        self.agentStore = agentStore
        self.fallbackGroupName = fallbackGroupName
        self.unlink = unlink
        self.onUnlinked = onUnlinked
        _draftGroupName = State(initialValue: store.groupName ?? "")
        if let rawID = try? store.notes.groupId(), let groupID = UUID(uuidString: rawID) {
            _draftAgentEndpoint = State(initialValue: AgentEndpointPreferences.url(for: groupID).absoluteString)
        }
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

                NavigationLink {
                    GroupPropertiesSettingsView(store: store, sync: sync)
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemImage: "list.bullet.rectangle", color: .indigo)
                        Text("Properties")
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Text("\(store.autoHidePropertyKeys.count)")
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                }
                .accessibilityIdentifier("group-properties-row")

                Button {
                    showingGroupAppearance = true
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemImage: "textformat", color: .blue)
                        Text("Appearance")
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Text(store.resolvedFont(forScopePath: "/").value.displayName)
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                }
                .accessibilityIdentifier("group-appearance-row")
            }

            if let rawID = try? store.notes.groupId(), let groupID = UUID(uuidString: rawID) {
                Section {
                    HStack {
                        Text("Status")
                        Spacer()
                        Text(agentStore?.isPaused == true ? "Paused" : (agentStore?.isOffline == true ? "Offline" : "Connected"))
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                    TextField("https://agent.f7z.io", text: $draftAgentEndpoint)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit {
                            AgentEndpointPreferences.setURLString(draftAgentEndpoint, for: groupID)
                            agentStore?.reloadEndpoint(peer: store.notes)
                        }
                        .accessibilityIdentifier("group-agent-endpoint-field")
                } header: {
                    Text("Household Agent")
                        .foregroundStyle(HighContrastTint.secondaryText)
                } footer: {
                    Text("Authenticates automatically using this device’s household key.")
                        .font(.footnote)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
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
        .sheet(isPresented: $showingGroupAppearance) {
            PathAppearanceSheet(
                store: store,
                sync: sync,
                target: SettingsPathTarget(scopePath: "/", isDirectory: true, displayTitle: "Group Root (/)"),
                defaultScope: .everyoneInGroup
            )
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

struct GroupPropertiesSettingsView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    @State private var newKey = ""
    @State private var errorMessage: String?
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
        let lower = trimmedNewKey.lowercased()
        return keys.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lower }
    }

    private var canAddTypedKey: Bool {
        canEdit && !trimmedNewKey.isEmpty && !newKeyTooLong && !newKeyAlreadyExists
    }

    private var suggestedWorkspaceKeys: [String] {
        let hidden = Set(keys.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        return store.index.allPropertyKeys.filter { key in
            let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !normalized.isEmpty && !hidden.contains(normalized)
        }
    }

    var body: some View {
        Form {
            Section {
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
                            .onChange(of: newKey) { _, _ in errorMessage = nil }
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
                } else if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            } header: {
                Text("Auto-hide")
                    .foregroundStyle(HighContrastTint.secondaryText)
            } footer: {
                Text("Hidden in the note preview under the title, and shown when the properties editor is open. Synced across this group.")
                    .font(.footnote)
                    .foregroundStyle(HighContrastTint.secondaryText)
            }

            if canEdit && !suggestedWorkspaceKeys.isEmpty {
                Section {
                    ForEach(suggestedWorkspaceKeys, id: \.self) { suggestion in
                        Button {
                            addKey(suggestion)
                        } label: {
                            HStack(spacing: 12) {
                                Text(suggestion)
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                Image(systemName: "plus.circle.fill")
                                    .foregroundStyle(Color.accentColor)
                                    .imageScale(.medium)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Auto-hide \(suggestion)")
                        .accessibilityIdentifier("auto-hide-suggest-\(suggestion)")
                    }
                } header: {
                    Text("In This Workspace")
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            }
        }
        .navigationTitle("Properties")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func addTypedKey() {
        guard canAddTypedKey else { return }
        addKey(trimmedNewKey)
        newKey = ""
    }

    private func addKey(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let lower = trimmed.lowercased()
        guard !keys.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == lower }) else {
            return
        }
        var updated = keys
        updated.append(trimmed)
        saveKeys(updated)
    }

    private func removeKey(_ key: String) {
        let lower = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let updated = keys.filter { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != lower }
        saveKeys(updated)
    }

    private func saveKeys(_ updated: [String]) {
        do {
            try sync.setAutoHideProperties(updated)
            errorMessage = nil
            UISelectionFeedbackGenerator().selectionChanged()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            errorMessage = "Couldn’t save auto-hide properties. Try again."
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
                        let avatar = (isCurrent ? store.avatarData : nil) ?? member.avatarData
                        HStack(spacing: 12) {
                            MemberAvatarView(name: member.name, avatarData: avatar, size: 36)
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
    var avatarData: Data? = nil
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

struct AppearanceSettingsView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    @State private var searchText = ""
    @State private var editingPathTarget: SettingsPathTarget?
    @State private var errorMessage: String?

    private var currentAppFont: FontSetting {
        store.appFontSetting
    }

    private var installedFamilies: [String] {
        let all = AppearanceTypography.installedFontFamilies()
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return all }
        return all.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    private var activePathOverrideScopes: [(scopePath: String, personal: FontSetting?, shared: FontSetting?)] {
        var scopes = Set<String>()
        if let personalMap = store.localSettings.groupPaths[store.settingsGroupKey] {
            for (path, node) in personalMap where node.appearanceFont != nil {
                scopes.insert(LayeredSettingsResolver.normalizePath(path))
            }
        }
        for (dirPath, node) in store.sharedPathSettings {
            let normDir = LayeredSettingsResolver.normalizePath(dirPath)
            if node.appearanceFont != nil {
                scopes.insert(normDir)
            }
            for (stem, child) in node.childrenMap where child.appearanceFont != nil {
                let childPath = normDir == "/" ? "/\(stem)" : "\(normDir)/\(stem)"
                scopes.insert(LayeredSettingsResolver.normalizePath(childPath))
            }
        }
        return scopes.sorted().map { scope in
            let resolved = store.resolvedFont(forScopePath: scope)
            return (scope, resolved.explicitPersonal, resolved.explicitShared)
        }
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Heading Preview")
                        .font(AppearanceTypography.swiftUIFont(for: currentAppFont, textStyle: .title3, weight: .bold))
                    Text("The quick brown fox jumps over the lazy dog. 0123456789")
                        .font(AppearanceTypography.swiftUIFont(for: currentAppFont, textStyle: .body))
                }
                .padding(.vertical, 4)
            } header: {
                Text("Preview")
            } footer: {
                Text("App-level font applies across Spiti+ unless a deeper path overrides it. Leaving it on System Default lets each group’s root setting apply.")
            }

            Section("Font Presets") {
                ForEach(FontSetting.presets, id: \.self) { preset in
                    fontRow(preset)
                }
            }
            .accessibilityIdentifier("appearance-font-picker")

            if !activePathOverrideScopes.isEmpty {
                Section("Active Path Overrides") {
                    ForEach(activePathOverrideScopes, id: \.scopePath) { entry in
                        Button {
                            editingPathTarget = SettingsPathTarget(
                                scopePath: entry.scopePath,
                                isDirectory: entry.scopePath == "/" || store.sharedPathSettings.keys.contains {
                                    LayeredSettingsResolver.normalizePath($0).lowercased() == entry.scopePath.lowercased()
                                },
                                displayTitle: entry.scopePath == "/" ? "Group Root (/)" : entry.scopePath
                            )
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.scopePath == "/" ? "Group Root (/)" : entry.scopePath)
                                        .foregroundStyle(.primary)
                                    Text(overrideSubtitle(personal: entry.personal, shared: entry.shared))
                                        .font(.caption)
                                        .foregroundStyle(HighContrastTint.secondaryText)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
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

            Section("Installed Fonts") {
                ForEach(installedFamilies, id: \.self) { family in
                    fontRow(.custom(family))
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $searchText, prompt: "Search fonts (e.g. PT Mono)")
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: Binding(
            get: { editingPathTarget.map { IdentifiablePathTarget(target: $0) } },
            set: { editingPathTarget = $0?.target }
        )) { wrapped in
            PathAppearanceSheet(
                store: store,
                sync: sync,
                target: wrapped.target,
                defaultScope: .onlyForMe
            )
        }
    }

    private func overrideSubtitle(personal: FontSetting?, shared: FontSetting?) -> String {
        var parts: [String] = []
        if let personal { parts.append("Only for Me: \(personal.displayName)") }
        if let shared { parts.append("Shared: \(shared.displayName)") }
        return parts.joined(separator: " · ")
    }

    private func fontRow(_ font: FontSetting) -> some View {
        let isSelected = (currentAppFont == font)
        return Button {
            errorMessage = nil
            do {
                try store.setAppFont(font)
            } catch {
                errorMessage = "Couldn’t save app appearance."
            }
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
        }
        .accessibilityIdentifier("app-font-option-\(font.rawValue)")
    }
}

private struct IdentifiablePathTarget: Identifiable {
    let target: SettingsPathTarget
    var id: String { target.scopePath }
}
