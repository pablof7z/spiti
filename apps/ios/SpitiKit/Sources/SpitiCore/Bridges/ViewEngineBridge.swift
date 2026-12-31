import Foundation
import NotesPeer
import SpitiExtensionPoints

/// Strongly-typed bridge between Swift UI View/Sort models and the canonical Rust `ViewEngine`
/// (`crates/notes-peer/src/view_engine/`). Keeps all `NotesPeer` ViewEngine FFI imports and
/// record conversions inside `apps/ios/Spiti/Bridges/`.
public enum ViewEngineBridge {
    public struct EvalOptions {
        public var extraSearchText: String = ""
        public var restriction: FilterGroup? = nil
        public var currentMemberIDOverride: UUID? = nil
        public var currentMemberNamesOverride: Set<String> = []
        public var presenceOverride: [String: NotePresenceInfo]? = nil
        public var livePropertiesByPath: [String: [String: PropertyObservation]] = [:]
        public var availableLivePropertyKeys: [String] = []
        public var unseenPaths: Set<String> = []
        public var hiddenPathPrefixes: [String] = []
        public var includeHidden: Bool = false
        public var includeViewNotes: Bool = false
        public var excludingHostPath: String? = nil
        public var candidatePath: String? = nil
        public var stickyRetention: ViewStickyRetention.Input? = nil
        public var usesSort: Bool = true
        public var timeZone: TimeZone? = .current
        public var now: Date? = nil

        public init(
            extraSearchText: String = "",
            restriction: FilterGroup? = nil,
            currentMemberIDOverride: UUID? = nil,
            currentMemberNamesOverride: Set<String> = [],
            presenceOverride: [String: NotePresenceInfo]? = nil,
            livePropertiesByPath: [String: [String: PropertyObservation]] = [:],
            availableLivePropertyKeys: [String] = [],
            unseenPaths: Set<String> = [],
            hiddenPathPrefixes: [String] = [],
            includeHidden: Bool = false,
            includeViewNotes: Bool = false,
            excludingHostPath: String? = nil,
            candidatePath: String? = nil,
            stickyRetention: ViewStickyRetention.Input? = nil,
            usesSort: Bool = true,
            timeZone: TimeZone? = .current,
            now: Date? = nil
        ) {
            self.extraSearchText = extraSearchText
            self.restriction = restriction
            self.currentMemberIDOverride = currentMemberIDOverride
            self.currentMemberNamesOverride = currentMemberNamesOverride
            self.presenceOverride = presenceOverride
            self.livePropertiesByPath = livePropertiesByPath
            self.availableLivePropertyKeys = availableLivePropertyKeys
            self.unseenPaths = unseenPaths
            self.hiddenPathPrefixes = hiddenPathPrefixes
            self.includeHidden = includeHidden
            self.includeViewNotes = includeViewNotes
            self.excludingHostPath = excludingHostPath
            self.candidatePath = candidatePath
            self.stickyRetention = stickyRetention
            self.usesSort = usesSort
            self.timeZone = timeZone
            self.now = now
        }
    }

    public struct ResolvedEvaluation {
        public let resolvedView: WorkspaceView
        public let baseViewPath: String?
        public let hasInlineOverrides: Bool
        public let result: ViewEvaluationResult

        public init(
            resolvedView: WorkspaceView,
            baseViewPath: String?,
            hasInlineOverrides: Bool,
            result: ViewEvaluationResult
        ) {
            self.resolvedView = resolvedView
            self.baseViewPath = baseViewPath
            self.hasInlineOverrides = hasInlineOverrides
            self.result = result
        }
    }

    // MARK: - LocalNotes View Evaluation

    public static func evaluateView(
        notes: LocalNotes,
        view: WorkspaceView,
        options: EvalOptions = EvalOptions()
    ) -> ViewEvaluationResult {
        do {
            let ffiRes = try notes.evaluateView(
                view: toFfi(view),
                options: toFfi(options)
            )
            return fromFfi(ffiRes)
        } catch {
            return ViewEvaluationResult(
                entries: [],
                todoGroups: [],
                calendarItems: [],
                kanbanBoard: nil,
                matchingNotePaths: [],
                matchingCount: 0,
                hasUnread: false,
                executionError: mapError(error).localizedDescription
            )
        }
    }

