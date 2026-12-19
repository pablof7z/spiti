import SpitiPluginKit
import SwiftUI

/// Native Apple-style Settings pane rendered at **Settings → Mosaico**.
public struct MosaicoSettingsView: View {
    public let context: any PluginHostContext
    @ObservedObject private var settings: MosaicoLocalSettingsStore
    @ObservedObject private var localStore: SpitiLocalStore

    @State private var enabledInGroup: Bool
    @State private var relayDraft: String
    @State private var relayError: String?
    @State private var groupError: String?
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
        self._localStore = ObservedObject(wrappedValue: context.localStore)
        self._enabledInGroup = State(initialValue: context.isPluginEnabled("mosaico"))
        self._relayDraft = State(initialValue: resolvedSettings.relayURL)
    }

    private var hasUnsavedRelay: Bool {
        relayDraft.trimmingCharacters(in: .whitespacesAndNewlines) != settings.relayURL
    }

    private var isMacCatalyst: Bool {
        #if targetEnvironment(macCatalyst)
        return true
        #else
        return false
        #endif
    }

    private var mounts: [PluginMountBinding] {
        context.mountBindings(for: "mosaico")
    }

    public var body: some View {
        Form {
            Section {
                Toggle("Enable in This Group", isOn: $enabledInGroup)
                    .onChange(of: enabledInGroup) { _, newValue in
                        let current = context.isPluginEnabled("mosaico")
                        guard newValue != current else { return }
                        do {
                            try context.setPluginEnabled("mosaico", enabled: newValue)
                            groupError = nil
                        } catch {
                            groupError = error.localizedDescription
                            enabledInGroup = context.isPluginEnabled("mosaico")
                        }
                    }
                if let groupError {
                    Text(groupError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            Section {
                LabeledContent("Relay") {
                    TextField(
                        "Relay",
                        text: $relayDraft,
                        prompt: Text("wss://nip29.f7z.io")
                    )
                    .labelsHidden()
                    .multilineTextAlignment(isMacCatalyst ? .trailing : .leading)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .submitLabel(.done)
                    .onSubmit(commitRelay)
                    .onChange(of: relayDraft) { _, _ in relayError = nil }
                }
                if let relayError {
                    Text(relayError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                LabeledContent(
                    "Signing Key",
                    value: localStore.hasSecret(forKey: SpitiLocalStore.Keys.nostrNsec) ? "Configured" : "Not Set"
                )
            } header: {
                Text("Connection")
            } footer: {
                Text("Manage your Nostr signing key in Settings → Nostr.")
            }

            if enabledInGroup {
                if let primaryMount = context.mountPoints(for: "mosaico").first(where: \.available) {
                    Section {
                        NavigationLink {
                            MosaicoAgentIdentitiesView(
                                mountLogicalPath: primaryMount.logicalPath,
                                context: context
                            )
                        } label: {
                            Label("Agent Identities", systemImage: "person.badge.plus")
                        }
                    }
                }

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
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: commitRelay)
                    .disabled(!hasUnsavedRelay)
            }
        }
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
                        groupError = nil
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
                        groupError = nil
                    },
                    onCancel: {
                        editingMount = nil
                    },
                    onRemove: {
                        try context.removeMount(id: binding.id)
                        editingMount = nil
                        groupError = nil
                    }
                )
            }
        }
    }

    private func commitRelay() {
        let trimmed = relayDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != settings.relayURL else { return }
        do {
            try settings.saveRelayURL(trimmed, context: context)
            relayDraft = settings.relayURL
            relayError = nil
        } catch {
            relayError = error.localizedDescription
        }
    }

    private func removeMount(id: String) {
        do {
            try context.removeMount(id: id)
            groupError = nil
        } catch {
            groupError = error.localizedDescription
        }
    }
}
