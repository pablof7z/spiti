import SpitiPluginKit
import SwiftUI

/// Native Settings screen for authoring, editing, and hotkey-binding multi-step `CommandPipeline`s.
struct CommandPipelineSettingsView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var keymap: KeymapStore = .shared
    @ObservedObject private var composites: CompositeCommandRegistry
    @State private var editor: EditorPresentation?

    private struct EditorPresentation: Identifiable {
        let pipeline: CommandPipeline
        let isNew: Bool

        var id: UUID { pipeline.id }
    }

    init(store: WorkspaceStore, keymap: KeymapStore = .shared, editing pipeline: CommandPipeline? = nil) {
        self.store = store
        self.keymap = keymap
        self.composites = keymap.compositeCommands
        _editor = State(initialValue: pipeline.map { EditorPresentation(pipeline: $0, isNew: false) })
    }

    private var availableCommands: [ExecutableCommandDescriptor] {
        WorkspaceCommandRouter.shared.commandPipelineCatalog(pluginHost: store.pluginHost)
    }

    var body: some View {
        List {
            if composites.all.isEmpty {
                Section {
                    NativeUnavailableMessage(
                        title: "No Composite Commands",
                        message: "Chain commands with | in Command P or create a reusable multi-step flow here.",
                        systemImage: "arrow.triangle.branch"
                    )
                }
            } else {
                Section("Saved Composite Commands") {
                    ForEach(composites.all) { pipeline in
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
                                editor = EditorPresentation(pipeline: pipeline, isNew: false)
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
                    guard let command = availableCommands.first else { return }
                    let draft = CommandPipeline(title: "", steps: [CommandPipelineStep(commandID: command.id)])
                    editor = EditorPresentation(pipeline: draft, isNew: true)
                } label: {
                    Label("New Composite Command", systemImage: "plus")
                }
                .disabled(availableCommands.isEmpty)
                .accessibilityIdentifier("pipeline-new-button")
            }
        }
        .sheet(item: $editor) { presentation in
            NavigationStack {
                CommandPipelineEditorSheet(
                    initialPipeline: presentation.pipeline,
                    isNew: presentation.isNew,
                    commands: availableCommands,
                    commandCatalog: store.commandCatalog,
                    onSave: { saved, schemas in
                        let commands = availableCommands
                        if composites.save(saved, descriptor: { id in commands.first { $0.id == id } }, dynamicParameters: schemas) {
                            editor = nil
                        }
                    },
                    onDelete: presentation.isNew ? nil : {
                        composites.delete(id: presentation.id)
                        editor = nil
                    },
                    onCancel: {
                        editor = nil
                    }
                )
            }
            #if targetEnvironment(macCatalyst)
            .frame(minWidth: 520, minHeight: 500)
            #endif
        }
    }
}

struct CommandPipelineEditorSheet: View {
    @State private var pipeline: CommandPipeline
    @State private var resolvedSchemas: [SchemaInput: [PluginCommandParameter]] = [:]
    let isNew: Bool
    let commands: [ExecutableCommandDescriptor]
    let commandCatalog: ParameterizedCommandCatalog
    let onSave: (CommandPipeline, [UUID: [PluginCommandParameter]]) -> Void
    let onDelete: (() -> Void)?
    let onCancel: () -> Void

    private struct SchemaInput: Hashable {
        let stepID: UUID
        let commandID: String
        let baseArguments: [String: CommandValue]
    }

    private func descriptor(for id: String) -> ExecutableCommandDescriptor? {
        commands.first { $0.id == id }
    }

    private func schemaInput(for step: CommandPipelineStep) -> SchemaInput {
        return SchemaInput(
            stepID: step.id, commandID: step.commandID,
            baseArguments: step.literalArguments(for: descriptor(for: step.commandID)?.parameters ?? [])
        )
    }

    init(
        initialPipeline: CommandPipeline,
        isNew: Bool,
        commands: [ExecutableCommandDescriptor],
        commandCatalog: ParameterizedCommandCatalog,
        onSave: @escaping (CommandPipeline, [UUID: [PluginCommandParameter]]) -> Void,
        onDelete: (() -> Void)?,
        onCancel: @escaping () -> Void
    ) {
        _pipeline = State(initialValue: initialPipeline)
        self.isNew = isNew
        self.commands = commands
        self.commandCatalog = commandCatalog
        self.onSave = onSave
        self.onDelete = onDelete
        self.onCancel = onCancel
    }

    private var currentSchemas: [UUID: [PluginCommandParameter]] {
        var schemas: [UUID: [PluginCommandParameter]] = [:]
        for step in pipeline.steps {
            schemas[step.id] = resolvedSchemas[schemaInput(for: step)]
        }
        return schemas
    }

    private var bindingError: String? {
        pipeline.authoringError(descriptor: descriptor(for:), dynamicParameters: currentSchemas)
    }

    private var canSave: Bool {
        !pipeline.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && currentSchemas.count == pipeline.steps.count
            && bindingError == nil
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
                            guard let command = commands.first(where: { $0.id == newID }) else { return }
                            let upstream = upstreamFields(before: index)
                            pipeline.replaceCommand(at: index, with: command, autoBindings: command.matchingAutoBindings(from: upstream))
                        },
                        argumentBinding: { paramID in
                            pipeline.steps[index].arguments[paramID]
                        },
                        onChangeArgument: { paramID, newBinding in
                            let parameters = descriptor(for: step.commandID)?.parameters ?? []
                            CommandPipelineStep.setBinding(
                                newBinding, for: paramID, in: &pipeline.steps[index].arguments, baseParameters: parameters
                            )
                        },
                        completeArgument: { cmdID, paramID, query, bound in
                            await commandCatalog.completeArgument(
                                canonicalCommandID: cmdID,
                                parameterID: paramID,
                                query: query,
                                boundArguments: bound
                            )
                        },
                        dynamicParameters: resolvedSchemas[schemaInput(for: step)] ?? []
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

            if let bindingError {
                Section {
                    Label(bindingError, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Button {
                    let upstream = upstreamFields(before: pipeline.steps.count)
                    let ranked = PipelineCommandChooser.rankPipeCandidates(
                        commands,
                        upstreamFields: upstream,
                        query: ""
                    )
                    guard let nextCmd = ranked.first?.descriptor else { return }
                    let autoBindings = nextCmd.matchingAutoBindings(from: upstream)
                    pipeline.steps.append(
                        CommandPipelineStep(commandID: nextCmd.id, arguments: autoBindings)
                    )
                } label: {
                    Label("Add Step", systemImage: "plus.circle")
                }
                .disabled(commands.isEmpty)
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
        .task(id: pipeline.steps.map(schemaInput(for:))) {
            let inputs = pipeline.steps.map(schemaInput(for:))
            var schemas: [SchemaInput: [PluginCommandParameter]] = [:]
            for input in inputs {
                schemas[input] = await commandCatalog.dynamicParameters(
                    for: input.commandID, boundArguments: input.baseArguments
                )
                guard !Task.isCancelled else { return }
            }
            resolvedSchemas = schemas
        }
        .navigationTitle(isNew ? "New Composite Command" : "Edit Composite Command")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", action: onCancel)
                    .accessibilityIdentifier("pipeline-cancel-button")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    onSave(pipeline, currentSchemas)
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
