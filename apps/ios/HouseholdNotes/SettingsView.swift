import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let changeFolder: (URL?) throws -> Void
    let joinGroup: () -> Void
    let createGroup: (String, String) throws -> Void
    let unlink: () async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draftName: String?
    @State private var nameError: String?
    @State private var confirmingUnlink = false
    @State private var unlinking = false
    @State private var unlinkFailed = false
    @State private var folderError: String?
    @FocusState private var isNameFocused: Bool

    private var name: Binding<String> {
        Binding {
            draftName ?? store.displayName
        } set: { value in
            draftName = value
            nameError = nil
        }
    }

    private var trimmedName: String {
        name.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasNameEdits: Bool {
        trimmedName != store.displayName
    }

    private var folderLocation: String {
        guard let url = store.folder?.url else { return "App storage" }
        return ProcessInfo.processInfo.isiOSAppOnMac ? url.path : url.lastPathComponent
    }

    var body: some View {
        NavigationStack {
            Form {
                if sync.sharingEnabled {
                    Section {
                        if sync.canIssueInvite {
                            NavigationLink {
                                ShareInviteView(issue: sync.issueInvite)
                            } label: {
                                Text("Invite someone")
                            }
                        }
                        if !sync.isLinked {
                            NavigationLink("Create a Group") {
                                CreateGroupView(displayName: store.displayName, create: createGroup)
                            }
                            Button("Join a Group") {
                                guard saveNameIfNeeded() else { return }
                                dismiss()
                                joinGroup()
                            }
                        }
                        if sync.isLinked {
                            Button("Unlink This iPhone", role: .destructive) {
                                confirmingUnlink = true
                            }
                        }
                    } header: {
                        Text(store.groupName ?? "Group")
                    }
                }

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
                Section("Display name") {
                    TextField("Name", text: name)
                        .textContentType(.name)
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                        .focused($isNameFocused)
                        .onSubmit(done)
                        .accessibilityLabel("Display name")
                    if let nameError {
                        Text(nameError)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(unlinking)
            .interactiveDismissDisabled(unlinking || hasNameEdits)
            .alert("Unlink this iPhone?", isPresented: $confirmingUnlink) {
                Button("Unlink This iPhone", role: .destructive) {
                    Task { await unlinkGroup() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This iPhone will stop sharing with the group and keep a private copy of its notes.")
            }
            .alert("Couldn’t unlink this iPhone", isPresented: $unlinkFailed) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Try again after checking that this iPhone has enough free storage.")
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if hasNameEdits {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                            .disabled(unlinking)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: done)
                        .disabled(unlinking)
                }
            }
        }
    }

    private func unlinkGroup() async {
        guard saveNameIfNeeded() else { return }
        unlinking = true
        defer { unlinking = false }
        do {
            try await unlink()
            dismiss()
        } catch {
            unlinkFailed = true
        }
    }

    private func changeNotesFolder(_ result: Result<URL?, Error>) {
        do {
            let folder = try result.get()
            guard saveNameIfNeeded() else { return }
            try changeFolder(folder)
            dismiss()
        } catch {
            folderError = (error as? NotesFolderError)?.errorDescription
                ?? NotesFolderError.unavailable.errorDescription
        }
    }

    private func done() {
        guard saveNameIfNeeded() else { return }
        dismiss()
    }

    private func saveNameIfNeeded() -> Bool {
        guard hasNameEdits else { return true }
        guard !trimmedName.isEmpty else {
            nameError = "Enter a display name."
            isNameFocused = true
            return false
        }
        do {
            try store.setDisplayName(trimmedName)
            return true
        } catch {
            nameError = "Couldn’t save your display name. Try again."
            return false
        }
    }
}

private struct CreateGroupView: View {
    @State private var name = ""
    @State var displayName: String
    let create: (String, String) throws -> Void
    @State private var failed = false

    var body: some View {
        Form {
            Section {
                TextField("Group name", text: $name)
                    .textInputAutocapitalization(.words)
                TextField("Your name", text: $displayName)
                    .textContentType(.name)
                    .textInputAutocapitalization(.words)
            }
        }
        .navigationTitle("Create a Group")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Create") {
                    do {
                        try create(name, displayName)
                    } catch {
                        failed = true
                    }
                }
                .disabled([name, displayName].contains {
                    $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                })
            }
        }
        .alert("Couldn’t create the group", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check the group name and your name, then try again.")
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
