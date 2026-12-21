import Foundation

struct KanbanChildCardItem: Equatable, Identifiable {
    let entry: WorkspaceEntrySummary
    let propertyValue: String?

    var id: String { entry.id }
}

struct KanbanCardItem: Equatable, Identifiable {
    let entry: WorkspaceEntrySummary
    let children: [KanbanChildCardItem]

    var id: String { entry.id }
}

struct KanbanColumnBucket: Equatable, Identifiable {
    let id: String
    let column: KanbanColumn?
    let title: String
    let color: KanbanColumnColor
    let isCatchAll: Bool
    let startsFolded: Bool
    let cards: [KanbanCardItem]

    var entries: [WorkspaceEntrySummary] {
        cards.map(\.entry)
    }

    init(
        id: String,
        column: KanbanColumn?,
        title: String,
        color: KanbanColumnColor,
        isCatchAll: Bool,
        startsFolded: Bool,
        cards: [KanbanCardItem]
    ) {
        self.id = id
        self.column = column
        self.title = title
        self.color = color
        self.isCatchAll = isCatchAll
        self.startsFolded = startsFolded
        self.cards = cards
    }

    init(
        id: String,
        column: KanbanColumn?,
        title: String,
        color: KanbanColumnColor,
        isCatchAll: Bool,
        startsFolded: Bool,
        entries: [WorkspaceEntrySummary]
    ) {
        self.init(
            id: id,
            column: column,
            title: title,
            color: color,
            isCatchAll: isCatchAll,
            startsFolded: startsFolded,
            cards: entries.map { KanbanCardItem(entry: $0, children: []) }
        )
    }
}

struct KanbanBoardResult: Equatable {
    let buckets: [KanbanColumnBucket]
    let totalVisibleCount: Int

    static let empty = KanbanBoardResult(buckets: [], totalVisibleCount: 0)
}

struct ViewEvaluationResult: Equatable {
    let entries: [WorkspaceEntrySummary]
    let todoGroups: [WorkspaceTodoPageGroup]
    let calendarItems: [WorkspaceCalendarItem]
    let kanbanBoard: KanbanBoardResult?
    let matchingNotePaths: Set<String>
    let matchingCount: Int
    let hasUnread: Bool

    init(
        entries: [WorkspaceEntrySummary],
        todoGroups: [WorkspaceTodoPageGroup],
        calendarItems: [WorkspaceCalendarItem],
        kanbanBoard: KanbanBoardResult? = nil,
        matchingNotePaths: Set<String>,
        matchingCount: Int,
        hasUnread: Bool
    ) {
        self.entries = entries
        self.todoGroups = todoGroups
        self.calendarItems = calendarItems
        self.kanbanBoard = kanbanBoard
        self.matchingNotePaths = matchingNotePaths
        self.matchingCount = matchingCount
        self.hasUnread = hasUnread
    }

    static let empty = ViewEvaluationResult(
        entries: [],
        todoGroups: [],
        calendarItems: [],
        kanbanBoard: nil,
        matchingNotePaths: [],
        matchingCount: 0,
        hasUnread: false
    )
}

enum ViewEvaluator {
    struct Context {
        let index: WorkspaceIndex
        let textForPath: (String) -> String
        let currentMemberID: UUID?
        let roster: HouseholdRoster?
        let currentMemberNames: Set<String>
        let unseenPaths: Set<String>
        let presenceByPath: [String: NotePresenceInfo]
        let computedPropertiesByPath: [String: [String: String]]
        let ownedPropertyKeys: Set<String>
        let propertyRegistry: PropertyRegistry
        let now: Date
        let calendar: Calendar
        let includeHidden: Bool
        let isScopeHidden: ((String) -> Bool)?
        let resolvedPropertiesByPath: [String: [String: String]]
        let unavailablePropertyKeys: Set<String>

        init(
            index: WorkspaceIndex,
            textForPath: @escaping (String) -> String,
            currentMemberID: UUID?,
            roster: HouseholdRoster? = nil,
            currentMemberNames: Set<String> = [],
            unseenPaths: Set<String> = [],
            presenceByPath: [String: NotePresenceInfo] = [:],
            computedPropertiesByPath: [String: [String: String]] = [:],
            ownedPropertyKeys: Set<String> = [],
            propertyRegistry: PropertyRegistry = .empty,
            now: Date = Date(),
            calendar: Calendar = .current,
            includeHidden: Bool = false,
            isScopeHidden: ((String) -> Bool)? = nil,
            resolvedPropertiesByPath: [String: [String: String]] = [:],
            unavailablePropertyKeys: Set<String> = []
        ) {
            self.index = index
            self.textForPath = textForPath
            self.currentMemberID = currentMemberID
            self.roster = roster
            self.currentMemberNames = Set(
                currentMemberNames
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                    .filter { !$0.isEmpty }
            )
            self.unseenPaths = Set(unseenPaths.map { $0.lowercased() })
            var normalizedPresence: [String: NotePresenceInfo] = [:]
            normalizedPresence.reserveCapacity(presenceByPath.count)
            for (path, info) in presenceByPath {
                normalizedPresence[path.lowercased()] = info
            }
            self.presenceByPath = normalizedPresence
            var normalizedPluginProps: [String: [String: String]] = [:]
            normalizedPluginProps.reserveCapacity(computedPropertiesByPath.count)
            for (path, props) in computedPropertiesByPath {
                normalizedPluginProps[path.lowercased()] = props
            }
            self.computedPropertiesByPath = normalizedPluginProps
            self.ownedPropertyKeys = Set(ownedPropertyKeys.map { PropertySchema.normalizeKey($0) })
            self.propertyRegistry = propertyRegistry
            self.now = now
            self.calendar = calendar
            self.includeHidden = includeHidden
            self.isScopeHidden = isScopeHidden
            self.resolvedPropertiesByPath = resolvedPropertiesByPath
            self.unavailablePropertyKeys = unavailablePropertyKeys
        }

        var itemSortContext: ItemSortContext {
            ItemSortContext(
                computedPropertiesByPath: computedPropertiesByPath,
                ownedPropertyKeys: ownedPropertyKeys,
                presenceByPath: presenceByPath,
                propertyRegistry: propertyRegistry,
                roster: roster,
                resolvedPropertiesByPath: resolvedPropertiesByPath
            )
        }
    }

    /// Rewrites only the executable copy of the filter. All query stages consume it.
    static func prepare(_ view: WorkspaceView, directory: CanonicalLogicalPath?) throws -> WorkspaceView {
        var bound = view
        bound.filter = try prepare(view.filter, directory: directory)
        return bound
    }

    static func prepare(_ filter: FilterGroup, directory: CanonicalLogicalPath?) throws -> FilterGroup {
        func bind(_ group: FilterGroup) throws -> FilterGroup {
            var bound = group
            bound.children = try group.children.map { node in
                switch node {
                case .group(let nested):
                    return try .group(bind(nested))
                case .rule(var rule):
                    guard rule.field == .path else { return node }
                    switch rule.value {
                    case .string(let value):
                        rule.value = try .string(WorkspacePath.bindFilterPath(value, directory: directory))
                    case .stringList(let values):
                        rule.value = try .stringList(values.map {
                            try WorkspacePath.bindFilterPath($0, directory: directory)
                        })
                    case .boundedPaths(let bounded):
                        let paths = try bounded.paths.map {
                            try WorkspacePath.bindFilterPath($0, directory: directory)
                        }
                        rule.value = .boundedPaths(BoundedPathFilter(paths: paths, maxDepth: bounded.maxDepth))
                    case .date, .none:
                        break
                    }
                    return .rule(rule)
                }
            }
            return bound
        }

        return try bind(filter)
    }

    static func validateOperands(
        _ group: FilterGroup, registry: PropertyRegistry, unavailable: Set<String>
    ) throws {
        for node in group.children {
            switch node {
            case .group(let child):
                try validateOperands(child, registry: registry, unavailable: unavailable)
            case .rule(let rule):
                guard case .property(let key) = rule.field else { continue }
                if unavailable.contains(PropertySchema.normalizeKey(key)) {
                    throw ViewQueryError.invalid("Property '\(key)' is unavailable in this group.")
                }
                guard registry.registeredType(forKey: key) == .number,
                      rule.op.requiresValue else { continue }
                guard !rule.value.listValue.isEmpty,
                      rule.value.listValue.allSatisfy({
                          if case .number = PropertySchema.parseValue($0, as: .number) { return true }
                          return false
                      }) else {
                    throw ViewQueryError.invalid("Property '\(key)' requires a finite numeric operand.")
                }
            }
        }
    }

    static func validate(
        _ view: WorkspaceView,
        restricting restriction: FilterGroup? = nil,
        registry: PropertyRegistry,
        unavailable: Set<String>,
        usesSort: Bool = true
    ) throws {
        try validateOperands(view.filter, registry: registry, unavailable: unavailable)
        if let restriction {
            try validateOperands(restriction, registry: registry, unavailable: unavailable)
        }
        if usesSort {
            for clause in view.sort.clauses {
                if case .property(let key) = clause.key, unavailable.contains(PropertySchema.normalizeKey(key)) {
                    throw ViewQueryError.invalid("Property '\(key)' is unavailable in this group.")
                }
            }
        }
    }

