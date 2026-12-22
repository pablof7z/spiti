import SwiftUI

struct DocumentTitleProperties: View {
    let fields: [PathMetadataField]
    let roster: HouseholdRoster?

    var body: some View {
        if !fields.isEmpty {
            if fields.contains(where: {
                if case .date = $0.value { return true }
                return false
            }) {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    labels(now: context.date)
                }
            } else {
                labels(now: .now)
            }
        }
    }

    private func labels(now: Date) -> some View {
        Text(fields.map { field in
            "\(field.label): \(field.value.displayText(roster: roster, now: now))"
        }.joined(separator: " · "))
        .font(.subheadline)
        .foregroundStyle(HighContrastTint.secondaryText)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("document-title-properties")
    }
}

struct FolderTitleKeysEditor: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let target: SettingsPathTarget

    @State private var rows: [TitleKeyDraft] = []
    @State private var focusedID: UUID?
    @State private var failure: String?
    @State private var didLoad = false

    private struct TitleKeyDraft: Identifiable, Equatable {
        let id: UUID
        var key: String
    }

    private var inherited: Bool {
        LayeredSettingsResolver.folderTitleProperties(
            at: target.scopePath, rules: store.folderTitleRules, inherited: false
        ) == nil
    }

    private var selection: [String] {
        LayeredSettingsResolver.folderTitleProperties(at: target.scopePath, rules: store.folderTitleRules) ?? []
    }

    private var canEdit: Bool {
        sync.isLinked ? sync.canRenameGroup : store.folder != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if inherited {
                Text("Inherits folder settings")
                    .foregroundStyle(.secondary)
            } else {
                Button("Use inherited settings") { save(nil) }
                    .disabled(!canEdit)
            }
            ForEach(rows) { row in
                keyRow(row)
            }
            Button {
                let draft = TitleKeyDraft(id: UUID(), key: "")
                rows.append(draft)
                focusedID = draft.id
            } label: {
                Label("Add property", systemImage: "plus")
            }
            .disabled(!canEdit)
            .accessibilityIdentifier("title-property-add")
        }
        .onAppear {
            guard !didLoad else { return }
            didLoad = true
            rows = selection.map { TitleKeyDraft(id: UUID(), key: $0) }
        }
        .onChange(of: selection) { _, keys in
            let current = rows.map(\.key).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if current != keys && focusedID == nil {
                rows = keys.map { TitleKeyDraft(id: UUID(), key: $0) }
            }
        }
        .alert("Couldn't save title properties", isPresented: Binding(
            get: { failure != nil },
            set: { if !$0 { failure = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func keyRow(_ row: TitleKeyDraft) -> some View {
        let index = rows.firstIndex(where: { $0.id == row.id })
        let suggestions = suggestionKeys.filter { candidate in
            !rows.contains { other in
                other.id != row.id && PropertySchema.normalizeKey(other.key) == PropertySchema.normalizeKey(candidate)
            }
        }
        return HStack(spacing: 8) {
            InlinePropertyTextField(
                placeholder: "Property",
                text: Binding(
                    get: { row.key },
                    set: { newValue in
                        guard let index else { return }
                        rows[index].key = newValue
                    }
                ),
                isFocused: Binding(
                    get: { focusedID == row.id },
                    set: { focused in
                        if focused { focusedID = row.id }
                        else if focusedID == row.id { focusedID = nil }
                    }
                ),
                autocapitalizationType: .none,
                autocorrectionType: .no,
                accessibilityLabel: "Property name",
                accessibilityIdentifier: row.key.isEmpty ? "title-property-draft" : "title-property-\(row.key)",
                onSubmit: { commit() },
                onEndEditing: { commit() }
            )
            if !suggestions.isEmpty {
                Menu {
                    ForEach(suggestions, id: \.self) { suggestion in
                        Button(suggestion) {
                            guard let index else { return }
                            rows[index].key = suggestion
                            commit()
                        }
                    }
                } label: {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("Choose property")
            }
            Button {
                rows.removeAll { $0.id == row.id }
                if focusedID == row.id { focusedID = nil }
                commit()
            } label: {
                Image(systemName: "minus.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .disabled(!canEdit)
            .accessibilityLabel("Remove property")
            .accessibilityIdentifier(row.key.isEmpty ? "title-property-remove-draft" : "title-property-remove-\(row.key)")
        }
        .disabled(!canEdit)
    }

    private var suggestionKeys: [String] {
        var labels = store.documentPropertyLabels()
        for field in HistoryMetadataField.allCases {
            labels[field.rawValue] = field.label
        }
        return labels.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func commit() {
        var seen: Set<String> = []
        var keys: [String] = []
        for row in rows {
            let key = PropertySchema.normalizeKey(row.key)
            guard !key.isEmpty, NoteDocument.isValidKey(key) else { continue }
            if seen.insert(key).inserted {
                keys.append(key)
            }
        }
        save(keys)
    }

    private func save(_ keys: [String]?) {
        do {
            try sync.setFolderTitleProperties(keys, at: target)
        } catch {
            failure = error.localizedDescription
        }
    }
}
