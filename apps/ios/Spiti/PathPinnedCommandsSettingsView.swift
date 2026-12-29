import SpitiPluginKit
import SwiftUI

/// Native Path Settings screen for managing shared `pinned_commands` on a workspace path.
struct PathPinnedCommandsSettingsView: View {
    let store: WorkspaceStore
    let sync: WorkspaceSyncCoordinator?
    let target: SettingsPathTarget

    @State private var editingPin: PathPinnedCommand?
    @State private var isCreatingNew = false
    @State private var errorMessage: String?

    private var definedPins: [PathPinnedCommand] {
        store.definedPinnedCommands(forScopePath: target.scopePath)
    }

    private var inheritedPins: [ResolvedPinnedCommand] {
        store.inheritedPinnedCommands(forScopePath: target.scopePath)
    }

    private var canEditShared: Bool {
        sync != nil && !(sync?.isLinked == true && sync?.canRenameGroup == false)
    }

    var body: some View {
        List {
            Section {
                if definedPins.isEmpty {
                    Text("No pinned commands on this path.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(definedPins) { pin in
                        Button {
                            editingPin = pin
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: resolvedIcon(for: pin))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 20)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(resolvedLabel(for: pin))
                                        .foregroundStyle(.primary)
                                    if let summary = pin.placementSummary {
                                        Text(summary)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                            }
                        }
                        .disabled(!canEditShared)
                    }
                    .onMove(perform: canEditShared ? movePins : nil)
                    .onDelete(perform: canEditShared ? deletePins : nil)
                }

                Button {
                    isCreatingNew = true
                } label: {
                    Label("Add Pinned Command", systemImage: "plus")
                }
                .disabled(!canEditShared)
                .accessibilityIdentifier("path-pinned-commands-add-button")
            } header: {
                Text("Pinned on \(target.displayTitle)")
            } footer: {
                Text("Pinned commands appear in the page toolbar, sidebar row menu, and Omnibar for this path and its descendants.")
            }

