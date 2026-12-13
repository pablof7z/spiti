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
    @State private var draftFilter = FilterGroup()
    @State private var draftSort = SavedViewSort.defaultRecent
    @State private var draftViewAs = SavedViewPresentation.notes
    @State private var draftNotesLayout = NotesViewLayout.list
    @State private var draftTodoLayout = TodoViewLayout.nested
    @State private var draftCalendarLayout = CalendarViewLayout.month
    @State private var draftShowCount = true
    @State private var draftShowUnread = false
    @State private var loadedViewID: String?
    @State private var inlineSearchQuery = ""
    @State private var isShowingFilterPills = false
    @State private var activeCriterionDraft: FilterCriterionDraft?
    @State private var dummyNavPath: [WorkspaceDestination] = []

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

        if let original = store.savedView(id: viewID), let activeView = liveDraftView {
            let evaluation = store.evaluateSavedView(activeView, extraSearchText: inlineSearchQuery)
            let dirty = isDirty(comparedTo: original)

            Group {
                if isShowingFilterPills && !draftFilter.isEmpty && activeView.viewAs != .notes {
                    VStack(spacing: 0) {
                        HStack(alignment: .top, spacing: 8) {
                            ActiveFilterPillsBar(
                                store: store,
                                filter: $draftFilter,
                                onAddCriterion: { field in activeCriterionDraft = .new(for: field) },
                                onEditRule: { idx, rule in activeCriterionDraft = FilterCriterionDraft(existingIndex: idx, rule: rule) }
                            )
                            Spacer(minLength: 4)
                            Button("Done") {
                                isShowingFilterPills = false
                            }
                            .font(.subheadline)
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        Divider()
                        resultsContent(activeView: activeView, evaluation: evaluation)
                    }
                } else {
                    resultsContent(activeView: activeView, evaluation: evaluation)
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $inlineSearchQuery, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search")
                .toolbar {
                    if let onOpenTreeSheet {
                        ToolbarItem(placement: .topBarLeading) {
                            WorkspaceSidebarDrawerButton(action: onOpenTreeSheet)
                        }
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        ViewDisplayToolbarControls(
                            sort: $draftSort,
                            viewAs: $draftViewAs,
                            notesLayout: $draftNotesLayout,
                            todoLayout: $draftTodoLayout,
                            calendarLayout: $draftCalendarLayout,
                            showSidebarToggles: true,
                            showMatchingCount: $draftShowCount,
                            showUnreadIndicator: $draftShowUnread,
                            onAddCriterion: { field in
                                isShowingFilterPills = true
                                activeCriterionDraft = .new(for: field)
                            },
                            showFilterPillsToggle: !draftFilter.isEmpty,
                            isShowingFilterPills: $isShowingFilterPills
                        )

                        if dirty {
                            Button("Save") {
                                saveChanges(to: original)
                            }
                            .fontWeight(.semibold)
                            .accessibilityIdentifier("saved-view-save-button")
                        }
                    }
                }
                .sheet(item: $activeCriterionDraft) { draft in
                    FilterCriterionPickerSheet(
                        store: store,
                        draft: draft,
                        onCommit: { rule in
                            if let idx = draft.existingIndex, idx < draftFilter.children.count {
                                draftFilter.children[idx] = .rule(rule)
                            } else {
                                draftFilter.children.append(.rule(rule))
                            }
                        },
                        onRemove: draft.existingIndex.map { idx in
                            {
                                if idx < draftFilter.children.count {
                                    draftFilter.children.remove(at: idx)
                                }
                            }
                        }
                    )
                }
                .onAppear {
                    syncDraftFromStoreIfNeeded(original)
                }
                .onChange(of: viewID) { _, _ in
                    if let next = store.savedView(id: viewID) {
                        loadDraft(from: next)
                    }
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
    private func resultsContent(activeView: SavedView, evaluation: SavedViewEvaluationResult) -> some View {
        switch activeView.viewAs {
        case .todos:
            let allowedIDs = Set(evaluation.todoGroups.flatMap(\.allItems).map(\.id))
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
                allowedItemIDs: allowedIDs,
                includeMatchedCompletedInSections: includesCompleted,
                initialSortOption: Self.todoSortOption(for: activeView.sort),
                todoLayout: activeView.todoLayout,
                embeddedInSavedView: true,
                editableTitle: $draftTitle
            )
        case .calendar:
            CalendarView(
                store: store,
                sync: sync,
                activeScope: .home,
                onOpenPage: onOpenPage,
                onJumpToHome: onJumpToHome,
                onOpenTreeSheet: nil,
                customTitle: activeView.title,
                overrideItems: evaluation.calendarItems,
                initialCalendarLayout: activeView.calendarLayout,
                embeddedInSavedView: true,
                editableTitle: $draftTitle
            )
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
                overrideContacts: evaluation.entries,
                embeddedInSavedView: true,
                editableTitle: $draftTitle,
                onSelectContact: onOpenPage
            )
        case .notes:
            if evaluation.entries.isEmpty {
                List {
                    SavedViewInlineTitleField(title: $draftTitle)
                        .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 8, trailing: 20))
                        .listRowSeparator(.hidden)
                    if isShowingFilterPills && !draftFilter.isEmpty {
                        ActiveFilterPillsBar(
                            store: store,
                            filter: $draftFilter,
                            onAddCriterion: { field in activeCriterionDraft = .new(for: field) },
                            onEditRule: { idx, rule in activeCriterionDraft = FilterCriterionDraft(existingIndex: idx, rule: rule) }
                        )
                        .listRowInsets(EdgeInsets(top: 2, leading: 20, bottom: 6, trailing: 20))
                        .listRowSeparator(.hidden)
                    }
                    ContentUnavailableView {
                        Label("No Matching Notes", systemImage: activeView.effectiveIcon)
                    }
                    .listRowSeparator(.hidden)
                }
                .listStyle(.plain)
            } else if activeView.notesLayout == .cards {
                ScrollView {
                    SavedViewInlineTitleField(title: $draftTitle)
                        .padding(.horizontal, 20)
                        .padding(.top, 4)
                    if isShowingFilterPills && !draftFilter.isEmpty {
                        ActiveFilterPillsBar(
                            store: store,
                            filter: $draftFilter,
                            onAddCriterion: { field in activeCriterionDraft = .new(for: field) },
                            onEditRule: { idx, rule in activeCriterionDraft = FilterCriterionDraft(existingIndex: idx, rule: rule) }
                        )
                        .padding(.horizontal, 20)
                        .padding(.top, 4)
                    }
                    NotesCardGridView(entries: evaluation.entries, onSelectPath: onOpenPage)
                }
            } else {
                List {
                    SavedViewInlineTitleField(title: $draftTitle)
                        .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 8, trailing: 20))
                        .listRowSeparator(.hidden)
                    if isShowingFilterPills && !draftFilter.isEmpty {
                        ActiveFilterPillsBar(
                            store: store,
                            filter: $draftFilter,
                            onAddCriterion: { field in activeCriterionDraft = .new(for: field) },
                            onEditRule: { idx, rule in activeCriterionDraft = FilterCriterionDraft(existingIndex: idx, rule: rule) }
                        )
                        .listRowInsets(EdgeInsets(top: 2, leading: 20, bottom: 6, trailing: 20))
                        .listRowSeparator(.hidden)
                    }
                    ForEach(evaluation.entries) { entry in
                        Button {
                            onOpenPage(entry.path)
                        } label: {
                            WorkspaceEntryRow(entry: entry)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("saved-view-note-\(entry.path)")
                    }
                }
                .listStyle(.plain)
            }
        }
    }

    private func syncDraftFromStoreIfNeeded(_ view: SavedView) {
        guard loadedViewID != view.id else { return }
        loadDraft(from: view)
    }

    private func loadDraft(from view: SavedView) {
        loadedViewID = view.id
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

    private func saveChanges(to original: SavedView) {
        guard let updated = liveDraftView else { return }
        if original.scope == .household {
            try? sync.upsertHouseholdSavedView(updated)
        } else {
            store.upsertPersonalSavedView(updated)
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

/// Inline editable large title matching Spiti+ note titles: tap directly to rename with no dropdown caret.
struct SavedViewInlineTitleField: View {
    @Binding var title: String

    var body: some View {
        TextField("Title", text: $title)
            .font(.largeTitle.bold())
            .foregroundStyle(.primary)
            .textFieldStyle(.plain)
            .submitLabel(.done)
            .accessibilityIdentifier("saved-view-title-field")
    }
}
