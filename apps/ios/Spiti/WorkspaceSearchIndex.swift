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

struct PropertyKeyValue: Hashable {
    let key: String
    let value: String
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
    let byPropertyKeyValue: [PropertyKeyValue: [Int32]]
    let byStatus: [String: [Int32]]
    let byAssignedMember: [UUID: [Int32]]
    let byMentionedMember: [UUID: [Int32]]
    let byPathPrefix: [String: [Int32]]
    let dueDate: DayBucketIndex
    let effectiveDate: DayBucketIndex
    let dateRange: DayBucketIndex
    let createdAt: DayBucketIndex
    let updatedAt: DayBucketIndex

    struct Builder {
        private var byTag: [String: [Int32]] = [:]
        private var byPropertyKey: [String: [Int32]] = [:]
        private var byPropertyKeyValue: [PropertyKeyValue: [Int32]] = [:]
        private var byStatus: [String: [Int32]] = [:]
        private var byAssignedMember: [UUID: [Int32]] = [:]
        private var byMentionedMember: [UUID: [Int32]] = [:]
        private var byPathPrefix: [String: [Int32]] = [:]
        private var duePairs: [(Date, Int32)] = []
        private var effectiveDatePairs: [(Date, Int32)] = []
        private var dateRangePairs: [(Date, Int32)] = []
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

        mutating func add(
            id: Int32,
            path: String,
            pathCatalog: LogicalPathCatalog,
            tags: some Collection<String>,
            deduplicateAndLowercaseTags: Bool = false,
            frontmatterProperties: [String: String],
            status: String? = nil,
            assignedMemberIDs: Set<UUID>,
            mentionedMemberIDs: Set<UUID>,
            dueDate: Date?,
            effectiveDate: Date?,
            dateRange: Date?,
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
            for (rawKey, rawVal) in frontmatterProperties {
                let val = rawVal.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !val.isEmpty else { continue }
                let key = WorkspaceSearchIndex.canonicalPropertyKey(rawKey)
                guard !key.isEmpty else { continue }
                byPropertyKey[key, default: []].append(id)
                byPropertyKeyValue[PropertyKeyValue(key: key, value: val.lowercased()), default: []].append(id)
            }
            for memberID in assignedMemberIDs {
                byAssignedMember[memberID, default: []].append(id)
            }
            for memberID in mentionedMemberIDs {
                byMentionedMember[memberID, default: []].append(id)
            }
            for prefix in WorkspaceSearchIndex.pathPrefixKeys(for: path, pathCatalog: pathCatalog) {
                byPathPrefix[prefix, default: []].append(id)
            }
            if let dueDate { duePairs.append((dueDate, id)) }
            if let effectiveDate { effectiveDatePairs.append((effectiveDate, id)) }
            if let dateRange { dateRangePairs.append((dateRange, id)) }
            if let createdAt { createdAtPairs.append((createdAt, id)) }
            updatedAtPairs.append((updatedAt, id))
        }

