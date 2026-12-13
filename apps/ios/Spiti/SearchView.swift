import SwiftUI

struct WorkspaceSearchView: View {
    @ObservedObject var store: WorkspaceStore
    var sync: WorkspaceSyncCoordinator? = nil
    @Binding var query: String
    @Binding var selectedTags: Set<String>
    @Binding var pendingFocus: Bool
    var usesBottomSearchTabPlacement: Bool = false
    let activeScope: WorkspaceScope
    let onSelectPath: (String) -> Void
    let onOpenTreeSheet: (() -> Void)?
    let scopeHeaderTitle: (title: String, isFilenameFallback: Bool)?
    var onSavedViewCreated: ((SavedView) -> Void)? = nil

    @State private var isSearchFieldPresented = false
    @State private var showingFilterSheet = false
    @State private var showingSaveViewSheet = false
    @State private var pendingSaveViewAfterFilterDismiss = false
    @State private var selectedTypePill: SearchTypePill = .all
    @State private var filterGroup = FilterGroup()
    @State private var sort = SavedViewSort.defaultRecent
    @State private var viewAs = SavedViewPresentation.notes
    @State private var todoLayout = TodoViewLayout.nested
    @State private var calendarLayout = CalendarViewLayout.month

    enum SearchTypePill: String, CaseIterable, Identifiable {
        case all
        case notes
        case todos
        case calendar
        case contacts

        var id: String { rawValue }

        var label: String {
            switch self {
            case .all: return "All"
            case .notes: return "Notes"
            case .todos: return "Todos"
            case .calendar: return "Calendar"
            case .contacts: return "Contacts"
            }
        }

