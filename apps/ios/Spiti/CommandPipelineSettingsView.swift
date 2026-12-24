import SpitiPluginKit
import SwiftUI
import UIKit

/// Native Settings screen for authoring, editing, and hotkey-binding multi-step `CommandPipeline`s.
struct CommandPipelineSettingsView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var keymap: KeymapStore = .shared
    @State private var editingPipeline: CommandPipeline?
    @State private var isCreatingNew = false

    init(store: WorkspaceStore, keymap: KeymapStore = .shared, editing pipeline: CommandPipeline? = nil) {
        self.store = store
        self.keymap = keymap
        _editingPipeline = State(initialValue: pipeline)
    }

    private var availableCommands: [ExecutableCommandDescriptor] {
        WorkspaceCommandRouter.shared.commandPipelineCatalog(pluginHost: store.pluginHost)
    }

    var body: some View {
        List {
            if keymap.pipelines.isEmpty {
                Section {
                    EmptyCompositeCommandsView()
                }
            } else {
                Section("Saved Composite Commands") {
                    ForEach(keymap.pipelines) { pipeline in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(pipeline.title)
                                    .font(.body.weight(.medium))
                                Text("\(pipeline.steps.count) \(pipeline.steps.count == 1 ? "step" : "steps")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let binding = keymap.binding(for: .pipeline(id: pipeline.id)) {
                                Text(binding.displayString)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 5))
                            }
                            Button("Edit") {
                                isCreatingNew = false
                                editingPipeline = pipeline
                            }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("pipeline-edit-row")
                        }
                    }
                }
            }
        }
        .navigationTitle("Composite Commands")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    isCreatingNew = true
                    editingPipeline = CommandPipeline(
                        title: "",
                        steps: [
                            CommandPipelineStep(
                                commandID: availableCommands.first?.id ?? CommandID.openURI
                            )
                        ]
                    )
                } label: {
                    Label("New Composite Command", systemImage: "plus")
                }
                .accessibilityIdentifier("pipeline-new-button")
            }
        }
        .sheet(item: $editingPipeline) { draft in
            NavigationStack {
                CommandPipelineEditorSheet(
                    initialPipeline: draft,
                    isNew: isCreatingNew,
                    commands: availableCommands,
                    pluginHost: store.pluginHost,
                    onSave: { saved in
                        keymap.savePipeline(saved)
                        editingPipeline = nil
                    },
                    onDelete: isCreatingNew ? nil : {
                        keymap.deletePipeline(id: draft.id)
                        editingPipeline = nil
                    },
                    onCancel: {
                        editingPipeline = nil
                    }
                )
            }
            #if targetEnvironment(macCatalyst)
            .frame(minWidth: 520, minHeight: 500)
            #endif
        }
    }
}

private struct EmptyCompositeCommandsView: UIViewRepresentable {
    private var configuration: UIContentUnavailableConfiguration {
        var configuration = UIContentUnavailableConfiguration.empty()
        configuration.image = UIImage(systemName: "arrow.triangle.branch")
        configuration.text = "No Composite Commands"
        configuration.secondaryText = "Chain commands with | in Command P or create a reusable multi-step flow here."
        return configuration
    }

    func makeUIView(context: Context) -> UIContentUnavailableView {
        UIContentUnavailableView(configuration: configuration)
    }

    func updateUIView(_ view: UIContentUnavailableView, context: Context) {
        view.configuration = configuration
    }
}

struct CommandPipelineEditorSheet: View {
    @State private var pipeline: CommandPipeline
    let isNew: Bool
    let commands: [ExecutableCommandDescriptor]
    let pluginHost: SpitiPluginHost
    let onSave: (CommandPipeline) -> Void
    let onDelete: (() -> Void)?
    let onCancel: () -> Void

