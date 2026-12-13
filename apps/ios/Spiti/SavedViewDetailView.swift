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
    @State private var stickyRetention = SavedViewStickyRetention()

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
                        resultsContent(activeView: activeView, evaluation: evaluation, resolved: resolved)
                    }
                } else {
                    resultsContent(activeView: activeView, evaluation: evaluation, resolved: resolved)
                }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .modifier(SavedViewSearchModifier(query: $inlineSearchQuery))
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
                overrideItems: resolved.calendarItems,
                nonMatchingItemIDs: resolved.nonMatchingCalendarItemIDs,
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
                overrideContacts: resolved.entries,
                nonMatchingPaths: resolved.nonMatchingEntryPaths,
                embeddedInSavedView: true,
                editableTitle: $draftTitle,
                onSelectContact: onOpenPage
            )
        case .notes:
            if resolved.entries.isEmpty {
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
                    NotesCardGridView(
                        entries: resolved.entries,
                        nonMatchingPaths: resolved.nonMatchingEntryPaths,
                        onSelectPath: onOpenPage
                    )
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

/// Platform-native search behavior:
/// - Mac Catalyst: minimized search control in the macOS toolbar.
/// - iOS: native UIKit stacked pull-down-to-reveal search (hidden at rest, zero bottom floating bar).
private struct SavedViewSearchModifier: ViewModifier {
    @Binding var query: String

    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        content
            .searchable(text: $query, placement: .toolbar, prompt: "Search")
            .searchToolbarBehavior(.minimize)
        #else
        content
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search")
            .background(StackedPullDownSearchConfigurator())
        #endif
    }
}

#if !targetEnvironment(macCatalyst)
private struct StackedPullDownSearchConfigurator: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> ConfiguratorViewController {
        ConfiguratorViewController()
    }

    func updateUIViewController(_ uiViewController: ConfiguratorViewController, context: Context) {
        uiViewController.applyStackedSearchPlacement()
    }

    final class ConfiguratorViewController: UIViewController {
        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            applyStackedSearchPlacement()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            applyStackedSearchPlacement()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            applyStackedSearchPlacement()
        }

        func applyStackedSearchPlacement() {
            var cursor = parent
            while let vc = cursor {
                let item = vc.navigationItem
                if item.searchController != nil || vc.navigationController?.topViewController === vc {
                    item.preferredSearchBarPlacement = .stacked
                    item.searchBarPlacementAllowsToolbarIntegration = false
                    item.hidesSearchBarWhenScrolling = true
                }
                cursor = vc.parent
            }
        }
    }
}
#endif