    public static func evaluateViewAtPath(
        notes: LocalNotes,
        viewPath: String,
        options: EvalOptions = EvalOptions()
    ) throws -> ResolvedEvaluation {
        do {
            let ffiRes = try notes.evaluateViewAtPath(
                viewPath: viewPath,
                options: toFfi(options)
            )
            return ResolvedEvaluation(
                resolvedView: fromFfi(ffiRes.resolvedView),
                baseViewPath: ffiRes.baseViewPath,
                hasInlineOverrides: ffiRes.hasInlineOverrides,
                result: fromFfi(ffiRes.result)
            )
        } catch {
            throw mapError(error, viewPath: viewPath)
        }
    }

    public static func evaluateInlineView(
        notes: LocalNotes,
        hostPath: String,
        blockJSON: String,
        options: EvalOptions = EvalOptions()
    ) throws -> ResolvedEvaluation {
        do {
            let ffiRes = try notes.evaluateInlineView(
                hostPath: hostPath,
                blockJson: blockJSON,
                options: toFfi(options)
            )
            return ResolvedEvaluation(
                resolvedView: fromFfi(ffiRes.resolvedView),
                baseViewPath: ffiRes.baseViewPath,
                hasInlineOverrides: ffiRes.hasInlineOverrides,
                result: fromFfi(ffiRes.result)
            )
        } catch {
            throw mapError(error, viewPath: hostPath)
        }
    }

    public static func evaluateSidebarSummaries(
        notes: LocalNotes,
        views: [WorkspaceView],
        options: EvalOptions = EvalOptions()
    ) -> [String: (matchingCount: Int, hasUnread: Bool)] {
        guard !views.isEmpty else { return [:] }
        do {
            let ffiSummaries = try notes.evaluateSidebarSummaries(
                views: views.map(toFfi),
                options: toFfi(options)
            )
            var result: [String: (matchingCount: Int, hasUnread: Bool)] = [:]
            result.reserveCapacity(ffiSummaries.count)
            for summary in ffiSummaries {
                result[summary.viewId.lowercased()] = (
                    matchingCount: Int(summary.matchingCount),
                    hasUnread: summary.hasUnread
                )
            }
            return result
        } catch {
            return [:]
        }
    }

    public static func listViews(notes: LocalNotes) -> [WorkspaceView] {
        (try? notes.listViews().map(fromFfi)) ?? []
    }

    // MARK: - Free Functions (Sorting, Parsing, Serialization, Kanban, Live Deps)

    public static func sortItems(_ items: [SortableItem], by spec: SortSpec) -> [Int] {
        guard !items.isEmpty else { return [] }
        let ffiItems = items.map { item -> FfiSortableItem in
            var memberNames: [String: String] = [:]
            if let roster = item.roster {
                memberNames.reserveCapacity(roster.members.count * 2)
                for member in roster.members {
                    let uuidLower = member.id.uuidString.lowercased()
                    memberNames[uuidLower] = member.name
                    memberNames[member.id.uuidString] = member.name
                }
            }
            return FfiSortableItem(
                title: item.title,
                canonicalPath: item.canonicalPath,
                createdAtMs: item.createdAt.map { Int64(($0.timeIntervalSince1970 * 1000.0).rounded()) },
                updatedAtMs: item.updatedAt.map { Int64(($0.timeIntervalSince1970 * 1000.0).rounded()) },
                lastPresenceMs: item.lastPresence.map { Int64(($0.timeIntervalSince1970 * 1000.0).rounded()) },
                matchingCount: item.matchingCount.map { UInt32(max(0, $0)) },
                resolvedProperties: item.resolvedProperties ?? [:],
                memberDisplayNames: memberNames
            )
        }
        let indices = NotesPeer.sortItems(items: ffiItems, spec: toFfi(spec))
        return indices.map(Int.init)
    }

    public static func parseViewDocument(
        path: String,
        markdown: String,
        strict: Bool
    ) throws -> WorkspaceView {
        do {
            let ffi = try NotesPeer.parseViewDocument(path: path, markdown: markdown, strict: strict)
            return fromFfi(ffi)
        } catch {
            throw mapError(error, viewPath: path)
        }
    }

