import SwiftUI

/// WYSIWYG Saved View screen: inline editable page title, live filter pills bar,
/// live view/sort toolbar controls, and one-tap Save whenever anything changes.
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
            let evaluation = store.evaluateSavedView(activeView)
            let dirty = isDirty(comparedTo: original)

            VStack(spacing: 0) {
                // Inline editable page title + live WYSIWYG filter pills bar
                VStack(alignment: .leading, spacing: 2) {
                    TextField("View Title", text: $draftTitle)
                        .font(.largeTitle.weight(.bold))
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .accessibilityIdentifier("saved-view-title-field")

                    ActiveFilterPillsBar(
                        store: store,
                        filter: $draftFilter,
                        onAddCriterion: { field in
                            activeCriterionDraft = .new(for: field)
                        },
                        onEditRule: { index, rule in
                            activeCriterionDraft = FilterCriterionDraft(existingIndex: index, rule: rule)
                        }
                    )
                }
                .background(Color(.systemGroupedBackground))

                Divider()

                // Live WYSIWYG results
                resultsContent(activeView: activeView, evaluation: evaluation)
            }
            .background(Color(.systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let onOpenTreeSheet {
                    ToolbarItem(placement: .topBarLeading) {
                        WorkspaceSidebarDrawerButton(action: onOpenTreeSheet)
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let onOpenSearch {
                        Button(action: onOpenSearch) {
                            Label("Search", systemImage: "magnifyingglass")
                        }
                        .accessibilityIdentifier("open-search-button")
                    }

                    ViewDisplayToolbarControls(
                        sort: $draftSort,
                        viewAs: $draftViewAs,
                        notesLayout: $draftNotesLayout,
                        todoLayout: $draftTodoLayout,
                        calendarLayout: $draftCalendarLayout,
                        showSidebarToggles: true,
                        showMatchingCount: $draftShowCount,
                        showUnreadIndicator: $draftShowUnread
                    )

                    if dirty {
                        Button("Save") {
                            saveChanges(to: original)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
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
                customTitle: "",
                allowedItemIDs: allowedIDs,
                includeMatchedCompletedInSections: includesCompleted,
                initialSortOption: Self.todoSortOption(for: activeView.sort),
                todoLayout: activeView.todoLayout,
                embeddedInSavedView: true
            )
        case .calendar:
            CalendarView(
                store: store,
                sync: sync,
                activeScope: .home,
                onOpenPage: onOpenPage,
                onJumpToHome: onJumpToHome,
                onOpenTreeSheet: nil,
                customTitle: "",
                overrideItems: evaluation.calendarItems,
                initialCalendarLayout: activeView.calendarLayout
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
                customTitle: "",
                overrideContacts: evaluation.entries,
                onSelectContact: onOpenPage
            )
        case .notes:
            if evaluation.entries.isEmpty {
                ContentUnavailableView {
                    Label("No Matching Notes", systemImage: activeView.effectiveIcon)
                } description: {
                    Text("Adjust or remove a filter above to see more notes.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if activeView.notesLayout == .cards {
                ScrollView {
                    NotesCardGridView(entries: evaluation.entries, onSelectPath: onOpenPage)
                }
            } else {
                List {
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
                .listStyle(.insetGrouped)
            }
        }
    }

    private func syncDraftFromStoreIfNeeded(_ view: SavedView) {
        guard loadedViewID != view.id else { return }
        loadDraft(from: view)
    }

    private func loadDraft(from view: SavedView) {
        loadedViewID = view.id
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
