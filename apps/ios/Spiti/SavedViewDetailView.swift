import SwiftUI

/// Unified detail screen for any Saved View (`Notes`, `Todos` [nested/grouped/list], `Calendar`, `Contacts`).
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

    @State private var extraSearchQuery = ""
    @State private var showingEditFilters = false
    @State private var showingSaveView = false
    @State private var pendingSaveViewAfterFilterDismiss = false
    @State private var draftFilter = FilterGroup()
    @State private var draftSort = SavedViewSort.defaultRecent
    @State private var draftViewAs = SavedViewPresentation.notes
    @State private var draftTodoLayout = TodoViewLayout.nested
    @State private var draftCalendarLayout = CalendarViewLayout.month
    @State private var dummyNavPath: [WorkspaceDestination] = []

    var body: some View {
        let _ = store.revisionTick
        let _ = store.personalSavedViews

        if let view = store.savedView(id: viewID) {
            let evaluation = store.evaluateSavedView(view, extraSearchText: extraSearchQuery)
            Group {
                switch view.viewAs {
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
                        onOpenTreeSheet: onOpenTreeSheet,
                        customTitle: view.title,
                        allowedItemIDs: allowedIDs,
                        includeMatchedCompletedInSections: includesCompleted,
                        initialSortOption: Self.todoSortOption(for: view.sort),
                        todoLayout: view.todoLayout,
                        onOpenSearch: onOpenSearch,
                        onEditView: { beginEditing(view) }
                    )
                case .calendar:
                    CalendarView(
                        store: store,
                        sync: sync,
                        activeScope: .home,
                        onOpenPage: onOpenPage,
                        onJumpToHome: onJumpToHome,
                        onOpenTreeSheet: onOpenTreeSheet,
                        customTitle: view.title,
                        overrideItems: evaluation.calendarItems,
                        initialCalendarLayout: view.calendarLayout,
                        onOpenSearch: onOpenSearch,
                        onEditView: { beginEditing(view) }
                    )
                case .contacts:
                    ContactsTabView(
                        store: store,
                        sync: sync,
                        navPath: $dummyNavPath,
                        activeScope: .home,
                        onOpenTagSearch: onOpenTagSearch,
                        onOpenTreeSheet: onOpenTreeSheet,
                        embedInNavigationStack: false,
                        customTitle: view.title,
                        overrideContacts: evaluation.entries,
                        onSelectContact: onOpenPage,
                        onOpenSearch: onOpenSearch,
                        onEditView: { beginEditing(view) }
                    )
                case .notes:
                    notesListView(view: view, evaluation: evaluation)
                }
            }
            .sheet(isPresented: $showingEditFilters, onDismiss: {
                if pendingSaveViewAfterFilterDismiss {
                    pendingSaveViewAfterFilterDismiss = false
                    showingSaveView = true
                }
            }) {
                SavedViewFilterSheet(
                    store: store,
                    filter: $draftFilter,
                    sort: $draftSort,
                    viewAs: $draftViewAs,
                    todoLayout: $draftTodoLayout,
                    calendarLayout: $draftCalendarLayout,
                    onSaveAsView: {
                        pendingSaveViewAfterFilterDismiss = true
                    }
                )
            }
            .sheet(isPresented: $showingSaveView) {
                SaveViewSheet(
                    existingView: view,
                    filter: draftFilter,
                    sort: draftSort,
                    viewAs: draftViewAs,
                    todoLayout: draftTodoLayout,
                    calendarLayout: draftCalendarLayout
                ) { title, pinForEverybody, pinForMe, showCount, showUnread, todoLayout, calendarLayout in
                    persistEditedView(
                        original: view,
                        title: title,
                        pinForEverybody: pinForEverybody,
                        pinForMe: pinForMe,
                        showCount: showCount,
                        showUnread: showUnread,
                        todoLayout: todoLayout,
                        calendarLayout: calendarLayout
                    )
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

    private func notesListView(view: SavedView, evaluation: SavedViewEvaluationResult) -> some View {
        List {
            if evaluation.entries.isEmpty {
                ContentUnavailableView {
                    Label("No Matching Notes", systemImage: view.effectiveIcon)
                } description: {
                    Text("Try adjusting this view's filters.")
                } actions: {
                    Button("Edit Filters") {
                        beginEditing(view)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(evaluation.entries) { entry in
                        Button {
                            onOpenPage(entry.path)
                        } label: {
                            WorkspaceEntryRow(entry: entry)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("saved-view-note-\(entry.path)")
                    }
                } header: {
                    Text("\(evaluation.entries.count) \(evaluation.entries.count == 1 ? "item" : "items")")
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(view.title)
        .navigationBarTitleDisplayMode(onOpenTreeSheet != nil ? .large : .inline)
        .searchable(text: $extraSearchQuery, prompt: "Filter \(view.title)")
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
                Button {
                    beginEditing(view)
                } label: {
                    Label("Edit View", systemImage: "slider.horizontal.3")
                }
                .accessibilityIdentifier("saved-view-edit-button")
            }
        }
    }

    private func beginEditing(_ view: SavedView) {
        draftFilter = view.filter
        draftSort = view.sort
        draftViewAs = view.viewAs
        draftTodoLayout = view.todoLayout
        draftCalendarLayout = view.calendarLayout
        showingEditFilters = true
    }

    private func persistEditedView(
        original: SavedView,
        title: String,
        pinForEverybody: Bool,
        pinForMe: Bool,
        showCount: Bool,
        showUnread: Bool,
        todoLayout: TodoViewLayout,
        calendarLayout: CalendarViewLayout
    ) {
        var updated = original
        updated.title = title
        updated.filter = draftFilter
        updated.sort = draftSort
        updated.viewAs = draftViewAs
        updated.todoLayout = todoLayout
        updated.calendarLayout = calendarLayout
        updated.showMatchingCount = showCount
        updated.showUnreadIndicator = showUnread

        if pinForEverybody {
            var householdCopy = updated
            householdCopy.scope = .household
            householdCopy.isPinned = true
            if pinForMe && original.scope == .personal {
                householdCopy.id = UUID().uuidString
            }
            try? sync.upsertHouseholdSavedView(householdCopy)
        } else if original.scope == .household {
            try? sync.deleteHouseholdSavedView(id: original.id)
        }

        if pinForMe {
            var personalCopy = updated
            personalCopy.scope = .personal
            personalCopy.isPinned = true
            if pinForEverybody && original.scope == .household {
                personalCopy.id = UUID().uuidString
            }
            store.upsertPersonalSavedView(personalCopy)
        } else if original.scope == .personal {
            store.deletePersonalSavedView(id: original.id)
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
