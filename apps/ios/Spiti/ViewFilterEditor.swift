import SpitiPluginKit
import SwiftUI

/// Helper extensions for editing top-level rules and nested groups in `FilterBuilderPopover`
/// and `ActiveFilterPillsBar`.
extension FilterGroup {
    var visibleEditorNodes: [FilterNode] {
        children.filter { node in
            switch node {
            case .rule:
                return true
            case .group(let sub):
                return !sub.visibleEditorNodes.isEmpty
            }
        }
    }

    func childGroup(id: String) -> FilterGroup? {
        for node in children {
            if case .group(let sub) = node, sub.id == id {
                return sub
            }
        }
        return nil
    }

    mutating func updateChildGroup(id: String, to updated: FilterGroup) {
        if let idx = children.firstIndex(where: {
            if case .group(let sub) = $0 { return sub.id == id }
            return false
        }) {
            if updated.visibleEditorNodes.isEmpty {
                children.remove(at: idx)
            } else {
                children[idx] = .group(updated)
            }
        } else if !updated.visibleEditorNodes.isEmpty {
            children.append(.group(updated))
        }
    }

    mutating func removeNode(id: String) {
        children.removeAll { $0.id == id }
    }
}

enum PropertyFilterMode: String, CaseIterable, Identifiable, Hashable {
    case values
    case date

    var id: String { rawValue }

    var label: String {
        switch self {
        case .values: return "Values"
        case .date: return "Date"
        }
    }
}

enum DateTargetKind: String, CaseIterable, Identifiable, Hashable {
    case relative
    case specificDate

    var id: String { rawValue }

    var label: String {
        switch self {
        case .relative: return "Relative"
        case .specificDate: return "Specific date"
        }
    }
}

/// Pure form state for `FilterCriterionEditorView`, extracted so date/presence round-tripping
/// can be verified directly in unit tests.
struct FilterCriterionEditorState: Equatable {
    let ruleID: String
    let field: FilterField
    var propertyMode: PropertyFilterMode
    var isNegated: Bool
    var selectedValues: Set<String>
    var maxPathDepth: Int32?
    var singleText: String
    var isDateExpressionActive: Bool
    var dateTargetKind: DateTargetKind
    var relativeAmountText: String
    var relativeUnit: RelativeDateUnit
    var relativeDirection: RelativeDateDirection
    var absoluteDate: Date
    var dateComparisonOp: FilterOperator
    var presenceOp: FilterOperator?

    init(
        existingRuleID: String?,
        field: FilterField,
        initialRule: FilterRule?,
        defaultPropertyMode: PropertyFilterMode = .values
    ) {
        self.field = field
        let resolvedRule = initialRule ?? Self.defaultRule(for: field)
        self.ruleID = existingRuleID ?? resolvedRule.id
        self.isNegated = resolvedRule.op == .notEquals || resolvedRule.op == .notInList
        self.selectedValues = Set(resolvedRule.value.listValue)
        self.maxPathDepth = resolvedRule.value.maxPathDepth
        self.singleText = resolvedRule.value.stringValue
        self.presenceOp = (resolvedRule.op == .exists || resolvedRule.op == .isEmpty) ? resolvedRule.op : nil

        let inferredMode: PropertyFilterMode
        if case .property = field {
            if let initialRule {
                if case .date = initialRule.value {
                    inferredMode = .date
                } else if initialRule.op == .lessThan || initialRule.op == .lessThanOrEqual
                    || initialRule.op == .greaterThan || initialRule.op == .greaterThanOrEqual {
                    inferredMode = .date
                } else if !initialRule.value.listValue.isEmpty {
                    inferredMode = .values
                } else {
                    inferredMode = defaultPropertyMode
                }
            } else {
                inferredMode = defaultPropertyMode
            }
        } else {
            inferredMode = .values
        }
        self.propertyMode = inferredMode

        // Smart per-field defaults for new date expressions.
        switch field {
        case .createdAt, .updatedAt:
            self.dateComparisonOp = .greaterThan
            self.relativeAmountText = "7"
            self.relativeUnit = .days
            self.relativeDirection = .ago
        case .lastPresence:
            self.dateComparisonOp = .greaterThanOrEqual
            self.relativeAmountText = "5"
            self.relativeUnit = .minutes
            self.relativeDirection = .ago
        default:
            self.dateComparisonOp = .greaterThanOrEqual
            self.relativeAmountText = "7"
            self.relativeUnit = .days
            self.relativeDirection = .ago
        }
        self.dateTargetKind = .relative
        self.absoluteDate = Date()
        self.isDateExpressionActive = false

        if case .date(let d) = resolvedRule.value {
            self.isDateExpressionActive = true
            switch d {
            case .preset(let preset):
                switch preset {
                case .overdue:
                    self.dateComparisonOp = resolvedRule.op == .notEquals ? .greaterThanOrEqual : .lessThan
                    self.dateTargetKind = .relative
                    self.relativeAmountText = "0"
                    self.relativeUnit = .days
                    self.relativeDirection = .fromNow
                case .today:
                    self.dateComparisonOp = .equals
                    self.dateTargetKind = .relative
                    self.relativeAmountText = "0"
                    self.relativeUnit = .days
                    self.relativeDirection = .ago
                case .hasDate:
                    self.presenceOp = resolvedRule.op == .notEquals ? .isEmpty : .exists
                case .past7Days:
                    self.dateComparisonOp = .greaterThanOrEqual
                    self.dateTargetKind = .relative
                    self.relativeAmountText = "7"
                    self.relativeUnit = .days
                    self.relativeDirection = .ago
                case .next7Days:
                    self.dateComparisonOp = .lessThanOrEqual
                    self.dateTargetKind = .relative
                    self.relativeAmountText = "7"
                    self.relativeUnit = .days
                    self.relativeDirection = .fromNow
                }
            case .window(let window):
                self.dateTargetKind = .relative
                self.relativeAmountText = max(window.days, 0).formatted(.number.grouping(.never))
                self.relativeUnit = .days
                if window.direction == .past {
                    self.dateComparisonOp = .greaterThanOrEqual
                    self.relativeDirection = .ago
                } else {
                    self.dateComparisonOp = .lessThanOrEqual
                    self.relativeDirection = .fromNow
                }
            case .relativeDays(let days):
                self.dateTargetKind = .relative
                self.relativeAmountText = abs(days).formatted(.number.grouping(.never))
                self.relativeUnit = .days
                self.relativeDirection = days < 0 ? .ago : .fromNow
                self.dateComparisonOp = resolvedRule.op.requiresValue ? resolvedRule.op : .lessThanOrEqual
            case .relative(let amount, let unit, let direction):
                self.dateTargetKind = .relative
                self.relativeAmountText = max(amount, 0).formatted(.number.grouping(.never))
                self.relativeUnit = unit
                self.relativeDirection = direction
                self.dateComparisonOp = resolvedRule.op.requiresValue ? resolvedRule.op : .greaterThan
            case .absolute(let iso):
                self.dateTargetKind = .specificDate
                self.absoluteDate = NoteDocument.parseFlexibleDate(iso) ?? Date()
                self.dateComparisonOp = resolvedRule.op.requiresValue ? resolvedRule.op : .equals
            }
        }
    }

    static func defaultRule(for field: FilterField) -> FilterRule {
        switch field {
        case .tags:
            return FilterRule(field: .tags, op: .inList, value: .stringList([]))
        case .mentions:
            return FilterRule(field: .mentions, op: .inList, value: .stringList([]))
        case .type:
            return FilterRule(field: .type, op: .inList, value: .stringList([]))
        case .status:
            return FilterRule(field: .status, op: .inList, value: .stringList([]))
        case .path:
            return FilterRule(field: .path, op: .inList, value: .stringList([]))
        case .text:
            return FilterRule(field: .text, op: .contains, value: .string(""))
        case .createdAt:
            return FilterRule(field: .createdAt, op: .equals, value: .none)
        case .updatedAt:
            return FilterRule(field: .updatedAt, op: .equals, value: .none)
        case .presence:
            return FilterRule(field: .presence, op: .exists, value: .none)
        case .lastPresence:
            return FilterRule(
                field: .lastPresence,
                op: .greaterThanOrEqual,
                value: .date(.relative(amount: 5, unit: .minutes, direction: .ago))
            )
        case .property(let key):
            return FilterRule(field: .property(key), op: .inList, value: .stringList([]))
        }
    }

    var isPropertyField: Bool {
        if case .property = field { return true }
        return false
    }

    var usesDateEditor: Bool {
        field.isDateField || (isPropertyField && propertyMode == .date)
    }

    var useAbsoluteDate: Bool {
        usesDateEditor && isDateExpressionActive && presenceOp == nil && dateTargetKind == .specificDate
    }

