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
                Section("Nested Notes") {
                    KanbanChildNotesModePicker(selection: $draft.childNotes)
                        .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
                }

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
                        for idx in normalized.columns.indices {
                            if normalized.columns[idx].isFallback {
                                normalized.columns[idx].rules = []
                            }
                            normalized.columns[idx].childPropertyKey = normalized.columns[idx].trimmedChildPropertyKey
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

            Section {
                HStack(spacing: 8) {
                    TextField(
                        "Property key (e.g. status, phase)",
                        text: Binding(
                            get: { column.childPropertyKey ?? "" },
                            set: { newValue in
                                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                                column.childPropertyKey = trimmed.isEmpty ? nil : newValue
                            }
                        )
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("kanban-column-child-property-field")

                    Menu {
                        Button("None") {
                            column.childPropertyKey = nil
                        }
                        Divider()
                        ForEach(["status", "phase", "assigned_to", "priority", "due"], id: \.self) { suggestion in
                            Button(suggestion) {
                                column.childPropertyKey = suggestion
                            }
                        }
                    } label: {
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 28, minHeight: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Choose child row property")
                    .accessibilityIdentifier("kanban-column-child-property-menu")
                }
            } header: {
                Text("Child Row Property")
            } footer: {
                Text("When Nested Notes is set to Grouped, shows this property's value on attached child rows in this column.")
            }
        }
        .navigationTitle(column.trimmedTitle.isEmpty ? "Edit Column" : column.trimmedTitle)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Apple Settings-style visual schematic paired with a native `SwiftUI.Picker` (`.segmented`)
/// for `KanbanChildNotesMode`. The text-free miniature board illustrations above the segmented
/// control depict how nested child notes appear without explanatory prose.
private struct KanbanChildNotesModePicker: View {
    @Binding var selection: KanbanChildNotesMode

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                ForEach(KanbanChildNotesMode.allCases) { mode in
                    let isSelected = selection == mode
                    KanbanChildNotesIllustration(mode: mode, isSelected: isSelected)
                        .frame(height: 64)
                        .frame(maxWidth: .infinity)
                        .padding(6)
                        .background(
                            Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(
                                    isSelected ? Color.primary : Color(.separator).opacity(0.45),
                                    lineWidth: isSelected ? 2 : 0.75
                                )
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            withAnimation(.snappy(duration: 0.18)) {
                                selection = mode
                            }
                        }
                }
            }
            .accessibilityHidden(true)

            Picker("Nested Notes", selection: $selection) {
                ForEach(KanbanChildNotesMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("kanban-child-notes-picker")
        }
    }
}

private struct KanbanChildNotesIllustration: View {
    let mode: KanbanChildNotesMode
    let isSelected: Bool

    private var parentFill: Color {
        isSelected ? Color.primary.opacity(0.18) : Color.primary.opacity(0.12)
    }

    private var childFill: Color {
        isSelected ? Color.secondary.opacity(0.24) : Color.secondary.opacity(0.16)
    }

    private var lineFill: Color {
        isSelected ? Color.primary.opacity(0.48) : Color.secondary.opacity(0.45)
    }

    private var subLineFill: Color {
        Color.secondary.opacity(0.35)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 5) {
            // Column 1
            miniColumn {
                switch mode {
                case .separate:
                    parentCardBlock
                    standaloneChildBlock
                case .grouped:
                    groupedParentWithChildrenBlock
                case .hidden:
                    parentCardBlock
                }
            }

            // Column 2
            miniColumn {
                switch mode {
                case .separate:
                    standaloneChildBlock
                case .grouped, .hidden:
                    EmptyView()
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func miniColumn<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            content()
            Spacer(minLength: 0)
        }
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            Color(.tertiarySystemFill).opacity(0.55),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
    }

    private var parentCardBlock: some View {
        VStack(alignment: .leading, spacing: 3) {
            Capsule()
                .fill(lineFill)
                .frame(width: 20, height: 3.5)
            Capsule()
                .fill(subLineFill)
                .frame(width: 14, height: 2.5)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(parentFill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }

    private var standaloneChildBlock: some View {
        HStack(spacing: 3) {
            Capsule()
                .fill(subLineFill)
                .frame(width: 14, height: 3)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(childFill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }

    private var groupedParentWithChildrenBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Capsule()
                    .fill(lineFill)
                    .frame(width: 20, height: 3.5)
                Capsule()
                    .fill(subLineFill)
                    .frame(width: 14, height: 2.5)
            }
            .padding(.horizontal, 4)
            .padding(.top, 5)
            .padding(.bottom, 4)

            attachedMiniRow
            attachedMiniRow
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(parentFill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }

    private var attachedMiniRow: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(Color(.separator).opacity(0.5))
                .frame(height: 0.5)
            HStack(spacing: 3) {
                Capsule()
                    .fill(subLineFill)
                    .frame(width: 12, height: 2.5)
                Spacer(minLength: 2)
                Capsule()
                    .fill(childFill)
                    .frame(width: 7, height: 3)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 3)
        }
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
