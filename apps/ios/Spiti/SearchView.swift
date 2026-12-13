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
    @State private var activeCriterionDraft: FilterCriterionDraft?
    @State private var showingSaveViewSheet = false
    @State private var filterGroup = FilterGroup()
    @State private var sort = SavedViewSort.defaultRecent
    @State private var viewAs = SavedViewPresentation.notes
    @State private var notesLayout = NotesViewLayout.list
    @State private var todoLayout = TodoViewLayout.nested
    @State private var calendarLayout = CalendarViewLayout.month
    @State private var dummyShowCount = true
    @State private var dummyShowUnread = false
    @State private var stickyRetention = SavedViewStickyRetention()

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
        if !activeScope.isHome {
            extraRules.append(.rule(FilterRule(id: "__active_scope__", field: .path, op: .startsWith, value: .string(activeScope.companionDirectory))))
        }
        if let textQuery {
            let trimmed = textQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                extraRules.append(.rule(FilterRule(field: .text, op: .contains, value: .string(trimmed))))
            }
        }
        guard !extraRules.isEmpty else { return filterGroup }
        if filterGroup.match == .all {
            return FilterGroup(id: filterGroup.id, match: .all, children: filterGroup.children + extraRules)
        }
        return FilterGroup(id: "__wrapped_search__", match: .all, children: [.group(filterGroup)] + extraRules)
    }

    private var hasActiveSearch: Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !filterGroup.isEmpty
            || viewAs != .notes
            || notesLayout != .list
            || sort != .defaultRecent
    }

    private var englishSummary: String {
        SavedViewRuleFormatter.englishSummary(for: filterGroup, query: query, roster: store.roster)
    }

    var body: some View {
        let _ = store.revisionTick
        let _ = store.recentSearches
        let previewView = SavedView(
            id: "__search_preview__",
            title: "Search",
            filter: composedFilterGroup(),
            sort: sort,
            viewAs: viewAs,
            notesLayout: notesLayout,
            todoLayout: todoLayout,
            calendarLayout: calendarLayout
        )
        let evaluation = hasActiveSearch
            ? store.evaluateSavedView(previewView, extraSearchText: query)
            : .empty
        let retentionKey = SavedViewStickyRetention.ResetKey(
            viewID: "__search_preview__",
            filter: previewView.filter,
            viewAs: viewAs,
            searchQuery: query
        )
        let resolved = stickyRetention.resolved(
            against: evaluation,
            key: retentionKey,
            view: previewView,
            index: store.index
        )

        Group {
            if hasActiveSearch {
                activeResultsBody(resolved: resolved)
            } else {
                recentSearchesList
            }
        }
        .navigationTitle("Search")
        .navigationBarTitleDisplayMode(onOpenTreeSheet != nil ? .large : .inline)
        .modifier(SearchTitleAndFieldModifier(
            query: $query,
            isSearchFieldPresented: $isSearchFieldPresented,
            usesBottomSearchTabPlacement: usesBottomSearchTabPlacement
        ))
        .onSubmit(of: .search) {
            recordCurrentSearchIfMeaningful()
        }
        .toolbar {
            if let onOpenTreeSheet {
                ToolbarItem(placement: .topBarLeading) {
                    WorkspaceSidebarDrawerButton(action: onOpenTreeSheet)
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu {
                    AddFilterMenuContent { field in
                        activeCriterionDraft = .new(for: field)
                    }
                } label: {
                    Label(
                        "Add Filter",
                        systemImage: filterGroup.isEmpty
                            ? "line.3.horizontal.decrease.circle"
                            : "line.3.horizontal.decrease.circle.fill"
                    )
                }
                .accessibilityIdentifier("add-filter-menu-button")

                ViewDisplayToolbarControls(
                    sort: $sort,
                    viewAs: $viewAs,
                    notesLayout: $notesLayout,
                    todoLayout: $todoLayout,
                    calendarLayout: $calendarLayout,
                    showSidebarToggles: false,
                    showMatchingCount: $dummyShowCount,
                    showUnreadIndicator: $dummyShowUnread
                )

                if hasActiveSearch {
                    Button("Save") {
                        recordCurrentSearchIfMeaningful()
                        showingSaveViewSheet = true
                    }
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("search-save-view-button")
                }
            }
        }
        .sheet(item: $activeCriterionDraft) { draft in
            FilterCriterionPickerSheet(
                store: store,
                draft: draft,
                onCommit: { rule in
                    if let idx = draft.existingIndex, idx < filterGroup.children.count {
                        filterGroup.children[idx] = .rule(rule)
                    } else {
                        filterGroup.children.append(.rule(rule))
                    }
                    recordCurrentSearchIfMeaningful()
                },
                onRemove: draft.existingIndex.map { idx in
                    {
                        if idx < filterGroup.children.count {
                            filterGroup.children.remove(at: idx)
                        }
                    }
                }
            )
        }
        .sheet(isPresented: $showingSaveViewSheet) {
            SaveViewNameSheet(
                initialTitle: "",
                englishSummary: englishSummary
            ) { title, pinForEverybody, pinForMe, showCount, showUnread in
                let finalGroup = composedFilterGroup(includingTextQuery: query)
                var createdView: SavedView?
                if pinForEverybody {
                    let view = SavedView(
                        title: title,
                        scope: .household,
                        isPinned: true,
                        filter: finalGroup,
                        sort: sort,
                        viewAs: viewAs,
                        notesLayout: notesLayout,
                        todoLayout: todoLayout,
                        calendarLayout: calendarLayout,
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
                        viewAs: viewAs,
                        notesLayout: notesLayout,
                        todoLayout: todoLayout,
                        calendarLayout: calendarLayout,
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
            absorbIncomingSelectedTags()
            if pendingFocus {
                pendingFocus = false
                isSearchFieldPresented = true
            }
            if hasActiveSearch {
                stickyRetention.sync(with: evaluation, key: retentionKey, index: store.index)
            }
        }
        .onChange(of: retentionKey) { _, nextKey in
            if hasActiveSearch {
                let nextEval = store.evaluateSavedView(previewView, extraSearchText: query)
                stickyRetention.sync(with: nextEval, key: nextKey, index: store.index)
            } else {
                stickyRetention.clear()
            }
        }
        .onChange(of: store.revisionTick) { _, _ in
            if hasActiveSearch {
                let nextEval = store.evaluateSavedView(previewView, extraSearchText: query)
                stickyRetention.sync(with: nextEval, key: retentionKey, index: store.index)
            }
        }
        .onDisappear {
            stickyRetention.clear()
        }
        .onChange(of: selectedTags) { _, _ in
            absorbIncomingSelectedTags()
        }
        .onChange(of: pendingFocus) { _, shouldFocus in
            if shouldFocus {
                pendingFocus = false
                isSearchFieldPresented = true
            }
        }
    }

    private func absorbIncomingSelectedTags() {
        guard !selectedTags.isEmpty else { return }
        let incoming = selectedTags.sorted()
        selectedTags.removeAll()
        if let idx = filterGroup.children.firstIndex(where: {
            if case .rule(let r) = $0, r.field == .tags, r.op == .inList { return true }
            return false
        }), case .rule(var existing) = filterGroup.children[idx] {
            let merged = Set(existing.value.listValue).union(incoming).sorted()
            existing.value = .stringList(merged)
            filterGroup.children[idx] = .rule(existing)
        } else {
            filterGroup.children.append(.rule(FilterRule(field: .tags, op: .inList, value: .stringList(incoming))))
        }
    }

    private func recordCurrentSearchIfMeaningful() {
        let summary = englishSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty else { return }
        let entry = RecentSearchEntry(
            summary: summary,
            query: query,
            filter: filterGroup,
            sort: sort,
            viewAs: viewAs,
            notesLayout: notesLayout,
            todoLayout: todoLayout,
            calendarLayout: calendarLayout
        )
        store.recordRecentSearch(entry)
    }

    @ViewBuilder
    private var recentSearchesList: some View {
        if store.recentSearches.isEmpty {
            ContentUnavailableView("Search", systemImage: "magnifyingglass")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                Section {
                    ForEach(store.recentSearches) { item in
                        Button {
                            query = item.query
                            filterGroup = item.filter
                            sort = item.sort
                            viewAs = item.viewAs
                            notesLayout = item.notesLayout
                            todoLayout = item.todoLayout
                            calendarLayout = item.calendarLayout
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .foregroundStyle(.secondary)
                                    .accessibilityHidden(true)
                                Text(item.summary)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                Spacer()
                            }
                            .frame(minHeight: 40)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                store.deleteRecentSearch(id: item.id)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .accessibilityIdentifier("recent-search-\(item.id)")
                    }
                } header: {
                    HStack {
                        Text("Recent Searches")
                            .foregroundStyle(HighContrastTint.secondaryText)
                        Spacer()
                        Button("Clear") {
                            store.clearRecentSearches()
                        }
                        .font(.footnote)
                        .textCase(nil)
                    }
                }
            }
            .listStyle(.plain)
        }
    }

    @ViewBuilder
    private func activeResultsBody(resolved: SavedViewStickyRetention.Resolved) -> some View {
        if resolved.isEmpty(for: viewAs) {
            List {
                if !filterGroup.isEmpty {
                    Section {
                        ActiveFilterPillsBar(
                            store: store,
                            filter: $filterGroup,
                            onAddCriterion: { field in activeCriterionDraft = .new(for: field) },
                            onEditRule: { idx, rule in activeCriterionDraft = FilterCriterionDraft(existingIndex: idx, rule: rule) }
                        )
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .listRowSeparator(.hidden)
                    }
                }
                ContentUnavailableView.search(text: englishSummary.isEmpty ? query : englishSummary)
                    .listRowSeparator(.hidden)
            }
            .listStyle(.plain)
        } else if viewAs == .notes && notesLayout == .cards {
            ScrollView {
                if !filterGroup.isEmpty {
                    ActiveFilterPillsBar(
                        store: store,
                        filter: $filterGroup,
                        onAddCriterion: { field in activeCriterionDraft = .new(for: field) },
                        onEditRule: { idx, rule in activeCriterionDraft = FilterCriterionDraft(existingIndex: idx, rule: rule) }
                    )
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                }
                NotesCardGridView(
                    entries: resolved.entries,
                    nonMatchingPaths: resolved.nonMatchingEntryPaths
                ) { path in
                    recordCurrentSearchIfMeaningful()
                    onSelectPath(path)
                }
            }
        } else {
            List {
                if !filterGroup.isEmpty {
                    Section {
                        ActiveFilterPillsBar(
                            store: store,
                            filter: $filterGroup,
                            onAddCriterion: { field in activeCriterionDraft = .new(for: field) },
                            onEditRule: { idx, rule in activeCriterionDraft = FilterCriterionDraft(existingIndex: idx, rule: rule) }
                        )
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .listRowSeparator(.hidden)
                    }
                }
                switch viewAs {
                case .todos:
                    ForEach(resolved.todoGroups) { group in
                        let isNonMatching = resolved.nonMatchingTodoGroupPaths.contains(group.pagePath.lowercased())
                        Button {
                            recordCurrentSearchIfMeaningful()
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
                                Text("\(isNonMatching ? 0 : group.items.count)")
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .frame(minHeight: 44)
                            .opacity(isNonMatching ? SavedViewStickyRetention.nonMatchingOpacity : 1.0)
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(isNonMatching ? "No longer matches filter" : "")
                        .accessibilityIdentifier("search-result-\(group.pagePath)")
                    }
                case .calendar:
                    ForEach(resolved.calendarItems) { item in
                        let isNonMatching = resolved.nonMatchingCalendarItemIDs.contains(item.id)
                        Button {
                            recordCurrentSearchIfMeaningful()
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
                            .opacity(isNonMatching ? SavedViewStickyRetention.nonMatchingOpacity : 1.0)
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(isNonMatching ? "No longer matches filter" : "")
                        .accessibilityIdentifier("search-result-\(item.pagePath)")
                    }
                case .notes, .contacts:
                    ForEach(resolved.entries) { entry in
                        let isNonMatching = resolved.nonMatchingEntryPaths.contains(entry.path.lowercased())
                        Button {
                            recordCurrentSearchIfMeaningful()
                            onSelectPath(entry.path)
                        } label: {
                            WorkspaceEntryRow(entry: entry)
                                .opacity(isNonMatching ? SavedViewStickyRetention.nonMatchingOpacity : 1.0)
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(isNonMatching ? "No longer matches filter" : "")
                        .accessibilityIdentifier("search-result-\(entry.path)")
                    }
                }
            }
            .listStyle(.plain)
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
                    .listStyle(.plain)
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
            #if targetEnvironment(macCatalyst)
            content
                .navigationBarTitleDisplayMode(.inline)
                .searchable(
                    text: $query,
                    isPresented: $isSearchFieldPresented,
                    placement: .toolbar,
                    prompt: "Notes, contacts, or #tags"
                )
            #else
            content
                .navigationBarTitleDisplayMode(.inline)
                .searchable(
                    text: $query,
                    isPresented: $isSearchFieldPresented,
                    placement: .automatic,
                    prompt: "Notes, contacts, or #tags"
                )
            #endif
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