    var enteredRelativeAmount: Int? {
        let text = relativeAmountText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
              text.allSatisfy(\.isWholeNumber),
              let value = try? Int(text, format: .number.grouping(.never)),
              value >= 0 else { return nil }
        return value
    }

    var isWaitingForRelativeAmount: Bool {
        usesDateEditor && isDateExpressionActive && presenceOp == nil && dateTargetKind == .relative && enteredRelativeAmount == nil
    }

    var showsExcludeSwitch: Bool {
        if presenceOp != nil {
            return false
        }
        if usesDateEditor {
            return false
        }
        return true
    }

    /// Preview of the current date expression even before it is applied.
    var candidateDateRule: FilterRule? {
        guard usesDateEditor else { return nil }
        if let presenceOp {
            return FilterRule(id: ruleID, field: field, op: presenceOp, value: .none)
        }
        switch dateTargetKind {
        case .specificDate:
            return FilterRule(
                id: ruleID,
                field: field,
                op: dateComparisonOp,
                value: .date(.absolute(NoteDocument.formatISODate(absoluteDate)))
            )
        case .relative:
            guard let amount = enteredRelativeAmount else { return nil }
            let dateValue: FilterDateValue
            if relativeUnit == .days {
                dateValue = .relativeDays(relativeDirection == .ago ? -amount : amount)
            } else {
                dateValue = .relative(amount: amount, unit: relativeUnit, direction: relativeDirection)
            }
            return FilterRule(
                id: ruleID,
                field: field,
                op: dateComparisonOp,
                value: .date(dateValue)
            )
        }
    }

    var builtRule: FilterRule? {
        if let presenceOp {
            return FilterRule(id: ruleID, field: field, op: presenceOp, value: .none)
        }
        if usesDateEditor {
            guard isDateExpressionActive else { return nil }
            return candidateDateRule
        }
        switch field {
        case .tags, .mentions, .type, .status, .path:
            guard !selectedValues.isEmpty else { return nil }
            let pathsOrValues = selectedValues.sorted()
            let value: FilterValue
            if field == .path, let maxPathDepth {
                value = .boundedPaths(BoundedPathFilter(paths: pathsOrValues, maxDepth: maxPathDepth))
            } else {
                value = .stringList(pathsOrValues)
            }
            return FilterRule(
                id: ruleID,
                field: field,
                op: isNegated ? .notInList : .inList,
                value: value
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
        case .presence:
            return FilterRule(
                id: ruleID,
                field: .presence,
                op: isNegated ? .isEmpty : .exists,
                value: .none
            )
        case .createdAt, .updatedAt, .lastPresence:
            return nil
        case .property:
            let trimmedValues = selectedValues
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .sorted()
            guard !trimmedValues.isEmpty else { return nil }
            if trimmedValues.count == 1, let only = trimmedValues.first {
                return FilterRule(
                    id: ruleID,
                    field: field,
                    op: isNegated ? .notEquals : .equals,
                    value: .string(only)
                )
            }
            return FilterRule(
                id: ruleID,
                field: field,
                op: isNegated ? .notInList : .inList,
                value: .stringList(trimmedValues)
            )
        }
    }
}

/// Filterable fields surfaced in the unified filter builder.
enum FilterBuilderCategory: String, CaseIterable, Identifiable {
    case tags
    case properties
    case mentions
    case status
    case type
    case path
    case createdAt
    case updatedAt
    case presence
    case lastPresence
    case text
    case archived

    var id: String { rawValue }

    var field: FilterField? {
        switch self {
        case .tags: return .tags
        case .properties: return nil
        case .mentions: return .mentions
        case .status: return .status
        case .type: return .type
        case .path: return .path
        case .createdAt: return .createdAt
        case .updatedAt: return .updatedAt
        case .presence: return .presence
        case .lastPresence: return .lastPresence
        case .text: return .text
        case .archived: return nil
        }
    }

    var title: String {
        switch self {
        case .tags: return "Tags"
        case .properties: return "Properties"
        case .mentions: return "Mentions"
        case .status: return "Todo status"
        case .type: return "Type"
        case .path: return "Folder / Path"
        case .createdAt: return "Created date"
        case .updatedAt: return "Updated date"
        case .presence: return "Active presence"
        case .lastPresence: return "Last presence"
        case .text: return "Contains text"
        case .archived: return "Archived"
        }
    }

    var systemImage: String {
        switch self {
        case .tags: return "number"
        case .properties: return "list.bullet.rectangle"
        case .mentions: return "at"
        case .status: return "checkmark.circle"
        case .type: return "doc.on.doc"
        case .path: return "folder"
        case .createdAt: return "clock"
        case .updatedAt: return "clock.arrow.circlepath"
        case .presence: return "person.wave.2"
        case .lastPresence: return "clock.badge.checkmark"
        case .text: return "text.magnifyingglass"
        case .archived: return "archivebox"
        }
    }
}

/// Neutral, scrolling natural-language filter pills rendered inline (never in a sticky chrome box).
/// Tapping any pill opens a live-updating popover anchored directly to that pill (or medium sheet on iPhone).
struct ActiveFilterPillsBar: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var filter: FilterGroup
    var archived: Binding<ArchiveFilterMode>? = nil
    let openCompactCriterion: (FilterRule) -> Void
    var openCompactGroup: ((String) -> Void)? = nil
    var openCompactArchived: (() -> Void)? = nil
    var onFilterChanged: (() -> Void)? = nil

    private var visibleNodes: [FilterNode] {
        filter.visibleEditorNodes
    }

    private var activeArchivedMode: ArchiveFilterMode? {
        guard let mode = archived?.wrappedValue, mode != .exclude else { return nil }
        return mode
    }

    var body: some View {
        if !visibleNodes.isEmpty || activeArchivedMode != nil {
            TagFlowLayout(spacing: 6) {
                if let archivedBinding = archived, let archivedMode = activeArchivedMode {
                    ArchivedFilterPill(
                        archived: archivedBinding,
                        mode: archivedMode,
                        openCompactArchived: openCompactArchived,
                        onFilterChanged: onFilterChanged
                    )
                }

                ForEach(Array(visibleNodes.enumerated()), id: \.element.id) { position, node in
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

                    switch node {
                    case .rule(let rule):
                        FilterCriterionPill(
                            store: store,
                            filter: $filter,
                            rule: rule,
                            openCompactCriterion: openCompactCriterion,
                            onFilterChanged: onFilterChanged
                        )
                    case .group(let subGroup):
                        FilterGroupPill(
                            store: store,
                            parentFilter: $filter,
                            group: subGroup,
                            openCompactGroup: openCompactGroup,
                            onFilterChanged: onFilterChanged
                        )
                    }
                }
            }
        }
    }
}

private struct ArchivedFilterPill: View {
    @Binding var archived: ArchiveFilterMode
    let mode: ArchiveFilterMode
    var openCompactArchived: (() -> Void)? = nil
    var onFilterChanged: (() -> Void)? = nil

    @State private var isEditingPopover = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        HStack(spacing: 4) {
            Button {
                if horizontalSizeClass == .compact, let openCompactArchived {
                    openCompactArchived()
                } else {
                    isEditingPopover = true
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "archivebox")
                        .font(.caption2)
                    Text(mode.label)
                        .font(.subheadline)
                        .lineLimit(1)
                }
                .foregroundStyle(Color.primary)
            }
            .buttonStyle(.plain)

            Button {
                archived = .exclude
                onFilterChanged?()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(mode.label) filter")
        }
        .padding(.leading, 10)
        .padding(.trailing, 7)
        .padding(.vertical, 5)
        .background(Color(.secondarySystemFill), in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("filter-archived-pill")
        .popover(isPresented: $isEditingPopover) {
            StandaloneArchivedFilterEditor(
                archived: $archived,
                onFilterChanged: onFilterChanged
            )
        }
    }
}

