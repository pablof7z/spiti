import SwiftUI
import UIKit

struct TodosView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let launch: TodoViewLaunch
    let activeScope: WorkspaceScope
    let onOpenPage: (String) -> Void
    let onOpenSubNote: ((PendingSubNote) -> Void)?
    let onJumpToNotes: () -> Void
    let onOpenTreeSheet: (() -> Void)?
    let scopeHeaderTitle: (title: String, isFilenameFallback: Bool)?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var filter: TodoFilterState
    @State private var sortOption: TodoSortOption
    @State private var didResolveLaunchPerson = false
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

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        launch: TodoViewLaunch = .unfiltered,
        activeScope: WorkspaceScope = .home,
        onOpenPage: @escaping (String) -> Void,
        onOpenSubNote: ((PendingSubNote) -> Void)? = nil,
        onJumpToNotes: @escaping () -> Void,
        onOpenTreeSheet: (() -> Void)? = nil,
        scopeHeaderTitle: (title: String, isFilenameFallback: Bool)? = nil
    ) {
        self.store = store
        self.sync = sync
        self.launch = launch
        self.activeScope = activeScope
        self.onOpenPage = onOpenPage
        self.onOpenSubNote = onOpenSubNote
        self.onJumpToNotes = onJumpToNotes
        self.onOpenTreeSheet = onOpenTreeSheet
        self.scopeHeaderTitle = scopeHeaderTitle
        _filter = State(initialValue: launch.initialFilter)
        _sortOption = State(initialValue: launch.initialSort ?? Self.loadInitialSortOption())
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
            includeHiddenCompleted: showingHiddenCompleted
        )
        let scopedTotalOpenCount = filter.hasAnyFilter
            ? store.index.todoOutline(filter: .init(), sort: sortOption, scope: activeScope).openCount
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

            activeFiltersSection(
                snapshot: snapshot,
                outline: outline,
                scopedTotalOpenCount: scopedTotalOpenCount,
                personChoices: personChoices
            )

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
                        if sectionEditable {
                            quickAddRow(for: section)
                        }
                    } header: {
                        pageSectionHeader(section)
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
        .environment(\.editMode, $editMode)
        .alert("Checklist changed", isPresented: $staleAction) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Review the current checklist and try again.")
        }
        .navigationTitle(onOpenTreeSheet != nil ? "" : launch.resolvedTitle)
        .navigationBarTitleDisplayMode((horizontalSizeClass == .regular || onOpenTreeSheet != nil) ? .inline : .large)
        .onAppear {
            if !didResolveLaunchPerson {
                didResolveLaunchPerson = true
                WorkspaceFilterHelpers.resolveLaunchPersonFilter(
                    pendingPersonQuery: launch.pendingPersonQuery,
                    roster: store.roster,
                    facets: snapshot.facets,
                    filter: &filter
                )
            }
        }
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
        .searchable(
            text: $filter.searchQuery,
            placement: horizontalSizeClass == .regular ? .toolbar : .automatic,
            prompt: "Search todos"
        )
        .toolbar {
            if let onOpenTreeSheet {
                ToolbarItem(placement: .principal) {
                    WorkspaceScopeTitleButton(
                        title: resolvedScopeHeader.title,
                        isFilenameFallback: resolvedScopeHeader.isFilenameFallback,
                        action: onOpenTreeSheet
                    )
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                WorkspaceFilterMenu(
                    filter: $filter,
                    facets: snapshot.facets,
                    currentMember: currentMember,
                    personChoices: personChoices,
                    showsPersonFilter: showsPersonFilter,
                    accessibilityIDPrefix: "todos"
                )
                sortMenu
                if outline.sections.contains(where: { $0.rows.count > 1 }) || editMode.isEditing {
                    Button(editMode.isEditing ? "Done" : "Reorder", systemImage: editMode.isEditing ? "checkmark" : "line.3.horizontal") {
                        withAnimation(reduceMotion ? nil : .default) {
                            editMode = editMode.isEditing ? .inactive : .active
                        }
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("todos-reorder")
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

    // MARK: - Active Filters & Summary

    @ViewBuilder
    private func activeFiltersSection(
        snapshot: WorkspaceTodoSnapshot,
        outline: WorkspaceTodoOutline,
        scopedTotalOpenCount: Int,
        personChoices: [(id: UUID, label: String)]
    ) -> some View {
        Section {
            Text(summaryFooterText(outline: outline, totalCount: scopedTotalOpenCount))
                .font(.footnote)
                .foregroundStyle(HighContrastTint.secondaryText)
                .accessibilityIdentifier("todos-summary-footer")
                .listRowSeparator(.hidden)
        } header: {
            if filter.hasFacetFilters {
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
    }

    private func summaryFooterText(outline: WorkspaceTodoOutline, totalCount: Int) -> String {
        if filter.hasAnyFilter {
            return "Showing \(outline.openCount) of \(totalCount) open · \(outline.completedCount) completed"
        }
        return "\(outline.openCount) open · \(outline.completedCount) completed"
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

    private func pageSectionHeader(_ section: WorkspaceTodoOutline.Section) -> some View {
        let group = section.page
        let count = section.openCount
        let breadcrumb = activeScope.relativeBreadcrumb(for: group.pagePath, in: store.index)
        return Button {
            onOpenPage(group.pagePath)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                if let breadcrumb {
                    Text(breadcrumb)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                        .truncationMode(.head)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    if !typeSize.isAccessibilitySize {
                        if let emoji = group.icon {
                            Text(emoji)
                                .font(.body)
                                .accessibilityHidden(true)
                        } else {
                            Image(systemName: group.isContact ? "person.crop.circle" : "doc.text")
                                .font(.body.weight(.medium))
                                .foregroundStyle(Color.spitiAccent)
                                .accessibilityHidden(true)
                        }
                    }

                    Text(group.title)
                        .font(.headline)
                        .foregroundStyle(Color(.label))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 8)

                    if !typeSize.isAccessibilitySize {
                        Text("\(count)")
                            .font(.subheadline)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .fixedSize(horizontal: true, vertical: true)
                            .accessibilityHidden(true)
                    }

                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .accessibilityHidden(true)
                }

                let completed = "\(section.completedCount) completed"
                let meta = typeSize.isAccessibilitySize
                    ? [completed]
                    : pageMetadataParts(for: group, omittingDirectory: breadcrumb != nil || !activeScope.isHome) + [completed]
                if !meta.isEmpty || group.dueLabel() != nil {
                    let dueLabel = group.dueLabel()
                    let metaLayout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
                        : AnyLayout(HStackLayout(spacing: 8))
                    metaLayout {
                        pageMetadataContent(due: dueLabel, meta: meta)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.vertical, 6)
            .padding(.horizontal, 16)
            .background(Color(.systemBackground))
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
        .textCase(nil)
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue("\(count) open, \(section.completedCount) completed")
        .accessibilityHint("Opens page")
        .accessibilityIdentifier("todos-page-header-\(group.pagePath)")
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
        let cappedIndent = CGFloat(min(row.depth, 4)) * (typeSize.isAccessibilitySize ? 9 : 18)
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

        #if targetEnvironment(macCatalyst)
        let checkboxSize: CGFloat = 26
        let rowSpacing: CGFloat = 4
        let textVerticalPadding: CGFloat = 5
        let rowMinHeight: CGFloat = 28
        let checkboxFont: Font = .body
        let rowInsets = EdgeInsets(top: 1, leading: 10, bottom: 1, trailing: 14)
        #else
        let checkboxSize: CGFloat = 44
        let rowSpacing: CGFloat = 6
        let textVerticalPadding: CGFloat = 12
        let rowMinHeight: CGFloat = 44
        let checkboxFont: Font = .title3
        let rowInsets = EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 10)
        #endif

        return HStack(alignment: .top, spacing: rowSpacing) {
            Button {
                editBranch(item, action: .toggle, source: source)
            } label: {
                Image(systemName: item.isChecked ? "checkmark.circle.fill" : "circle")
                    .font(checkboxFont)
                    .foregroundStyle(item.isChecked ? HighContrastTint.accent : HighContrastTint.secondaryText)
                    .frame(minWidth: checkboxSize, minHeight: checkboxSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!editable)
            .accessibilityLabel(item.isChecked ? "Reopen \(item.displayText)" : "Complete \(item.displayText)")
            .accessibilityIdentifier("todo-checkbox-\(item.pagePath)-\(rowID)")

            Button {
                openTodoRow(row)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    todoItemText(for: item)
                        .font(.body)
                        .foregroundStyle(item.isChecked ? HighContrastTint.secondaryText : .primary)
                        .strikethrough(item.isChecked)
                    if let preview {
                        Text(preview)
                            .font(.subheadline)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, textVerticalPadding)
                .frame(maxWidth: .infinity, minHeight: rowMinHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(row.parentTitle.map { "Child of \($0)" } ?? "")
            .accessibilityHint("Opens \(row.linkedNote?.title ?? sourceTitle)")
            .accessibilityIdentifier("todo-row-\(item.pagePath)-\(rowID)")

        }
        .padding(.leading, cappedIndent)
        .listRowInsets(rowInsets)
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
        case .move:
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
        for (nsRange, _) in spans {
            if let range = Range(nsRange, in: item.displayText),
               let lower = AttributedString.Index(range.lowerBound, within: attributed),
               let upper = AttributedString.Index(range.upperBound, within: attributed) {
                attributed[lower..<upper].foregroundColor = Color(MarkdownPresentation.hashtagColor)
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
