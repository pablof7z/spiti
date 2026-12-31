import SwiftUI
import SpitiDesignSystem
import SpitiCore

struct WorkspaceSearchView: View {
    let store: WorkspaceStore
    var sync: WorkspaceSyncCoordinator? = nil
    @Binding var query: String
    @Binding var selectedTags: Set<String>
    @Binding var pendingFocus: Bool
    let activeScope: WorkspaceScope
    var layoutScope: WorkspaceLayoutScope = .fullVault
    var layoutName: String = "Default"
    let onSelectPath: (String) -> Void
    let onOpenTreeSheet: (() -> Void)?
    let scopeHeaderTitle: (title: String, isFilenameFallback: Bool)?
    var onViewCreated: ((WorkspaceView) -> Void)? = nil

    @State private var isSearchFieldPresented = false
    @State private var showingFilterPopover = false
    @State private var compactFilterEditor: CompactFilterEditor?
    @State private var showingSaveViewSheet = false
    @State private var showingCustomSortLimitAlert = false
    @State private var filterGroup = FilterGroup()
    @State private var sort = SortSpec.defaultRecent
    @State private var viewAs = ViewPresentation.notes
    @State private var notesLayout = NotesViewLayout.list
    @State private var todoLayout = TodoViewLayout.nested
    @State private var calendarLayout = CalendarViewLayout.month
    @State private var kanbanConfig = KanbanBoardConfig.fizzyDefaults
    @State private var showingKanbanColumnsEditor = false
    @State private var kanbanEditorInitialSelection: KanbanEditorSelection? = nil
    @State private var kanbanAlertTitle = ""
    @State private var kanbanAlertMessage: String?
    @State private var stickyRetention = ViewStickyRetention()
    @State private var liveSignalRevision: UInt64 = 0
    @State private var saveErrorMessage: String?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.isActiveWorkspacePane) private var isActiveWorkspacePane
    @Environment(\.activeWorkspaceLayoutID) private var activeWorkspaceLayoutID

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator? = nil,
        query: Binding<String>,
        selectedTags: Binding<Set<String>>,
        pendingFocus: Binding<Bool> = .constant(false),
        activeScope: WorkspaceScope = .home,
        layoutScope: WorkspaceLayoutScope = .fullVault,
        layoutName: String = "Default",
        onSelectPath: @escaping (String) -> Void,
        onOpenTreeSheet: (() -> Void)? = nil,
        scopeHeaderTitle: (title: String, isFilenameFallback: Bool)? = nil,
        onViewCreated: ((WorkspaceView) -> Void)? = nil
    ) {
        self.store = store
        self.sync = sync
        self._query = query
        self._selectedTags = selectedTags
        self._pendingFocus = pendingFocus
        self.activeScope = activeScope
        self.layoutScope = layoutScope
        self.layoutName = layoutName
        self.onSelectPath = onSelectPath
        self.onOpenTreeSheet = onOpenTreeSheet
        self.scopeHeaderTitle = scopeHeaderTitle
        self.onViewCreated = onViewCreated
    }

    private func composedFilterGroup(includingTextQuery textQuery: String? = nil) -> FilterGroup {
        var extraRules: [FilterNode] = []
        if !activeScope.isHome {
            let scopeDir = store.pathCatalog.companionDirectory(forStorage: activeScope.rootPath)
            extraRules.append(.rule(FilterRule(id: "__active_scope__", field: .path, op: .startsWith, value: .string(scopeDir))))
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
            || todoLayout != .nested
            || calendarLayout != .month
            || sort != .defaultRecent
    }

    private var englishSummary: String {
        ViewRuleFormatter.englishSummary(for: filterGroup, query: query, roster: store.roster)
    }

    var body: some View {
        let _ = store.revisionTick
        let _ = store.recentSearches
        let _ = liveSignalRevision
        let previewView = WorkspaceView(
            id: "__search_preview__",
            title: "Search",
            filter: composedFilterGroup(),
            sort: sort,
            viewAs: viewAs,
            notesLayout: notesLayout,
            todoLayout: todoLayout,
            calendarLayout: calendarLayout,
            kanbanConfig: viewAs == .kanban ? kanbanConfig : nil
        )
        let retentionKey = ViewStickyRetention.ResetKey(
            viewID: "__search_preview__",
            filter: previewView.filter,
            viewAs: viewAs,
            searchQuery: query,
            kanbanConfig: viewAs == .kanban ? kanbanConfig : nil,
            layoutScope: layoutScope
        )
        let rawEvaluation = hasActiveSearch
            ? store.evaluateView(
                previewView,
                extraSearchText: query,
                stickyRetention: stickyRetention.input(for: retentionKey)
            )
            : .empty
        let evaluation: ViewEvaluationResult = {
            guard hasActiveSearch, !layoutScope.isFullVault else {
                return rawEvaluation
            }
            let strictOnly = true
            let orderedEntries = layoutScope.applySearchOrdering(
                rawEvaluation.entries,
                pathOf: \.path,
                in: store.pathCatalog,
                strictOnly: strictOnly
            )
            let orderedTodoGroups = layoutScope.applySearchOrdering(
                rawEvaluation.todoGroups,
                pathOf: \.pagePath,
                in: store.pathCatalog,
                strictOnly: strictOnly
            )
            let orderedCalendarItems = layoutScope.applySearchOrdering(
                rawEvaluation.calendarItems,
                pathOf: \.pagePath,
                in: store.pathCatalog,
                strictOnly: strictOnly
            )
            let orderedKanbanBoard: KanbanBoardResult? = rawEvaluation.kanbanBoard.map { board in
                let scopedBuckets = board.buckets.map { bucket in
                    let scopedCards = layoutScope.applySearchOrdering(
                        bucket.cards,
                        pathOf: { $0.entry.path },
                        in: store.pathCatalog,
                        strictOnly: strictOnly
                    )
                    return KanbanColumnBucket(
                        id: bucket.id,
                        column: bucket.column,
                        title: bucket.title,
                        color: bucket.color,
                        isCatchAll: bucket.isCatchAll,
                        startsFolded: bucket.startsFolded,
                        cards: scopedCards
                    )
                }
                let totalVisible = scopedBuckets.reduce(0) { $0 + $1.cards.count }
                return KanbanBoardResult(buckets: scopedBuckets, totalVisibleCount: totalVisible)
            }
            let matchingPaths: Set<String> = strictOnly
                ? Set(orderedEntries.map(\.path))
                : rawEvaluation.matchingNotePaths
            let matchingCount: Int = strictOnly
                ? orderedEntries.count
                : rawEvaluation.matchingCount
            return ViewEvaluationResult(
                entries: orderedEntries,
                todoGroups: orderedTodoGroups,
                calendarItems: orderedCalendarItems,
                kanbanBoard: orderedKanbanBoard,
                matchingNotePaths: matchingPaths,
                matchingCount: matchingCount,
                hasUnread: rawEvaluation.hasUnread,
                nonMatchingEntryPaths: rawEvaluation.nonMatchingEntryPaths,
                nonMatchingTodoIDs: rawEvaluation.nonMatchingTodoIDs,
                nonMatchingTodoGroupPaths: rawEvaluation.nonMatchingTodoGroupPaths,
                nonMatchingCalendarIDs: rawEvaluation.nonMatchingCalendarIDs,
                pageTodoSignatures: rawEvaluation.pageTodoSignatures,
                executionError: rawEvaluation.executionError
            )
        }()
        let resolved = ViewStickyRetention.Resolved(evaluation: evaluation)

        let liveDependency = hasActiveSearch ? ViewLiveDependency.extract(from: previewView) : .none
        Group {
            if hasActiveSearch {
                activeResultsBody(previewView: previewView, evaluation: evaluation, resolved: resolved)
            } else {
                recentSearchesList
            }
        }
        .onReceive(store.livePropertySignalBus.publisher(for: liveDependency)) {
            liveSignalRevision &+= 1
        }
        .navigationTitle(isActiveWorkspacePane ? "Search" : "")
        .navigationBarTitleDisplayMode(onOpenTreeSheet != nil ? .large : .inline)
        .modifier(SearchTitleAndFieldModifier(
            query: $query,
            isSearchFieldPresented: $isSearchFieldPresented
        ))
        .onSubmit(of: .search) {
            recordCurrentSearchIfMeaningful()
        }
        .toolbar {
            if isActiveWorkspacePane {
            if let onOpenTreeSheet {
                ToolbarItem(placement: .topBarLeading) {
                    WorkspaceSidebarDrawerButton(action: onOpenTreeSheet)
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    if horizontalSizeClass == .compact {
                        compactFilterEditor = .builder
                    } else {
                        showingFilterPopover = true
                    }
                } label: {
                    Label(
                        "Filters",
                        systemImage: filterGroup.isEmpty
                            ? "line.3.horizontal.decrease.circle"
                            : "line.3.horizontal.decrease.circle.fill"
                    )
                }
                .accessibilityIdentifier("add-filter-menu-button")
                .popover(isPresented: $showingFilterPopover) {
                    FilterBuilderPopover(
                        store: store,
                        filter: $filterGroup,
                        onFilterChanged: { recordCurrentSearchIfMeaningful() }
                    )
                    .environment(\.filterPresentation, viewAs)
                }

                ViewDisplayToolbarControls(
                    sort: $sort,
                    viewAs: $viewAs,
                    notesLayout: $notesLayout,
                    todoLayout: $todoLayout,
                    calendarLayout: $calendarLayout,
                    propertyOptions: store.availableCustomSortOptions,
                    onRequestCustomLimit: { showingCustomSortLimitAlert = true },
                    showSidebarToggles: false,
                    onEditKanbanColumns: viewAs == .kanban
                        ? {
                            kanbanEditorInitialSelection = nil
                            showingKanbanColumnsEditor = true
                        }
                        : nil,
                    showHiddenPathsToggle: store.hasAnyHiddenPaths || store.showHiddenPaths,
                    showHiddenPaths: Binding(
                        get: { store.showHiddenPaths },
                        set: { store.showHiddenPaths = $0 }
                    )
                )
            }
            if hasActiveSearch {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        recordCurrentSearchIfMeaningful()
                        showingSaveViewSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.spitiAccent)
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("search-save-view-button")
                }
            }
            }
        }
        .compactFilterSheet(
            item: $compactFilterEditor,
            store: store,
            filter: $filterGroup,
            onFilterChanged: recordCurrentSearchIfMeaningful
        )
        .environment(\.filterPresentation, viewAs)
        .customSortLimitAlert(isPresented: $showingCustomSortLimitAlert, sort: $sort)
        .sheet(isPresented: $showingSaveViewSheet) {
            let summary = englishSummary
            SaveViewNameSheet(initialTitle: summary.isEmpty ? viewAs.label : summary) { title in
                var view = WorkspaceView(
                    title: title,
                    filter: composedFilterGroup(includingTextQuery: query),
                    sort: sort,
                    viewAs: viewAs,
                    notesLayout: notesLayout,
                    todoLayout: todoLayout,
                    calendarLayout: calendarLayout,
                    kanbanConfig: viewAs == .kanban ? kanbanConfig : nil
                )
                do {
                    let createdPath = try store.createViewNote(view, folder: "views")
                    view.id = createdPath
                    onViewCreated?(view)
                } catch {
                    saveErrorMessage = error.localizedDescription
                }
            }
        }
        .alert(
            "Couldn’t Save View",
            isPresented: Binding(
                get: { saveErrorMessage != nil },
                set: { if !$0 { saveErrorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveErrorMessage ?? "Please try again.")
        }
        .sheet(isPresented: $showingKanbanColumnsEditor) {
            KanbanColumnsEditorSheet(
                store: store,
                config: kanbanConfig,
                viewFilter: filterGroup,
                initialSelection: kanbanEditorInitialSelection,
                onSaveFilter: { updatedFilter in
                    filterGroup = updatedFilter
                }
            ) { updatedConfig in
                kanbanConfig = updatedConfig
            }
        }
        .alert(
            kanbanAlertTitle,
            isPresented: Binding(
                get: { kanbanAlertMessage != nil },
                set: { if !$0 { kanbanAlertMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { kanbanAlertMessage = nil }
        } message: {
            Text(kanbanAlertMessage ?? "")
        }
        .onAppear {
            absorbIncomingSelectedTags()
            if pendingFocus {
                pendingFocus = false
                isSearchFieldPresented = true
            }
            if hasActiveSearch {
                stickyRetention.sync(with: evaluation, key: retentionKey)
            }
        }
        .onChange(of: retentionKey) { _, nextKey in
            if hasActiveSearch {
                stickyRetention.sync(with: evaluation, key: nextKey)
            } else {
                stickyRetention.clear()
            }
        }
        .onChange(of: store.revisionTick) { _, _ in
            if isActiveWorkspacePane && hasActiveSearch {
                stickyRetention.sync(with: evaluation, key: retentionKey)
            }
        }
        .onChange(of: liveSignalRevision) { _, _ in
            if isActiveWorkspacePane && hasActiveSearch {
                stickyRetention.sync(with: evaluation, key: retentionKey)
            }
        }
        .onChange(of: isActiveWorkspacePane) { _, active in
            if !active {
                stickyRetention.clear()
            } else {
                absorbIncomingSelectedTags()
                if pendingFocus {
                    pendingFocus = false
                    isSearchFieldPresented = true
                }
            }
        }
        .onDisappear {
            stickyRetention.clear()
        }
        .onChange(of: selectedTags) { _, _ in
            guard isActiveWorkspacePane else { return }
            absorbIncomingSelectedTags()
        }
        .onChange(of: pendingFocus) { _, shouldFocus in
            guard isActiveWorkspacePane, shouldFocus else { return }
            pendingFocus = false
            isSearchFieldPresented = true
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
                                Text(item.displaySummary(roster: store.roster))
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
    private func activeResultsBody(
        previewView: WorkspaceView,
        evaluation: ViewEvaluationResult,
        resolved: ViewStickyRetention.Resolved
    ) -> some View {
        VStack(spacing: 0) {
            if !filterGroup.isEmpty && viewAs != .notes && viewAs != .kanban {
                ActiveFilterPillsBar(
                    store: store,
                    filter: $filterGroup,
                    openCompactCriterion: { compactFilterEditor = .criterion($0) },
                    openCompactGroup: { compactFilterEditor = .group($0) },
                    onFilterChanged: { recordCurrentSearchIfMeaningful() }
                )
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                Divider()
            }
            ViewResultsView(
                store: store,
                sync: sync,
                activeView: previewView,
                evaluation: evaluation,
                resolved: resolved,
                hasActiveFilters: !previewView.filter.isEmpty || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                calendarLayout: $calendarLayout,
                emptyNotesSearchText: englishSummary.isEmpty ? query : englishSummary,
                noteRowAccessibilityIDPrefix: "search-result-",
                navigationSurface: .search,
                onOpenPage: { path in
                    recordCurrentSearchIfMeaningful()
                    onSelectPath(path)
                },
                onOpenTagSearch: { tag in
                    selectedTags.insert(tag)
                },
                onMoveKanbanCard: { path, targetColumn in
                    let outcome = store.applyKanbanMove(path: path, to: targetColumn, in: previewView)
                    switch outcome {
                    case .moved:
                        break
                    case .movedButMatchedEarlierColumn(let actualColumnTitle):
                        kanbanAlertTitle = "Note Updated"
                        kanbanAlertMessage = "The note's properties were updated for \"\(targetColumn.trimmedTitle)\", but it still matches the earlier column \"\(actualColumnTitle)\" first."
                    case .missingCurrentUser:
                        kanbanAlertTitle = "Can't Assign to Current User"
                        kanbanAlertMessage = "Set your profile name or join a household group to use \"Current user\" column rules."
                    case .invalidColumn:
                        kanbanAlertTitle = "Can't Move Card"
                        kanbanAlertMessage = "This column has no property rules configured."
                    case .failed(let message):
                        kanbanAlertTitle = "Couldn't Move Card"
                        kanbanAlertMessage = message
                    }
                },
                onToggleKanbanColumnFolded: { bucketID, isFolded in
                    kanbanConfig.setColumnFolded(isFolded, forBucketID: bucketID)
                },
                onEditKanbanColumn: { columnID in
                    kanbanEditorInitialSelection = .column(columnID)
                    showingKanbanColumnsEditor = true
                },
                onReorderKanbanColumns: { orderedIDs in
                    kanbanConfig.reorderColumns(to: orderedIDs)
                },
                onEditKanbanColumns: {
                    kanbanEditorInitialSelection = nil
                    showingKanbanColumnsEditor = true
                },
                onEditKanbanFilters: {
                    if horizontalSizeClass == .compact {
                        compactFilterEditor = .builder
                    } else {
                        showingFilterPopover = true
                    }
                },
                showsFilterBar: !filterGroup.isEmpty
            ) {
                ActiveFilterPillsBar(
                    store: store,
                    filter: $filterGroup,
                    openCompactCriterion: { compactFilterEditor = .criterion($0) },
                    openCompactGroup: { compactFilterEditor = .group($0) },
                    onFilterChanged: { recordCurrentSearchIfMeaningful() }
                )
            }
        }
    }
}

struct TagFilterSwitch: View {
    let tag: String
    var count: Int? = nil
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text("#\(tag)")
                    .foregroundStyle(HashtagColor.color(for: tag))
                    .fixedSize(horizontal: false, vertical: true)
                if let count {
                    Text("^[\(count) item](inflect: true)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .toggleStyle(.switch)
        .accessibilityLabel("#\(tag)")
        .accessibilityHint(count.map { Text("^[\($0) item](inflect: true)") } ?? Text(""))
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
                                TagFilterSwitch(
                                    tag: tagSummary.tag,
                                    count: tagSummary.count,
                                    isOn: Binding(
                                        get: { selectedTags.contains(tagSummary.tag) },
                                        set: { isSelected in
                                            if isSelected {
                                                selectedTags.insert(tagSummary.tag)
                                            } else {
                                                selectedTags.remove(tagSummary.tag)
                                            }
                                        }
                                    )
                                )
                                .accessibilityIdentifier("\(tagAccessibilityIDPrefix)\(tagSummary.tag)")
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
                    .buttonStyle(.glassProminent)
                    .tint(Color.spitiAccent)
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
        .buttonStyle(.plain)
        .frame(minHeight: 44)
        .contentShape(Capsule())
        .accessibilityLabel("Remove \(title) filter")
        .accessibilityIdentifier(accessibilityID)
    }
}

private struct SearchTitleAndFieldModifier: ViewModifier {
    @Binding var query: String
    @Binding var isSearchFieldPresented: Bool
    @Environment(\.isActiveWorkspacePane) private var isActiveWorkspacePane

    @ViewBuilder
    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        content
            .navigationBarTitleDisplayMode(.inline)
            .modifier(MacActiveToolbarSearchModifier(isActive: isActiveWorkspacePane, text: $query, isPresented: $isSearchFieldPresented, prompt: "Notes, contacts, or #tags"))
        #else
        content
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $query,
                isPresented: $isSearchFieldPresented,
                placement: .automatic,
                prompt: "Notes, contacts, or #tags"
            )
            .searchToolbarBehavior(.minimize)
        #endif
    }
}

struct WorkspaceEntryRow: View {
    let entry: WorkspaceEntrySummary
    var showRelativeDate: Bool = true
    var showsDueBadge: Bool = true
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.activeWorkspaceLayoutScope) private var layoutScope

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        leadingIcon
                        Text(entry.displayTitle)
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
                    Text(entry.displayTitle)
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

            let displayDir = layoutScope.relativeDirectoryLabel(for: entry.directoryLabel)
            if !entry.tags.isEmpty || displayDir != nil {
                VStack(alignment: .leading, spacing: 4) {
                    if let dir = displayDir, !entry.isContact {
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
        if let icon = entry.icon, WorkspacePath.attachmentKind(for: icon) != .image {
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
            let parts = [entry.contactPhoneValue, entry.contactEmailValue].compactMap { value -> String? in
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
        WorkspaceDateDisplay.formatted(date, now: now)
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
