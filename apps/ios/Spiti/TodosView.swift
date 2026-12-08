import SwiftUI
import UIKit

struct TodosView: View {
    @ObservedObject var store: WorkspaceStore
    @ObservedObject var sync: WorkspaceSyncCoordinator
    let launch: TodoViewLaunch
    let onOpenPage: (String) -> Void
    let onJumpToNotes: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var filter: TodoFilterState
    @State private var sortOption: TodoSortOption
    @State private var didResolveLaunchPerson = false
    @State private var completedUndo: CompletedTodoUndo?
    @State private var undoDismissTask: Task<Void, Never>?
    @State private var saveErrorPath: String?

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
        let groups = snapshot.filteredAndSorted(filter: filter, sort: sortOption)
        let matchingCount = groups.reduce(0) { $0 + $1.items.count }
        let currentMember = store.roster?.currentMember
        let personChoices = availablePersonChoices(snapshot: snapshot)
        let showsPersonFilter = store.roster != nil || !snapshot.todoMentionedMemberIDs.isEmpty

        Group {
            if snapshot.totalOpenCount == 0 {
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

                    if let failedPath = saveErrorPath, store.didFailSave(failedPath) {
                        Section {
                            HStack(spacing: 12) {
                                Label("Couldn’t save checklist change.", systemImage: "exclamationmark.triangle.fill")
                                    .font(.footnote.weight(.medium))
                                    .foregroundStyle(HighContrastTint.overdueText)
                                Spacer(minLength: 8)
                                Button("Retry") {
                                    store.retrySave(failedPath)
                                    if !store.didFailSave(failedPath) {
                                        saveErrorPath = nil
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .accessibilityIdentifier("todos-retry-save-button")
                            }
                        }
                    }

                    quickFiltersSection(
                        snapshot: snapshot,
                        matchingCount: matchingCount,
                        pageCount: groups.count,
                        currentMember: currentMember,
                        personChoices: personChoices
                    )

                    if groups.isEmpty {
                        Section {
                            ContentUnavailableView {
                                Label("No Matching Todos", systemImage: "line.3.horizontal.decrease.circle")
                            } description: {
                                Text("Try clearing a filter or changing your search.")
                            } actions: {
                                Button("Reset Filters") {
                                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                                        filter.reset()
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .accessibilityIdentifier("todos-reset-filters-button")
                            }
                            .listRowBackground(Color.clear)
                        }
                    } else {
                        ForEach(groups) { group in
                            Section {
                                pageSectionHeader(group: group)
                                ForEach(group.items) { item in
                                    todoRow(item: item, group: group)
                                }
                            }
                        }
                    }
                }
                .listStyle(.insetGrouped)
                .animation(nil, value: typeSize)
            }
        }
        .navigationTitle(launch.resolvedTitle)
        .navigationBarTitleDisplayMode(.large)
        .onAppear {
            if !didResolveLaunchPerson {
                didResolveLaunchPerson = true
                resolveLaunchPersonFilter(snapshot: snapshot)
            }
        }
        .searchable(
            text: $filter.searchQuery,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search todos or #tags"
        )
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                filterMenu(
                    snapshot: snapshot,
                    currentMember: currentMember,
                    personChoices: personChoices,
                    showsPersonFilter: showsPersonFilter
                )
                sortMenu
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let undo = completedUndo {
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

    // MARK: - Quick Filters & Active Filter Pills

    @ViewBuilder
    private func quickFiltersSection(
        snapshot: WorkspaceTodoSnapshot,
        matchingCount: Int,
        pageCount: Int,
        currentMember: HouseholdMember?,
        personChoices: [(id: UUID, label: String)]
    ) -> some View {
        let topTags = Array(snapshot.todoTags.prefix(6))
        let topTagSet = Set(topTags.map(\.tag))

        Section {
            VStack(alignment: .leading, spacing: 10) {
                TagFlowLayout(spacing: 8) {
                    filterChip(
                        title: "All",
                        isSelected: !filter.hasFacetFilters,
                        accessibilityID: "todos-chip-all"
                    ) {
                        filter.due = .all
                        filter.selectedTag = nil
                        filter.person = .all
                        filter.scope = .all
                        filter.pathPattern = nil
                        filter.propertyFilters = []
                    }

                    filterChip(
                        title: "Due Soon",
                        isSelected: filter.due == .dueThisWeek,
                        accessibilityID: "todos-chip-due-soon"
                    ) {
                        filter.due = (filter.due == .dueThisWeek) ? .all : .dueThisWeek
                    }

                    if let me = currentMember {
                        let isMine = filter.person == .member(me.id)
                        filterChip(
                            title: "Mine",
                            isSelected: isMine,
                            accessibilityID: "todos-chip-mine"
                        ) {
                            filter.person = isMine ? .all : .member(me.id)
                        }
                    }

                    ForEach(topTags) { tag in
                        let isSelected = filter.selectedTag == tag.tag
                        filterChip(
                            title: "\(tag.display) \(tag.count)",
                            isSelected: isSelected,
                            accessibilityID: "todos-chip-tag-\(tag.tag)"
                        ) {
                            filter.selectedTag = isSelected ? nil : tag.tag
                        }
                    }

                    // Removable active pills for toolbar-selected filters not already represented above
                    if filter.due == .overdue || filter.due == .hasDueDate {
                        removableFilterPill(title: filter.due.label, accessibilityID: "todos-active-due") {
                            filter.due = .all
                        }
                    }

                    if let tag = filter.selectedTag, !topTagSet.contains(tag) {
                        removableFilterPill(title: "#\(tag)", accessibilityID: "todos-active-tag") {
                            filter.selectedTag = nil
                        }
                    }

                    if case .unassigned = filter.person {
                        removableFilterPill(title: "Unassigned", accessibilityID: "todos-active-person") {
                            filter.person = .all
                        }
                    } else if case .member(let id) = filter.person, id != currentMember?.id {
                        let name = personChoices.first(where: { $0.id == id })?.label ?? "Person"
                        removableFilterPill(title: "@\(name)", accessibilityID: "todos-active-person") {
                            filter.person = .all
                        }
                    }

                    if filter.scope != .all {
                        removableFilterPill(title: scopeLabel(filter.scope, snapshot: snapshot), accessibilityID: "todos-active-scope") {
                            filter.scope = .all
                        }
                    }

                    if let pathPattern = filter.pathPattern {
                        removableFilterPill(title: pathPattern.chipLabel, accessibilityID: "todos-active-path") {
                            filter.pathPattern = nil
                        }
                    }

                    ForEach(filter.propertyFilters) { prop in
                        removableFilterPill(title: prop.chipLabel, accessibilityID: "todos-active-prop-\(prop.normalizedKey)") {
                            filter.propertyFilters.removeAll { $0.normalizedKey == prop.normalizedKey }
                        }
                    }
                }

                Text(summaryFooterText(
                    matchingCount: matchingCount,
                    totalCount: snapshot.totalOpenCount,
                    pageCount: pageCount
                ))
                .font(.footnote)
                .foregroundStyle(HighContrastTint.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("todos-summary-footer")
            }
            .padding(.vertical, 2)
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        }
    }

    private func summaryFooterText(matchingCount: Int, totalCount: Int, pageCount: Int) -> String {
        if filter.hasAnyFilter {
            return "Showing \(matchingCount) of \(totalCount) open · Sorted by \(sortOption.label)"
        }
        let pageWord = pageCount == 1 ? "page" : "pages"
        return "\(totalCount) open across \(pageCount) \(pageWord) · Sorted by \(sortOption.label)"
    }

    private func filterChip(
        title: String,
        isSelected: Bool,
        accessibilityID: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    Capsule()
                        .fill(isSelected ? HighContrastTint.accent : Color(.secondarySystemFill))
                )
                .foregroundStyle(isSelected ? Color.white : Color(.label))
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(accessibilityID)
    }

    private func removableFilterPill(
        title: String,
        accessibilityID: String,
        onRemove: @escaping () -> Void
    ) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                onRemove()
            }
        } label: {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
            }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(HighContrastTint.accent))
            .foregroundStyle(Color.white)
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
        .accessibilityLabel("Remove \(title) filter")
        .accessibilityIdentifier(accessibilityID)
    }

    // MARK: - Toolbar Menus

    private func filterMenu(
        snapshot: WorkspaceTodoSnapshot,
        currentMember: HouseholdMember?,
        personChoices: [(id: UUID, label: String)],
        showsPersonFilter: Bool
    ) -> some View {
        Menu {
            Menu("Due") {
                ForEach(TodoDueFilter.allCases) { option in
                    Button {
                        filter.due = option
                    } label: {
                        if filter.due == option {
                            Label(option.label, systemImage: "checkmark")
                        } else {
                            Text(option.label)
                        }
                    }
                }
            }

            if showsPersonFilter {
                Menu("Person") {
                    Button {
                        filter.person = .all
                    } label: {
                        if filter.person == .all {
                            Label("Anyone", systemImage: "checkmark")
                        } else {
                            Text("Anyone")
                        }
                    }

                    if let me = currentMember {
                        Button {
                            filter.person = .member(me.id)
                        } label: {
                            let label = "Mine (\(me.name))"
                            if filter.person == .member(me.id) {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }

                    ForEach(personChoices.filter { $0.id != currentMember?.id }, id: \.id) { choice in
                        Button {
                            filter.person = .member(choice.id)
                        } label: {
                            if filter.person == .member(choice.id) {
                                Label(choice.label, systemImage: "checkmark")
                            } else {
                                Text(choice.label)
                            }
                        }
                    }

                    Divider()

                    Button {
                        filter.person = .unassigned
                    } label: {
                        if filter.person == .unassigned {
                            Label("Unassigned", systemImage: "checkmark")
                        } else {
                            Text("Unassigned")
                        }
                    }
                }
            }

            if !snapshot.todoTags.isEmpty {
                Menu("Tag") {
                    Button {
                        filter.selectedTag = nil
                    } label: {
                        if filter.selectedTag == nil {
                            Label("Any Tag", systemImage: "checkmark")
                        } else {
                            Text("Any Tag")
                        }
                    }

                    ForEach(snapshot.todoTags) { tag in
                        Button {
                            filter.selectedTag = tag.tag
                        } label: {
                            let label = "\(tag.display) (\(tag.count))"
                            if filter.selectedTag == tag.tag {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }
                }
            }

            Menu("Scope") {
                scopeMenuItem(label: "All Pages", scope: .all)
                scopeMenuItem(label: "Notes Only", scope: .notesOnly)
                scopeMenuItem(label: "Contacts Only", scope: .contactsOnly)

                if !snapshot.todoFolders.isEmpty {
                    Divider()
                    ForEach(snapshot.todoFolders, id: \.self) { folder in
                        scopeMenuItem(label: "Folder: \(folder)", scope: .folder(folder))
                    }
                }

                if !snapshot.todoPages.isEmpty {
                    Divider()
                    Menu("Page") {
                        ForEach(snapshot.todoPages) { page in
                            scopeMenuItem(label: "\(page.title) (\(page.count))", scope: .page(page.path))
                        }
                    }
                }
            }

            if filter.hasFacetFilters {
                Divider()
                Button(role: .destructive) {
                    filter.due = .all
                    filter.selectedTag = nil
                    filter.person = .all
                    filter.scope = .all
                    filter.pathPattern = nil
                    filter.propertyFilters = []
                } label: {
                    Label("Reset Filters", systemImage: "xmark.circle")
                }
            }
        } label: {
            Label(
                "Filter",
                systemImage: filter.hasFacetFilters
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle"
            )
        }
        .accessibilityValue(filter.hasFacetFilters ? "\(filter.activeFacetCount) active" : "None")
        .accessibilityIdentifier("todos-filter-button")
    }

    private func scopeMenuItem(label: String, scope: TodoScopeFilter) -> some View {
        Button {
            filter.scope = scope
        } label: {
            if filter.scope == scope {
                Label(label, systemImage: "checkmark")
            } else {
                Text(label)
            }
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort By", selection: $sortOption) {
                ForEach(TodoSortOption.allCases) { option in
                    Label(option.label, systemImage: option.systemImage)
                        .tag(option)
                }
            }
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
        }
        .accessibilityValue(sortOption.label)
        .accessibilityIdentifier("todos-sort-button")
    }

    // MARK: - Page Sections & Todo Rows

    private func pageSectionHeader(group: WorkspaceTodoPageGroup) -> some View {
        Button {
            onOpenPage(group.pagePath)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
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

                    Text(group.title)
                        .font(.headline)
                        .foregroundStyle(Color(.label))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 8)

                    Text("\(group.items.count)")
                        .font(.subheadline)
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .fixedSize(horizontal: true, vertical: true)
                        .accessibilityHidden(true)

                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .accessibilityHidden(true)
                }

                let meta = pageMetadataParts(for: group)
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
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        .accessibilityValue("\(group.items.count) open")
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

    private func todoRow(item: WorkspaceTodoItem, group: WorkspaceTodoPageGroup) -> some View {
        let cappedIndent = CGFloat(min(item.indentLevel, 3)) * (typeSize.isAccessibilitySize ? 10 : 16)

        return HStack(alignment: .top, spacing: 6) {
            Button {
                completeTodo(item)
            } label: {
                Image(systemName: "circle")
                    .font(.title3)
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Complete \(item.displayText)")
            .accessibilityIdentifier("todo-checkbox-\(item.pagePath)-\(item.occurrenceIndex)")

            Button {
                onOpenPage(item.pagePath)
            } label: {
                todoItemText(for: item)
                    .font(.body)
                    .foregroundStyle(Color(.label))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens \(group.title)")
            .accessibilityIdentifier("todo-row-\(item.pagePath)-\(item.occurrenceIndex)")
        }
        .padding(.leading, cappedIndent)
        .listRowInsets(EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 16))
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

    private func completeTodo(_ item: WorkspaceTodoItem) {
        let feedback = UIImpactFeedbackGenerator(style: .light)
        feedback.impactOccurred()

        let undo = withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            store.setTodoChecked(
                pagePath: item.pagePath,
                lineLocation: item.lineLocation,
                expectedRawLine: item.rawLineText,
                displayText: item.displayText,
                checked: true
            )
        }

        if store.didFailSave(item.pagePath) {
            saveErrorPath = item.pagePath
            return
        }
        saveErrorPath = nil

        if let undo {
            showUndoBanner(undo)
        }
    }

    private func showUndoBanner(_ undo: CompletedTodoUndo) {
        undoDismissTask?.cancel()
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            completedUndo = undo
        }
        undoDismissTask = Task {
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if completedUndo?.id == undo.id {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        completedUndo = nil
                    }
                }
            }
        }
    }

    private func undoCompletion(_ undo: CompletedTodoUndo) {
        undoDismissTask?.cancel()
        undoDismissTask = nil
        let feedback = UINotificationFeedbackGenerator()
        feedback.notificationOccurred(.success)

        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            _ = store.setTodoChecked(
                pagePath: undo.pagePath,
                lineLocation: undo.movedLineLocation,
                expectedRawLine: undo.checkedRawLine,
                displayText: undo.displayText,
                checked: false
            )
            completedUndo = nil
        }

        if store.didFailSave(undo.pagePath) {
            saveErrorPath = undo.pagePath
        }
    }

    private func undoBanner(for undo: CompletedTodoUndo) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color.spitiAccent)
                .accessibilityHidden(true)

            Text("Completed “\(undo.displayText)”")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 8)

            Button("Undo") {
                undoCompletion(undo)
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

    // MARK: - Facet Helpers

    private func availablePersonChoices(snapshot: WorkspaceTodoSnapshot) -> [(id: UUID, label: String)] {
        var choicesByID: [UUID: String] = [:]
        if let roster = store.roster {
            for member in roster.choices {
                choicesByID[member.id] = member.choiceLabel(in: roster)
            }
        }
        for id in snapshot.todoMentionedMemberIDs where choicesByID[id] == nil {
            if let member = store.roster?.members.first(where: { $0.id == id }) {
                let name = store.roster.map { member.choiceLabel(in: $0) } ?? member.name
                choicesByID[id] = member.active ? name : "\(name) (former)"
            } else if let fallback = snapshot.fallbackNamesByMemberID[id] {
                choicesByID[id] = fallback
            }
        }
        return choicesByID
            .map { (id: $0.key, label: $0.value) }
            .sorted { lhs, rhs in
                let order = lhs.label.localizedCaseInsensitiveCompare(rhs.label)
                return order == .orderedSame ? lhs.id.uuidString < rhs.id.uuidString : order == .orderedAscending
            }
    }

    private func resolveLaunchPersonFilter(snapshot: WorkspaceTodoSnapshot) {
        guard let rawQuery = launch.pendingPersonQuery?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawQuery.isEmpty else { return }
        let lower = rawQuery.lowercased()
        if lower == "me" || lower == "mine" {
            if let me = store.roster?.currentMember {
                filter.person = .member(me.id)
            }
            return
        }
        if let member = store.roster?.members.first(where: { $0.name.lowercased() == lower }) {
            filter.person = .member(member.id)
            return
        }
        if let match = snapshot.fallbackNamesByMemberID.first(where: { $0.value.lowercased() == lower }) {
            filter.person = .member(match.key)
        }
    }

    private func scopeLabel(_ scope: TodoScopeFilter, snapshot: WorkspaceTodoSnapshot) -> String {
        switch scope {
        case .all:
            return "All Pages"
        case .notesOnly:
            return "Notes"
        case .contactsOnly:
            return "Contacts"
        case .folder(let folder):
            return folder
        case .page(let path):
            return snapshot.todoPages.first(where: { $0.path.caseInsensitiveCompare(path) == .orderedSame })?.title
                ?? WorkspacePath.displayName(for: path)
        }
    }
}
