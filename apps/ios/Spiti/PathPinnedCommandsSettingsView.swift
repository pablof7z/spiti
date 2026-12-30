import NotesPeer
import SpitiPluginKit
import SwiftUI

struct PathPinnedCommandsSettingsView: View {
    let store: WorkspaceStore
    let target: SettingsPathTarget

    @State private var snapshot: CommandPinSnapshot?
    @State private var picker: PinPicker?
    @State private var editingInherited: CommandPinSnapshot?
    @State private var errorMessage: String?

    private var scope: CanonicalLogicalPath { CanonicalLogicalPath(target.scopePath) }
    private var resolved: [ResolvedPinnedCommand] { store.resolvedPinnedCommands(in: scope) }

    private struct PinPicker: Identifiable {
        let id = UUID()
        let snapshot: CommandPinSnapshot
        var replacing: String? = nil

        var existingIDs: [String] { snapshot.value.ids ?? [] }
    }

    var body: some View {
        List {
            if let snapshot {
                Section("Pinned on \(target.displayTitle)") {
                    pinRows(for: snapshot)
                    Button {
                        picker = PinPicker(snapshot: snapshot)
                    } label: {
                        Label("Add Pinned Command", systemImage: "plus")
                    }
                    .accessibilityIdentifier("path-pinned-commands-add-button")

                    if snapshot.value.ids != nil {
                        Button("Use Inherited Setting") { save(nil, against: snapshot) }
                    }
                }
            } else if store.groupID != nil {
                Section("Pinned on \(target.displayTitle)") {
                    ForEach(resolved.filter { $0.definedAtScopePath == scope }) { pin in
                        Label(store.commandCatalog.displayTitle(for: pin), systemImage: store.commandCatalog.displayIcon(for: pin))
                    }
                }
            }
            let inherited = resolved.filter { $0.definedAtScopePath != scope }
            if !inherited.isEmpty {
                Section("Inherited from Ancestors") {
                    ForEach(inherited) { pin in
                        let label = Label(
                            store.commandCatalog.displayTitle(for: pin),
                            systemImage: store.commandCatalog.displayIcon(for: pin)
                        )
                        if let source = pin.source {
                            Button {
                                do {
                                    let value = try store.notes.readCommandPinCell(cell: source)
                                    editingInherited = CommandPinSnapshot(source: source, value: value)
                                } catch {
                                    errorMessage = error.localizedDescription
                                }
                            } label: {
                                VStack(alignment: .leading) {
                                    label
                                    Text("From \(pin.definedAtScopePath.authoredPath)").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        } else {
                            label
                        }
                    }
                }
            }
        }
        .navigationTitle("Pinned Commands")
        #if DEBUG && targetEnvironment(macCatalyst)
        .background {
            if UIReviewScenario.current == .sidebarShowcase {
                SpitiReviewWindowCapture.PinSettingsAnchor()
            }
        }
        #endif
        .task(id: target.scopePath) { load() }
        .sheet(item: Binding(
            get: { editingInherited == nil ? picker : nil },
            set: { picker = $0 }
        )) { picker in
            commandPicker(picker)
        }
        .sheet(isPresented: Binding(
            get: { editingInherited != nil },
            set: { if !$0 { editingInherited = nil } }
        )) {
            if let editingInherited {
                NavigationStack {
                    List {
                        pinRows(for: editingInherited)
                    }
                    .sheet(item: $picker) { picker in
                        commandPicker(picker)
                    }
                    .navigationTitle(editingInherited.source.scope.authoredPath)
                    .toolbar { Button("Done") { self.editingInherited = nil } }
                }
            }
        }
        .alert("Could Not Update Pinned Commands", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("Reload", role: .cancel) {
                errorMessage = nil
                editingInherited = nil
                picker = nil
                load()
            }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func commandPicker(_ request: PinPicker) -> some View {
        NavigationStack {
            List {
                ForEach(store.commandCatalog.savedCommands().filter { !request.existingIDs.contains($0.id) }, id: \.id) { command in
                    pickerRow(request, id: command.id, title: command.title, icon: store.commandCatalog.pinIcon(commandID: command.id))
                }
                ForEach(store.commandCatalog.allCommands().filter { !request.existingIDs.contains($0.id) }) { command in
                    pickerRow(request, id: command.id, title: store.commandCatalog.pickerTitle(for: command), icon: command.systemImage)
                }
            }
            .navigationTitle("Choose Command")
            .toolbar { Button("Cancel") { picker = nil } }
        }
    }

    private func pickerRow(_ request: PinPicker, id: String, title: String, icon: String) -> some View {
        Button {
            let updated = if let replacing = request.replacing {
                request.existingIDs.map { $0 == replacing ? id : $0 }
            } else {
                request.existingIDs + [id]
            }
            save(updated, against: request.snapshot)
            picker = nil
        } label: {
            Label(title, systemImage: icon)
        }
    }

    private func pinRows(for snapshot: CommandPinSnapshot) -> some View {
        let ids = snapshot.value.ids ?? []
        return ForEach(Array(ids.enumerated()), id: \.element) { index, commandID in
            let title = store.commandCatalog.pinTitle(commandID: commandID)
            let isMissing = WorkspaceCommandFileBridge.contains(commandID)
                && store.commandCatalog.savedCommand(id: commandID) == nil
            HStack {
                Label(title, systemImage: store.commandCatalog.pinIcon(commandID: commandID))
                Spacer()
                Menu {
                    if isMissing {
                        Button("Choose Replacement", systemImage: "pin") {
                            picker = PinPicker(snapshot: snapshot, replacing: commandID)
                        }
                    }
                    if index > 0 {
                        Button("Move Up", systemImage: "arrow.up") {
                            var next = ids
                            next.swapAt(index, index - 1)
                            save(next, against: snapshot)
                        }
                    }
                    if index < ids.count - 1 {
                        Button("Move Down", systemImage: "arrow.down") {
                            var next = ids
                            next.swapAt(index, index + 1)
                            save(next, against: snapshot)
                        }
                    }
                    Button("Remove Pin", systemImage: "pin.slash", role: .destructive) {
                        var next = ids
                        next.remove(at: index)
                        save(next, against: snapshot)
                    }
                } label: {
                    Label("Actions for \(title)", systemImage: "ellipsis.circle")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("path-pin-actions-\(commandID)")
            }
        }
        .onMove { from, to in
            var next = ids
            next.move(fromOffsets: from, toOffset: to)
            save(next, against: snapshot)
        }
        .onDelete { offsets in
            var next = ids
            next.remove(atOffsets: offsets)
            save(next, against: snapshot)
        }
    }

    private func load() {
        guard store.groupID == nil else { return }
        do {
            snapshot = try store.commandPinSnapshot(for: target)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func save(_ ids: [String]?, against snapshot: CommandPinSnapshot) {
        do {
            let updated = try store.writeCommandPins(ids, against: snapshot)
            if editingInherited?.source == snapshot.source {
                editingInherited = updated
            } else if ids == nil {
                load()
            } else {
                self.snapshot = updated
            }
        } catch {
            errorMessage = error.localizedDescription
        }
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
                        .accessibilityIdentifier("page-pinned-command-\(resolved.pinID)")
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
        .accessibilityIdentifier("page-pinned-command-\(resolved.pinID)")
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
