import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: NoteStore
    let credential: InstallationCredential
    let showsApproval: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Display name", text: $name)
                    Button("Save name") {
                        do {
                            try store.setDisplayName(name)
                            name = store.displayName
                            message = "Name saved"
                        } catch {
                            message = "Enter a display name and try saving again."
                        }
                    }
                    .tint(.primary)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if showsApproval {
                    Section {
                        NavigationLink {
                            ShareInviteView(credential: credential)
                        } label: {
                            Label("Invite someone", systemImage: "person.badge.plus")
                        }
                    }
                }
                if let message { Text(message).foregroundStyle(.secondary) }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
            .onAppear { name = store.displayName }
        }
    }
}
