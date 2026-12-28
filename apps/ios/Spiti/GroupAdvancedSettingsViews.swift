import SwiftUI

extension WorkspaceStore {
    func isScopePathDirectory(_ scopePath: String) -> Bool {
        if scopePath == "/" { return true }
        let normalized = LayeredSettingsResolver.normalizePath(scopePath).lowercased()
        if sharedPathSettings.keys.contains(where: {
            LayeredSettingsResolver.normalizePath($0).lowercased() == normalized
        }) {
            return true
        }
        let dirPrefix = normalized.dropFirst() + "/"
        return paths.contains { $0.lowercased().hasPrefix(dirPrefix) }
    }
}

// MARK: - Group Advanced (Properties >, Hidden Paths >)

struct GroupAdvancedView: View {
    let store: WorkspaceStore
    let sync: WorkspaceSyncCoordinator

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    GroupPropertiesSettingsView(store: store, sync: sync)
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemImage: "list.bullet.rectangle", color: .indigo, size: 26)
                        Text("Properties")
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Text("\(store.autoHidePropertyKeys.count)")
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                }
                .accessibilityIdentifier("group-properties-row")

                NavigationLink {
                    GroupHiddenPathsSettingsView(store: store, sync: sync)
                } label: {
                    HStack(spacing: 12) {
                        SettingsIconBadge(systemImage: "eye.slash.fill", color: .gray, size: 26)
                        Text("Hidden Paths")
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        let hiddenCount = store.explicitHiddenPathOverrides.count
                        if hiddenCount > 0 {
                            Text("\(hiddenCount)")
                                .foregroundStyle(HighContrastTint.secondaryText)
                        }
                    }
                }
                .accessibilityIdentifier("group-hidden-paths-row")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Advanced")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct GroupHiddenPathsSettingsView: View {
    let store: WorkspaceStore
    let sync: WorkspaceSyncCoordinator
    @State private var errorMessage: String?

    private var hiddenOverrides: [LayeredSettingsResolver.HiddenPathOverride] {
        store.explicitHiddenPathOverrides
    }

    var body: some View {
        List {
            Section {
                Toggle(
                    "Show Hidden Paths",
                    isOn: Binding(
                        get: { store.showHiddenPaths },
                        set: { store.showHiddenPaths = $0 }
                    )
                )
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("settings-show-hidden-paths-toggle")
            }

            if hiddenOverrides.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("No Hidden Paths", systemImage: "eye.slash")
                    } description: {
                        Text("Open Settings → Advanced on any note or folder to hide it from listings.")
                    }
                    .listRowBackground(Color.clear)
                }
            } else {
                Section("Hidden Paths") {
                    ForEach(hiddenOverrides) { entry in
                        let isDir = store.isScopePathDirectory(entry.scopePath)
                        let target = SettingsPathTarget(
                            scopePath: entry.scopePath,
                            isDirectory: isDir,
                            displayTitle: entry.scopePath
                        )
                        NavigationLink {
                            PathAdvancedContentView(
                                store: store,
                                sync: sync,
                                target: target
                            )
                        } label: {
                            Text(entry.scopePath)
                                .foregroundStyle(.primary)
                        }
                        .accessibilityIdentifier("hidden-path-row-\(entry.scopePath)")
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button("Unhide") {
                                unhide(entry, target: target)
                            }
                            .tint(.secondary)
                        }
                    }
                }
            }

            if let errorMessage {
                Section {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Hidden Paths")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func unhide(_ entry: LayeredSettingsResolver.HiddenPathOverride, target: SettingsPathTarget) {
        errorMessage = nil
        do {
            if entry.isPersonalHidden {
                try store.setPersonalPathHidden(false, forScopePath: entry.scopePath)
            }
            if entry.isSharedHidden {
                try sync.setSharedPathHidden(false, for: target)
            }
            UISelectionFeedbackGenerator().selectionChanged()
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            errorMessage = "Couldn’t unhide \(entry.scopePath)."
        }
    }
}

// MARK: - Workspace Properties

struct GroupPropertiesSettingsView: View {
    let store: WorkspaceStore
    let sync: WorkspaceSyncCoordinator
    @State private var newKey = ""
    @State private var showSaveError = false
    @FocusState private var isAddFieldFocused: Bool

    private var canEdit: Bool {
        sync.canRenameGroup
    }

    private var keys: [String] {
        store.autoHidePropertyKeys
    }

