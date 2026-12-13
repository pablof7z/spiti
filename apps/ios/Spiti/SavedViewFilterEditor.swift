import SwiftUI

/// Identifies a single criterion being added or edited in `FilterCriterionPickerSheet`.
struct FilterCriterionDraft: Identifiable, Equatable {
    let id: String
    let existingIndex: Int?
    var rule: FilterRule

    init(existingIndex: Int? = nil, rule: FilterRule) {
        self.id = rule.id
        self.existingIndex = existingIndex
        self.rule = rule
    }

    static func new(for field: FilterField) -> FilterCriterionDraft {
        let rule: FilterRule
        switch field {
        case .tags:
            rule = FilterRule(field: .tags, op: .inList, value: .stringList([]))
        case .assigned:
            rule = FilterRule(field: .assigned, op: .inList, value: .stringList([]))
        case .type:
            rule = FilterRule(field: .type, op: .inList, value: .stringList([]))
        case .status:
            rule = FilterRule(field: .status, op: .inList, value: .stringList(["open"]))
        case .path:
            rule = FilterRule(field: .path, op: .startsWith, value: .string(""))
        case .text:
            rule = FilterRule(field: .text, op: .contains, value: .string(""))
        case .due:
            rule = FilterRule(field: .due, op: .equals, value: .date(.preset(.next7Days)))
        case .createdAt:
            rule = FilterRule(field: .createdAt, op: .equals, value: .date(.preset(.past7Days)))
        case .updatedAt:
            rule = FilterRule(field: .updatedAt, op: .equals, value: .date(.preset(.past7Days)))
        case .date:
            rule = FilterRule(field: .date, op: .equals, value: .date(.preset(.today)))
        case .dateRange:
            rule = FilterRule(field: .dateRange, op: .equals, value: .date(.preset(.next7Days)))
        case .property(let key):
            rule = FilterRule(field: .property(key), op: .equals, value: .string(""))
        }
        return FilterCriterionDraft(existingIndex: nil, rule: rule)
    }
}

/// Live WYSIWYG filter bar: `[+]` add-filter menu + editable natural-language pills + inline `and`/`or` connector.
struct ActiveFilterPillsBar: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var filter: FilterGroup
    let onAddCriterion: (FilterField) -> Void
    let onEditRule: (Int, FilterRule) -> Void

    private var topLevelRules: [(index: Int, rule: FilterRule)] {
        filter.children.enumerated().compactMap { idx, node in
            if case .rule(let r) = node { return (idx, r) }
            return nil
        }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    Button {
                        onAddCriterion(.tags)
                    } label: {
                        Label("Tags", systemImage: "number")
                    }
                    Button {
                        onAddCriterion(.assigned)
                    } label: {
                        Label("Assigned to", systemImage: "person")
                    }
                    Button {
                        onAddCriterion(.status)
                    } label: {
                        Label("Todo status", systemImage: "checkmark.circle")
                    }
                    Button {
                        onAddCriterion(.type)
                    } label: {
                        Label("Type", systemImage: "doc.on.doc")
                    }
                    Button {
                        onAddCriterion(.path)
                    } label: {
                        Label("Folder / Path", systemImage: "folder")
                    }
                    Divider()
                    Button {
                        onAddCriterion(.due)
                    } label: {
                        Label("Due date", systemImage: "calendar.badge.clock")
                    }
                    Button {
                        onAddCriterion(.createdAt)
                    } label: {
                        Label("Created date", systemImage: "clock")
                    }
                    Button {
                        onAddCriterion(.updatedAt)
                    } label: {
                        Label("Updated date", systemImage: "clock.arrow.circlepath")
                    }
                    Divider()
                    Button {
                        onAddCriterion(.text)
                    } label: {
                        Label("Contains text", systemImage: "text.magnifyingglass")
                    }
                } label: {
                    Label("Filter", systemImage: "plus")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                        .foregroundStyle(.primary)
                }
                .accessibilityLabel("Add filter")
                .accessibilityIdentifier("add-filter-menu-button")

                ForEach(Array(topLevelRules.enumerated()), id: \.element.rule.id) { position, entry in
                    if position > 0 {
                        Button {
                            filter.match = (filter.match == .all) ? .any : .all
                        } label: {
                            Text(filter.match == .all ? "and" : "or")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.spitiAccent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 4)
                                .background(Color.spitiAccent.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Switch filter connector, currently \(filter.match == .all ? "and" : "or")")
                        .accessibilityIdentifier("filter-connector-\(position)")
                    }

                    FilterCriterionPill(
                        phrase: SavedViewRuleFormatter.englishPhrase(for: entry.rule, roster: store.roster),
                        isNegated: entry.rule.op == .notEquals || entry.rule.op == .notInList,
                        onTap: {
                            onEditRule(entry.index, entry.rule)
                        },
                        onRemove: {
                            if entry.index < filter.children.count {
                                filter.children.remove(at: entry.index)
                            }
                        }
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
    }
}

private struct FilterCriterionPill: View {
    let phrase: String
    let isNegated: Bool
    let onTap: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onTap) {
                Text(phrase)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(isNegated ? Color.red : Color.spitiAccent)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle((isNegated ? Color.red : Color.spitiAccent).opacity(0.75))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(phrase)")
        }
        .padding(.leading, 11)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .background(
            (isNegated ? Color.red : Color.spitiAccent).opacity(0.13),
            in: Capsule()
        )
        .accessibilityElement(children: .contain)
    }
}

