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
    @State private var draftKanbanConfig: KanbanBoardConfig
    @State private var draftShowCount: Bool
    @State private var draftShowUnread: Bool
    @State private var loadedViewID: String?
    @State private var lastSyncedView: SavedView?
    @State private var evalCache = EvaluationCache()
    @State private var saveErrorMessage: String?
    @State private var showingKanbanColumnsEditor = false
    @State private var kanbanAlertTitle = ""
    @State private var kanbanAlertMessage: String?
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
        let kanbanConfig: KanbanBoardConfig?
        let currentMemberID: UUID?
        let currentMemberNames: Set<String>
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
        _draftKanbanConfig = State(initialValue: initial?.effectiveKanbanConfig ?? .fizzyDefaults)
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
            kanbanConfig: view.viewAs == .kanban ? view.effectiveKanbanConfig : nil,
            currentMemberID: store.roster?.currentMember?.id,
            currentMemberNames: store.currentMemberMatchNames,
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
        if draftViewAs == .kanban {
            copy.kanbanConfig = draftKanbanConfig
        }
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
            || (draftViewAs == .kanban && draftKanbanConfig != original.effectiveKanbanConfig)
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
                searchQuery: inlineSearchQuery,
                kanbanConfig: activeView.viewAs == .kanban ? activeView.effectiveKanbanConfig : nil
            )
            let resolved = stickyRetention.resolved(
                against: evaluation,
                key: retentionKey,
                view: activeView,
                index: store.index
            )
            let dirty = isDirty(comparedTo: original)

            VStack(spacing: 0) {
                if isShowingFilterPills && !draftFilter.isEmpty && activeView.viewAs != .notes && activeView.viewAs != .kanban {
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
                            icsExportItem: exportItem,
                            kanbanShowMaybeColumn: activeView.viewAs == .kanban
                                ? Binding(
                                    get: { draftKanbanConfig.showMaybeColumn },
                                    set: { draftKanbanConfig.showMaybeColumn = $0 }
                                )
                                : nil,
                            onEditKanbanColumns: activeView.viewAs == .kanban
                                ? { showingKanbanColumnsEditor = true }
                                : nil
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
                .sheet(isPresented: $showingKanbanColumnsEditor) {
                    KanbanColumnsEditorSheet(config: draftKanbanConfig) { updatedConfig in
                        draftKanbanConfig = updatedConfig
                    }
                }
                .alert(kanbanAlertTitle, isPresented: Binding(
                    get: { kanbanAlertMessage != nil },
                    set: { if !$0 { kanbanAlertMessage = nil } }
                )) {
                    Button("OK", role: .cancel) { kanbanAlertMessage = nil }
                } message: {
                    Text(kanbanAlertMessage ?? "")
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
                        searchQuery: inlineSearchQuery,
                        kanbanConfig: seedView.viewAs == .kanban ? seedView.effectiveKanbanConfig : nil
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
                            searchQuery: inlineSearchQuery,
                            kanbanConfig: next.viewAs == .kanban ? next.effectiveKanbanConfig : nil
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
                        searchQuery: inlineSearchQuery,
                        kanbanConfig: current.viewAs == .kanban ? current.effectiveKanbanConfig : nil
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
            onMoveKanbanCard: { path, targetColumn in
                handleKanbanMove(path: path, to: targetColumn, in: activeView)
            },
            onEditKanbanColumns: { showingKanbanColumnsEditor = true },
            onEnableKanbanMaybeColumn: { draftKanbanConfig.showMaybeColumn = true },
            onEditKanbanFilters: {
                if horizontalSizeClass == .compact {
                    compactFilterEditor = .builder
                } else {
                    showingFilterPopover = true
                }
            },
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
        draftKanbanConfig = view.effectiveKanbanConfig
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

    private func handleKanbanMove(path: String, to targetColumn: KanbanColumn, in view: SavedView) {
        let outcome = store.applyKanbanMove(path: path, to: targetColumn, in: view)
        switch outcome {
        case .moved:
            break
        case .movedButMatchedEarlierColumn(let actualColumnTitle):
            kanbanAlertTitle = "Note Updated"
            kanbanAlertMessage = "The note's properties were updated for \"\(targetColumn.trimmedTitle)\", but it still matches the earlier column \"\(actualColumnTitle)\" first."
        case .blockedLocked(let lockedBy):
            kanbanAlertTitle = "Note Is Locked"
            if let lockedBy, !lockedBy.isEmpty {
                kanbanAlertMessage = "This note is locked by \(lockedBy) and can't be moved until it is unlocked."
            } else {
                kanbanAlertMessage = "This note is locked and can't be moved until it is unlocked."
            }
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
    var onMoveKanbanCard: ((String, KanbanColumn) -> Void)? = nil
    var onEditKanbanColumns: (() -> Void)? = nil
    var onEnableKanbanMaybeColumn: (() -> Void)? = nil
    var onEditKanbanFilters: (() -> Void)? = nil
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
        case .kanban:
            KanbanBoardView(
                board: evaluation.kanbanBoard ?? .empty,
                explicitColumns: activeView.effectiveKanbanConfig.columns,
                editableTitle: editableTitle,
                showsFilterBar: showsFilterBar,
                hasActiveFilters: hasActiveFilters,
                isNoteLocked: { path in
                    NoteDocument(store.text(for: path)).isLocked
                },
                assigneeLabel: { entry in
                    Self.kanbanAssigneeLabel(for: entry, roster: store.roster)
                },
                onOpenPage: onOpenPage,
                onMoveCard: { path, target in
                    if let onMoveKanbanCard {
                        onMoveKanbanCard(path, target)
                    } else {
                        _ = store.applyKanbanMove(path: path, to: target, in: activeView)
                    }
                },
                onEditColumns: onEditKanbanColumns,
                onEnableMaybeColumn: onEnableKanbanMaybeColumn,
                onEditFilters: onEditKanbanFilters,
                filterBar: filterBar
            )
            .id(activeView.id)
        }
    }

    static func kanbanAssigneeLabel(
        for entry: WorkspaceEntrySummary,
        roster: HouseholdRoster?
    ) -> String? {
        for (key, value) in entry.frontmatterProperties where KanbanPropertyRule.isAssigneeKey(key) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let memberID = HouseholdMember.id(for: trimmed),
               let member = roster?.members.first(where: { $0.id == memberID }) {
                return member.name
            }
            let fallback = HouseholdMember.fallbackName(for: trimmed)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return fallback.isEmpty ? trimmed : fallback
        }
        return nil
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
