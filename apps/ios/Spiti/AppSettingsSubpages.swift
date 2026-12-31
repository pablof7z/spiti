import SpitiExtensionPoints
import SpitiDesignSystem
import SwiftUI
import UniformTypeIdentifiers
import SpitiCore

#if targetEnvironment(macCatalyst)
// MARK: - Storage (Mac Only, Single Tappable Location Row)

struct StorageSettingsView: View {
    let store: WorkspaceStore
    let changeFolder: (URL?) throws -> Void
    @State private var choosingFolder = false
    @State private var folderError: String?

    private var folderLocation: String {
        guard let url = store.folder?.url else { return "App Storage" }
        return DevicePlatform.isMac ? url.path : url.lastPathComponent
    }

    var body: some View {
        Form {
            Section {
                Button {
                    choosingFolder = true
                } label: {
                    LabeledContent("Location") {
                        HStack(spacing: 6) {
                            Text(folderLocation)
                                .foregroundStyle(HighContrastTint.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .accessibilityIdentifier("current-notes-folder")
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("storage-location-row")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Storage")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            do {
                let folder = try result.get()
                try changeFolder(folder)
            } catch {
                if (error as? CocoaError)?.code == .userCancelled { return }
                folderError = (error as? NotesFolderError)?.errorDescription
                    ?? NotesFolderError.unavailable.errorDescription
            }
        }
        .alert("Storage", isPresented: Binding(
            get: { folderError != nil },
            set: { if !$0 { folderError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(folderError ?? "")
        }
    }
}
#endif

// MARK: - Nostr Settings

struct NostrSettingsView: View {
    @ObservedObject var localStore: SpitiLocalStore
    @State private var savedRelay: String
    @State private var relayDraft: String
    @State private var savedNsec: String
    @State private var nsecDraft: String
    @State private var errorMessage: String?

    @MainActor
    init(localStore: SpitiLocalStore) {
        self.localStore = localStore
        let existingRelay = localStore.string(forKey: SpitiLocalStore.Keys.nostrRelay) ?? ""
        let existingNsec = localStore.secret(forKey: SpitiLocalStore.Keys.nostrNsec) ?? ""
        _savedRelay = State(initialValue: existingRelay)
        _relayDraft = State(initialValue: existingRelay)
        _savedNsec = State(initialValue: existingNsec)
        _nsecDraft = State(initialValue: existingNsec)
    }

    private var trimmedRelayDraft: String {
        relayDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedNsecDraft: String {
        nsecDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasUnsavedChanges: Bool {
        trimmedRelayDraft != savedRelay || trimmedNsecDraft != savedNsec
    }

    var body: some View {
        Form {
            Section {
                TextField("Relay URL (wss://…)", text: $relayDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.done)
                    .onSubmit(save)
                    .onChange(of: relayDraft) { _, _ in errorMessage = nil }
                    .accessibilityIdentifier("nostr-settings-relay-field")

                SecureField("Signing Key (nsec1… or 64-char hex)", text: $nsecDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(save)
                    .onChange(of: nsecDraft) { _, _ in errorMessage = nil }
                    .accessibilityIdentifier("nostr-settings-nsec-field")

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            } header: {
                Text("Nostr")
            } footer: {
                Text("Shared with Nostr plugins such as Mosaico. Stored only on this device.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Nostr")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save)
                    .disabled(!hasUnsavedChanges)
                    .accessibilityIdentifier("nostr-settings-save-button")
            }
        }
        .onAppear {
            let currentRelay = localStore.string(forKey: SpitiLocalStore.Keys.nostrRelay) ?? ""
            let currentNsec = localStore.secret(forKey: SpitiLocalStore.Keys.nostrNsec) ?? ""
            savedRelay = currentRelay
            relayDraft = currentRelay
            savedNsec = currentNsec
            nsecDraft = currentNsec
        }
    }

    private func save() {
        let trimmedRelay = trimmedRelayDraft
        let trimmedNsec = trimmedNsecDraft
        guard SpitiLocalStore.isValidRelayURL(trimmedRelay) else {
            errorMessage = SpitiLocalStoreError.invalidRelayURL.errorDescription
            return
        }
        guard SpitiLocalStore.isValidNsec(trimmedNsec) else {
            errorMessage = SpitiLocalStoreError.invalidNsec.errorDescription
            return
        }
        do {
            localStore.set(trimmedRelay.isEmpty ? nil : trimmedRelay, forKey: SpitiLocalStore.Keys.nostrRelay)
            try localStore.setSecret(trimmedNsec.isEmpty ? nil : trimmedNsec, forKey: SpitiLocalStore.Keys.nostrNsec)
            savedRelay = trimmedRelay
            relayDraft = trimmedRelay
            savedNsec = trimmedNsec
            nsecDraft = trimmedNsec
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