    static func evaluate(
        view: WorkspaceView,
        extraSearchText: String = "",
        restricting restriction: FilterGroup? = nil,
        context: Context
    ) -> ViewEvaluationResult {
        guard view.archived != .only,
              (try? validate(view, restricting: restriction, registry: context.propertyRegistry, unavailable: context.unavailablePropertyKeys)) != nil else { return .empty }
        var effectiveGroup = restriction.map { ViewDocument.conjoin(view.filter, $0) } ?? view.filter
        let trimmedExtra = extraSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedExtra.isEmpty {
            let textRule = FilterNode.rule(
                FilterRule(id: "__extra_search__", field: .text, op: .contains, value: .string(trimmedExtra))
            )
            if effectiveGroup.match == .all {
                effectiveGroup.children.append(textRule)
            } else {
                effectiveGroup = FilterGroup(
                    id: "__extra_wrapper__",
                    match: .all,
                    children: [.group(effectiveGroup), textRule]
                )
            }
        }

        switch view.viewAs {
        case .todos:
            return evaluateTodos(group: effectiveGroup, sort: view.sort, context: context)
        case .calendar:
            return evaluateCalendar(group: effectiveGroup, sort: view.sort, context: context)
        case .contacts, .notes:
            return evaluateEntries(
                group: effectiveGroup,
                sort: view.sort,
                contactsOnlyDefault: view.viewAs == .contacts,
                eligibility: restriction == nil ? effectiveGroup : view.filter,
                context: context
            )
        case .kanban:
            return evaluateKanban(
                group: effectiveGroup,
                sort: view.sort,
                config: view.effectiveKanbanConfig,
                context: context
            )
        }
    }

    private static func shouldIncludeHidden(for group: FilterGroup, context: Context) -> Bool {
        if context.includeHidden { return true }
        guard let isScopeHidden = context.isScopeHidden else { return false }
        return explicitlyTargetsHiddenPath(group, isScopeHidden: isScopeHidden)
    }

    private static func explicitlyTargetsHiddenPath(
        _ group: FilterGroup,
        isScopeHidden: (String) -> Bool
    ) -> Bool {
        for node in group.children {
            switch node {
            case .rule(let rule):
                guard rule.field == .path else { continue }
                switch rule.op {
                case .equals, .startsWith, .inList:
                    let targets: [String]
                    switch rule.value {
                    case .string(let s): targets = [s]
                    case .stringList(let list): targets = list
                    default: targets = []
                    }
                    for raw in targets {
                        let normalized = LayeredSettingsResolver.normalizePath(raw)
                        if normalized != "/", isScopeHidden(normalized) {
                            return true
                        }
                    }
                default:
                    break
                }
            case .group(let sub):
                if explicitlyTargetsHiddenPath(sub, isScopeHidden: isScopeHidden) {
                    return true
                }
            }
        }
        return false
    }

    private static func evaluateKanban(
        group: FilterGroup,
        sort: SortSpec,
        config: KanbanBoardConfig,
        context: Context
    ) -> ViewEvaluationResult {
        let base = evaluateEntries(
            group: group,
            sort: sort,
            contactsOnlyDefault: false,
            context: context
        )
        let board = bucketKanbanEntries(base.entries, config: config, context: context)
        let visibleEntries = board.buckets.flatMap(\.entries)
        var visiblePaths = Set(visibleEntries.map { $0.path.lowercased() })
        for bucket in board.buckets {
            for card in bucket.cards {
                for child in card.children {
                    visiblePaths.insert(child.entry.path.lowercased())
                }
            }
        }
        let hasUnread = visiblePaths.contains { context.unseenPaths.contains($0) }
        return ViewEvaluationResult(
            entries: visibleEntries,
            todoGroups: [],
            calendarItems: [],
            kanbanBoard: board,
            matchingNotePaths: visiblePaths,
            matchingCount: board.totalVisibleCount,
            hasUnread: hasUnread
        )
    }

    private static func bucketKanbanEntries(
        _ entries: [WorkspaceEntrySummary],
        config: KanbanBoardConfig,
        context: Context
    ) -> KanbanBoardResult {
        let fallbackColumn = config.columns.first(where: \.isFallback)
        let todoGroupsByPath: [String: WorkspaceTodoPageGroup] = Dictionary(
            uniqueKeysWithValues: context.index.todos.sourceGroups.map { ($0.pagePath.lowercased(), $0) }
        )
        let calendarPathsLower: Set<String> = Set(context.index.calendar.items.map { $0.pagePath.lowercased() })
        let typoCache = TypoQueryCache()

        // Step 1: Determine column eligibility for each entry so invisible parents
        // (matching no column when no fallback exists) never swallow visible children.
        var assignedColumnIDByPath: [String: String] = [:]
        var onBoardEntries: [WorkspaceEntrySummary] = []
        onBoardEntries.reserveCapacity(entries.count)

        for entry in entries {
            let key = normalizedKanbanPathKey(entry.path)
            if let matchedColumn = firstMatchingColumnInternal(
                for: entry,
                in: config.columns,
                context: context,
                todoGroupsByPath: todoGroupsByPath,
                calendarPathsLower: calendarPathsLower,
                typoCache: typoCache
            ) {
                assignedColumnIDByPath[key] = matchedColumn.id
                onBoardEntries.append(entry)
            } else if let fallbackColumn {
                assignedColumnIDByPath[key] = fallbackColumn.id
                onBoardEntries.append(entry)
            }
        }

        // Step 2: Fold hierarchy according to config.childNotes.
        let foldedRoots: [(entry: WorkspaceEntrySummary, children: [WorkspaceEntrySummary])]
        switch config.childNotes {
        case .separate:
            foldedRoots = onBoardEntries.map { ($0, []) }
        case .hidden, .grouped:
            foldedRoots = foldKanbanHierarchy(
                onBoardEntries,
                includeDirectChildren: config.childNotes == .grouped,
                pathCatalog: context.index.pathCatalog
            )
        }

        // Step 3: Place root cards into their columns and resolve per-column childPropertyKey.
        let columnByID: [String: KanbanColumn] = Dictionary(
            config.columns.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var cardsByColumnID: [String: [KanbanCardItem]] = [:]

        for item in foldedRoots {
            let key = normalizedKanbanPathKey(item.entry.path)
            guard let columnID = assignedColumnIDByPath[key] else { continue }
            let propertyKey = columnByID[columnID]?.trimmedChildPropertyKey
            let childItems: [KanbanChildCardItem] = item.children.map { child in
                let formattedValue = propertyKey.flatMap {
                    formattedChildPropertyValue(forKey: $0, in: child, context: context)
                }
                return KanbanChildCardItem(entry: child, propertyValue: formattedValue)
            }
            cardsByColumnID[columnID, default: []].append(
                KanbanCardItem(entry: item.entry, children: childItems)
            )
        }

        var assignedFallback = false
        let buckets: [KanbanColumnBucket] = config.columns.map { column in
            let bucketCards: [KanbanCardItem]
            if column.isFallback {
                if !assignedFallback {
                    bucketCards = cardsByColumnID[column.id] ?? []
                    assignedFallback = true
                } else {
                    bucketCards = []
                }
            } else {
                bucketCards = cardsByColumnID[column.id] ?? []
            }
            return KanbanColumnBucket(
                id: column.id,
                column: column.isFallback ? nil : column,
                title: column.trimmedTitle.isEmpty ? column.title : column.trimmedTitle,
                color: column.color,
                isCatchAll: column.isFallback,
                startsFolded: column.startsFolded,
                cards: bucketCards
            )
        }

        let total = buckets.reduce(0) { $0 + $1.cards.count }
        return KanbanBoardResult(buckets: buckets, totalVisibleCount: total)
    }

    private static func normalizedKanbanPathKey(_ rawPath: String) -> String {
        (WorkspacePath.normalize(rawPath) ?? rawPath)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
    }

    /// Folds on-board entries into a forest by nearest matching ancestor.
    /// - Root note (`ownerDir == ""`) never acts as a container.
    /// - Coexisting `<dir>.md` and folder index notes are resolved via `LogicalPathCatalog`
    ///   (matching `WorkspaceSidebarTree` and `WorkspaceIndex.directoryCards`).
    /// - Only depth-1 direct children are attached when `includeDirectChildren == true`; depth 2+ are omitted.
    private static func foldKanbanHierarchy(
        _ entries: [WorkspaceEntrySummary],
        includeDirectChildren: Bool,
        pathCatalog: LogicalPathCatalog
    ) -> [(entry: WorkspaceEntrySummary, children: [WorkspaceEntrySummary])] {
        var ownerPathByDir: [String: String] = [:]
        for entry in entries {
            let dir = pathCatalog.companionDirectory(forStorage: entry.path).lowercased()
            guard !dir.isEmpty else { continue }
            ownerPathByDir[dir] = normalizedKanbanPathKey(entry.path)
        }

        var nearestParentByPath: [String: String] = [:]
        for entry in entries {
            let pathKey = normalizedKanbanPathKey(entry.path)
            let ownerDir = pathCatalog.companionDirectory(forStorage: entry.path).lowercased()
            if !ownerDir.isEmpty,
               let dirOwner = ownerPathByDir[ownerDir],
               dirOwner != pathKey {
                nearestParentByPath[pathKey] = dirOwner
                continue
            }
            var probe = WorkspacePath.parentDirectory(of: ownerDir)
            while !probe.isEmpty {
                if let dirOwner = ownerPathByDir[probe], dirOwner != pathKey {
                    nearestParentByPath[pathKey] = dirOwner
                    break
                }
                probe = WorkspacePath.parentDirectory(of: probe)
            }
        }

        var directChildrenByRootPath: [String: [WorkspaceEntrySummary]] = [:]
        if includeDirectChildren {
            for entry in entries {
                let pathKey = normalizedKanbanPathKey(entry.path)
                guard let parentPath = nearestParentByPath[pathKey] else { continue }
                // Depth 1: parent itself has no matching ancestor.
                if nearestParentByPath[parentPath] == nil {
                    directChildrenByRootPath[parentPath, default: []].append(entry)
                }
            }
        }

        var roots: [(entry: WorkspaceEntrySummary, children: [WorkspaceEntrySummary])] = []
        for entry in entries {
            let pathKey = normalizedKanbanPathKey(entry.path)
            guard nearestParentByPath[pathKey] == nil else { continue }
            roots.append((entry, directChildrenByRootPath[pathKey] ?? []))
        }
        return roots
    }

    private static func formattedChildPropertyValue(
        forKey rawKey: String,
        in entry: WorkspaceEntrySummary,
        context: Context
    ) -> String? {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }

        guard let raw = frontmatterPropertyValue(forKey: key, in: entry)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        let resolvedType = context.propertyRegistry.resolvedType(forKey: key, sampleRawValue: raw)
        let parsed = PropertySchema.parseValue(raw, as: resolvedType)
        let formatted = PropertySchema.formattedSummaryValue(parsed, raw: raw, roster: context.roster)
        return formatted.isEmpty ? raw : formatted
    }