/// Compact toolbar Sort (field menu + single up/down direction toggle) and View Display menu.
struct ViewDisplayToolbarControls: View {
    @Binding var sort: SavedViewSort
    @Binding var viewAs: SavedViewPresentation
    @Binding var notesLayout: NotesViewLayout
    @Binding var todoLayout: TodoViewLayout
    @Binding var calendarLayout: CalendarViewLayout
    var showSidebarToggles: Bool = false
    @Binding var showMatchingCount: Bool
    @Binding var showUnreadIndicator: Bool

    init(
        sort: Binding<SavedViewSort>,
        viewAs: Binding<SavedViewPresentation>,
        notesLayout: Binding<NotesViewLayout>,
        todoLayout: Binding<TodoViewLayout>,
        calendarLayout: Binding<CalendarViewLayout>,
        showSidebarToggles: Bool = false,
        showMatchingCount: Binding<Bool> = .constant(true),
        showUnreadIndicator: Binding<Bool> = .constant(false)
    ) {
        self._sort = sort
        self._viewAs = viewAs
        self._notesLayout = notesLayout
        self._todoLayout = todoLayout
        self._calendarLayout = calendarLayout
        self.showSidebarToggles = showSidebarToggles
        self._showMatchingCount = showMatchingCount
        self._showUnreadIndicator = showUnreadIndicator
    }

    var body: some View {
        // Simple sort direction toggle button (arrow up / arrow down)
        Button {
            sort.direction = (sort.direction == .descending) ? .ascending : .descending
        } label: {
            Label(
                sort.direction == .descending ? "Sort Descending" : "Sort Ascending",
                systemImage: sort.direction == .descending ? "arrow.down" : "arrow.up"
            )
        }
        .accessibilityLabel(sort.direction == .descending ? "Sort descending, tap for ascending" : "Sort ascending, tap for descending")
        .accessibilityIdentifier("view-sort-direction-button")

        // View options menu: Sort field, View As, Layout, and optional sidebar indicators
        Menu {
            Menu("Sort by: \(sort.field.label)") {
                ForEach(SavedViewSortField.allCases) { field in
                    Button {
                        sort.field = field
                    } label: {
                        if sort.field == field {
                            Label(field.label, systemImage: "checkmark")
                        } else {
                            Text(field.label)
                        }
                    }
                }
            }

            Menu("View as: \(viewAs.label)") {
                ForEach(SavedViewPresentation.allCases) { mode in
                    Button {
                        viewAs = mode
                    } label: {
                        if viewAs == mode {
                            Label(mode.label, systemImage: "checkmark")
                        } else {
                            Label(mode.label, systemImage: mode.defaultIcon)
                        }
                    }
                }
            }

            switch viewAs {
            case .notes:
                Menu("Layout: \(notesLayout.label)") {
                    ForEach(NotesViewLayout.allCases) { layout in
                        Button {
                            notesLayout = layout
                        } label: {
                            if notesLayout == layout {
                                Label(layout.label, systemImage: "checkmark")
                            } else {
                                Label(layout.label, systemImage: layout.systemImage)
                            }
                        }
                    }
                }
            case .todos:
                Menu("Layout: \(todoLayout.label)") {
                    ForEach(TodoViewLayout.allCases) { layout in
                        Button {
                            todoLayout = layout
                        } label: {
                            if todoLayout == layout {
                                Label(layout.label, systemImage: "checkmark")
                            } else {
                                Label(layout.label, systemImage: layout.systemImage)
                            }
                        }
                    }
                }
            case .calendar:
                Menu("Layout: \(calendarLayout.label)") {
                    ForEach(CalendarViewLayout.allCases) { layout in
                        Button {
                            calendarLayout = layout
                        } label: {
                            if calendarLayout == layout {
                                Label(layout.label, systemImage: "checkmark")
                            } else {
                                Text(layout.label)
                            }
                        }
                    }
                }
            case .contacts:
                EmptyView()
            }

            if showSidebarToggles {
                Divider()
                Toggle("Show item count in sidebar", isOn: $showMatchingCount)
                Toggle("Show unread dot in sidebar", isOn: $showUnreadIndicator)
            }
        } label: {
            Label("View Options", systemImage: viewOptionsIcon)
        }
        .accessibilityIdentifier("view-options-menu-button")
    }

