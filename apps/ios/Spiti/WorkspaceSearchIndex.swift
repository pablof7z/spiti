import Foundation

enum PostingList {
    static func intersect(_ lhs: [Int32], _ rhs: [Int32]) -> [Int32] {
        guard !lhs.isEmpty, !rhs.isEmpty else { return [] }
        let (small, large) = lhs.count <= rhs.count ? (lhs, rhs) : (rhs, lhs)
        if small.count * 8 < large.count {
            return gallopIntersect(small: small, large: large)
        }
        var result: [Int32] = []
        result.reserveCapacity(small.count)
        var i = 0
        var j = 0
        while i < small.count && j < large.count {
            let a = small[i]
            let b = large[j]
            if a == b {
                result.append(a)
                i += 1
                j += 1
            } else if a < b {
                i += 1
            } else {
                j += 1
            }
        }
        return result
    }

    private static func gallopIntersect(small: [Int32], large: [Int32]) -> [Int32] {
        var result: [Int32] = []
        result.reserveCapacity(small.count)
        var low = 0
        let count = large.count
        for target in small {
            guard low < count else { break }
            if large[low] >= target {
                if large[low] == target {
                    result.append(target)
                    low += 1
                }
                continue
            }
            var step = 1
            var high = low + step
            while high < count && large[high] < target {
                low = high
                step <<= 1
                high = low + step
            }
            var lo = low + 1
            var hi = min(high, count - 1)
            while lo <= hi {
                let mid = lo + ((hi - lo) >> 1)
                let val = large[mid]
                if val < target {
                    lo = mid + 1
                } else {
                    hi = mid - 1
                }
            }
            low = lo
            if low < count && large[low] == target {
                result.append(target)
                low += 1
            }
        }
        return result
    }

    static func intersectAll(_ lists: [[Int32]]) -> [Int32] {
        guard let first = lists.first else { return [] }
        if lists.count == 1 { return first }
        let ordered = lists.sorted { $0.count < $1.count }
        guard !ordered[0].isEmpty else { return [] }
        var current = ordered[0]
        for idx in 1..<ordered.count {
            current = intersect(current, ordered[idx])
            if current.isEmpty { return [] }
        }
        return current
    }

    static func union(_ lhs: [Int32], _ rhs: [Int32]) -> [Int32] {
        if lhs.isEmpty { return rhs }
        if rhs.isEmpty { return lhs }
        var result: [Int32] = []
        result.reserveCapacity(lhs.count + rhs.count)
        var i = 0
        var j = 0
        while i < lhs.count && j < rhs.count {
            let a = lhs[i]
            let b = rhs[j]
            if a == b {
                result.append(a)
                i += 1
                j += 1
            } else if a < b {
                result.append(a)
                i += 1
            } else {
                result.append(b)
                j += 1
            }
        }
        if i < lhs.count { result.append(contentsOf: lhs[i...]) }
        if j < rhs.count { result.append(contentsOf: rhs[j...]) }
        return result
    }

    static func unionAll(_ lists: [[Int32]]) -> [Int32] {
        let nonEmpty = lists.filter { !$0.isEmpty }
        guard let first = nonEmpty.first else { return [] }
        if nonEmpty.count == 1 { return first }
        var current = first
        for idx in 1..<nonEmpty.count {
            current = union(current, nonEmpty[idx])
        }
        return current
    }

    static func subtract(_ base: [Int32], removing excluded: [Int32]) -> [Int32] {
        guard !base.isEmpty, !excluded.isEmpty else { return base }
        var result: [Int32] = []
        result.reserveCapacity(base.count)
        var i = 0
        var j = 0
        while i < base.count && j < excluded.count {
            let a = base[i]
            let b = excluded[j]
            if a == b {
                i += 1
                j += 1
            } else if a < b {
                result.append(a)
                i += 1
            } else {
                j += 1
            }
        }
        if i < base.count { result.append(contentsOf: base[i...]) }
        return result
    }
}

private struct PropertyKeyValue: Hashable {
    let key: String
    let value: PropertyEqualityKey
}

struct DayBucketIndex {
    let buckets: [(dayKey: Int32, docIDs: [Int32])]
    let presentDocIDs: [Int32]

    static let empty = DayBucketIndex(buckets: [], presentDocIDs: [])

    static func utcDayKey(for date: Date) -> Int32 {
        let day = floor(date.timeIntervalSince1970 / 86_400.0)
        // Keep one spare day at both ends for the planner's timezone padding.
        let lower = Double(Int32.min + 1)
        let upper = Double(Int32.max - 1)
        return Int32(min(max(day, lower), upper))
    }

    static func build(from pairs: [(Date, Int32)]) -> DayBucketIndex {
        guard !pairs.isEmpty else { return .empty }
        var grouped: [Int32: [Int32]] = [:]
        var present: [Int32] = []
        present.reserveCapacity(pairs.count)
        for (date, docID) in pairs {
            let key = utcDayKey(for: date)
            grouped[key, default: []].append(docID)
            present.append(docID)
        }
        let sortedBuckets = grouped
            .map { (dayKey: $0.key, docIDs: $0.value) }
            .sorted { $0.dayKey < $1.dayKey }
        return DayBucketIndex(buckets: sortedBuckets, presentDocIDs: present)
    }