        var systemImage: String {
            switch self {
            case .all: return "square.grid.2x2"
            case .notes: return "doc.text"
            case .todos: return "checklist"
            case .calendar: return "calendar"
            case .contacts: return "person.crop.circle"
            }
        }
    }

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator? = nil,
        query: Binding<String>,
        selectedTags: Binding<Set<String>>,
        pendingFocus: Binding<Bool> = .constant(false),
        usesBottomSearchTabPlacement: Bool = false,
        activeScope: WorkspaceScope = .home,
        onSelectPath: @escaping (String) -> Void,
        onOpenTreeSheet: (() -> Void)? = nil,
        scopeHeaderTitle: (title: String, isFilenameFallback: Bool)? = nil,
        onSavedViewCreated: ((SavedView) -> Void)? = nil
    ) {
        self.store = store
        self.sync = sync
        self._query = query
        self._selectedTags = selectedTags
        self._pendingFocus = pendingFocus
        self.usesBottomSearchTabPlacement = usesBottomSearchTabPlacement
        self.activeScope = activeScope
        self.onSelectPath = onSelectPath
        self.onOpenTreeSheet = onOpenTreeSheet
        self.scopeHeaderTitle = scopeHeaderTitle
        self.onSavedViewCreated = onSavedViewCreated
    }

    private func composedFilterGroup(includingTextQuery textQuery: String? = nil) -> FilterGroup {
        var extraRules: [FilterNode] = []

        if !selectedTags.isEmpty {
            let existingTagIndex = filterGroup.match == .all
                ? filterGroup.children.firstIndex(where: {
                    if case .rule(let r) = $0, r.field == .tags, r.op == .inList { return true }
                    return false
                })
                : nil
            if existingTagIndex == nil {
                extraRules.append(.rule(FilterRule(id: "__quick_tags__", field: .tags, op: .inList, value: .stringList(selectedTags.sorted()))))
            }
        }

        let hasExplicitTypeRule = filterGroup.match == .all && filterGroup.children.contains {
            if case .rule(let r) = $0, r.field == .type { return true }
            return false
        }
        if !hasExplicitTypeRule {
            switch selectedTypePill {
            case .all:
                break
            case .notes:
                extraRules.append(.rule(FilterRule(id: "__pill_type__", field: .type, op: .equals, value: .string("note"))))
            case .todos:
                extraRules.append(.rule(FilterRule(id: "__pill_type__", field: .type, op: .equals, value: .string("todo"))))
            case .calendar:
                extraRules.append(.rule(FilterRule(id: "__pill_type__", field: .type, op: .equals, value: .string("calendar"))))
            case .contacts:
                extraRules.append(.rule(FilterRule(id: "__pill_type__", field: .type, op: .equals, value: .string("contact"))))
            }
        }

        if !activeScope.isHome {
            extraRules.append(.rule(FilterRule(id: "__active_scope__", field: .path, op: .startsWith, value: .string(activeScope.companionDirectory))))
        }

        if let textQuery {
            let trimmed = textQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                extraRules.append(.rule(FilterRule(field: .text, op: .contains, value: .string(trimmed))))
            }
        }

        var baseGroup = filterGroup
        // Merge selectedTags into existing top-level tags inList rule when baseGroup is .all
        if baseGroup.match == .all, !selectedTags.isEmpty,
           let idx = baseGroup.children.firstIndex(where: {
               if case .rule(let r) = $0, r.field == .tags, r.op == .inList { return true }
               return false
           }),
           case .rule(var existingRule) = baseGroup.children[idx] {
            let merged = Set(existingRule.value.listValue).union(selectedTags).sorted()
            existingRule.value = .stringList(merged)
            baseGroup.children[idx] = .rule(existingRule)
        }

        guard !extraRules.isEmpty else { return baseGroup }
        if baseGroup.match == .all {
            return FilterGroup(id: baseGroup.id, match: .all, children: baseGroup.children + extraRules)
        }
        // Preserve OR semantics: wrap the OR group inside an outer AND group with extraRules.
        return FilterGroup(id: "__wrapped_search__", match: .all, children: [.group(baseGroup)] + extraRules)
    }

    private var effectiveFilterGroup: FilterGroup {
        composedFilterGroup()
    }

    private var effectivePresentation: SavedViewPresentation {
        viewAs
    }

    private var hasActiveFilter: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !selectedTags.isEmpty
            || selectedTypePill != .all
            || !filterGroup.isEmpty
    }

    private var activeAdvancedRuleCount: Int {
        filterGroup.ruleCount
    }

    var body: some View {
        let _ = store.revisionTick
        let index = store.index
        let scopedTags = index.tags(in: activeScope)
        let sortedSelectedTags = selectedTags.sorted()
        let previewView = SavedView(
            id: "__search_preview__",
            title: "Search",
            filter: effectiveFilterGroup,
            sort: sort,
            viewAs: effectivePresentation,
            todoLayout: todoLayout,
            calendarLayout: calendarLayout
        )
        let evaluation = hasActiveFilter
            ? store.evaluateSavedView(previewView, extraSearchText: query)
            : .empty

        List {
            // Tier 1: Casual quick type pills (zero operators visible)
            Section {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(SearchTypePill.allCases) { pill in
                            let isSelected = selectedTypePill == pill
                            Button {
                                selectedTypePill = pill
                                switch pill {
                                case .todos: viewAs = .todos
                                case .calendar: viewAs = .calendar
                                case .contacts: viewAs = .contacts
                                case .all, .notes: viewAs = .notes
                                }
                            } label: {
                                Label(pill.label, systemImage: pill.systemImage)
                                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(
                                        isSelected ? Color.spitiAccent.opacity(0.18) : Color(.secondarySystemGroupedBackground),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(isSelected ? Color.spitiAccent : .primary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("search-type-pill-\(pill.rawValue)")
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                .listRowBackground(Color.clear)
            }

            if !sortedSelectedTags.isEmpty || activeAdvancedRuleCount > 0 {
                Section {
                    EmptyView()
                } header: {
                    TagFlowLayout(spacing: 8) {
                        ForEach(sortedSelectedTags, id: \.self) { tag in
                            ActiveFilterChip(
                                title: "#\(tag)",
                                accessibilityID: "search-active-tag-\(tag)",
                                tint: HashtagColor.solidColor(for: tag)
                            ) {
                                selectedTags.remove(tag)
                            }
                        }
                        if activeAdvancedRuleCount > 0 {
                            ActiveFilterChip(
                                title: "\(activeAdvancedRuleCount) \(activeAdvancedRuleCount == 1 ? "filter" : "filters")",
                                accessibilityID: "search-active-rules-chip",
                                tint: HighContrastTint.accent
                            ) {
                                filterGroup = FilterGroup()
                            }
                        }
                        Button {
                            selectedTags.removeAll()
                            filterGroup = FilterGroup()
                            selectedTypePill = .all
                            viewAs = .notes
                        } label: {
                            Text("Clear")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(HighContrastTint.accent)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Clear all filters")
                        .accessibilityIdentifier("search-active-clear")
                    }
                    .textCase(nil)
                    .padding(.vertical, 2)
                }
            }

            if hasActiveFilter {
                resultsSection(evaluation: evaluation, sortedSelectedTags: sortedSelectedTags)
            } else {
                if !scopedTags.isEmpty {
                    Section {
                        TagFlowLayout(spacing: 8) {
                            ForEach(scopedTags.prefix(12)) { tagSummary in
                                Button {
                                    selectedTags.insert(tagSummary.tag)
                                } label: {
                                    Text(tagSummary.display)
                                        .font(.subheadline)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(HashtagColor.solidColor(for: tagSummary.tag).opacity(0.14), in: Capsule())
                                        .foregroundStyle(HashtagColor.color(for: tagSummary.tag))
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("search-quick-tag-\(tagSummary.tag)")
                            }
                        }
                        .padding(.vertical, 4)
                    } header: {
                        Text("Tags")
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                }

                Section {
                    ForEach(index.recentItems(limit: 12, scope: activeScope)) { entry in
                        Button {
                            onSelectPath(entry.path)
                        } label: {
                            WorkspaceEntryRow(entry: entry)
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Recent")
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            }
        }
        .id(activeScope.rootPath)
        .listStyle(.insetGrouped)
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(onOpenTreeSheet != nil ? .large : .automatic)
        .modifier(SearchTitleAndFieldModifier(
            query: $query,
            isSearchFieldPresented: $isSearchFieldPresented,
            usesBottomSearchTabPlacement: usesBottomSearchTabPlacement
        ))
        .toolbar {
            if let onOpenTreeSheet {
                ToolbarItem(placement: .topBarLeading) {
                    WorkspaceSidebarDrawerButton(action: onOpenTreeSheet)
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if hasActiveFilter {
                    Button {
                        showingSaveViewSheet = true
                    } label: {
                        Label("Save View", systemImage: "pin")
                    }
                    .accessibilityIdentifier("search-save-view-button")
                }

                Button {
                    showingFilterSheet = true
                } label: {
                    Label(
                        "Filter",
                        systemImage: (selectedTags.isEmpty && activeAdvancedRuleCount == 0)
                            ? "line.3.horizontal.decrease.circle"
                            : "line.3.horizontal.decrease.circle.fill"
                    )
                }
                .tint((selectedTags.isEmpty && activeAdvancedRuleCount == 0) ? nil : HighContrastTint.accent)
                .accessibilityValue(activeAdvancedRuleCount == 0 ? "None" : "\(activeAdvancedRuleCount) active")
                .accessibilityIdentifier("search-filter-button")
            }
        }
        .sheet(isPresented: $showingFilterSheet, onDismiss: {
            if pendingSaveViewAfterFilterDismiss {
                pendingSaveViewAfterFilterDismiss = false
                showingSaveViewSheet = true
            }
        }) {
            SavedViewFilterSheet(
                store: store,
                filter: $filterGroup,
                sort: $sort,
                viewAs: $viewAs,
                todoLayout: $todoLayout,
                calendarLayout: $calendarLayout,
                onSaveAsView: {
                    pendingSaveViewAfterFilterDismiss = true
                }
            )
        }
        .sheet(isPresented: $showingSaveViewSheet) {
            let finalGroup = composedFilterGroup(includingTextQuery: query)
            SaveViewSheet(
                filter: finalGroup,
                sort: sort,
                viewAs: effectivePresentation,
                todoLayout: todoLayout,
                calendarLayout: calendarLayout
            ) { title, pinForEverybody, pinForMe, showCount, showUnread, savedTodoLayout, savedCalendarLayout in
                var createdView: SavedView?
                if pinForEverybody {
                    let view = SavedView(
                        title: title,
                        scope: .household,
                        isPinned: true,
                        filter: finalGroup,
                        sort: sort,
                        viewAs: effectivePresentation,
                        todoLayout: savedTodoLayout,
                        calendarLayout: savedCalendarLayout,
                        showMatchingCount: showCount,
                        showUnreadIndicator: showUnread
                    )
                    if let sync {
                        try? sync.upsertHouseholdSavedView(view)
                    } else {
                        var existing = store.householdSavedViews
                        existing.append(view)
                        try? store.saveHouseholdViews(existing)
                    }
                    createdView = view
                }
                if pinForMe {
                    let view = SavedView(
                        title: title,
                        scope: .personal,
                        isPinned: true,
                        filter: finalGroup,
                        sort: sort,
                        viewAs: effectivePresentation,
                        todoLayout: savedTodoLayout,
                        calendarLayout: savedCalendarLayout,
                        showMatchingCount: showCount,
                        showUnreadIndicator: showUnread
                    )
                    store.upsertPersonalSavedView(view)
                    if createdView == nil { createdView = view }
                }
                if let createdView {
                    onSavedViewCreated?(createdView)
                }
            }
        }
        .onAppear {
            if pendingFocus {
                pendingFocus = false
                isSearchFieldPresented = true
            }
        }
        .onChange(of: pendingFocus) { _, shouldFocus in
            if shouldFocus {
                pendingFocus = false
                isSearchFieldPresented = true
            }
        }
    }

    @ViewBuilder
    private func resultsSection(evaluation: SavedViewEvaluationResult, sortedSelectedTags: [String]) -> some View {
        Section {
            if evaluation.matchingCount == 0 {
                let tagPrefix = sortedSelectedTags.map { "#\($0)" }.joined(separator: " ")
                let searchSummary = [tagPrefix, query]
                    .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                    .joined(separator: " ")
                ContentUnavailableView.search(text: searchSummary)
                    .listRowBackground(Color.clear)
            } else {
                switch effectivePresentation {
                case .todos:
                    ForEach(evaluation.todoGroups) { group in
                        Button {
                            onSelectPath(group.pagePath)
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(group.title)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                    if let first = group.items.first {
                                        Text(first.displayText)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 8)
                                Text("\(group.items.count)")
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("search-result-\(group.pagePath)")
                    }
                case .calendar:
                    ForEach(evaluation.calendarItems) { item in
                        Button {
                            onSelectPath(item.pagePath)
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                    Text(item.kind.badgeLabel)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("search-result-\(item.pagePath)")
                    }
                case .notes, .contacts:
                    ForEach(evaluation.entries) { entry in
                        Button {
                            onSelectPath(entry.path)
                        } label: {
                            WorkspaceEntryRow(entry: entry)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("search-result-\(entry.path)")
                    }
                }
            }
        } header: {
            Text(evaluation.matchingCount == 0 ? "Results" : "Results (\(evaluation.matchingCount))")
                .foregroundStyle(HighContrastTint.secondaryText)
        }
    }
}

struct TagCheckboxRow: View {
    let tagSummary: WorkspaceTagSummary
    let isSelected: Bool
    let accessibilityID: String
    let onToggle: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: onToggle) {
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            checkboxImage
                            Text(tagSummary.display)
                                .font(.body.weight(isSelected ? .semibold : .regular))
                                .foregroundStyle(HashtagColor.color(for: tagSummary.tag))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text("\(tagSummary.count) \(tagSummary.count == 1 ? "item" : "items")")
                            .font(.subheadline)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    HStack(spacing: 12) {
                        checkboxImage
                        Text(tagSummary.display)
                            .font(.body.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(HashtagColor.color(for: tagSummary.tag))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Text("\(tagSummary.count)")
                            .font(.subheadline)
                            .monospacedDigit()
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .fixedSize(horizontal: true, vertical: true)
                    }
                }
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(tagSummary.display)
        .accessibilityValue("\(isSelected ? "Selected" : "Not selected"), \(tagSummary.count) \(tagSummary.count == 1 ? "item" : "items")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(accessibilityID)
    }

    private var checkboxImage: some View {
        Image(systemName: isSelected ? "checkmark.square.fill" : "square")
            .font(.title3)
            .foregroundStyle(isSelected ? HighContrastTint.accent : HighContrastTint.secondaryText)
            .accessibilityHidden(true)
    }
}

struct TagFilterSheet: View {
    let title: String
    let tags: [WorkspaceTagSummary]
    @Binding var selectedTags: Set<String>
    let tagAccessibilityIDPrefix: String
    let clearAccessibilityID: String

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if tags.isEmpty {
                    ContentUnavailableView(
                        "No Tags",
                        systemImage: "tag",
                        description: Text("Add #tags to filter items here.")
                    )
                } else {
                    List {
                        Section {
                            ForEach(tags) { tagSummary in
                                let isSelected = selectedTags.contains(tagSummary.tag)
                                TagCheckboxRow(
                                    tagSummary: tagSummary,
                                    isSelected: isSelected,
                                    accessibilityID: "\(tagAccessibilityIDPrefix)\(tagSummary.tag)"
                                ) {
                                    if isSelected {
                                        selectedTags.remove(tagSummary.tag)
                                    } else {
                                        selectedTags.insert(tagSummary.tag)
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Clear") {
                        selectedTags.removeAll()
                    }
                    .disabled(selectedTags.isEmpty)
                    .accessibilityIdentifier(clearAccessibilityID)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("filter-sheet-done")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

struct ActiveFilterChip: View {
    let title: String
    let accessibilityID: String
    var tint: Color? = nil
    let onRemove: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                onRemove()
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
            }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(tint ?? HighContrastTint.accent))
            .foregroundStyle(Color.white)
        }
        .buttonStyle(.borderless)
        .frame(minHeight: 44)
        .contentShape(Capsule())
        .accessibilityLabel("Remove \(title) filter")
        .accessibilityIdentifier(accessibilityID)
    }
}

private struct SearchTitleAndFieldModifier: ViewModifier {
    @Binding var query: String
    @Binding var isSearchFieldPresented: Bool
    let usesBottomSearchTabPlacement: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if usesBottomSearchTabPlacement {
            content
                .searchable(
                    text: $query,
                    isPresented: $isSearchFieldPresented,
                    placement: .automatic,
                    prompt: "Notes, contacts, or #tags"
                )
        } else {
            content
                .navigationBarTitleDisplayMode(.inline)
                .searchable(
                    text: $query,
                    isPresented: $isSearchFieldPresented,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Notes, contacts, or #tags"
                )
        }
    }
}

struct WorkspaceEntryRow: View {
    let entry: WorkspaceEntrySummary
    var showRelativeDate: Bool = true
    var showsDueBadge: Bool = true
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        leadingIcon
                        Text(entry.title)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if showRelativeDate && entry.updatedAt > .distantPast {
                        Text(Self.relativeTimestamp(for: entry.updatedAt))
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    leadingIcon
                    Text(entry.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if showRelativeDate && entry.updatedAt > .distantPast {
                        Text(Self.relativeTimestamp(for: entry.updatedAt))
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .fixedSize(horizontal: true, vertical: true)
                    }
                }
            }

            if let subtitle = primarySubtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .lineLimit(typeSize >= .xLarge ? nil : 3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if showsDueBadge || !entry.tags.isEmpty || entry.directoryLabel != nil {
                VStack(alignment: .leading, spacing: 4) {
                    if showsDueBadge, let due = entry.dueLabel() {
                        HStack(spacing: 4) {
                            Image(systemName: due.isOverdue ? "exclamationmark.circle.fill" : "calendar")
                            Text(due.text)
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(due.isOverdue ? HighContrastTint.overdueText : (due.isToday ? HighContrastTint.todayText : HighContrastTint.linkText))
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    if let dir = entry.directoryLabel, !entry.isContact {
                        Text(dir)
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !entry.tags.isEmpty {
                        Text(HashtagColor.attributedList(Array(entry.tags.prefix(3))))
                            .font(.caption.weight(.medium))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var leadingIcon: some View {
        if let icon = entry.icon {
            Text(icon).accessibilityHidden(true)
        } else if entry.isContact {
            Image(systemName: "person.crop.circle.fill")
                .font(.subheadline)
                .foregroundStyle(Color(CollaboratorColor.forName(entry.title)))
                .accessibilityHidden(true)
        }
    }

    private var primarySubtitle: String? {
        if entry.isContact {
            let parts = [entry.role, entry.phone, entry.email].compactMap { value -> String? in
                guard let value, !value.isEmpty else { return nil }
                return value
            }
            if !parts.isEmpty {
                return parts.joined(separator: " · ")
            }
        }
        return entry.preview
    }

    static func relativeTimestamp(for date: Date, now: Date = Date()) -> String {
        let interval = now.timeIntervalSince(date)
        if interval < 60 { return "Just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: now)
    }
}

struct TagFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 320
        let itemProposal = ProposedViewSize(width: maxWidth, height: nil)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(itemProposal)
            let width = min(size.width, maxWidth)
            if x > 0 && x + width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        let itemProposal = ProposedViewSize(width: maxWidth, height: nil)
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(itemProposal)
            let width = min(size.width, maxWidth)
            if x > bounds.minX && x + width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                proposal: ProposedViewSize(width: width, height: size.height)
            )
            x += width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
