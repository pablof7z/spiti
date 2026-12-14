import SwiftUI
import UIKit

struct TodosView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let activeScope: WorkspaceScope
    let onOpenPage: (String) -> Void
    let onOpenSubNote: ((PendingSubNote) -> Void)?
    let onJumpToNotes: () -> Void
    let onOpenTreeSheet: (() -> Void)?
    let scopeHeaderTitle: (title: String, isFilenameFallback: Bool)?
    let customTitle: String?
    let allowedItemIDs: Set<String>?
    let nonMatchingItemIDs: Set<String>
    let nonMatchingGroupPaths: Set<String>
    let includeMatchedCompletedInSections: Bool
    let todoLayout: TodoViewLayout
    let embeddedInSavedView: Bool
    let editableTitle: SavedViewInlineTitle?
    let onOpenSearch: (() -> Void)?
    let onEditView: (() -> Void)?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var filter: TodoFilterState
    @State private var sortOption: TodoSortOption
    private struct Undo {
        let edit: WorkspaceStore.TodoBranchEdit
        let message: String
    }

    @State private var undo: Undo?
    private struct FailedSave {
        let edit: WorkspaceStore.TodoBranchEdit
        let undoAfterSave: Undo?
    }

    @State private var failedSaves: [String: FailedSave] = [:]
    @State private var staleAction = false
    @State private var editMode: EditMode = .inactive
    @State private var undoDismissTask: Task<Void, Never>?
    @State private var sessionCompletedIDs: Set<String> = []
    @State private var showingHiddenCompleted = false
    @State private var quickAddPagePath: String?
    @State private var quickAddText = ""
    @FocusState private var quickAddFocusedPath: String?
    @State private var focusedRowID: String?
    @State private var focusedSectionPath: String?
    @State private var editingRowText = ""
    @State private var editingRowItem: WorkspaceTodoItem?
    @FocusState private var focusedTodoFieldID: String?
    @State private var duePickerRowID: String?
    @State private var duePickerDate = Date()

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        activeScope: WorkspaceScope = .home,
        onOpenPage: @escaping (String) -> Void,
        onOpenSubNote: ((PendingSubNote) -> Void)? = nil,
        onJumpToNotes: @escaping () -> Void,
        onOpenTreeSheet: (() -> Void)? = nil,
        scopeHeaderTitle: (title: String, isFilenameFallback: Bool)? = nil,
        customTitle: String? = nil,
        allowedItemIDs: Set<String>? = nil,
        nonMatchingItemIDs: Set<String> = [],
        nonMatchingGroupPaths: Set<String> = [],
        includeMatchedCompletedInSections: Bool = false,
        initialSortOption: TodoSortOption? = nil,
        todoLayout: TodoViewLayout = .nested,
        embeddedInSavedView: Bool = false,
        editableTitle: SavedViewInlineTitle? = nil,
        onOpenSearch: (() -> Void)? = nil,
        onEditView: (() -> Void)? = nil
    ) {
        self.store = store
        self.sync = sync
        self.activeScope = activeScope
        self.onOpenPage = onOpenPage
        self.onOpenSubNote = onOpenSubNote
        self.onJumpToNotes = onJumpToNotes
        self.onOpenTreeSheet = onOpenTreeSheet
        self.scopeHeaderTitle = scopeHeaderTitle
        self.customTitle = customTitle
        self.allowedItemIDs = allowedItemIDs
        self.nonMatchingItemIDs = nonMatchingItemIDs
        self.nonMatchingGroupPaths = nonMatchingGroupPaths
        self.includeMatchedCompletedInSections = includeMatchedCompletedInSections
        self.todoLayout = todoLayout
        self.embeddedInSavedView = embeddedInSavedView
        self.editableTitle = editableTitle
        self.onOpenSearch = onOpenSearch
        self.onEditView = onEditView
        _filter = State(initialValue: WorkspaceFilterState())
        _sortOption = State(initialValue: initialSortOption ?? Self.loadInitialSortOption())
    }

    private static var sortPreferences: UserDefaults {
        #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
        if let id = ProcessInfo.processInfo.environment["SPITI_UI_REVIEW_ID"],
           let defaults = UserDefaults(suiteName: "SpitiUIReview.\(id)") {
            return defaults
        }
        #endif
        return .standard
    }

    private static func loadInitialSortOption() -> TodoSortOption {
        guard let raw = sortPreferences.string(forKey: TodoSortOption.storageKey),
              let option = TodoSortOption(rawValue: raw) else {
            return .mostRecent
        }
        return option
    }

    private var deviceLabel: String {
        DevicePlatform.deviceName
    }

    var body: some View {
        let _ = store.revisionTick
        let snapshot = store.index.todos
        let outline = store.index.todoOutline(
            filter: filter,
            sort: sortOption,
            scope: activeScope,
            sessionCompletedIDs: sessionCompletedIDs,
            includeHiddenCompleted: showingHiddenCompleted,
            allowedItemIDs: allowedItemIDs,
            nonMatchingItemIDs: nonMatchingItemIDs,
            includeMatchedCompletedInSections: includeMatchedCompletedInSections
        )
        let scopedTotalOpenCount = filter.hasAnyFilter
            ? store.index.todoOutline(
                filter: .init(),
                sort: sortOption,
                scope: activeScope,
                allowedItemIDs: allowedItemIDs,
                nonMatchingItemIDs: nonMatchingItemIDs,
                includeMatchedCompletedInSections: includeMatchedCompletedInSections
            ).openCount
            : outline.openCount
        let currentMember = store.roster?.currentMember
        let personChoices = WorkspaceFilterHelpers.availablePersonChoices(
            roster: store.roster,
            facets: snapshot.facets
        )
        let showsPersonFilter = store.roster != nil || !snapshot.facets.mentionedMemberIDs.isEmpty
        let resolvedScopeHeader = scopeHeaderTitle ?? activeScope.headerTitle(
            in: store.index,
            textForPath: { store.text(for: $0) }
        )

        List {
            if let editableTitle {
                editableTitle
                    .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 8, trailing: 20))
                    .listRowSeparator(.hidden)
            }
            if store.folderUnavailable || sync.status == .approvalRequired {
                Section {
                    Label(
                        store.folderUnavailable
                            ? "Notes folder unavailable. Reconnect it or choose a folder in Settings."
                            : "Sharing paused. Unlink this \(deviceLabel) in Settings to join again.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(.footnote)
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier("todos-sync-status")
                }
            }

            if let path = failedSaves.keys.sorted().first(where: store.didFailSave),
               let failedSave = failedSaves[path] {
                Section {
                    HStack(spacing: 12) {
                        Label("Couldn’t save checklist change.", systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(HighContrastTint.overdueText)
                        Spacer(minLength: 8)
                        Button("Retry") {
                            guard store.retryTodoBranch(failedSave.edit) else {
                                staleAction = true
                                return
                            }
                            if !store.didFailSave(failedSave.edit.path) {
                                failedSaves.removeValue(forKey: path)
                                if let receipt = failedSave.undoAfterSave { showUndoBanner(receipt) }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .accessibilityIdentifier("todos-retry-save-button")
                    }
                }
            }

            if filter.hasFacetFilters {
                Section {
                    EmptyView()
                } header: {
                    WorkspaceActiveFilterChips(
                        filter: $filter,
                        facets: snapshot.facets,
                        personChoices: personChoices,
                        accessibilityIDPrefix: "todos"
                    )
                    .textCase(nil)
                    .padding(.vertical, 2)
                }
            }

            if outline.sections.isEmpty {
                Section {
                    if !filter.hasAnyFilter {
                        ContentUnavailableView {
                            Label("All Caught Up", systemImage: "checkmark.circle")
                        } description: {
                            Text("Unchecked checkboxes from your notes and contacts will appear here.")
                        } actions: {
                            Button("Open Notes", action: onJumpToNotes)
                                .buttonStyle(.borderedProminent)
                                .accessibilityIdentifier("todos-empty-open-notes")
                        }
                    } else {
                        ContentUnavailableView {
                            Label("No Matching Todos", systemImage: "line.3.horizontal.decrease.circle")
                        } description: {
                            Text("Try clearing a filter or changing your search.")
                        } actions: {
                            Button("Reset Filters") { filter.reset() }
                                .buttonStyle(.borderedProminent)
                                .accessibilityIdentifier("todos-reset-filters-button")
                        }
                    }
                }
            } else if todoLayout == .list {
                Section {
                    ForEach(outline.sections) { section in
                        let isSectionNonMatching = nonMatchingGroupPaths.contains(section.page.pagePath.lowercased())
                            || (!section.rows.isEmpty && section.rows.allSatisfy { nonMatchingItemIDs.contains($0.id) })
                        Button {
                            onOpenPage(section.page.pagePath)
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(section.page.title)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if let breadcrumb = activeScope.relativeBreadcrumb(for: section.page.pagePath, in: store.index) {
                                        Text(breadcrumb)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 8)
                                Text("\(section.openCount)")
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                            .opacity(isSectionNonMatching ? SavedViewStickyRetention.nonMatchingOpacity : 1.0)
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(isSectionNonMatching ? "No longer matches filter" : "")
                        .accessibilityIdentifier("todo-list-row-\(section.page.pagePath)")
                    }
                }
            } else {
                ForEach(outline.sections) { section in
                    let sources = Set((section.rows + section.recentlyCompletedRows).map(\.item.pagePath))
                        .reduce(into: [String: String]()) {
                            $0[$1] = store.text(for: $1)
                        }
                    let sectionEditable = !store.folderUnavailable
                        && !NoteDocument(store.text(for: section.page.pagePath)).isLocked
                        && !store.didFailSave(section.page.pagePath)
                    Section {
                        ForEach(section.rows) { row in
                            todoRow(row, in: section)
                        }
                        .onMove { moveRows(in: section, from: $0, to: $1, sources: sources) }
                        ForEach(section.recentlyCompletedRows) { row in
                            todoRow(row, in: section, isRecentlyCompleted: true)
                        }
                        if sectionEditable && (focusedSectionPath == section.page.pagePath || quickAddPagePath == section.page.pagePath) {
                            if quickAddPagePath == section.page.pagePath {
                                quickAddRow(for: section)
                            } else {
                                Button {
                                    quickAddText = ""
                                    quickAddPagePath = section.page.pagePath
                                    quickAddFocusedPath = section.page.pagePath
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "plus")
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 44, height: 36)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 10)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                                .listRowSeparator(.hidden)
                                .deleteDisabled(true)
                                .moveDisabled(true)
                                .accessibilityLabel("Add todo to \(section.page.title)")
                                .accessibilityIdentifier("todos-quick-add-\(section.page.pagePath)")
                            }
                        }
                    } header: {
                        pageSectionHeader(section, editable: sectionEditable)
                    }
                }
            }

            if outline.hiddenCompletedCount > 0 {
                Section {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            showingHiddenCompleted.toggle()
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: showingHiddenCompleted ? "chevron.down" : "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(HighContrastTint.secondaryText)
                                .accessibilityHidden(true)
                            Text(
                                showingHiddenCompleted
                                    ? "Hide completed"
                                    : "Show \(outline.hiddenCompletedCount) completed"
                            )
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .deleteDisabled(true)
                    .moveDisabled(true)
                    .accessibilityIdentifier("todos-toggle-completed-button")

                    if showingHiddenCompleted {
                        ForEach(outline.hiddenCompletedRows) { row in
                            hiddenCompletedRow(row)
                        }
                    }
                }
            }
        }
        .id(activeScope.rootPath)
        .listStyle(.plain)
        .alert("Checklist changed", isPresented: $staleAction) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Review the current checklist and try again.")
        }
        .navigationTitle(embeddedInSavedView ? "" : (customTitle ?? (onOpenTreeSheet != nil ? resolvedScopeHeader.title : "Todos")))
        .navigationBarTitleDisplayMode(embeddedInSavedView || horizontalSizeClass == .regular ? .inline : .large)
        .onChange(of: activeScope) { _, _ in
            sessionCompletedIDs.removeAll()
            showingHiddenCompleted = false
            quickAddPagePath = nil
            quickAddText = ""
            quickAddFocusedPath = nil
        }
        .onChange(of: quickAddFocusedPath) { _, focused in
            if let active = quickAddPagePath, focused != active {
                quickAddPagePath = nil
                quickAddText = ""
            }
        }
        .onChange(of: focusedTodoFieldID) { oldValue, newValue in
            if oldValue != nil && newValue == nil {
                commitFocusedRowEdit()
            }
        }
        .modifier(OptionalTodosSearchModifier(
            isEnabled: !embeddedInSavedView,
            query: $filter.searchQuery,
            isRegular: horizontalSizeClass == .regular
        ))
        .toolbar {
            if let onOpenTreeSheet {
                ToolbarItem(placement: .topBarLeading) {
                    WorkspaceSidebarDrawerButton(action: onOpenTreeSheet)
                }
            }
            if !embeddedInSavedView {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let onOpenSearch {
                        Button(action: onOpenSearch) {
                            Label("Search", systemImage: "magnifyingglass")
                        }
                        .accessibilityIdentifier("open-search-button")
                    }
                    if let onEditView {
                        Button(action: onEditView) {
                            Label("Edit View", systemImage: "slider.horizontal.3")
                        }
                        .accessibilityIdentifier("saved-view-edit-button")
                    }
                    WorkspaceFilterMenu(
                        filter: $filter,
                        facets: snapshot.facets,
                        currentMember: currentMember,
                        personChoices: personChoices,
                        showsPersonFilter: showsPersonFilter,
                        accessibilityIDPrefix: "todos"
                    )
                    sortMenu
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let undo {
                undoBanner(for: undo)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .onChange(of: sortOption) { _, next in
            Self.sortPreferences.set(next.rawValue, forKey: TodoSortOption.storageKey)
        }
        .onDisappear {
            undoDismissTask?.cancel()
            undoDismissTask = nil
        }
    }

    // MARK: - Toolbar Controls

    private var sortMenu: some View {
        Menu {
            Picker("Sort By", selection: $sortOption) {
                ForEach(TodoSortOption.allCases) { option in
                    Label(option.label, systemImage: option.systemImage)
                        .tag(option)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
        }
        .menuIndicator(.hidden)
        .accessibilityValue(sortOption.label)
        .accessibilityIdentifier("todos-sort-button")
    }

    // MARK: - Page Sections & Todo Rows

    private func pageSectionHeader(_ section: WorkspaceTodoOutline.Section, editable: Bool) -> some View {
        let group = section.page
        let count = section.openCount
        let breadcrumb = activeScope.relativeBreadcrumb(for: group.pagePath, in: store.index)
        let dueLabel = group.dueLabel()
        return HStack(alignment: .center, spacing: 8) {
            Button {
                onOpenPage(group.pagePath)
            } label: {
                HStack(spacing: 6) {
                    if let emoji = group.icon {
                        Text(emoji)
                            .font(.subheadline)
                            .accessibilityHidden(true)
                    }
                    if let breadcrumb {
                        Text("\(breadcrumb) ›")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(group.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let dueLabel {
                        Text("· \(dueLabel.text)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(
                                dueLabel.isOverdue
                                    ? HighContrastTint.overdueText
                                    : (dueLabel.isToday ? HighContrastTint.todayText : .secondary)
                            )
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            .accessibilityValue("\(count) open, \(section.completedCount) completed")
            .accessibilityHint("Opens page")
            .accessibilityIdentifier("todos-page-header-\(group.pagePath)")

            Spacer(minLength: 8)

            Text("\(count)")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .accessibilityHidden(true)
        }
        .textCase(nil)
    }

    @ViewBuilder
    private func pageMetadataContent(
        due: (text: String, isOverdue: Bool, isToday: Bool)?,
        meta: [String]
    ) -> some View {
        if let due {
            HStack(spacing: 3) {
                Image(systemName: due.isOverdue ? "exclamationmark.circle.fill" : "calendar")
                    .accessibilityHidden(true)
                Text(due.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(
                due.isOverdue
                    ? HighContrastTint.overdueText
                    : (due.isToday ? HighContrastTint.todayText : HighContrastTint.linkText)
            )
        }
        if !meta.isEmpty {
            Text(meta.joined(separator: " · "))
                .font(.footnote)
                .foregroundStyle(HighContrastTint.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func pageMetadataParts(for group: WorkspaceTodoPageGroup, omittingDirectory: Bool = false) -> [String] {
        var parts: [String] = []
        if group.isContact {
            parts.append("Contact")
        } else if !omittingDirectory, let dir = group.directoryLabel {
            parts.append(dir)
        }
        if group.updatedAt > .distantPast {
            parts.append(WorkspaceEntryRow.relativeTimestamp(for: group.updatedAt))
        }
        return parts
    }

    private func commitFocusedRowEdit() {
        guard let item = editingRowItem else { return }
        let trimmed = editingRowText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != item.displayText else { return }
        let source = store.text(for: item.pagePath)
        _ = store.editTodoBranch(item, action: .rename(trimmed), expectedSource: source)
    }

    private func setDueDate(for row: WorkspaceTodoOutline.Row, date: Date?) {
        let iso = date.map { NoteDocument.formatISODate($0) }
        if let linked = row.linkedNote {
            let current = store.text(for: linked.path)
            if let updated = try? NoteDocument(current).settingDueDate(iso) {
                store.edit(linked.path, text: updated)
            }
            return
        }
        guard let iso, let draft = store.pendingSubNote(for: row.item) else { return }
        let targetPath = store.proposedSubNotePath(for: draft)
        let baseText = "# \(draft.title)\n"
        let childText = (try? NoteDocument(baseText).settingDueDate(iso)) ?? baseText
        store.promotePendingSubNote(
            parentPath: draft.parentPath,
            block: draft.block,
            targetPath: targetPath,
            initialText: childText
        )
    }

    private func openTodoRow(_ row: WorkspaceTodoOutline.Row) {
        if let linked = row.linkedNote {
            onOpenPage(linked.path)
        } else if let onOpenSubNote, let draft = store.pendingSubNote(for: row.item) {
            onOpenSubNote(draft)
        } else {
            onOpenPage(row.item.pagePath)
        }
    }

    @ViewBuilder
    private func quickAddRow(for section: WorkspaceTodoOutline.Section) -> some View {
        let pagePath = section.page.pagePath
        if quickAddPagePath == pagePath {
            HStack(alignment: .center, spacing: 6) {
                Image(systemName: "circle")
                    .font(.title3)
                    .foregroundStyle(Color(.tertiaryLabel))
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityHidden(true)

                TextField("", text: $quickAddText)
                    .font(.body)
                    .focused($quickAddFocusedPath, equals: pagePath)
                    .submitLabel(.done)
                    .onSubmit {
                        let trimmed = quickAddText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.isEmpty {
                            quickAddPagePath = nil
                            quickAddText = ""
                            quickAddFocusedPath = nil
                        } else if store.appendChecklistItem(toPage: pagePath, text: trimmed) {
                            quickAddText = ""
                            quickAddFocusedPath = pagePath
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .accessibilityLabel("New todo for \(section.page.title)")
                    .accessibilityIdentifier("todos-quick-add-field-\(pagePath)")
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 10))
            .deleteDisabled(true)
            .moveDisabled(true)
        } else {
            Button {
                quickAddText = ""
                quickAddPagePath = pagePath
                quickAddFocusedPath = pagePath
            } label: {
                HStack(spacing: 0) {
                    Image(systemName: "plus")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color.spitiAccent)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .listRowInsets(EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 10))
            .deleteDisabled(true)
            .moveDisabled(true)
            .accessibilityLabel("Add todo")
            .accessibilityIdentifier("todos-quick-add-\(pagePath)")
        }
    }

    private func hiddenCompletedRow(_ row: WorkspaceTodoOutline.Row) -> some View {
        let item = row.item
        let source = store.text(for: item.pagePath)
        let editable = !store.folderUnavailable && !NoteDocument(source).isLocked && !store.didFailSave(item.pagePath)
        let sourceTitle = store.index.entry(forPath: item.pagePath)?.title ?? WorkspacePath.displayName(for: item.pagePath)
        let rowID = "completed-\(item.occurrenceIndex)"

        return HStack(alignment: .top, spacing: 6) {
            Button {
                editBranch(item, action: .toggle, source: source)
            } label: {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(HighContrastTint.accent)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!editable)
            .accessibilityLabel("Reopen \(item.displayText)")
            .accessibilityIdentifier("todo-checkbox-\(item.pagePath)-\(rowID)")

            Button {
                openTodoRow(row)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    todoItemText(for: item)
                        .font(.body)
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .strikethrough(true)
                    Text(sourceTitle)
                        .font(.caption)
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens \(row.linkedNote?.title ?? sourceTitle)")
            .accessibilityIdentifier("todo-row-\(item.pagePath)-\(rowID)")
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 10))
        .deleteDisabled(true)
        .moveDisabled(true)
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                openTodoRow(row)
            } label: {
                Label("Open", systemImage: "doc.text")
            }
            .tint(Color.spitiAccent)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if editable {
                Button(role: .destructive) {
                    editBranch(item, source: source)
                } label: {
                    Label("Remove", systemImage: "trash")
                }
            }
        }
    }

    private func todoRow(
        _ row: WorkspaceTodoOutline.Row,
        in section: WorkspaceTodoOutline.Section,
        isRecentlyCompleted: Bool = false
    ) -> some View {
        let item = row.item
        let effectiveDepth = todoLayout == .grouped ? 0 : row.depth
        let cappedIndent = CGFloat(min(effectiveDepth, 4)) * (typeSize.isAccessibilitySize ? 12 : 24)
        let source = store.text(for: item.pagePath)
        let editable = !store.folderUnavailable && !NoteDocument(source).isLocked && !store.didFailSave(item.pagePath)
        let siblings = isRecentlyCompleted ? [] : section.rows.map(\.item).filter {
            $0.pagePath == item.pagePath && $0.siblingGroup == item.siblingGroup
        }
        let position = siblings.firstIndex { $0.id == item.id }
        let up = position.flatMap { $0 > 0 ? siblings[$0 - 1] : nil }
        let down = position.flatMap { $0 + 1 < siblings.count ? siblings[$0 + 1] : nil }
        let preview = WorkspaceIndex.checklistPreview(for: row.linkedNote, itemTitle: item.displayText)
        let rowID = item.isChecked ? "completed-\(item.occurrenceIndex)" : "\(item.occurrenceIndex)"
        let sourceTitle = store.index.entry(forPath: item.pagePath)?.title ?? section.page.title
        let isFocused = focusedRowID == row.id && !isRecentlyCompleted
        let isNonMatching = nonMatchingItemIDs.contains(item.id)
        let itemDueDate = row.linkedNote?.dueDate
        let itemDueLabel = row.linkedNote?.dueLabel()

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 4) {
                SegmentedCircularCheckbox(
                    isChecked: item.isChecked,
                    tint: Color.spitiAccent,
                    isEnabled: editable,
                    action: {
                        editBranch(item, action: .toggle, source: source)
                    }
                )
                .padding(.top, 2)
                .accessibilityLabel(item.isChecked ? "Reopen \(item.displayText)" : "Complete \(item.displayText)")
                .accessibilityIdentifier("todo-checkbox-\(item.pagePath)-\(rowID)")

                VStack(alignment: .leading, spacing: 4) {
                    if isFocused && editable {
                        TextField("To-do", text: $editingRowText)
                            .font(.body)
                            .foregroundStyle(item.isChecked ? .secondary : .primary)
                            .strikethrough(item.isChecked)
                            .textFieldStyle(.plain)
                            .focused($focusedTodoFieldID, equals: row.id)
                            .submitLabel(.done)
                            .onSubmit {
                                commitFocusedRowEdit()
                                focusedTodoFieldID = nil
                            }
                            .padding(.top, 10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("todo-edit-field-\(item.pagePath)-\(rowID)")

                        if let itemDueLabel {
                            Label(itemDueLabel.text, systemImage: "calendar")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(
                                    itemDueLabel.isOverdue || itemDueLabel.isToday
                                        ? HighContrastTint.overdueText
                                        : .secondary
                                )
                                .padding(.top, 1)
                        }
                    } else {
                        Button {
                            if editable && !isRecentlyCompleted {
                                commitFocusedRowEdit()
                                withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.82)) {
                                    focusedRowID = row.id
                                    focusedSectionPath = section.page.pagePath
                                    editingRowText = item.displayText
                                    editingRowItem = item
                                }
                                DispatchQueue.main.async {
                                    focusedTodoFieldID = row.id
                                }
                            } else {
                                openTodoRow(row)
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                todoItemText(for: item)
                                    .font(.body)
                                    .foregroundStyle(item.isChecked ? .secondary : .primary)
                                    .strikethrough(item.isChecked)
                                    .padding(.top, 10)
                                if let preview {
                                    Text(preview)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                if let itemDueLabel {
                                    Label(itemDueLabel.text, systemImage: "calendar")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(
                                            itemDueLabel.isOverdue || itemDueLabel.isToday
                                                ? HighContrastTint.overdueText
                                                : .secondary
                                        )
                                        .padding(.top, 1)
                                }
                            }
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue([
                            row.parentTitle.map { "Child of \($0)" },
                            isNonMatching ? "No longer matches filter" : nil
                        ].compactMap { $0 }.joined(separator: ", "))
                        .accessibilityHint("Tap to edit or add to \(section.page.title)")
                        .accessibilityIdentifier("todo-row-\(item.pagePath)-\(rowID)")
                    }

                    if isFocused && editable {
                        HStack(spacing: 10) {
                            SegmentedQuickPill(
                                icon: "calendar",
                                isActive: itemDueDate != nil,
                                activeTint: .red,
                                accessibility: "Due Date",
                                action: {
                                    UISelectionFeedbackGenerator().selectionChanged()
                                    duePickerDate = itemDueDate ?? Date()
                                    if horizontalSizeClass == .regular {
                                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                                    }
                                    duePickerRowID = row.id
                                }
                            )
                            .popover(
                                isPresented: Binding(
                                    get: { duePickerRowID == row.id },
                                    set: { showing in duePickerRowID = showing ? row.id : nil }
                                ),
                                arrowEdge: .top
                            ) {
                                SegmentedDueDatePicker(
                                    selectedDate: $duePickerDate,
                                    hasExistingDue: itemDueDate != nil,
                                    accent: Color.spitiAccent,
                                    isPopover: horizontalSizeClass == .regular,
                                    onSelectDate: { picked in
                                        setDueDate(for: row, date: picked)
                                        duePickerRowID = nil
                                    }
                                )
                                .presentationCompactAdaptation(.sheet)
                            }

                            Spacer()
                        }
                        .padding(.top, 8)
                        .padding(.bottom, 6)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                    }
                }
                .padding(.bottom, 8)

                Spacer(minLength: 4)

                if row.linkedNote != nil && !isFocused {
                    Button {
                        UISelectionFeedbackGenerator().selectionChanged()
                        openTodoRow(row)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open \(row.linkedNote?.title ?? sourceTitle)")
                    .padding(.top, 2)
                    .padding(.trailing, 4)
                } else if isFocused {
                    Button {
                        openTodoRow(row)
                    } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 19))
                            .foregroundStyle(.primary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Details")
                    .accessibilityIdentifier("todo-details-\(item.pagePath)-\(rowID)")
                    .padding(.trailing, 4)
                }
            }
            .padding(.leading, cappedIndent)
            .padding(.horizontal, isFocused ? 6 : 10)
            .background(
                Group {
                    if isFocused {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color(uiColor: .secondarySystemGroupedBackground))
                            .shadow(color: .black.opacity(0.08), radius: 12, x: 0, y: 4)
                    } else {
                        Color.clear
                    }
                }
            )
            .padding(.horizontal, isFocused ? 10 : 0)

            if !isFocused {
                Divider()
                    .padding(.leading, 58 + cappedIndent)
                    .opacity(0.5)
            }
        }
        .opacity(isNonMatching ? SavedViewStickyRetention.nonMatchingOpacity : 1.0)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isNonMatching)
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.82), value: isFocused)
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .deleteDisabled(true)
        .moveDisabled(isRecentlyCompleted || !editable || siblings.count < 2)
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                openTodoRow(row)
            } label: {
                Label("Open", systemImage: "doc.text")
            }
            .tint(Color.spitiAccent)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if editable {
                Button(role: .destructive) {
                    editBranch(item, source: source)
                } label: {
                    Label("Remove", systemImage: "trash")
                }
            }
        }
        .contextMenu {
            if editable {
                if let up { Button("Move Up", systemImage: "arrow.up") { editBranch(item, action: .move(to: up), source: source) } }
                if let down { Button("Move Down", systemImage: "arrow.down") { editBranch(item, action: .move(to: down), source: source) } }
                Button("Remove", systemImage: "trash", role: .destructive) { editBranch(item, source: source) }
            }
        }
        .accessibilityActions {
            if editable {
                if let up { Button("Move Up") { editBranch(item, action: .move(to: up), source: source) } }
                if let down { Button("Move Down") { editBranch(item, action: .move(to: down), source: source) } }
                Button("Remove") { editBranch(item, source: source) }
            }
        }
    }

    private func moveRows(in section: WorkspaceTodoOutline.Section, from offsets: IndexSet, to destination: Int, sources: [String: String]) {
        guard offsets.count == 1, let start = offsets.first else { return }
        let targetIndex = start < destination ? destination - 1 : destination
        guard section.rows.indices.contains(start), section.rows.indices.contains(targetIndex) else { return }
        let item = section.rows[start].item
        var target = section.rows[targetIndex]
        while target.item.pagePath != item.pagePath || target.item.siblingGroup != item.siblingGroup {
            guard let parentID = target.parentID, let parent = section.rows.first(where: { $0.id == parentID }) else { return }
            target = parent
        }
        guard target.id != item.id, let source = sources[item.pagePath] else { return }
        editBranch(item, action: .move(to: target.item), source: source)
    }

    private func editBranch(_ item: WorkspaceTodoItem, action: WorkspaceStore.TodoBranchAction = .remove, source: String) {
        guard let edit = store.editTodoBranch(item, action: action, expectedSource: source) else {
            staleAction = store.text(for: item.pagePath) != source
            return
        }
        switch action {
        case .toggle:
            if store.didFailSave(edit.path) {
                undoDismissTask?.cancel()
                undo = nil
                failedSaves[edit.path] = FailedSave(edit: edit, undoAfterSave: nil)
            } else {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    if item.isChecked {
                        sessionCompletedIDs.remove(item.id)
                    } else {
                        sessionCompletedIDs.insert(item.id)
                    }
                }
            }
        case .remove:
            let receipt = Undo(edit: edit, message: "Removed “\(item.displayText)”")
            if store.didFailSave(edit.path) {
                undoDismissTask?.cancel()
                undo = nil
                failedSaves[edit.path] = FailedSave(edit: edit, undoAfterSave: receipt)
            } else {
                sessionCompletedIDs.remove(item.id)
                showUndoBanner(receipt)
            }
        case .move, .rename:
            if store.didFailSave(edit.path) {
                undoDismissTask?.cancel()
                undo = nil
                failedSaves[edit.path] = FailedSave(edit: edit, undoAfterSave: nil)
            }
        }
    }

    @ViewBuilder
    private func todoItemText(for item: WorkspaceTodoItem) -> some View {
        let spans = WorkspaceHashtags.spans(in: item.displayText)
        if spans.isEmpty {
            Text(item.displayText)
        } else {
            Text(styledTodoText(for: item, spans: spans))
        }
    }

    private func styledTodoText(for item: WorkspaceTodoItem, spans: [(NSRange, String)]) -> AttributedString {
        var attributed = AttributedString(item.displayText)
        for (nsRange, tag) in spans {
            if let range = Range(nsRange, in: item.displayText),
               let lower = AttributedString.Index(range.lowerBound, within: attributed),
               let upper = AttributedString.Index(range.upperBound, within: attributed) {
                attributed[lower..<upper].foregroundColor = HashtagColor.color(for: tag)
            }
        }
        return attributed
    }

    // MARK: - Toggle & Undo

    private func showUndoBanner(_ undo: Undo) {
        undoDismissTask?.cancel()
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            self.undo = undo
        }
        undoDismissTask = Task {
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                self.undo = nil
            }
        }
    }

    private func undoChange(_ undo: Undo) {
        undoDismissTask?.cancel()
        self.undo = nil
        staleAction = !store.undoTodoBranch(undo.edit)
        if !staleAction, store.didFailSave(undo.edit.path) {
            let inverse = WorkspaceStore.TodoBranchEdit(path: undo.edit.path, previous: undo.edit.updated, updated: undo.edit.previous)
            failedSaves[inverse.path] = FailedSave(edit: inverse, undoAfterSave: nil)
        }
    }

    private func undoBanner(for undo: Undo) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color.spitiAccent)
                .accessibilityHidden(true)

            Text(undo.message)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 8)

            Button("Undo") {
                undoChange(undo)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.spitiAccent)
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityIdentifier("todos-undo-button")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color(.separator).opacity(0.6), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.12), radius: 8, y: 4)
        .accessibilityElement(children: .contain)
    }
}

private struct OptionalTodosSearchModifier: ViewModifier {
    let isEnabled: Bool
    @Binding var query: String
    let isRegular: Bool

    func body(content: Content) -> some View {
        if isEnabled {
            content.searchable(
                text: $query,
                placement: isRegular ? .toolbar : .automatic,
                prompt: "Search todos"
            )
        } else {
            content
        }
    }
}