            if !inheritedPins.isEmpty {
                Section("Inherited from Ancestors") {
                    ForEach(inheritedPins) { resolved in
                        HStack(spacing: 10) {
                            Image(systemName: resolvedIcon(for: resolved.pin))
                                .foregroundStyle(.secondary)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(resolvedLabel(for: resolved.pin))
                                Text("From \(resolved.definedAtScopePath.authoredPath)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Pinned Commands")
        .sheet(isPresented: $isCreatingNew) {
            NavigationStack {
                PathPinnedCommandEditorSheet(
                    store: store,
                    existingPin: nil,
                    onSave: { newPin in
                        savePins(definedPins + [newPin])
                        isCreatingNew = false
                    },
                    onDelete: nil
                )
            }
        }
        .sheet(item: $editingPin) { pin in
            NavigationStack {
                PathPinnedCommandEditorSheet(
                    store: store,
                    existingPin: pin,
                    onSave: { updated in
                        let next = definedPins.map { $0.id == pin.id ? updated : $0 }
                        savePins(next)
                        editingPin = nil
                    },
                    onDelete: {
                        let next = definedPins.filter { $0.id != pin.id }
                        savePins(next)
                        editingPin = nil
                    }
                )
            }
        }
        .alert("Could Not Save Pinned Commands", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func resolvedLabel(for pin: PathPinnedCommand) -> String {
        store.commandCatalog.displayTitle(for: pin)
    }

    private func resolvedIcon(for pin: PathPinnedCommand) -> String {
        store.commandCatalog.displayIcon(for: pin)
    }

    private func movePins(from source: IndexSet, to destination: Int) {
        var next = definedPins
        next.move(fromOffsets: source, toOffset: destination)
        savePins(next)
    }

    private func deletePins(at offsets: IndexSet) {
        var next = definedPins
        next.remove(atOffsets: offsets)
        savePins(next)
    }

    private func savePins(_ pins: [PathPinnedCommand]) {
        guard let sync else { return }
        do {
            try sync.setSharedPathPinnedCommands(pins, for: target)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Presentation-only sheet delegating parameter editing, dynamic schema refresh,
/// and completion loading to shared `CommandParameterBindingEngine`.
struct PathPinnedCommandEditorSheet: View {
    let store: WorkspaceStore
    let existingPin: PathPinnedCommand?
    let onSave: (PathPinnedCommand) -> Void
    let onDelete: (() -> Void)?

    @Environment(\.dismiss) private var dismiss

    @State private var selectedCommandID: String
    @State private var editor: CommandParameterBindingEngine
    @State private var label: String
    @State private var icon: String

    init(
        store: WorkspaceStore,
        existingPin: PathPinnedCommand?,
        onSave: @escaping (PathPinnedCommand) -> Void,
        onDelete: (() -> Void)?
    ) {
        self.store = store
        self.existingPin = existingPin
        self.onSave = onSave
        self.onDelete = onDelete

        let initialCommandID = existingPin?.commandID ?? CommandID.newNote
        let initialBindings = (existingPin?.arguments ?? [:]).mapValues { CommandStepArgument.literal(.string($0)) }
        _selectedCommandID = State(initialValue: initialCommandID)
        _editor = State(initialValue: Self.makeEditor(store: store, commandID: initialCommandID, initialBindings: initialBindings))
        _label = State(initialValue: existingPin?.label ?? "")
        _icon = State(initialValue: existingPin?.icon ?? "")
    }

    private static func makeEditor(
        store: WorkspaceStore,
        commandID: String,
        initialBindings: [String: CommandStepArgument]
    ) -> CommandParameterBindingEngine {
        let desc = store.commandCatalog.command(id: commandID)
        let baseParams = desc?.parameters ?? []
        let step = CommandBindingStep(
            commandID: commandID,
            title: desc?.title ?? commandID,
            systemImage: desc?.systemImage ?? "command",
            baseParameters: baseParams,
            outputFields: desc?.outputFields ?? [],
            arguments: initialBindings
        )
        return CommandParameterBindingEngine(
            step: step,
            dynamicSchemaProvider: { [weak store] cmdID, selectorID, selectorValue, flag in
                guard !flag.isCancelled, let host = store?.pluginHost else {
                    return DynamicParameterGroup(parentParameterID: selectorID, parameters: [])
                }
                return await host.dynamicParameters(
                    for: cmdID,
                    selectorParameterID: selectorID,
                    selectorValue: selectorValue
                )
            },
            completionProvider: { [weak store] cmdID, param, query, dependencyValues, flag in
                guard !flag.isCancelled, let store else { return [] }
                return await ParameterizedCommandCatalog.completeCommandArgument(
                    pluginHost: store.pluginHost,
                    canonicalCommandID: cmdID,
                    parameter: param,
                    query: query,
                    boundArguments: dependencyValues,
                    store: store
                )
            }
        )
    }

    private var availableCommands: [ExecutableCommandDescriptor] {
        store.commandCatalog.allCommands()
    }

    var body: some View {
        Form {
            Section("Command") {
                Picker("Command", selection: $selectedCommandID) {
                    ForEach(availableCommands) { spec in
                        Text(store.commandCatalog.pickerTitle(for: spec))
                            .tag(spec.id)
                    }
                }
                .onChange(of: selectedCommandID) { _, nextCommandID in
                    editor.retire()
                    let nextEditor = Self.makeEditor(store: store, commandID: nextCommandID, initialBindings: [:])
                    editor = nextEditor
                    primeEditor(nextEditor)
                }
            }

            if !editor.parameters.isEmpty {
                Section("Arguments") {
                    ForEach(editor.parameters) { param in
                        if param.semanticType == .disposition {
                            dispositionParameterControls(for: param)
                        } else {
                            let options = editor.completionsByParameterID[param.id] ?? []
                            if !options.isEmpty {
                                Picker(param.placeholder.capitalized, selection: argumentBinding(for: param)) {
                                    Text(param.defaultValue != nil ? "Default" : "None").tag("")
                                    ForEach(options) { option in
                                        Text(option.title).tag(option.id)
                                    }
                                }
                                .accessibilityIdentifier("pin-param-\(param.id)")
                            } else {
                                TextField(param.placeholder.capitalized, text: argumentBinding(for: param))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .accessibilityIdentifier("pin-param-\(param.id)")
                            }
                        }
                    }
                }
            }

            Section("Appearance (Optional)") {
                TextField("Custom Label", text: $label)
                Picker("Icon", selection: $icon) {
                    Text("Default").tag("")
                    ForEach(PathPinnedCommand.curatedIcons, id: \.self) { symbol in
                        Label(symbol, systemImage: symbol).tag(symbol)
                    }
                }
            }

            if let onDelete {
                Section {
                    Button("Remove Pinned Command", role: .destructive) {
                        onDelete()
                    }
                }
            }
        }
        .navigationTitle(existingPin == nil ? "Add Pinned Command" : "Edit Pinned Command")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    let cleanedArgs = editor.literalArguments.compactMapValues { value -> String? in
                        let raw = value.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
                        return raw.isEmpty ? nil : raw
                    }
                    let pin = PathPinnedCommand(
                        id: existingPin?.id ?? "",
                        commandID: selectedCommandID,
                        arguments: cleanedArgs,
                        label: label,
                        icon: icon,
                        order: existingPin?.order ?? 0
                    )
                    onSave(pin)
                }
            }
        }
        .onAppear {
            primeEditor(editor)
        }
        .onDisappear {
            editor.retire()
        }
    }

    @ViewBuilder
    private func dispositionParameterControls(for param: CommandParameter) -> some View {
        let options = editor.completionsByParameterID[param.id] ?? []
        let currentDisposition = Disposition(wireValue: editor.literalArguments[param.id]?.stringValue)
        Picker(param.placeholder.capitalized, selection: dispositionKindBinding(for: param)) {
            Text(param.defaultValue != nil ? "Default" : "None").tag("")
            ForEach(options) { option in
                Text(option.title).tag(option.id)
            }
        }
        .accessibilityIdentifier("pin-param-\(param.id)")

        if case .split(let direction, let currentSize) = currentDisposition {
            let presetWires = Set(SplitPaneSize.presets.map(\.size.wireValue))
            Picker(direction.splitAxis.splitSizeTitle, selection: splitSizeBinding(for: param, direction: direction)) {
                Text("Default").tag("")
                if let currentSize, !presetWires.contains(currentSize.wireValue) {
                    Text("Custom (\(currentSize.shortLabel))").tag(currentSize.wireValue)
                }
                ForEach(SplitPaneSize.presets, id: \.size.wireValue) { preset in
                    Text(preset.label).tag(preset.size.wireValue)
                }
            }
            .accessibilityIdentifier("pin-param-\(param.id)-split-size")

            TextField(
                "Custom \(direction.splitAxis == .vertical ? "width" : "height") (e.g. 33%, 360px)",
                text: customSplitSizeBinding(for: param, direction: direction)
            )
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityIdentifier("pin-param-\(param.id)-split-size-custom")
        }
    }

    private func dispositionKindBinding(for param: CommandParameter) -> Binding<String> {
        Binding(
            get: {
                Disposition(wireValue: editor.literalArguments[param.id]?.stringValue)?.kind.wireValue ?? ""
            },
            set: { newKindWire in
                let trimmed = newKindWire.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, let kind = DispositionKind(wireValue: trimmed) else {
                    editor.setLiteral(nil, for: param.id)
                    return
                }
                let existingSize = Disposition(wireValue: editor.literalArguments[param.id]?.stringValue)?.splitSize
                let nextDisposition: Disposition = kind.splitDirection.map { .split($0, existingSize) }
                    ?? kind.defaultDisposition
                editor.setLiteral(.string(nextDisposition.wireValue), for: param.id)
            }
        )
    }

    private func splitSizeBinding(for param: CommandParameter, direction: SplitDirection) -> Binding<String> {
        Binding(
            get: {
                Disposition(wireValue: editor.literalArguments[param.id]?.stringValue)?.splitSize?.wireValue ?? ""
            },
            set: { newSizeWire in
                let size = SplitPaneSize.parse(newSizeWire)
                let nextDisposition = Disposition.split(direction, size)
                editor.setLiteral(.string(nextDisposition.wireValue), for: param.id)
            }
        )
    }

    private func customSplitSizeBinding(for param: CommandParameter, direction: SplitDirection) -> Binding<String> {
        Binding(
            get: {
                Disposition(wireValue: editor.literalArguments[param.id]?.stringValue)?.splitSize?.wireValue ?? ""
            },
            set: { raw in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    editor.setLiteral(.string(Disposition.split(direction, nil).wireValue), for: param.id)
                } else if let parsed = SplitPaneSize.parse(trimmed) {
                    editor.setLiteral(.string(Disposition.split(direction, parsed).wireValue), for: param.id)
                }
            }
        )
    }

    private func primeEditor(_ targetEditor: CommandParameterBindingEngine) {
        targetEditor.refreshAllPluginDynamicSchemas()
        for param in targetEditor.parameters where param.kind != .text || param.semanticType == .disposition {
            targetEditor.loadCompletions(for: param.id, query: "")
        }
    }

    private func argumentBinding(for param: CommandParameter) -> Binding<String> {
        Binding(
            get: { editor.literalArguments[param.id]?.displayText ?? "" },
            set: { newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                editor.setLiteral(trimmed.isEmpty ? nil : .string(trimmed), for: param.id)
                for p in editor.parameters where p.completionDependencyIDs.contains(param.id) {
                    editor.loadCompletions(for: p.id, query: "")
                }
            }
        )
    }
}

/// Native page-header toolbar control displaying the resolved pinned commands for the active path.
struct PinnedCommandsToolbarControl: View {
    let pins: [ResolvedPinnedCommand]
    let labelForPin: (ResolvedPinnedCommand) -> String
    let iconForPin: (ResolvedPinnedCommand) -> String
    let compactStyle: Bool
    let onRun: (ResolvedPinnedCommand) -> Void

    var body: some View {
        if let primary = pins.first {
            if pins.count == 1 {
                runButton(primary)
            } else {
                Menu {
                    ForEach(pins) { resolved in
                        Button {
                            onRun(resolved)
                        } label: {
                            Label(labelForPin(resolved), systemImage: iconForPin(resolved))
                        }
                        .accessibilityIdentifier("page-pinned-command-\(resolved.pin.id)")
                    }
                } label: {
                    face(for: primary)
                } primaryAction: {
                    onRun(primary)
                }
                .buttonStyle(.glassProminent)
                .tint(Color.spitiAccent)
                .accessibilityIdentifier("page-pinned-commands-menu")
            }
        }
    }

    @ViewBuilder
    private func runButton(_ resolved: ResolvedPinnedCommand) -> some View {
        Button {
            onRun(resolved)
        } label: {
            face(for: resolved)
        }
        .buttonStyle(.glassProminent)
        .tint(Color.spitiAccent)
        .accessibilityIdentifier("page-pinned-command-\(resolved.pin.id)")
    }

    @ViewBuilder
    private func face(for resolved: ResolvedPinnedCommand) -> some View {
        let title = labelForPin(resolved)
        let icon = iconForPin(resolved)
        if compactStyle {
            Image(systemName: icon)
                .accessibilityLabel(title)
        } else {
            Label(title, systemImage: icon)
        }
    }
}

private struct WorkspaceRunPinnedCommandKey: EnvironmentKey {
    static let defaultValue: ((ResolvedPinnedCommand, String?) -> Void)? = nil
}

private struct WorkspaceConsumeAutoFocusKey: EnvironmentKey {
    static let defaultValue: ((String) -> Void)? = nil
}

extension EnvironmentValues {
    var workspaceRunPinnedCommand: ((ResolvedPinnedCommand, String?) -> Void)? {
        get { self[WorkspaceRunPinnedCommandKey.self] }
        set { self[WorkspaceRunPinnedCommandKey.self] = newValue }
    }

    var workspaceConsumeAutoFocus: ((String) -> Void)? {
        get { self[WorkspaceConsumeAutoFocusKey.self] }
        set { self[WorkspaceConsumeAutoFocusKey.self] = newValue }
    }
}
