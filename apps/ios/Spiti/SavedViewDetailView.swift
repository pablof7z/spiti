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
    let onOpenSearch: (() -> Void)?

    @State private var draftTitle = ""
    @State private var showsIconEditor = false
    @State private var draftFilter = FilterGroup()
    @State private var draftSort = SavedViewSort.defaultRecent
    @State private var draftViewAs = SavedViewPresentation.notes
    @State private var draftNotesLayout = NotesViewLayout.list
    @State private var draftTodoLayout = TodoViewLayout.nested
    @State private var draftCalendarLayout = CalendarViewLayout.month
    @State private var draftShowCount = true
    @State private var draftShowUnread = false
    @State private var loadedViewID: String?
    @State private var lastSyncedView: SavedView?
    @State private var saveErrorMessage: String?
    @State private var inlineSearchQuery = ""
    @State private var isShowingFilterPills = false
    @State private var showingFilterPopover = false
    @State private var compactFilterEditor: CompactFilterEditor?
    @State private var dummyNavPath: [WorkspaceDestination] = []
    @State private var stickyRetention = SavedViewStickyRetention()
    @State private var appleCalendarErrorMessage: String?
    @State private var appleCalendarNeedsSettings = false
    @State private var showingDisableAppleCalendarDialog = false
    @State private var calendarNewEventTrigger = 0
    @State private var calendarRenameTitle = ""
    @State private var isRenamingCalendar = false
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var liveDraftView: SavedView? {
        guard let original = store.savedView(id: viewID) else { return nil }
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

    var body: some View {
        let _ = store.revisionTick
        let _ = store.personalSavedViews
        let _ = store.appleCalendarMirror.configsByViewID
        let _ = store.appleCalendarMirror.syncingViewIDs

        if let original = store.savedView(id: viewID), let activeView = liveDraftView {
            let evaluation = store.evaluateSavedView(activeView, extraSearchText: inlineSearchQuery)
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
                            openCompactCriterion: { compactFilterEditor = .criterion($0) }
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
                    let seedEval = store.evaluateSavedView(seedView, extraSearchText: inlineSearchQuery)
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
                        let nextEval = store.evaluateSavedView(next, extraSearchText: inlineSearchQuery)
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
                    let nextEval = store.evaluateSavedView(current, extraSearchText: inlineSearchQuery)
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
                    let nextEval = store.evaluateSavedView(current, extraSearchText: inlineSearchQuery)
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
        switch activeView.viewAs {
        case .todos:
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
        case .calendar:
            CalendarView(
                store: store,
                sync: sync,
                items: resolved.calendarItems,
                nonMatchingItemIDs: resolved.nonMatchingCalendarItemIDs,
                hasFilters: !activeView.filter.isEmpty || !inlineSearchQuery.isEmpty,
                layout: $draftCalendarLayout,
                onOpenPage: onOpenPage,
                newEventTrigger: calendarNewEventTrigger
            )
            .id(activeView.id)
        case .contacts:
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
        case .notes:
            if resolved.entries.isEmpty {
                List {
                    editableTitle
                        .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 8, trailing: 20))
                        .listRowSeparator(.hidden)
                    if isShowingFilterPills && !draftFilter.isEmpty {
                        ActiveFilterPillsBar(
                            store: store,
                            filter: $draftFilter,
                            openCompactCriterion: { compactFilterEditor = .criterion($0) }
                        )
                        .listRowInsets(EdgeInsets(top: 2, leading: 20, bottom: 6, trailing: 20))
                        .listRowSeparator(.hidden)
                    }
                    ContentUnavailableView {
                        Label("No Matching Notes", systemImage: activeView.systemIcon)
                    }
                    .listRowSeparator(.hidden)
                }
                .listStyle(.plain)
            } else if activeView.notesLayout == .cards {
                ScrollView {
                    editableTitle
                        .padding(.horizontal, 20)
                        .padding(.top, 4)
                    if isShowingFilterPills && !draftFilter.isEmpty {
                        ActiveFilterPillsBar(
                            store: store,
                            filter: $draftFilter,
                            openCompactCriterion: { compactFilterEditor = .criterion($0) }
                        )
                        .padding(.horizontal, 20)
                        .padding(.top, 4)
                    }
                    NotesCardGridView(
                        entries: resolved.entries,
                        nonMatchingPaths: resolved.nonMatchingEntryPaths,
                        onSelectPath: onOpenPage
                    )
                }
            } else {
                List {
                    editableTitle
                        .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 8, trailing: 20))
                        .listRowSeparator(.hidden)
                    if isShowingFilterPills && !draftFilter.isEmpty {
                        ActiveFilterPillsBar(
                            store: store,
                            filter: $draftFilter,
                            openCompactCriterion: { compactFilterEditor = .criterion($0) }
                        )
                        .listRowInsets(EdgeInsets(top: 2, leading: 20, bottom: 6, trailing: 20))
                        .listRowSeparator(.hidden)
                    }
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
                        .accessibilityIdentifier("saved-view-note-\(entry.path)")
                    }
                }
                .listStyle(.plain)
            }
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

    private static func todoSortOption(for sort: SavedViewSort) -> TodoSortOption {
        switch sort.field {
        case .due: return .dueDate
        case .title: return .pageName
        case .matchingCount: return .mostTodos
        case .updatedAt, .createdAt:
            return sort.direction == .ascending ? .oldestFirst : .mostRecent
        }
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
