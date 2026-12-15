import SwiftUI

/// Native sheet editor for configuring Kanban columns, matching rules, colors, folded defaults,
/// fallback catch-all behavior, and column order (left-to-right first-match-wins).
struct KanbanColumnsEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State private var draft: KanbanBoardConfig
    let viewFilter: FilterGroup
    let onSave: (KanbanBoardConfig) -> Void

    init(
        config: KanbanBoardConfig,
        viewFilter: FilterGroup = FilterGroup(),
        onSave: @escaping (KanbanBoardConfig) -> Void
    ) {
        self._draft = State(initialValue: config)
        self.viewFilter = viewFilter
        self.onSave = onSave
    }

    private var columnIssues: [String: String] {
        KanbanColumnValidator.validate(columns: draft.columns, against: viewFilter)
    }

    private var allColumnsValid: Bool {
        let issues = columnIssues
        return draft.columns.allSatisfy { $0.isValid && issues[$0.id] == nil }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach($draft.columns) { $column in
                        let conflictIssue = columnIssues[column.id]
                        let isRowValid = column.isValid && conflictIssue == nil
                        NavigationLink {
                            KanbanColumnRuleEditorView(
                                column: $column,
                                viewFilter: viewFilter,
                                onToggleFallback: { enabled in
                                    guard enabled else { return }
                                    for idx in draft.columns.indices where draft.columns[idx].id != column.id {
                                        draft.columns[idx].isFallback = false
                                    }
                                }
                            )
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
                                            .foregroundStyle(isRowValid ? Color.primary : Color.red)
                                        if column.startsFolded {
                                            Text("Folded")
                                                .font(.caption2.weight(.medium))
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color(.tertiarySystemFill), in: Capsule())
                                        }
                                    }

                                    if let conflictIssue {
                                        Label(conflictIssue, systemImage: "exclamationmark.triangle.fill")
                                            .font(.caption)
                                            .foregroundStyle(.red)
                                            .lineLimit(3)
                                    } else if column.isFallback {
                                        Text("Fallback (unmatched notes)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    } else if column.rules.isEmpty {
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
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var normalized = draft
                        for idx in normalized.columns.indices where normalized.columns[idx].isFallback {
                            normalized.columns[idx].rules = []
                        }
                        onSave(normalized)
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
    var viewFilter: FilterGroup = FilterGroup()
    var onToggleFallback: ((Bool) -> Void)? = nil

    private var conflictIssue: String? {
        KanbanColumnValidator.validate(column: column, against: viewFilter)
    }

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
                Toggle(
                    "Use as Fallback",
                    isOn: Binding(
                        get: { column.isFallback },
                        set: { newValue in
                            column.isFallback = newValue
                            onToggleFallback?(newValue)
                        }
                    )
                )
                .accessibilityIdentifier("kanban-column-fallback-toggle")
            } footer: {
                Text("Shows notes that match this board's filters but don't match any other column. Fallback columns don't take matching rules.")
            }

            if !column.isFallback {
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
                    if let conflictIssue {
                        Label(conflictIssue, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    } else if column.rules.isEmpty {
                        Text("Each column requires at least one property rule unless it is used as a fallback.")
                            .foregroundStyle(.red)
                    } else {
                        Text("Use Empty to match notes without that property and remove it when moving a card here. Use Current user with assigned_to for dynamic member boards.")
                    }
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
