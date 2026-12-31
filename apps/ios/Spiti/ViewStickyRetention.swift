import Foundation

/// Pure session-scoped sticky-retention tracker for filtered views.
/// Stores last-seen item IDs and per-page todo signatures across renders and passes them into
/// Rust `ViewEngine` (`FfiStickyRetentionInput`), which performs exact 3-pass todo reconciliation,
/// 2-pass calendar reconciliation, entry pruning, unioning, and canonical sorting.
struct ViewStickyRetention: Equatable {
    static let nonMatchingOpacity: Double = 0.55

    struct ResetKey: Equatable {
        let viewID: String
        let filter: FilterGroup
        let viewAs: ViewPresentation
        let searchQuery: String
        let kanbanConfig: KanbanBoardConfig?
        let layoutScope: WorkspaceLayoutScope

        init(
            viewID: String,
            filter: FilterGroup,
            viewAs: ViewPresentation,
            searchQuery: String = "",
            kanbanConfig: KanbanBoardConfig? = nil,
            layoutScope: WorkspaceLayoutScope = .fullVault
        ) {
            self.viewID = viewID
            self.filter = filter
            self.viewAs = viewAs
            self.searchQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            self.kanbanConfig = viewAs == .kanban ? kanbanConfig : nil
            self.layoutScope = layoutScope
        }
    }

    struct RetainedTodo: Equatable, Hashable {
        var id: String
        let pagePath: String
        var displayText: String
        var lineLocation: Int
    }

    struct RetainedCalendarItem: Equatable, Hashable {
        var id: String
        let pagePath: String
    }

    struct PageTodoSignature: Equatable, Hashable {
        let id: String
        let displayText: String
    }

    struct Input: Equatable {
        let retainedEntryPaths: [String]
        let retainedTodos: [RetainedTodo]
        let lastPageTodoSignatures: [String: [PageTodoSignature]]
        let retainedCalendarItems: [RetainedCalendarItem]

        var isEmpty: Bool {
            retainedEntryPaths.isEmpty && retainedTodos.isEmpty && retainedCalendarItems.isEmpty
        }
    }

    struct Resolved {
        let entries: [WorkspaceEntrySummary]
        let nonMatchingEntryPaths: Set<String>
        let allowedTodoItemIDs: Set<String>
        let nonMatchingTodoItemIDs: Set<String>
        let todoGroups: [WorkspaceTodoPageGroup]
        let nonMatchingTodoGroupPaths: Set<String>
        let calendarItems: [WorkspaceCalendarItem]
        let nonMatchingCalendarItemIDs: Set<String>

        init(evaluation: ViewEvaluationResult) {
            self.entries = evaluation.entries
            self.nonMatchingEntryPaths = evaluation.nonMatchingEntryPaths
            let allTodoIDs = Set(evaluation.todoGroups.flatMap(\.allItems).map(\.id))
            self.nonMatchingTodoItemIDs = evaluation.nonMatchingTodoIDs
            self.allowedTodoItemIDs = allTodoIDs.union(evaluation.nonMatchingTodoIDs)
            self.todoGroups = evaluation.todoGroups
            self.nonMatchingTodoGroupPaths = evaluation.nonMatchingTodoGroupPaths
            self.calendarItems = evaluation.calendarItems
            self.nonMatchingCalendarItemIDs = evaluation.nonMatchingCalendarIDs
        }

        func isEmpty(for presentation: ViewPresentation) -> Bool {
            switch presentation {
            case .todos:
                return allowedTodoItemIDs.isEmpty
            case .calendar:
                return calendarItems.isEmpty
            case .notes, .contacts, .kanban:
                return entries.isEmpty
            }
        }
    }

    private(set) var resetKey: ResetKey?
    private(set) var seenTodos: [RetainedTodo] = []
    private(set) var seenEntryPaths: Set<String> = []
    private(set) var seenCalendarItems: [RetainedCalendarItem] = []
    private(set) var lastPageTodoSignatures: [String: [PageTodoSignature]] = [:]

    /// Returns the sticky-retention snapshot to send to Rust `ViewEngine` when still in the same session.
    func input(for key: ResetKey) -> Input? {
        guard resetKey == key else { return nil }
        let snapshot = Input(
            retainedEntryPaths: Array(seenEntryPaths),
            retainedTodos: seenTodos,
            lastPageTodoSignatures: lastPageTodoSignatures,
            retainedCalendarItems: seenCalendarItems
        )
        return snapshot.isEmpty ? nil : snapshot
    }

    /// Updates session state from the latest Rust `ViewEvaluationResult`.
    /// Because Rust already reconciled, pruned deleted items, and unioned surviving retained + live matches,
    /// `evaluation` directly holds the next retained sets and per-page todo signatures.
    mutating func sync(with evaluation: ViewEvaluationResult, key: ResetKey) {
        resetKey = key
        seenEntryPaths = Set(evaluation.entries.map { $0.path.lowercased() })
        var nextTodos = evaluation.todoGroups.flatMap(\.allItems).map {
            RetainedTodo(
                id: $0.id,
                pagePath: $0.pagePath.lowercased(),
                displayText: $0.displayText,
                lineLocation: $0.lineLocation
            )
        }
        var seenTodoIDs = Set(nextTodos.map(\.id))
        if !evaluation.nonMatchingTodoIDs.isEmpty {
            for (lowerPagePath, signatures) in evaluation.pageTodoSignatures {
                for sig in signatures where evaluation.nonMatchingTodoIDs.contains(sig.id) && !seenTodoIDs.contains(sig.id) {
                    let loc = sig.id.split(separator: "#").last.flatMap { Int($0) } ?? 0
                    nextTodos.append(RetainedTodo(
                        id: sig.id,
                        pagePath: lowerPagePath,
                        displayText: sig.displayText,
                        lineLocation: loc
                    ))
                    seenTodoIDs.insert(sig.id)
                }
            }
        }
        seenTodos = nextTodos
        seenCalendarItems = evaluation.calendarItems.map {
            RetainedCalendarItem(id: $0.id, pagePath: $0.pagePath.lowercased())
        }
        lastPageTodoSignatures = evaluation.pageTodoSignatures
    }

    mutating func clear() {
        resetKey = nil
        seenTodos.removeAll()
        seenEntryPaths.removeAll()
        seenCalendarItems.removeAll()
        lastPageTodoSignatures.removeAll()
    }
}
