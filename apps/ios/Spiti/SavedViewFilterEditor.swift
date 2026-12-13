import SwiftUI

/// Progressive Filter Sheet (Tier 2 faceted pickers + Tier 3 collapsed Advanced Rules recursive builder)
/// and Save/Edit View sheet ("Pin for everybody" / "Pin for me").
struct SavedViewFilterSheet: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var filter: FilterGroup
    @Binding var sort: SavedViewSort
    @Binding var viewAs: SavedViewPresentation
    @Binding var todoLayout: TodoViewLayout
    @Binding var calendarLayout: CalendarViewLayout
    let onSaveAsView: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var showAdvancedRules: Bool

    init(
        store: WorkspaceStore,
        filter: Binding<FilterGroup>,
        sort: Binding<SavedViewSort>,
        viewAs: Binding<SavedViewPresentation>,
        todoLayout: Binding<TodoViewLayout>,
        calendarLayout: Binding<CalendarViewLayout>,
        onSaveAsView: (() -> Void)? = nil
    ) {
        self.store = store
        self._filter = filter
        self._sort = sort
        self._viewAs = viewAs
        self._todoLayout = todoLayout
        self._calendarLayout = calendarLayout
        self.onSaveAsView = onSaveAsView
        _showAdvancedRules = State(initialValue: filter.wrappedValue.hasNestedGroups)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("View & Sort") {
                    Picker("View As", selection: $viewAs) {
                        ForEach(SavedViewPresentation.allCases) { mode in
                            Label(mode.label, systemImage: mode.defaultIcon).tag(mode)
                        }
                    }
                    .accessibilityIdentifier("filter-view-as-picker")

                    if viewAs == .todos {
                        Picker("Todo Layout", selection: $todoLayout) {
                            ForEach(TodoViewLayout.allCases) { layout in
                                Label(layout.label, systemImage: layout.systemImage).tag(layout)
                            }
                        }
                        .accessibilityIdentifier("filter-todo-layout-picker")
                    } else if viewAs == .calendar {
                        Picker("Calendar Layout", selection: $calendarLayout) {
                            ForEach(CalendarViewLayout.allCases) { layout in
                                Text(layout.label).tag(layout)
                            }
                        }
                    }

                    Picker("Sort By", selection: $sort.field) {
                        ForEach(SavedViewSortField.allCases) { field in
                            Text(field.label).tag(field)
                        }
                    }

                    Picker("Direction", selection: $sort.direction) {
                        Text("Descending").tag(SavedViewSortDirection.descending)
                        Text("Ascending").tag(SavedViewSortDirection.ascending)
                    }
                    .pickerStyle(.segmented)
                }

                if !filter.hasNestedGroups {
                    simpleFacetsSection
                } else {
                    Section {
                        Text("This view uses nested All / Any rules. Edit them in Advanced Rules below.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    DisclosureGroup(isExpanded: $showAdvancedRules) {
                        AdvancedFilterGroupEditor(
                            group: $filter,
                            store: store,
                            depth: 0,
                            onDeleteGroup: nil
                        )
                    } label: {
                        Label("Advanced Rules (All / Any)", systemImage: "line.3.horizontal.decrease.circle")
                    }
                    .accessibilityIdentifier("filter-advanced-disclosure")
                }

                if !filter.isEmpty {
                    Section {
                        Button("Clear All Filters", role: .destructive) {
                            filter = FilterGroup()
                        }
                        .accessibilityIdentifier("filter-clear-all-button")
                    }
                }
            }
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("filter-done-button")
                }
                if let onSaveAsView {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save View") {
                            dismiss()
                            onSaveAsView()
                        }
                        .accessibilityIdentifier("filter-save-view-button")
                    }
                }
            }
        }
    }

    // MARK: - Tier 2 Simple Facets (projected directly into FilterGroup)

    @ViewBuilder
    private var simpleFacetsSection: some View {
        Section("Filters") {
            Picker("Todo Status", selection: statusBinding) {
                Text("Any").tag("")
                Text("Open").tag("open")
                Text("Done").tag("done")
            }

            NavigationLink {
                AssignedMultiSelectPicker(
                    roster: store.roster,
                    selectedTokens: assignedBinding
                )
            } label: {
                LabeledContent("Assigned", value: assignedSummary)
            }

            NavigationLink {
                PathPrefixPicker(
                    paths: availablePathPrefixes,
                    selectedPrefix: pathBinding
                )
            } label: {
                LabeledContent("Path", value: pathBinding.wrappedValue.isEmpty ? "Anywhere" : pathBinding.wrappedValue)
            }

            Picker("Due Date", selection: datePresetBinding(for: .due)) {
                Text("Any").tag(DateFilterPreset?.none)
                ForEach(DateFilterPreset.allCases) { preset in
                    Text(preset.label).tag(Optional(preset))
                }
            }

            Picker("Created", selection: datePresetBinding(for: .createdAt)) {
                Text("Any").tag(DateFilterPreset?.none)
                Text("Today").tag(Optional(DateFilterPreset.today))
                Text("Past 7 Days").tag(Optional(DateFilterPreset.past7Days))
            }

            NavigationLink {
                TagIncludeExcludePicker(
                    allTags: store.index.allTags.map(\.tag),
                    included: includedTagsBinding,
                    excluded: excludedTagsBinding
                )
            } label: {
                LabeledContent("Tags", value: tagsSummary)
            }
        }
    }

    private var availablePathPrefixes: [String] {
        var prefixes = Set<String>()
        for entry in store.index.entries {
            let dir = WorkspacePath.parentDirectory(of: entry.path)
            if !dir.isEmpty {
                let parts = dir.split(separator: "/").map(String.init)
                var running = ""
                for part in parts {
                    running = running.isEmpty ? "/\(part)" : "\(running)/\(part)"
                    prefixes.insert(running)
                }
            }
            if !WorkspacePath.isReadme(entry.path) {
                let stem = entry.path.hasSuffix(".md") ? String(entry.path.dropLast(3)) : entry.path
                prefixes.insert("/\(stem)")
            }
        }
        return prefixes.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private var statusBinding: Binding<String> {
        Binding(
            get: {
                guard let rule = topLevelRule(field: .status) else { return "" }
                if rule.op == .notEquals && rule.value.stringValue.lowercased() == "done" {
                    return "open"
                }
                return rule.value.stringValue.lowercased()
            },
            set: { newValue in
                if newValue.isEmpty {
                    removeTopLevelRule(field: .status)
                } else if newValue == "open" {
                    setTopLevelRule(FilterRule(field: .status, op: .notEquals, value: .string("done")))
                } else {
                    setTopLevelRule(FilterRule(field: .status, op: .equals, value: .string(newValue)))
                }
            }
        )
    }

    private var assignedBinding: Binding<Set<String>> {
        Binding(
            get: {
                Set(topLevelRule(field: .assigned)?.value.listValue ?? [])
            },
            set: { newSet in
                if newSet.isEmpty {
                    removeTopLevelRule(field: .assigned)
                } else {
                    setTopLevelRule(FilterRule(field: .assigned, op: .inList, value: .stringList(newSet.sorted())))
                }
            }
        )
    }

    private var assignedSummary: String {
        let tokens = assignedBinding.wrappedValue
        if tokens.isEmpty { return "Anyone" }
        return tokens.sorted().map { token -> String in
            if token == SavedViewAssigneeToken.currentUser { return "Me" }
            if token == SavedViewAssigneeToken.unassigned { return "Unassigned" }
            if let uuid = UUID(uuidString: token),
               let member = store.roster?.members.first(where: { $0.id == uuid }) {
                return member.name
            }
            return token
        }.joined(separator: ", ")
    }

    private var pathBinding: Binding<String> {
        Binding(
            get: { topLevelRule(field: .path)?.value.stringValue ?? "" },
            set: { newValue in
                let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    removeTopLevelRule(field: .path)
                } else {
                    setTopLevelRule(FilterRule(field: .path, op: .startsWith, value: .string(trimmed)))
                }
            }
        )
    }

    private func datePresetBinding(for field: FilterField) -> Binding<DateFilterPreset?> {
        Binding(
            get: {
                guard let rule = topLevelRule(field: field) else { return nil }
                if case .date(.preset(let preset)) = rule.value { return preset }
                return nil
            },
            set: { preset in
                if let preset {
                    setTopLevelRule(FilterRule(field: field, op: .equals, value: .date(.preset(preset))))
                } else {
                    removeTopLevelRule(field: field)
                }
            }
        )
    }

    private var includedTagsBinding: Binding<Set<String>> {
        Binding(
            get: {
                Set(topLevelRule(field: .tags, op: .inList)?.value.listValue ?? [])
            },
            set: { newSet in
                if newSet.isEmpty {
                    removeTopLevelRule(field: .tags, op: .inList)
                } else {
                    setTopLevelRule(FilterRule(field: .tags, op: .inList, value: .stringList(newSet.sorted())), matchingOp: .inList)
                }
            }
        )
    }

    private var excludedTagsBinding: Binding<Set<String>> {
        Binding(
            get: {
                Set(topLevelRule(field: .tags, op: .notInList)?.value.listValue ?? [])
            },
            set: { newSet in
                if newSet.isEmpty {
                    removeTopLevelRule(field: .tags, op: .notInList)
                } else {
                    setTopLevelRule(FilterRule(field: .tags, op: .notInList, value: .stringList(newSet.sorted())), matchingOp: .notInList)
                }
            }
        )
    }

    private var tagsSummary: String {
        let inc = includedTagsBinding.wrappedValue.sorted().map { "#\($0)" }
        let exc = excludedTagsBinding.wrappedValue.sorted().map { "-#\($0)" }
        let all = inc + exc
        return all.isEmpty ? "Any" : all.joined(separator: ", ")
    }

    private func topLevelRule(field: FilterField, op: FilterOperator? = nil) -> FilterRule? {
        for node in filter.children {
            if case .rule(let r) = node, r.field == field {
                if let op, r.op != op { continue }
                return r
            }
        }
        return nil
    }

    private func setTopLevelRule(_ rule: FilterRule, matchingOp: FilterOperator? = nil) {
        if let idx = filter.children.firstIndex(where: {
            if case .rule(let r) = $0, r.field == rule.field {
                if let matchingOp { return r.op == matchingOp }
                return true
            }
            return false
        }) {
            filter.children[idx] = .rule(rule)
        } else {
            filter.children.append(.rule(rule))
        }
    }

    private func removeTopLevelRule(field: FilterField, op: FilterOperator? = nil) {
        filter.children.removeAll { node in
            if case .rule(let r) = node, r.field == field {
                if let op { return r.op == op }
                return true
            }
            return false
        }
    }
}