    public static func serializeViewDocument(
        _ view: WorkspaceView,
        existingMarkdown: String? = nil
    ) throws -> String {
        do {
            return try NotesPeer.serializeViewDocument(
                view: toFfi(view),
                existingMarkdown: existingMarkdown
            )
        } catch {
            throw mapError(error, viewPath: view.id)
        }
    }

    public static func parseInlineViewBlock(
        _ json: String,
        strict: Bool
    ) throws -> WorkspaceView {
        do {
            let ffi = try NotesPeer.parseInlineViewBlock(json: json, strict: strict)
            return fromFfi(ffi)
        } catch {
            throw mapError(error)
        }
    }

    public static func serializeInlineViewBlock(_ view: WorkspaceView) throws -> String {
        do {
            return try NotesPeer.serializeInlineViewBlock(view: toFfi(view))
        } catch {
            throw mapError(error, viewPath: view.id)
        }
    }

    public static func extractViewLiveDependencies(_ view: WorkspaceView) -> ViewLiveDependency {
        guard let ffi = try? NotesPeer.extractViewLiveDependencies(view: toFfi(view)) else {
            return .none
        }
        return ViewLiveDependency(
            referencedPropertyKeys: Set(ffi.referencedPropertyKeys),
            dependsOnPresenceInfo: ffi.dependsOnPresenceInfo,
            pathScopePrefixes: ffi.pathScopePrefixes
        )
    }

    public static func validateKanbanColumns(
        _ columns: [KanbanColumn],
        against viewFilter: FilterGroup
    ) -> [String: String] {
        (try? NotesPeer.validateKanbanColumns(
            columns: columns.map(toFfi),
            viewFilter: toFfi(viewFilter)
        )) ?? [:]
    }

    public static func extractKanbanWriteActions(for column: KanbanColumn) -> [KanbanColumnWriteAction] {
        guard let ffiActions = try? NotesPeer.extractKanbanWriteActions(column: toFfi(column)) else {
            return []
        }
        return ffiActions.map { action in
            switch action {
            case .setProperty(let key, let value):
                return .setProperty(key: key, value: value)
            case .removeProperty(let key):
                return .removeProperty(key: key)
            case .setPropertyToCurrentUser(let key):
                return .setPropertyToCurrentUser(key: key)
            case .addTags(let tags):
                return .addTags(tags)
            case .moveToDirectory(let directory):
                return .moveToDirectory(directory)
            }
        }
    }

    public static func parseSortSpec(_ raw: String, strict: Bool) throws -> SortSpec {
        do {
            let ffi = try NotesPeer.parseSortSpec(raw: raw, strict: strict)
            return fromFfi(ffi)
        } catch {
            throw mapError(error)
        }
    }

    // MARK: - Error Mapping

    private static func mapError(_ error: Error, viewPath: String = "") -> ViewQueryError {
        guard let engineError = error as? ViewEngineError else {
            return .invalid(error.localizedDescription)
        }
        switch engineError {
        case .InvalidQuery(let detail):
            return .invalid(detail)
        case .MissingView(_, let detail):
            return .invalid(detail)
        case .MissingBase(let missingPath, _):
            return .missingBase(view: viewPath, base: missingPath)
        case .ChainedBase(let basePath, _):
            return .chainedBase(view: viewPath, base: basePath)
        case .UnknownTimeZone(_, let detail):
            return .invalid(detail)
        case .Storage(let detail):
            return .invalid(detail)
        }
    }

    // MARK: - Swift -> FFI Conversions

