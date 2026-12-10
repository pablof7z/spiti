import SwiftUI
import UIKit

struct TodosView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let launch: TodoViewLaunch
    let onOpenPage: (String) -> Void
    let onJumpToNotes: () -> Void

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

    init(
        store: WorkspaceStore,
        sync: WorkspaceSyncCoordinator,
        launch: TodoViewLaunch = .unfiltered,
        onOpenPage: @escaping (String) -> Void,
        onJumpToNotes: @escaping () -> Void
    ) {
        self.store = store
        self.sync = sync
        self.launch = launch
        self.onOpenPage = onOpenPage
        self.onJumpToNotes = onJumpToNotes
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
        let outline = store.index.todoOutline(filter: filter, sort: sortOption)
        let currentMember = store.roster?.currentMember
        let personChoices = WorkspaceFilterHelpers.availablePersonChoices(
            roster: store.roster,
            facets: snapshot.facets
        )
        let showsPersonFilter = store.roster != nil || !snapshot.facets.mentionedMemberIDs.isEmpty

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
                            Button("Open Home", action: onJumpToNotes)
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
                    let sources = Set(section.rows.map(\.item.pagePath)).reduce(into: [String: String]()) {
                        $0[$1] = store.text(for: $1)
                    }
                    Section {
                        if typeSize.isAccessibilitySize { pageSectionHeader(section) }
                        ForEach(section.rows) { row in
                            todoRow(row, in: section)
                        }
                        .onMove { moveRows(in: section, from: $0, to: $1, sources: sources) }
                    } header: {
                        if !typeSize.isAccessibilitySize { pageSectionHeader(section) }
                    }
                }
            }
        }
        .listStyle(.plain)
        .environment(\.editMode, $editMode)
        .alert("Checklist changed", isPresented: $staleAction) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Review the current checklist and try again.")
        }
        .navigationTitle(launch.resolvedTitle)
        .navigationBarTitleDisplayMode(horizontalSizeClass == .regular ? .inline : .large)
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
        .searchable(
            text: $filter.searchQuery,
            placement: horizontalSizeClass == .regular ? .toolbar : .automatic,
            prompt: "Search todos"
        )
        .toolbar {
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
        personChoices: [(id: UUID, label: String)]
    ) -> some View {
        Section {
            Text(summaryFooterText(outline: outline, totalCount: snapshot.totalOpenCount))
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
        return Button {
            onOpenPage(group.pagePath)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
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
                let meta = typeSize.isAccessibilitySize ? [completed] : pageMetadataParts(for: group) + [completed]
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
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
        .textCase(nil)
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

    private func pageMetadataParts(for group: WorkspaceTodoPageGroup) -> [String] {
        var parts: [String] = []
        if group.isContact {
            parts.append("Contact")
        } else if let dir = group.directoryLabel {
            parts.append(dir)
        }
        if group.updatedAt > .distantPast {
            parts.append(WorkspaceEntryRow.relativeTimestamp(for: group.updatedAt))
        }
        return parts
    }

    private func todoRow(_ row: WorkspaceTodoOutline.Row, in section: WorkspaceTodoOutline.Section) -> some View {
        let item = row.item
        let cappedIndent = CGFloat(min(row.depth, 4)) * (typeSize.isAccessibilitySize ? 9 : 18)
        let source = store.text(for: item.pagePath)
        let editable = !store.folderUnavailable && !NoteDocument(source).isLocked && !store.didFailSave(item.pagePath)
        let siblings = section.rows.map(\.item).filter {
            $0.pagePath == item.pagePath && $0.siblingGroup == item.siblingGroup
        }
        let position = siblings.firstIndex { $0.id == item.id }
        let up = position.flatMap { $0 > 0 ? siblings[$0 - 1] : nil }
        let down = position.flatMap { $0 + 1 < siblings.count ? siblings[$0 + 1] : nil }
        let preview = WorkspaceIndex.checklistPreview(for: row.linkedNote, itemTitle: item.displayText)
        let rowID = item.isChecked ? "completed-\(item.occurrenceIndex)" : "\(item.occurrenceIndex)"
        let destination = row.linkedNote?.path ?? item.pagePath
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
        let rowInsets = EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 16)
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
                onOpenPage(destination)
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
        .moveDisabled(!editable || siblings.count < 2)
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
        let verb = switch action {
        case .remove: "Removed"
        case .move: "Moved"
        case .toggle: item.isChecked ? "Reopened" : "Completed"
        }
        let receipt = Undo(edit: edit, message: "\(verb) “\(item.displayText)”")
        if store.didFailSave(edit.path) {
            undoDismissTask?.cancel()
            undo = nil
            failedSaves[edit.path] = FailedSave(edit: edit, undoAfterSave: receipt)
        } else {
            showUndoBanner(receipt)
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