    private var trimmedNewKey: String {
        newKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var newKeyTooLong: Bool {
        trimmedNewKey.utf8.count > NotesInvite.maxNameUTF8Bytes
    }

    private var newKeyAlreadyExists: Bool {
        let id = NoteDocument.normalizedKey(trimmedNewKey)
        return keys.contains { NoteDocument.normalizedKey($0) == id }
    }

    private var canAddTypedKey: Bool {
        canEdit && !trimmedNewKey.isEmpty && !newKeyTooLong && !newKeyAlreadyExists
    }

    private var visiblePropertyKeys: [String] {
        let hidden = Set(keys.map(NoteDocument.normalizedKey))
        return store.index.summaryPropertyKeys.filter { key in
            !hidden.contains(NoteDocument.normalizedKey(key))
        }
    }

    var body: some View {
        Form {
            Section("Auto-Hide") {
                if keys.isEmpty {
                    Text("No auto-hidden properties")
                        .foregroundStyle(HighContrastTint.secondaryText)
                } else {
                    ForEach(keys, id: \.self) { key in
                        HStack(spacing: 12) {
                            Text(key)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            if canEdit {
                                Button {
                                    removeKey(key)
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .foregroundStyle(HighContrastTint.overdueText)
                                        .imageScale(.medium)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove \(key)")
                                .accessibilityIdentifier("auto-hide-remove-\(key)")
                            }
                        }
                    }
                    .onDelete { offsets in
                        guard canEdit else { return }
                        var updated = keys
                        updated.remove(atOffsets: offsets)
                        saveKeys(updated)
                    }
                }

                if canEdit {
                    HStack(spacing: 12) {
                        TextField("Add property key", text: $newKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .focused($isAddFieldFocused)
                            .onSubmit(addTypedKey)
                            .accessibilityIdentifier("auto-hide-add-field")
                        Button(action: addTypedKey) {
                            Image(systemName: "plus.circle.fill")
                                .foregroundStyle(canAddTypedKey ? Color.accentColor : Color(.tertiaryLabel))
                                .imageScale(.medium)
                        }
                        .buttonStyle(.plain)
                        .disabled(!canAddTypedKey)
                        .accessibilityLabel("Add property key")
                        .accessibilityIdentifier("auto-hide-add-button")
                    }
                }

                if newKeyTooLong {
                    Text("Shorten the property name to add it.")
                        .font(.footnote)
                        .foregroundStyle(HighContrastTint.secondaryText)
                } else if newKeyAlreadyExists {
                    Text("“\(trimmedNewKey)” is already auto-hidden.")
                        .font(.footnote)
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            }

            Section("Used in This Workspace") {
                let propertyKeys = visiblePropertyKeys
                if propertyKeys.isEmpty {
                    Text("No other keys found")
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
                ForEach(propertyKeys, id: \.self) { key in
                    if canEdit {
                        Button {
                            addKey(key)
                        } label: {
                            HStack(spacing: 12) {
                                Text(key)
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                Image(systemName: "plus.circle.fill")
                                    .foregroundStyle(Color.accentColor)
                                    .imageScale(.medium)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Auto-hide \(key)")
                        .accessibilityIdentifier("auto-hide-suggest-\(key)")
                    } else {
                        Text(key)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Properties")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Couldn’t save auto-hide properties", isPresented: $showSaveError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again.")
        }
    }

    private func addTypedKey() {
        guard canAddTypedKey else { return }
        if addKey(trimmedNewKey) {
            newKey = ""
        }
    }

    @discardableResult
    private func addKey(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = NoteDocument.normalizedKey(trimmed)
        guard !id.isEmpty, !keys.contains(where: { NoteDocument.normalizedKey($0) == id }) else {
            return false
        }
        return saveKeys(keys + [trimmed])
    }

    private func removeKey(_ key: String) {
        let id = NoteDocument.normalizedKey(key)
        let updated = keys.filter { NoteDocument.normalizedKey($0) != id }
        saveKeys(updated)
    }

    @discardableResult
    private func saveKeys(_ updated: [String]) -> Bool {
        do {
            try sync.setAutoHideProperties(updated)
            UISelectionFeedbackGenerator().selectionChanged()
            return true
        } catch {
            UINotificationFeedbackGenerator().notificationOccurred(.error)
            showSaveError = true
            return false
        }
    }
}