    private var viewOptionsIcon: String {
        switch viewAs {
        case .notes:
            return notesLayout == .cards ? "square.grid.2x2" : "list.bullet"
        case .todos:
            return todoLayout.systemImage
        case .calendar:
            return "calendar"
        case .contacts:
            return "person.crop.circle"
        }
    }
}

/// Focused single-criterion picker sheet with checkboxes, fuzzy search (for tags/paths),
/// deterministic tag coloring, negative ("Not") toggle, and live English preview.
struct FilterCriterionPickerSheet: View {
    @ObservedObject var store: WorkspaceStore
    let draft: FilterCriterionDraft
    let onCommit: (FilterRule) -> Void
    let onRemove: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var rule: FilterRule
    @State private var isNegated: Bool
    @State private var searchText = ""
    @State private var selectedValues: Set<String>
    @State private var singleText: String
    @State private var selectedDatePreset: DateFilterPreset?
    @State private var useRelativeDays: Bool
    @State private var relativeDays: Int
    @State private var dateComparisonOp: FilterOperator

    init(
        store: WorkspaceStore,
        draft: FilterCriterionDraft,
        onCommit: @escaping (FilterRule) -> Void,
        onRemove: (() -> Void)? = nil
    ) {
        self.store = store
        self.draft = draft
        self.onCommit = onCommit
        self.onRemove = onRemove

        let r = draft.rule
        _rule = State(initialValue: r)
        _isNegated = State(initialValue: r.op == .notEquals || r.op == .notInList)
        _selectedValues = State(initialValue: Set(r.value.listValue))
        _singleText = State(initialValue: r.value.stringValue)

        if case .date(let d) = r.value {
            switch d {
            case .preset(let preset):
                _selectedDatePreset = State(initialValue: preset)
                _useRelativeDays = State(initialValue: false)
                _relativeDays = State(initialValue: 0)
                _dateComparisonOp = State(initialValue: .lessThanOrEqual)
            case .relativeDays(let days):
                _selectedDatePreset = State(initialValue: nil)
                _useRelativeDays = State(initialValue: true)
                _relativeDays = State(initialValue: days)
                _dateComparisonOp = State(initialValue: r.op.requiresValue ? r.op : .lessThanOrEqual)
            case .absolute:
                _selectedDatePreset = State(initialValue: .today)
                _useRelativeDays = State(initialValue: false)
                _relativeDays = State(initialValue: 0)
                _dateComparisonOp = State(initialValue: .lessThanOrEqual)
            }
        } else {
            _selectedDatePreset = State(initialValue: .past7Days)
            _useRelativeDays = State(initialValue: false)
            _relativeDays = State(initialValue: -7)
            _dateComparisonOp = State(initialValue: .lessThanOrEqual)
        }
    }

