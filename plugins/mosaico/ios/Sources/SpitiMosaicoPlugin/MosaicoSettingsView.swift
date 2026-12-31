import SpitiExtensionPoints
import SwiftUI

/// Native Apple-style Settings pane rendered at **Settings → Mosaico**.
public struct MosaicoSettingsView: View {
    public let runtime: MosaicoRuntime

    @State private var groupError: String?
    @State private var editingMount: MountBinding?
    @State private var showingCreateMount = false
    @State private var actions: [MosaicoActionDefinition] = []
    @State private var showingCreateAction = false
    @State private var editingAction: MosaicoActionDefinition?

    @MainActor
    public init(
        runtime: MosaicoRuntime,
        settings: MosaicoLocalSettingsStore? = nil
    ) {
        _ = settings
        self.runtime = runtime
    }

    private var mounts: [MountBinding] {
        runtime.services.workspace.mountBindings(for: "mosaico")
    }

    public var body: some View {
        Form {
            if let groupError {
                Section {
                    Text(groupError)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            if let primaryMount = runtime.services.workspace.mountPoints(for: "mosaico").first(where: \.available) {
                Section {
                    NavigationLink {
                        MosaicoAgentIdentitiesView(
                            mountLogicalPath: primaryMount.logicalPath,
                            runtime: runtime
                        )
                    } label: {
                        Label("Agent Identities", systemImage: "person.badge.plus")
                    }
                }
            }

            Section("Actions") {
                if actions.isEmpty {
                    Text("No actions configured.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(actions) { action in
                        Button {
                            editingAction = action
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(action.title)
                                    .foregroundStyle(.primary)
                                Text(action.prompt)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .contextMenu {
                            Button("Edit…") {
                                editingAction = action
                            }
                            Button("Delete", role: .destructive) {
                                Task { await deleteAction(id: action.id) }
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("Delete", role: .destructive) {
                                Task { await deleteAction(id: action.id) }
                            }
                        }
                    }
                }

                Button {
                    showingCreateAction = true
                } label: {
                    Label("New Action…", systemImage: "plus")
                }
                .accessibilityIdentifier("mosaico-settings-new-action-button")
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
                                value: mountSummary(for: binding)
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
        .formStyle(.grouped)
        .navigationTitle("Mosaico")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            actions = await MosaicoActionsStore.fetchInspectedActions(runtime: runtime).map(\.action)
        }
        .sheet(isPresented: $showingCreateAction) {
            NavigationStack {
                MosaicoActionEditorView(
                    action: nil,
                    existingIDs: Set(actions.map(\.id)),
                    runtime: runtime,
                    onSave: { created in
                        try await upsertAction(created, replacingID: nil)
                        showingCreateAction = false
                    },
                    onCancel: {
                        showingCreateAction = false
                    }
                )
            }
        }
        .sheet(item: $editingAction) { action in
            NavigationStack {
                MosaicoActionEditorView(
                    action: action,
                    existingIDs: Set(actions.map(\.id)).subtracting([action.id]),
                    runtime: runtime,
                    onSave: { updated in
                        try await upsertAction(updated, replacingID: action.id)
                        editingAction = nil
                    },
                    onCancel: {
                        editingAction = nil
                    },
                    onDelete: {
                        try await deleteActionThrowing(id: action.id)
                        editingAction = nil
                    }
                )
            }
        }
        .sheet(isPresented: $showingCreateMount) {
            NavigationStack {
                MosaicoMountEditorView(
                    binding: nil,
                    suggestedMountPath: "/mosaico",
                    runtime: runtime,
                    onSave: { _ in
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
                    runtime: runtime,
                    onSave: { _ in
                        editingMount = nil
                        groupError = nil
                    },
                    onCancel: {
                        editingMount = nil
                    },
                    onRemove: {
                        try runtime.services.workspace.removeMount(id: binding.id)
                        editingMount = nil
                        groupError = nil
                    }
                )
            }
        }
    }

    private func mountSummary(for binding: MountBinding) -> String {
        switch MosaicoMountStore.loadMountOptions(from: binding) {
        case .valid(let opts):
            return opts.view.title
        case .invalid:
            return "Invalid options"
        }
    }

    private func removeMount(id: String) {
        do {
            try runtime.services.workspace.removeMount(id: id)
            groupError = nil
        } catch {
            groupError = error.localizedDescription
        }
    }

    private func upsertAction(_ updated: MosaicoActionDefinition, replacingID: String?) async throws {
        try await MosaicoActionsStore.upsertAction(updated, replacingID: replacingID, runtime: runtime)
        actions = await MosaicoActionsStore.fetchInspectedActions(runtime: runtime).map(\.action)
        groupError = nil
    }

    private func deleteActionThrowing(id: String) async throws {
        try await MosaicoActionsStore.deleteAction(id: id, runtime: runtime)
        actions = await MosaicoActionsStore.fetchInspectedActions(runtime: runtime).map(\.action)
        groupError = nil
    }

    private func deleteAction(id: String) async {
        do {
            try await deleteActionThrowing(id: id)
        } catch {
            groupError = error.localizedDescription
        }
    }
}