    private static func toFfi(_ options: EvalOptions) -> FfiViewEvalOptions {
        let liveProps = options.livePropertiesByPath.map { (path, props) in
            FfiLiveNoteProperties(storagePath: path, properties: props)
        }
        let presenceOverride: [FfiNotePresence]? = options.presenceOverride.map { dict in
            dict.map { (path, info) in
                FfiNotePresence(
                    storagePath: path,
                    activeCount: UInt32(max(0, info.activeCount)),
                    lastSeenMs: Int64((info.lastSeenAt.timeIntervalSince1970 * 1000.0).rounded())
                )
            }
        }
        let sticky: FfiStickyRetentionInput? = options.stickyRetention.map { input in
            FfiStickyRetentionInput(
                retainedEntryPaths: input.retainedEntryPaths,
                retainedTodos: input.retainedTodos.map { todo in
                    FfiRetainedTodo(
                        id: todo.id,
                        pagePath: todo.pagePath,
                        displayText: todo.displayText,
                        lineLocation: UInt32(max(0, todo.lineLocation))
                    )
                },
                lastPageTodoSignatures: input.lastPageTodoSignatures.mapValues { sigs in
                    sigs.map { FfiPageTodoSignature(id: $0.id, displayText: $0.displayText) }
                },
                retainedCalendarItems: input.retainedCalendarItems.map { item in
                    FfiRetainedCalendarItem(id: item.id, pagePath: item.pagePath)
                }
            )
        }
        return FfiViewEvalOptions(
            extraSearchText: options.extraSearchText,
            restriction: options.restriction.map(toFfi),
            currentMemberIdOverride: options.currentMemberIDOverride?.uuidString,
            currentMemberNamesOverride: Array(options.currentMemberNamesOverride),
            presenceOverride: presenceOverride,
            liveProperties: liveProps,
            availableLivePropertyKeys: options.availableLivePropertyKeys,
            unseenPaths: Array(options.unseenPaths),
            hiddenPathPrefixes: options.hiddenPathPrefixes,
            includeHidden: options.includeHidden,
            includeViewNotes: options.includeViewNotes,
            excludingHostPath: options.excludingHostPath,
            candidatePath: options.candidatePath,
            stickyRetention: sticky,
            usesSort: options.usesSort,
            timeZone: options.timeZone?.identifier,
            nowMs: options.now.map { Int64(($0.timeIntervalSince1970 * 1000.0).rounded()) }
        )
    }

    private static func toFfi(_ view: WorkspaceView) -> FfiViewDocument {
        FfiViewDocument(
            id: view.id,
            title: view.title,
            icon: view.icon,
            extendsPath: view.extendsPath,
            filter: toFfi(view.filter),
            sort: toFfi(view.sort),
            viewAs: toFfi(view.viewAs),
            notesLayout: toFfi(view.notesLayout),
            todoLayout: toFfi(view.todoLayout),
            calendarLayout: toFfi(view.calendarLayout),
            kanbanConfig: view.kanbanConfig.map(toFfi),
            showMatchingCount: view.showMatchingCount,
            showUnreadIndicator: view.showUnreadIndicator,
            rowProperties: view.rowProperties?.map(\.rawValue)
        )
    }

    private static func toFfi(_ presentation: ViewPresentation) -> FfiViewPresentation {
        switch presentation {
        case .notes: return .notes
        case .todos: return .todos
        case .calendar: return .calendar
        case .contacts: return .contacts
        case .kanban: return .kanban
        }
    }

    private static func toFfi(_ layout: NotesViewLayout) -> FfiNotesViewLayout {
        switch layout {
        case .list: return .list
        case .cards: return .cards
        }
    }

    private static func toFfi(_ layout: TodoViewLayout) -> FfiTodoViewLayout {
        switch layout {
        case .nested: return .nested
        case .grouped: return .grouped
        case .list: return .list
        }
    }

    private static func toFfi(_ layout: CalendarViewLayout) -> FfiCalendarViewLayout {
        switch layout {
        case .month: return .month
        case .agenda: return .agenda
        }
    }

    private static func toFfi(_ spec: SortSpec) -> FfiSortSpec {
        FfiSortSpec(
            clauses: spec.clauses.map { clause in
                FfiSortClause(
                    key: toFfi(clause.key),
                    direction: clause.direction == .ascending ? .asc : .desc
                )
            },
            limit: spec.limit.map { UInt32(max(0, $0)) }
        )
    }

    private static func toFfi(_ key: SortKey) -> FfiSortKey {
        switch key {
        case .title: return .title
        case .createdAt: return .createdAt
        case .updatedAt: return .updatedAt
        case .lastPresence: return .lastPresence
        case .matchingCount: return .matchingCount
        case .property(let prop): return .property(key: prop)
        }
    }

    private static func toFfi(_ config: KanbanBoardConfig) -> FfiKanbanBoardConfig {
        FfiKanbanBoardConfig(
            columns: config.columns.map(toFfi),
            childNotes: {
                switch config.childNotes {
                case .separate: return .separate
                case .grouped: return .grouped
                case .hidden: return .hidden
                }
            }(),
            openTarget: config.openTarget.wireValue
        )
    }