        func build() -> InvertedFacetTables {
            InvertedFacetTables(
                byTag: byTag,
                byPropertyKey: byPropertyKey,
                byPropertyKeyValue: byPropertyKeyValue,
                byStatus: byStatus,
                byAssignedMember: byAssignedMember,
                byMentionedMember: byMentionedMember,
                byPathPrefix: byPathPrefix,
                dueDate: DayBucketIndex.build(from: duePairs),
                effectiveDate: DayBucketIndex.build(from: effectiveDatePairs),
                dateRange: DayBucketIndex.build(from: dateRangePairs),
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
    let nonContactNonViewEntryIDs: [Int32]
    let todoEntryIDs: [Int32]
    let calendarEntryIDs: [Int32]
    let unassignedEntryIDs: [Int32]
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
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch trimmed {
        case "assigned_to", "assigned-to", "assigned to":
            return "assigned to"
        case "created_by", "created-by", "created by":
            return "created by"
        case "created_at", "created-at", "created at":
            return "created_at"
        case "date_range", "date range", "date-range":
            return "date-range"
        default:
            return trimmed
        }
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
        var nonContactNonViewEntryIDs: [Int32] = []
        var todoEntryIDs: [Int32] = []
        var calendarEntryIDs: [Int32] = []
        var unassignedEntryIDs: [Int32] = []
        var entryFacetsBuilder = InvertedFacetTables.Builder(capacity: entryCount)

        for (rawIdx, entry) in entries.enumerated() {
            let docID = Int32(rawIdx)
            allEntryIDs.append(docID)
            if entry.isArchived {
                archivedEntryIDs.append(docID)
            } else {
                activeEntryIDs.append(docID)
            }
            if entry.isContact { contactEntryIDs.append(docID) }
            if entry.isView { viewEntryIDs.append(docID) }
            if !entry.isContact && !entry.isView { nonContactNonViewEntryIDs.append(docID) }

            let lowerPath = entry.path.lowercased()
            let todoGroup = todoGroupByLowerPath[lowerPath]
            if todoGroup != nil { todoEntryIDs.append(docID) }
            if calendarLowerPaths.contains(lowerPath) { calendarEntryIDs.append(docID) }
            if entry.assignedMemberIDs.isEmpty { unassignedEntryIDs.append(docID) }

            let fmStatus = entry.frontmatterProperties["status"]?.lowercased() ?? ""
            let derivedStatus: String? = todoGroup.map { group in
                group.allItems.contains(where: { !$0.isChecked }) ? "open" : "done"
            }
            let effectiveStatus = (derivedStatus ?? fmStatus).lowercased()

            entryFacetsBuilder.add(
                id: docID,
                path: entry.path,
                pathCatalog: pathCatalog,
                tags: entry.tags,
                deduplicateAndLowercaseTags: true,
                frontmatterProperties: entry.frontmatterProperties,
                status: effectiveStatus,
                assignedMemberIDs: entry.assignedMemberIDs,
                mentionedMemberIDs: entry.mentionedMemberIDs,
                dueDate: entry.dueDate,
                effectiveDate: entry.calendarDate ?? entry.dateRange?.start,
                dateRange: entry.dateRange?.start,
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
            let entry = entriesByLowerPath[group.pagePath.lowercased()]
            if entry?.isArchived ?? false {
                todoGroupsArchived.append(gid)
            } else {
                todoGroupsActive.append(gid)
            }
            if group.isContact { todoGroupsContact.append(gid) }
            let calDate = entry?.calendarDate
            let dr = entry?.dateRange
            if group.dueDate != nil || calDate != nil || dr != nil {
                todoGroupsCalendar.append(gid)
            }

            var hasOpen = false
            var hasDone = false
            var pageTags = Set<String>()
            var pageAssigned = Set<UUID>()
            var pageMentioned = Set<UUID>()
            for item in group.allItems {
                if item.isChecked { hasDone = true } else { hasOpen = true }
                pageTags.formUnion(item.effectiveTags)
                pageAssigned.formUnion(item.assignedMemberIDs)
                pageMentioned.formUnion(item.effectiveMentionedMemberIDs)
                if let linkTarget = item.linkTarget,
                   let resolved = pathCatalog.resolveNoteLink(linkTarget, from: group.pagePath),
                   let child = entriesByLowerPath[resolved.lowercased()] {
                    pageAssigned.formUnion(child.assignedMemberIDs)
                    pageMentioned.formUnion(child.mentionedMemberIDs)
                }
            }
            if hasOpen { todoFacetsBuilder.addStatus("open", id: gid) }
            if hasDone { todoFacetsBuilder.addStatus("done", id: gid) }

            todoFacetsBuilder.add(
                id: gid,
                path: group.pagePath,
                pathCatalog: pathCatalog,
                tags: pageTags,
                frontmatterProperties: group.frontmatterProperties,
                assignedMemberIDs: pageAssigned,
                mentionedMemberIDs: pageMentioned,
                dueDate: group.dueDate,
                effectiveDate: calDate ?? dr?.start,
                dateRange: dr?.start,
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

            let calDate = item.kind == .date ? item.startDate : entry?.calendarDate
            let drStart = item.kind == .dateRange ? item.startDate : entry?.dateRange?.start

            calFacetsBuilder.add(
                id: cid,
                path: item.pagePath,
                pathCatalog: pathCatalog,
                tags: item.effectiveTags,
                frontmatterProperties: item.frontmatterProperties,
                status: item.frontmatterProperties["status"]?.lowercased(),
                assignedMemberIDs: item.assignedMemberIDs,
                mentionedMemberIDs: item.mentionedMemberIDs,
                dueDate: item.dueDate,
                effectiveDate: calDate ?? drStart,
                dateRange: drStart,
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
            nonContactNonViewEntryIDs: nonContactNonViewEntryIDs,
            todoEntryIDs: todoEntryIDs,
            calendarEntryIDs: calendarEntryIDs,
            unassignedEntryIDs: unassignedEntryIDs,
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
        let allowItemNegation: Bool
        let itemKind: String?
        let isContactIDs: [Int32]
        let isViewIDs: [Int32]
        let isTodoIDs: [Int32]
        let isCalendarIDs: [Int32]
        let isNoteIDs: [Int32]
        let unassignedIDs: [Int32]?
        let facets: InvertedFacetTables
    }

    func planEntryCandidates(
        group: FilterGroup,
        archived: ArchiveFilterMode,
        contactsOnlyDefault: Bool,
        includeViewNotes: Bool,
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
        if !includeViewNotes && !viewEntryIDs.isEmpty {
            universe = PostingList.subtract(universe, removing: viewEntryIDs)
        }
        guard !universe.isEmpty else { return [] }
        let tables = PlannerTables(
            universe: universe,
            allowItemNegation: true,
            itemKind: nil,
            isContactIDs: contactEntryIDs,
            isViewIDs: viewEntryIDs,
            isTodoIDs: todoEntryIDs,
            isCalendarIDs: calendarEntryIDs,
            isNoteIDs: nonContactNonViewEntryIDs,
            unassignedIDs: unassignedEntryIDs,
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
            allowItemNegation: false,
            itemKind: "todo",
            isContactIDs: todoGroupsContact,
            isViewIDs: [],
            isTodoIDs: allTodoGroupIDs,
            isCalendarIDs: todoGroupsCalendar,
            isNoteIDs: PostingList.subtract(allTodoGroupIDs, removing: todoGroupsContact),
            unassignedIDs: nil,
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
            allowItemNegation: true,
            itemKind: "calendar",
            isContactIDs: calItemsContact,
            isViewIDs: [],
            isTodoIDs: [],
            isCalendarIDs: allCalendarItemIDs,
            isNoteIDs: PostingList.subtract(allCalendarItemIDs, removing: calItemsContact),
            unassignedIDs: nil,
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
            return planPropertyRule(key: key, op: rule.op, value: rule.value, tables: tables)
        case .status:
            return planStatusRule(op: rule.op, value: rule.value, tables: tables)
        case .type:
            return planTypeRule(op: rule.op, value: rule.value, tables: tables)
        case .assigned:
            return planAssignedRule(op: rule.op, value: rule.value, tables: tables, currentMemberID: context.currentMemberID)
        case .mentions:
            return planMentionsRule(op: rule.op, value: rule.value, tables: tables, currentMemberID: context.currentMemberID)
        case .due:
            return planDateRule(op: rule.op, value: rule.value, index: tables.facets.dueDate, context: context)
        case .date:
            return planDateRule(op: rule.op, value: rule.value, index: tables.facets.effectiveDate, context: context)
        case .dateRange:
            return planDateRule(op: rule.op, value: rule.value, index: tables.facets.dateRange, context: context)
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
            return tables.allowItemNegation ? .exclude(matched) : .unindexed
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

    private func planPropertyRule(key: String, op: FilterOperator, value: FilterValue, tables: PlannerTables) -> CandidatePlan {
        if NoteDocument.isPluginComputedPropertyKey(key) {
            return .unindexed
        }
        let canonical = Self.canonicalPropertyKey(key)
        guard !canonical.isEmpty else { return .unindexed }
        switch op {
        case .exists:
            return .bounded(tables.facets.byPropertyKey[canonical] ?? [])
        case .isEmpty:
            return .exclude(tables.facets.byPropertyKey[canonical] ?? [])
        case .equals, .inList:
            let wanted = value.listValue
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
            guard !wanted.isEmpty else { return .unindexed }
            let lists = wanted.compactMap { tables.facets.byPropertyKeyValue[PropertyKeyValue(key: canonical, value: $0)] }
            return .bounded(PostingList.unionAll(lists))
        case .notEquals, .notInList:
            let wanted = value.listValue
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
            guard !wanted.isEmpty else { return .unindexed }
            let lists = wanted.compactMap { tables.facets.byPropertyKeyValue[PropertyKeyValue(key: canonical, value: $0)] }
            return .exclude(PostingList.unionAll(lists))
        case .contains, .startsWith:
            let wanted = value.listValue
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !wanted.isEmpty else { return .unindexed }
            // Narrow to documents that even define this property key.
            return .bounded(tables.facets.byPropertyKey[canonical] ?? [])
        case .lessThan, .lessThanOrEqual, .greaterThan, .greaterThanOrEqual:
            return .bounded(tables.facets.byPropertyKey[canonical] ?? [])
        default:
            return .unindexed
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
            return tables.allowItemNegation ? .exclude(matched) : .unindexed
        default:
            return .unindexed
        }
    }

    private func planTypeRule(op: FilterOperator, value: FilterValue, tables: PlannerTables) -> CandidatePlan {
        let wanted = value.listValue
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !wanted.isEmpty else { return .unindexed }
        var lists: [[Int32]] = []
        for raw in wanted {
            switch raw {
            case "todo", "todos":
                lists.append(tables.isTodoIDs)
            case "contact", "contacts":
                lists.append(tables.isContactIDs)
            case "calendar", "event", "events":
                lists.append(tables.isCalendarIDs)
            case "view", "views":
                lists.append(tables.isViewIDs)
            case "note", "notes":
                lists.append(tables.isNoteIDs)
            default:
                if let custom = tables.facets.byPropertyKeyValue[PropertyKeyValue(key: "type", value: raw)] {
                    lists.append(custom)
                }
                if let fixedKind = tables.itemKind, fixedKind == raw {
                    lists.append(tables.universe)
                }
            }
        }
        let matched = PostingList.unionAll(lists)
        switch op {
        case .equals, .inList:
            return .bounded(matched)
        case .notEquals, .notInList:
            return .exclude(matched)
        default:
            return .bounded(matched)
        }
    }

    private func planAssignedRule(
        op: FilterOperator,
        value: FilterValue,
        tables: PlannerTables,
        currentMemberID: UUID?
    ) -> CandidatePlan {
        switch op {
        case .isEmpty:
            if let unassigned = tables.unassignedIDs, tables.allowItemNegation {
                return .bounded(unassigned)
            }
            return .unindexed
        case .exists:
            if let unassigned = tables.unassignedIDs, tables.allowItemNegation {
                return .exclude(unassigned)
            }
            return .unindexed
        default:
            break
        }
        let tokens = value.listValue
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return .unindexed }

        var lists: [[Int32]] = []
        for token in tokens {
            let lower = token.lowercased()
            if lower == ViewAssigneeToken.unassigned {
                if let unassigned = tables.unassignedIDs {
                    lists.append(unassigned)
                } else {
                    return .unindexed
                }
            } else if lower == ViewAssigneeToken.currentUser || lower == "me" {
                if let currentMemberID, let ids = tables.facets.byAssignedMember[currentMemberID] {
                    lists.append(ids)
                }
            } else if let uuid = UUID(uuidString: token), let ids = tables.facets.byAssignedMember[uuid] {
                lists.append(ids)
            }
        }
        let matched = PostingList.unionAll(lists)
        switch op {
        case .equals, .inList:
            return .bounded(matched)
        case .notEquals, .notInList:
            return tables.allowItemNegation ? .exclude(matched) : .unindexed
        default:
            return .bounded(matched)
        }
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
            return tables.allowItemNegation ? .exclude(matched) : .unindexed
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