    init(
        initialPipeline: CommandPipeline,
        isNew: Bool,
        commands: [ExecutableCommandDescriptor],
        pluginHost: SpitiPluginHost,
        onSave: @escaping (CommandPipeline) -> Void,
        onDelete: (() -> Void)?,
        onCancel: @escaping () -> Void
    ) {
        _pipeline = State(initialValue: initialPipeline)
        self.isNew = isNew
        self.commands = commands
        self.pluginHost = pluginHost
        self.onSave = onSave
        self.onDelete = onDelete
        self.onCancel = onCancel
    }

    private var canSave: Bool {
        !pipeline.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !pipeline.steps.isEmpty
    }

    var body: some View {
        Form {
            Section("Name") {
                TextField("Name", text: $pipeline.title)
                    .accessibilityIdentifier("pipeline-name-field")
            }

            ForEach(Array(pipeline.steps.enumerated()), id: \.element.id) { index, step in
                Section {
                    CommandStepEditorView(
                        commands: commands,
                        selectedCommandID: step.commandID,
                        upstreamFields: upstreamFields(before: index),
                        onSelectCommand: { newID in
                            let upstream = upstreamFields(before: index)
                            let autoBindings = commands
                                .first(where: { $0.id == newID })?
                                .matchingAutoBindings(from: upstream) ?? [:]
                            pipeline.steps[index].commandID = newID
                            pipeline.steps[index].arguments = autoBindings
                        },
                        argumentBinding: { paramID in
                            pipeline.steps[index].arguments[paramID]
                        },
                        onChangeArgument: { paramID, newBinding in
                            if let newBinding {
                                pipeline.steps[index].arguments[paramID] = newBinding
                            } else {
                                pipeline.steps[index].arguments.removeValue(forKey: paramID)
                            }
                        },
                        completeArgument: { cmdID, paramID, query, bound in
                            await WorkspaceCommandRouter.shared.completeArgument(
                                pluginHost: pluginHost,
                                canonicalCommandID: cmdID,
                                parameterID: paramID,
                                query: query,
                                boundArguments: bound
                            )
                        },
                        dynamicParameters: { cmdID, bound in
                            await pluginHost.dynamicParameters(
                                for: cmdID,
                                boundArguments: bound
                            )
                        }
                    )
                } header: {
                    HStack {
                        Text("Step \(index + 1)")
                        Spacer()
                        if pipeline.steps.count > 1 {
                            Button(role: .destructive) {
                                pipeline.removeStep(at: index)
                            } label: {
                                Text("Remove")
                                    .font(.caption)
                            }
                            .accessibilityIdentifier("pipeline-remove-step-\(index)")
                        }
                    }
                }
            }

            Section {
                Button {
                    let upstream = upstreamFields(before: pipeline.steps.count)
                    let ranked = LauncherPipelineComposition.rankPipeCandidates(
                        commands,
                        upstreamFields: upstream,
                        query: ""
                    )
                    let nextCmd = ranked.first?.descriptor ?? BuiltInExecutableCommands.openURI
                    let autoBindings = nextCmd.matchingAutoBindings(from: upstream)
                    pipeline.steps.append(
                        CommandPipelineStep(commandID: nextCmd.id, arguments: autoBindings)
                    )
                } label: {
                    Label("Add Step", systemImage: "plus.circle")
                }
                .accessibilityIdentifier("pipeline-add-step")
            }

            if let onDelete {
                Section {
                    Button("Delete Composite Command", role: .destructive, action: onDelete)
                        .accessibilityIdentifier("pipeline-delete")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(isNew ? "New Composite Command" : "Edit Composite Command")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", action: onCancel)
                    .accessibilityIdentifier("pipeline-cancel-button")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    onSave(pipeline)
                }
                .disabled(!canSave)
                .accessibilityIdentifier("pipeline-save-button")
            }
        }
    }

    private func upstreamFields(before index: Int) -> [PipelineUpstreamField] {
        PipelineUpstreamField.preceding(index, stepCount: pipeline.steps.count) { stepIndex in
            let stepID = pipeline.steps[stepIndex].commandID
            return commands.first { $0.id == stepID }.map { ($0.title, $0.outputFields) }
        }
    }
}