    private static func toFfi(_ column: KanbanColumn) -> FfiKanbanColumn {
        FfiKanbanColumn(
            id: column.id,
            title: column.title,
            color: toFfi(column.color),
            startsFolded: column.startsFolded,
            isFallback: column.isFallback,
            filter: toFfi(column.filter),
            childPropertyKey: column.childPropertyKey
        )
    }

    private static func toFfi(_ color: KanbanColumnColor) -> FfiKanbanColumnColor {
        switch color {
        case .blue: return .blue
        case .indigo: return .indigo
        case .purple: return .purple
        case .pink: return .pink
        case .red: return .red
        case .orange: return .orange
        case .yellow: return .yellow
        case .green: return .green
        case .teal: return .teal
        case .slate: return .slate
        }
    }

    private static func toFfi(_ group: FilterGroup) -> FfiFilterTree {
        var groups: [FfiFilterGroupNode] = []
        var rules: [FfiFilterRuleNode] = []

        func visit(_ g: FilterGroup) -> UInt32 {
            let myIndex = UInt32(groups.count)
            groups.append(FfiFilterGroupNode(
                id: g.id,
                matchMode: g.match == .all ? .all : .any,
                children: []
            ))
            var childRefs: [FfiFilterChildRef] = []
            childRefs.reserveCapacity(g.children.count)
            for child in g.children {
                switch child {
                case .group(let sub):
                    let subIdx = visit(sub)
                    childRefs.append(.group(index: subIdx))
                case .rule(let r):
                    let ruleIdx = UInt32(rules.count)
                    rules.append(toFfi(r))
                    childRefs.append(.rule(index: ruleIdx))
                }
            }
            groups[Int(myIndex)].children = childRefs
            return myIndex
        }

        let rootIndex = visit(group)
        return FfiFilterTree(rootGroupIndex: rootIndex, groups: groups, rules: rules)
    }

    private static func toFfi(_ rule: FilterRule) -> FfiFilterRuleNode {
        let field: FfiFilterField = {
            switch rule.field {
            case .type: return .type
            case .status: return .status
            case .mentions: return .mentions
            case .path: return .path
            case .tags: return .tags
            case .createdAt: return .createdAt
            case .updatedAt: return .updatedAt
            case .presence: return .presence
            case .lastPresence: return .lastPresence
            case .text: return .text
            case .property(let key): return .property(key: key)
            }
        }()
        let op: FfiFilterOperator = {
            switch rule.op {
            case .equals: return .equals
            case .notEquals: return .notEquals
            case .inList: return .inList
            case .notInList: return .notInList
            case .startsWith: return .startsWith
            case .contains: return .contains
            case .lessThan: return .lessThan
            case .lessThanOrEqual: return .lessThanOrEqual
            case .greaterThan: return .greaterThan
            case .greaterThanOrEqual: return .greaterThanOrEqual
            case .exists: return .exists
            case .isEmpty: return .isEmpty
            }
        }()
        let value: FfiFilterValue = {
            switch rule.value {
            case .none:
                return .none
            case .string(let s):
                return .str(value: s)
            case .stringList(let values):
                return .stringList(values: values)
            case .boundedPaths(let bounded):
                return .boundedPaths(paths: bounded.paths, maxDepth: bounded.maxDepth)
            case .date(let d):
                let ffiDate: FfiFilterDateValue = {
                    switch d {
                    case .absolute(let iso):
                        return .absolute(iso: iso)
                    case .relativeDays(let days):
                        return .relativeDays(days: Int32(days))
                    case .relative(let amount, let unit, let direction):
                        let ffiUnit: FfiRelativeDateUnit = {
                            switch unit {
                            case .minutes: return .minutes
                            case .hours: return .hours
                            case .days: return .days
                            case .weeks: return .weeks
                            case .months: return .months
                            }
                        }()
                        let ffiDir: FfiRelativeDateDirection = direction == .ago ? .ago : .fromNow
                        return .relative(amount: UInt32(max(0, amount)), unit: ffiUnit, direction: ffiDir)
                    case .window(let w):
                        return .window(
                            direction: w.direction == .past ? .past : .next,
                            days: UInt32(max(0, w.days))
                        )
                    case .preset(let p):
                        let ffiPreset: FfiDateFilterPreset = {
                            switch p {
                            case .overdue: return .overdue
                            case .today: return .today
                            case .next7Days: return .next7Days
                            case .past7Days: return .past7Days
                            case .hasDate: return .hasDate
                            }
                        }()
                        return .preset(preset: ffiPreset)
                    }
                }()
                return .date(value: ffiDate)
            }
        }()
        return FfiFilterRuleNode(id: rule.id, field: field, op: op, value: value)
    }

