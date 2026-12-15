import SwiftUI

/// Native sheet editor for configuring Kanban columns, matching rules, colors, folded defaults,
/// column order (left-to-right first-match-wins), and the view-level "Maybe?" catch-all toggle.
struct KanbanColumnsEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var draft: KanbanBoardConfig
    let onSave: (KanbanBoardConfig) -> Void

    init(config: KanbanBoardConfig, onSave: @escaping (KanbanBoardConfig) -> Void) {
        self._draft = State(initialValue: config)
        self.onSave = onSave
    }

    private var allColumnsValid: Bool {
        draft.columns.allSatisfy(\.isValid)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Show \"Maybe?\" Column", isOn: $draft.showMaybeColumn)
                        .accessibilityIdentifier("kanban-editor-show-maybe-toggle")
                    if draft.showMaybeColumn {
                        Toggle("Start \"Maybe?\" Folded", isOn: $draft.maybeStartsFolded)
                            .accessibilityIdentifier("kanban-editor-maybe-folded-toggle")
                    }
                } header: {
                    Text("Board Options")
                } footer: {
                    Text("When enabled, notes matching this view's filter that do not match any explicit column appear in \"Maybe?\".")
                }

                Section {
                    ForEach($draft.columns) { $column in
                        NavigationLink {
                            KanbanColumnRuleEditorView(column: $column)
                        } label: {
                            HStack(spacing: 10) {
                                Circle()
                                    .fill(column.color.swiftUIColor)
                                    .frame(width: 10, height: 10)
                                    .accessibilityHidden(true)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(column.trimmedTitle.isEmpty ? "Untitled Column" : column.trimmedTitle)
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(column.isValid ? Color.primary : Color.red)
                                        if column.startsFolded {
                                            Text("Folded")
                                                .font(.caption2.weight(.medium))
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color(.tertiarySystemFill), in: Capsule())
                                        }
                                    }

                                    if column.rules.isEmpty {
                                        Text("Add at least one property rule")
                                            .font(.caption)
                                            .foregroundStyle(.red)
                                    } else {
                                        Text(column.rules.map(\.summaryLabel).joined(separator: " • "))
                                            .font(.caption)
                                            .foregroundStyle(column.isValid ? Color.secondary : Color.red)
                                            .lineLimit(2)
                                    }
                                }
                            }
                        }
                    }
                    .onMove { offsets, destination in
                        draft.columns.move(fromOffsets: offsets, toOffset: destination)
                    }
                    .onDelete { offsets in
                        draft.columns.remove(atOffsets: offsets)
                    }

                    Button {
                        let newColumn = KanbanColumn(
                            title: "In Progress",
                            color: .blue,
                            startsFolded: false,
                            rules: [
                                KanbanPropertyRule(key: "status", target: .value("in-progress"))
                            ]
                        )
                        draft.columns.append(newColumn)
                    } label: {
                        Label("Add Column", systemImage: "plus.circle")
                    }
                    .accessibilityIdentifier("kanban-editor-add-column")
                } header: {
                    Text("Columns")
                } footer: {
                    Text("Columns are evaluated top-to-bottom (left-to-right on the board). First match wins. Moving a card applies only the target column's rules.")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Kanban Columns")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    EditButton()
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(draft)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(!allColumnsValid)
                    .accessibilityIdentifier("kanban-editor-save")
                }
            }
        }
    }
}

struct KanbanColumnRuleEditorView: View {
    @Binding var column: KanbanColumn

    var body: some View {
        Form {
            Section("Column") {
                TextField("Column Name", text: $column.title)
                    .accessibilityIdentifier("kanban-column-title-field")

                Picker("Color", selection: $column.color) {
                    ForEach(KanbanColumnColor.allCases) { color in
                        HStack {
                            Circle()
                                .fill(color.swiftUIColor)
                                .frame(width: 10, height: 10)
                            Text(color.label)
                        }
                        .tag(color)
                    }
                }

                Toggle("Start Folded", isOn: $column.startsFolded)
            }

            Section {
                ForEach($column.rules) { $rule in
                    KanbanRuleRowEditor(rule: $rule)
                }
                .onDelete { offsets in
                    column.rules.remove(atOffsets: offsets)
                }

                Button {
                    column.rules.append(
                        KanbanPropertyRule(key: "status", target: .value(""))
                    )
                } label: {
                    Label("Add Rule", systemImage: "plus.circle")
                }
                .accessibilityIdentifier("kanban-column-add-rule")
            } header: {
                Text("Matching Rules (All Must Match)")
            } footer: {
                if column.rules.isEmpty {
                    Text("Each explicit column requires at least one property rule.")
                        .foregroundStyle(.red)
                } else {
                    Text("Use Empty to match notes without that property and remove it when moving a card here. Use Current user with assigned_to for dynamic member boards.")
                }
            }
        }
        .navigationTitle(column.trimmedTitle.isEmpty ? "Edit Column" : column.trimmedTitle)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct KanbanRuleRowEditor: View {
    @Binding var rule: KanbanPropertyRule

    private enum TargetKind: String, CaseIterable, Identifiable {
        case value
        case empty
        case currentUser

        var id: String { rawValue }

        var label: String {
            switch self {
            case .value: return "Value"
            case .empty: return "Empty"
            case .currentUser: return "Current user"
            }
        }
    }

    private var kindBinding: Binding<TargetKind> {
        Binding(
            get: {
                switch rule.target {
                case .value: return .value
                case .empty: return .empty
                case .currentUser: return .currentUser
                }
            },
            set: { newKind in
                switch newKind {
                case .value:
                    if case .value = rule.target { break }
                    rule.target = .value("")
                case .empty:
                    rule.target = .empty
                case .currentUser:
                    rule.target = .currentUser
                }
            }
        )
    }

    private var valueTextBinding: Binding<String> {
        Binding(
            get: {
                if case .value(let raw) = rule.target { return raw }
                return ""
            },
            set: { newValue in
                rule.target = .value(newValue)
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Property key (e.g. status, assigned_to)", text: $rule.key)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            Picker("Match", selection: kindBinding) {
                ForEach(TargetKind.allCases) { kind in
                    Text(kind.label).tag(kind)
                }
            }
            .pickerStyle(.segmented)

            if case .value = rule.target {
                TextField("Value (e.g. research, dev-agent)", text: valueTextBinding)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
        }
        .padding(.vertical, 4)
    }
}