    static func firstMatchingColumn(
        for entry: WorkspaceEntrySummary,
        in columns: [KanbanColumn],
        currentMemberID: UUID?,
        currentMemberNames: Set<String> = [],
        context: Context? = nil
    ) -> KanbanColumn? {
        let evalContext = context ?? Context(
            index: WorkspaceIndex(entries: [entry], allTags: [], contactTags: []),
            textForPath: { _ in "" },
            currentMemberID: currentMemberID,
            roster: nil,
            currentMemberNames: currentMemberNames
        )
        return firstMatchingColumnInternal(
            for: entry,
            in: columns,
            context: evalContext,
            todoGroupsByPath: [:],
            calendarPathsLower: [],
            typoCache: TypoQueryCache()
        )
    }

    private static func firstMatchingColumnInternal(
        for entry: WorkspaceEntrySummary,
        in columns: [KanbanColumn],
        context: Context,
        todoGroupsByPath: [String: WorkspaceTodoPageGroup],
        calendarPathsLower: Set<String>,
        typoCache: TypoQueryCache
    ) -> KanbanColumn? {
        let target = makeEntryEvalTarget(
            entry: entry,
            context: context,
            todoGroupsByPath: todoGroupsByPath,
            calendarPathsLower: calendarPathsLower
        )
        for column in columns {
            guard !column.isFallback, !column.filter.children.isEmpty else { continue }
            if evaluateGroup(
                column.filter,
                against: target,
                context: context,
                typoCache: typoCache
            ) {
                return column
            }
        }
        return nil
    }

    private static func frontmatterPropertyValue(
        forKey key: String,
        in entry: WorkspaceEntrySummary
    ) -> String? {
        let normalizedTarget = key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for (existingKey, value) in entry.frontmatterProperties {
            if existingKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedTarget {
                return value
            }
        }
        return nil
    }

    private static func makeEntryEvalTarget(
        entry: WorkspaceEntrySummary,
        context: Context,
        todoGroupsByPath: [String: WorkspaceTodoPageGroup],
        calendarPathsLower: Set<String>
    ) -> EvalTarget {
        let lowerPath = entry.path.lowercased()
        let todoGroup = todoGroupsByPath[lowerPath]
        let hasTodo = todoGroup != nil
        let hasOpenTodo = todoGroup?.allItems.contains(where: { !$0.isChecked }) ?? false
        let derivedStatus: String? = hasTodo ? (hasOpenTodo ? "open" : "done") : nil
        let hasCalendar = calendarPathsLower.contains(lowerPath)
        let kind: ViewTypeOperand = entry.isView ? .view : (entry.isContact ? .contact : .note)
        let logicalPath = context.index.pathCatalog.logicalPath(forStorage: entry.path)
        let searchable = ([entry.title, logicalPath, entry.preview].compactMap { $0 } + entry.frontmatterProperties.values)
            .joined(separator: "\n")

        return EvalTarget(
            itemKind: kind,
            isContact: entry.isContact,
            hasTodo: hasTodo,
            hasCalendarDate: hasCalendar,
            status: derivedStatus,
            path: entry.path,
            title: entry.title,
            searchableText: searchable,
            tags: Set(entry.tags.map { $0.lowercased() }),
            mentionedMemberIDs: entry.mentionedMemberIDs,
            createdAt: entry.createdAt,
            updatedAt: entry.updatedAt,
            properties: entry.frontmatterProperties,
            fallbackPageText: nil
        )
    }

    static func sidebarSummary(
        for view: WorkspaceView,
        context: Context
    ) -> ViewSidebarSummary {
        if !view.showMatchingCount && (!view.showUnreadIndicator || context.unseenPaths.isEmpty) {
            return ViewSidebarSummary(
                view: view,
                matchingCount: 0,
                hasUnread: false
            )
        }
        let result = evaluate(view: view, context: context)
        return ViewSidebarSummary(
            view: view,
            matchingCount: result.matchingCount,
            hasUnread: result.hasUnread
        )
    }

    // MARK: - Path Prefix Matching

    static func matchesPathPrefix(
        _ candidatePath: String,
        prefix rawPrefix: String,
        catalog: LogicalPathCatalog? = nil,
        maxDepth: Int32? = nil
    ) -> Bool {
        let logicalPrefix = WorkspaceSearchIndex.normalizedPathPrefixQuery(rawPrefix)
        if logicalPrefix.isEmpty, maxDepth == nil { return true }

        let candidateLogical: String
        if let catalog {
            candidateLogical = catalog.logicalPath(forStorage: candidatePath).lowercased()
        } else {
            let single = LogicalPathCatalog(storagePaths: [candidatePath])
            candidateLogical = single.logicalPath(forStorage: candidatePath).lowercased()
        }

        if candidateLogical == logicalPrefix { return maxDepth == nil }
        let descendantPrefix = "\(logicalPrefix)/"
        guard candidateLogical.hasPrefix(descendantPrefix) else { return false }
        guard let maxDepth else { return true }
        let relativeDepth = candidateLogical.dropFirst(descendantPrefix.count).split(separator: "/").count
        return relativeDepth > 0 && relativeDepth <= Int(maxDepth)
    }

    // MARK: - Todos Evaluation (Item-Level + Page-Level Inherited)

    private static func evaluateTodos(
        group: FilterGroup,
        sort: SortSpec,
        includeHidden: Bool? = nil,
        context: Context
    ) -> ViewEvaluationResult {
        var matchedGroups: [WorkspaceTodoPageGroup] = []
        var matchingPaths = Set<String>()
        var totalMatchingItems = 0

        let needsPageText = containsTextRule(group)
        let candidateGroupIDs = context.index.searchIndex.planTodoGroupCandidates(
            group: group,
            context: context
        )
        let sourceGroups = context.index.todos.sourceGroups
        let includeHidden = includeHidden ?? shouldIncludeHidden(for: group, context: context)
        let typoCache = TypoQueryCache()
        for gid in candidateGroupIDs {
            let pageGroup = sourceGroups[Int(gid)]
            let entry = context.index.entry(forPath: pageGroup.pagePath)
            guard includeHidden || !(entry?.isHidden ?? false) else { continue }
            let createdAt = entry?.createdAt
            let hasCalendarDate = context.index.searchIndex.calendarLowerPaths.contains(pageGroup.pagePath.lowercased())
            let pageText = needsPageText ? context.textForPath(pageGroup.pagePath) : nil

            var matchedOpen: [WorkspaceTodoItem] = []
            var matchedCompleted: [WorkspaceTodoItem] = []

            for item in pageGroup.allItems {
                let metadata = pageGroup.filterMetadata(
                    for: item,
                    pathCatalog: context.index.pathCatalog,
                    entryForLowerPath: context.index.entry(forPath:)
                )
                let target = EvalTarget(
                    itemKind: .todo,
                    isContact: pageGroup.isContact,
                    hasTodo: true,
                    hasCalendarDate: hasCalendarDate,
                    status: item.isChecked ? "done" : "open",
                    path: pageGroup.pagePath,
                    title: pageGroup.title,
                    searchableText: "\(pageGroup.title)\n\(item.displayText)\n\(pageGroup.pagePath)",
                    tags: item.effectiveTags,
                    mentionedMemberIDs: metadata.mentionedMemberIDs,
                    createdAt: createdAt,
                    updatedAt: pageGroup.updatedAt,
                    properties: metadata.properties,
                    fallbackPageText: pageText
                )
                if evaluateGroup(group, against: target, context: context, typoCache: typoCache) {
                    if item.isChecked {
                        matchedCompleted.append(item)
                    } else {
                        matchedOpen.append(item)
                    }
                }
            }

            let matchedCount = matchedOpen.count + matchedCompleted.count
            if matchedCount > 0 {
                // Keep all matched items visible: if the view matches done items too, surface them in items
                // when open items are empty or preserve open vs completed separation cleanly.
                let visibleItems = matchedOpen.isEmpty ? matchedCompleted : matchedOpen
                let collapsedCompleted = matchedOpen.isEmpty ? [] : matchedCompleted
                let displayPageTitle = WorkspaceArchiveDisplay.titled(pageGroup.title, isArchived: entry?.isArchived ?? false)
                var filteredGroup = WorkspaceTodoPageGroup(
                    pagePath: pageGroup.pagePath,
                    title: displayPageTitle,
                    icon: pageGroup.icon,
                    isContact: pageGroup.isContact,
                    directoryLabel: pageGroup.directoryLabel,
                    topLevelFolder: pageGroup.topLevelFolder,
                    updatedAt: pageGroup.updatedAt,
                    pageTags: pageGroup.pageTags,
                    memberEntityIDs: pageGroup.memberEntityIDs,
                    frontmatterProperties: pageGroup.frontmatterProperties,
                    items: visibleItems,
                    completedItems: collapsedCompleted
                )
                // If user explicitly queried done items alongside open items (no status!=done rule),
                // include both in `items` so done items aren't hidden behind collapsed disclosure.
                if !matchedOpen.isEmpty && !matchedCompleted.isEmpty {
                    filteredGroup = WorkspaceTodoPageGroup(
                        pagePath: pageGroup.pagePath,
                        title: displayPageTitle,
                        icon: pageGroup.icon,
                        isContact: pageGroup.isContact,
                        directoryLabel: pageGroup.directoryLabel,
                        topLevelFolder: pageGroup.topLevelFolder,
                        updatedAt: pageGroup.updatedAt,
                        pageTags: pageGroup.pageTags,
                        memberEntityIDs: pageGroup.memberEntityIDs,
                        frontmatterProperties: pageGroup.frontmatterProperties,
                        items: (matchedOpen + matchedCompleted).sorted { $0.lineLocation < $1.lineLocation },
                        completedItems: []
                    )
                }
                matchedGroups.append(filteredGroup)
                matchingPaths.insert(pageGroup.pagePath.lowercased())
                totalMatchingItems += matchedCount
            }
        }

        let sortedGroups = sortTodoGroups(matchedGroups, by: sort, index: context.index, sortContext: context.itemSortContext)
        let hasUnread = !matchingPaths.isDisjoint(with: context.unseenPaths)
        return ViewEvaluationResult(
            entries: sortedGroups.compactMap { context.index.entry(forPath: $0.pagePath) },
            todoGroups: sortedGroups,
            calendarItems: [],
            matchingNotePaths: matchingPaths,
            matchingCount: totalMatchingItems,
            hasUnread: hasUnread
        )
    }

