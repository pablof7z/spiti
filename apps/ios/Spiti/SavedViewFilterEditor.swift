import SwiftUI

/// Identifies a single criterion being added or edited.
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
            rule = FilterRule(field: .status, op: .inList, value: .stringList([]))
        case .path:
            rule = FilterRule(field: .path, op: .inList, value: .stringList([]))
        case .text:
            rule = FilterRule(field: .text, op: .contains, value: .string(""))
        case .due:
            rule = FilterRule(field: .due, op: .equals, value: .none)
        case .createdAt:
            rule = FilterRule(field: .createdAt, op: .equals, value: .none)
        case .updatedAt:
            rule = FilterRule(field: .updatedAt, op: .equals, value: .none)
        case .date:
            rule = FilterRule(field: .date, op: .equals, value: .none)
        case .dateRange:
            rule = FilterRule(field: .dateRange, op: .equals, value: .none)
        case .property(let key):
            rule = FilterRule(field: .property(key), op: .equals, value: .string(""))
        }
        return FilterCriterionDraft(existingIndex: nil, rule: rule)
    }
}

/// Filterable fields surfaced in the unified filter builder.
enum FilterBuilderCategory: String, CaseIterable, Identifiable {
    case tags
    case assigned
    case status
    case type
    case path
    case due
    case createdAt
    case updatedAt
    case text

    var id: String { rawValue }

    var field: FilterField {
        switch self {
        case .tags: return .tags
        case .assigned: return .assigned
        case .status: return .status
        case .type: return .type
        case .path: return .path
        case .due: return .due
        case .createdAt: return .createdAt
        case .updatedAt: return .updatedAt
        case .text: return .text
        }
    }

    var title: String {
        switch self {
        case .tags: return "Tags"
        case .assigned: return "Assigned to"
        case .status: return "Todo status"
        case .type: return "Type"
        case .path: return "Folder / Path"
        case .due: return "Due date"
        case .createdAt: return "Created date"
        case .updatedAt: return "Updated date"
        case .text: return "Contains text"
        }
    }

    var systemImage: String {
        switch self {
        case .tags: return "number"
        case .assigned: return "person"
        case .status: return "checkmark.circle"
        case .type: return "doc.on.doc"
        case .path: return "folder"
        case .due: return "calendar.badge.clock"
        case .createdAt: return "clock"
        case .updatedAt: return "clock.arrow.circlepath"
        case .text: return "text.magnifyingglass"
        }
    }
}

/// Neutral, scrolling natural-language filter pills rendered inline (never in a sticky chrome box).
/// Tapping any pill opens a live-updating popover anchored directly to that pill (or medium sheet on iPhone).
struct ActiveFilterPillsBar: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var filter: FilterGroup
    let openCompactCriterion: (FilterRule) -> Void
    var onFilterChanged: (() -> Void)? = nil

    private var topLevelRules: [(index: Int, rule: FilterRule)] {
        filter.children.enumerated().compactMap { idx, node in
            if case .rule(let r) = node { return (idx, r) }
            return nil
        }
    }

    var body: some View {
        if !topLevelRules.isEmpty {
            TagFlowLayout(spacing: 6) {
                ForEach(Array(topLevelRules.enumerated()), id: \.element.rule.id) { position, entry in
                    if position > 0 {
                        Button {
                            filter.match = (filter.match == .all) ? .any : .all
                            onFilterChanged?()
                        } label: {
                            Text(filter.match == .all ? "and" : "or")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Switch filter connector, currently \(filter.match == .all ? "and" : "or")")
                        .accessibilityIdentifier("filter-connector-\(position)")
                    }

                    FilterCriterionPill(
                        store: store,
                        filter: $filter,
                        rule: entry.rule,
                        openCompactCriterion: openCompactCriterion,
                        onFilterChanged: onFilterChanged
                    )
                }
            }
        }
    }
}

