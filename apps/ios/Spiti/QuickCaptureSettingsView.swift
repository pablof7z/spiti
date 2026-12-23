import SpitiCaptureKit
import SwiftUI

struct QuickCaptureSettingsView: View {
    @ObservedObject var store: WorkspaceStore
    let joinedGroups: [JoinedGroupEntry]
    let activeGroupLocation: WorkspaceLocation?
    @ObservedObject var preferences: QuickCapturePreferences
    var onChanged: (() -> Void)?

    @State private var selectedWorkspaceID: CaptureWorkspaceID?
    @State private var folderPathInput: String

    init(
        store: WorkspaceStore,
        joinedGroups: [JoinedGroupEntry],
        activeGroupLocation: WorkspaceLocation?,
        preferences: QuickCapturePreferences,
        onChanged: (() -> Void)? = nil
    ) {
        self.store = store
        self.joinedGroups = joinedGroups
        self.activeGroupLocation = activeGroupLocation
        self.preferences = preferences
        self.onChanged = onChanged

        let initialWorkspaceID: CaptureWorkspaceID?
        if let saved = preferences.defaultDestination?.workspaceID {
            initialWorkspaceID = saved
        } else if let active = activeGroupLocation {
            initialWorkspaceID = CaptureWorkspaceID(rawValue: active.storageIdentifier)
        } else if let first = joinedGroups.first(where: { !$0.location.isLocalFolder }) {
            initialWorkspaceID = CaptureWorkspaceID(rawValue: first.location.storageIdentifier)
        } else {
            initialWorkspaceID = nil
        }
        _selectedWorkspaceID = State(initialValue: initialWorkspaceID)
        _folderPathInput = State(initialValue: preferences.defaultDestination?.logicalFolderPath ?? "/")
    }

    private var availableWorkspaces: [(id: CaptureWorkspaceID, name: String)] {
        let synced = joinedGroups.filter { !$0.location.isLocalFolder }
        if !synced.isEmpty {
            return synced.map {
                (CaptureWorkspaceID(rawValue: $0.location.storageIdentifier), $0.name)
            }
        }
        if let active = activeGroupLocation {
            return [(CaptureWorkspaceID(rawValue: active.storageIdentifier), store.groupName ?? "Personal")]
        }
        return []
    }

    private var suggestedFolders: [String] {
        let isActiveWorkspace = activeGroupLocation.map {
            $0.storageIdentifier == selectedWorkspaceID?.rawValue
        } ?? false
        if isActiveWorkspace {
            return store.logicalFolderPaths()
        }
        if let selectedWorkspaceID,
           let snapshot = (try? CaptureSpool.shared())?.readSnapshot(),
           let summary = snapshot.workspaces.first(where: { $0.id == selectedWorkspaceID }) {
            return summary.logicalFolderPaths
        }
        return ["/"]
    }

    var body: some View {
        Form {
            Section {
                if !availableWorkspaces.isEmpty {
                    Picker("Workspace", selection: Binding(
                        get: { selectedWorkspaceID ?? availableWorkspaces[0].id },
                        set: { selectedWorkspaceID = $0 }
                    )) {
                        ForEach(availableWorkspaces, id: \.id) { workspace in
                            Text(workspace.name).tag(workspace.id)
                        }
                    }
                    .accessibilityIdentifier("quick-capture-workspace-picker")
                }

                TextField("Folder Path (e.g. /inbox)", text: $folderPathInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("quick-capture-folder-field")
            } header: {
                Text("Default Destination")
            } footer: {
                Text("Items sent with “Quick Share to Spiti” land as new notes here immediately with one tap.")
            }

            if !suggestedFolders.isEmpty {
                Section("Existing Folders") {
                    ForEach(suggestedFolders, id: \.self) { folder in
                        Button {
                            folderPathInput = folder
                            commitSelection()
                        } label: {
                            HStack {
                                Label(
                                    folder == "/" ? "Workspace Root (/)" : folder,
                                    systemImage: folder == "/" ? "house" : "folder"
                                )
                                .foregroundStyle(Color(.label))
                                Spacer()
                                if CanonicalLogicalPath(folderPathInput) == CanonicalLogicalPath(folder) {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.spitiAccent)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Quick Share")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: selectedWorkspaceID) { _, _ in
            commitSelection()
        }
        .onSubmit {
            commitSelection()
        }
        .onDisappear {
            commitSelection()
        }
    }

    private func commitSelection() {
        let canonical = CanonicalLogicalPath(folderPathInput)
        let normalized = canonical.authoredPath
        if folderPathInput != normalized {
            folderPathInput = normalized
        }
        guard let workspaceID = selectedWorkspaceID ?? availableWorkspaces.first?.id else {
            return
        }
        preferences.defaultDestination = CaptureDestination(
            workspaceID: workspaceID,
            logicalFolderPath: normalized
        )
        onChanged?()
    }
}
