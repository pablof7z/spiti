import SpitiPluginKit
import SwiftUI

/// Native Path Settings screen for managing shared `pinned_commands` on a workspace path.
struct PathPinnedCommandsSettingsView: View {
    @ObservedObject var store: WorkspaceStore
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
                                    if let disposition = pin.disposition {
                                        Text(disposition.displayName)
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

private struct PathPinnedCommandEditorSheet: View {
    @ObservedObject var store: WorkspaceStore
    let existingPin: PathPinnedCommand?
    let onSave: (PathPinnedCommand) -> Void
    let onDelete: (() -> Void)?

    @Environment(\.dismiss) private var dismiss

    @State private var isPathPin: Bool
    @State private var targetPathText: String
    @State private var selectedCommandID: String
    @State private var arguments: [String: String]
    @State private var dynamicParams: [PluginCommandParameter] = []
    @State private var completions: [String: [PluginCommandCompletion]] = [:]
    @State private var reloadGeneration: Int = 0
    @State private var disposition: PinnedOpenDisposition?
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

        if let existingPin, case .path(let logicalPath) = existingPin.target {
            _isPathPin = State(initialValue: true)
            _targetPathText = State(initialValue: logicalPath.authoredPath)
            _selectedCommandID = State(initialValue: CommandID.newNote)
            _arguments = State(initialValue: [:])
        } else if let existingPin, case .command(let id, let args) = existingPin.target {
            _isPathPin = State(initialValue: false)
            _targetPathText = State(initialValue: "")
            _selectedCommandID = State(initialValue: id)
            _arguments = State(initialValue: args)
        } else {
            _isPathPin = State(initialValue: false)
            _targetPathText = State(initialValue: "")
            _selectedCommandID = State(initialValue: CommandID.newNote)
            _arguments = State(initialValue: [:])
        }
        _disposition = State(initialValue: existingPin?.disposition)
        _label = State(initialValue: existingPin?.label ?? "")
        _icon = State(initialValue: existingPin?.icon ?? "")
    }

    private var availableCommands: [ParameterizedCommandSpec] {
        store.commandCatalog.allCommands()
    }

    private var selectedSpec: ParameterizedCommandSpec? {
        store.commandCatalog.command(id: selectedCommandID)
    }

    private var allParameters: [PluginCommandParameter] {
        (selectedSpec?.parameters ?? []) + dynamicParams
    }

    var body: some View {
        Form {
            if isPathPin {
                Section("Path") {
                    TextField("Path", text: $targetPathText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            } else {
                Section("Command") {
                    Picker("Command", selection: $selectedCommandID) {
                        ForEach(availableCommands) { spec in
                            Text(spec.pluginDisplayName.map { "\($0): \(spec.title)" } ?? spec.title)
                                .tag(spec.canonicalCommandID)
                        }
                    }
                    .onChange(of: selectedCommandID) { _, _ in
                        arguments = [:]
                    }
                }

                if !allParameters.isEmpty {
                    Section("Arguments") {
                        ForEach(allParameters) { param in
                            let options = completions[param.id] ?? []
                            if !options.isEmpty {
                                Picker(param.placeholder.capitalized, selection: argumentBinding(for: param.id, reloads: true)) {
                                    Text("None").tag("")
                                    ForEach(options) { option in
                                        Text(option.title).tag(option.id)
                                    }
                                }
                            } else {
                                TextField(param.placeholder.capitalized, text: argumentBinding(for: param.id, reloads: false))
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            }
                        }
                    }
                }
            }

            Section("Open In") {
                Picker("Open Disposition", selection: $disposition) {
                    Text("Default").tag(Optional<PinnedOpenDisposition>.none)
                    ForEach(PinnedOpenDisposition.allCases) { option in
                        Text(option.displayName).tag(Optional(option))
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
                    let target: SharedPinnedCommandTarget
                    if isPathPin {
                        target = .path(CanonicalLogicalPath(targetPathText.trimmingCharacters(in: .whitespacesAndNewlines)))
                    } else {
                        let cleanedArgs = arguments.reduce(into: [String: String]()) { acc, pair in
                            let v = pair.value.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !v.isEmpty { acc[pair.key] = v }
                        }
                        target = .command(id: selectedCommandID, arguments: cleanedArgs)
                    }
                    let pin = PathPinnedCommand(
                        id: existingPin?.id ?? "",
                        target: target,
                        disposition: disposition,
                        label: label,
                        icon: icon,
                        order: existingPin?.order ?? 0
                    )
                    onSave(pin)
                }
                .disabled(isPathPin && targetPathText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .task(id: selectedCommandID) {
            if !isPathPin {
                await reloadParameters()
            }
        }
    }

    private func argumentBinding(for paramID: String, reloads: Bool) -> Binding<String> {
        Binding(
            get: { arguments[paramID] ?? "" },
            set: { newValue in
                if newValue.isEmpty {
                    arguments.removeValue(forKey: paramID)
                } else {
                    arguments[paramID] = newValue
                }
                if reloads {
                    Task { await reloadParameters() }
                }
            }
        )
    }

    private func reloadParameters() async {
        reloadGeneration += 1
        let gen = reloadGeneration
        let cmdID = selectedCommandID
        let bound = arguments
        let dyn = await store.commandCatalog.dynamicParameters(for: cmdID, boundArguments: bound)
        guard reloadGeneration == gen, selectedCommandID == cmdID else { return }
        dynamicParams = dyn
        let params = (store.commandCatalog.command(id: cmdID)?.parameters ?? []) + dyn
        var nextCompletions: [String: [PluginCommandCompletion]] = [:]
        for param in params where param.kind != .text {
            let items = await store.commandCatalog.completeArgument(
                canonicalCommandID: cmdID,
                parameterID: param.id,
                query: "",
                boundArguments: bound
            )
            guard reloadGeneration == gen, selectedCommandID == cmdID else { return }
            nextCompletions[param.id] = items
        }
        completions = nextCompletions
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