private struct FilterGroupPill: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var parentFilter: FilterGroup
    let group: FilterGroup
    var openCompactGroup: ((String) -> Void)? = nil
    var onFilterChanged: (() -> Void)? = nil

    @State private var isEditingPopover = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var phrase: String {
        let summary = ViewRuleFormatter.englishSummary(for: group, roster: store.roster)
        return summary.isEmpty ? "Group" : summary
    }

    private var groupBinding: Binding<FilterGroup> {
        Binding(
            get: { parentFilter.childGroup(id: group.id) ?? group },
            set: { updated in
                parentFilter.updateChildGroup(id: group.id, to: updated)
                onFilterChanged?()
            }
        )
    }

    var body: some View {
        HStack(spacing: 4) {
            Button {
                if horizontalSizeClass == .compact, let openCompactGroup {
                    openCompactGroup(group.id)
                } else {
                    isEditingPopover = true
                }
            } label: {
                Text(phrase)
                    .font(.subheadline)
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
            }
            .buttonStyle(.plain)

            Button {
                parentFilter.removeNode(id: group.id)
                onFilterChanged?()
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
        .background(Color(.secondarySystemFill), in: Capsule())
        .accessibilityElement(children: .contain)
        .popover(isPresented: $isEditingPopover) {
            FilterBuilderPopover(
                store: store,
                filter: groupBinding,
                onFilterChanged: onFilterChanged
            )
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
        ViewRuleFormatter.englishPhrase(for: rule, roster: store.roster)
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
    @Binding var sort: SortSpec
    @Binding var viewAs: ViewPresentation
    @Binding var notesLayout: NotesViewLayout
    @Binding var todoLayout: TodoViewLayout
    @Binding var calendarLayout: CalendarViewLayout
    var propertyOptions: [CustomSortKeyOption] = []
    var showSidebarToggles: Bool = false
    @Binding var showMatchingCount: Bool
    @Binding var showUnreadIndicator: Bool
    var showFilterPillsToggle: Bool = false
    @Binding var isShowingFilterPills: Bool
    var isPinned: Bool? = nil
    var onTogglePinned: (() -> Void)? = nil
    var onRenameCalendar: (() -> Void)?
    var onEditCalendarIcon: (() -> Void)?
    var isAppleCalendarMirrored: Bool = false
    var appleCalendarStatus: String? = nil
    var onToggleAppleCalendarMirror: (() -> Void)? = nil
    var icsExportItem: ICalendarExportItem? = nil
    var onEditKanbanColumns: (() -> Void)? = nil
    var showHiddenPathsToggle: Bool = false
    @Binding var showHiddenPaths: Bool

    init(
        sort: Binding<SortSpec>,
        viewAs: Binding<ViewPresentation>,
        notesLayout: Binding<NotesViewLayout>,
        todoLayout: Binding<TodoViewLayout>,
        calendarLayout: Binding<CalendarViewLayout>,
        propertyOptions: [CustomSortKeyOption] = [],
        showSidebarToggles: Bool = false,
        showMatchingCount: Binding<Bool> = .constant(true),
        showUnreadIndicator: Binding<Bool> = .constant(false),
        showFilterPillsToggle: Bool = false,
        isShowingFilterPills: Binding<Bool> = .constant(false),
        isPinned: Bool? = nil,
        onTogglePinned: (() -> Void)? = nil,
        onRenameCalendar: (() -> Void)? = nil,
        onEditCalendarIcon: (() -> Void)? = nil,
        isAppleCalendarMirrored: Bool = false,
        appleCalendarStatus: String? = nil,
        onToggleAppleCalendarMirror: (() -> Void)? = nil,
        icsExportItem: ICalendarExportItem? = nil,
        onEditKanbanColumns: (() -> Void)? = nil,
        showHiddenPathsToggle: Bool = false,
        showHiddenPaths: Binding<Bool> = .constant(false)
    ) {
        self._sort = sort
        self._viewAs = viewAs
        self._notesLayout = notesLayout
        self._todoLayout = todoLayout
        self._calendarLayout = calendarLayout
        self.propertyOptions = propertyOptions
        self.showSidebarToggles = showSidebarToggles
        self._showMatchingCount = showMatchingCount
        self._showUnreadIndicator = showUnreadIndicator
        self.showFilterPillsToggle = showFilterPillsToggle
        self._isShowingFilterPills = isShowingFilterPills
        self.isPinned = isPinned
        self.onTogglePinned = onTogglePinned
        self.onRenameCalendar = onRenameCalendar
        self.onEditCalendarIcon = onEditCalendarIcon
        self.isAppleCalendarMirrored = isAppleCalendarMirrored
        self.appleCalendarStatus = appleCalendarStatus
        self.onToggleAppleCalendarMirror = onToggleAppleCalendarMirror
        self.icsExportItem = icsExportItem
        self.onEditKanbanColumns = onEditKanbanColumns
        self.showHiddenPathsToggle = showHiddenPathsToggle
        self._showHiddenPaths = showHiddenPaths
    }

    var body: some View {
        Menu {
            if showFilterPillsToggle {
                Toggle(isOn: $isShowingFilterPills) {
                    Label("Show Filter Bar", systemImage: "slider.horizontal.3")
                }
                Divider()
            }

            if showHiddenPathsToggle {
                Toggle(isOn: $showHiddenPaths) {
                    Label("Show Hidden Paths", systemImage: showHiddenPaths ? "eye" : "eye.slash")
                }
                Divider()
            }

            Menu {
                ForEach(SortKey.standardViewKeys) { key in
                    Button {
                        if sort.primary.key == key && !sort.isCompound {
                            sort.direction = sort.direction.toggled
                        } else {
                            sort = SortSpec(key: key, direction: key.defaultDirection)
                        }
                    } label: {
                        if sort.primary.key == key && !sort.isCompound {
                            Label(
                                key.label,
                                systemImage: sort.direction.systemImage
                            )
                        } else {
                            Text(key.label)
                        }
                    }
                }

                Divider()

                CustomSortSubmenu(
                    currentSort: sort,
                    standardKeys: SortKey.standardViewKeys,
                    propertyOptions: propertyOptions,
                    onSelectSort: { sort = $0 }
                )
            } label: {
                Label(
                    "Sort: \(sort.shortSummary)",
                    systemImage: sort.direction.systemImage
                )
            }

            Menu {
                ForEach(ViewPresentation.allCases) { mode in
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
            case .kanban:
                if let onEditKanbanColumns {
                    Button(action: onEditKanbanColumns) {
                        Label("Columns…", systemImage: "rectangle.split.3x1")
                    }
                    .accessibilityIdentifier("kanban-edit-columns-button")
                }
            }

            if showSidebarToggles {
                Divider()
                Toggle("Show Count", isOn: $showMatchingCount)
                Toggle("Unread Dot", isOn: $showUnreadIndicator)
            }

            if let isPinned, let onTogglePinned {
                Divider()
                Button(action: onTogglePinned) {
                    Label(
                        isPinned ? "Unpin from Sidebar" : "Pin to Sidebar",
                        systemImage: isPinned ? "pin.slash" : "pin"
                    )
                }
                .accessibilityIdentifier("view-toggle-pin-button")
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
    case group(String)
    case archived

    var id: String {
        switch self {
        case .builder: "builder"
        case .criterion(let rule): "criterion-\(rule.id)"
        case .group(let groupID): "group-\(groupID)"
        case .archived: "archived"
        }
    }
}

extension View {
    /// Keep the compact sheet attached to the screen while the toolbar and result rows update.
    func compactFilterSheet(
        item: Binding<CompactFilterEditor?>,
        store: WorkspaceStore,
        filter: Binding<FilterGroup>,
        archived: Binding<ArchiveFilterMode>? = nil,
        onFilterChanged: (() -> Void)? = nil
    ) -> some View {
        sheet(item: item) { editor in
            switch editor {
            case .builder:
                FilterBuilderPopover(store: store, filter: filter, archived: archived, onFilterChanged: onFilterChanged)
            case .criterion(let rule):
                StandaloneFilterCriterionEditor(
                    store: store,
                    filter: filter,
                    rule: rule,
                    onFilterChanged: onFilterChanged
                )
            case .group(let groupID):
                let groupBinding = Binding<FilterGroup>(
                    get: { filter.wrappedValue.childGroup(id: groupID) ?? FilterGroup(id: groupID) },
                    set: { updated in
                        filter.wrappedValue.updateChildGroup(id: groupID, to: updated)
                        onFilterChanged?()
                    }
                )
                FilterBuilderPopover(store: store, filter: groupBinding, onFilterChanged: onFilterChanged)
            case .archived:
                if let archived {
                    StandaloneArchivedFilterEditor(
                        archived: archived,
                        onFilterChanged: onFilterChanged
                    )
                }
            }
        }
    }
}

private struct StandaloneArchivedFilterEditor: View {
    @Binding var archived: ArchiveFilterMode
    var onFilterChanged: (() -> Void)? = nil

    var body: some View {
        NavigationStack {
            ArchivedFilterCriterionView(
                archived: $archived,
                isStandalone: true,
                onFilterChanged: onFilterChanged
            )
        }
        .frame(minWidth: 320, idealWidth: 360, minHeight: 280, idealHeight: 340)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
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
extension EnvironmentValues {
    @Entry var permitsRelativeViewPaths = false
    @Entry var filterPresentation: ViewPresentation = .notes
}

struct FilterBuilderPopover: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var filter: FilterGroup
    var archived: Binding<ArchiveFilterMode>? = nil
    var permitsRelativePaths = false
    var onFilterChanged: (() -> Void)? = nil

    @State private var navigationPath = NavigationPath()

    var body: some View {
        NavigationStack(path: $navigationPath) {
            FilterGroupBuilderList(
                store: store,
                filter: $filter,
                archived: archived,
                navigationPath: $navigationPath,
                title: "Filters",
                isRoot: true,
                onFilterChanged: onFilterChanged
            )
        }
        .environment(\.permitsRelativeViewPaths, permitsRelativePaths)
        .frame(minWidth: 320, idealWidth: 360, minHeight: 380, idealHeight: 500)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

enum FilterBuilderCriterion: Hashable {
    case new(FilterField)
    case propertyKeyPicker
    case existing(FilterRule)
    case group(String)
    case archived

    static func destination(for category: FilterBuilderCategory) -> FilterBuilderCriterion {
        switch category {
        case .properties:
            return .propertyKeyPicker
        case .archived:
            return .archived
        default:
            return .new(category.field ?? .text)
        }
    }
}

/// Shared active-filter rows rendered by both `FilterGroupBuilderList` (board/view filters)
/// and `KanbanColumnRuleEditorView` (column matching rules).
struct FilterBuilderActiveRows: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var filter: FilterGroup
    var archived: Binding<ArchiveFilterMode>? = nil
    var isRoot: Bool = true
    var onFilterChanged: (() -> Void)? = nil

    private var visibleNodes: [FilterNode] {
        filter.visibleEditorNodes
    }

    private var activeArchivedMode: ArchiveFilterMode? {
        guard isRoot, let archivedMode = archived?.wrappedValue, archivedMode != .exclude else { return nil }
        return archivedMode
    }

    var body: some View {
        if let archivedMode = activeArchivedMode {
            NavigationLink(value: FilterBuilderCriterion.archived) {
                Text(archivedMode.label)
                    .foregroundStyle(Color.primary)
                    .lineLimit(2)
            }
            .accessibilityIdentifier("filter-active-archived")
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) {
                    archived?.wrappedValue = .exclude
                    onFilterChanged?()
                } label: {
                    Label("Remove", systemImage: "trash")
                }
            }
        }

        ForEach(visibleNodes) { node in
            switch node {
            case .rule(let rule):
                NavigationLink(value: FilterBuilderCriterion.existing(rule)) {
                    let isNegated = rule.op == .notEquals || rule.op == .notInList
                    Text(ViewRuleFormatter.englishPhrase(for: rule, roster: store.roster))
                        .foregroundStyle(isNegated ? Color.red : Color.primary)
                        .lineLimit(2)
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        filter.removeNode(id: rule.id)
                        onFilterChanged?()
                    } label: {
                        Label("Remove", systemImage: "trash")
                    }
                }
            case .group(let subGroup):
                NavigationLink(value: FilterBuilderCriterion.group(subGroup.id)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ViewRuleFormatter.englishSummary(for: subGroup, roster: store.roster))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text(subGroup.match == .any ? "Match any" : "Match all")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        filter.removeNode(id: subGroup.id)
                        onFilterChanged?()
                    } label: {
                        Label("Remove", systemImage: "trash")
                    }
                }
            }
        }

        if visibleNodes.count > 1 {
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
            .accessibilityIdentifier("filter-match-any-toggle")
        }
    }
}

/// Shared "Add Filter" category rows rendered by both `FilterGroupBuilderList` and `KanbanColumnRuleEditorView`.
struct FilterBuilderCategoryRows: View {
    var includeArchived: Bool = false

    private var availableCategories: [FilterBuilderCategory] {
        FilterBuilderCategory.allCases.filter { category in
            category != .archived || includeArchived
        }
    }

    var body: some View {
        ForEach(availableCategories) { category in
            NavigationLink(value: FilterBuilderCriterion.destination(for: category)) {
                Label(category.title, systemImage: category.systemImage)
                    .foregroundStyle(.primary)
            }
            .accessibilityIdentifier("filter-category-\(category.rawValue)")
        }
    }
}

extension View {
    /// Attaches the shared `.navigationDestination(for: FilterBuilderCriterion.self)` routes
    /// used by both `FilterGroupBuilderList` (board/view filters) and `KanbanColumnRuleEditorView`.
    func filterBuilderNavigationDestinations(
        store: WorkspaceStore,
        filter: Binding<FilterGroup>,
        archived: Binding<ArchiveFilterMode>? = nil,
        navigationPath: Binding<NavigationPath>? = nil,
        onFilterChanged: (() -> Void)? = nil
    ) -> some View {
        navigationDestination(for: FilterBuilderCriterion.self) { criterion in
            switch criterion {
            case .new(let field):
                FilterCriterionEditorView(
                    store: store,
                    filter: filter,
                    existingRuleID: nil,
                    field: field,
                    initialRule: nil,
                    onFilterChanged: onFilterChanged
                )
            case .propertyKeyPicker:
                PropertyKeyPickerView(
                    store: store,
                    onSubmitKey: { key in
                        navigationPath?.wrappedValue.append(FilterBuilderCriterion.new(.property(key)))
                    }
                )
            case .existing(let rule):
                FilterCriterionEditorView(
                    store: store,
                    filter: filter,
                    existingRuleID: rule.id,
                    field: rule.field,
                    initialRule: rule,
                    onFilterChanged: onFilterChanged
                )
            case .group(let groupID):
                if let navigationPath {
                    let childBinding = Binding<FilterGroup>(
                        get: { filter.wrappedValue.childGroup(id: groupID) ?? FilterGroup(id: groupID) },
                        set: { updated in
                            filter.wrappedValue.updateChildGroup(id: groupID, to: updated)
                            onFilterChanged?()
                        }
                    )
                    FilterGroupBuilderList(
                        store: store,
                        filter: childBinding,
                        navigationPath: navigationPath,
                        title: "Filter Group",
                        isRoot: false,
                        onFilterChanged: onFilterChanged
                    )
                }
            case .archived:
                if let archivedBinding = archived {
                    ArchivedFilterCriterionView(
                        archived: archivedBinding,
                        isStandalone: false,
                        onFilterChanged: onFilterChanged
                    )
                }
            }
        }
    }
}

/// Embedded View Filters settings pane contributed to the unified `PathSettingsSheet`.
struct ViewFiltersSettingsContentView: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var filter: FilterGroup
    var archived: Binding<ArchiveFilterMode>? = nil
    @Binding var navigationPath: NavigationPath
    var onFilterChanged: (() -> Void)? = nil

    var body: some View {
        FilterGroupBuilderList(
            store: store,
            filter: $filter,
            archived: archived,
            navigationPath: $navigationPath,
            title: "Filters",
            isRoot: true,
            showsDoneButton: false,
            onFilterChanged: onFilterChanged
        )
    }
}

private struct FilterGroupBuilderList: View {
    @ObservedObject var store: WorkspaceStore
    @Binding var filter: FilterGroup
    var archived: Binding<ArchiveFilterMode>? = nil
    @Binding var navigationPath: NavigationPath
    let title: String
    let isRoot: Bool
    var showsDoneButton: Bool = true
    var onFilterChanged: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss

    private var visibleNodes: [FilterNode] {
        filter.visibleEditorNodes
    }

    private var activeArchivedMode: ArchiveFilterMode? {
        guard isRoot, let archivedMode = archived?.wrappedValue, archivedMode != .exclude else { return nil }
        return archivedMode
    }

    private var hasActiveFilters: Bool {
        !visibleNodes.isEmpty || activeArchivedMode != nil
    }

    var body: some View {
        List {
            if hasActiveFilters {
                Section("Active") {
                    FilterBuilderActiveRows(
                        store: store,
                        filter: $filter,
                        archived: archived,
                        isRoot: isRoot,
                        onFilterChanged: onFilterChanged
                    )
                }
            }

            Section(hasActiveFilters ? "Add Filter" : "Filter By") {
                FilterBuilderCategoryRows(
                    includeArchived: isRoot && archived != nil
                )
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("filter-builder-list")
        .filterBuilderNavigationDestinations(
            store: store,
            filter: $filter,
            archived: archived,
            navigationPath: $navigationPath,
            onFilterChanged: onFilterChanged
        )
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if hasActiveFilters {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Clear") {
                        filter.children.removeAll()
                        if isRoot {
                            archived?.wrappedValue = .exclude
                        }
                        onFilterChanged?()
                    }
                    .accessibilityIdentifier("filter-builder-clear")
                }
            }
            if isRoot && showsDoneButton {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Color.spitiAccent)
                    .accessibilityIdentifier("filter-builder-done")
                }
            }
        }
    }
}