    // MARK: - Calendar Evaluation

    private static func evaluateCalendar(
        group: FilterGroup,
        sort: SortSpec,
        context: Context
    ) -> ViewEvaluationResult {
        var matched: [WorkspaceCalendarItem] = []
        var matchingPaths = Set<String>()

        let candidateItemIDs = context.index.searchIndex.planCalendarItemCandidates(
            group: group,
            context: context
        )
        let allCalendarItems = context.index.calendar.items
        let includeHidden = shouldIncludeHidden(for: group, context: context)
        let typoCache = TypoQueryCache()
        for cid in candidateItemIDs {
            let item = allCalendarItems[Int(cid)]
            let entry = context.index.entry(forPath: item.pagePath)
            guard includeHidden || !(entry?.isHidden ?? false) else { continue }
            let target = EvalTarget(
                itemKind: .calendar,
                isContact: item.isContact,
                hasTodo: false,
                hasCalendarDate: true,
                status: nil,
                path: item.pagePath,
                title: item.title,
                searchableText: "\(item.title)\n\(item.pagePath)",
                tags: item.effectiveTags,
                mentionedMemberIDs: item.mentionedMemberIDs,
                createdAt: entry?.createdAt,
                updatedAt: item.updatedAt,
                properties: item.frontmatterProperties,
                fallbackPageText: nil
            )
            if evaluateGroup(group, against: target, context: context, typoCache: typoCache) {
                if entry?.isArchived == true {
                    let archivedItem = WorkspaceCalendarItem(
                        id: item.id,
                        pagePath: item.pagePath,
                        title: WorkspaceArchiveDisplay.titled(item.title, isArchived: true),
                        icon: item.icon,
                        isContact: item.isContact,
                        directoryLabel: item.directoryLabel,
                        topLevelFolder: item.topLevelFolder,
                        updatedAt: item.updatedAt,
                        propertyKey: item.propertyKey,
                        propertyType: item.propertyType,
                        startDate: item.startDate,
                        endDate: item.endDate,
                        isAllDay: item.isAllDay,
                        effectiveTags: item.effectiveTags,
                        memberEntityIDs: item.memberEntityIDs,
                        mentionedMemberIDs: item.mentionedMemberIDs,
                        mentionedFallbackNames: item.mentionedFallbackNames,
                        frontmatterProperties: item.frontmatterProperties
                    )
                    matched.append(archivedItem)
                } else {
                    matched.append(item)
                }
                matchingPaths.insert(item.pagePath.lowercased())
            }
        }

        let sorted = sortCalendarItems(matched, by: sort, index: context.index, sortContext: context.itemSortContext)
        let hasUnread = !matchingPaths.isDisjoint(with: context.unseenPaths)
        return ViewEvaluationResult(
            entries: [],
            todoGroups: [],
            calendarItems: sorted,
            matchingNotePaths: matchingPaths,
            matchingCount: sorted.count,
            hasUnread: hasUnread
        )
    }

    // MARK: - Notes / Contacts Evaluation

    private static func evaluateEntries(
        group: FilterGroup,
        sort: SortSpec,
        contactsOnlyDefault: Bool,
        eligibility: FilterGroup? = nil,
        context: Context
    ) -> ViewEvaluationResult {
        let eligibility = eligibility ?? group
        let includeHidden = shouldIncludeHidden(for: eligibility, context: context)
        let searchIndex = context.index.searchIndex
        let todoGroupsByPath = searchIndex.todoGroupByLowerPath
        let calendarPathsLower = searchIndex.calendarLowerPaths
        let shouldUnionTodos = !contactsOnlyDefault && !group.isEmpty && !containsNegatedRule(eligibility)
        let todoMatchedPaths: Set<String> = shouldUnionTodos
            ? evaluateTodos(group: group, sort: sort, includeHidden: includeHidden, context: context).matchingNotePaths
            : []

        var matched: [WorkspaceEntrySummary] = []
        var matchingPaths = Set<String>()
        let includeViewNotes = explicitlyQueriesViewNotes(eligibility)
        var candidateIDs = searchIndex.planEntryCandidates(
            group: group,
            contactsOnlyDefault: contactsOnlyDefault,
            includeViewNotes: includeViewNotes,
            context: context
        )
        if !todoMatchedPaths.isEmpty {
            var todoEntryIDs: [Int32] = []
            todoEntryIDs.reserveCapacity(todoMatchedPaths.count)
            for lowerPath in todoMatchedPaths {
                if let docID = searchIndex.entryIDByLowerPath[lowerPath] {
                    todoEntryIDs.append(docID)
                }
            }
            if !todoEntryIDs.isEmpty {
                todoEntryIDs.sort()
                candidateIDs = PostingList.union(candidateIDs, todoEntryIDs)
            }
        }

        let entries = context.index.entries
        let typoCache = TypoQueryCache()
        for docID in candidateIDs {
            let entry = entries[Int(docID)]
            if !includeHidden && entry.isHidden {
                continue
            }
            if entry.isView && !includeViewNotes {
                continue
            }
            if contactsOnlyDefault && !entry.isContact {
                continue
            }
            let lowerPath = entry.path.lowercased()
            if todoMatchedPaths.contains(lowerPath) {
                matched.append(entry)
                matchingPaths.insert(lowerPath)
                continue
            }
            let todoGroup = todoGroupsByPath[lowerPath]
            let hasTodo = todoGroup != nil
            let hasOpenTodo = todoGroup?.allItems.contains(where: { !$0.isChecked }) ?? false
            let derivedStatus: String? = hasTodo ? (hasOpenTodo ? "open" : "done") : nil
            let hasCalendar = calendarPathsLower.contains(lowerPath)
            let kind: ViewTypeOperand = entry.isView ? .view : (entry.isContact ? .contact : .note)
            let logicalPath = context.index.pathCatalog.logicalPath(forStorage: entry.path)
            let searchable = ([entry.title, logicalPath, entry.preview].compactMap { $0 } + entry.frontmatterProperties.values)
                .joined(separator: "\n")

            let target = EvalTarget(
                itemKind: kind,
                isContact: entry.isContact,
                hasTodo: hasTodo,
                hasCalendarDate: hasCalendar,
                status: derivedStatus,
                path: entry.path,
                title: entry.title,
                searchableText: searchable,
                tags: Set(entry.tags.map { $0.lowercased() }),
                mentionedMemberIDs: entry.mentionedMemberIDs,
                createdAt: entry.createdAt,
                updatedAt: entry.updatedAt,
                properties: entry.frontmatterProperties,
                fallbackPageText: nil
            )
            if evaluateGroup(group, against: target, context: context, typoCache: typoCache) {
                matched.append(entry)
                matchingPaths.insert(lowerPath)
            }
        }

        let sorted = sortEntries(matched, by: sort, sortContext: context.itemSortContext)
        let hasUnread = !matchingPaths.isDisjoint(with: context.unseenPaths)
        return ViewEvaluationResult(
            entries: sorted,
            todoGroups: [],
            calendarItems: [],
            matchingNotePaths: matchingPaths,
            matchingCount: sorted.count,
            hasUnread: hasUnread
        )
    }

    private static func containsTextRule(_ group: FilterGroup) -> Bool {
        group.children.contains { node in
            switch node {
            case .rule(let rule): return rule.field == .text
            case .group(let sub): return containsTextRule(sub)
            }
        }
    }

