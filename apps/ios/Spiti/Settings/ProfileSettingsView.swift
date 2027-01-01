import AVFoundation
import SpitiPlatform
import SpitiDesignSystem
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import SpitiCore

// MARK: - Profile Settings

struct ProfileSettingsView: View {
    let store: WorkspaceStore
    let sync: WorkspaceSyncCoordinator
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