    // MARK: - FFI -> Swift Conversions

    private static func fromFfi(_ doc: FfiViewDocument) -> WorkspaceView {
        WorkspaceView(
            id: doc.id,
            title: doc.title,
            icon: doc.icon,
            extendsPath: doc.extendsPath,
            filter: fromFfi(doc.filter),
            sort: fromFfi(doc.sort),
            viewAs: fromFfi(doc.viewAs),
            notesLayout: fromFfi(doc.notesLayout),
            todoLayout: fromFfi(doc.todoLayout),
            calendarLayout: fromFfi(doc.calendarLayout),
            kanbanConfig: doc.kanbanConfig.map(fromFfi),
            showMatchingCount: doc.showMatchingCount,
            showUnreadIndicator: doc.showUnreadIndicator,
            rowProperties: doc.rowProperties?.map(RowPropertyKey.init(rawValue:))
        )
    }

    private static func fromFfi(_ presentation: FfiViewPresentation) -> ViewPresentation {
        switch presentation {
        case .notes: return .notes
        case .todos: return .todos
        case .calendar: return .calendar
        case .contacts: return .contacts
        case .kanban: return .kanban
        }
    }

    private static func fromFfi(_ layout: FfiNotesViewLayout) -> NotesViewLayout {
        switch layout {
        case .list: return .list
        case .cards: return .cards
        }
    }

    private static func fromFfi(_ layout: FfiTodoViewLayout) -> TodoViewLayout {
        switch layout {
        case .nested: return .nested
        case .grouped: return .grouped
        case .list: return .list
        }
    }

    private static func fromFfi(_ layout: FfiCalendarViewLayout) -> CalendarViewLayout {
        switch layout {
        case .month: return .month
        case .agenda: return .agenda
        }
    }

    private static func fromFfi(_ spec: FfiSortSpec) -> SortSpec {
        let clauses = spec.clauses.map { clause in
            SortClause(
                key: fromFfi(clause.key),
                direction: clause.direction == .asc ? .ascending : .descending
            )
        }
        return SortSpec(clauses: clauses, limit: spec.limit.map(Int.init))
    }

    private static func fromFfi(_ key: FfiSortKey) -> SortKey {
        switch key {
        case .title: return .title
        case .createdAt: return .createdAt
        case .updatedAt: return .updatedAt
        case .lastPresence: return .lastPresence
        case .matchingCount: return .matchingCount
        case .property(let prop): return .property(prop)
        }
    }

    private static func fromFfi(_ config: FfiKanbanBoardConfig) -> KanbanBoardConfig {
        let childNotes: KanbanChildNotesMode = {
            switch config.childNotes {
            case .separate: return .separate
            case .grouped: return .grouped
            case .hidden: return .hidden
            }
        }()
        let openTarget = DispositionKind(wireValue: config.openTarget) ?? KanbanOpenTargets.defaultDisposition
        return KanbanBoardConfig(
            columns: config.columns.map(fromFfi),
            childNotes: childNotes,
            openTarget: openTarget
        )
    }

    private static func fromFfi(_ column: FfiKanbanColumn) -> KanbanColumn {
        KanbanColumn(
            id: column.id,
            title: column.title,
            color: fromFfi(column.color),
            startsFolded: column.startsFolded,
            isFallback: column.isFallback,
            filter: column.isFallback ? FilterGroup() : fromFfi(column.filter),
            childPropertyKey: column.childPropertyKey
        )
    }

    private static func fromFfi(_ color: FfiKanbanColumnColor) -> KanbanColumnColor {
        switch color {
        case .blue: return .blue
        case .indigo: return .indigo
        case .purple: return .purple
        case .pink: return .pink
        case .red: return .red
        case .orange: return .orange
        case .yellow: return .yellow
        case .green: return .green
        case .teal: return .teal
        case .slate: return .slate
        }
    }