    private static func containsNegatedRule(_ group: FilterGroup) -> Bool {
        group.children.contains { node in
            switch node {
            case .rule(let rule):
                switch rule.op {
                case .notEquals, .notInList, .isEmpty: return true
                default: return false
                }
            case .group(let sub):
                return containsNegatedRule(sub)
            }
        }
    }

    // MARK: - Recursive Group & Rule Evaluation

    private struct EvalTarget {
        let itemKind: ViewTypeOperand
        let isContact: Bool
        let hasTodo: Bool
        let hasCalendarDate: Bool
        let status: String?
        let path: String
        let title: String
        let searchableText: String
        let tags: Set<String>
        let mentionedMemberIDs: Set<UUID>
        let createdAt: Date?
        let updatedAt: Date
        let properties: [String: String]
        let fallbackPageText: String?
    }

    private final class TypoQueryCache {
        private var cache: [String: TypoQuery?] = [:]

        func query(for raw: String) -> TypoQuery? {
            if let existing = cache[raw] {
                return existing
            }
            let built = TypoQuery(raw)
            cache[raw] = built
            return built
        }
    }

    private static func evaluateGroup(
        _ group: FilterGroup,
        against target: EvalTarget,
        context: Context,
        typoCache: TypoQueryCache
    ) -> Bool {
        let nonEmptyChildren = group.children.filter { node in
            if case .group(let sub) = node { return !sub.children.isEmpty }
            return true
        }
        guard !nonEmptyChildren.isEmpty else { return true }
        switch group.match {
        case .all:
            return nonEmptyChildren.allSatisfy { evaluateNode($0, against: target, context: context, typoCache: typoCache) }
        case .any:
            return nonEmptyChildren.contains { evaluateNode($0, against: target, context: context, typoCache: typoCache) }
        }
    }

    private static func evaluateNode(
        _ node: FilterNode,
        against target: EvalTarget,
        context: Context,
        typoCache: TypoQueryCache
    ) -> Bool {
        switch node {
        case .group(let sub):
            return evaluateGroup(sub, against: target, context: context, typoCache: typoCache)
        case .rule(let rule):
            return evaluateRule(rule, against: target, context: context, typoCache: typoCache)
        }
    }

    private static func evaluateRule(
        _ rule: FilterRule,
        against target: EvalTarget,
        context: Context,
        typoCache: TypoQueryCache
    ) -> Bool {
        switch rule.field {
        case .type:
            return evaluateTypeRule(op: rule.op, value: rule.value, target: target)
        case .status:
            return evaluateStatusRule(op: rule.op, value: rule.value, target: target)
        case .mentions:
            return evaluateMentionsRule(op: rule.op, value: rule.value, target: target, currentMemberID: context.currentMemberID)
        case .path:
            return evaluatePathRule(op: rule.op, value: rule.value, path: target.path, catalog: context.index.pathCatalog)
        case .tags:
            return evaluateTagsRule(op: rule.op, value: rule.value, tags: target.tags)
        case .createdAt:
            return evaluateDateRule(op: rule.op, value: rule.value, candidate: target.createdAt, context: context)
        case .updatedAt:
            return evaluateDateRule(op: rule.op, value: rule.value, candidate: target.updatedAt, context: context)
        case .presence:
            let active = (context.presenceByPath[target.path.lowercased()]?.activeCount ?? 0) > 0
            switch rule.op {
            case .isEmpty, .notEquals:
                return !active
            default:
                return active
            }
        case .lastPresence:
            let candidate = context.presenceByPath[target.path.lowercased()]?.lastSeenAt
            return evaluateDateRule(op: rule.op, value: rule.value, candidate: candidate, context: context)
        case .text:
            return evaluateTextRule(op: rule.op, value: rule.value, target: target, context: context, typoCache: typoCache)
        case .property(let key):
            return evaluatePropertyRule(
                key: key,
                op: rule.op,
                value: rule.value,
                path: target.path,
                properties: target.properties,
                context: context
            )
        }
    }

    private static func evaluateTypeRule(op: FilterOperator, value: FilterValue, target: EvalTarget) -> Bool {
        let types = value.trimmedListValue.map(ViewTypeOperand.init)
        guard !types.isEmpty else { return true }
        let matches = types.contains { type in
            switch type {
            case .todo: return target.itemKind == .todo || target.hasTodo
            case .contact: return target.isContact
            case .calendar: return target.itemKind == .calendar || target.hasCalendarDate
            case .view: return target.itemKind == .view
            case .note: return !target.isContact && target.itemKind != .view
            case .custom(let wanted):
                return target.properties[ViewTypeOperand.frontmatterKey].map(PropertyEqualityKey.init) == wanted
            }
        }
        return op == .notEquals || op == .notInList ? !matches : matches
    }

    private static func explicitlyQueriesViewNotes(_ group: FilterGroup) -> Bool {
        for child in group.children {
            switch child {
            case .group(let nested):
                if explicitlyQueriesViewNotes(nested) { return true }
            case .rule(let rule):
                guard rule.field == .type, (rule.op == .equals || rule.op == .inList) else { continue }
                if rule.value.trimmedListValue.map(ViewTypeOperand.init).contains(.view) {
                    return true
                }
            }
        }
        return false
    }

    /// `FilterField.status` is strictly checklist/todo completion state (`open`/`done`).
    /// Frontmatter `status:` is evaluated via `.property("status")`.
    private static func evaluateStatusRule(op: FilterOperator, value: FilterValue, target: EvalTarget) -> Bool {
        let actual = (target.status ?? "").lowercased()
        let wanted = value.listValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
        switch op {
        case .exists:
            return !actual.isEmpty
        case .isEmpty:
            return actual.isEmpty
        case .equals, .inList:
            return !wanted.isEmpty && wanted.contains(actual)
        case .notEquals, .notInList:
            return wanted.isEmpty || !wanted.contains(actual)
        default:
            return true
        }
    }

    private static func matchesCurrentUserPropertyValue(_ rawValue: String, context: Context) -> Bool {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if let memberID = HouseholdMember.id(for: trimmed) {
            return memberID == context.currentMemberID
        }
        if context.currentMemberNames.contains(trimmed.lowercased()) {
            return true
        }
        let fallback = HouseholdMember.fallbackName(for: trimmed)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if !fallback.isEmpty && context.currentMemberNames.contains(fallback) {
            return true
        }
        return false
    }

    private static func evaluateMentionsRule(
        op: FilterOperator,
        value: FilterValue,
        target: EvalTarget,
        currentMemberID: UUID?
    ) -> Bool {
        switch op {
        case .isEmpty:
            return target.mentionedMemberIDs.isEmpty
        case .exists:
            return !target.mentionedMemberIDs.isEmpty
        default:
            break
        }

        let tokens = value.listValue
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return true }

        func matchesToken(_ token: String) -> Bool {
            let lower = token.lowercased()
            if lower == ViewAssigneeToken.currentUser || lower == "me" {
                guard let currentMemberID else { return false }
                return target.mentionedMemberIDs.contains(currentMemberID)
            }
            if let uuid = UUID(uuidString: token) {
                return target.mentionedMemberIDs.contains(uuid)
            }
            return false
        }