    /// Returns a sorted superset of docIDs whose UTC day falls within [minDay, maxDay] (inclusive).
    /// Callers widen bounds by ±1 day to guarantee timezone safety across any Calendar/TimeZone.
    func docIDs(from minDay: Int32?, to maxDay: Int32?) -> [Int32] {
        guard !buckets.isEmpty else { return [] }
        let startIdx: Int
        if let minDay {
            startIdx = lowerBound(for: minDay)
        } else {
            startIdx = 0
        }
        let endIdx: Int
        if let maxDay {
            endIdx = upperBound(for: maxDay)
        } else {
            endIdx = buckets.count
        }
        guard startIdx < endIdx else { return [] }
        if endIdx - startIdx == 1 {
            return buckets[startIdx].docIDs
        }
        var collected: [Int32] = []
        for idx in startIdx..<endIdx {
            collected.append(contentsOf: buckets[idx].docIDs)
        }
        collected.sort()
        return collected
    }

    private func lowerBound(for target: Int32) -> Int {
        var lo = 0
        var hi = buckets.count
        while lo < hi {
            let mid = lo + ((hi - lo) >> 1)
            if buckets[mid].dayKey < target {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
    }

    private func upperBound(for target: Int32) -> Int {
        var lo = 0
        var hi = buckets.count
        while lo < hi {
            let mid = lo + ((hi - lo) >> 1)
            if buckets[mid].dayKey <= target {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
    }
}

struct InvertedFacetTables {
    let byTag: [String: [Int32]]
    let byPropertyKey: [String: [Int32]]
    fileprivate let byPropertyKeyValue: [PropertyKeyValue: [Int32]]
    let byStatus: [String: [Int32]]
    let byMentionedMember: [UUID: [Int32]]
    let byPathPrefix: [String: [Int32]]
    let createdAt: DayBucketIndex
    let updatedAt: DayBucketIndex

    struct Builder {
        private var byTag: [String: [Int32]] = [:]
        private var byPropertyKey: [String: [Int32]] = [:]
        private var byPropertyKeyValue: [PropertyKeyValue: [Int32]] = [:]
        private var byStatus: [String: [Int32]] = [:]
        private var byMentionedMember: [UUID: [Int32]] = [:]
        private var byPathPrefix: [String: [Int32]] = [:]
        private var createdAtPairs: [(Date, Int32)] = []
        private var updatedAtPairs: [(Date, Int32)] = []

        init(capacity: Int = 0) {
            if capacity > 0 {
                updatedAtPairs.reserveCapacity(capacity)
            }
        }

        mutating func addStatus(_ status: String, id: Int32) {
            guard !status.isEmpty else { return }
            byStatus[status, default: []].append(id)
        }

        private mutating func addProperties(_ pairs: some Sequence<(key: String, value: String)>, id: Int32) {
            for (rawKey, rawValue) in pairs {
                let value = PropertyEqualityKey(rawValue)
                guard !value.isEmpty else { continue }
                let key = PropertySchema.normalizeKey(rawKey)
                guard !key.isEmpty else { continue }

                // Each facet receives IDs in ascending order. Several values in one group
                // may normalize to the same posting, which should still contain the ID once.
                if byPropertyKey[key]?.last != id {
                    byPropertyKey[key, default: []].append(id)
                }
                let posting = PropertyKeyValue(key: key, value: value)
                if byPropertyKeyValue[posting]?.last != id {
                    byPropertyKeyValue[posting, default: []].append(id)
                }
            }
        }

        mutating func add(
            id: Int32,
            path: String,
            pathCatalog: LogicalPathCatalog,
            tags: some Collection<String>,
            deduplicateAndLowercaseTags: Bool = false,
            properties: some Sequence<(key: String, value: String)>,
            status: String? = nil,
            mentionedMemberIDs: Set<UUID>,
            createdAt: Date?,
            updatedAt: Date
        ) {
            if let status, !status.isEmpty {
                byStatus[status, default: []].append(id)
            }
            if !tags.isEmpty {
                if deduplicateAndLowercaseTags {
                    var seenTags = Set<String>()
                    for rawTag in tags {
                        let tag = rawTag.lowercased()
                        if seenTags.insert(tag).inserted {
                            byTag[tag, default: []].append(id)
                        }
                    }
                } else {
                    for tag in tags {
                        byTag[tag, default: []].append(id)
                    }
                }
            }
            addProperties(properties, id: id)
            for memberID in mentionedMemberIDs {
                byMentionedMember[memberID, default: []].append(id)
            }
            for prefix in WorkspaceSearchIndex.pathPrefixKeys(for: path, pathCatalog: pathCatalog) {
                byPathPrefix[prefix, default: []].append(id)
            }
            if let createdAt { createdAtPairs.append((createdAt, id)) }
            updatedAtPairs.append((updatedAt, id))
        }

        func build() -> InvertedFacetTables {
            InvertedFacetTables(
                byTag: byTag,
                byPropertyKey: byPropertyKey,
                byPropertyKeyValue: byPropertyKeyValue,
                byStatus: byStatus,
                byMentionedMember: byMentionedMember,
                byPathPrefix: byPathPrefix,
                createdAt: DayBucketIndex.build(from: createdAtPairs),
                updatedAt: DayBucketIndex.build(from: updatedAtPairs)
            )
        }
    }
}

struct WorkspaceSearchIndex {
    let entryIDByLowerPath: [String: Int32]
    let todoGroupByLowerPath: [String: WorkspaceTodoPageGroup]
    let calendarLowerPaths: Set<String>

    let allEntryIDs: [Int32]
    let activeEntryIDs: [Int32]
    let archivedEntryIDs: [Int32]
    let contactEntryIDs: [Int32]
    let viewEntryIDs: [Int32]
    let templateEntryIDs: [Int32]
    let plainNoteEntryIDs: [Int32]
    let todoEntryIDs: [Int32]
    let calendarEntryIDs: [Int32]
    let entryFacets: InvertedFacetTables

    // Todo-group inverted indexes (indexed by position in `todos.sourceGroups`).
    let allTodoGroupIDs: [Int32]
    let todoGroupsActive: [Int32]
    let todoGroupsArchived: [Int32]
    let todoGroupsContact: [Int32]
    let todoGroupsCalendar: [Int32]
    let todoGroupFacets: InvertedFacetTables

    // Calendar-item inverted indexes (indexed by position in `calendar.items`).
    let allCalendarItemIDs: [Int32]
    let calItemsActive: [Int32]
    let calItemsArchived: [Int32]
    let calItemsContact: [Int32]
    let calendarItemFacets: InvertedFacetTables

    static func canonicalPropertyKey(_ rawKey: String) -> String {
        PropertySchema.normalizeKey(rawKey)
    }

    static func pathPrefixKeys(for rawPath: String, pathCatalog: LogicalPathCatalog) -> [String] {
        let logical = pathCatalog.logicalPath(forStorage: rawPath)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
        guard !logical.isEmpty else { return [] }
        let parts = logical.split(separator: "/")
        var keys: [String] = []
        keys.reserveCapacity(parts.count)
        var running = ""
        for part in parts {
            running = running.isEmpty ? "/\(part)" : "\(running)/\(part)"
            keys.append(running)
        }
        return keys
    }

    static func normalizedPathPrefixQuery(_ rawPrefix: String) -> String {
        let trimmed = rawPrefix
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .lowercased()
        return trimmed.isEmpty ? "" : "/\(trimmed)"
    }

    static func build(
        entries: [WorkspaceEntrySummary],
        entriesByLowerPath: [String: WorkspaceEntrySummary],
        pathCatalog: LogicalPathCatalog,
        todos: WorkspaceTodoSnapshot,
        calendar: WorkspaceCalendarSnapshot
    ) -> WorkspaceSearchIndex {
        let entryCount = entries.count
        var entryIDByLowerPath: [String: Int32] = [:]
        entryIDByLowerPath.reserveCapacity(entryCount)
        for (idx, entry) in entries.enumerated() {
            let lower = entry.path.lowercased()
            if entryIDByLowerPath[lower] == nil {
                entryIDByLowerPath[lower] = Int32(idx)
            }
        }

        var todoGroupByLowerPath: [String: WorkspaceTodoPageGroup] = [:]
        todoGroupByLowerPath.reserveCapacity(todos.sourceGroups.count)
        for group in todos.sourceGroups {
            todoGroupByLowerPath[group.pagePath.lowercased()] = group
        }
        var calendarLowerPaths = Set<String>()
        calendarLowerPaths.reserveCapacity(calendar.items.count)
        for item in calendar.items {
            calendarLowerPaths.insert(item.pagePath.lowercased())
        }

        var allEntryIDs: [Int32] = []
        allEntryIDs.reserveCapacity(entryCount)
        var activeEntryIDs: [Int32] = []
        var archivedEntryIDs: [Int32] = []
        var contactEntryIDs: [Int32] = []
        var viewEntryIDs: [Int32] = []
        var templateEntryIDs: [Int32] = []
        var plainNoteEntryIDs: [Int32] = []
        var todoEntryIDs: [Int32] = []
        var calendarEntryIDs: [Int32] = []
        var entryFacetsBuilder = InvertedFacetTables.Builder(capacity: entryCount)

        for (rawIdx, entry) in entries.enumerated() {
            let docID = Int32(rawIdx)
            allEntryIDs.append(docID)
            if entry.isArchived {
                archivedEntryIDs.append(docID)
            } else {
                activeEntryIDs.append(docID)
            }
            switch entry.documentKind {
            case .contact: contactEntryIDs.append(docID)
            case .view: viewEntryIDs.append(docID)
            case .template: templateEntryIDs.append(docID)
            case .note: plainNoteEntryIDs.append(docID)
            }

            let lowerPath = entry.path.lowercased()
            let todoGroup = todoGroupByLowerPath[lowerPath]
            if todoGroup != nil { todoEntryIDs.append(docID) }
            if calendarLowerPaths.contains(lowerPath) { calendarEntryIDs.append(docID) }

            let derivedStatus: String? = todoGroup.map { group in
                group.allItems.contains(where: { !$0.isChecked }) ? "open" : "done"
            }

            entryFacetsBuilder.add(
                id: docID,
                path: entry.path,
                pathCatalog: pathCatalog,
                tags: entry.tags,
                deduplicateAndLowercaseTags: true,
                properties: entry.frontmatterProperties,
                status: derivedStatus,
                mentionedMemberIDs: entry.mentionedMemberIDs,
                createdAt: entry.createdAt,
                updatedAt: entry.updatedAt
            )
        }

        // Build todo-group inverted indexes.
        let todoCount = todos.sourceGroups.count
        var allTodoGroupIDs: [Int32] = []
        allTodoGroupIDs.reserveCapacity(todoCount)
        var todoGroupsActive: [Int32] = []
        var todoGroupsArchived: [Int32] = []
        var todoGroupsContact: [Int32] = []
        var todoGroupsCalendar: [Int32] = []
        var todoFacetsBuilder = InvertedFacetTables.Builder(capacity: todoCount)

        for (rawIdx, group) in todos.sourceGroups.enumerated() {
            let gid = Int32(rawIdx)
            allTodoGroupIDs.append(gid)
            let lowerPath = group.pagePath.lowercased()
            let entry = entriesByLowerPath[lowerPath]
            if entry?.isArchived ?? false {
                todoGroupsArchived.append(gid)
            } else {
                todoGroupsActive.append(gid)
            }
            if group.isContact { todoGroupsContact.append(gid) }
            if calendarLowerPaths.contains(lowerPath) {
                todoGroupsCalendar.append(gid)
            }

            var hasOpen = false
            var hasDone = false
            var pageTags = Set<String>()
            var pageMentioned = Set<UUID>()
            // A positive candidate can match any one of the group's effective rows.
            var possibleProperties: [String: Set<String>] = [:]
            var propertySourcePaths = Set<String?>()
            for item in group.allItems {
                if item.isChecked { hasDone = true } else { hasOpen = true }
                pageTags.formUnion(item.effectiveTags)
                let metadata = group.filterMetadata(for: item, pathCatalog: pathCatalog) { entriesByLowerPath[$0] }
                pageMentioned.formUnion(metadata.mentionedMemberIDs)
                if propertySourcePaths.insert(metadata.propertySourcePath).inserted {
                    for (key, value) in metadata.properties {
                        possibleProperties[key, default: []].insert(value)
                    }
                }
            }
            if hasOpen { todoFacetsBuilder.addStatus("open", id: gid) }
            if hasDone { todoFacetsBuilder.addStatus("done", id: gid) }

            todoFacetsBuilder.add(
                id: gid,
                path: group.pagePath,
                pathCatalog: pathCatalog,
                tags: pageTags,
                properties: possibleProperties.lazy.flatMap { key, values in
                    values.lazy.map { (key: key, value: $0) }
                },
                mentionedMemberIDs: pageMentioned,
                createdAt: entry?.createdAt,
                updatedAt: group.updatedAt
            )
        }

        // Build calendar-item inverted indexes.
        let calCount = calendar.items.count
        var allCalendarItemIDs: [Int32] = []
        allCalendarItemIDs.reserveCapacity(calCount)
        var calItemsActive: [Int32] = []
        var calItemsArchived: [Int32] = []
        var calItemsContact: [Int32] = []
        var calFacetsBuilder = InvertedFacetTables.Builder(capacity: calCount)

        for (rawIdx, item) in calendar.items.enumerated() {
            let cid = Int32(rawIdx)
            allCalendarItemIDs.append(cid)
            let entry = entriesByLowerPath[item.pagePath.lowercased()]
            if entry?.isArchived ?? false {
                calItemsArchived.append(cid)
            } else {
                calItemsActive.append(cid)
            }
            if item.isContact { calItemsContact.append(cid) }

            calFacetsBuilder.add(
                id: cid,
                path: item.pagePath,
                pathCatalog: pathCatalog,
                tags: item.effectiveTags,
                properties: item.frontmatterProperties,
                status: nil,
                mentionedMemberIDs: item.mentionedMemberIDs,
                createdAt: entry?.createdAt,
                updatedAt: item.updatedAt
            )
        }

        return WorkspaceSearchIndex(
            entryIDByLowerPath: entryIDByLowerPath,
            todoGroupByLowerPath: todoGroupByLowerPath,
            calendarLowerPaths: calendarLowerPaths,
            allEntryIDs: allEntryIDs,
            activeEntryIDs: activeEntryIDs,
            archivedEntryIDs: archivedEntryIDs,
            contactEntryIDs: contactEntryIDs,
            viewEntryIDs: viewEntryIDs,
            templateEntryIDs: templateEntryIDs,
            plainNoteEntryIDs: plainNoteEntryIDs,
            todoEntryIDs: todoEntryIDs,
            calendarEntryIDs: calendarEntryIDs,
            entryFacets: entryFacetsBuilder.build(),
            allTodoGroupIDs: allTodoGroupIDs,
            todoGroupsActive: todoGroupsActive,
            todoGroupsArchived: todoGroupsArchived,
            todoGroupsContact: todoGroupsContact,
            todoGroupsCalendar: todoGroupsCalendar,
            todoGroupFacets: todoFacetsBuilder.build(),
            allCalendarItemIDs: allCalendarItemIDs,
            calItemsActive: calItemsActive,
            calItemsArchived: calItemsArchived,
            calItemsContact: calItemsContact,
            calendarItemFacets: calFacetsBuilder.build()
        )
    }
}


// MARK: - Cost-Based Candidate Planner

extension WorkspaceSearchIndex {
    private enum CandidatePlan {
        case bounded([Int32])
        case exclude([Int32])
        case unindexed
    }

    private struct PlannerTables {
        let universe: [Int32]
        let facetsArePerItem: Bool
        let isContactIDs: [Int32]
        let isViewIDs: [Int32]
        let isTemplateIDs: [Int32]
        let isTodoIDs: [Int32]
        let isCalendarIDs: [Int32]
        let isNoteIDs: [Int32]
        let facets: InvertedFacetTables

        func excludingPerItemMatches(_ ids: @autoclosure () -> [Int32]) -> CandidatePlan {
            facetsArePerItem ? .exclude(ids()) : .unindexed
        }
    }

    func planEntryCandidates(
        group: FilterGroup,
        archived: ArchiveFilterMode,
        contactsOnlyDefault: Bool,
        includedNonContentKinds: Set<NoteDocument.DocumentKind>,
        context: ViewEvaluator.Context
    ) -> [Int32] {
        var universe: [Int32]
        switch archived {
        case .exclude: universe = activeEntryIDs
        case .include: universe = allEntryIDs
        case .only: universe = archivedEntryIDs
        }
        if contactsOnlyDefault {
            universe = PostingList.intersect(universe, contactEntryIDs)
        }
        if !includedNonContentKinds.contains(.view) && !viewEntryIDs.isEmpty {
            universe = PostingList.subtract(universe, removing: viewEntryIDs)
        }
        if !includedNonContentKinds.contains(.template) && !templateEntryIDs.isEmpty {
            universe = PostingList.subtract(universe, removing: templateEntryIDs)
        }
        guard !universe.isEmpty else { return [] }
        let tables = PlannerTables(
            universe: universe,
            facetsArePerItem: true,
            isContactIDs: contactEntryIDs,
            isViewIDs: viewEntryIDs,
            isTemplateIDs: templateEntryIDs,
            isTodoIDs: todoEntryIDs,
            isCalendarIDs: calendarEntryIDs,
            isNoteIDs: plainNoteEntryIDs,
            facets: entryFacets
        )
        return resolvePlan(planGroup(group, tables: tables, context: context), universe: universe)
    }

    func planTodoGroupCandidates(
        group: FilterGroup,
        archived: ArchiveFilterMode,
        context: ViewEvaluator.Context
    ) -> [Int32] {
        let universe: [Int32]
        switch archived {
        case .exclude: universe = todoGroupsActive
        case .include: universe = allTodoGroupIDs
        case .only: universe = todoGroupsArchived
        }
        guard !universe.isEmpty else { return [] }
        let tables = PlannerTables(
            universe: universe,
            facetsArePerItem: false,
            isContactIDs: todoGroupsContact,
            isViewIDs: [],
            isTemplateIDs: [],
            isTodoIDs: allTodoGroupIDs,
            isCalendarIDs: todoGroupsCalendar,
            isNoteIDs: PostingList.subtract(allTodoGroupIDs, removing: todoGroupsContact),
            facets: todoGroupFacets
        )
        return resolvePlan(planGroup(group, tables: tables, context: context), universe: universe)
    }

    func planCalendarItemCandidates(
        group: FilterGroup,
        archived: ArchiveFilterMode,
        context: ViewEvaluator.Context
    ) -> [Int32] {
        let universe: [Int32]
        switch archived {
        case .exclude: universe = calItemsActive
        case .include: universe = allCalendarItemIDs
        case .only: universe = calItemsArchived
        }
        guard !universe.isEmpty else { return [] }
        let tables = PlannerTables(
            universe: universe,
            facetsArePerItem: true,
            isContactIDs: calItemsContact,
            isViewIDs: [],
            isTemplateIDs: [],
            isTodoIDs: [],
            isCalendarIDs: allCalendarItemIDs,
            isNoteIDs: PostingList.subtract(allCalendarItemIDs, removing: calItemsContact),
            facets: calendarItemFacets
        )
        return resolvePlan(planGroup(group, tables: tables, context: context), universe: universe)
    }

    private func resolvePlan(_ plan: CandidatePlan, universe: [Int32]) -> [Int32] {
        switch plan {
        case .bounded(let ids):
            return PostingList.intersect(universe, ids)
        case .exclude(let excluded):
            return PostingList.subtract(universe, removing: excluded)
        case .unindexed:
            return universe
        }
    }

    private func planGroup(
        _ group: FilterGroup,
        tables: PlannerTables,
        context: ViewEvaluator.Context
    ) -> CandidatePlan {
        let nonEmptyChildren = group.children.filter { node in
            if case .group(let sub) = node { return !sub.children.isEmpty }
            return true
        }
        guard !nonEmptyChildren.isEmpty else { return .unindexed }

        switch group.match {
        case .all:
            var positives: [[Int32]] = []
            var excludes: [[Int32]] = []
            for child in nonEmptyChildren {
                let childPlan: CandidatePlan
                switch child {
                case .group(let sub): childPlan = planGroup(sub, tables: tables, context: context)
                case .rule(let rule): childPlan = planRule(rule, tables: tables, context: context)
                }
                switch childPlan {
                case .bounded(let ids):
                    if ids.isEmpty { return .bounded([]) }
                    positives.append(ids)
                case .exclude(let ids):
                    if !ids.isEmpty { excludes.append(ids) }
                case .unindexed:
                    break
                }
            }
            if !positives.isEmpty {
                var current = PostingList.intersectAll(positives)
                if current.isEmpty { return .bounded([]) }
                for ex in excludes {
                    current = PostingList.subtract(current, removing: ex)
                    if current.isEmpty { return .bounded([]) }
                }
                return .bounded(current)
            }
            if !excludes.isEmpty {
                return .exclude(PostingList.unionAll(excludes))
            }
            return .unindexed

        case .any:
            var unionParts: [[Int32]] = []
            for child in nonEmptyChildren {
                let childPlan: CandidatePlan
                switch child {
                case .group(let sub): childPlan = planGroup(sub, tables: tables, context: context)
                case .rule(let rule): childPlan = planRule(rule, tables: tables, context: context)
                }
                switch childPlan {
                case .bounded(let ids):
                    unionParts.append(ids)
                case .exclude(let ids):
                    unionParts.append(PostingList.subtract(tables.universe, removing: ids))
                case .unindexed:
                    return .unindexed
                }
            }
            return .bounded(PostingList.unionAll(unionParts))
        }
    }

    private func planRule(
        _ rule: FilterRule,
        tables: PlannerTables,
        context: ViewEvaluator.Context
    ) -> CandidatePlan {
        switch rule.field {
        case .tags:
            return planTagsRule(op: rule.op, value: rule.value, tables: tables)
        case .path:
            return planPathRule(op: rule.op, value: rule.value, tables: tables)
        case .property(let key):
            return planPropertyRule(key: key, op: rule.op, value: rule.value, tables: tables, context: context)
        case .status:
            return planStatusRule(op: rule.op, value: rule.value, tables: tables)
        case .type:
            return planTypeRule(op: rule.op, value: rule.value, tables: tables)
        case .mentions:
            return planMentionsRule(op: rule.op, value: rule.value, tables: tables, currentMemberID: context.currentMemberID)
        case .createdAt:
            return planDateRule(op: rule.op, value: rule.value, index: tables.facets.createdAt, context: context)
        case .updatedAt:
            return planDateRule(op: rule.op, value: rule.value, index: tables.facets.updatedAt, context: context)
        case .presence, .lastPresence:
            return .unindexed
        case .text:
            return planTextRule(op: rule.op, value: rule.value, tables: tables)
        }
    }

    private func planTagsRule(op: FilterOperator, value: FilterValue, tables: PlannerTables) -> CandidatePlan {
        if op == .exists || op == .isEmpty { return .unindexed }
        let wanted = value.listValue
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ")).lowercased() }
            .filter { !$0.isEmpty }
        guard !wanted.isEmpty else { return .unindexed }
        let matched = PostingList.unionAll(wanted.compactMap { tables.facets.byTag[$0] })
        switch op {
        case .equals, .inList, .contains:
            return .bounded(matched)
        case .notEquals, .notInList:
            return tables.excludingPerItemMatches(matched)
        default:
            return .bounded(matched)
        }
    }

    private func planPathRule(op: FilterOperator, value: FilterValue, tables: PlannerTables) -> CandidatePlan {
        let isNegated = op == .notEquals || op == .notInList
        // Prefix postings include deeper descendants. They can narrow inclusion,
        // but only the evaluator knows which descendants to exclude.
        if isNegated, value.maxPathDepth != nil { return .unindexed }
        let rawPrefixes = value.listValue
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !rawPrefixes.isEmpty else { return .unindexed }
        var lists: [[Int32]] = []
        for raw in rawPrefixes {
            let normalized = Self.normalizedPathPrefixQuery(raw)
            if normalized.isEmpty {
                // Empty prefix matches everything.
                return isNegated ? .bounded([]) : .unindexed
            }
            if let ids = tables.facets.byPathPrefix[normalized] {
                lists.append(ids)
            }
        }
        let matched = PostingList.unionAll(lists)
        switch op {
        case .notEquals, .notInList:
            return .exclude(matched)
        default:
            return .bounded(matched)
        }
    }

    private func planPropertyRule(
        key: String,
        op: FilterOperator,
        value: FilterValue,
        tables: PlannerTables,
        context: ViewEvaluator.Context
    ) -> CandidatePlan {
        if PropertySchema.isPluginComputedKey(key) {
            return .unindexed
        }
        let canonical = PropertySchema.normalizeKey(key)
        guard !canonical.isEmpty else { return .unindexed }
        let keyMatches = tables.facets.byPropertyKey[canonical] ?? []
        switch op {
        case .exists:
            return .bounded(keyMatches)
        case .isEmpty:
            return tables.excludingPerItemMatches(keyMatches)
        case .equals, .inList, .notEquals, .notInList:
            let isNegated = op == .notEquals || op == .notInList
            let presencePlan: CandidatePlan = isNegated ? .unindexed : .bounded(keyMatches)
            guard let operands = value.propertyTextEqualityOperands else { return presencePlan }
            guard !operands.isEmpty else { return .unindexed }
            guard context.propertyRegistry.registeredType(forKey: canonical) == .string else {
                // An inferred number can match a nonnumeric operand without textual equality.
                return presencePlan
            }
            var values: [PropertyEqualityKey] = []
            for operand in operands {
                guard case .literal(let value) = operand else { return presencePlan }
                values.append(value)
            }
            func valueMatches() -> [Int32] {
                PostingList.unionAll(values.compactMap {
                    tables.facets.byPropertyKeyValue[PropertyKeyValue(key: canonical, value: $0)]
                })
            }
            return isNegated ? tables.excludingPerItemMatches(valueMatches()) : .bounded(valueMatches())
        case .contains, .startsWith, .lessThan, .lessThanOrEqual, .greaterThan, .greaterThanOrEqual:
            if case .none = value { return .unindexed }
            if case .string(let s) = value, s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .unindexed
            }
            if case .stringList(let list) = value, list.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                return .unindexed
            }
            return .bounded(keyMatches)
        }
    }

    private func planStatusRule(op: FilterOperator, value: FilterValue, tables: PlannerTables) -> CandidatePlan {
        if op == .exists || op == .isEmpty { return .unindexed }
        let wanted = value.listValue
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !wanted.isEmpty else {
            return (op == .equals || op == .inList) ? .bounded([]) : .unindexed
        }
        let matched = PostingList.unionAll(wanted.compactMap { tables.facets.byStatus[$0] })
        switch op {
        case .equals, .inList:
            return .bounded(matched)
        case .notEquals, .notInList:
            return tables.excludingPerItemMatches(matched)
        default:
            return .unindexed
        }
    }

    private func planTypeRule(op: FilterOperator, value: FilterValue, tables: PlannerTables) -> CandidatePlan {
        let types = value.trimmedListValue.map(ViewTypeOperand.init)
        guard !types.isEmpty else { return .unindexed }
        var lists: [[Int32]] = []
        var includesCustomType = false
        for type in types {
            switch type {
            case .todo: lists.append(tables.isTodoIDs)
            case .contact: lists.append(tables.isContactIDs)
            case .calendar: lists.append(tables.isCalendarIDs)
            case .view: lists.append(tables.isViewIDs)
            case .template: lists.append(tables.isTemplateIDs)
            case .note: lists.append(tables.isNoteIDs)
            case .custom(let value):
                includesCustomType = true
                let key = PropertyKeyValue(key: ViewTypeOperand.frontmatterKey, value: value)
                if let matches = tables.facets.byPropertyKeyValue[key] {
                    lists.append(matches)
                }
            }
        }
        guard op == .notEquals || op == .notInList else {
            return .bounded(PostingList.unionAll(lists))
        }
        // The built-in kinds describe the page or presentation, so all rows agree.
        if includesCustomType { return tables.excludingPerItemMatches(PostingList.unionAll(lists)) }
        return .exclude(PostingList.unionAll(lists))
    }

    private func planMentionsRule(
        op: FilterOperator,
        value: FilterValue,
        tables: PlannerTables,
        currentMemberID: UUID?
    ) -> CandidatePlan {
        if op == .isEmpty || op == .exists { return .unindexed }
        let tokens = value.listValue
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return .unindexed }

        var lists: [[Int32]] = []
        for token in tokens {
            let lower = token.lowercased()
            if lower == ViewAssigneeToken.currentUser || lower == "me" {
                if let currentMemberID, let ids = tables.facets.byMentionedMember[currentMemberID] {
                    lists.append(ids)
                }
            } else if let uuid = UUID(uuidString: token), let ids = tables.facets.byMentionedMember[uuid] {
                lists.append(ids)
            }
        }
        let matched = PostingList.unionAll(lists)
        switch op {
        case .equals, .inList:
            return .bounded(matched)
        case .notEquals, .notInList:
            return tables.excludingPerItemMatches(matched)
        default:
            return .bounded(matched)
        }
    }

    private func planDateRule(
        op: FilterOperator,
        value: FilterValue,
        index: DayBucketIndex,
        context: ViewEvaluator.Context
    ) -> CandidatePlan {
        switch op {
        case .exists:
            return .bounded(index.presentDocIDs)
        case .isEmpty:
            return .exclude(index.presentDocIDs)
        case .notEquals:
            return .unindexed
        default:
            break
        }

        let dateValue: FilterDateValue
        switch value {
        case .date(let d): dateValue = d
        case .string(let s):
            if let preset = DateFilterPreset(rawValue: s) {
                dateValue = .preset(preset)
            } else {
                dateValue = .absolute(s)
            }
        default:
            return .unindexed
        }

        let today = context.calendar.startOfDay(for: context.now)
        func utcDay(offsetDays: Int) -> Int32? {
            // Calendar arithmetic can wrap offsets that do not fit its day range.
            // The evaluator can compare these offsets directly without adding them.
            guard Int32(exactly: offsetDays) != nil,
                  let target = context.calendar.date(byAdding: .day, value: offsetDays, to: today) else { return nil }
            return DayBucketIndex.utcDayKey(for: target)
        }

        // Widen bounds by ±1 UTC day so timezone/DST differences never drop a valid match.
        switch dateValue {
        case .window(let window):
            guard let lo = utcDay(offsetDays: window.bounds.lowerBound),
                  let hi = utcDay(offsetDays: window.bounds.upperBound) else { return .unindexed }
            return .bounded(index.docIDs(from: lo - 1, to: hi + 1))
        case .preset(let preset):
            switch preset {
            case .hasDate:
                return .bounded(index.presentDocIDs)
            case .overdue:
                guard let todayDay = utcDay(offsetDays: 0) else { return .unindexed }
                return .bounded(index.docIDs(from: nil, to: todayDay + 1))
            case .today:
                guard let todayDay = utcDay(offsetDays: 0) else { return .unindexed }
                return .bounded(index.docIDs(from: todayDay - 1, to: todayDay + 1))
            case .next7Days, .past7Days:
                guard let window = preset.dateWindow,
                      let lo = utcDay(offsetDays: window.bounds.lowerBound),
                      let hi = utcDay(offsetDays: window.bounds.upperBound) else { return .unindexed }
                return .bounded(index.docIDs(from: lo - 1, to: hi + 1))
            }
        case .relativeDays(let offset):
            guard let threshold = utcDay(offsetDays: offset) else { return .unindexed }
            return planDateComparison(op: op, thresholdDay: threshold, index: index)
        case .relative(let amount, let unit, let direction):
            let clamped = max(amount, 0)
            let signedAmount = direction == .ago ? -clamped : clamped
            let base = unit.isSubDay ? context.now : today
            guard let target = context.calendar.date(byAdding: unit.calendarComponent, value: signedAmount, to: base) else {
                return .unindexed
            }
            let threshold = DayBucketIndex.utcDayKey(for: target)
            return planDateComparison(op: op, thresholdDay: threshold, index: index)
        case .absolute(let iso):
            guard let parsed = NoteDocument.parseFlexibleDate(iso) else { return .bounded([]) }
            let threshold = DayBucketIndex.utcDayKey(for: context.calendar.startOfDay(for: parsed))
            return planDateComparison(op: op, thresholdDay: threshold, index: index)
        }
    }

    private func planDateComparison(op: FilterOperator, thresholdDay: Int32, index: DayBucketIndex) -> CandidatePlan {
        switch op {
        case .equals:
            return .bounded(index.docIDs(from: thresholdDay - 1, to: thresholdDay + 1))
        case .lessThan, .lessThanOrEqual:
            return .bounded(index.docIDs(from: nil, to: thresholdDay + 1))
        case .greaterThan, .greaterThanOrEqual:
            return .bounded(index.docIDs(from: thresholdDay - 1, to: nil))
        default:
            return .bounded(index.docIDs(from: thresholdDay - 1, to: thresholdDay + 1))
        }
    }

    private func planTextRule(op: FilterOperator, value: FilterValue, tables: PlannerTables) -> CandidatePlan {
        guard op != .notEquals else { return .unindexed }
        let query = value.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.hasPrefix("#") else { return .unindexed }
        let tagQuery = String(query.dropFirst()).lowercased()
        guard !tagQuery.isEmpty else { return .unindexed }
        // Tag vocabulary is tiny compared to N notes; collect all matching tag posting lists.
        var lists: [[Int32]] = []
        for (tag, ids) in tables.facets.byTag where tag.contains(tagQuery) {
            lists.append(ids)
        }
        return .bounded(PostingList.unionAll(lists))
    }
}