    private static func fromFfi(_ tree: FfiFilterTree) -> FilterGroup {
        guard !tree.groups.isEmpty else { return FilterGroup(id: "where") }
        var visiting = Set<UInt32>()

        func build(_ idx: UInt32) -> FilterGroup {
            guard !visiting.contains(idx), Int(idx) < tree.groups.count else {
                return FilterGroup(id: "where")
            }
            visiting.insert(idx)
            defer { visiting.remove(idx) }
            let node = tree.groups[Int(idx)]
            var children: [FilterNode] = []
            children.reserveCapacity(node.children.count)
            for child in node.children {
                switch child {
                case .group(let subIdx):
                    children.append(.group(build(subIdx)))
                case .rule(let ruleIdx):
                    if Int(ruleIdx) < tree.rules.count {
                        children.append(.rule(fromFfi(tree.rules[Int(ruleIdx)])))
                    }
                }
            }
            return FilterGroup(
                id: node.id,
                match: node.matchMode == .all ? .all : .any,
                children: children
            )
        }

        return build(tree.rootGroupIndex)
    }

    private static func fromFfi(_ rule: FfiFilterRuleNode) -> FilterRule {
        let field: FilterField = {
            switch rule.field {
            case .type: return .type
            case .status: return .status
            case .mentions: return .mentions
            case .path: return .path
            case .tags: return .tags
            case .createdAt: return .createdAt
            case .updatedAt: return .updatedAt
            case .presence: return .presence
            case .lastPresence: return .lastPresence
            case .text: return .text
            case .property(let key): return .property(key)
            }
        }()
        let op: FilterOperator = {
            switch rule.op {
            case .equals: return .equals
            case .notEquals: return .notEquals
            case .inList: return .inList
            case .notInList: return .notInList
            case .startsWith: return .startsWith
            case .contains: return .contains
            case .lessThan: return .lessThan
            case .lessThanOrEqual: return .lessThanOrEqual
            case .greaterThan: return .greaterThan
            case .greaterThanOrEqual: return .greaterThanOrEqual
            case .exists: return .exists
            case .isEmpty: return .isEmpty
            }
        }()
        let value: FilterValue = {
            switch rule.value {
            case .none:
                return .none
            case .str(let s):
                return .string(s)
            case .stringList(let values):
                return .stringList(values)
            case .boundedPaths(let paths, let maxDepth):
                return .boundedPaths(BoundedPathFilter(paths: paths, maxDepth: maxDepth))
            case .date(let d):
                let dateVal: FilterDateValue = {
                    switch d {
                    case .absolute(let iso):
                        return .absolute(iso)
                    case .relativeDays(let days):
                        return .relativeDays(Int(days))
                    case .relative(let amount, let unit, let direction):
                        let swiftUnit: RelativeDateUnit = {
                            switch unit {
                            case .minutes: return .minutes
                            case .hours: return .hours
                            case .days: return .days
                            case .weeks: return .weeks
                            case .months: return .months
                            }
                        }()
                        let swiftDir: RelativeDateDirection = direction == .ago ? .ago : .fromNow
                        return .relative(amount: Int(amount), unit: swiftUnit, direction: swiftDir)
                    case .window(let direction, let days):
                        return .window(RelativeDateWindow(
                            direction: direction == .past ? .past : .next,
                            days: Int(days)
                        ))
                    case .preset(let preset):
                        let swiftPreset: DateFilterPreset = {
                            switch preset {
                            case .overdue: return .overdue
                            case .today: return .today
                            case .next7Days: return .next7Days
                            case .past7Days: return .past7Days
                            case .hasDate: return .hasDate
                            }
                        }()
                        return .preset(swiftPreset)
                    }
                }()
                return .date(dateVal)
            }
        }()
        return FilterRule(id: rule.id, field: field, op: op, value: value)
    }

    private static func fromFfi(_ entry: FfiViewEntry) -> WorkspaceEntrySummary {
        WorkspaceEntrySummary(
            path: entry.storagePath,
            title: entry.title,
            preview: entry.preview,
            updatedAt: Date(timeIntervalSince1970: Double(entry.updatedAtMs) / 1000.0),
            tags: entry.tags,
            documentKind: entry.documentKind,
            directoryLabel: entry.directoryLabel,
            icon: entry.icon,
            isPinned: entry.isPinned,
            shortDescription: entry.shortDescription,
            description: entry.description,
            createdAt: entry.createdAtMs.map { Date(timeIntervalSince1970: Double($0) / 1000.0) },
            frontmatterProperties: entry.frontmatterProperties,
            isDirectlyArchived: entry.isArchived
        )
    }

