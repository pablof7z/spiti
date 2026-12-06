import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let changeFolder: (URL?) throws -> Void
    let replaceApproval: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var message: String?
    @State private var isError = false
    @State private var saveSuccessTrigger = 0
    @State private var saveErrorTrigger = 0
    @State private var folderError: String?
    @FocusState private var isNameFocused: Bool

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool {
        !trimmedName.isEmpty && trimmedName != store.displayName
    }

    private var folderLocation: String {
        guard let url = store.folder?.url else { return "App storage" }
        return ProcessInfo.processInfo.isiOSAppOnMac ? url.path : url.lastPathComponent
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Notes folder") {
                    Text(folderLocation)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("current-notes-folder")
                    ChooseNotesFolderButton(action: changeNotesFolder)
                    if store.folder != nil {
                        Button("Use app storage") { changeNotesFolder(.success(nil)) }
                    }
                    if let folderError {
                        Text(folderError)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    Text("Display name")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color(.label))
                        .listRowSeparator(.hidden)

                    TextField("Name", text: $name)
                        .textContentType(.name)
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                        .focused($isNameFocused)
                        .onSubmit {
                            if canSave { saveName() } else { isNameFocused = false }
                        }
                        .accessibilityLabel("Display name")

                    Button("Save name", action: saveName)
                        .buttonStyle(SaveButtonStyle(isActive: canSave))
                        .disabled(!canSave)
                } footer: {
                    if let message {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(isError ? Color.red : Color.primary)
                    }
                }

                if sync.canIssueInvite {
                    Section {
                        NavigationLink {
                            ShareInviteView(issue: sync.issueInvite)
                        } label: {
                            Label("Invite someone", systemImage: "person.badge.plus")
                        }
                    }
                } else if sync.status == .approvalRequired {
                    Section {
                        Button {
                            dismiss()
                            replaceApproval()
                        } label: {
                            Label("Open a new invite", systemImage: "person.badge.key")
                        }
                    } footer: {
                        Text("You can keep editing saved notes while sharing is paused.")
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .onAppear {
                name = store.displayName
                message = nil
                isError = false
            }
            .onChange(of: name) { _, _ in
                if !isError, message != nil, trimmedName != store.displayName {
                    message = nil
                }
            }
            .sensoryFeedback(.success, trigger: saveSuccessTrigger)
            .sensoryFeedback(.error, trigger: saveErrorTrigger)
        }
    }

    private func changeNotesFolder(_ result: Result<URL?, Error>) {
        do {
            try changeFolder(result.get())
            dismiss()
        } catch {
            folderError = (error as? NotesFolderError)?.errorDescription
                ?? NotesFolderError.unavailable.errorDescription
        }
    }

    private func saveName() {
        do {
            try store.setDisplayName(name)
            name = store.displayName
            isNameFocused = false
            isError = false
            message = "Name saved"
            saveSuccessTrigger += 1
        } catch {
            isError = true
            message = "Enter a display name and try saving again."
            saveErrorTrigger += 1
        }
    }
}

struct ChooseNotesFolderButton: View {
    let action: (Result<URL?, Error>) -> Void
    @State private var isChoosing = false

    var body: some View {
        Button("Choose folder…") { isChoosing = true }
            .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.folder]) {
                action($0.map(Optional.some))
            }
    }
}

private struct SaveButtonStyle: ButtonStyle {
    let isActive: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(.semibold)
            .foregroundStyle(isActive ? Color.white : Color(.label).opacity(0.72))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                isActive ? HighContrastTint.accent : Color(.systemBackground),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay {
                if !isActive {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color(.opaqueSeparator), lineWidth: 1)
                }
            }
            .opacity(configuration.isPressed && isActive ? 0.85 : 1)
    }
}
