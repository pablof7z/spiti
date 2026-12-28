import SpitiPluginKit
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
    let externalSort: SortSpec?
    let todoLayout: TodoViewLayout
    let editableTitle: ViewInlineTitle?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isActiveWorkspacePane) private var isActiveWorkspacePane
    @Environment(\.openURL) private var openURL
    @Environment(\.pluginNavigation) private var pluginNavigation
    #if targetEnvironment(macCatalyst)
    @Environment(\.workspaceOpenWebLink) private var openWebLink
    @Environment(\.workspaceOpenResolvedNote) private var openResolvedNote
    @Environment(\.navigationHoverPreview) private var hoverPreview
    #endif

    @State private var sortSpec: SortSpec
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
    @State private var undoDismissTask: Task<Void, Never>?
    @State private var sessionCompletedIDs: Set<String> = []
    @State private var showingHiddenCompleted = false
    @State private var quickAddPagePath: String?
    @State private var quickAddText = ""
    @FocusState private var quickAddFocusedPath: String?
    @State private var focusedRowID: String?
    @State private var focusedSectionPath: String?
    @State private var editingRowText = ""
    @State private var editingRowBaseline = ""
    @State private var editingRowItem: WorkspaceTodoItem?
    @FocusState private var focusedTodoFieldID: String?
    @State private var duePickerRowID: String?
    @State private var duePickerDate = Date()
    @State private var preparedCache = PreparedCache()

    private struct PreparedCacheKey: Equatable {
        let todosRevisionTick: Int
        let sort: SortSpec
        let scopeRootPath: String?
        let sessionCompletedIDs: Set<String>
        let includeHiddenCompleted: Bool
        let allowedItemIDs: Set<String>?
        let nonMatchingItemIDs: Set<String>
        let includeMatchedCompletedInSections: Bool
        let todoLayout: TodoViewLayout
    }

    fileprivate struct RowNeighbors {
        let up: WorkspaceTodoItem?
        let down: WorkspaceTodoItem?
        let canMove: Bool
    }

    fileprivate enum FlatRow: Identifiable {
        case sectionHeader(sectionIndex: Int, section: WorkspaceTodoOutline.Section)
        case todo(
            row: WorkspaceTodoOutline.Row,
            sectionIndex: Int,
            sectionTitle: String,
            sectionPagePath: String,
            isRecentlyCompleted: Bool,
            neighbors: RowNeighbors
        )
        case quickAddButton(section: WorkspaceTodoOutline.Section)
        case quickAddEditor(section: WorkspaceTodoOutline.Section)

        var id: String {
            switch self {
            case .sectionHeader(_, let section):
                return "header::\(section.id)"
            case .todo(let row, _, _, _, let isRecent, _):
                return isRecent ? "recent::\(row.id)" : "todo::\(row.id)"
            case .quickAddButton(let section):
                return "quick-add-btn::\(section.id)"
            case .quickAddEditor(let section):
                return "quick-add-editor::\(section.id)"
            }
        }

        var rowInsets: EdgeInsets {
            switch self {
            case .sectionHeader(let sectionIndex, _):
                return EdgeInsets(top: sectionIndex == 0 ? 8 : 20, leading: 20, bottom: 4, trailing: 20)
            case .todo, .quickAddButton:
                return EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
            case .quickAddEditor:
                return EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 10)
            }
        }

        func isMoveDisabled(folderUnavailable: Bool, hasFailedSaves: Bool, didFailSave: (String) -> Bool) -> Bool {
            switch self {
            case .todo(let row, _, _, _, let isRecent, let neighbors):
                if isRecent || folderUnavailable || !neighbors.canMove {
                    return true
                }
                return hasFailedSaves && didFailSave(row.item.pagePath)
            case .sectionHeader, .quickAddButton, .quickAddEditor:
                return true
            }
        }
    }

    private struct PreparedModel {
        let outline: WorkspaceTodoOutline
        let baseFlatRows: [FlatRow]
        let sectionEndIndexByPath: [String: Int]
        let sectionByPath: [String: WorkspaceTodoOutline.Section]
    }

    private final class PreparedCache {
        var key: PreparedCacheKey?
        var model: PreparedModel?
    }

    private func cachedPreparedModel() -> PreparedModel {
        let key = PreparedCacheKey(
            todosRevisionTick: store.todosRevisionTick,
            sort: effectiveSort,
            scopeRootPath: activeScope.rootPath,
            sessionCompletedIDs: sessionCompletedIDs,
            includeHiddenCompleted: showingHiddenCompleted,
            allowedItemIDs: allowedItemIDs,
            nonMatchingItemIDs: nonMatchingItemIDs,
            includeMatchedCompletedInSections: includeMatchedCompletedInSections,
            todoLayout: todoLayout
        )
        if preparedCache.key == key, let cached = preparedCache.model {
            return cached
        }

        let outline = store.index.todoOutline(
            sort: effectiveSort,
            sortContext: store.currentItemSortContext,
            scope: activeScope,
            sessionCompletedIDs: sessionCompletedIDs,
            includeHiddenCompleted: showingHiddenCompleted,
            allowedItemIDs: allowedItemIDs,
            nonMatchingItemIDs: nonMatchingItemIDs,
            includeMatchedCompletedInSections: includeMatchedCompletedInSections
        )

        var baseFlatRows: [FlatRow] = []
        var sectionEndIndexByPath: [String: Int] = [:]
        var sectionByPath: [String: WorkspaceTodoOutline.Section] = [:]

        if todoLayout != .list {
            let estimatedRows = outline.sections.reduce(0) { $0 + 1 + $1.rows.count + $1.recentlyCompletedRows.count }
            baseFlatRows.reserveCapacity(estimatedRows)
            sectionEndIndexByPath.reserveCapacity(outline.sections.count)
            sectionByPath.reserveCapacity(outline.sections.count)

            struct SiblingKey: Hashable {
                let pagePath: String
                let siblingGroup: String
            }

            for (sectionIndex, section) in outline.sections.enumerated() {
                let sectionPath = section.page.pagePath
                sectionByPath[sectionPath] = section
                baseFlatRows.append(.sectionHeader(
                    sectionIndex: sectionIndex,
                    section: section
                ))

                // Compute sibling reorder neighbors in O(R) instead of O(R^2).
                var siblingsByKey: [SiblingKey: [WorkspaceTodoItem]] = [:]
                for row in section.rows {
                    let sKey = SiblingKey(pagePath: row.item.pagePath, siblingGroup: row.item.siblingGroup)
                    siblingsByKey[sKey, default: []].append(row.item)
                }
                var indexInGroup: [SiblingKey: Int] = [:]
                for row in section.rows {
                    let sKey = SiblingKey(pagePath: row.item.pagePath, siblingGroup: row.item.siblingGroup)
                    let group = siblingsByKey[sKey] ?? []
                    let pos = indexInGroup[sKey, default: 0]
                    indexInGroup[sKey] = pos + 1
                    let up = pos > 0 ? group[pos - 1] : nil
                    let down = pos + 1 < group.count ? group[pos + 1] : nil
                    let neighbors = RowNeighbors(up: up, down: down, canMove: group.count >= 2)
                    baseFlatRows.append(.todo(
                        row: row,
                        sectionIndex: sectionIndex,
                        sectionTitle: section.page.title,
                        sectionPagePath: sectionPath,
                        isRecentlyCompleted: false,
                        neighbors: neighbors
                    ))
                }

                let noNeighbors = RowNeighbors(up: nil, down: nil, canMove: false)
                for row in section.recentlyCompletedRows {
                    baseFlatRows.append(.todo(
                        row: row,
                        sectionIndex: sectionIndex,
                        sectionTitle: section.page.title,
                        sectionPagePath: sectionPath,
                        isRecentlyCompleted: true,
                        neighbors: noNeighbors
                    ))
                }

                sectionEndIndexByPath[sectionPath] = baseFlatRows.count
            }
        }

        let model = PreparedModel(
            outline: outline,
            baseFlatRows: baseFlatRows,
            sectionEndIndexByPath: sectionEndIndexByPath,
            sectionByPath: sectionByPath
        )
        preparedCache.key = key
        preparedCache.model = model
        return model
    }

    private func displayFlatRows(from model: PreparedModel) -> [FlatRow] {
        let activeQuickAddPath = quickAddPagePath ?? focusedSectionPath
        guard let targetPath = activeQuickAddPath,
              let insertIndex = model.sectionEndIndexByPath[targetPath],
              let section = model.sectionByPath[targetPath],
              !store.folderUnavailable,
              !store.didFailSave(targetPath) else {
            return model.baseFlatRows
        }
        var rows = model.baseFlatRows
        let extraRow: FlatRow = (quickAddPagePath == targetPath)
            ? .quickAddEditor(section: section)
            : .quickAddButton(section: section)
        rows.insert(extraRow, at: insertIndex)
        return rows
    }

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
        initialSort: SortSpec? = nil,
        todoLayout: TodoViewLayout = .nested,
        editableTitle: ViewInlineTitle? = nil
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
        self.externalSort = initialSort
        self.todoLayout = todoLayout
        self.editableTitle = editableTitle
        _sortSpec = State(initialValue: initialSort ?? Self.loadInitialSort())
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

    private static func loadInitialSort() -> SortSpec {
        SortSpec.fromStoredTodoSort(sortPreferences.string(forKey: TodoSortStorage.storageKey))
    }

    private var deviceLabel: String {
        DevicePlatform.deviceName
    }

    private var effectiveSort: SortSpec {
        externalSort ?? sortSpec
    }

    var body: some View {
        let _ = store.todosRevisionTick
        let appearance = store.resolvedAppearance(forScopePath: "/").effective
        let prepared = cachedPreparedModel()
        let outline = prepared.outline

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
                        .tint(Color.spitiAccent)
                        .controlSize(.small)
                        .accessibilityIdentifier("todos-retry-save-button")
                    }
                }
            }

            if outline.sections.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("All Caught Up", systemImage: "checkmark.circle")
                    } description: {
                        Text("Unchecked checkboxes from your notes and contacts will appear here.")
                    } actions: {
                        Button("Open Notes", action: onJumpToNotes)
                            .buttonStyle(.borderedProminent)
                            .tint(Color.spitiAccent)
                            .accessibilityIdentifier("todos-empty-open-notes")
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
                                    Text(WorkspaceArchiveDisplay.titled(section.page.title, isArchived: store.isArchived(path: section.page.pagePath)))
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
                            .opacity(isSectionNonMatching ? ViewStickyRetention.nonMatchingOpacity : 1.0)
                        }
                        .buttonStyle(.plain)
                        .accessibilityValue(isSectionNonMatching ? "No longer matches filter" : "")
                        .accessibilityIdentifier("todo-list-row-\(section.page.pagePath)")
                    }
                }
            } else {
                let flatRows = displayFlatRows(from: prepared)
                let folderUnavailable = store.folderUnavailable
                let hasFailedSaves = !failedSaves.isEmpty
                let rowContext = TodoRowActionContext(
                    store: store,
                    activeScope: activeScope,
                    todoLayout: todoLayout,
                    appearance: appearance,
                    nonMatchingItemIDs: nonMatchingItemIDs,
                    focusedRowID: focusedRowID,
                    hasFailedSaves: hasFailedSaves,
                    horizontalSizeClass: horizontalSizeClass,
                    reduceMotion: reduceMotion,
                    editingRowText: $editingRowText,
                    focusedTodoFieldID: $focusedTodoFieldID,
                    duePickerRowID: $duePickerRowID,
                    duePickerDate: $duePickerDate,
                    quickAddText: $quickAddText,
                    quickAddFocusedPath: $quickAddFocusedPath,
                    onOpenPage: onOpenPage,
                    onOpenInlineLink: { target, sourcePath in
                        openInlineLink(target, from: sourcePath)
                    },
                    onBeginEdit: { row, sectionPagePath in
                        commitFocusedRowEdit()
                        let initialText = row.linkedNote?.title ?? row.item.rawContent
                        withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.82)) {
                            focusedRowID = row.id
                            focusedSectionPath = sectionPagePath
                            editingRowText = initialText
                            editingRowBaseline = initialText
                            editingRowItem = row.item
                        }
                        DispatchQueue.main.async {
                            focusedTodoFieldID = row.id
                        }
                    },
                    onSubmitEdit: {
                        commitFocusedRowEdit()
                        focusedTodoFieldID = nil
                        focusedRowID = nil
                    },
                    onToggle: { item in
                        let source = store.text(for: item.pagePath)
                        editBranch(item, action: .toggle, source: source)
                    },
                    onRemove: { item in
                        let source = store.text(for: item.pagePath)
                        editBranch(item, source: source)
                    },
                    onMoveTo: { item, targetItem in
                        let source = store.text(for: item.pagePath)
                        editBranch(item, action: .move(to: targetItem), source: source)
                    },
                    onOpenRow: { row in
                        openTodoRow(row)
                    },
                    onSetDueDate: { row, picked in
                        setDueDate(for: row, date: picked)
                    },
                    onStartQuickAdd: { pagePath in
                        quickAddText = ""
                        quickAddPagePath = pagePath
                        quickAddFocusedPath = pagePath
                    },
                    onSubmitQuickAdd: { pagePath in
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
                )
                Section {
                    ForEach(flatRows) { flatRow in
                        VStack(spacing: 0) {
                            TodoListRowCell(flatRow: flatRow, context: rowContext)
                        }
                        .navigationHoverTarget(todoHoverTarget(for: flatRow))
                        .listRowInsets(flatRow.rowInsets)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .deleteDisabled(true)
                        .moveDisabled(flatRow.isMoveDisabled(
                            folderUnavailable: folderUnavailable,
                            hasFailedSaves: hasFailedSaves,
                            didFailSave: store.didFailSave
                        ))
                    }
                    .onMove { moveFlatRows(in: flatRows, outline: outline, from: $0, to: $1) }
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
                            hiddenCompletedRow(row, appearance: appearance)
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
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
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
        .toolbar {
            if isActiveWorkspacePane, let onOpenTreeSheet {
                ToolbarItem(placement: .topBarLeading) {
                    WorkspaceSidebarDrawerButton(action: onOpenTreeSheet)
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
        .onChange(of: sortSpec) { _, next in
            Self.sortPreferences.set(next.encodedForStoredPreference(), forKey: TodoSortStorage.storageKey)
        }
        .onDisappear {
            undoDismissTask?.cancel()
            undoDismissTask = nil
        }
    }

    // MARK: - Page Sections & Todo Rows

    private func commitFocusedRowEdit() {
        guard let item = editingRowItem else { return }
        let baseline = editingRowBaseline
        editingRowItem = nil
        editingRowBaseline = ""
        let trimmed = editingRowText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != baseline else { return }
        if let linkedPath = store.index.checklistLinkedNote(item.linkTarget, from: item.pagePath)?.path,
           store.exists(linkedPath) {
            let childSource = store.text(for: linkedPath)
            let updatedChild = SegmentedDocumentCodec.updatingLeadingTitle(in: childSource, to: trimmed)
            store.edit(linkedPath, text: updatedChild)
            return
        }
        let source = store.text(for: item.pagePath)
        editBranch(item, action: .rename(trimmed), source: source)
    }

    private func setDueDate(for row: WorkspaceTodoOutline.Row, date: Date?) {
        let iso = date.map { NoteDocument.formatISODate($0) }
        if let linked = row.linkedNote {
            _ = try? store.setNoteProperty(
                atStoragePath: linked.path,
                key: "due",
                value: iso,
                propertyType: .date
            )
            return
        }
        guard let iso, let draft = store.pendingSubNote(for: row.item) else { return }
        let targetPath = store.proposedSubNotePath(for: draft)
        let baseText = "# \(draft.title)\n"
        let childText = (try? NoteDocument(baseText).settingProperty(key: "due", value: iso, propertyType: .date)) ?? baseText
        store.promotePendingSubNote(
            parentPath: draft.parentPath,
            block: draft.block,
            targetPath: targetPath,
            initialText: childText
        )
    }

    private func todoHoverTarget(for row: WorkspaceTodoOutline.Row) -> NavigationHoverTarget {
        let path = row.linkedNote?.path ?? row.item.pagePath
        return .note(
            id: "todo-row-\(row.id)",
            storagePath: path,
            catalog: store.pathCatalog,
            surface: .view,
            visibility: .modifiersOnly
        )
    }

    private func todoHoverTarget(for flatRow: FlatRow) -> NavigationHoverTarget? {
        guard case .todo(let row, _, _, _, _, _) = flatRow else { return nil }
        return todoHoverTarget(for: row)
    }

    private func openTodoRow(_ row: WorkspaceTodoOutline.Row) {
        let target = todoHoverTarget(for: row)
        #if targetEnvironment(macCatalyst)
        if let openResolvedNote {
            let placement = WorkspaceNavigationPolicy.resolveCurrentMacClick(
                capabilities: target.capabilities,
                surface: target.surface,
                excludedModifiers: target.excludedModifiers,
                hoverPreview: hoverPreview
            )
            if placement.disposition != .currentPane {
                let targetPath = row.linkedNote?.path ?? row.item.pagePath
                openResolvedNote(WorkspaceResolvedNoteTarget(path: targetPath), placement)
                return
            }
        }
        #endif
        if let linked = row.linkedNote {
            onOpenPage(linked.path)
        } else if let onOpenSubNote, let draft = store.pendingSubNote(for: row.item) {
            onOpenSubNote(draft)
        } else {
            onOpenPage(row.item.pagePath)
        }
    }

    private func openInlineLink(_ target: String, from sourcePath: String) {
        #if targetEnvironment(macCatalyst)
        let webLinkHandler = openWebLink
        #else
        let webLinkHandler: ((URL, OpenDisposition) -> Void)? = nil
        #endif
        WorkspaceNavigator.openWorkspaceLink(
            target,
            from: sourcePath,
            store: store,
            surface: .note,
            pluginNavigation: pluginNavigation,
            openURL: openURL,
            openWebLink: webLinkHandler,
            onOpenNote: { resolved, placement in
                #if targetEnvironment(macCatalyst)
                if placement.disposition != .currentPane, let openResolvedNote {
                    openResolvedNote(WorkspaceResolvedNoteTarget(path: resolved), placement)
                    return
                }
                #endif
                onOpenPage(resolved)
            }
        )
    }

    private func hiddenCompletedRow(_ row: WorkspaceTodoOutline.Row, appearance: AppearanceSettings) -> some View {
        let item = row.item
        let editable = !store.folderUnavailable
            && !store.didFailSave(item.pagePath)
        let sourceTitle = store.index.entry(forPath: item.pagePath)?.displayTitle ?? WorkspacePath.displayName(for: item.pagePath)
        let rowID = "completed-\(item.occurrenceIndex)"
        let hint = "Opens \(row.linkedNote?.title ?? sourceTitle)"

        return HStack(alignment: .top, spacing: 6) {
            Button {
                let source = store.text(for: item.pagePath)
                editBranch(item, action: .toggle, source: source)
            } label: {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!editable)
            .accessibilityLabel("Reopen \(row.displayTitle)")
            .accessibilityIdentifier("todo-checkbox-\(item.pagePath)-\(rowID)")

            VStack(alignment: .leading, spacing: 2) {
                ChecklistRowTextView(
                    content: row.content,
                    isStrikethrough: true,
                    appearance: appearance,
                    accentColor: Color.spitiAccent,
                    roster: store.roster,
                    storeID: ObjectIdentifier(store),
                    sourcePath: item.pagePath,
                    linkMetadataTick: store.linkMetadataTick,
                    linkPresentationRevision: store.pluginHost.linkPresentationInvalidator.revision,
                    resolveLinkPresentation: { store.linkPresentation(for: $0, from: item.pagePath) },
                    onOpenLink: { openInlineLink($0, from: item.pagePath) },
                    onTapNonLink: { openTodoRow(row) }
                )
                Text(sourceTitle)
                    .font(.caption)
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { openTodoRow(row) }
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .modifier(TodoRowAccessibilityModifier(
                combinesIntoButton: !row.content.mayContainInlineLinks,
                value: nil,
                hint: hint,
                identifier: "todo-row-\(item.pagePath)-\(rowID)"
            ))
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
                    let source = store.text(for: item.pagePath)
                    editBranch(item, source: source)
                } label: {
                    Label("Remove", systemImage: "trash")
                }
            }
        }
    }

    private func moveFlatRows(
        in flatRows: [FlatRow],
        outline: WorkspaceTodoOutline,
        from offsets: IndexSet,
        to destination: Int
    ) {
        guard offsets.count == 1, let start = offsets.first else { return }
        let targetIndex = start < destination ? destination - 1 : destination
        guard flatRows.indices.contains(start), flatRows.indices.contains(targetIndex) else { return }
        guard case .todo(let startRow, let startSectionIndex, _, _, false, _) = flatRows[start],
              case .todo(var target, let targetSectionIndex, _, _, false, _) = flatRows[targetIndex],
              startSectionIndex == targetSectionIndex,
              outline.sections.indices.contains(startSectionIndex) else {
            return
        }
        let sectionRows = outline.sections[startSectionIndex].rows
        let item = startRow.item
        while target.item.pagePath != item.pagePath || target.item.siblingGroup != item.siblingGroup {
            guard let parentID = target.parentID,
                  let parent = sectionRows.first(where: { $0.id == parentID }) else { return }
            target = parent
        }
        guard target.id != item.id else { return }
        let source = store.text(for: item.pagePath)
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
                .foregroundStyle(.secondary)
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

private struct TodoRowAccessibilityModifier: ViewModifier {
    let combinesIntoButton: Bool
    let value: String?
    let hint: String
    let identifier: String

    func body(content: Content) -> some View {
        let base = content
            .accessibilityElement(children: combinesIntoButton ? .combine : .contain)
            .accessibilityHint(hint)
            .accessibilityIdentifier(identifier)
        if combinesIntoButton {
            if let value {
                base
                    .accessibilityValue(value)
                    .accessibilityAddTraits(.isButton)
            } else {
                base.accessibilityAddTraits(.isButton)
            }
        } else if let value {
            base.accessibilityValue(value)
        } else {
            base
        }
    }
}

private struct TodoUnfocusedTextBody: View {
    let row: WorkspaceTodoOutline.Row
    let preview: String?
    let itemDueLabel: (text: String, isOverdue: Bool, isToday: Bool)?
    let appearance: AppearanceSettings
    let roster: HouseholdRoster?
    let storeID: ObjectIdentifier
    let linkMetadataTick: Int
    var linkPresentationRevision: Int = 0
    let accessibilityValue: String
    let accessibilityHint: String
    let accessibilityID: String
    let resolveLinkPresentation: (String) -> PluginLinkPresentation?
    let onOpenInlineLink: (String) -> Void
    let onTapNonLink: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ChecklistRowTextView(
                content: row.content,
                isStrikethrough: row.item.isChecked,
                appearance: appearance,
                accentColor: Color.spitiAccent,
                roster: roster,
                storeID: storeID,
                sourcePath: row.item.pagePath,
                linkMetadataTick: linkMetadataTick,
                linkPresentationRevision: linkPresentationRevision,
                resolveLinkPresentation: resolveLinkPresentation,
                onOpenLink: onOpenInlineLink,
                onTapNonLink: onTapNonLink
            )
            .padding(.top, 10)
            if let preview {
                Text(preview)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onTapNonLink)
            }
            if let itemDueLabel {
                ChecklistItemMetadataRow(
                    dueText: itemDueLabel.text,
                    isDueEmphasized: itemDueLabel.isOverdue || itemDueLabel.isToday
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(perform: onTapNonLink)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .modifier(TodoRowAccessibilityModifier(
            combinesIntoButton: !row.content.mayContainInlineLinks,
            value: accessibilityValue,
            hint: accessibilityHint,
            identifier: accessibilityID
        ))
    }
}

private final class TodoRowActionContext {
    let store: WorkspaceStore
    let activeScope: WorkspaceScope
    let todoLayout: TodoViewLayout
    let appearance: AppearanceSettings
    let nonMatchingItemIDs: Set<String>
    let focusedRowID: String?
    let hasFailedSaves: Bool
    let horizontalSizeClass: UserInterfaceSizeClass?
    let reduceMotion: Bool
    let editingRowText: Binding<String>
    let focusedTodoFieldID: FocusState<String?>.Binding
    let duePickerRowID: Binding<String?>
    let duePickerDate: Binding<Date>
    let quickAddText: Binding<String>
    let quickAddFocusedPath: FocusState<String?>.Binding
    let onOpenPage: (String) -> Void
    let onOpenInlineLink: (String, String) -> Void
    let onBeginEdit: (WorkspaceTodoOutline.Row, String) -> Void
    let onSubmitEdit: () -> Void
    let onToggle: (WorkspaceTodoItem) -> Void
    let onRemove: (WorkspaceTodoItem) -> Void
    let onMoveTo: (WorkspaceTodoItem, WorkspaceTodoItem) -> Void
    let onOpenRow: (WorkspaceTodoOutline.Row) -> Void
    let onSetDueDate: (WorkspaceTodoOutline.Row, Date?) -> Void
    let onStartQuickAdd: (String) -> Void
    let onSubmitQuickAdd: (String) -> Void

    init(
        store: WorkspaceStore,
        activeScope: WorkspaceScope,
        todoLayout: TodoViewLayout,
        appearance: AppearanceSettings,
        nonMatchingItemIDs: Set<String>,
        focusedRowID: String?,
        hasFailedSaves: Bool,
        horizontalSizeClass: UserInterfaceSizeClass?,
        reduceMotion: Bool,
        editingRowText: Binding<String>,
        focusedTodoFieldID: FocusState<String?>.Binding,
        duePickerRowID: Binding<String?>,
        duePickerDate: Binding<Date>,
        quickAddText: Binding<String>,
        quickAddFocusedPath: FocusState<String?>.Binding,
        onOpenPage: @escaping (String) -> Void,
        onOpenInlineLink: @escaping (String, String) -> Void,
        onBeginEdit: @escaping (WorkspaceTodoOutline.Row, String) -> Void,
        onSubmitEdit: @escaping () -> Void,
        onToggle: @escaping (WorkspaceTodoItem) -> Void,
        onRemove: @escaping (WorkspaceTodoItem) -> Void,
        onMoveTo: @escaping (WorkspaceTodoItem, WorkspaceTodoItem) -> Void,
        onOpenRow: @escaping (WorkspaceTodoOutline.Row) -> Void,
        onSetDueDate: @escaping (WorkspaceTodoOutline.Row, Date?) -> Void,
        onStartQuickAdd: @escaping (String) -> Void,
        onSubmitQuickAdd: @escaping (String) -> Void
    ) {
        self.store = store
        self.activeScope = activeScope
        self.todoLayout = todoLayout
        self.appearance = appearance
        self.nonMatchingItemIDs = nonMatchingItemIDs
        self.focusedRowID = focusedRowID
        self.hasFailedSaves = hasFailedSaves
        self.horizontalSizeClass = horizontalSizeClass
        self.reduceMotion = reduceMotion
        self.editingRowText = editingRowText
        self.focusedTodoFieldID = focusedTodoFieldID
        self.duePickerRowID = duePickerRowID
        self.duePickerDate = duePickerDate
        self.quickAddText = quickAddText
        self.quickAddFocusedPath = quickAddFocusedPath
        self.onOpenPage = onOpenPage
        self.onOpenInlineLink = onOpenInlineLink
        self.onBeginEdit = onBeginEdit
        self.onSubmitEdit = onSubmitEdit
        self.onToggle = onToggle
        self.onRemove = onRemove
        self.onMoveTo = onMoveTo
        self.onOpenRow = onOpenRow
        self.onSetDueDate = onSetDueDate
        self.onStartQuickAdd = onStartQuickAdd
        self.onSubmitQuickAdd = onSubmitQuickAdd
    }
}

private struct TodoListRowCell: View {
    let flatRow: TodosView.FlatRow
    let context: TodoRowActionContext

    var body: some View {
        switch flatRow {
        case .sectionHeader(_, let section):
            TodoSectionHeaderRow(
                section: section,
                activeScope: context.activeScope,
                index: context.store.index,
                onOpenPage: context.onOpenPage
            )
        case .todo(let row, _, let sectionTitle, let sectionPagePath, let isRecent, let neighbors):
            let editable = !context.store.folderUnavailable
                && (!context.hasFailedSaves || !context.store.didFailSave(row.item.pagePath))
            let isFocused = context.focusedRowID == row.id && !isRecent
            if isFocused {
                TodoFlatItemRow(
                    row: row,
                    sectionTitle: sectionTitle,
                    sectionPagePath: sectionPagePath,
                    effectiveDepth: context.todoLayout == .grouped ? 0 : row.depth,
                    isRecentlyCompleted: isRecent,
                    editable: editable,
                    isFocused: true,
                    isNonMatching: context.nonMatchingItemIDs.contains(row.item.id),
                    neighbors: neighbors,
                    store: context.store,
                    appearance: context.appearance,
                    horizontalSizeClass: context.horizontalSizeClass,
                    reduceMotion: context.reduceMotion,
                    editingRowText: context.editingRowText,
                    focusedTodoFieldID: context.focusedTodoFieldID,
                    duePickerRowID: context.duePickerRowID,
                    duePickerDate: context.duePickerDate,
                    onBeginEdit: {},
                    onSubmitEdit: context.onSubmitEdit,
                    onToggle: { context.onToggle(row.item) },
                    onRemove: { context.onRemove(row.item) },
                    onMoveTo: { context.onMoveTo(row.item, $0) },
                    onOpenRow: { context.onOpenRow(row) },
                    onOpenInlineLink: { context.onOpenInlineLink($0, row.item.pagePath) },
                    onSetDueDate: { context.onSetDueDate(row, $0) }
                )
            } else {
                TodoUnfocusedItemRow(
                    row: row,
                    sectionTitle: sectionTitle,
                    effectiveDepth: context.todoLayout == .grouped ? 0 : row.depth,
                    isRecentlyCompleted: isRecent,
                    editable: editable,
                    isNonMatching: context.nonMatchingItemIDs.contains(row.item.id),
                    neighbors: neighbors,
                    store: context.store,
                    appearance: context.appearance,
                    reduceMotion: context.reduceMotion,
                    onBeginEdit: { context.onBeginEdit(row, sectionPagePath) },
                    onToggle: { context.onToggle(row.item) },
                    onRemove: { context.onRemove(row.item) },
                    onMoveTo: { context.onMoveTo(row.item, $0) },
                    onOpenRow: { context.onOpenRow(row) },
                    onOpenInlineLink: { context.onOpenInlineLink($0, row.item.pagePath) }
                )
            }
        case .quickAddEditor(let section):
            let pagePath = section.page.pagePath
            HStack(alignment: .center, spacing: 6) {
                Image(systemName: "circle")
                    .font(.title3)
                    .foregroundStyle(Color(.tertiaryLabel))
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityHidden(true)

                TextField("", text: context.quickAddText)
                    .font(.body)
                    .focused(context.quickAddFocusedPath, equals: pagePath)
                    .submitLabel(.done)
                    .onSubmit {
                        context.onSubmitQuickAdd(pagePath)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .accessibilityLabel("New todo for \(section.page.title)")
                    .accessibilityIdentifier("todos-quick-add-field-\(pagePath)")
            }
        case .quickAddButton(let section):
            Button {
                context.onStartQuickAdd(section.page.pagePath)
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
            .accessibilityLabel("Add todo to \(section.page.title)")
            .accessibilityIdentifier("todos-quick-add-\(section.page.pagePath)")
        }
    }
}

struct TodoSectionHeaderRow: View {
    let section: WorkspaceTodoOutline.Section
    let activeScope: WorkspaceScope
    let index: WorkspaceIndex
    let onOpenPage: (String) -> Void

    var body: some View {
        let group = section.page
        let count = section.openCount
        let breadcrumb = activeScope.relativeBreadcrumb(for: group.pagePath, in: index)
        HStack(alignment: .center, spacing: 8) {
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
                        .layoutPriority(1)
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
}

private struct TodoUnfocusedItemRow: View {
    let row: WorkspaceTodoOutline.Row
    let sectionTitle: String
    let effectiveDepth: Int
    let isRecentlyCompleted: Bool
    let editable: Bool
    let isNonMatching: Bool
    let neighbors: TodosView.RowNeighbors
    let store: WorkspaceStore
    let appearance: AppearanceSettings
    let reduceMotion: Bool
    let onBeginEdit: () -> Void
    let onToggle: () -> Void
    let onRemove: () -> Void
    let onMoveTo: (WorkspaceTodoItem) -> Void
    let onOpenRow: () -> Void
    let onOpenInlineLink: (String) -> Void

    var body: some View {
        let item = row.item
        let preview = WorkspaceIndex.checklistPreview(for: row.linkedNote, itemTitle: row.displayTitle)
        let rowID = item.isChecked ? "completed-\(item.occurrenceIndex)" : "\(item.occurrenceIndex)"
        let sourceTitle = store.index.entry(forPath: item.pagePath)?.displayTitle ?? sectionTitle
        let itemDueLabel: (text: String, isOverdue: Bool, isToday: Bool)? = nil

        VStack(spacing: 0) {
            ChecklistItemRow(
                isChecked: item.isChecked,
            indentLevel: effectiveDepth,
            accent: Color.spitiAccent,
            isEditable: editable,
            isFocused: false,
            hasLinkedNote: row.linkedNote != nil,
            openAccessibilityLabel: "Open \(row.linkedNote?.title ?? sourceTitle)",
            checkboxAccessibilityLabel: item.isChecked ? "Reopen \(row.displayTitle)" : "Complete \(row.displayTitle)",
            checkboxAccessibilityID: "todo-checkbox-\(item.pagePath)-\(rowID)",
            detailsAccessibilityID: "todo-details-\(item.pagePath)-\(rowID)",
            onToggle: onToggle,
            onOpenDetails: onOpenRow
        ) {
            TodoUnfocusedTextBody(
                row: row,
                preview: preview,
                itemDueLabel: itemDueLabel,
                appearance: appearance,
                roster: store.roster,
                storeID: ObjectIdentifier(store),
                linkMetadataTick: store.linkMetadataTick,
                linkPresentationRevision: store.pluginHost.linkPresentationInvalidator.revision,
                accessibilityValue: [
                    row.parentTitle.map { "Child of \($0)" },
                    isNonMatching ? "No longer matches filter" : nil
                ].compactMap { $0 }.joined(separator: ", "),
                accessibilityHint: "Tap to edit or add to \(sectionTitle)",
                accessibilityID: "todo-row-\(item.pagePath)-\(rowID)",
                resolveLinkPresentation: { store.linkPresentation(for: $0, from: item.pagePath) },
                onOpenInlineLink: onOpenInlineLink,
                onTapNonLink: {
                    if editable && !isRecentlyCompleted {
                        onBeginEdit()
                    } else {
                        onOpenRow()
                    }
                }
            )
        } focusedContent: {
            EmptyView()
        }
        }
        .opacity(isNonMatching ? ViewStickyRetention.nonMatchingOpacity : 1.0)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isNonMatching)
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button(action: onOpenRow) {
                Label("Open", systemImage: "doc.text")
            }
            .tint(Color.spitiAccent)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if editable {
                Button(role: .destructive, action: onRemove) {
                    Label("Remove", systemImage: "trash")
                }
            }
        }
        .contextMenu {
            if editable {
                if let up = neighbors.up {
                    Button("Move Up", systemImage: "arrow.up") { onMoveTo(up) }
                }
                if let down = neighbors.down {
                    Button("Move Down", systemImage: "arrow.down") { onMoveTo(down) }
                }
                Button("Remove", systemImage: "trash", role: .destructive, action: onRemove)
            }
        }
        .accessibilityActions {
            if editable {
                if let up = neighbors.up {
                    Button("Move Up") { onMoveTo(up) }
                }
                if let down = neighbors.down {
                    Button("Move Down") { onMoveTo(down) }
                }
                Button("Remove", action: onRemove)
            }
        }
    }
}

private struct TodoFlatItemRow: View {
    let row: WorkspaceTodoOutline.Row
    let sectionTitle: String
    let sectionPagePath: String
    let effectiveDepth: Int
    let isRecentlyCompleted: Bool
    let editable: Bool
    let isFocused: Bool
    let isNonMatching: Bool
    let neighbors: TodosView.RowNeighbors
    let store: WorkspaceStore
    let appearance: AppearanceSettings
    let horizontalSizeClass: UserInterfaceSizeClass?
    let reduceMotion: Bool
    @Binding var editingRowText: String
    var focusedTodoFieldID: FocusState<String?>.Binding
    @Binding var duePickerRowID: String?
    @Binding var duePickerDate: Date
    let onBeginEdit: () -> Void
    let onSubmitEdit: () -> Void
    let onToggle: () -> Void
    let onRemove: () -> Void
    let onMoveTo: (WorkspaceTodoItem) -> Void
    let onOpenRow: () -> Void
    let onOpenInlineLink: (String) -> Void
    let onSetDueDate: (Date?) -> Void

    var body: some View {
        let item = row.item
        let preview = WorkspaceIndex.checklistPreview(for: row.linkedNote, itemTitle: row.displayTitle)
        let rowID = item.isChecked ? "completed-\(item.occurrenceIndex)" : "\(item.occurrenceIndex)"
        let sourceTitle = store.index.entry(forPath: item.pagePath)?.displayTitle ?? sectionTitle
        let itemDueDate: Date? = row.linkedNote.flatMap { entry in
            for key in entry.frontmatterProperties.keys.sorted() {
                guard let raw = entry.frontmatterProperties[key] else { continue }
                let type = store.propertyRegistry.resolvedType(forKey: key, sampleRawValue: raw)
                if type == .date || type == .datetime {
                    let parsed = PropertySchema.parseValue(raw, as: type)
                    if case .date(_, let d) = parsed { return d }
                    if case .datetime(_, let d, _) = parsed { return d }
                }
            }
            return nil
        }
        let itemDueLabel: (text: String, isOverdue: Bool, isToday: Bool)? = nil

        VStack(spacing: 0) {
            ChecklistItemRow(
                isChecked: item.isChecked,
            indentLevel: effectiveDepth,
            accent: Color.spitiAccent,
            isEditable: editable,
            isFocused: isFocused,
            hasLinkedNote: row.linkedNote != nil,
            openAccessibilityLabel: "Open \(row.linkedNote?.title ?? sourceTitle)",
            checkboxAccessibilityLabel: item.isChecked ? "Reopen \(row.displayTitle)" : "Complete \(row.displayTitle)",
            checkboxAccessibilityID: "todo-checkbox-\(item.pagePath)-\(rowID)",
            detailsAccessibilityID: "todo-details-\(item.pagePath)-\(rowID)",
            onToggle: onToggle,
            onOpenDetails: onOpenRow
        ) {
            if isFocused && editable {
                TextField("To-do", text: $editingRowText, axis: .vertical)
                    .font(.body)
                    .foregroundStyle(item.isChecked ? .secondary : .primary)
                    .strikethrough(item.isChecked)
                    .textFieldStyle(.plain)
                    .focused(focusedTodoFieldID, equals: row.id)
                    .submitLabel(.done)
                    .onSubmit(onSubmitEdit)
                    .padding(.top, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("todo-edit-field-\(item.pagePath)-\(rowID)")

                if let itemDueLabel {
                    ChecklistItemMetadataRow(
                        dueText: itemDueLabel.text,
                        isDueEmphasized: itemDueLabel.isOverdue || itemDueLabel.isToday
                    )
                }
            } else {
                TodoUnfocusedTextBody(
                    row: row,
                    preview: preview,
                    itemDueLabel: itemDueLabel,
                    appearance: appearance,
                    roster: store.roster,
                    storeID: ObjectIdentifier(store),
                    linkMetadataTick: store.linkMetadataTick,
                    linkPresentationRevision: store.pluginHost.linkPresentationInvalidator.revision,
                    accessibilityValue: [
                        row.parentTitle.map { "Child of \($0)" },
                        isNonMatching ? "No longer matches filter" : nil
                    ].compactMap { $0 }.joined(separator: ", "),
                    accessibilityHint: "Tap to edit or add to \(sectionTitle)",
                    accessibilityID: "todo-row-\(item.pagePath)-\(rowID)",
                    resolveLinkPresentation: { store.linkPresentation(for: $0, from: item.pagePath) },
                    onOpenInlineLink: onOpenInlineLink,
                    onTapNonLink: {
                        if editable && !isRecentlyCompleted {
                            onBeginEdit()
                        } else {
                            onOpenRow()
                        }
                    }
                )
            }
        } focusedContent: {
            if editable {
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
                            accent: .primary,
                            isPopover: horizontalSizeClass == .regular,
                            onSelectDate: { picked in
                                onSetDueDate(picked)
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
        }
        .opacity(isNonMatching ? ViewStickyRetention.nonMatchingOpacity : 1.0)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isNonMatching)
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button(action: onOpenRow) {
                Label("Open", systemImage: "doc.text")
            }
            .tint(Color.spitiAccent)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if editable {
                Button(role: .destructive, action: onRemove) {
                    Label("Remove", systemImage: "trash")
                }
            }
        }
        .contextMenu {
            if editable {
                if let up = neighbors.up {
                    Button("Move Up", systemImage: "arrow.up") { onMoveTo(up) }
                }
                if let down = neighbors.down {
                    Button("Move Down", systemImage: "arrow.down") { onMoveTo(down) }
                }
                Button("Remove", systemImage: "trash", role: .destructive, action: onRemove)
            }
        }
        .accessibilityActions {
            if editable {
                if let up = neighbors.up {
                    Button("Move Up") { onMoveTo(up) }
                }
                if let down = neighbors.down {
                    Button("Move Down") { onMoveTo(down) }
                }
                Button("Remove", action: onRemove)
            }
        }
    }
}