    private static func fromFfi(_ todo: FfiViewTodoItem) -> WorkspaceTodoItem {
        WorkspaceTodoItem(
            id: todo.id,
            pagePath: todo.pagePath,
            lineLocation: Int(todo.lineLocation),
            occurrenceIndex: Int(todo.occurrenceIndex),
            indentLevel: Int(todo.indentLevel),
            rawLineText: todo.rawLineText,
            rawContent: todo.rawContent,
            displayText: todo.displayText,
            isChecked: todo.isChecked,
            parentID: todo.parentId,
            siblingGroup: todo.siblingGroup,
            linkTarget: todo.linkTarget
        )
    }

    private static func fromFfi(_ group: FfiViewTodoPageGroup) -> WorkspaceTodoPageGroup {
        WorkspaceTodoPageGroup(
            pagePath: group.pagePath,
            title: group.title,
            icon: group.icon,
            documentKind: group.documentKind,
            directoryLabel: group.directoryLabel,
            updatedAt: Date(timeIntervalSince1970: Double(group.updatedAtMs) / 1000.0),
            items: group.items.map(fromFfi),
            completedItems: group.completedItems.map(fromFfi)
        )
    }

    private static func fromFfi(_ item: FfiViewCalendarItem) -> WorkspaceCalendarItem {
        WorkspaceCalendarItem(
            id: item.id,
            pagePath: item.pagePath,
            title: item.title,
            icon: item.icon,
            documentKind: item.documentKind,
            directoryLabel: item.directoryLabel,
            updatedAt: Date(timeIntervalSince1970: Double(item.updatedAtMs) / 1000.0),
            propertyKey: item.propertyKey,
            propertyType: PropertyType(ffi: item.propertyType),
            startDate: Date(timeIntervalSince1970: Double(item.startMs) / 1000.0),
            endDate: Date(timeIntervalSince1970: Double(item.endMs) / 1000.0),
            isAllDay: item.isAllDay
        )
    }

    private static func fromFfi(_ res: FfiViewEvaluationResult) -> ViewEvaluationResult {
        let board: KanbanBoardResult? = res.kanbanBoard.map { ffiBoard in
            KanbanBoardResult(
                buckets: ffiBoard.buckets.map { b in
                    KanbanColumnBucket(
                        id: b.id,
                        column: b.column.map(fromFfi),
                        title: b.title,
                        color: fromFfi(b.color),
                        isCatchAll: b.isCatchAll,
                        startsFolded: b.startsFolded,
                        cards: b.cards.map { c in
                            KanbanCardItem(
                                entry: fromFfi(c.entry),
                                children: c.children.map { ch in
                                    KanbanChildCardItem(
                                        entry: fromFfi(ch.entry),
                                        propertyValue: ch.propertyValue
                                    )
                                }
                            )
                        }
                    )
                },
                totalVisibleCount: Int(ffiBoard.totalVisibleCount)
            )
        }
        let signatures = res.pageTodoSignatures.mapValues { sigs in
            sigs.map { ViewStickyRetention.PageTodoSignature(id: $0.id, displayText: $0.displayText) }
        }
        return ViewEvaluationResult(
            entries: res.entries.map(fromFfi),
            todoGroups: res.todoGroups.map(fromFfi),
            calendarItems: res.calendarItems.map(fromFfi),
            kanbanBoard: board,
            matchingNotePaths: Set(res.matchingNotePaths),
            matchingCount: Int(res.matchingCount),
            hasUnread: res.hasUnread,
            nonMatchingEntryPaths: Set(res.nonMatchingEntryPaths),
            nonMatchingTodoIDs: Set(res.nonMatchingTodoIds),
            nonMatchingTodoGroupPaths: Set(res.nonMatchingTodoGroupPaths),
            nonMatchingCalendarIDs: Set(res.nonMatchingCalendarIds),
            pageTodoSignatures: signatures,
            executionError: res.executionError
        )
    }
}