    private var builtRule: FilterRule {
        var next = rule
        switch rule.field {
        case .tags, .assigned, .type, .status:
            next.op = isNegated ? .notInList : .inList
            next.value = .stringList(selectedValues.sorted())
        case .path:
            next.op = isNegated ? .notEquals : .startsWith
            next.value = .string(singleText.trimmingCharacters(in: .whitespacesAndNewlines))
        case .text:
            next.op = isNegated ? .notEquals : .contains
            next.value = .string(singleText.trimmingCharacters(in: .whitespacesAndNewlines))
        case .due, .date, .dateRange, .createdAt, .updatedAt:
            if useRelativeDays {
                next.op = dateComparisonOp
                next.value = .date(.relativeDays(relativeDays))
            } else if let preset = selectedDatePreset {
                next.op = isNegated ? .notEquals : .equals
                next.value = .date(.preset(preset))
            }
        case .property:
            next.op = isNegated ? .notEquals : .equals
            next.value = .string(singleText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return next
    }

    private var canCommit: Bool {
        switch rule.field {
        case .tags, .assigned, .type, .status:
            return !selectedValues.isEmpty
        case .path, .text, .property:
            return !singleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .due, .date, .dateRange, .createdAt, .updatedAt:
            return useRelativeDays || selectedDatePreset != nil
        }
    }

    private var englishPreview: String {
        SavedViewRuleFormatter.englishPhrase(for: builtRule, roster: store.roster)
    }

    var body: some View {
        NavigationStack {
            List {
                // Live English preview + negative toggle
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: isNegated ? "minus.circle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(isNegated ? Color.red : Color.spitiAccent)
                            .accessibilityHidden(true)
                        Text(englishPreview)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(canCommit ? .primary : .secondary)
                    }
                    .accessibilityIdentifier("criterion-english-preview")

                    if !useRelativeDays {
                        Toggle(negationToggleLabel, isOn: $isNegated)
                            .tint(.red)
                            .accessibilityIdentifier("criterion-negate-toggle")
                    }
                }

                criterionBody

                if let onRemove {
                    Section {
                        Button("Remove Filter", role: .destructive) {
                            onRemove()
                            dismiss()
                        }
                        .accessibilityIdentifier("criterion-remove-button")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(rule.field.label)
            .navigationBarTitleDisplayMode(.inline)
            .modifier(OptionalCriterionSearchModifier(
                showsSearch: rule.field == .tags || rule.field == .path || rule.field == .assigned,
                query: $searchText,
                prompt: searchPrompt
            ))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(draft.existingIndex == nil ? "Add" : "Apply") {
                        onCommit(builtRule)
                        dismiss()
                    }
                    .disabled(!canCommit)
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("criterion-apply-button")
                }
            }
        }
    }

    private var negationToggleLabel: String {
        switch rule.field {
        case .tags: return "Not tagged (exclude)"
        case .assigned: return "Not assigned to (exclude)"
        case .path: return "Not in path (exclude)"
        case .text: return "Does not contain (exclude)"
        default: return "Negate (NOT)"
        }
    }

    private var searchPrompt: String {
        switch rule.field {
        case .tags: return "Search tags"
        case .path: return "Search paths"
        case .assigned: return "Search people"
        default: return "Search"
        }
    }

    @ViewBuilder
    private var criterionBody: some View {
        switch rule.field {
        case .tags:
            tagsPickerSection
        case .assigned:
            assignedPickerSection
        case .type:
            typePickerSection
        case .status:
            statusPickerSection
        case .path:
            pathPickerSection
        case .text:
            textPickerSection
        case .due, .date, .dateRange, .createdAt, .updatedAt:
            datePickerSection
        case .property:
            textPickerSection
        }
    }

    // MARK: - Tags (deterministic coloring + fuzzy search + checkboxes)

    private var filteredTags: [WorkspaceTagSummary] {
        let all = store.index.allTags
        let trimmed = searchText.trimmingCharacters(in: CharacterSet(charactersIn: "# \t\n")).lowercased()
        guard !trimmed.isEmpty else { return all }
        let typo = TypoQuery(trimmed)
        return all.filter { summary in
            summary.tag.localizedCaseInsensitiveContains(trimmed)
                || (typo?.matches(summary.tag) ?? false)
        }
    }

    private var tagsPickerSection: some View {
        Section {
            if filteredTags.isEmpty {
                let typed = searchText.trimmingCharacters(in: CharacterSet(charactersIn: "# \t\n")).lowercased()
                if !typed.isEmpty {
                    Button {
                        toggleValue(typed)
                    } label: {
                        HStack(spacing: 12) {
                            checkboxIcon(selectedValues.contains(typed))
                            Text("#\(typed)")
                                .font(.body)
                                .foregroundStyle(HashtagColor.color(for: typed))
                            Spacer()
                            Text("Custom")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("No tags found in this household yet.")
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(filteredTags) { summary in
                    TagCheckboxRow(
                        tagSummary: summary,
                        isSelected: selectedValues.contains(summary.tag),
                        accessibilityID: "criterion-tag-\(summary.tag)"
                    ) {
                        toggleValue(summary.tag)
                    }
                }
            }
        }
    }

    // MARK: - Assigned to (checkboxes + avatars)

    private var assignedPickerSection: some View {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let members = (store.roster?.members ?? []).filter { member in
            trimmed.isEmpty || member.name.lowercased().contains(trimmed)
        }
        return Section {
            if trimmed.isEmpty || "me".contains(trimmed) {
                checkboxRow(
                    title: "Me (dynamic)",
                    token: SavedViewAssigneeToken.currentUser,
                    leadingIcon: "person.fill"
                )
            }
            if trimmed.isEmpty || "unassigned".contains(trimmed) {
                checkboxRow(
                    title: "Unassigned",
                    token: SavedViewAssigneeToken.unassigned,
                    leadingIcon: "person.slash"
                )
            }
            ForEach(members) { member in
                Button {
                    toggleValue(member.id.uuidString)
                } label: {
                    HStack(spacing: 12) {
                        checkboxIcon(selectedValues.contains(member.id.uuidString))
                        ContactAvatarBadge(name: member.name, size: 26)
                        Text(member.name)
                            .foregroundStyle(.primary)
                        Spacer()
                    }
                    .frame(minHeight: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("criterion-member-\(member.name)")
            }
        }
    }

    // MARK: - Type (checkboxes)

    private var typePickerSection: some View {
        Section {
            checkboxRow(title: "Notes", token: "note", leadingIcon: "doc.text")
            checkboxRow(title: "Todos", token: "todo", leadingIcon: "checklist")
            checkboxRow(title: "Calendar", token: "calendar", leadingIcon: "calendar")
            checkboxRow(title: "Contacts", token: "contact", leadingIcon: "person.crop.circle")
        }
    }

    // MARK: - Todo Status (checkboxes)

    private var statusPickerSection: some View {
        Section {
            checkboxRow(title: "Open", token: "open", leadingIcon: "circle")
            checkboxRow(title: "Done", token: "done", leadingIcon: "checkmark.circle.fill")
        }
    }

    // MARK: - Path prefix

    private var availablePaths: [String] {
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
        let sorted = prefixes.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return sorted }
        return sorted.filter { $0.localizedCaseInsensitiveContains(trimmed) }
    }

    private var pathPickerSection: some View {
        Group {
            Section("Path Prefix") {
                TextField("/projects/move-to-platy-gialos", text: $singleText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("criterion-path-textfield")
            }
            if !availablePaths.isEmpty {
                Section("Folders & Notes") {
                    ForEach(availablePaths, id: \.self) { path in
                        Button {
                            singleText = path
                        } label: {
                            HStack {
                                Image(systemName: "folder")
                                    .foregroundStyle(.secondary)
                                Text(path)
                                    .foregroundStyle(.primary)
                                Spacer()
                                if singleText.caseInsensitiveCompare(path) == .orderedSame {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.spitiAccent)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Contains text

    private var textPickerSection: some View {
        Section("Match Text") {
            TextField("Type words to match…", text: $singleText)
                .autocorrectionDisabled()
                .accessibilityIdentifier("criterion-text-textfield")
        }
    }

    // MARK: - Dates

    private var datePickerSection: some View {
        Group {
            Section("Quick Presets") {
                ForEach(DateFilterPreset.allCases) { preset in
                    Button {
                        useRelativeDays = false
                        selectedDatePreset = preset
                    } label: {
                        HStack {
                            Text(preset.label)
                                .foregroundStyle(.primary)
                            Spacer()
                            if !useRelativeDays && selectedDatePreset == preset {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(Color.spitiAccent)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            Section("Custom Relative Date") {
                Toggle("Use relative days from today", isOn: $useRelativeDays)
                if useRelativeDays {
                    Picker("Comparison", selection: $dateComparisonOp) {
                        Text("On or before").tag(FilterOperator.lessThanOrEqual)
                        Text("Before").tag(FilterOperator.lessThan)
                        Text("On or after").tag(FilterOperator.greaterThanOrEqual)
                        Text("After").tag(FilterOperator.greaterThan)
                        Text("On").tag(FilterOperator.equals)
                    }
                    Stepper(value: $relativeDays, in: -365...365) {
                        Text(FilterDateValue.relativeDays(relativeDays).displayLabel)
                            .monospacedDigit()
                    }
                }
            }
        }
    }

    private func toggleValue(_ token: String) {
        if selectedValues.contains(token) {
            selectedValues.remove(token)
        } else {
            selectedValues.insert(token)
        }
    }

    private func checkboxRow(title: String, token: String, leadingIcon: String) -> some View {
        Button {
            toggleValue(token)
        } label: {
            HStack(spacing: 12) {
                checkboxIcon(selectedValues.contains(token))
                Image(systemName: leadingIcon)
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                Text(title)
                    .foregroundStyle(.primary)
                Spacer()
            }
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("criterion-option-\(token)")
    }

    private func checkboxIcon(_ checked: Bool) -> some View {
        Image(systemName: checked ? "checkmark.square.fill" : "square")
            .font(.title3)
            .foregroundStyle(checked ? Color.spitiAccent : Color(.tertiaryLabel))
    }
}

private struct OptionalCriterionSearchModifier: ViewModifier {
    let showsSearch: Bool
    @Binding var query: String
    let prompt: String

    func body(content: Content) -> some View {
        if showsSearch {
            content.searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: prompt)
        } else {
            content
        }
    }
}

/// Minimal save sheet used ONLY when saving a brand-new search as a pinned View.
struct SaveViewNameSheet: View {
    let initialTitle: String
    let englishSummary: String
    let onSave: (_ title: String, _ pinForEverybody: Bool, _ pinForMe: Bool, _ showCount: Bool, _ showUnread: Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var pinForEverybody = true
    @State private var pinForMe = false
    @State private var showMatchingCount = true
    @State private var showUnreadIndicator = false

    init(
        initialTitle: String = "",
        englishSummary: String = "",
        onSave: @escaping (_ title: String, _ pinForEverybody: Bool, _ pinForMe: Bool, _ showCount: Bool, _ showUnread: Bool) -> Void
    ) {
        self.initialTitle = initialTitle
        self.englishSummary = englishSummary
        self.onSave = onSave
        _title = State(initialValue: initialTitle)
    }

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (pinForEverybody || pinForMe)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("View Name") {
                    TextField("e.g. Move Tasks", text: $title)
                        .accessibilityIdentifier("save-view-title-field")
                    if !englishSummary.isEmpty {
                        Text(englishSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Pin To Sidebar") {
                    Toggle("Pin for everybody", isOn: $pinForEverybody)
                        .accessibilityIdentifier("save-view-pin-everybody")
                    Toggle("Pin for me", isOn: $pinForMe)
                        .accessibilityIdentifier("save-view-pin-me")
                }

                Section("Sidebar Indicators") {
                    Toggle("Show item count", isOn: $showMatchingCount)
                        .accessibilityIdentifier("save-view-show-count")
                    Toggle("Show unread dot", isOn: $showUnreadIndicator)
                        .accessibilityIdentifier("save-view-show-unread")
                }
            }
            .navigationTitle("Save View")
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
                            showUnreadIndicator
                        )
                        dismiss()
                    }
                    .disabled(!canSave)
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("save-view-confirm-button")
                }
            }
        }
    }
}