        switch op {
        case .equals, .inList:
            return tokens.contains(where: matchesToken)
        case .notEquals, .notInList:
            return !tokens.contains(where: matchesToken)
        default:
            return tokens.contains(where: matchesToken)
        }
    }

    private static func evaluatePathRule(
        op: FilterOperator,
        value: FilterValue,
        path: String,
        catalog: LogicalPathCatalog
    ) -> Bool {
        let prefixes = value.listValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !prefixes.isEmpty else { return true }
        let matched = prefixes.contains {
            matchesPathPrefix(path, prefix: $0, catalog: catalog, maxDepth: value.maxPathDepth)
        }
        switch op {
        case .notEquals, .notInList:
            return !matched
        default:
            return matched
        }
    }

    private static func evaluateTagsRule(op: FilterOperator, value: FilterValue, tags: Set<String>) -> Bool {
        switch op {
        case .isEmpty:
            return tags.isEmpty
        case .exists:
            return !tags.isEmpty
        default:
            break
        }

        let normalizedWanted = Set(
            value.listValue
                .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).lowercased() }
                .filter { !$0.isEmpty }
        )
        guard !normalizedWanted.isEmpty else { return true }

        let hasAny = !normalizedWanted.isDisjoint(with: tags)
        switch op {
        case .equals, .inList, .contains:
            return hasAny
        case .notEquals, .notInList:
            return !hasAny
        default:
            return hasAny
        }
    }

    private static func evaluateDateRule(
        op: FilterOperator,
        value: FilterValue,
        candidate: Date?,
        context: Context
    ) -> Bool {
        switch op {
        case .exists:
            return candidate != nil
        case .isEmpty:
            return candidate == nil
        default:
            break
        }

        guard let candidate else {
            if op == .notEquals { return true }
            return false
        }
        let candidateDay = context.calendar.startOfDay(for: candidate)
        let today = context.calendar.startOfDay(for: context.now)

        let dateValue: FilterDateValue
        switch value {
        case .date(let d):
            dateValue = d
        case .string(let s):
            if let preset = DateFilterPreset(rawValue: s) {
                dateValue = .preset(preset)
            } else {
                dateValue = .absolute(s)
            }
        default:
            return true
        }

        func matchesWindow(_ window: RelativeDateWindow) -> Bool {
            guard let offset = candidateDayOffset() else { return false }
            let matches = window.bounds.contains(offset)
            return op == .notEquals ? !matches : matches
        }

        func candidateDayOffset() -> Int? {
            context.calendar.dateComponents([.day], from: today, to: candidateDay).day
        }

        switch dateValue {
        case .window(let window):
            return matchesWindow(window)
        case .preset(let preset):
            let matched: Bool
            switch preset {
            case .hasDate:
                matched = true
            case .overdue:
                matched = candidateDay < today
            case .today:
                matched = candidateDay == today
            case .next7Days, .past7Days:
                return preset.dateWindow.map(matchesWindow) ?? false
            }
            return op == .notEquals ? !matched : matched
        case .relativeDays(let offset):
            guard let candidateOffset = candidateDayOffset() else { return false }
            return compareDays(candidateOffset, op: op, threshold: offset)
        case .relative(let amount, let unit, let direction):
            let clamped = max(amount, 0)
            let signedAmount = direction == .ago ? -clamped : clamped
            if unit.isSubDay {
                guard let threshold = context.calendar.date(byAdding: unit.calendarComponent, value: signedAmount, to: context.now) else {
                    return false
                }
                return compareDays(candidate, op: op, threshold: threshold)
            }
            guard let thresholdDate = context.calendar.date(byAdding: unit.calendarComponent, value: signedAmount, to: today) else {
                return false
            }
            let thresholdDay = context.calendar.startOfDay(for: thresholdDate)
            return compareDays(candidateDay, op: op, threshold: thresholdDay)
        case .absolute(let iso):
            guard let parsed = NoteDocument.parseFlexibleDate(iso) else { return false }
            let threshold = context.calendar.startOfDay(for: parsed)
            return compareDays(candidateDay, op: op, threshold: threshold)
        }
    }

    private static func compareDays<Day: Comparable>(_ lhs: Day, op: FilterOperator, threshold: Day) -> Bool {
        switch op {
        case .equals: return lhs == threshold
        case .notEquals: return lhs != threshold
        case .lessThan: return lhs < threshold
        case .lessThanOrEqual: return lhs <= threshold
        case .greaterThan: return lhs > threshold
        case .greaterThanOrEqual: return lhs >= threshold
        default: return lhs == threshold
        }
    }

    private static func evaluateTextRule(
        op: FilterOperator,
        value: FilterValue,
        target: EvalTarget,
        context: Context,
        typoCache: TypoQueryCache
    ) -> Bool {
        let query = value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }

        let matches: Bool
        if query.hasPrefix("#") {
            let tagQuery = String(query.dropFirst()).lowercased()
            matches = target.tags.contains { $0.contains(tagQuery) }
        } else if query.hasPrefix("@") {
            let mentionQuery = String(query.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            if !mentionQuery.isEmpty, let roster = context.roster {
                let foldedQuery = mentionQuery
                    .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                    .lowercased()
                var matchingIDs = Set<UUID>()
                if foldedQuery == "me" {
                    if let currentMemberID = context.currentMemberID {
                        matchingIDs.insert(currentMemberID)
                    } else if let literalMe = WorkspaceMentions.HandleLookup(roster: roster).match(handle: mentionQuery) {
                        matchingIDs.insert(literalMe.id)
                    }
                } else {
                    if let exactMember = WorkspaceMentions.HandleLookup(roster: roster).match(handle: mentionQuery) {
                        matchingIDs.insert(exactMember.id)
                    }
                    for member in roster.choices {
                        let foldedName = member.name
                            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                            .lowercased()
                        if foldedName.contains(foldedQuery) {
                            matchingIDs.insert(member.id)
                        }
                    }
                }
                if !matchingIDs.isEmpty {
                    matches = !target.mentionedMemberIDs.isDisjoint(with: matchingIDs)
                } else {
                    let fullText = target.fallbackPageText ?? context.textForPath(target.path)
                    matches = target.searchableText.localizedCaseInsensitiveContains(query)
                        || fullText.localizedCaseInsensitiveContains(query)
                }
            } else {
                let fullText = target.fallbackPageText ?? context.textForPath(target.path)
                matches = target.searchableText.localizedCaseInsensitiveContains(query)
                    || fullText.localizedCaseInsensitiveContains(query)
            }
        } else if target.searchableText.localizedCaseInsensitiveContains(query) {
            matches = true
        } else {
            let fullText = target.fallbackPageText ?? context.textForPath(target.path)
            if fullText.localizedCaseInsensitiveContains(query) {
                matches = true
            } else if let typo = typoCache.query(for: query) {
                matches = typo.matches(target.title) || typo.matches(fullText)
            } else {
                matches = false
            }
        }

        return op == .notEquals ? !matches : matches
    }

    private static func evaluatePropertyRule(
        key: String,
        op: FilterOperator,
        value: FilterValue,
        path: String,
        properties: [String: String],
        context: Context
    ) -> Bool {
        let normalizedKey = PropertySchema.normalizeKey(key)
        let resolved = context.resolvedPropertiesByPath[path]
        let actual = PropertySchema.resolvedScalar(
            forKey: normalizedKey,
            authored: resolved ?? properties,
            computed: context.computedPropertiesByPath[path.lowercased()] ?? [:],
            ownedKeys: context.ownedPropertyKeys,
            isComplete: resolved != nil
        )
        let trimmedActual = actual?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasValue = !(trimmedActual?.isEmpty ?? true)
        switch op {
        case .exists:
            return hasValue
        case .isEmpty:
            return !hasValue
        default:
            break
        }

        let resolvedType = context.propertyRegistry.resolvedType(forKey: normalizedKey, sampleRawValue: trimmedActual)

        switch resolvedType {
        case .date, .datetime, .dateRange:
            if let trimmedActual,
               case .dateRange(let range) = PropertySchema.parseValue(trimmedActual, as: resolvedType, calendar: context.calendar) {
                if (op == .equals || op == .notEquals) {
                    let rawTarget = value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !rawTarget.isEmpty,
                       let targetDate = NoteDocument.parseISODate(rawTarget, calendar: context.calendar) {
                        let cal = context.calendar
                        let targetDay = cal.startOfDay(for: targetDate)
                        let startDay = cal.startOfDay(for: range.start)
                        let endDay = cal.startOfDay(for: range.end)
                        let overlaps = targetDay >= startDay && targetDay <= endDay
                        return op == .notEquals ? !overlaps : overlaps
                    }
                }
                return evaluateDateRule(op: op, value: value, candidate: range.start, context: context)
            }
            let candidateDate: Date?
            if let trimmedActual {
                switch PropertySchema.parseValue(trimmedActual, as: resolvedType, calendar: context.calendar) {
                case .date(_, let d): candidateDate = d
                case .datetime(_, let d, _): candidateDate = d
                default: candidateDate = nil
                }
            } else {
                candidateDate = nil
            }
            return evaluateDateRule(op: op, value: value, candidate: candidateDate, context: context)

        case .number:
            guard let trimmedActual,
                  case .number(let actualNum, _) = PropertySchema.parseValue(trimmedActual, as: .number) else {
                return op == .notEquals || op == .notInList
            }
            let wantedNums = value.listValue.compactMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            guard let targetNum = wantedNums.first else { return false }
            switch op {
            case .equals, .inList: return wantedNums.contains(actualNum)
            case .notEquals, .notInList: return !wantedNums.contains(actualNum)
            case .lessThan: return actualNum < targetNum
            case .lessThanOrEqual: return actualNum <= targetNum
            case .greaterThan: return actualNum > targetNum
            case .greaterThanOrEqual: return actualNum >= targetNum
            default: return true
            }

        case .boolean:
            guard let trimmedActual,
                  case .boolean(let actualBool) = PropertySchema.parseValue(trimmedActual, as: .boolean) else {
                return op == .notEquals || op == .notInList
            }
            let wantedBools = value.listValue.compactMap { raw -> Bool? in
                switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                case "true", "yes", "1": return true
                case "false", "no", "0": return false
                default: return nil
                }
            }
            guard !wantedBools.isEmpty else { return false }
            switch op {
            case .equals, .inList: return wantedBools.contains(actualBool)
            case .notEquals, .notInList: return !wantedBools.contains(actualBool)
            default: return true
            }

        case .entityMember:
            guard let trimmedActual, !trimmedActual.isEmpty else {
                return op == .notEquals || op == .notInList
            }
            let parsed = PropertySchema.parseValue(trimmedActual, as: .entityMember)
            let wanted = value.listValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard !wanted.isEmpty else { return true }
            func matchesMemberToken(_ token: String) -> Bool? {
                let lower = token.lowercased()
                if lower == ViewAssigneeToken.currentUser || lower == "me" {
                    guard let current = context.currentMemberID else { return nil }
                    return HouseholdMember.id(for: trimmedActual) == current
                }
                if let wantedID = UUID(uuidString: token) ?? HouseholdMember.id(for: token) {
                    return HouseholdMember.id(for: trimmedActual) == wantedID
                }
                if case .entityMember(let actualID, _) = parsed {
                    if let roster = context.roster {
                        let matching = roster.members.filter {
                            $0.name.caseInsensitiveCompare(token) == .orderedSame
                                || $0.choiceLabel(in: roster).caseInsensitiveCompare(token) == .orderedSame
                        }
                        guard matching.count == 1 else { return nil }
                        return matching.first?.id == actualID
                    }
                    return nil
                }
                return trimmedActual.caseInsensitiveCompare(token) == .orderedSame
            }
            switch op {
            case .equals, .inList, .notEquals, .notInList:
                let matches = wanted.compactMap(matchesMemberToken)
                guard matches.count == wanted.count else { return false }
                let contains = matches.contains(true)
                return op == .equals || op == .inList ? contains : !contains
            case .contains: return wanted.contains { trimmedActual.localizedCaseInsensitiveContains($0) }
            default: return true
            }

        case .path:
            guard let trimmedActual, !trimmedActual.isEmpty else {
                return op == .notEquals || op == .notInList
            }
            let wanted = value.listValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard !wanted.isEmpty else { return true }
            let cleanActual = trimmedActual.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            func matchesPathToken(_ token: String) -> Bool {
                let cleanToken = token.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                if op == .startsWith {
                    return cleanActual.lowercased() == cleanToken.lowercased()
                        || cleanActual.lowercased().hasPrefix(cleanToken.lowercased() + "/")
                }
                return cleanActual.caseInsensitiveCompare(cleanToken) == .orderedSame
            }
            switch op {
            case .equals, .inList, .startsWith: return wanted.contains(where: matchesPathToken)
            case .notEquals, .notInList: return !wanted.contains(where: matchesPathToken)
            case .contains: return wanted.contains { cleanActual.localizedCaseInsensitiveContains($0) }
            default: return true
            }

        case .string:
            guard let trimmedActual, !trimmedActual.isEmpty else {
                return op == .notEquals || op == .notInList
            }
            if case .date = value {
                return evaluateDateRule(op: op, value: value, candidate: NoteDocument.parseFlexibleDate(trimmedActual), context: context)
            }
            let wanted = value.trimmedListValue
            guard !wanted.isEmpty else { return true }
            switch op {
            case .equals, .inList, .notEquals, .notInList:
                let actual = PropertyEqualityKey(trimmedActual)
                let matches = wanted.lazy.map(PropertyTextEqualityOperand.init).contains { operand in
                    switch operand {
                    case .currentUser:
                        return matchesCurrentUserPropertyValue(trimmedActual, context: context)
                    case .literal(let key):
                        return key == actual
                    }
                }
                return op == .notEquals || op == .notInList ? !matches : matches
            case .contains: return wanted.contains { trimmedActual.localizedCaseInsensitiveContains($0) }
            case .startsWith: return wanted.contains { trimmedActual.lowercased().hasPrefix($0.lowercased()) }
            case .lessThan: return trimmedActual.localizedStandardCompare(wanted[0]) == .orderedAscending
            case .lessThanOrEqual: return trimmedActual.localizedStandardCompare(wanted[0]) != .orderedDescending
            case .greaterThan: return trimmedActual.localizedStandardCompare(wanted[0]) == .orderedDescending
            case .greaterThanOrEqual: return trimmedActual.localizedStandardCompare(wanted[0]) != .orderedAscending
            default: return true
            }
        }
    }

    // MARK: - Sorting

    static func sortEntries(
        _ entries: [WorkspaceEntrySummary],
        by sort: SortSpec,
        sortContext: ItemSortContext = .empty
    ) -> [WorkspaceEntrySummary] {
        ItemSorter.sort(entries, by: sort) { entry in
            sortContext.sortableItem(for: entry)
        }
    }

    static func sortTodoGroups(
        _ groups: [WorkspaceTodoPageGroup],
        by sort: SortSpec,
        index: WorkspaceIndex,
        sortContext: ItemSortContext = .empty
    ) -> [WorkspaceTodoPageGroup] {
        ItemSorter.sort(groups, by: sort) { group in
            let entry = index.entry(forPath: group.pagePath)
            return SortableItem(
                title: group.title,
                canonicalPath: group.pagePath,
                createdAt: entry?.createdAt,
                updatedAt: group.updatedAt,
                lastPresence: sortContext.lastPresence(forPath: group.pagePath),
                matchingCount: group.items.count,
                properties: sortContext.properties(forPath: group.pagePath, authored: entry?.frontmatterProperties ?? [:]),
                computedProperties: sortContext.computedProperties(forPath: group.pagePath),
                ownedPropertyKeys: sortContext.ownedPropertyKeys,
                propertiesAreResolved: sortContext.hasResolvedProperties(forPath: group.pagePath),
                propertyRegistry: sortContext.propertyRegistry,
                roster: sortContext.roster
            )
        }
    }

    static func sortCalendarItems(
        _ items: [WorkspaceCalendarItem],
        by sort: SortSpec,
        index: WorkspaceIndex,
        sortContext: ItemSortContext = .empty
    ) -> [WorkspaceCalendarItem] {
        ItemSorter.sort(items, by: sort) { item in
            let entry = index.entry(forPath: item.pagePath)
            return SortableItem(
                title: item.title,
                canonicalPath: "\(item.pagePath)#\(item.id)",
                createdAt: entry?.createdAt,
                updatedAt: item.updatedAt,
                lastPresence: sortContext.lastPresence(forPath: item.pagePath),
                matchingCount: nil,
                properties: sortContext.properties(forPath: item.pagePath, authored: entry?.frontmatterProperties ?? [:]),
                computedProperties: sortContext.computedProperties(forPath: item.pagePath),
                ownedPropertyKeys: sortContext.ownedPropertyKeys,
                propertiesAreResolved: sortContext.hasResolvedProperties(forPath: item.pagePath),
                propertyRegistry: sortContext.propertyRegistry,
                roster: sortContext.roster
            )
        }
    }
}