private struct FilterCriterionPill: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var filter: FilterGroup
    let rule: FilterRule
    let openCompactCriterion: (FilterRule) -> Void
    var onFilterChanged: (() -> Void)? = nil

    @State private var isEditingPopover = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var phrase: String {
        SavedViewRuleFormatter.englishPhrase(for: rule, roster: store.roster)
    }

    private var isNegated: Bool {
        rule.op == .notEquals || rule.op == .notInList
    }

    var body: some View {
        HStack(spacing: 4) {
            Button {
                if horizontalSizeClass == .compact {
                    openCompactCriterion(rule)
                } else {
                    isEditingPopover = true
                }
            } label: {
                Text(phrase)
                    .font(.subheadline)
                    .foregroundStyle(isNegated ? Color.red : Color.primary)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)

            Button {
                removeRule()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(phrase)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 7)
        .padding(.vertical, 5)
        .background(
            isNegated ? Color.red.opacity(0.10) : Color(.secondarySystemFill),
            in: Capsule()
        )
        .accessibilityElement(children: .contain)
        .popover(isPresented: $isEditingPopover) {
            StandaloneFilterCriterionEditor(
                store: store,
                filter: $filter,
                rule: rule,
                onFilterChanged: onFilterChanged
            )
        }
    }

    private func removeRule() {
        filter.children.removeAll { node in
            if case .rule(let r) = node { return r.id == rule.id }
            return false
        }
        onFilterChanged?()
    }
}

/// Single clean native toolbar menu consolidating Sort (with direction flip), View As, Layout, and Sidebar options.
struct ViewDisplayToolbarControls: View {
    @Binding var sort: SavedViewSort
    @Binding var viewAs: SavedViewPresentation
    @Binding var notesLayout: NotesViewLayout
    @Binding var todoLayout: TodoViewLayout
    @Binding var calendarLayout: CalendarViewLayout
    var showSidebarToggles: Bool = false
    @Binding var showMatchingCount: Bool
    @Binding var showUnreadIndicator: Bool
    var showFilterPillsToggle: Bool = false
    @Binding var isShowingFilterPills: Bool
    var onRenameCalendar: (() -> Void)?
    var onEditCalendarIcon: (() -> Void)?
    var isAppleCalendarMirrored: Bool = false
    var appleCalendarStatus: String? = nil
    var onToggleAppleCalendarMirror: (() -> Void)? = nil
    var icsExportItem: ICalendarExportItem? = nil

    init(
        sort: Binding<SavedViewSort>,
        viewAs: Binding<SavedViewPresentation>,
        notesLayout: Binding<NotesViewLayout>,
        todoLayout: Binding<TodoViewLayout>,
        calendarLayout: Binding<CalendarViewLayout>,
        showSidebarToggles: Bool = false,
        showMatchingCount: Binding<Bool> = .constant(true),
        showUnreadIndicator: Binding<Bool> = .constant(false),
        showFilterPillsToggle: Bool = false,
        isShowingFilterPills: Binding<Bool> = .constant(false),
        onRenameCalendar: (() -> Void)? = nil,
        onEditCalendarIcon: (() -> Void)? = nil,
        isAppleCalendarMirrored: Bool = false,
        appleCalendarStatus: String? = nil,
        onToggleAppleCalendarMirror: (() -> Void)? = nil,
        icsExportItem: ICalendarExportItem? = nil
    ) {
        self._sort = sort
        self._viewAs = viewAs
        self._notesLayout = notesLayout
        self._todoLayout = todoLayout
        self._calendarLayout = calendarLayout
        self.showSidebarToggles = showSidebarToggles
        self._showMatchingCount = showMatchingCount
        self._showUnreadIndicator = showUnreadIndicator
        self.showFilterPillsToggle = showFilterPillsToggle
        self._isShowingFilterPills = isShowingFilterPills
        self.onRenameCalendar = onRenameCalendar
        self.onEditCalendarIcon = onEditCalendarIcon
        self.isAppleCalendarMirrored = isAppleCalendarMirrored
        self.appleCalendarStatus = appleCalendarStatus
        self.onToggleAppleCalendarMirror = onToggleAppleCalendarMirror
        self.icsExportItem = icsExportItem
    }

