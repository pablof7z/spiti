import SwiftUI

struct OnboardingView: View {
    let defaultDisplayName: String
    let joining: Bool
    let acceptInvite: (URL) -> Bool
    let onInvalidPaste: () -> Void
    let createGroup: (String, String) async throws -> Void
    let openLocalFolder: ((Result<URL?, Error>) -> Void)?
    @State private var folderError: String?

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: 32) {
                        Spacer(minLength: 24)

                        VStack(spacing: 14) {
                            Image("AppLogo")
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 76, height: 76)
                                .accessibilityHidden(true)

                            VStack(spacing: 6) {
                                Text("Spiti+")
                                    .font(.largeTitle.bold())
                                    .multilineTextAlignment(.center)
                                Text("Shared notes for your household.")
                                    .font(.subheadline)
                                    .foregroundStyle(HighContrastTint.secondaryText)
                                    .multilineTextAlignment(.center)
                            }
                        }

                        VStack(spacing: 12) {
                            NavigationLink {
                                CreateGroupView(
                                    existingProfileName: defaultDisplayName,
                                    create: createGroup
                                )
                            } label: {
                                Label("Create a Workspace", systemImage: "plus.circle.fill")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 14)
                                    .background(
                                        Color.spitiAccent,
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(joining)
                            .accessibilityIdentifier("onboarding-create-group")

                            NavigationLink {
                                InviteWelcomeView(
                                    accept: acceptInvite,
                                    onInvalidPaste: onInvalidPaste
                                )
                                .disabled(joining)
                                .safeAreaInset(edge: .bottom) {
                                    if joining {
                                        ProgressView("Joining workspace…")
                                            .padding()
                                    }
                                }
                            } label: {
                                Label("Join a Workspace", systemImage: "qrcode.viewfinder")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 14)
                                    .background(
                                        Color(.secondarySystemGroupedBackground),
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(joining)
                            .accessibilityIdentifier("onboarding-join-group")

                            if DevicePlatform.isMac, let openLocalFolder {
                                ChooseNotesFolderButton(title: "Open Local Folder…") { result in
                                    folderError = nil
                                    openLocalFolder(result)
                                }
                                .buttonStyle(.borderless)
                                .padding(.top, 4)
                                .disabled(joining)
                                .accessibilityIdentifier("onboarding-open-folder")
                            }

                            if let folderError {
                                Text(folderError)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                        }
                        .frame(maxWidth: 360)

                        if joining {
                            ProgressView("Joining workspace…")
                                .padding(.top, 8)
                        }

                        Spacer(minLength: 24)
                    }
                    .padding(.horizontal, 24)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct CreateGroupView: View {
    private enum Field: Hashable {
        case groupName
        case displayName
    }

    private let existingProfileName: String
    @State private var name = ""
    @State private var displayName: String
    let create: (String, String) async throws -> Void
    var onCreated: () -> Void = {}
    @State private var creating = false
    @State private var failed = false
    @FocusState private var focusedField: Field?

    init(
        existingProfileName: String = "",
        create: @escaping (String, String) async throws -> Void,
        onCreated: @escaping () -> Void = {}
    ) {
        let trimmed = existingProfileName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.existingProfileName = trimmed
        _displayName = State(initialValue: trimmed)
        self.create = create
        self.onCreated = onCreated
    }

    private var needsProfileName: Bool {
        existingProfileName.isEmpty
    }

    private var trimmedGroupName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var effectiveDisplayName: String {
        needsProfileName
            ? displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            : existingProfileName
    }

    private var groupNameTooLong: Bool {
        trimmedGroupName.utf8.count > NotesInvite.maxNameUTF8Bytes
    }

    private var displayNameTooLong: Bool {
        needsProfileName && effectiveDisplayName.utf8.count > NotesInvite.maxNameUTF8Bytes
    }

    private var canCreate: Bool {
        !trimmedGroupName.isEmpty
            && !effectiveDisplayName.isEmpty
            && !groupNameTooLong
            && !displayNameTooLong
    }

    var body: some View {
        Form {
            Section {
                TextField("Workspace name", text: $name)
                    .textInputAutocapitalization(.words)
                    .submitLabel(needsProfileName ? .next : .done)
                    .focused($focusedField, equals: .groupName)
                    .onSubmit {
                        if needsProfileName {
                            focusedField = .displayName
                        } else {
                            submit()
                        }
                    }
                    .accessibilityIdentifier("create-group-name")
                if groupNameTooLong {
                    Text("Shorten the workspace name to continue.")
                        .font(.footnote)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            } header: {
                Text("Workspace")
                    .foregroundStyle(HighContrastTint.secondaryText)
            }

            if needsProfileName {
                Section {
                    TextField("Your name", text: $displayName)
                        .textContentType(.name)
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                        .focused($focusedField, equals: .displayName)
                        .onSubmit(submit)
                        .accessibilityIdentifier("create-group-display-name")
                    if displayNameTooLong {
                        Text("Shorten your display name to continue.")
                            .font(.footnote)
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                } header: {
                    Text("Your Profile")
                        .foregroundStyle(HighContrastTint.secondaryText)
                } footer: {
                    Text("Used across all your workspaces in member rosters, changes, and live editing.")
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            }
        }
        .navigationTitle("Create a Workspace")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if focusedField == nil {
                focusedField = .groupName
            }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Create", action: submit)
                    .disabled(!canCreate || creating)
                    .accessibilityIdentifier("create-group-submit")
            }
        }
        .alert("Couldn’t create the workspace", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(needsProfileName
                ? "Check the workspace name and your name, then try again."
                : "Check the workspace name, then try again.")
        }
    }

    private func submit() {
        guard canCreate, !creating else { return }
        focusedField = nil
        creating = true
        let groupName = trimmedGroupName
        let memberName = effectiveDisplayName
        Task {
            defer { creating = false }
            do {
                try await create(groupName, memberName)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onCreated()
            } catch {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                failed = true
            }
        }
    }
}
