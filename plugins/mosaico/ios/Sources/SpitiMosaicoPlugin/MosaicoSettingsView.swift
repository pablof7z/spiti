import SpitiPluginKit
import SwiftUI

/// Native Apple-style Settings pane rendered at **Settings → Mosaico**.
public struct MosaicoSettingsView: View {
    public let context: any PluginHostContext

    @State private var groupError: String?
    @State private var editingMount: PluginMountBinding?
    @State private var showingCreateMount = false
    @State private var actions: [MosaicoActionDefinition] = []
    @State private var showingCreateAction = false
    @State private var editingAction: MosaicoActionDefinition?

    @MainActor
    public init(
        context: any PluginHostContext,
        settings: MosaicoLocalSettingsStore? = nil
    ) {
        _ = settings
        self.context = context
    }

    private var mounts: [PluginMountBinding] {
        context.mountBindings(for: "mosaico")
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
        .onAppear {
            actions = MosaicoActionsStore.loadActions(context: context)
        }
        .sheet(isPresented: $showingCreateAction) {
            NavigationStack {
                MosaicoActionEditorView(
                    action: nil,
                    existingIDs: Set(actions.map(\.id)),
                    context: context,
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
                    context: context,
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
                    context: context,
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
                    context: context,
                    onSave: { _ in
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

    private func mountSummary(for binding: PluginMountBinding) -> String {
        switch MosaicoMountStore.loadMountOptions(from: binding) {
        case .valid(let opts):
            return opts.view.title
        case .invalid:
            return "Invalid options"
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

    private func upsertAction(_ updated: MosaicoActionDefinition, replacingID: String?) async throws {
        var next = actions
        if let replacingID, let idx = next.firstIndex(where: { $0.id == replacingID }) {
            next[idx] = updated
        } else {
            next.append(updated)
        }
        try await MosaicoActionsStore.saveActions(next, context: context)
        actions = next
        groupError = nil
    }

    private func deleteActionThrowing(id: String) async throws {
        let next = actions.filter { $0.id != id }
        try await MosaicoActionsStore.saveActions(next, context: context)
        actions = next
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
