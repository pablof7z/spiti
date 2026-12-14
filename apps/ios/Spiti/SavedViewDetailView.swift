import SwiftUI

/// Native Saved View screen: clean edge-to-edge content with native inline-editable navigation title,
/// single toolbar options menu (filters hidden by default until opened), and one-tap Save when dirty.
struct SavedViewDetailView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let viewID: String
    let onOpenPage: (String) -> Void
    let onOpenSubNote: ((PendingSubNote) -> Void)?
    let onJumpToHome: () -> Void
    let onOpenTagSearch: (String) -> Void
    let onOpenTreeSheet: (() -> Void)?

    @State private var draftTitle: String
    @State private var showsIconEditor = false
    @State private var draftFilter: FilterGroup
    @State private var draftSort: SavedViewSort
    @State private var draftViewAs: SavedViewPresentation
    @State private var draftNotesLayout: NotesViewLayout
    @State private var draftTodoLayout: TodoViewLayout
    @State private var draftCalendarLayout: CalendarViewLayout
    @State private var draftShowCount: Bool
    @State private var draftShowUnread: Bool
    @State private var loadedViewID: String?
    @State private var lastSyncedView: SavedView?
    @State private var evalCache = EvaluationCache()
    @State private var saveErrorMessage: String?
    @State private var inlineSearchQuery = ""
    @State private var isShowingFilterPills = false
    @State private var showingFilterPopover = false
    @State private var compactFilterEditor: CompactFilterEditor?
    @State private var stickyRetention = SavedViewStickyRetention()
    @State private var appleCalendarErrorMessage: String?
    @State private var appleCalendarNeedsSettings = false
    @State private var showingDisableAppleCalendarDialog = false
    @State private var calendarNewEventTrigger = 0
    @State private var calendarRenameTitle = ""
    @State private var isRenamingCalendar = false
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private struct EvaluationCacheKey: Equatable {
        let viewID: String
        let filter: FilterGroup
        let sort: SavedViewSort
        let viewAs: SavedViewPresentation
        let notesLayout: NotesViewLayout
        let todoLayout: TodoViewLayout
        let calendarLayout: CalendarViewLayout
        let revisionTick: Int
        let searchQuery: String
    }

    private final class EvaluationCache {
        var key: EvaluationCacheKey?
        var result: SavedViewEvaluationResult?
    }

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        viewID: String,
        onOpenPage: @escaping (String) -> Void,
        onOpenSubNote: ((PendingSubNote) -> Void)?,
        onJumpToHome: @escaping () -> Void,
        onOpenTagSearch: @escaping (String) -> Void,
        onOpenTreeSheet: (() -> Void)?
    ) {
        self.store = store
        self.sync = sync
        self.viewID = viewID
        self.onOpenPage = onOpenPage
        self.onOpenSubNote = onOpenSubNote
        self.onJumpToHome = onJumpToHome
        self.onOpenTagSearch = onOpenTagSearch
        self.onOpenTreeSheet = onOpenTreeSheet

        let initial = store.savedView(id: viewID)
        _draftTitle = State(initialValue: initial?.title ?? "")
        _draftFilter = State(initialValue: initial?.filter ?? FilterGroup())
        _draftSort = State(initialValue: initial?.sort ?? .defaultRecent)
        _draftViewAs = State(initialValue: initial?.viewAs ?? .notes)
        _draftNotesLayout = State(initialValue: initial?.notesLayout ?? .list)
        _draftTodoLayout = State(initialValue: initial?.todoLayout ?? .nested)
        _draftCalendarLayout = State(initialValue: initial?.calendarLayout ?? .month)
        _draftShowCount = State(initialValue: initial?.showMatchingCount ?? true)
        _draftShowUnread = State(initialValue: initial?.showUnreadIndicator ?? false)
        _loadedViewID = State(initialValue: initial?.id)
        _lastSyncedView = State(initialValue: initial)
    }

    private func cachedEvaluation(for view: SavedView) -> SavedViewEvaluationResult {
        let key = EvaluationCacheKey(
            viewID: view.id,
            filter: view.filter,
            sort: view.sort,
            viewAs: view.viewAs,
            notesLayout: view.notesLayout,
            todoLayout: view.todoLayout,
            calendarLayout: view.calendarLayout,
            revisionTick: store.revisionTick,
            searchQuery: inlineSearchQuery
        )
        if evalCache.key == key, let cached = evalCache.result {
            return cached
        }
        let evaluated = store.evaluateSavedView(view, extraSearchText: inlineSearchQuery)
        evalCache.key = key
        evalCache.result = evaluated
        return evaluated
    }

    private var liveDraftView: SavedView? {
        guard let original = store.savedView(id: viewID) else { return nil }
        guard loadedViewID == original.id else { return original }
        var copy = original
        let trimmedTitle = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.title = trimmedTitle.isEmpty ? original.title : trimmedTitle
        copy.filter = draftFilter
        copy.sort = draftSort
        copy.viewAs = draftViewAs
        copy.notesLayout = draftNotesLayout
        copy.todoLayout = draftTodoLayout
        copy.calendarLayout = draftCalendarLayout
        copy.showMatchingCount = draftShowCount
        copy.showUnreadIndicator = draftShowUnread
        return copy
    }

    private func isDirty(comparedTo original: SavedView) -> Bool {
        guard loadedViewID == original.id else { return false }
        let trimmed = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleChanged = !trimmed.isEmpty && trimmed != original.title
        return titleChanged
            || draftFilter != original.filter
            || draftSort != original.sort
            || draftViewAs != original.viewAs
            || draftNotesLayout != original.notesLayout
            || draftTodoLayout != original.todoLayout
            || draftCalendarLayout != original.calendarLayout
            || draftShowCount != original.showMatchingCount
            || draftShowUnread != original.showUnreadIndicator
    }

    private var canToggleScope: Bool {
        !sync.isLinked || sync.canRenameGroup
    }

    var body: some View {
        let _ = store.revisionTick
        let _ = store.personalSavedViews
        let _ = store.appleCalendarMirror.configsByViewID
        let _ = store.appleCalendarMirror.syncingViewIDs

        if let original = store.savedView(id: viewID), let activeView = liveDraftView {
            let evaluation = cachedEvaluation(for: activeView)
            let retentionKey = SavedViewStickyRetention.ResetKey(
                viewID: viewID,
                filter: activeView.filter,
                viewAs: activeView.viewAs,
                searchQuery: inlineSearchQuery
            )
            let resolved = stickyRetention.resolved(
                against: evaluation,
                key: retentionKey,
                view: activeView,
                index: store.index
            )
            let dirty = isDirty(comparedTo: original)

            VStack(spacing: 0) {
                if isShowingFilterPills && !draftFilter.isEmpty && activeView.viewAs != .notes {
                    HStack(alignment: .top, spacing: 8) {
                        ActiveFilterPillsBar(
                            store: store,
                            filter: $draftFilter,
                            openCompactCriterion: { compactFilterEditor = .criterion($0) },
                            openCompactGroup: { compactFilterEditor = .group($0) }
                        )
                        Spacer(minLength: 4)
                        Button("Done") {
                            isShowingFilterPills = false
                        }
                        .font(.subheadline)
                        .buttonStyle(.glassProminent)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    Divider()
                }
                resultsContent(activeView: activeView, evaluation: evaluation, resolved: resolved)
            }
            .navigationTitle(activeView.viewAs == .calendar
                ? [activeView.emojiIcon, activeView.title].compactMap { $0 }.joined(separator: " ")
                : "")
            #if targetEnvironment(macCatalyst)
            .navigationBarTitleDisplayMode(.inline)
            #else
            .navigationBarTitleDisplayMode(activeView.viewAs == .calendar ? .large : .inline)
            #endif
            #if targetEnvironment(macCatalyst)
            .searchable(text: $inlineSearchQuery, placement: .toolbar, prompt: "Search")
            .searchToolbarBehavior(.minimize)
            #endif
                .toolbar {
                    if let onOpenTreeSheet {
                        ToolbarItem(placement: .topBarLeading) {
                            WorkspaceSidebarDrawerButton(action: onOpenTreeSheet)
                        }
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if draftViewAs == .calendar {
                            Button {
                                calendarNewEventTrigger += 1
                            } label: {
                                Label("New Event", systemImage: "plus")
                            }
                            .disabled(store.folderUnavailable)
                            .accessibilityIdentifier("calendar-new-event-button")
                        }

                        Button {
                            if horizontalSizeClass == .compact {
                                compactFilterEditor = .builder
                            } else {
                                showingFilterPopover = true
                            }
                        } label: {
                            Label(
                                "Filters",
                                systemImage: draftFilter.isEmpty
                                    ? "line.3.horizontal.decrease.circle"
                                    : "line.3.horizontal.decrease.circle.fill"
                            )
                        }
                        .tint(draftFilter.isEmpty ? nil : Color.spitiAccent)
                        .accessibilityIdentifier("saved-view-filter-button")
                        .popover(isPresented: $showingFilterPopover) {
                            FilterBuilderPopover(
                                store: store,
                                filter: $draftFilter,
                                onFilterChanged: showFilterPillsIfNeeded
                            )
                        }

                        let isMirrored = store.appleCalendarMirror.isEnabled(for: activeView.id)
                        let mirrorStatus = store.appleCalendarMirror.statusSubtitle(for: activeView.id)
                        let exportItem: ICalendarExportItem? = {
                            guard activeView.viewAs == .calendar else { return nil }
                            let items = evaluation.calendarItems
                            let title = activeView.title
                            let gid = store.groupID
                            return ICalendarExportItem(
                                filename: ICalendarExporter.suggestedFilename(for: title),
                                makeData: {
                                    ICalendarExporter.export(
                                        items: items,
                                        viewTitle: title,
                                        groupID: gid
                                    ) ?? Data()
                                }
                            )
                        }()
                        ViewDisplayToolbarControls(
                            sort: $draftSort,
                            viewAs: $draftViewAs,
                            notesLayout: $draftNotesLayout,
                            todoLayout: $draftTodoLayout,
                            calendarLayout: $draftCalendarLayout,
                            showSidebarToggles: true,
                            showMatchingCount: $draftShowCount,
                            showUnreadIndicator: $draftShowUnread,
                            showFilterPillsToggle: !draftFilter.isEmpty,
                            isShowingFilterPills: $isShowingFilterPills,
                            viewScope: original.scope,
                            canToggleViewScope: canToggleScope,
                            onToggleViewScope: {
                                do {
                                    let converted = try Self.convertScope(
                                        of: activeView,
                                        to: original.scope.toggled,
                                        store: store,
                                        sync: sync
                                    )
                                    lastSyncedView = converted
                                } catch {
                                    saveErrorMessage = error.localizedDescription
                                }
                            },
                            onRenameCalendar: activeView.viewAs == .calendar ? {
                                calendarRenameTitle = activeView.title
                                isRenamingCalendar = true
                            } : nil,
                            onEditCalendarIcon: activeView.viewAs == .calendar ? { showsIconEditor = true } : nil,
                            isAppleCalendarMirrored: isMirrored,
                            appleCalendarStatus: mirrorStatus,
                            onToggleAppleCalendarMirror: activeView.viewAs == .calendar ? {
                                if isMirrored {
                                    showingDisableAppleCalendarDialog = true
                                } else {
                                    let savedItems = store.evaluateSavedView(original).calendarItems
                                    enableAppleCalendarMirror(view: original, items: savedItems)
                                }
                            } : nil,
                            icsExportItem: exportItem
                        )
                    }
                    if dirty {
                        ToolbarItem(placement: .confirmationAction) {
                            Button {
                                guard let updated = liveDraftView else { return }
                                do {
                                    try save(updated)
                                    lastSyncedView = updated
                                } catch {
                                    saveErrorMessage = error.localizedDescription
                                }
                            } label: {
                                if activeView.viewAs == .calendar && horizontalSizeClass == .compact {
                                    Image(systemName: "checkmark")
                                } else {
                                    Text("Save")
                                }
                            }
                            .accessibilityLabel("Save")
                            .buttonStyle(.borderedProminent)
                            .tint(Color.spitiAccent)
                            .fontWeight(.semibold)
                            .accessibilityIdentifier("saved-view-save-button")
                        }
                    }
                }
                .sheet(isPresented: $showsIconEditor) {
                    NoteIconEditor(icon: original.emojiIcon) { icon in
                        guard var current = store.savedView(id: original.id), current.emojiIcon != icon else { return }
                        current.icon = icon
                        try save(current)
                    }
                }
                .compactFilterSheet(
                    item: $compactFilterEditor,
                    store: store,
                    filter: $draftFilter,
                    onFilterChanged: showFilterPillsIfNeeded
                )
                .onAppear {
                    let wasLoaded = (loadedViewID == original.id)
                    syncDraftFromStoreIfNeeded(original)
                    let seedView = wasLoaded ? activeView : original
                    let seedKey = SavedViewStickyRetention.ResetKey(
                        viewID: seedView.id,
                        filter: seedView.filter,
                        viewAs: seedView.viewAs,
                        searchQuery: inlineSearchQuery
                    )
                    let seedEval = cachedEvaluation(for: seedView)
                    stickyRetention.sync(with: seedEval, key: seedKey, index: store.index)
                }
                .onChange(of: viewID) { _, _ in
                    if let next = store.savedView(id: viewID) {
                        loadDraft(from: next)
                        let nextKey = SavedViewStickyRetention.ResetKey(
                            viewID: next.id,
                            filter: next.filter,
                            viewAs: next.viewAs,
                            searchQuery: inlineSearchQuery
                        )
                        let nextEval = cachedEvaluation(for: next)
                        stickyRetention.sync(with: nextEval, key: nextKey, index: store.index)
                    }
                }
                .onChange(of: original) { _, updated in
                    if let baseline = lastSyncedView, !isDirty(comparedTo: baseline) {
                        loadDraft(from: updated)
                    }
                }
                .onChange(of: retentionKey) { _, nextKey in
                    guard let current = liveDraftView else { return }
                    let nextEval = cachedEvaluation(for: current)
                    stickyRetention.sync(with: nextEval, key: nextKey, index: store.index)
                }
                .onChange(of: store.revisionTick) { _, _ in
                    guard let current = liveDraftView else { return }
                    let currentKey = SavedViewStickyRetention.ResetKey(
                        viewID: viewID,
                        filter: current.filter,
                        viewAs: current.viewAs,
                        searchQuery: inlineSearchQuery
                    )
                    let nextEval = cachedEvaluation(for: current)
                    stickyRetention.sync(with: nextEval, key: currentKey, index: store.index)
                }
                .onDisappear {
                    stickyRetention.clear()
                }
                .alert("Rename View", isPresented: $isRenamingCalendar) {
                    TextField("Title", text: $calendarRenameTitle)
                    Button("Cancel", role: .cancel) {}
                    Button("Rename") {
                        draftTitle = calendarRenameTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    .disabled(calendarRenameTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .confirmationDialog(
                    "Stop showing “\(activeView.title)” in Apple Calendar?",
                    isPresented: $showingDisableAppleCalendarDialog,
                    titleVisibility: .visible
                ) {
                    Button("Remove Calendar from Apple Calendar", role: .destructive) {
                        store.appleCalendarMirror.disable(viewID: activeView.id, removeCalendar: true)
                    }
                    Button("Keep Events, Stop Syncing") {
                        store.appleCalendarMirror.disable(viewID: activeView.id, removeCalendar: false)
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    let calendarName = store.appleCalendarMirror.config(for: activeView.id)?.calendarTitle
                        ?? AppleCalendarMirrorCoordinator.managedCalendarTitle(
                            viewTitle: activeView.title,
                            groupName: store.groupName
                        )
                    Text("You can remove “\(calendarName)” or leave its current events in Apple Calendar without further updates.")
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
                .alert(
                    "Apple Calendar",
                    isPresented: Binding(
                        get: { appleCalendarErrorMessage != nil },
                        set: { if !$0 { appleCalendarErrorMessage = nil; appleCalendarNeedsSettings = false } }
                    )
                ) {
                    if appleCalendarNeedsSettings, let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                        Button("Open Settings") {
                            openURL(settingsURL)
                        }
                    }
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(appleCalendarErrorMessage ?? "")
                }
        } else {
            ContentUnavailableView {
                Label("View Removed", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("This saved view is no longer available.")
            } actions: {
                Button("Open Home", action: onJumpToHome)
                    .buttonStyle(.borderedProminent)
            }
            .navigationTitle("View")
        }
    }

    @ViewBuilder
    private func resultsContent(
        activeView: SavedView,
        evaluation: SavedViewEvaluationResult,
        resolved: SavedViewStickyRetention.Resolved
    ) -> some View {
        let editableTitle = SavedViewInlineTitle(title: $draftTitle, emoji: activeView.emojiIcon) {
            showsIconEditor = true
        }
        SavedViewResultsView(
            store: store,
            sync: sync,
            activeView: activeView,
            evaluation: evaluation,
            resolved: resolved,
            hasActiveFilters: !activeView.filter.isEmpty || !inlineSearchQuery.isEmpty,
            calendarLayout: $draftCalendarLayout,
            calendarNewEventTrigger: calendarNewEventTrigger,
            editableTitle: editableTitle,
            onOpenPage: onOpenPage,
            onOpenSubNote: onOpenSubNote,
            onJumpToHome: onJumpToHome,
            onOpenTagSearch: onOpenTagSearch,
            showsFilterBar: isShowingFilterPills && !draftFilter.isEmpty
        ) {
            ActiveFilterPillsBar(
                store: store,
                filter: $draftFilter,
                openCompactCriterion: { compactFilterEditor = .criterion($0) },
                openCompactGroup: { compactFilterEditor = .group($0) }
            )
        }
    }

    private func showFilterPillsIfNeeded() {
        if !draftFilter.isEmpty {
            isShowingFilterPills = true
        }
    }

    private func syncDraftFromStoreIfNeeded(_ view: SavedView) {
        guard loadedViewID != view.id else { return }
        loadDraft(from: view)
    }

    private func loadDraft(from view: SavedView) {
        loadedViewID = view.id
        lastSyncedView = view
        isShowingFilterPills = false
        draftTitle = view.title
        draftFilter = view.filter
        draftSort = view.sort
        draftViewAs = view.viewAs
        draftNotesLayout = view.notesLayout
        draftTodoLayout = view.todoLayout
        draftCalendarLayout = view.calendarLayout
        draftShowCount = view.showMatchingCount
        draftShowUnread = view.showUnreadIndicator
    }

    private func save(_ view: SavedView) throws {
        if view.scope == .household {
            try sync.upsertHouseholdSavedView(view)
            store.reconcileAppleCalendarMirrorsIfNeeded()
        } else {
            store.upsertPersonalSavedView(view)
        }
    }

    @MainActor
    static func convertScope(
        of view: SavedView,
        to targetScope: SavedViewScope,
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator
    ) throws -> SavedView {
        guard view.scope != targetScope else { return view }
        var converted = view
        converted.scope = targetScope
        switch targetScope {
        case .household:
            try sync.upsertHouseholdSavedView(converted)
            store.deletePersonalSavedView(id: converted.id)
            store.reconcileAppleCalendarMirrorsIfNeeded()
        case .personal:
            let hadPersonalBefore = store.personalSavedViews.first(where: { $0.id == converted.id })
            try store.upsertPersonalSavedViewThrowing(converted)
            do {
                try sync.deleteHouseholdSavedView(id: converted.id)
            } catch {
                if let previous = hadPersonalBefore {
                    store.upsertPersonalSavedView(previous)
                } else {
                    store.deletePersonalSavedView(id: converted.id)
                }
                throw error
            }
        }
        return converted
    }

    private func enableAppleCalendarMirror(view: SavedView, items: [WorkspaceCalendarItem]) {
        Task {
            do {
                try await store.appleCalendarMirror.enable(
                    view: view,
                    items: items,
                    groupID: store.groupID,
                    groupName: store.groupName
                )
            } catch let mirrorError as AppleCalendarMirrorError {
                appleCalendarNeedsSettings = (mirrorError == .permissionDenied)
                appleCalendarErrorMessage = mirrorError.errorDescription
            } catch {
                appleCalendarNeedsSettings = false
                appleCalendarErrorMessage = error.localizedDescription
            }
        }
    }
}

/// Shared WYSIWYG results presentation view used by both `SavedViewDetailView` and `WorkspaceSearchView`
/// so Todos, Calendar, Contacts, and Notes (list/cards) render with their real native views and layouts.
struct SavedViewResultsView<FilterBar: View>: View {
    @ObservedObject var store: WorkspaceStore
    var sync: WorkspaceSyncCoordinator?
    let activeView: SavedView
    let evaluation: SavedViewEvaluationResult
    let resolved: SavedViewStickyRetention.Resolved
    let hasActiveFilters: Bool
    @Binding var calendarLayout: CalendarViewLayout
    var calendarNewEventTrigger: Int = 0
    var editableTitle: SavedViewInlineTitle? = nil
    var emptyNotesTitle: String = "No Matching Notes"
    var emptyNotesSearchText: String? = nil
    var noteRowAccessibilityIDPrefix: String = "saved-view-note-"
    let onOpenPage: (String) -> Void
    var onOpenSubNote: ((PendingSubNote) -> Void)? = nil
    var onJumpToHome: () -> Void = {}
    var onOpenTagSearch: (String) -> Void = { _ in }
    var showsFilterBar: Bool = false
    @ViewBuilder let filterBar: () -> FilterBar

    @State private var dummyNavPath: [WorkspaceDestination] = []

    var body: some View {
        switch activeView.viewAs {
        case .todos:
            if let sync {
                let includesCompleted = evaluation.todoGroups.contains { $0.items.contains(where: \.isChecked) }
                TodosView(
                    store: store,
                    sync: sync,
                    activeScope: .home,
                    onOpenPage: onOpenPage,
                    onOpenSubNote: onOpenSubNote,
                    onJumpToNotes: onJumpToHome,
                    onOpenTreeSheet: nil,
                    customTitle: activeView.title,
                    allowedItemIDs: resolved.allowedTodoItemIDs,
                    nonMatchingItemIDs: resolved.nonMatchingTodoItemIDs,
                    nonMatchingGroupPaths: resolved.nonMatchingTodoGroupPaths,
                    includeMatchedCompletedInSections: includesCompleted,
                    initialSortOption: Self.todoSortOption(for: activeView.sort),
                    todoLayout: activeView.todoLayout,
                    embeddedInSavedView: true,
                    editableTitle: editableTitle
                )
            } else {
                fallbackTodosList
            }
        case .calendar:
            if let sync {
                CalendarView(
                    store: store,
                    sync: sync,
                    items: resolved.calendarItems,
                    nonMatchingItemIDs: resolved.nonMatchingCalendarItemIDs,
                    hasFilters: hasActiveFilters,
                    layout: $calendarLayout,
                    onOpenPage: onOpenPage,
                    newEventTrigger: calendarNewEventTrigger,
                    defaultDestinationDirectory: Self.defaultCalendarDestinationDirectory(from: activeView.filter)
                )
                .id(activeView.id)
            } else {
                fallbackCalendarList
            }
        case .contacts:
            if let sync {
                ContactsTabView(
                    store: store,
                    sync: sync,
                    navPath: $dummyNavPath,
                    activeScope: .home,
                    onOpenTagSearch: onOpenTagSearch,
                    onOpenTreeSheet: nil,
                    embedInNavigationStack: false,
                    customTitle: activeView.title,
                    overrideContacts: resolved.entries,
                    nonMatchingPaths: resolved.nonMatchingEntryPaths,
                    embeddedInSavedView: true,
                    editableTitle: editableTitle,
                    onSelectContact: onOpenPage
                )
            } else {
                notesListBody
            }
        case .notes:
            if activeView.notesLayout == .cards {
                notesCardsBody
            } else {
                notesListBody
            }
        }
    }

    private var notesCardsBody: some View {
        ScrollView {
            if let editableTitle {
                editableTitle
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
            }
            if showsFilterBar {
                filterBar()
                    .padding(.horizontal, editableTitle != nil ? 20 : 16)
                    .padding(.top, editableTitle != nil ? 4 : 8)
            }
            if resolved.entries.isEmpty {
                emptyNotesView
                    .padding(.top, 40)
            } else {
                NotesCardGridView(
                    entries: resolved.entries,
                    nonMatchingPaths: resolved.nonMatchingEntryPaths,
                    onSelectPath: onOpenPage
                )
            }
        }
    }

    private var notesListBody: some View {
        List {
            if let editableTitle {
                editableTitle
                    .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 8, trailing: 20))
                    .listRowSeparator(.hidden)
            }
            if showsFilterBar {
                filterBar()
                    .listRowInsets(
                        editableTitle != nil
                            ? EdgeInsets(top: 2, leading: 20, bottom: 6, trailing: 20)
                            : EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16)
                    )
                    .listRowSeparator(.hidden)
            }
            if resolved.entries.isEmpty {
                emptyNotesView
                    .listRowSeparator(.hidden)
            } else {
                ForEach(resolved.entries) { entry in
                    let isNonMatching = resolved.nonMatchingEntryPaths.contains(entry.path.lowercased())
                    Button {
                        onOpenPage(entry.path)
                    } label: {
                        WorkspaceEntryRow(entry: entry)
                            .opacity(isNonMatching ? SavedViewStickyRetention.nonMatchingOpacity : 1.0)
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(isNonMatching ? "No longer matches filter" : "")
                    .accessibilityIdentifier("\(noteRowAccessibilityIDPrefix)\(entry.path)")
                }
            }
        }
        .listStyle(.plain)
    }

    @ViewBuilder
    private var emptyNotesView: some View {
        if let emptyNotesSearchText {
            ContentUnavailableView.search(text: emptyNotesSearchText)
        } else {
            ContentUnavailableView {
                Label(emptyNotesTitle, systemImage: activeView.systemIcon)
            }
        }
    }

    private var fallbackTodosList: some View {
        List {
            if resolved.todoGroups.isEmpty {
                emptyNotesView
                    .listRowSeparator(.hidden)
            } else {
                ForEach(resolved.todoGroups) { group in
                    let isNonMatching = resolved.nonMatchingTodoGroupPaths.contains(group.pagePath.lowercased())
                    Button {
                        onOpenPage(group.pagePath)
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
                    .accessibilityIdentifier("\(noteRowAccessibilityIDPrefix)\(group.pagePath)")
                }
            }
        }
        .listStyle(.plain)
    }

    private var fallbackCalendarList: some View {
        List {
            if resolved.calendarItems.isEmpty {
                emptyNotesView
                    .listRowSeparator(.hidden)
            } else {
                ForEach(resolved.calendarItems) { item in
                    let isNonMatching = resolved.nonMatchingCalendarItemIDs.contains(item.id)
                    Button {
                        onOpenPage(item.pagePath)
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
                    .accessibilityIdentifier("\(noteRowAccessibilityIDPrefix)\(item.pagePath)")
                }
            }
        }
        .listStyle(.plain)
    }

    static func todoSortOption(for sort: SavedViewSort) -> TodoSortOption {
        switch sort.field {
        case .due: return .dueDate
        case .title: return .pageName
        case .matchingCount: return .mostTodos
        case .updatedAt, .createdAt:
            return sort.direction == .ascending ? .oldestFirst : .mostRecent
        }
    }

    static func defaultCalendarDestinationDirectory(from filter: FilterGroup) -> String {
        guard filter.match == .all else { return "" }
        let positivePathRules = filter.children.compactMap { node -> FilterRule? in
            guard case .rule(let rule) = node,
                  rule.field == .path,
                  rule.op == .equals || rule.op == .inList || rule.op == .startsWith
            else { return nil }
            return rule
        }
        guard positivePathRules.count == 1 else { return "" }
        let nonWhitespace = positivePathRules[0].value.listValue
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard nonWhitespace.count == 1 else { return "" }
        let trimmed = nonWhitespace[0].trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty else { return "" }
        return CalendarDestinationPickerModel.normalizeDestinationDirectory(trimmed) ?? ""
    }
}

struct SavedViewInlineTitle: View {
    @Binding var title: String
    let emoji: String?
    let onEditIcon: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            PageIconButton(text: emoji, minimumTapSize: 44, action: onEditIcon)
                .accessibilityLabel(emoji == nil ? "Add view icon" : "Change view icon")
                .accessibilityValue(emoji ?? "")
                .accessibilityIdentifier("saved-view-icon-button")

            TextField("Title", text: $title)
                .font(.largeTitle.bold())
                .foregroundStyle(.primary)
                .textFieldStyle(.plain)
                .submitLabel(.done)
                .accessibilityIdentifier("saved-view-title-field")
        }
    }
}
