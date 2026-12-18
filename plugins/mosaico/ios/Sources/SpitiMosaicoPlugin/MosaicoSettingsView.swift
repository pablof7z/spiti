import SpitiPluginKit
import SwiftUI

/// Native SwiftUI settings screen rendered at **Settings → Mosaico**.
public struct MosaicoSettingsView: View {
    public let context: any PluginHostContext
    @ObservedObject private var settings: MosaicoLocalSettingsStore

    @State private var enabledInGroup: Bool
    @State private var relayDraft: String
    @State private var nsecDraft: String = ""
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var editingMount: PluginMountBinding?
    @State private var showingCreateMount = false

    @MainActor
    public init(
        context: any PluginHostContext,
        settings: MosaicoLocalSettingsStore? = nil
    ) {
        let resolvedSettings = settings ?? .shared
        self.context = context
        self._settings = ObservedObject(wrappedValue: resolvedSettings)
        self._enabledInGroup = State(initialValue: context.isPluginEnabled("mosaico"))
        self._relayDraft = State(initialValue: resolvedSettings.relayURL)
    }

    private var mounts: [PluginMountBinding] {
        context.mountBindings(for: "mosaico")
    }

    public var body: some View {
        Form {
            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                }
            }

            if let statusMessage {
                Section {
                    Text(statusMessage)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Toggle("Enable in This Group", isOn: $enabledInGroup)
                    .onChange(of: enabledInGroup) { _, newValue in
                        let current = context.isPluginEnabled("mosaico")
                        guard newValue != current else { return }
                        do {
                            try context.setPluginEnabled("mosaico", enabled: newValue)
                            errorMessage = nil
                        } catch {
                            errorMessage = error.localizedDescription
                            enabledInGroup = context.isPluginEnabled("mosaico")
                        }
                    }
            }

            Section("NIP-29 Relay") {
                TextField(
                    "Relay URL",
                    text: $relayDraft,
                    prompt: Text("wss://nip29.f7z.io")
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.done)
                .onSubmit(saveRelay)

                Button("Save Relay", action: saveRelay)
                    .disabled(relayDraft.trimmingCharacters(in: .whitespacesAndNewlines) == settings.relayURL)
            }

            Section("Signing Identity") {
                LabeledContent("Keychain Key", value: settings.hasStoredNsec ? "Configured" : "Not Set")

                SecureField(
                    "Operator nsec",
                    text: $nsecDraft,
                    prompt: Text("nsec1… or 64-char hex")
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit(saveNsec)

                Button("Save Signing Key", action: saveNsec)
                    .disabled(nsecDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if settings.hasStoredNsec {
                    Button("Remove Signing Key", role: .destructive, action: clearNsec)
                }
            }

            if enabledInGroup {
                Section("Mounted Paths") {
                    if mounts.isEmpty {
                        Text("No Mosaico paths mounted in this group.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(mounts) { binding in
                            Button {
                                editingMount = binding
                            } label: {
                                LabeledContent(
                                    binding.mountPath ?? binding.pattern ?? binding.id,
                                    value: MosaicoMountOptions.decode(fromJSON: binding.optionsJSON).view.title
                                )
                            }
                            .foregroundStyle(.primary)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button("Remove", role: .destructive) {
                                    removeMount(id: binding.id)
                                }
                            }
                        }
                    }

                    Button {
                        showingCreateMount = true
                    } label: {
                        Label("Mount Mosaico View…", systemImage: "plus")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Mosaico")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            enabledInGroup = context.isPluginEnabled("mosaico")
            relayDraft = settings.relayURL
        }
        .onChange(of: settings.revision) { _, _ in
            relayDraft = settings.relayURL
        }
        .sheet(isPresented: $showingCreateMount) {
            NavigationStack {
                MosaicoMountEditorView(
                    binding: nil,
                    suggestedMountPath: "/mosaico",
                    context: context,
                    onSave: { binding in
                        try context.upsertMount(binding)
                        showingCreateMount = false
                        errorMessage = nil
                    },
                    onCancel: {
                        showingCreateMount = false
                    }
                )
            }
        }
        .sheet(item: $editingMount) { binding in
            NavigationStack {
                MosaicoMountEditorView(
                    binding: binding,
                    suggestedMountPath: binding.mountPath,
                    context: context,
                    onSave: { updated in
                        try context.upsertMount(updated)
                        editingMount = nil
                        errorMessage = nil
                    },
                    onCancel: {
                        editingMount = nil
                    },
                    onRemove: {
                        try context.removeMount(id: binding.id)
                        editingMount = nil
                        errorMessage = nil
                    }
                )
            }
        }
    }

    private func saveRelay() {
        do {
            try settings.saveRelayURL(relayDraft, context: context)
            errorMessage = nil
            statusMessage = settings.relayURL.isEmpty ? "Relay cleared." : "Relay saved."
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = nil
        }
    }

    private func saveNsec() {
        let trimmed = nsecDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            try settings.saveNsec(trimmed, context: context)
            nsecDraft = ""
            errorMessage = nil
            statusMessage = "Signing key saved to Keychain."
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = nil
        }
    }

    private func clearNsec() {
        do {
            try settings.clearNsec(context: context)
            nsecDraft = ""
            errorMessage = nil
            statusMessage = "Signing key removed from Keychain."
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = nil
        }
    }

    private func removeMount(id: String) {
        do {
            try context.removeMount(id: id)
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