/// Criterion picker for the `Archived` filter mode, presented inside `FilterBuilderPopover`
/// or standalone when editing the archived filter pill.
struct ArchivedFilterCriterionView: View {
    @Binding var archived: ArchiveFilterMode
    var isStandalone: Bool = false
    var onFilterChanged: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                ForEach(ArchiveFilterMode.allCases) { mode in
                    Button {
                        archived = mode
                        onFilterChanged?()
                    } label: {
                        HStack {
                            Text(mode.label)
                                .foregroundStyle(.primary)
                            Spacer()
                            if archived == mode {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(.primary)
                                    .fontWeight(.semibold)
                                    .accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(archived == mode ? .isSelected : [])
                    .accessibilityIdentifier("criterion-archived-\(mode.rawValue)")
                }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("filter-archived-list")
        .navigationTitle("Archived")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isStandalone {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .buttonStyle(.glassProminent)
                        .tint(Color.spitiAccent)
                        .accessibilityIdentifier("criterion-done-button")
                }
            }
        }
    }
}

/// Step 1 of the Properties filter flow: lets the user search existing frontmatter property keys
/// used in this group or enter any new key, then drills into `FilterCriterionEditorView` for that key.
struct PropertyKeyPickerView: View {
    @ObservedObject var store: WorkspaceStore
    var onSubmitKey: ((String) -> Void)? = nil