// MARK: - Tier 2 Supporting Pickers

private struct AssignedMultiSelectPicker: View {
    let roster: HouseholdRoster?
    @Binding var selectedTokens: Set<String>

    var body: some View {
        List {
            toggleRow(title: "Me (dynamic)", token: SavedViewAssigneeToken.currentUser)
            toggleRow(title: "Unassigned", token: SavedViewAssigneeToken.unassigned)
            if let members = roster?.members, !members.isEmpty {
                Section("Household Members") {
                    ForEach(members) { member in
                        toggleRow(title: member.name, token: member.id.uuidString)
                    }
                }
            }
        }
        .navigationTitle("Assigned")
    }

    private func toggleRow(title: String, token: String) -> some View {
        Button {
            if selectedTokens.contains(token) {
                selectedTokens.remove(token)
            } else {
                selectedTokens.insert(token)
            }
        } label: {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                if selectedTokens.contains(token) {
                    Image(systemName: "checkmark").foregroundStyle(Color.spitiAccent)
                }
            }
        }
    }
}

private struct PathPrefixPicker: View {
    let paths: [String]
    @Binding var selectedPrefix: String

    var body: some View {
        List {
            Section {
                TextField("/projects/move-to-platy-gialos", text: $selectedPrefix)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !selectedPrefix.isEmpty {
                    Button("Clear Path Filter", role: .destructive) {
                        selectedPrefix = ""
                    }
                }
            }
            if !paths.isEmpty {
                Section("Existing Paths") {
                    ForEach(paths, id: \.self) { path in
                        Button {
                            selectedPrefix = path
                        } label: {
                            HStack {
                                Text(path).foregroundStyle(.primary)
                                Spacer()
                                if selectedPrefix.caseInsensitiveCompare(path) == .orderedSame {
                                    Image(systemName: "checkmark").foregroundStyle(Color.spitiAccent)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Path Starts With")
    }
}

private struct TagIncludeExcludePicker: View {
    let allTags: [String]
    @Binding var included: Set<String>
    @Binding var excluded: Set<String>

    var body: some View {
        List {
            if allTags.isEmpty {
                Text("No tags found in this household yet.")
                    .foregroundStyle(.secondary)
            } else {
                Section("Include Any Of") {
                    ForEach(allTags, id: \.self) { tag in
                        Button {
                            if included.contains(tag) {
                                included.remove(tag)
                            } else {
                                included.insert(tag)
                                excluded.remove(tag)
                            }
                        } label: {
                            HStack {
                                Text("#\(tag)").foregroundStyle(.primary)
                                Spacer()
                                if included.contains(tag) {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.spitiAccent)
                                }
                            }
                        }
                    }
                }

                Section("Exclude Any Of") {
                    ForEach(allTags, id: \.self) { tag in
                        Button {
                            if excluded.contains(tag) {
                                excluded.remove(tag)
                            } else {
                                excluded.insert(tag)
                                included.remove(tag)
                            }
                        } label: {
                            HStack {
                                Text("#\(tag)").foregroundStyle(.primary)
                                Spacer()
                                if excluded.contains(tag) {
                                    Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Tags")
    }
}

// MARK: - Tier 3 Recursive All / Any Rule Builder

struct AdvancedFilterGroupEditor: View {
    @Binding var group: FilterGroup
    @ObservedObject var store: WorkspaceStore
    let depth: Int
    let onDeleteGroup: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(depth == 0 ? "Match" : "Nested group")
                    .font(.subheadline.weight(.semibold))
                Picker("Match", selection: $group.match) {
                    Text("All (AND)").tag(FilterMatchMode.all)
                    Text("Any (OR)").tag(FilterMatchMode.any)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 200)

                Spacer()

                if let onDeleteGroup {
                    Button(role: .destructive, action: onDeleteGroup) {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove group")
                }
            }

            ForEach(group.children.indices, id: \.self) { index in
                childView(at: index)
            }

            HStack(spacing: 12) {
                Button {
                    group.children.append(.rule(FilterRule(field: .tags, op: .inList, value: .stringList([]))))
                } label: {
                    Label("Add Rule", systemImage: "plus.circle")
                        .font(.footnote.weight(.medium))
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("advanced-add-rule-\(depth)")

                Button {
                    let opposite: FilterMatchMode = group.match == .all ? .any : .all
                    group.children.append(.group(FilterGroup(match: opposite, children: [
                        .rule(FilterRule(field: .due, op: .lessThanOrEqual, value: .date(.relativeDays(7))))
                    ])))
                } label: {
                    Label("Add Group", systemImage: "folder.badge.plus")
                        .font(.footnote.weight(.medium))
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("advanced-add-group-\(depth)")
            }
            .padding(.top, 4)
        }
        .padding(.vertical, 6)
        .padding(.leading, depth > 0 ? 10 : 0)
        .overlay(alignment: .leading) {
            if depth > 0 {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.spitiAccent.opacity(0.45))
                    .frame(width: 2)
            }
        }
    }

    @ViewBuilder
    private func childView(at index: Int) -> some View {
        if index < group.children.count {
            switch group.children[index] {
            case .rule:
                let ruleBinding = Binding<FilterRule>(
                    get: {
                        if index < group.children.count, case .rule(let r) = group.children[index] {
                            return r
                        }
                        return FilterRule(field: .text, op: .contains, value: .string(""))
                    },
                    set: { newRule in
                        if index < group.children.count {
                            group.children[index] = .rule(newRule)
                        }
                    }
                )
                AdvancedFilterRuleRow(rule: ruleBinding) {
                    if index < group.children.count {
                        group.children.remove(at: index)
                    }
                }
            case .group:
                let subGroupBinding = Binding<FilterGroup>(
                    get: {
                        if index < group.children.count, case .group(let g) = group.children[index] {
                            return g
                        }
                        return FilterGroup()
                    },
                    set: { newGroup in
                        if index < group.children.count {
                            group.children[index] = .group(newGroup)
                        }
                    }
                )
                AdvancedFilterGroupEditor(
                    group: subGroupBinding,
                    store: store,
                    depth: depth + 1,
                    onDeleteGroup: {
                        if index < group.children.count {
                            group.children.remove(at: index)
                        }
                    }
                )
            }
        }
    }
}

private struct AdvancedFilterRuleRow: View {
    @Binding var rule: FilterRule
    let onDelete: () -> Void
    @State private var rawTextInput: String

    init(rule: Binding<FilterRule>, onDelete: @escaping () -> Void) {
        self._rule = rule
        self.onDelete = onDelete
        self._rawTextInput = State(initialValue: rule.wrappedValue.value.stringValue)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Picker("Field", selection: fieldBinding) {
                    ForEach(FilterField.standardFields, id: \.self) { field in
                        Text(field.label).tag(field)
                    }
                }
                .labelsHidden()

                Picker("Operator", selection: $rule.op) {
                    ForEach(rule.field.allowedOperators, id: \.self) { op in
                        Text(op.label).tag(op)
                    }
                }
                .labelsHidden()

                Spacer()

                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Remove rule")
            }

            if rule.op.requiresValue {
                valueEditor
            }
        }
        .padding(8)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
    }

    private var fieldBinding: Binding<FilterField> {
        Binding(
            get: { rule.field },
            set: { nextField in
                rule.field = nextField
                if !nextField.allowedOperators.contains(rule.op) {
                    rule.op = nextField.defaultOperator
                }
                if nextField.isDateField {
                    rule.value = .date(.relativeDays(0))
                    rawTextInput = ""
                } else if nextField == .tags || nextField == .assigned {
                    rule.value = .stringList([])
                    rawTextInput = ""
                } else {
                    rule.value = .string("")
                    rawTextInput = ""
                }
            }
        )
    }

    @ViewBuilder
    private var valueEditor: some View {
        if rule.field.isDateField {
            HStack(spacing: 8) {
                Stepper(value: relativeDaysBinding, in: -365...365) {
                    Text(dateLabel)
                        .font(.footnote.monospacedDigit())
                }
            }
        } else {
            TextField(placeholderText, text: $rawTextInput)
                .textFieldStyle(.roundedBorder)
                .font(.footnote)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onChange(of: rawTextInput) { _, newText in
                    if rule.field == .tags || rule.field == .assigned || rule.op == .inList || rule.op == .notInList {
                        let parts = newText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                        rule.value = .stringList(parts)
                    } else {
                        rule.value = .string(newText)
                    }
                }
        }
    }

    private var placeholderText: String {
        switch rule.field {
        case .tags: return "tag1, tag2"
        case .assigned: return "current_user, unassigned"
        case .path: return "/projects/move-to-platy-gialos"
        case .type: return "todo, note, calendar, contact"
        case .status: return "open, done"
        default: return "value"
        }
    }

    private var dateLabel: String {
        if case .date(let d) = rule.value { return d.displayLabel }
        return "Today"
    }

    private var relativeDaysBinding: Binding<Int> {
        Binding(
            get: {
                if case .date(.relativeDays(let days)) = rule.value { return days }
                return 0
            },
            set: { days in
                rule.value = .date(.relativeDays(days))
            }
        )
    }
}

// MARK: - Save / Edit View Sheet ("Pin for everybody" / "Pin for me")

struct SaveViewSheet: View {
    let existingView: SavedView?
    let filter: FilterGroup
    let sort: SavedViewSort
    let viewAs: SavedViewPresentation
    let todoLayout: TodoViewLayout
    let calendarLayout: CalendarViewLayout
    let onSave: (_ title: String, _ pinForEverybody: Bool, _ pinForMe: Bool, _ showCount: Bool, _ showUnread: Bool, _ todoLayout: TodoViewLayout, _ calendarLayout: CalendarViewLayout) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var pinForEverybody: Bool
    @State private var pinForMe: Bool
    @State private var showMatchingCount: Bool
    @State private var showUnreadIndicator: Bool
    @State private var selectedTodoLayout: TodoViewLayout
    @State private var selectedCalendarLayout: CalendarViewLayout

    init(
        existingView: SavedView? = nil,
        filter: FilterGroup,
        sort: SavedViewSort,
        viewAs: SavedViewPresentation,
        todoLayout: TodoViewLayout,
        calendarLayout: CalendarViewLayout,
        onSave: @escaping (_ title: String, _ pinForEverybody: Bool, _ pinForMe: Bool, _ showCount: Bool, _ showUnread: Bool, _ todoLayout: TodoViewLayout, _ calendarLayout: CalendarViewLayout) -> Void
    ) {
        self.existingView = existingView
        self.filter = filter
        self.sort = sort
        self.viewAs = viewAs
        self.todoLayout = todoLayout
        self.calendarLayout = calendarLayout
        self.onSave = onSave
        _title = State(initialValue: existingView?.title ?? "")
        _pinForEverybody = State(initialValue: existingView.map { $0.scope == .household } ?? true)
        _pinForMe = State(initialValue: existingView.map { $0.scope == .personal } ?? false)
        _showMatchingCount = State(initialValue: existingView?.showMatchingCount ?? true)
        _showUnreadIndicator = State(initialValue: existingView?.showUnreadIndicator ?? false)
        _selectedTodoLayout = State(initialValue: existingView?.todoLayout ?? todoLayout)
        _selectedCalendarLayout = State(initialValue: existingView?.calendarLayout ?? calendarLayout)
    }

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (pinForEverybody || pinForMe)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("View Name") {
                    TextField("e.g. My Move Tasks", text: $title)
                        .accessibilityIdentifier("save-view-title-field")
                }

                Section("Pin To Sidebar") {
                    Toggle("Pin for everybody", isOn: $pinForEverybody)
                        .accessibilityIdentifier("save-view-pin-everybody")
                    Toggle("Pin for me", isOn: $pinForMe)
                        .accessibilityIdentifier("save-view-pin-me")
                }

                Section("Sidebar Indicators") {
                    Toggle("Show matching items count", isOn: $showMatchingCount)
                        .accessibilityIdentifier("save-view-show-count")
                    Toggle("Show unread items indicator", isOn: $showUnreadIndicator)
                        .accessibilityIdentifier("save-view-show-unread")
                }

                if viewAs == .todos {
                    Section("Todo Layout") {
                        Picker("Layout", selection: $selectedTodoLayout) {
                            ForEach(TodoViewLayout.allCases) { layout in
                                Label(layout.label, systemImage: layout.systemImage).tag(layout)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                } else if viewAs == .calendar {
                    Section("Calendar Layout") {
                        Picker("Layout", selection: $selectedCalendarLayout) {
                            ForEach(CalendarViewLayout.allCases) { layout in
                                Text(layout.label).tag(layout)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                }
            }
            .navigationTitle(existingView == nil ? "Save View" : "Edit View")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(
                            title.trimmingCharacters(in: .whitespacesAndNewlines),
                            pinForEverybody,
                            pinForMe,
                            showMatchingCount,
                            showUnreadIndicator,
                            selectedTodoLayout,
                            selectedCalendarLayout
                        )
                        dismiss()
                    }
                    .disabled(!canSave)
                    .accessibilityIdentifier("save-view-confirm-button")
                }
            }
        }
    }
}