    var body: some View {
        Menu {
            if showFilterPillsToggle {
                Toggle(isOn: $isShowingFilterPills) {
                    Label("Show Filter Bar", systemImage: "slider.horizontal.3")
                }
                Divider()
            }

            Menu {
                ForEach(SavedViewSortField.allCases) { field in
                    Button {
                        if sort.field == field {
                            sort.direction = (sort.direction == .descending) ? .ascending : .descending
                        } else {
                            sort.field = field
                        }
                    } label: {
                        if sort.field == field {
                            Label(
                                field.label,
                                systemImage: sort.direction == .descending ? "arrow.down" : "arrow.up"
                            )
                        } else {
                            Text(field.label)
                        }
                    }
                }
            } label: {
                Label(
                    "Sort: \(sort.field.label)",
                    systemImage: sort.direction == .descending ? "arrow.down" : "arrow.up"
                )
            }

            Menu {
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
            } label: {
                Label("View as: \(viewAs.label)", systemImage: viewAs.defaultIcon)
            }

            switch viewAs {
            case .notes:
                Menu {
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
                } label: {
                    Label("Layout: \(notesLayout.label)", systemImage: notesLayout.systemImage)
                }
            case .todos:
                Menu {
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
                } label: {
                    Label("Layout: \(todoLayout.label)", systemImage: todoLayout.systemImage)
                }
            case .calendar:
                Menu {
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
                } label: {
                    Label("Layout: \(calendarLayout.label)", systemImage: "calendar")
                }

                if let onRenameCalendar {
                    Button(action: onRenameCalendar) {
                        Label("Rename View", systemImage: "pencil")
                    }
                }
                if let onEditCalendarIcon {
                    Button(action: onEditCalendarIcon) {
                        Label("Change View Icon", systemImage: "face.smiling")
                    }
                }
                if onToggleAppleCalendarMirror != nil || icsExportItem != nil {
                    Divider()
                }
                if let onToggleAppleCalendarMirror {
                    Button(action: onToggleAppleCalendarMirror) {
                        Label(
                            isAppleCalendarMirrored ? "Shown in Apple Calendar" : "Show in Apple Calendar",
                            systemImage: isAppleCalendarMirrored ? "checkmark.circle.fill" : "calendar.badge.plus"
                        )
                    }
                    .accessibilityIdentifier("apple-calendar-mirror-toggle")
                    if let appleCalendarStatus, !appleCalendarStatus.isEmpty {
                        Text(appleCalendarStatus)
                    }
                }
                if let icsExportItem {
                    ShareLink(
                        item: icsExportItem,
                        preview: SharePreview(icsExportItem.filename, image: Image(systemName: "calendar"))
                    ) {
                        Label("Export .ics…", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("apple-calendar-export-ics")
                }
            case .contacts:
                EmptyView()
            }

            if showSidebarToggles {
                Divider()
                Toggle("Show Count", isOn: $showMatchingCount)
                Toggle("Unread Dot", isOn: $showUnreadIndicator)
            }
        } label: {
            Label("View Options", systemImage: "ellipsis.circle")
        }
        .accessibilityIdentifier("view-options-menu-button")
    }
}

enum CompactFilterEditor: Identifiable {
    case builder
    case criterion(FilterRule)

    var id: String {
        switch self {
        case .builder: "builder"
        case .criterion(let rule): "criterion-\(rule.id)"
        }
    }
}

extension View {
    /// Keep the compact sheet attached to the screen while the toolbar and result rows update.
    func compactFilterSheet(
        item: Binding<CompactFilterEditor?>,
        store: WorkspaceStore,
        filter: Binding<FilterGroup>,
        onFilterChanged: (() -> Void)? = nil
    ) -> some View {
        sheet(item: item) { editor in
            switch editor {
            case .builder:
                FilterBuilderPopover(store: store, filter: filter, onFilterChanged: onFilterChanged)
            case .criterion(let rule):
                StandaloneFilterCriterionEditor(
                    store: store,
                    filter: filter,
                    rule: rule,
                    onFilterChanged: onFilterChanged
                )
            }
        }
    }
}

private struct StandaloneFilterCriterionEditor: View {
    let store: WorkspaceStore
    @Binding var filter: FilterGroup
    let rule: FilterRule
    var onFilterChanged: (() -> Void)? = nil

    var body: some View {
        NavigationStack {
            FilterCriterionEditorView(
                store: store,
                filter: $filter,
                existingRuleID: rule.id,
                field: rule.field,
                initialRule: rule,
                isStandalone: true,
                onFilterChanged: onFilterChanged
            )
        }
        .frame(minWidth: 320, idealWidth: 360, minHeight: 360, idealHeight: 460)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

/// Unified live-updating Filter popover (iPad / Mac) & medium-detent sheet (iPhone).
/// Lets users browse active filters, drill into any category, and toggle multiple criteria
/// in one continuous NavigationStack without stacking modal sheets.
struct FilterBuilderPopover: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var filter: FilterGroup
    var onFilterChanged: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss

    private enum Criterion: Hashable {
        case new(FilterField)
        case existing(FilterRule)
    }

    private var topLevelRules: [FilterRule] {
        filter.children.compactMap { node in
            if case .rule(let r) = node { return r }
            return nil
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if !topLevelRules.isEmpty {
                    Section("Active") {
                        ForEach(topLevelRules) { rule in
                            NavigationLink(value: Criterion.existing(rule)) {
                                let isNegated = (rule.op == .notEquals || rule.op == .notInList)
                                Text(SavedViewRuleFormatter.englishPhrase(for: rule, roster: store.roster))
                                    .foregroundStyle(isNegated ? Color.red : Color.primary)
                                    .lineLimit(2)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    removeRule(id: rule.id)
                                } label: {
                                    Label("Remove", systemImage: "trash")
                                }
                            }
                        }

                        if topLevelRules.count > 1 {
                            Toggle(
                                "Match any filter",
                                isOn: Binding(
                                    get: { filter.match == .any },
                                    set: { isAny in
                                        filter.match = isAny ? .any : .all
                                        onFilterChanged?()
                                    }
                                )
                            )
                            .toggleStyle(.switch)
                            .tint(Color.spitiAccent)
                            .accessibilityIdentifier("filter-match-any-toggle")
                        }
                    }
                }

                Section(topLevelRules.isEmpty ? "Filter By" : "Add Filter") {
                    ForEach(FilterBuilderCategory.allCases) { category in
                        NavigationLink(value: Criterion.new(category.field)) {
                            Label(category.title, systemImage: category.systemImage)
                                .foregroundStyle(.primary)
                        }
                        .accessibilityIdentifier("filter-category-\(category.rawValue)")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .accessibilityIdentifier("filter-builder-list")
            .navigationDestination(for: Criterion.self) { criterion in
                switch criterion {
                case .new(let field):
                    FilterCriterionEditorView(
                        store: store,
                        filter: $filter,
                        existingRuleID: nil,
                        field: field,
                        initialRule: nil,
                        onFilterChanged: onFilterChanged
                    )
                case .existing(let rule):
                    FilterCriterionEditorView(
                        store: store,
                        filter: $filter,
                        existingRuleID: rule.id,
                        field: rule.field,
                        initialRule: rule,
                        onFilterChanged: onFilterChanged
                    )
                }
            }
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !topLevelRules.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Clear") {
                            filter.children.removeAll()
                            onFilterChanged?()
                        }
                        .accessibilityIdentifier("filter-builder-clear")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                    .buttonStyle(.glassProminent)
                    .accessibilityIdentifier("filter-builder-done")
                }
            }
        }
        .frame(minWidth: 320, idealWidth: 360, minHeight: 380, idealHeight: 500)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func removeRule(id: String) {
        filter.children.removeAll { node in
            if case .rule(let r) = node { return r.id == id }
            return false
        }
        onFilterChanged?()
    }
}

/// Live-updating single-criterion editor used both inside `FilterBuilderPopover` drill-down
/// and directly inside a per-pill `.popover`. Uses a native `Exclude` switch across all filters
/// and reuses `WorkspaceSidebarOutlineView` (`.pathMultiPicker`) for multi-path tree selection.
struct FilterCriterionEditorView: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var filter: FilterGroup
    let field: FilterField
    let isStandalone: Bool
    var onFilterChanged: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var ruleID: String
    @State private var isNegated: Bool
    @State private var searchText = ""
    @State private var selectedValues: Set<String>
    @State private var singleText: String
    @State private var selectedDatePreset: DateFilterPreset?
    @State private var dateWindowDirection: RelativeDateWindow.Direction? = nil
    @State private var dateWindowDays = "1"
    @FocusState private var dateWindowDaysFocused: Bool
    @State private var useRelativeDays: Bool
    @State private var relativeDays: Int
    @State private var dateComparisonOp: FilterOperator
    @State private var expandedTreeNodeIDs: Set<String> = []
    @State private var dummySelection: WorkspaceSidebarSelection? = nil

    init(
        store: WorkspaceStore,
        filter: Binding<FilterGroup>,
        existingRuleID: String?,
        field: FilterField,
        initialRule: FilterRule?,
        isStandalone: Bool = false,
        onFilterChanged: (() -> Void)? = nil
    ) {
        self.store = store
        self._filter = filter
        self.field = field
        self.isStandalone = isStandalone
        self.onFilterChanged = onFilterChanged

        let resolvedRule = initialRule ?? FilterCriterionDraft.new(for: field).rule
        _ruleID = State(initialValue: existingRuleID ?? resolvedRule.id)
        _isNegated = State(initialValue: resolvedRule.op == .notEquals || resolvedRule.op == .notInList)
        _selectedValues = State(initialValue: Set(resolvedRule.value.listValue))
        _singleText = State(initialValue: resolvedRule.value.stringValue)

        if case .date(let d) = resolvedRule.value {
            switch d {
            case .preset(let preset):
                _selectedDatePreset = State(initialValue: preset.legacyWindow == nil ? preset : nil)
                if let window = preset.legacyWindow {
                    _dateWindowDirection = State(initialValue: window.direction)
                    _dateWindowDays = State(initialValue: window.days.formatted(.number.grouping(.never)))
                }
                _useRelativeDays = State(initialValue: false)
                _relativeDays = State(initialValue: 0)
                _dateComparisonOp = State(initialValue: .lessThanOrEqual)
            case .window(let window):
                _selectedDatePreset = State(initialValue: nil)
                _dateWindowDirection = State(initialValue: window.direction)
                _dateWindowDays = State(initialValue: window.days.formatted(.number.grouping(.never)))
                _useRelativeDays = State(initialValue: false)
                _relativeDays = State(initialValue: 0)
                _dateComparisonOp = State(initialValue: .lessThanOrEqual)
            case .relativeDays(let days):
                _selectedDatePreset = State(initialValue: nil)
                _useRelativeDays = State(initialValue: true)
                _relativeDays = State(initialValue: days)
                _dateComparisonOp = State(initialValue: resolvedRule.op.requiresValue ? resolvedRule.op : .lessThanOrEqual)
            case .absolute:
                _selectedDatePreset = State(initialValue: .today)
                _useRelativeDays = State(initialValue: false)
                _relativeDays = State(initialValue: 0)
                _dateComparisonOp = State(initialValue: .lessThanOrEqual)
            }
        } else {
            _selectedDatePreset = State(initialValue: nil)
            _useRelativeDays = State(initialValue: false)
            _relativeDays = State(initialValue: 0)
            _dateComparisonOp = State(initialValue: .lessThanOrEqual)
        }
    }

    private var dateWindowIsActive: Bool {
        dateWindowDirection != nil && !useRelativeDays
    }

    private var enteredWindowDays: Int? {
        let text = dateWindowDays.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.allSatisfy(\.isWholeNumber),
              let days = try? Int(text, format: .number.grouping(.never)),
              days > 0 else { return nil }
        return days
    }

    private var builtRule: FilterRule? {
        switch field {
        case .tags, .assigned, .type, .status, .path:
            guard !selectedValues.isEmpty else { return nil }
            return FilterRule(
                id: ruleID,
                field: field,
                op: isNegated ? .notInList : .inList,
                value: .stringList(selectedValues.sorted())
            )
        case .text:
            let trimmed = singleText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return FilterRule(
                id: ruleID,
                field: .text,
                op: isNegated ? .notEquals : .contains,
                value: .string(trimmed)
            )
        case .due, .date, .dateRange, .createdAt, .updatedAt:
            if useRelativeDays {
                return FilterRule(
                    id: ruleID,
                    field: field,
                    op: dateComparisonOp,
                    value: .date(.relativeDays(relativeDays))
                )
            } else if let direction = dateWindowDirection {
                guard let days = enteredWindowDays else { return nil }
                return FilterRule(
                    id: ruleID,
                    field: field,
                    op: isNegated ? .notEquals : .equals,
                    value: .date(.window(RelativeDateWindow(direction: direction, days: days)))
                )
            } else if let preset = selectedDatePreset {
                return FilterRule(
                    id: ruleID,
                    field: field,
                    op: isNegated ? .notEquals : .equals,
                    value: .date(.preset(preset))
                )
            }
            return nil
        case .property:
            let trimmed = singleText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return FilterRule(
                id: ruleID,
                field: field,
                op: isNegated ? .notEquals : .equals,
                value: .string(trimmed)
            )
        }
    }

    private var hasRuleInFilter: Bool {
        filter.children.contains { node in
            if case .rule(let r) = node { return r.id == ruleID }
            return false
        }
    }

    private var showsExcludeSwitch: Bool {
        if field.isDateField && useRelativeDays {
            return false
        }
        return true
    }

    private var englishPreview: String? {
        builtRule.map { SavedViewRuleFormatter.englishPhrase(for: $0, roster: store.roster) }
    }

    var body: some View {
        Group {
            if field == .path {
                pathTreePickerBody
            } else {
                standardListBody
            }
        }
        .navigationTitle(field == .path ? "Folder / Path" : field.label)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isStandalone {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .buttonStyle(.glassProminent)
                        .accessibilityIdentifier("criterion-done-button")
                }
            }
            if dateWindowDaysFocused {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { dateWindowDaysFocused = false }
                        .accessibilityIdentifier("criterion-date-window-keyboard-done")
                }
            }
        }
        .onChange(of: isNegated) { _, _ in syncToFilter() }
        .onChange(of: selectedValues) { _, _ in syncToFilter() }
        .onChange(of: singleText) { _, _ in syncToFilter() }
        .onChange(of: selectedDatePreset) { _, _ in syncToFilter() }
        .onChange(of: dateWindowDirection) { _, _ in syncToFilter() }
        .onChange(of: dateWindowDays) { _, _ in
            if dateWindowIsActive { syncToFilter() }
        }
        .onChange(of: useRelativeDays) { _, _ in syncToFilter() }
        .onChange(of: relativeDays) { _, _ in syncToFilter() }
        .onChange(of: dateComparisonOp) { _, _ in syncToFilter() }
    }

    private func syncToFilter() {
        if dateWindowIsActive, enteredWindowDays == nil { return }
        if let updated = builtRule {
            if let idx = filter.children.firstIndex(where: {
                if case .rule(let r) = $0 { return r.id == ruleID }
                return false
            }) {
                filter.children[idx] = .rule(updated)
            } else {
                filter.children.append(.rule(updated))
            }
        } else {
            filter.children.removeAll { node in
                if case .rule(let r) = node { return r.id == ruleID }
                return false
            }
        }
        onFilterChanged?()
    }

    private func removeThisRule() {
        filter.children.removeAll { node in
            if case .rule(let r) = node { return r.id == ruleID }
            return false
        }
        onFilterChanged?()
        if isStandalone {
            dismiss()
        }
    }

    // MARK: - Folder / Path Tree Multi-Select (reusing WorkspaceSidebarOutlineView)

    private var pathTreePickerBody: some View {
        let filtered = WorkspaceSidebarTree.filtered(store.sidebarTree, matching: searchText)
        let effectiveExpanded = searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? expandedTreeNodeIDs
            : expandedTreeNodeIDs.union(filtered.expandedIDs)

        return VStack(spacing: 0) {
            VStack(spacing: 8) {
                inlineSearchBar(prompt: "Search folders & notes")

                Toggle("Exclude", isOn: $isNegated)
                    .toggleStyle(.switch)
                    .tint(Color.spitiAccent)
                    .accessibilityIdentifier("criterion-negate-toggle")

                if let preview = englishPreview {
                    HStack(spacing: 8) {
                        Text(preview)
                            .font(.footnote)
                            .foregroundStyle(isNegated ? Color.red : Color.secondary)
                            .lineLimit(2)
                            .accessibilityIdentifier("criterion-english-preview")
                        Spacer(minLength: 4)
                        Button("Clear") {
                            selectedValues.removeAll()
                        }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Color.spitiAccent)
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("criterion-path-clear")
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if filtered.nodes.isEmpty {
                ContentUnavailableView(
                    "No Matching Folders",
                    systemImage: "folder",
                    description: Text("Try a different search term.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                WorkspaceSidebarOutlineView(
                    mode: .pathMultiPicker,
                    tree: filtered.nodes,
                    savedViews: [],
                    pinnedItems: [],
                    rootIcon: nil,
                    assetRevisionTick: store.assetRevisionTick,
                    unseenPaths: [],
                    hasUnseenContacts: false,
                    folderIconImage: { store.folderIconImage(forDirectory: $0) },
                    noteIconImage: { store.noteIconImage(forPath: $0, frontmatterIcon: $1) },
                    selection: $dummySelection,
                    expandedNodeIDs: Binding(
                        get: { effectiveExpanded },
                        set: { expandedTreeNodeIDs = $0 }
                    ),
                    selectedFilterPaths: selectedValues,
                    onToggleFilterPath: { canonicalPath in
                        togglePathSelection(canonicalPath)
                    },
                    onSelect: { _ in },
                    onOpenPinned: { _ in },
                    onSetPinned: { _, _ in },
                    onCreateNote: { _ in },
                    onDeleteNotes: { _ in },
                    onMoveNode: { _, _, _ in }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("criterion-path-tree")
            }
        }
        .onAppear {
            if expandedTreeNodeIDs.isEmpty && !selectedValues.isEmpty {
                expandedTreeNodeIDs = WorkspaceSidebarTree.ancestorIDs(
                    forFilterPaths: selectedValues,
                    in: store.sidebarTree
                )
            }
        }
    }

    private func togglePathSelection(_ canonicalPath: String) {
        let normalizedTarget = WorkspaceSidebarTree.normalizeFilterPath(canonicalPath)
        if let existing = selectedValues.first(where: {
            WorkspaceSidebarTree.normalizeFilterPath($0) == normalizedTarget
        }) {
            selectedValues.remove(existing)
        } else {
            selectedValues.insert(canonicalPath)
        }
    }

    // MARK: - Standard List-Based Criteria

    private var standardListBody: some View {
        List {
            if field == .tags || field == .assigned {
                Section {
                    inlineSearchBar(prompt: field == .tags ? "Search tags" : "Search people")
                        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                        .listRowBackground(Color.clear)
                }
            }

            if showsExcludeSwitch {
                Section {
                    Toggle("Exclude", isOn: $isNegated)
                        .toggleStyle(.switch)
                        .tint(Color.spitiAccent)
                        .accessibilityIdentifier("criterion-negate-toggle")
                } footer: {
                    if let preview = englishPreview {
                        Text(preview)
                            .foregroundStyle(isNegated ? Color.red : Color.secondary)
                            .accessibilityIdentifier("criterion-english-preview")
                    }
                }
            } else if let preview = englishPreview {
                Section {
                    Text(preview)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("criterion-english-preview")
                }
            }

            criterionBody

            if hasRuleInFilter {
                Section {
                    Button("Remove Filter", role: .destructive) {
                        removeThisRule()
                    }
                    .accessibilityIdentifier("criterion-remove-button")
                }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("filter-criteria-list")
    }

    private func inlineSearchBar(prompt: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $searchText)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .accessibilityIdentifier("criterion-search-field")
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(.secondarySystemFill), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    private var criterionBody: some View {
        switch field {
        case .tags:
            tagsPickerSection
        case .assigned:
            assignedPickerSection
        case .type:
            typePickerSection
        case .status:
            statusPickerSection
        case .path:
            EmptyView()
        case .text, .property:
            textPickerSection
        case .due, .date, .dateRange, .createdAt, .updatedAt:
            datePickerSection
        }
    }

    // MARK: - Tags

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
                    TagFilterSwitch(tag: typed, isOn: selection(for: typed))
                        .accessibilityIdentifier("criterion-tag-\(typed)")
                } else {
                    Text("No tags yet")
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(filteredTags) { summary in
                    TagFilterSwitch(
                        tag: summary.tag,
                        count: summary.count,
                        isOn: selection(for: summary.tag)
                    )
                    .accessibilityIdentifier("criterion-tag-\(summary.tag)")
                }
            }
        }
    }

    // MARK: - Assigned to

    private var assignedPickerSection: some View {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let members = (store.roster?.choices ?? []).filter { member in
            trimmed.isEmpty || member.name.lowercased().contains(trimmed)
        }
        return Section {
            if trimmed.isEmpty || "current user".contains(trimmed) || "me".contains(trimmed) {
                optionSwitch(
                    title: "Current user",
                    token: SavedViewAssigneeToken.currentUser,
                    leadingIcon: "person.fill"
                )
            }
            if trimmed.isEmpty || "unassigned".contains(trimmed) || "not assigned".contains(trimmed) {
                optionSwitch(
                    title: "Unassigned",
                    token: SavedViewAssigneeToken.unassigned,
                    leadingIcon: "person.slash"
                )
            }
            ForEach(members) { member in
                Toggle(isOn: selection(for: member.id.uuidString)) {
                    HStack(spacing: 12) {
                        ContactAvatarBadge(name: member.name, size: 26)
                            .accessibilityHidden(true)
                        Text(member.name)
                    }
                }
                .toggleStyle(.switch)
                .tint(Color.spitiAccent)
                .accessibilityIdentifier("criterion-member-\(member.name)")
            }
        }
    }

    // MARK: - Type

    private var typePickerSection: some View {
        Section {
            optionSwitch(title: "Notes", token: "note", leadingIcon: "doc.text")
            optionSwitch(title: "Todos", token: "todo", leadingIcon: "checklist")
            optionSwitch(title: "Calendar", token: "calendar", leadingIcon: "calendar")
            optionSwitch(title: "Contacts", token: "contact", leadingIcon: "person.crop.circle")
        }
    }

    // MARK: - Todo Status

    private var statusPickerSection: some View {
        Section {
            optionSwitch(title: "Open", token: "open", leadingIcon: "circle")
            optionSwitch(title: "Done", token: "done", leadingIcon: "checkmark.circle.fill")
        }
    }

    // MARK: - Contains text

    private var textPickerSection: some View {
        Section {
            TextField("Text to match", text: $singleText)
                .autocorrectionDisabled()
                .accessibilityIdentifier("criterion-text-textfield")
        }
    }

    // MARK: - Dates

    private var datePickerSection: some View {
        Group {
            Section {
                ForEach(DateFilterPreset.allCases.filter { $0.legacyWindow == nil }) { preset in
                    dateChoice(preset.label, selected: !useRelativeDays && selectedDatePreset == preset) {
                        useRelativeDays = false
                        dateWindowDirection = nil
                        selectedDatePreset = selectedDatePreset == preset ? nil : preset
                    }
                }
                ForEach(RelativeDateWindow.Direction.allCases) { direction in
                    dateChoice(direction.label, selected: dateWindowIsActive && dateWindowDirection == direction) {
                        let deselect = dateWindowIsActive && dateWindowDirection == direction
                        useRelativeDays = false
                        selectedDatePreset = nil
                        dateWindowDirection = deselect ? nil : direction
                    }
                    .accessibilityIdentifier("criterion-date-window-\(direction.rawValue)")
                }
                if dateWindowIsActive {
                    HStack {
                        Text("Days")
                            .accessibilityHidden(true)
                        TextField("Days", text: $dateWindowDays)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .focused($dateWindowDaysFocused)
                            .accessibilityIdentifier("criterion-date-window-days")
                    }
                }
            } footer: {
                if dateWindowIsActive, enteredWindowDays == nil {
                    Text("Enter 1 or more days.")
                }
            }

            Section("Custom") {
                Toggle("Days from today", isOn: $useRelativeDays)
                    .toggleStyle(.switch)
                    .tint(Color.spitiAccent)
                if useRelativeDays {
                    Picker("When", selection: $dateComparisonOp) {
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

    private func dateChoice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .foregroundStyle(.primary)
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.spitiAccent)
                        .fontWeight(.semibold)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func selection(for token: String) -> Binding<Bool> {
        Binding(
            get: { selectedValues.contains(token) },
            set: { isSelected in
                if isSelected {
                    selectedValues.insert(token)
                } else {
                    selectedValues.remove(token)
                }
            }
        )
    }

    private func optionSwitch(title: String, token: String, leadingIcon: String) -> some View {
        Toggle(isOn: selection(for: token)) {
            if typeSize.isAccessibilitySize {
                Text(title)
            } else {
                Label {
                    Text(title)
                } icon: {
                    Image(systemName: leadingIcon)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .toggleStyle(.switch)
        .tint(Color.spitiAccent)
        .accessibilityIdentifier("criterion-option-\(token)")
    }
}

struct SaveViewNameSheet: View {
    let onSave: (_ title: String, _ shareWithGroup: Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var shareWithGroup = false

    init(initialTitle: String, onSave: @escaping (_ title: String, _ shareWithGroup: Bool) -> Void) {
        self.onSave = onSave
        _title = State(initialValue: initialTitle)
    }

    private var trimmedTitle: String {
        title.split(whereSeparator: \.isNewline)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $title, axis: .vertical)
                        .lineLimit(1...3)
                        .accessibilityIdentifier("save-view-title-field")
                }

                Section {
                    Toggle("Share with group", isOn: $shareWithGroup)
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("save-view-share-with-group")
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
                        onSave(trimmedTitle, shareWithGroup)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.spitiAccent)
                    .disabled(trimmedTitle.isEmpty)
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("save-view-confirm-button")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
