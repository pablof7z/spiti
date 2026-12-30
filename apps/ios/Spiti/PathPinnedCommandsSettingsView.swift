import NotesPeer
import SpitiPluginKit
import SwiftUI

struct PathPinnedCommandsSettingsView: View {
    let store: WorkspaceStore
    let target: SettingsPathTarget

    @State private var picker: PinPicker?
    @State private var editingInheritedTarget: SettingsPathTarget?
    @State private var errorMessage: String?

    private var scope: CanonicalLogicalPath { CanonicalLogicalPath(target.scopePath) }
    private var resolved: [ResolvedPinnedCommand] { store.resolvedPinnedCommands(in: scope) }

    private struct PinPicker: Identifiable {
        let id = UUID()
        let target: SettingsPathTarget
        let existingIDs: [String]
        var replacing: String? = nil
    }

    var body: some View {
        let explicitIDs = store.explicitPinnedCommandIDs(for: target)
        List {
            Section("Pinned on \(target.displayTitle)") {
                pinRows(for: target, ids: explicitIDs ?? [])
                Button {
                    picker = PinPicker(target: target, existingIDs: explicitIDs ?? [])
                } label: {
                    Label("Add Pinned Command", systemImage: "plus")
                }
                .accessibilityIdentifier("path-pinned-commands-add-button")

                if explicitIDs != nil {
                    Button("Use Inherited Setting") { save(nil, for: target) }
                }
            }
            let inherited = resolved.filter { $0.definedAtScopePath != scope }
            if !inherited.isEmpty {
                Section("Inherited from Ancestors") {
                    ForEach(inherited) { pin in
                        Button {
                            editingInheritedTarget = ancestorTarget(for: pin.definedAtScopePath)
                        } label: {
                            VStack(alignment: .leading) {
                                Label(
                                    store.commandCatalog.displayTitle(for: pin),
                                    systemImage: store.commandCatalog.displayIcon(for: pin)
                                )
                                Text("From \(pin.definedAtScopePath.authoredPath)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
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
        .sheet(item: Binding(
            get: { editingInheritedTarget == nil ? picker : nil },
            set: { picker = $0 }
        )) { picker in
            commandPicker(picker)
        }
        .sheet(isPresented: Binding(
            get: { editingInheritedTarget != nil },
            set: { if !$0 { editingInheritedTarget = nil } }
        )) {
            if let inheritedTarget = editingInheritedTarget {
                NavigationStack {
                    List {
                        pinRows(
                            for: inheritedTarget,
                            ids: store.explicitPinnedCommandIDs(for: inheritedTarget) ?? []
                        )
                    }
                    .sheet(item: $picker) { picker in
                        commandPicker(picker)
                    }
                    .navigationTitle(inheritedTarget.scopePath)
                    .toolbar { Button("Done") { editingInheritedTarget = nil } }
                }
            }
        }
        .alert("Could Not Update Pinned Commands", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {
                errorMessage = nil
                editingInheritedTarget = nil
                picker = nil
            }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func ancestorTarget(for ancestorScope: CanonicalLogicalPath) -> SettingsPathTarget {
        let path = ancestorScope.authoredPath
        let isDir = path == "/" || store.sharedPathSettings.keys.contains {
            LayeredSettingsResolver.normalizePath($0).lowercased() == path.lowercased()
        }
        return SettingsPathTarget(
            scopePath: path,
            isDirectory: isDir,
            displayTitle: path == "/" ? "Workspace Root" : (path as NSString).lastPathComponent
        )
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
            save(updated, for: request.target)
            picker = nil
        } label: {
            Label(title, systemImage: icon)
        }
    }

    @ViewBuilder
    private func pinRows(for pinTarget: SettingsPathTarget, ids: [String]) -> some View {
        ForEach(Array(ids.enumerated()), id: \.element) { index, commandID in
            let isMissing = WorkspaceCommandFileBridge.contains(commandID)
                && store.commandCatalog.savedCommand(id: commandID) == nil
            HStack {
                Label(
                    store.commandCatalog.pinTitle(commandID: commandID),
                    systemImage: isMissing ? "exclamationmark.triangle" : store.commandCatalog.pinIcon(commandID: commandID)
                )
                .foregroundStyle(isMissing ? .secondary : .primary)
                Spacer()
                if isMissing {
                    Button("Repair") {
                        picker = PinPicker(target: pinTarget, existingIDs: ids, replacing: commandID)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                if index > 0 {
                    Button {
                        var moved = ids
                        moved.swapAt(index, index - 1)
                        save(moved, for: pinTarget)
                    } label: {
                        Image(systemName: "arrow.up")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Move Up")
                }
                if index + 1 < ids.count {
                    Button {
                        var moved = ids
                        moved.swapAt(index, index + 1)
                        save(moved, for: pinTarget)
                    } label: {
                        Image(systemName: "arrow.down")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Move Down")
                }
                Button(role: .destructive) {
                    save(ids.filter { $0 != commandID }, for: pinTarget)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove Pin")
            }
        }
        .onMove { source, destination in
            var moved = ids
            moved.move(fromOffsets: source, toOffset: destination)
            save(moved, for: pinTarget)
        }
        .onDelete { offsets in
            var remaining = ids
            remaining.remove(atOffsets: offsets)
            save(remaining, for: pinTarget)
        }
    }

    private func save(_ ids: [String]?, for pinTarget: SettingsPathTarget) {
        do {
            try store.setSharedPathPinnedCommands(ids, for: pinTarget)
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
