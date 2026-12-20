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

struct FolderTitlePropertiesSettings: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let target: SettingsPathTarget

    @State private var query = ""
    @State private var failure: String?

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
        let options = propertyOptions
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = PropertySchema.normalizeKey(search)
        List {
            Section {
                if inherited {
                    Text("Inherits folder settings")
                        .foregroundStyle(.secondary)
                } else {
                    Button("Use inherited settings") { save(nil) }
                        .disabled(!canEdit)
                }
            } footer: {
                Text("Choose the properties shown beneath document titles in this folder and its subfolders.")
            }
            Section {
                ForEach(options.filter {
                    search.isEmpty || $0.key.localizedCaseInsensitiveContains(search)
                        || $0.value.localizedCaseInsensitiveContains(search)
                }.sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }, id: \.key) { option in
                    Toggle(option.value, isOn: Binding(
                        get: { selection.contains(option.key) },
                        set: { enabled in
                            var keys = selection.filter { $0 != option.key }
                            if enabled { keys.append(option.key) }
                            save(keys)
                        }
                    ))
                    .disabled(!canEdit)
                    .accessibilityIdentifier("title-property-\(option.key)")
                }
                if !candidate.isEmpty, options[candidate] == nil, !PropertySchema.isSystemKey(candidate) {
                    Button("Add “\(search)”") {
                        save(selection + [candidate])
                        query = ""
                    }
                    .disabled(!canEdit)
                }
            }
        }
        .navigationTitle("Show under title")
        .searchable(text: $query, prompt: "Find or add a property")
        .alert("Couldn't save title properties", isPresented: Binding(
            get: { failure != nil },
            set: { if !$0 { failure = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private var propertyOptions: [String: String] {
        var labels = store.documentPropertyLabels()
        for field in HistoryMetadataField.allCases {
            labels[field.rawValue] = field.label
        }
        for key in selection where labels[key] == nil {
            labels[key] = key
        }
        return labels
    }

    private func save(_ keys: [String]?) {
        do {
            try sync.setFolderTitleProperties(keys, at: target)
        } catch {
            failure = error.localizedDescription
        }
    }
}
