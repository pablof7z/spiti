import SpitiPluginKit
import SwiftUI

public struct TTS29SettingsView: View {
    let context: any PluginHostContext
    @ObservedObject private var settings = TTS29LocalSettingsStore.shared

    @State private var enabledInGroup: Bool
    @State private var relayDraft: String
    @State private var groupIDDraft: String
    @State private var blossomDraft: String
    @State private var nsecDraft: String = ""
    @State private var mounts: [PluginMountBinding] = []
    @State private var editingMount: PluginMountBinding?
    @State private var showingNewMount = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    @MainActor
    public init(context: any PluginHostContext) {
        self.context = context
        let store = TTS29LocalSettingsStore.shared
        self._enabledInGroup = State(initialValue: context.isPluginEnabled("tts29"))
        self._relayDraft = State(initialValue: store.relayURL)
        self._groupIDDraft = State(initialValue: store.groupID)
        self._blossomDraft = State(initialValue: store.blossomURLsText)
    }

    public var body: some View {
        Form {
            Section {
                Toggle("Enable TTS29 in this Group", isOn: $enabledInGroup)
                    .accessibilityIdentifier("tts29-settings-enable-toggle")
                    .onChange(of: enabledInGroup) { _, next in
                        do {
                            try context.setPluginEnabled("tts29", enabled: next)
                            errorMessage = nil
                        } catch {
                            errorMessage = error.localizedDescription
                            enabledInGroup = context.isPluginEnabled("tts29")
                        }
                    }
            } footer: {
                Text("Plays TTS29 items natively inside Spiti+ document panes via NIP-29 and Blossom without requiring TTS29.app or local audio synthesis.")
            }

            Section("Connection (Device-Local)") {
                TextField("Relay URL (wss://…)", text: $relayDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("tts29-settings-relay")
                TextField("Default NIP-29 Group ID", text: $groupIDDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("tts29-settings-group")
                TextField("Blossom Endpoints (comma-separated)", text: $blossomDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("tts29-settings-blossom")
                SecureField(
                    settings.hasSigningKey ? "Signing Key Saved (enter to replace)" : "Nostr Signing Key (nsec1… or hex)",
                    text: $nsecDraft
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("tts29-settings-nsec")

                HStack {
                    Button("Save Connection") {
                        saveConnection(clearNsec: false)
                    }
                    .tint(SpitiPluginTheme.primaryActionTint)
                    .accessibilityIdentifier("tts29-settings-save")

                    if settings.hasSigningKey {
                        Spacer()
                        Button("Clear Key", role: .destructive) {
                            saveConnection(clearNsec: true)
                        }
                    }
                }
            }

            if enabledInGroup {
                Section("Mounted Paths") {
                    if mounts.isEmpty {
                        Text("No TTS29 mount configured in this group.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(mounts) { mount in
                            Button {
                                editingMount = mount
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(mount.mountPath ?? "/tts29")
                                        .font(.body)
                                    let opts = TTS29MountOptions.decode(from: mount.optionsJSON)
                                    Text(opts.groupID ?? settings.groupID.nilIfEmpty ?? "Default group")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .swipeActions {
                                Button("Remove", role: .destructive) {
                                    removeMount(mount)
                                }
                            }
                        }
                    }
                    Button("Add TTS29 Mount") {
                        showingNewMount = true
                    }
                    .accessibilityIdentifier("tts29-settings-add-mount")
                }
            }

            if let statusMessage {
                Section {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("TTS29")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            enabledInGroup = context.isPluginEnabled("tts29")
            mounts = context.mountBindings(for: "tts29")
        }
        .sheet(isPresented: $showingNewMount) {
            NavigationStack {
                TTS29MountEditorView(
                    binding: nil,
                    suggestedMountPath: "/tts29",
                    onSave: { binding in
                        try context.upsertMount(binding)
                        mounts = context.mountBindings(for: "tts29")
                        showingNewMount = false
                    },
                    onCancel: { showingNewMount = false }
                )
            }
        }
        .sheet(item: $editingMount) { mount in
            NavigationStack {
                TTS29MountEditorView(
                    binding: mount,
                    suggestedMountPath: mount.mountPath,
                    onSave: { binding in
                        try context.upsertMount(binding)
                        mounts = context.mountBindings(for: "tts29")
                        editingMount = nil
                    },
                    onCancel: { editingMount = nil }
                )
            }
        }
    }

    private func saveConnection(clearNsec: Bool) {
        do {
            try settings.save(
                relayURL: relayDraft,
                groupID: groupIDDraft,
                blossomURLsText: blossomDraft,
                newNsec: nsecDraft.nilIfEmpty,
                clearNsec: clearNsec,
                context: context
            )
            nsecDraft = ""
            errorMessage = nil
            statusMessage = clearNsec ? "Signing key cleared." : "Connection settings saved."
        } catch {
            errorMessage = error.localizedDescription
            statusMessage = nil
        }
    }

    private func removeMount(_ mount: PluginMountBinding) {
        do {
            try context.removeMount(id: mount.id)
            mounts = context.mountBindings(for: "tts29")
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

public struct TTS29MountEditorView: View {
    let binding: PluginMountBinding?
    let onSave: @MainActor (PluginMountBinding) throws -> Void
    let onCancel: @MainActor () -> Void

    @State private var mountPath: String
    @State private var title: String
    @State private var relayOverride: String
    @State private var groupIDOverride: String
    @State private var blossomOverride: String
    @State private var includeArchived: Bool
    @State private var errorMessage: String?

    @MainActor
    public init(
        binding: PluginMountBinding?,
        suggestedMountPath: String?,
        onSave: @escaping @MainActor (PluginMountBinding) throws -> Void,
        onCancel: @escaping @MainActor () -> Void
    ) {
        self.binding = binding
        self.onSave = onSave
        self.onCancel = onCancel
        let opts = TTS29MountOptions.decode(from: binding?.optionsJSON ?? "")
        self._mountPath = State(initialValue: binding?.mountPath ?? suggestedMountPath ?? "/tts29")
        self._title = State(initialValue: "TTS29")
        self._relayOverride = State(initialValue: opts.relay ?? "")
        self._groupIDOverride = State(initialValue: opts.groupID ?? "")
        self._blossomOverride = State(initialValue: opts.blossomURLs.joined(separator: ", "))
        self._includeArchived = State(initialValue: opts.includeArchived)
    }

    public var body: some View {
        Form {
            Section("Mount Location") {
                TextField("Mount Path (e.g. /tts29)", text: $mountPath)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Sidebar Title", text: $title)
            }
            Section("Optional Per-Mount Overrides") {
                TextField("Relay URL (blank uses Settings default)", text: $relayOverride)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("NIP-29 Group ID (blank uses Settings default)", text: $groupIDOverride)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Blossom Endpoints (comma-separated)", text: $blossomOverride)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Toggle("Include Archived Items", isOn: $includeArchived)
            }
            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle(binding == nil ? "Add TTS29 Mount" : "Edit TTS29 Mount")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", action: onCancel)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    let normalizedPath = "/" + mountPath.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                    let opts = TTS29MountOptions(
                        relay: relayOverride.nilIfEmpty,
                        groupID: groupIDOverride.nilIfEmpty,
                        blossomURLs: blossomOverride
                            .split(whereSeparator: { $0 == "," || $0 == "\n" })
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty },
                        includeArchived: includeArchived
                    )
                    let updated = PluginMountBinding(
                        id: binding?.id ?? UUID().uuidString.lowercased(),
                        pluginID: "tts29",
                        mountPath: normalizedPath,
                        pattern: binding?.pattern,
                        optionsJSON: opts.encodeJSON()
                    )
                    do {
                        try onSave(updated)
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
