import SwiftUI

struct OnboardingView: View {
    let defaultDisplayName: String
    let joining: Bool
    let acceptInvite: (URL) -> Bool
    let onInvalidPaste: () -> Void
    let createGroup: (String, String) throws -> Void
    let openLocalFolder: ((Result<URL?, Error>) -> Void)?
    @State private var folderError: String?

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                ScrollView {
                    VStack(spacing: 32) {
                        Spacer(minLength: 24)

                        VStack(spacing: 14) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .fill(Color.accentColor)
                                Image(systemName: "house.fill")
                                    .font(.largeTitle.weight(.semibold))
                                    .foregroundStyle(.white)
                            }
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
                                    displayName: defaultDisplayName,
                                    create: createGroup
                                )
                            } label: {
                                Label("Create a Group", systemImage: "plus.circle.fill")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 14)
                                    .background(
                                        Color.accentColor,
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
                                        ProgressView("Joining group…")
                                            .padding()
                                    }
                                }
                            } label: {
                                Label("Join a Group", systemImage: "qrcode.viewfinder")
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
                            ProgressView("Joining group…")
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

    @State private var name = ""
    @State var displayName: String
    let create: (String, String) throws -> Void
    var onCreated: () -> Void = {}
    @State private var failed = false
    @FocusState private var focusedField: Field?

    private var trimmedGroupName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedDisplayName: String {
        displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var groupNameTooLong: Bool {
        trimmedGroupName.utf8.count > NotesInvite.maxNameUTF8Bytes
    }

    private var displayNameTooLong: Bool {
        trimmedDisplayName.utf8.count > NotesInvite.maxNameUTF8Bytes
    }

    private var canCreate: Bool {
        !trimmedGroupName.isEmpty
            && !trimmedDisplayName.isEmpty
            && !groupNameTooLong
            && !displayNameTooLong
    }

    var body: some View {
        Form {
            Section {
                TextField("Group name", text: $name)
                    .textInputAutocapitalization(.words)
                    .submitLabel(.next)
                    .focused($focusedField, equals: .groupName)
                    .onSubmit { focusedField = .displayName }
                    .accessibilityIdentifier("create-group-name")
                if groupNameTooLong {
                    Text("Shorten the group name to continue.")
                        .font(.footnote)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            } header: {
                Text("Group")
                    .foregroundStyle(HighContrastTint.secondaryText)
            }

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
                Text("Shown to household members in the group roster and while editing notes together.")
                    .foregroundStyle(HighContrastTint.secondaryText)
            }
        }
        .navigationTitle("Create a Group")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if focusedField == nil {
                focusedField = .groupName
            }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Create", action: submit)
                    .disabled(!canCreate)
                    .accessibilityIdentifier("create-group-submit")
            }
        }
        .alert("Couldn’t create the group", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check the group name and your name, then try again.")
        }
    }

    private func submit() {
        guard canCreate else { return }
        focusedField = nil
        do {
            try create(trimmedGroupName, trimmedDisplayName)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onCreated()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            failed = true
        }
    }
}