/// Retains items that matched a filtered view during the current viewing session so that
/// data mutations causing an already-visible item to stop matching keep it visible (dimmed)
/// until the user navigates away or changes the view's filter/query.
/// Newly matching items appear live, and deleted items are dropped automatically.
struct ViewStickyRetention: Equatable {
    static let nonMatchingOpacity: Double = 0.55

    struct ResetKey: Equatable {
        let viewID: String
        let filter: FilterGroup
        let archived: ArchiveFilterMode
        let viewAs: ViewPresentation
        let searchQuery: String
        let kanbanConfig: KanbanBoardConfig?

        init(
            viewID: String,
            filter: FilterGroup,
            archived: ArchiveFilterMode = .exclude,
            viewAs: ViewPresentation,
            searchQuery: String = "",
            kanbanConfig: KanbanBoardConfig? = nil
        ) {
            self.viewID = viewID
            self.filter = filter
            self.archived = archived
            self.viewAs = viewAs
            self.searchQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            self.kanbanConfig = viewAs == .kanban ? kanbanConfig : nil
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

    private struct PageTodoSignature: Equatable, Hashable {
        let id: String
        let displayText: String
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
    private var lastPageTodoSignatures: [String: [PageTodoSignature]] = [:]

    /// Updates retained items for the current evaluation. Resets when the view/filter/query changes,
    /// otherwise reconciles shifted IDs, prunes deleted items, and unions newly matching items.
    mutating func sync(
        with evaluation: ViewEvaluationResult,
        key: ResetKey,
        index: WorkspaceIndex
    ) {
        let liveTodos = evaluation.todoGroups.flatMap(\.allItems).map {
            RetainedTodo(
                id: $0.id,
                pagePath: $0.pagePath.lowercased(),
                displayText: $0.displayText,
                lineLocation: $0.lineLocation
            )
        }
        let liveEntryPaths = Set(evaluation.entries.map { $0.path.lowercased() })
        let liveCalendarItems = evaluation.calendarItems.map {
            RetainedCalendarItem(id: $0.id, pagePath: $0.pagePath.lowercased())
        }
        let currentSignatures = Self.pageTodoSignatures(in: index)

        if resetKey != key {
            resetKey = key
            seenTodos = liveTodos
            seenEntryPaths = liveEntryPaths
            seenCalendarItems = liveCalendarItems
            lastPageTodoSignatures = currentSignatures
            return
        }

        // Todos: reconcile against current index (handles offset shifts and prunes deletions), then union live matches
        var reconciledTodos = reconcileTodos(against: index)
        var trackedTodoIDs = Set(reconciledTodos.map(\.id))
        for todo in liveTodos where !trackedTodoIDs.contains(todo.id) {
            reconciledTodos.append(todo)
            trackedTodoIDs.insert(todo.id)
        }
        seenTodos = reconciledTodos

        // Entries: prune deleted notes before unioning live matches
        let existingEntryPaths = Set(index.activeEntries.lazy.map { $0.path.lowercased() })
        seenEntryPaths = seenEntryPaths.intersection(existingEntryPaths).union(liveEntryPaths)

        // Calendar: reconcile (handles property-kind changes like due -> date and prunes deletions), then union live matches
        var reconciledCalendar = reconcileCalendarItems(against: index)
        var trackedCalendarIDs = Set(reconciledCalendar.map(\.id))
        for item in liveCalendarItems where !trackedCalendarIDs.contains(item.id) {
            reconciledCalendar.append(item)
            trackedCalendarIDs.insert(item.id)
        }
        seenCalendarItems = reconciledCalendar

        lastPageTodoSignatures = currentSignatures
    }

    mutating func clear() {
        resetKey = nil
        seenTodos.removeAll()
        seenEntryPaths.removeAll()
        seenCalendarItems.removeAll()
        lastPageTodoSignatures.removeAll()
    }

    /// Computes the items to render right now, merging live matches with any previously seen items
    /// that still exist in `index` (marked as non-matching so the UI can dim them).
    func resolved(
        against evaluation: ViewEvaluationResult,
        key: ResetKey,
        view: WorkspaceView,
        index: WorkspaceIndex
    ) -> Resolved {
        let isSameSession = (resetKey == key)
        let activeSeenTodos = isSameSession ? reconcileTodos(against: index) : []
        let activeSeenEntryPaths = isSameSession ? seenEntryPaths : []
        let activeSeenCalendarItems = isSameSession ? reconcileCalendarItems(against: index) : []

        // Todos
        let liveTodoIDs = Set(evaluation.todoGroups.flatMap(\.allItems).map(\.id))
        let reconciledSeenTodoIDs = Set(activeSeenTodos.map(\.id))
        let nonMatchingTodoIDs = reconciledSeenTodoIDs.subtracting(liveTodoIDs)
        let allowedTodoIDs = liveTodoIDs.union(nonMatchingTodoIDs)
        let resolvedTodoGroups: [WorkspaceTodoPageGroup]
        let nonMatchingTodoGroupPaths: Set<String>

        if nonMatchingTodoIDs.isEmpty {
            resolvedTodoGroups = evaluation.todoGroups
            nonMatchingTodoGroupPaths = []
        } else {
            var groups: [WorkspaceTodoPageGroup] = []
            var staleGroupPaths = Set<String>()
            for pageGroup in index.todos.sourceGroups {
                let liveItems = pageGroup.allItems.filter { liveTodoIDs.contains($0.id) }
                let staleItems = pageGroup.allItems.filter { nonMatchingTodoIDs.contains($0.id) }
                guard !liveItems.isEmpty || !staleItems.isEmpty else { continue }
                let groupItems: [WorkspaceTodoItem]
                if !liveItems.isEmpty {
                    // Only surface live matches in the group summary count/preview when the page still has matches.
                    groupItems = liveItems
                } else {
                    staleGroupPaths.insert(pageGroup.pagePath.lowercased())
                    groupItems = staleItems
                }
                groups.append(WorkspaceTodoPageGroup(
                    pagePath: pageGroup.pagePath,
                    title: pageGroup.title,
                    icon: pageGroup.icon,
                    isContact: pageGroup.isContact,
                    directoryLabel: pageGroup.directoryLabel,
                    topLevelFolder: pageGroup.topLevelFolder,
                    updatedAt: pageGroup.updatedAt,
                    pageTags: pageGroup.pageTags,
                    memberEntityIDs: pageGroup.memberEntityIDs,
                    frontmatterProperties: pageGroup.frontmatterProperties,
                    items: groupItems,
                    completedItems: []
                ))
            }
            resolvedTodoGroups = ViewEvaluator.sortTodoGroups(groups, by: view.sort, index: index)
            nonMatchingTodoGroupPaths = staleGroupPaths
        }

        // Entries (Notes & Contacts)
        let liveEntryPaths = Set(evaluation.entries.map { $0.path.lowercased() })
        let candidateStaleEntryPaths = activeSeenEntryPaths.subtracting(liveEntryPaths)
        let resolvedEntries: [WorkspaceEntrySummary]
        let nonMatchingEntryPaths: Set<String>

        if candidateStaleEntryPaths.isEmpty {
            resolvedEntries = evaluation.entries
            nonMatchingEntryPaths = []
        } else {
            let surviving = index.activeEntries.filter { candidateStaleEntryPaths.contains($0.path.lowercased()) }
            if surviving.isEmpty {
                resolvedEntries = evaluation.entries
                nonMatchingEntryPaths = []
            } else {
                nonMatchingEntryPaths = Set(surviving.map { $0.path.lowercased() })
                resolvedEntries = ViewEvaluator.sortEntries(evaluation.entries + surviving, by: view.sort)
            }
        }

        // Calendar
        let liveCalendarIDs = Set(evaluation.calendarItems.map(\.id))
        let reconciledSeenCalendarIDs = Set(activeSeenCalendarItems.map(\.id))
        let candidateStaleCalendarIDs = reconciledSeenCalendarIDs.subtracting(liveCalendarIDs)
        let resolvedCalendarItems: [WorkspaceCalendarItem]
        let nonMatchingCalendarIDs: Set<String>

        if candidateStaleCalendarIDs.isEmpty {
            resolvedCalendarItems = evaluation.calendarItems
            nonMatchingCalendarIDs = []
        } else {
            let surviving = index.calendar.items.filter { candidateStaleCalendarIDs.contains($0.id) }
            if surviving.isEmpty {
                resolvedCalendarItems = evaluation.calendarItems
                nonMatchingCalendarIDs = []
            } else {
                nonMatchingCalendarIDs = Set(surviving.map(\.id))
                resolvedCalendarItems = ViewEvaluator.sortCalendarItems(
                    evaluation.calendarItems + surviving,
                    by: view.sort,
                    index: index
                )
            }
        }

        return Resolved(
            entries: resolvedEntries,
            nonMatchingEntryPaths: nonMatchingEntryPaths,
            allowedTodoItemIDs: allowedTodoIDs,
            nonMatchingTodoItemIDs: nonMatchingTodoIDs,
            todoGroups: resolvedTodoGroups,
            nonMatchingTodoGroupPaths: nonMatchingTodoGroupPaths,
            calendarItems: resolvedCalendarItems,
            nonMatchingCalendarItemIDs: nonMatchingCalendarIDs
        )
    }

    // MARK: - Reconciliation

    private static func pageTodoSignatures(in index: WorkspaceIndex) -> [String: [PageTodoSignature]] {
        var result: [String: [PageTodoSignature]] = [:]
        for group in index.todos.sourceGroups {
            result[group.pagePath.lowercased()] = group.allItems.map {
                PageTodoSignature(id: $0.id, displayText: $0.displayText)
            }
        }
        return result
    }

    private func reconcileTodos(against index: WorkspaceIndex) -> [RetainedTodo] {
        guard !seenTodos.isEmpty else { return [] }
        var currentByPage: [String: [WorkspaceTodoItem]] = [:]
        for group in index.activeTodoGroups {
            currentByPage[group.pagePath.lowercased()] = group.allItems
        }

        var claimedIDs = Set<String>()
        var matched: [Int: RetainedTodo] = [:]

        // Pass 1: exact ID and exact displayText (fast path for unchanged & toggled todos)
        for (idx, retained) in seenTodos.enumerated() {
            guard let pageItems = currentByPage[retained.pagePath],
                  let hit = pageItems.first(where: {
                      !claimedIDs.contains($0.id) && $0.id == retained.id && $0.displayText == retained.displayText
                  }) else { continue }
            claimedIDs.insert(hit.id)
            matched[idx] = RetainedTodo(
                id: hit.id,
                pagePath: retained.pagePath,
                displayText: hit.displayText,
                lineLocation: hit.lineLocation
            )
        }

        // Pass 2: same pagePath + exact displayText (handles byte-offset shifts from edits/deletions above)
        for (idx, retained) in seenTodos.enumerated() where matched[idx] == nil {
            guard let pageItems = currentByPage[retained.pagePath] else { continue }
            let candidates = pageItems.filter { !claimedIDs.contains($0.id) && $0.displayText == retained.displayText }
            guard let hit = candidates.min(by: {
                abs($0.lineLocation - retained.lineLocation) < abs($1.lineLocation - retained.lineLocation)
            }) else { continue }
            claimedIDs.insert(hit.id)
            matched[idx] = RetainedTodo(
                id: hit.id,
                pagePath: retained.pagePath,
                displayText: hit.displayText,
                lineLocation: hit.lineLocation
            )
        }

        // Pass 3: in-place text edit at the exact same ID (e.g. removing a #tag from a retained todo),
        // rejecting unrelated existing items that merely shifted onto the same offset.
        for (idx, retained) in seenTodos.enumerated() where matched[idx] == nil {
            guard let pageItems = currentByPage[retained.pagePath],
                  let hit = pageItems.first(where: { !claimedIDs.contains($0.id) && $0.id == retained.id }) else {
                continue
            }
            let previousSignatures = lastPageTodoSignatures[retained.pagePath] ?? []
            let existedAtDifferentOffset = previousSignatures.contains {
                $0.displayText == hit.displayText && $0.id != retained.id
            }
            guard !existedAtDifferentOffset else { continue }
            claimedIDs.insert(hit.id)
            matched[idx] = RetainedTodo(
                id: hit.id,
                pagePath: retained.pagePath,
                displayText: hit.displayText,
                lineLocation: hit.lineLocation
            )
        }

        return seenTodos.indices.compactMap { matched[$0] }
    }

    private func reconcileCalendarItems(against index: WorkspaceIndex) -> [RetainedCalendarItem] {
        guard !seenCalendarItems.isEmpty else { return [] }
        let currentItems = index.activeCalendarItems
        var claimedIDs = Set<String>()
        var matched: [Int: RetainedCalendarItem] = [:]

        // Pass 1: exact ID match
        for (idx, retained) in seenCalendarItems.enumerated() {
            if let hit = currentItems.first(where: { !claimedIDs.contains($0.id) && $0.id == retained.id }) {
                claimedIDs.insert(hit.id)
                matched[idx] = RetainedCalendarItem(id: hit.id, pagePath: hit.pagePath.lowercased())
            }
        }

        // Pass 2: same pagePath fallback (e.g. due: changed to date: on the same note)
        for (idx, retained) in seenCalendarItems.enumerated() where matched[idx] == nil {
            if let hit = currentItems.first(where: {
                !claimedIDs.contains($0.id) && $0.pagePath.lowercased() == retained.pagePath
            }) {
                claimedIDs.insert(hit.id)
                matched[idx] = RetainedCalendarItem(id: hit.id, pagePath: hit.pagePath.lowercased())
            }
        }

        return seenCalendarItems.indices.compactMap { matched[$0] }
    }
}