    @State private var searchText = ""

    struct PropertyKeyOption: Identifiable, Equatable {
        let key: String
        let label: String?
        let count: Int
        let isPluginComputed: Bool

        var id: String { key }
    }

    static func filterPropertyKeys(
        _ keys: [WorkspacePropertyKeySummary],
        matching rawQuery: String
    ) -> [WorkspacePropertyKeySummary] {
        let options = keys.map { PropertyKeyOption(key: $0.key, label: nil, count: $0.count, isPluginComputed: false) }
        return filterPropertyKeyOptions(options, matching: rawQuery).map {
            WorkspacePropertyKeySummary(key: $0.key, count: $0.count)
        }
    }

    static func filterPropertyKeyOptions(
        _ options: [PropertyKeyOption],
        matching rawQuery: String
    ) -> [PropertyKeyOption] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return options }
        let foldedQuery = trimmed.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let typoQuery = TypoQuery(trimmed)
        return options
            .compactMap { option -> (option: PropertyKeyOption, score: Int)? in
                let foldedKey = option.key.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                var bestScore: Int?
                if let match = QuickOpenFuzzyMatcher.match(query: foldedQuery, candidate: foldedKey) {
                    bestScore = match.score
                }
                if let label = option.label {
                    let foldedLabel = label.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                    if let labelMatch = QuickOpenFuzzyMatcher.match(query: foldedQuery, candidate: foldedLabel) {
                        bestScore = max(bestScore ?? Int.min, labelMatch.score)
                    }
                }
                if let score = bestScore {
                    return (option, score)
                }
                if typoQuery?.matches(option.key) == true || (option.label.map { typoQuery?.matches($0) == true } ?? false) {
                    return (option, Int.min / 2)
                }
                return nil
            }
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                if lhs.option.count != rhs.option.count { return lhs.option.count > rhs.option.count }
                return lhs.option.key.localizedCaseInsensitiveCompare(rhs.option.key) == .orderedAscending
            }
            .map(\.option)
    }

    private var allKeyOptions: [PropertyKeyOption] {
        var optionsByCanonical: [String: PropertyKeyOption] = [:]
        var orderedCanonicals: [String] = []
        for summary in store.index.propertyKeySummaries() {
            let canonical = WorkspaceSearchIndex.canonicalPropertyKey(summary.key)
            if optionsByCanonical[canonical] == nil {
                orderedCanonicals.append(canonical)
            }
            optionsByCanonical[canonical] = PropertyKeyOption(
                key: summary.key,
                label: nil,
                count: summary.count,
                isPluginComputed: false
            )
        }
        let pluginSnapshot = store.pathMetadata.pluginPropertySnapshot()
        for descriptor in store.pluginHost.computedPropertyDescriptors {
            let canonical = WorkspaceSearchIndex.canonicalPropertyKey(descriptor.key)
            let count = pluginSnapshot.values.reduce(into: 0) { acc, fields in
                if fields[canonical] != nil { acc += 1 }
            }
            if optionsByCanonical[canonical] == nil {
                orderedCanonicals.append(canonical)
            }
            optionsByCanonical[canonical] = PropertyKeyOption(
                key: descriptor.key,
                label: descriptor.label,
                count: count,
                isPluginComputed: true
            )
        }
        return orderedCanonicals.compactMap { optionsByCanonical[$0] }
    }

    private var filteredKeys: [PropertyKeyOption] {
        Self.filterPropertyKeyOptions(allKeyOptions, matching: searchText)
    }

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var exactExistingKey: String? {
        guard !trimmedQuery.isEmpty else { return nil }
        return allKeyOptions.first { $0.key.caseInsensitiveCompare(trimmedQuery) == .orderedSame }?.key
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("Search or enter property", text: $searchText)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.next)
                        .onSubmit {
                            guard !trimmedQuery.isEmpty else { return }
                            onSubmitKey?(exactExistingKey ?? trimmedQuery)
                        }
                        .accessibilityIdentifier("property-key-search-field")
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
                .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                .listRowBackground(Color.clear)
            }

            if !trimmedQuery.isEmpty && exactExistingKey == nil {
                Section {
                    NavigationLink(value: FilterBuilderCriterion.new(.property(trimmedQuery))) {
                        Label("Use \"\(trimmedQuery)\"", systemImage: "plus.circle")
                            .foregroundStyle(.primary)
                    }
                    .accessibilityIdentifier("property-key-custom-option")
                }
            }

            Section {
                if filteredKeys.isEmpty {
                    if trimmedQuery.isEmpty {
                        Text("No properties yet — type a key above")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(filteredKeys) { option in
                        NavigationLink(value: FilterBuilderCriterion.new(.property(option.key))) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(option.label ?? option.key)
                                    .foregroundStyle(.primary)
                                if option.isPluginComputed {
                                    Text(option.count > 0 ? "\(option.key) · ^[\(option.count) item](inflect: true)" : option.key)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("^[\(option.count) item](inflect: true)")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityIdentifier("property-key-\(option.key)")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .accessibilityIdentifier("property-key-picker-list")
        .navigationTitle("Properties")
        .navigationBarTitleDisplayMode(.inline)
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
    @State private var state: FilterCriterionEditorState
    @State private var searchText = ""
    @State private var relativePathInput = ""
    @Environment(\.filterPresentation) private var filterPresentation
    @Environment(\.permitsRelativeViewPaths) private var permitsRelativePaths
    @FocusState private var dateWindowDaysFocused: Bool
    @State private var expandedTreeNodeIDs: Set<String> = []
    @State private var showsCustomPathDepth = false
    @State private var customPathDepth = ""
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
        let defaultPropertyMode: PropertyFilterMode
        if case .property(let key) = field {
            if store.pluginHost.computedPropertyDescriptor(forKey: key)?.kind == .boolean {
                defaultPropertyMode = .values
            } else if let explicit = store.propertyRegistry.registeredType(forKey: key) {
                switch explicit {
                case .date, .datetime, .dateRange:
                    defaultPropertyMode = .date
                default:
                    defaultPropertyMode = .values
                }
            } else {
                let sample = store.index.propertyValueSummaries(forKey: key).first?.value
                let inferred = store.propertyRegistry.resolvedType(forKey: key, sampleRawValue: sample)
                switch inferred {
                case .date, .datetime, .dateRange:
                    defaultPropertyMode = .date
                default:
                    defaultPropertyMode = Self.inferredPropertyMode(forKey: key, in: store.index)
                }
            }
        } else {
            defaultPropertyMode = .values
        }
        _state = State(initialValue: FilterCriterionEditorState(
            existingRuleID: existingRuleID,
            field: field,
            initialRule: initialRule,
            defaultPropertyMode: defaultPropertyMode
        ))
    }

    static func inferredPropertyMode(forKey key: String, in index: WorkspaceIndex) -> PropertyFilterMode {
        let summaries = index.propertyValueSummaries(forKey: key)
        guard !summaries.isEmpty else { return .values }
        let allDates = summaries.allSatisfy { NoteDocument.parseFlexibleDate($0.value) != nil }
        return allDates ? .date : .values
    }

    private var hasRuleInFilter: Bool {
        filter.children.contains { node in
            if case .rule(let r) = node { return r.id == state.ruleID }
            return false
        }
    }

    private var englishPreview: String? {
        state.builtRule.map { ViewRuleFormatter.englishPhrase(for: $0, roster: store.roster) }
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
                        .tint(Color.spitiAccent)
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
        .onChange(of: state) { _, _ in syncToFilter() }
    }

    private func syncToFilter() {
        if state.isWaitingForRelativeAmount { return }
        if let updated = state.builtRule {
            if let idx = filter.children.firstIndex(where: {
                if case .rule(let r) = $0 { return r.id == state.ruleID }
                return false
            }) {
                filter.children[idx] = .rule(updated)
            } else {
                filter.children.append(.rule(updated))
            }
        } else {
            filter.children.removeAll { node in
                if case .rule(let r) = node { return r.id == state.ruleID }
                return false
            }
        }
        onFilterChanged?()
    }

    private func removeThisRule() {
        filter.children.removeAll { node in
            if case .rule(let r) = node { return r.id == state.ruleID }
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

                if permitsRelativePaths {
                    HStack {
                        TextField("Relative path (e.g. ./work)", text: $relativePathInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("criterion-relative-path")
                            .onSubmit(addRelativePath)
                        Button("Add", action: addRelativePath)
                            .disabled(!WorkspacePath.isRelativeFilterPath(relativePathInput))
                    }
                    ForEach(state.selectedValues.filter(WorkspacePath.isRelativeFilterPath).sorted(), id: \.self) { path in
                        Button(role: .destructive) {
                            state.selectedValues.remove(path)
                        } label: {
                            Label(path, systemImage: "minus.circle")
                        }
                        .accessibilityLabel("Remove path \(path)")
                    }
                }


                Toggle("Exclude", isOn: $state.isNegated)
                    .toggleStyle(.switch)
                    .accessibilityIdentifier("criterion-negate-toggle")

                if let preview = englishPreview {
                    HStack(spacing: 8) {
                        Text(preview)
                            .font(.footnote)
                            .foregroundStyle(state.isNegated ? Color.red : Color.secondary)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                            .accessibilityIdentifier("criterion-english-preview")
                        Spacer(minLength: 4)
                        Button("Clear") {
                            state.presenceOp = nil
                            state.selectedValues.removeAll()
                            state.maxPathDepth = nil
                        }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("criterion-path-clear")
                        pathDepthMenu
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
                    selectedFilterPaths: state.selectedValues,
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
        .alert("Maximum Depth", isPresented: $showsCustomPathDepth) {
            TextField("Levels", text: $customPathDepth)
                .keyboardType(.numberPad)
            Button("Apply") {
                if let depth = Int32(customPathDepth), depth > 0 {
                    state.maxPathDepth = depth
                }
            }
            .disabled(Int32(customPathDepth).map { $0 > 0 } != true)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter how many levels below the selected paths to match.")
        }
        .onAppear {
            if expandedTreeNodeIDs.isEmpty && !state.selectedValues.isEmpty {
                expandedTreeNodeIDs = WorkspaceSidebarTree.ancestorIDs(
                    forFilterPaths: state.selectedValues,
                    in: store.sidebarTree
                )
            }
        }
    }

    private func addRelativePath() {
        let path = relativePathInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard WorkspacePath.isRelativeFilterPath(path) else { return }
        state.selectedValues.insert(path)
        relativePathInput = ""
    }

    private var pathDepthMenu: some View {
        Menu {
            Picker("Match Depth", selection: $state.maxPathDepth) {
                Text("All Levels").tag(nil as Int32?)
                Text("Immediate Children").tag(Int32(1) as Int32?)
                if let depth = state.maxPathDepth, depth > 1 {
                    Text("Up to \(depth) Levels").tag(depth as Int32?)
                }
            }
            Button("Set Maximum Depth…") {
                customPathDepth = String(state.maxPathDepth ?? 2)
                showsCustomPathDepth = true
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .frame(minWidth: 44, minHeight: 44)
        }
        .foregroundStyle(.secondary)
        .accessibilityLabel("Path Options")
        .accessibilityValue(state.maxPathDepth.map {
            $0 == 1 ? "Immediate Children" : "Up to \($0) Levels"
        } ?? "All Levels")
        .accessibilityIdentifier("criterion-path-options")
    }

    private func togglePathSelection(_ canonicalPath: String) {
        state.presenceOp = nil
        let normalizedTarget = QuickOpenPathFormatting.normalizedFilterPath(canonicalPath)
        if let existing = state.selectedValues.first(where: {
            QuickOpenPathFormatting.normalizedFilterPath($0) == normalizedTarget
        }) {
            state.selectedValues.remove(existing)
            if state.selectedValues.isEmpty { state.maxPathDepth = nil }
        } else {
            state.selectedValues.insert(canonicalPath)
        }
    }

    // MARK: - Standard List-Based Criteria

    private var computedPropertyDescriptor: PluginComputedPropertyDescriptor? {
        guard case .property(let key) = field else { return nil }
        return store.pluginHost.computedPropertyDescriptor(forKey: key)
    }

    private var isBooleanComputedProperty: Bool {
        computedPropertyDescriptor?.kind == .boolean
    }

    private var isPropertyField: Bool {
        if case .property = field { return true }
        return false
    }

    private var resolvedPropertyType: PropertyType? {
        guard case .property(let key) = field else { return nil }
        if isBooleanComputedProperty { return .boolean }
        let sample = store.index.propertyValueSummaries(forKey: key).first?.value
        return store.propertyRegistry.resolvedType(forKey: key, sampleRawValue: sample)
    }

    private var inlineSearchPrompt: String {
        switch field {
        case .tags: return "Search tags"
        case .property:
            if resolvedPropertyType == .entityMember { return "Search people" }
            return "Search or enter value"
        default: return "Search"
        }
    }

    private var standardListBody: some View {
        List {
            if isPropertyField && !isBooleanComputedProperty && resolvedPropertyType != .entityMember && resolvedPropertyType != .boolean {
                Section {
                    Picker("Filter as", selection: $state.propertyMode) {
                        ForEach(PropertyFilterMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityLabel("Property filter type")
                    .accessibilityIdentifier("criterion-property-mode-picker")
                }
            }

            if field == .tags || (isPropertyField && !isBooleanComputedProperty && resolvedPropertyType != .boolean && state.propertyMode == .values) {
                Section {
                    inlineSearchBar(
                        prompt: inlineSearchPrompt,
                        onSubmit: isPropertyField ? { submitTypedPropertyValue() } : nil
                    )
                        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                        .listRowBackground(Color.clear)
                }
            }

            if !state.usesDateEditor {
                if let currentPresence = state.presenceOp {
                    Section {
                        Picker(
                            "Match",
                            selection: Binding(
                                get: { currentPresence },
                                set: { state.presenceOp = $0 }
                            )
                        ) {
                            Text("Is set").tag(FilterOperator.exists)
                            Text("Is empty").tag(FilterOperator.isEmpty)
                        }
                        .accessibilityIdentifier("criterion-presence-picker")
                    } footer: {
                        if let preview = englishPreview {
                            Text(preview)
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("criterion-english-preview")
                        }
                    }
                } else if state.showsExcludeSwitch {
                    Section {
                        Toggle("Exclude", isOn: $state.isNegated)
                            .toggleStyle(.switch)
                            .accessibilityIdentifier("criterion-negate-toggle")
                    } footer: {
                        if let preview = englishPreview {
                            Text(preview)
                                .foregroundStyle(state.isNegated ? Color.red : Color.secondary)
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

    private func inlineSearchBar(prompt: String, onSubmit: (() -> Void)? = nil) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $searchText)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit {
                    onSubmit?()
                }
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
        case .mentions:
            mentionsPickerSection
        case .type:
            typePickerSection
        case .status:
            statusPickerSection
        case .path:
            EmptyView()
        case .text:
            textPickerSection
        case .property(let key):
            if state.propertyMode == .date {
                datePickerSection
            } else if resolvedPropertyType == .entityMember {
                memberPropertyPickerSection(forKey: key)
            } else {
                propertyPickerSection(forKey: key)
            }
        case .presence:
            EmptyView()
        case .createdAt, .updatedAt, .lastPresence:
            datePickerSection
        }
    }

    // MARK: - Tags

    static func filterTags(
        _ tags: [WorkspaceTagSummary],
        matching rawQuery: String
    ) -> [WorkspaceTagSummary] {
        let trimmed = rawQuery.trimmingCharacters(in: CharacterSet(charactersIn: "# \t\n"))
        guard !trimmed.isEmpty else { return tags }
        let foldedQuery = trimmed.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let typoQuery = TypoQuery(trimmed)
        return tags
            .compactMap { summary -> (summary: WorkspaceTagSummary, score: Int)? in
                let foldedTag = summary.tag.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                if let match = QuickOpenFuzzyMatcher.match(query: foldedQuery, candidate: foldedTag) {
                    return (summary, match.score)
                }
                if typoQuery?.matches(summary.tag) == true {
                    return (summary, Int.min / 2)
                }
                return nil
            }
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                if lhs.summary.count != rhs.summary.count { return lhs.summary.count > rhs.summary.count }
                return lhs.summary.tag.localizedCaseInsensitiveCompare(rhs.summary.tag) == .orderedAscending
            }
            .map(\.summary)
    }

    private var filteredTags: [WorkspaceTagSummary] {
        Self.filterTags(store.index.allTags, matching: searchText)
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

    // MARK: - Entity: Member Property

    private func memberPropertyPickerSection(forKey key: String) -> some View {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let members = (store.roster?.choices ?? []).filter { member in
            trimmed.isEmpty || member.name.lowercased().contains(trimmed)
        }
        return Group {
            Section {
                if trimmed.isEmpty || "current user".contains(trimmed) || "me".contains(trimmed) {
                    optionSwitch(
                        title: "Current user",
                        token: ViewAssigneeToken.currentUser,
                        leadingIcon: "person.fill"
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
                    .accessibilityIdentifier("criterion-member-\(member.name)")
                }
            }
            Section {
                presenceSwitch(title: "Any person", op: .exists, leadingIcon: "person.fill.checkmark")
                presenceSwitch(title: "Empty", op: .isEmpty, leadingIcon: "person.slash")
            }
        }
    }

    // MARK: - Mentions

    private var mentionsPickerSection: some View {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let members = (store.roster?.choices ?? []).filter { member in
            trimmed.isEmpty || member.name.lowercased().contains(trimmed)
        }
        return Section {
            if trimmed.isEmpty || "current user".contains(trimmed) || "me".contains(trimmed) {
                optionSwitch(
                    title: "Current user",
                    token: ViewAssigneeToken.currentUser,
                    leadingIcon: "person.fill"
                )
            }
            if trimmed.isEmpty || "any mention".contains(trimmed) {
                presenceSwitch(
                    title: "Any mention",
                    op: .exists,
                    leadingIcon: "at"
                )
            }
            if trimmed.isEmpty || "no mentions".contains(trimmed) {
                presenceSwitch(
                    title: "No mentions",
                    op: .isEmpty,
                    leadingIcon: "at.badge.minus"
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
                .accessibilityIdentifier("criterion-mention-member-\(member.name)")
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
            if filterPresentation == .notes || filterPresentation == .kanban {
                let template = NoteDocument.DocumentKind.template
                optionSwitch(title: "Templates", token: template.rawValue, leadingIcon: template.defaultSystemIcon)
            }
        }
    }

    // MARK: - Todo Status

    private var statusPickerSection: some View {
        Section {
            optionSwitch(title: "Open", token: "open", leadingIcon: "circle")
            optionSwitch(title: "Done", token: "done", leadingIcon: "checkmark.circle.fill")
        }
    }

    // MARK: - Property Values

    static func filterPropertyValues(
        _ values: [WorkspacePropertyValueSummary],
        matching rawQuery: String
    ) -> [WorkspacePropertyValueSummary] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return values }
        let foldedQuery = trimmed.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let typoQuery = TypoQuery(trimmed)
        return values
            .compactMap { summary -> (summary: WorkspacePropertyValueSummary, score: Int)? in
                let foldedValue = summary.value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                if let match = QuickOpenFuzzyMatcher.match(query: foldedQuery, candidate: foldedValue) {
                    return (summary, match.score)
                }
                if typoQuery?.matches(summary.value) == true {
                    return (summary, Int.min / 2)
                }
                return nil
            }
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                if lhs.summary.count != rhs.summary.count { return lhs.summary.count > rhs.summary.count }
                return lhs.summary.value.localizedCaseInsensitiveCompare(rhs.summary.value) == .orderedAscending
            }
            .map(\.summary)
    }

    private func propertySelection(for value: String) -> Binding<Bool> {
        Binding(
            get: {
                state.selectedValues.contains { $0.caseInsensitiveCompare(value) == .orderedSame }
            },
            set: { isSelected in
                state.presenceOp = nil
                if isSelected {
                    if !state.selectedValues.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame }) {
                        state.selectedValues.insert(value)
                    }
                } else {
                    state.selectedValues = state.selectedValues.filter {
                        $0.caseInsensitiveCompare(value) != .orderedSame
                    }
                }
            }
        )
    }

    private func submitTypedPropertyValue() {
        guard case .property(let key) = field else { return }
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let existing = store.index.propertyValueSummaries(forKey: key)
        let resolved = existing.first { $0.value.caseInsensitiveCompare(trimmed) == .orderedSame }?.value ?? trimmed
        state.presenceOp = nil
        if !state.selectedValues.contains(where: { $0.caseInsensitiveCompare(resolved) == .orderedSame }) {
            state.selectedValues.insert(resolved)
        }
        searchText = ""
    }

    @ViewBuilder
    private func propertyPickerSection(forKey key: String) -> some View {
        let allValues: [WorkspacePropertyValueSummary] = {
            if isBooleanComputedProperty {
                let canonical = PropertySchema.normalizeKey(key)
                let snapshot = store.pathMetadata.pluginPropertySnapshot()
                var counts: [String: Int] = ["true": 0, "false": 0]
                for fields in snapshot.values {
                    if let val = fields[canonical]?.lowercased() {
                        counts[val, default: 0] += 1
                    }
                }
                return [
                    WorkspacePropertyValueSummary(value: "true", count: counts["true"] ?? 0),
                    WorkspacePropertyValueSummary(value: "false", count: counts["false"] ?? 0),
                ]
            }
            if resolvedPropertyType == .boolean {
                let summaries = store.index.propertyValueSummaries(forKey: key)
                let trueCount = summaries.first { $0.value.lowercased() == "true" }?.count ?? 0
                let falseCount = summaries.first { $0.value.lowercased() == "false" }?.count ?? 0
                return [
                    WorkspacePropertyValueSummary(value: "true", count: trueCount),
                    WorkspacePropertyValueSummary(value: "false", count: falseCount),
                ]
            }
            return store.index.propertyValueSummaries(forKey: key)
        }()
        let filteredExisting = Self.filterPropertyValues(allValues, matching: searchText)
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let existingLower = Set(allValues.map { $0.value.lowercased() })
        let customSelected = state.selectedValues
            .filter { !existingLower.contains($0.lowercased()) }
            .filter { value in
                trimmed.isEmpty || value.localizedCaseInsensitiveContains(trimmed)
            }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        let hasExactMatch = !trimmed.isEmpty && (
            allValues.contains { $0.value.caseInsensitiveCompare(trimmed) == .orderedSame }
            || state.selectedValues.contains { $0.caseInsensitiveCompare(trimmed) == .orderedSame }
        )

        Section {
            if !trimmed.isEmpty && !hasExactMatch {
                Toggle(isOn: propertySelection(for: trimmed)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(trimmed)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("New value")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .accessibilityIdentifier("criterion-property-value-custom")
            }

            ForEach(customSelected, id: \.self) { value in
                Toggle(isOn: propertySelection(for: value)) {
                    Text(value)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .toggleStyle(.switch)
                .accessibilityIdentifier("criterion-property-value-\(value)")
            }

            ForEach(filteredExisting) { summary in
                Toggle(isOn: propertySelection(for: summary.value)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(summary.value)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("^[\(summary.count) item](inflect: true)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .accessibilityIdentifier("criterion-property-value-\(summary.value)")
            }

            if filteredExisting.isEmpty && customSelected.isEmpty && trimmed.isEmpty {
                Text("No values yet — type above to add one")
                    .foregroundStyle(.secondary)
            }
        }

        Section {
            presenceSwitch(title: "Any value", op: .exists, leadingIcon: "checkmark.circle")
            presenceSwitch(title: "No value", op: .isEmpty, leadingIcon: "minus.circle")
        }
    }

    // MARK: - Contains text

    private var textPickerSection: some View {
        Section {
            TextField(
                "Text to match",
                text: Binding(
                    get: { state.singleText },
                    set: { newValue in
                        if !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            state.presenceOp = nil
                        }
                        state.singleText = newValue
                    }
                )
            )
            .autocorrectionDisabled()
            .accessibilityIdentifier("criterion-text-textfield")
        }
    }

    // MARK: - Dates

    private struct DateQuickPreset: Identifiable {
        let id: String
        let title: String
        let op: FilterOperator
        let amount: Int
        let unit: RelativeDateUnit
        let direction: RelativeDateDirection
    }

    private var contextualDatePresets: [DateQuickPreset] {
        switch field {
        case .createdAt, .updatedAt:
            return [
                DateQuickPreset(id: "last24h", title: "Last 24 hours", op: .greaterThanOrEqual, amount: 24, unit: .hours, direction: .ago),
                DateQuickPreset(id: "last7d", title: "Last 7 days", op: .greaterThanOrEqual, amount: 7, unit: .days, direction: .ago),
                DateQuickPreset(id: "last30d", title: "Last 30 days", op: .greaterThanOrEqual, amount: 30, unit: .days, direction: .ago),
            ]
        case .lastPresence:
            return [
                DateQuickPreset(id: "last5m", title: "Last 5 minutes", op: .greaterThanOrEqual, amount: 5, unit: .minutes, direction: .ago),
                DateQuickPreset(id: "last15m", title: "Last 15 minutes", op: .greaterThanOrEqual, amount: 15, unit: .minutes, direction: .ago),
                DateQuickPreset(id: "last1h", title: "Last hour", op: .greaterThanOrEqual, amount: 1, unit: .hours, direction: .ago),
            ]
        default:
            return [
                DateQuickPreset(id: "today", title: "Today", op: .equals, amount: 0, unit: .days, direction: .ago),
                DateQuickPreset(id: "last7d", title: "Last 7 days", op: .greaterThanOrEqual, amount: 7, unit: .days, direction: .ago),
                DateQuickPreset(id: "next7d", title: "Next 7 days", op: .lessThanOrEqual, amount: 7, unit: .days, direction: .fromNow),
            ]
        }
    }

    private var dateConditionSelection: Binding<FilterOperator> {
        Binding(
            get: { state.presenceOp ?? state.dateComparisonOp },
            set: { newOp in
                if newOp == .exists || newOp == .isEmpty {
                    state.presenceOp = newOp
                } else {
                    state.presenceOp = nil
                    state.dateComparisonOp = newOp
                }
                state.isDateExpressionActive = true
            }
        )
    }

    private var datePickerSection: some View {
        Group {
            Section {
                Picker("Condition", selection: dateConditionSelection) {
                    Text("After").tag(FilterOperator.greaterThan)
                    Text("On or after").tag(FilterOperator.greaterThanOrEqual)
                    Text("Before").tag(FilterOperator.lessThan)
                    Text("On or before").tag(FilterOperator.lessThanOrEqual)
                    Text("On").tag(FilterOperator.equals)
                    Text("Is set").tag(FilterOperator.exists)
                    Text("Is empty").tag(FilterOperator.isEmpty)
                }
                .accessibilityIdentifier("criterion-date-operator-picker")

                if state.presenceOp == nil {
                    Picker(
                        "Compare to",
                        selection: Binding(
                            get: { state.dateTargetKind },
                            set: { newKind in
                                state.dateTargetKind = newKind
                                state.isDateExpressionActive = true
                            }
                        )
                    ) {
                        ForEach(DateTargetKind.allCases) { kind in
                            Text(kind.label).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("criterion-date-target-picker")

                    if state.dateTargetKind == .relative {
                        HStack {
                            Text("Amount")
                                .accessibilityHidden(true)
                            TextField(
                                "0",
                                text: Binding(
                                    get: { state.relativeAmountText },
                                    set: { newValue in
                                        state.relativeAmountText = newValue
                                        state.isDateExpressionActive = true
                                    }
                                )
                            )
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .focused($dateWindowDaysFocused)
                            .accessibilityLabel("Amount")
                            .accessibilityIdentifier("criterion-date-amount-field")

                            Stepper(
                                "",
                                value: Binding(
                                    get: { state.enteredRelativeAmount ?? 0 },
                                    set: { newValue in
                                        state.relativeAmountText = max(0, newValue).formatted(.number.grouping(.never))
                                        state.isDateExpressionActive = true
                                    }
                                ),
                                in: 0...9999
                            )
                            .labelsHidden()
                            .accessibilityIdentifier("criterion-date-amount-stepper")
                        }

                        Picker(
                            "Unit",
                            selection: Binding(
                                get: { state.relativeUnit },
                                set: { newUnit in
                                    state.relativeUnit = newUnit
                                    state.isDateExpressionActive = true
                                }
                            )
                        ) {
                            ForEach(RelativeDateUnit.allCases) { unit in
                                Text(unit.label(for: state.enteredRelativeAmount ?? 2)).tag(unit)
                            }
                        }
                        .accessibilityIdentifier("criterion-date-unit-picker")

                        Picker(
                            "Direction",
                            selection: Binding(
                                get: { state.relativeDirection },
                                set: { newDir in
                                    state.relativeDirection = newDir
                                    state.isDateExpressionActive = true
                                }
                            )
                        ) {
                            ForEach(RelativeDateDirection.allCases) { dir in
                                Text(dir.label).tag(dir)
                            }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("criterion-date-direction-picker")
                    } else {
                        DatePicker(
                            "Date",
                            selection: Binding(
                                get: { state.absoluteDate },
                                set: { newDate in
                                    state.absoluteDate = newDate
                                    state.isDateExpressionActive = true
                                }
                            ),
                            displayedComponents: .date
                        )
                        .accessibilityIdentifier("criterion-absolute-date-picker")
                    }
                }
            } footer: {
                if state.isWaitingForRelativeAmount {
                    Text("Enter 0 or a positive whole number.")
                } else if let preview = englishPreview {
                    Text(preview)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("criterion-english-preview")
                } else if let candidate = state.candidateDateRule {
                    let preview = ViewRuleFormatter.englishPhrase(for: candidate, roster: store.roster)
                    Button("Apply: \(preview)") {
                        state.isDateExpressionActive = true
                    }
                    .font(.footnote.weight(.medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier("criterion-date-apply-default")
                }
            }

            Section("Quick Fill") {
                ForEach(contextualDatePresets) { preset in
                    let isSelected = state.isDateExpressionActive
                        && state.presenceOp == nil
                        && state.dateTargetKind == .relative
                        && state.dateComparisonOp == preset.op
                        && state.enteredRelativeAmount == preset.amount
                        && state.relativeUnit == preset.unit
                        && state.relativeDirection == preset.direction
                    dateChoice(preset.title, selected: isSelected) {
                        state.presenceOp = nil
                        state.dateTargetKind = .relative
                        state.dateComparisonOp = preset.op
                        state.relativeAmountText = preset.amount.formatted(.number.grouping(.never))
                        state.relativeUnit = preset.unit
                        state.relativeDirection = preset.direction
                        state.isDateExpressionActive = true
                    }
                    .accessibilityIdentifier("criterion-date-preset-\(preset.id)")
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
                        .foregroundStyle(.primary)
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
            get: { state.selectedValues.contains(token) },
            set: { isSelected in
                state.presenceOp = nil
                if isSelected {
                    state.selectedValues.insert(token)
                } else {
                    state.selectedValues.remove(token)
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
        .accessibilityIdentifier("criterion-option-\(token)")
    }

    private func presenceSwitch(title: String, op: FilterOperator, leadingIcon: String) -> some View {
        Toggle(
            isOn: Binding(
                get: { state.presenceOp == op },
                set: { isOn in
                    if isOn {
                        state.selectedValues.removeAll()
                        state.isNegated = false
                        state.presenceOp = op
                    } else if state.presenceOp == op {
                        state.presenceOp = nil
                    }
                }
            )
        ) {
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
        .accessibilityIdentifier("criterion-presence-\(op.rawValue)")
    }
}

struct SaveViewNameSheet: View {
    let onSave: (_ title: String, _ pinToSidebar: Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var pinToSidebar = false

    init(initialTitle: String, onSave: @escaping (_ title: String, _ pinToSidebar: Bool) -> Void) {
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
                    Toggle("Pin to sidebar", isOn: $pinToSidebar)
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("save-view-pin-to-sidebar")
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
                        onSave(trimmedTitle, pinToSidebar)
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

struct NewViewSheet: View {
    let directory: String
    let onCreate: (_ view: WorkspaceView, _ pinToSidebar: Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isTitleFocused: Bool
    @State private var title: String
    @State private var viewAs: ViewPresentation = .notes
    @State private var scopeToDirectory: Bool = true
    @State private var pinToSidebar: Bool = false

    init(
        directory: String,
        initialTitle: String = "",
        onCreate: @escaping (_ view: WorkspaceView, _ pinToSidebar: Bool) -> Void
    ) {
        self.directory = directory
        self.onCreate = onCreate
        _title = State(initialValue: initialTitle)
    }

    private var cleanDirectory: String {
        directory.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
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
                    TextField("Name", text: $title)
                        .focused($isTitleFocused)
                        .accessibilityIdentifier("new-view-title-field")

                    Picker("Layout", selection: $viewAs) {
                        ForEach(ViewPresentation.allCases) { presentation in
                            Label(presentation.label, systemImage: presentation.defaultIcon)
                                .tag(presentation)
                        }
                    }
                    .accessibilityIdentifier("new-view-layout-picker")
                }

                Section {
                    if !cleanDirectory.isEmpty {
                        Toggle("Filter to \(cleanDirectory)", isOn: $scopeToDirectory)
                            .toggleStyle(.switch)
                            .accessibilityIdentifier("new-view-scope-toggle")
                    }
                    Toggle("Pin to sidebar", isOn: $pinToSidebar)
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("new-view-pin-to-sidebar")
                }
            }
            .navigationTitle("New View")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        let view = WorkspaceView.makeNew(
                            title: trimmedTitle,
                            viewAs: viewAs,
                            directory: cleanDirectory,
                            scopeToDirectory: scopeToDirectory
                        )
                        onCreate(view, pinToSidebar)
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.spitiAccent)
                    .disabled(trimmedTitle.isEmpty)
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("new-view-confirm-button")
                }
            }
            .onAppear {
                isTitleFocused = true
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
