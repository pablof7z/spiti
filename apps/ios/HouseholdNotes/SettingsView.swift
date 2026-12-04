import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: NoteStore
    @ObservedObject var sync: SyncCoordinator
    let credential: InstallationCredential
    let showsApproval: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var token = ""
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("This device") {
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
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if showsApproval {
                    Section("Sync approval") {
                        SecureField("Installation credential", text: $token)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Save credential") {
                            let candidate = token.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard candidate.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil else {
                                message = "Enter the credential issued for this device."
                                return
                            }
                            do {
                                try credential.save(candidate)
                                token = ""
                                message = "Credential saved"
                                sync.credentialChanged()
                            } catch {
                                message = "Couldn't save the credential. Try again."
                            }
                        }
                        .disabled(token.isEmpty)
                        Text(sync.status.label).foregroundStyle(.secondary)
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
