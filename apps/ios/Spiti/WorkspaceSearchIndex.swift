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
        Int32(floor(date.timeIntervalSince1970 / 86_400.0))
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

    let byTag: [String: [Int32]]
    let byPropertyKey: [String: [Int32]]
    let byPropertyKeyValue: [PropertyKeyValue: [Int32]]
    let byEntryStatus: [String: [Int32]]
    let byFrontmatterStatus: [String: [Int32]]
    let byAssignedMember: [UUID: [Int32]]
    let unassignedEntryIDs: [Int32]
    let byMentionedMember: [UUID: [Int32]]
    let byPathPrefix: [String: [Int32]]

    let dueDateIndex: DayBucketIndex
    let effectiveDateIndex: DayBucketIndex
    let dateRangeIndex: DayBucketIndex
    let createdAtIndex: DayBucketIndex
    let updatedAtIndex: DayBucketIndex

    // Todo-group inverted indexes (indexed by position in `todos.sourceGroups`).
    let allTodoGroupIDs: [Int32]
    let todoGroupEntryID: [Int32]
    let todoGroupsActive: [Int32]
    let todoGroupsArchived: [Int32]
    let todoGroupsContact: [Int32]
    let todoGroupsCalendar: [Int32]
    let todoGroupsByStatus: [String: [Int32]]
    let todoGroupsByTag: [String: [Int32]]
    let todoGroupsByPropertyKey: [String: [Int32]]
    let todoGroupsByPropertyKeyValue: [PropertyKeyValue: [Int32]]
    let todoGroupsByAssignedMember: [UUID: [Int32]]
    let todoGroupsByMentionedMember: [UUID: [Int32]]
    let todoGroupsByPathPrefix: [String: [Int32]]
    let todoGroupsDueDate: DayBucketIndex
    let todoGroupsEffectiveDate: DayBucketIndex
    let todoGroupsDateRange: DayBucketIndex
    let todoGroupsCreatedAt: DayBucketIndex
    let todoGroupsUpdatedAt: DayBucketIndex

    // Calendar-item inverted indexes (indexed by position in `calendar.items`).
    let allCalendarItemIDs: [Int32]
    let calItemsActive: [Int32]
    let calItemsArchived: [Int32]
    let calItemsContact: [Int32]
    let calItemsByTag: [String: [Int32]]
    let calItemsByPropertyKey: [String: [Int32]]
    let calItemsByPropertyKeyValue: [PropertyKeyValue: [Int32]]
    let calItemsByFrontmatterStatus: [String: [Int32]]
    let calItemsByAssignedMember: [UUID: [Int32]]
    let calItemsByMentionedMember: [UUID: [Int32]]
    let calItemsByPathPrefix: [String: [Int32]]
    let calItemsDueDate: DayBucketIndex
    let calItemsEffectiveDate: DayBucketIndex
    let calItemsDateRange: DayBucketIndex
    let calItemsCreatedAt: DayBucketIndex
    let calItemsUpdatedAt: DayBucketIndex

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

        var byTag: [String: [Int32]] = [:]
        var byPropertyKey: [String: [Int32]] = [:]
        var byPropertyKeyValue: [PropertyKeyValue: [Int32]] = [:]
        var byEntryStatus: [String: [Int32]] = [:]
        var byFrontmatterStatus: [String: [Int32]] = [:]
        var byAssignedMember: [UUID: [Int32]] = [:]
        var unassignedEntryIDs: [Int32] = []
        var byMentionedMember: [UUID: [Int32]] = [:]
        var byPathPrefix: [String: [Int32]] = [:]

        var duePairs: [(Date, Int32)] = []
        var effectiveDatePairs: [(Date, Int32)] = []
        var dateRangePairs: [(Date, Int32)] = []
        var createdAtPairs: [(Date, Int32)] = []
        var updatedAtPairs: [(Date, Int32)] = []
        updatedAtPairs.reserveCapacity(entryCount)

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
            let hasTodo = todoGroup != nil
            if hasTodo { todoEntryIDs.append(docID) }
            if calendarLowerPaths.contains(lowerPath) { calendarEntryIDs.append(docID) }

            let fmStatus = entry.frontmatterProperties["status"]?.lowercased() ?? ""
            if !fmStatus.isEmpty {
                byFrontmatterStatus[fmStatus, default: []].append(docID)
            }
            let derivedStatus: String?
            if let todoGroup {
                let hasOpen = todoGroup.allItems.contains(where: { !$0.isChecked })
                derivedStatus = hasOpen ? "open" : "done"
            } else {
                derivedStatus = nil
            }
            let effectiveStatus = (derivedStatus ?? fmStatus).lowercased()
            if !effectiveStatus.isEmpty {
                byEntryStatus[effectiveStatus, default: []].append(docID)
            }

            if !entry.tags.isEmpty {
                var seenTags = Set<String>()
                for rawTag in entry.tags {
                    let tag = rawTag.lowercased()
                    if seenTags.insert(tag).inserted {
                        byTag[tag, default: []].append(docID)
                    }
                }
            }

            for (rawKey, rawVal) in entry.frontmatterProperties {
                let val = rawVal.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !val.isEmpty else { continue }
                let key = canonicalPropertyKey(rawKey)
                guard !key.isEmpty else { continue }
                byPropertyKey[key, default: []].append(docID)
                byPropertyKeyValue[PropertyKeyValue(key: key, value: val.lowercased()), default: []].append(docID)
            }

            if entry.assignedMemberIDs.isEmpty {
                unassignedEntryIDs.append(docID)
            } else {
                for id in entry.assignedMemberIDs {
                    byAssignedMember[id, default: []].append(docID)
                }
            }
            for id in entry.mentionedMemberIDs {
                byMentionedMember[id, default: []].append(docID)
            }

            for prefix in pathPrefixKeys(for: entry.path, pathCatalog: pathCatalog) {
                byPathPrefix[prefix, default: []].append(docID)
            }

            if let due = entry.dueDate { duePairs.append((due, docID)) }
            if let eff = entry.calendarDate ?? entry.dateRange?.start { effectiveDatePairs.append((eff, docID)) }
            if let dr = entry.dateRange?.start { dateRangePairs.append((dr, docID)) }
            if let created = entry.createdAt { createdAtPairs.append((created, docID)) }
            updatedAtPairs.append((entry.updatedAt, docID))
        }

        // Build todo-group inverted indexes.
        let todoCount = todos.sourceGroups.count
        var allTodoGroupIDs: [Int32] = []
        allTodoGroupIDs.reserveCapacity(todoCount)
        var todoGroupEntryID: [Int32] = []
        todoGroupEntryID.reserveCapacity(todoCount)
        var todoGroupsActive: [Int32] = []
        var todoGroupsArchived: [Int32] = []
        var todoGroupsContact: [Int32] = []
        var todoGroupsCalendar: [Int32] = []
        var todoGroupsByStatus: [String: [Int32]] = [:]
        var todoGroupsByTag: [String: [Int32]] = [:]
        var todoGroupsByPropertyKey: [String: [Int32]] = [:]
        var todoGroupsByPropertyKeyValue: [PropertyKeyValue: [Int32]] = [:]
        var todoGroupsByAssignedMember: [UUID: [Int32]] = [:]
        var todoGroupsByMentionedMember: [UUID: [Int32]] = [:]
        var todoGroupsByPathPrefix: [String: [Int32]] = [:]
        var todoDuePairs: [(Date, Int32)] = []
        var todoEffDatePairs: [(Date, Int32)] = []
        var todoDateRangePairs: [(Date, Int32)] = []
        var todoCreatedPairs: [(Date, Int32)] = []
        var todoUpdatedPairs: [(Date, Int32)] = []

        for (rawIdx, group) in todos.sourceGroups.enumerated() {
            let gid = Int32(rawIdx)
            allTodoGroupIDs.append(gid)
            let lowerPath = group.pagePath.lowercased()
            let entry = entriesByLowerPath[lowerPath]
            todoGroupEntryID.append(entryIDByLowerPath[lowerPath] ?? -1)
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
                   let resolved = WorkspacePath.resolveLink(linkTarget, from: group.pagePath, in: pathCatalog),
                   let child = entriesByLowerPath[resolved.lowercased()] {
                    pageAssigned.formUnion(child.assignedMemberIDs)
                    pageMentioned.formUnion(child.mentionedMemberIDs)
                }
            }
            if hasOpen { todoGroupsByStatus["open", default: []].append(gid) }
            if hasDone { todoGroupsByStatus["done", default: []].append(gid) }
            for tag in pageTags {
                todoGroupsByTag[tag, default: []].append(gid)
            }
            for id in pageAssigned {
                todoGroupsByAssignedMember[id, default: []].append(gid)
            }
            for id in pageMentioned {
                todoGroupsByMentionedMember[id, default: []].append(gid)
            }
            for (rawKey, rawVal) in group.frontmatterProperties {
                let val = rawVal.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !val.isEmpty else { continue }
                let key = canonicalPropertyKey(rawKey)
                guard !key.isEmpty else { continue }
                todoGroupsByPropertyKey[key, default: []].append(gid)
                todoGroupsByPropertyKeyValue[PropertyKeyValue(key: key, value: val.lowercased()), default: []].append(gid)
            }
            for prefix in pathPrefixKeys(for: group.pagePath, pathCatalog: pathCatalog) {
                todoGroupsByPathPrefix[prefix, default: []].append(gid)
            }
            if let due = group.dueDate { todoDuePairs.append((due, gid)) }
            if let eff = calDate ?? dr?.start { todoEffDatePairs.append((eff, gid)) }
            if let drStart = dr?.start { todoDateRangePairs.append((drStart, gid)) }
            if let created = entry?.createdAt { todoCreatedPairs.append((created, gid)) }
            todoUpdatedPairs.append((group.updatedAt, gid))
        }

        // Build calendar-item inverted indexes.
        let calCount = calendar.items.count
        var allCalendarItemIDs: [Int32] = []
        allCalendarItemIDs.reserveCapacity(calCount)
        var calItemsActive: [Int32] = []
        var calItemsArchived: [Int32] = []
        var calItemsContact: [Int32] = []
        var calItemsByTag: [String: [Int32]] = [:]
        var calItemsByPropertyKey: [String: [Int32]] = [:]
        var calItemsByPropertyKeyValue: [PropertyKeyValue: [Int32]] = [:]
        var calItemsByFrontmatterStatus: [String: [Int32]] = [:]
        var calItemsByAssignedMember: [UUID: [Int32]] = [:]
        var calItemsByMentionedMember: [UUID: [Int32]] = [:]
        var calItemsByPathPrefix: [String: [Int32]] = [:]
        var calDuePairs: [(Date, Int32)] = []
        var calEffDatePairs: [(Date, Int32)] = []
        var calDateRangePairs: [(Date, Int32)] = []
        var calCreatedPairs: [(Date, Int32)] = []
        var calUpdatedPairs: [(Date, Int32)] = []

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
            for tag in item.effectiveTags {
                calItemsByTag[tag, default: []].append(cid)
            }
            if let fmStatus = item.frontmatterProperties["status"]?.lowercased(), !fmStatus.isEmpty {
                calItemsByFrontmatterStatus[fmStatus, default: []].append(cid)
            }
            for (rawKey, rawVal) in item.frontmatterProperties {
                let val = rawVal.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !val.isEmpty else { continue }
                let key = canonicalPropertyKey(rawKey)
                guard !key.isEmpty else { continue }
                calItemsByPropertyKey[key, default: []].append(cid)
                calItemsByPropertyKeyValue[PropertyKeyValue(key: key, value: val.lowercased()), default: []].append(cid)
            }
            for id in item.assignedMemberIDs {
                calItemsByAssignedMember[id, default: []].append(cid)
            }
            for id in item.mentionedMemberIDs {
                calItemsByMentionedMember[id, default: []].append(cid)
            }
            for prefix in pathPrefixKeys(for: item.pagePath, pathCatalog: pathCatalog) {
                calItemsByPathPrefix[prefix, default: []].append(cid)
            }
            if let due = item.dueDate { calDuePairs.append((due, cid)) }
            let calDate = item.kind == .date ? item.startDate : entry?.calendarDate
            let drStart = item.kind == .dateRange ? item.startDate : entry?.dateRange?.start
            if let eff = calDate ?? drStart { calEffDatePairs.append((eff, cid)) }
            if let drStart { calDateRangePairs.append((drStart, cid)) }
            if let created = entry?.createdAt { calCreatedPairs.append((created, cid)) }
            calUpdatedPairs.append((item.updatedAt, cid))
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
            byTag: byTag,
            byPropertyKey: byPropertyKey,
            byPropertyKeyValue: byPropertyKeyValue,
            byEntryStatus: byEntryStatus,
            byFrontmatterStatus: byFrontmatterStatus,
            byAssignedMember: byAssignedMember,
            unassignedEntryIDs: unassignedEntryIDs,
            byMentionedMember: byMentionedMember,
            byPathPrefix: byPathPrefix,
            dueDateIndex: DayBucketIndex.build(from: duePairs),
            effectiveDateIndex: DayBucketIndex.build(from: effectiveDatePairs),
            dateRangeIndex: DayBucketIndex.build(from: dateRangePairs),
            createdAtIndex: DayBucketIndex.build(from: createdAtPairs),
            updatedAtIndex: DayBucketIndex.build(from: updatedAtPairs),
            allTodoGroupIDs: allTodoGroupIDs,
            todoGroupEntryID: todoGroupEntryID,
            todoGroupsActive: todoGroupsActive,
            todoGroupsArchived: todoGroupsArchived,
            todoGroupsContact: todoGroupsContact,
            todoGroupsCalendar: todoGroupsCalendar,
            todoGroupsByStatus: todoGroupsByStatus,
            todoGroupsByTag: todoGroupsByTag,
            todoGroupsByPropertyKey: todoGroupsByPropertyKey,
            todoGroupsByPropertyKeyValue: todoGroupsByPropertyKeyValue,
            todoGroupsByAssignedMember: todoGroupsByAssignedMember,
            todoGroupsByMentionedMember: todoGroupsByMentionedMember,
            todoGroupsByPathPrefix: todoGroupsByPathPrefix,
            todoGroupsDueDate: DayBucketIndex.build(from: todoDuePairs),
            todoGroupsEffectiveDate: DayBucketIndex.build(from: todoEffDatePairs),
            todoGroupsDateRange: DayBucketIndex.build(from: todoDateRangePairs),
            todoGroupsCreatedAt: DayBucketIndex.build(from: todoCreatedPairs),
            todoGroupsUpdatedAt: DayBucketIndex.build(from: todoUpdatedPairs),
            allCalendarItemIDs: allCalendarItemIDs,
            calItemsActive: calItemsActive,
            calItemsArchived: calItemsArchived,
            calItemsContact: calItemsContact,
            calItemsByTag: calItemsByTag,
            calItemsByPropertyKey: calItemsByPropertyKey,
            calItemsByPropertyKeyValue: calItemsByPropertyKeyValue,
            calItemsByFrontmatterStatus: calItemsByFrontmatterStatus,
            calItemsByAssignedMember: calItemsByAssignedMember,
            calItemsByMentionedMember: calItemsByMentionedMember,
            calItemsByPathPrefix: calItemsByPathPrefix,
            calItemsDueDate: DayBucketIndex.build(from: calDuePairs),
            calItemsEffectiveDate: DayBucketIndex.build(from: calEffDatePairs),
            calItemsDateRange: DayBucketIndex.build(from: calDateRangePairs),
            calItemsCreatedAt: DayBucketIndex.build(from: calCreatedPairs),
            calItemsUpdatedAt: DayBucketIndex.build(from: calUpdatedPairs)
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
        let byTag: [String: [Int32]]
        let byPropertyKey: [String: [Int32]]
        let byPropertyKeyValue: [PropertyKeyValue: [Int32]]
        let byStatus: [String: [Int32]]
        let byAssignedMember: [UUID: [Int32]]
        let unassignedIDs: [Int32]?
        let byMentionedMember: [UUID: [Int32]]
        let byPathPrefix: [String: [Int32]]
        let dueDate: DayBucketIndex
        let effectiveDate: DayBucketIndex
        let dateRange: DayBucketIndex
        let createdAt: DayBucketIndex
        let updatedAt: DayBucketIndex
    }

    func planEntryCandidates(
        group: FilterGroup,
        archived: ArchiveFilterMode,
        contactsOnlyDefault: Bool,
        includeViewNotes: Bool,
        context: SavedViewEvaluator.Context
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
            byTag: byTag,
            byPropertyKey: byPropertyKey,
            byPropertyKeyValue: byPropertyKeyValue,
            byStatus: byEntryStatus,
            byAssignedMember: byAssignedMember,
            unassignedIDs: unassignedEntryIDs,
            byMentionedMember: byMentionedMember,
            byPathPrefix: byPathPrefix,
            dueDate: dueDateIndex,
            effectiveDate: effectiveDateIndex,
            dateRange: dateRangeIndex,
            createdAt: createdAtIndex,
            updatedAt: updatedAtIndex
        )
        return resolvePlan(planGroup(group, tables: tables, context: context), universe: universe)
    }

    func planTodoGroupCandidates(
        group: FilterGroup,
        archived: ArchiveFilterMode,
        context: SavedViewEvaluator.Context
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
            byTag: todoGroupsByTag,
            byPropertyKey: todoGroupsByPropertyKey,
            byPropertyKeyValue: todoGroupsByPropertyKeyValue,
            byStatus: todoGroupsByStatus,
            byAssignedMember: todoGroupsByAssignedMember,
            unassignedIDs: nil,
            byMentionedMember: todoGroupsByMentionedMember,
            byPathPrefix: todoGroupsByPathPrefix,
            dueDate: todoGroupsDueDate,
            effectiveDate: todoGroupsEffectiveDate,
            dateRange: todoGroupsDateRange,
            createdAt: todoGroupsCreatedAt,
            updatedAt: todoGroupsUpdatedAt
        )
        return resolvePlan(planGroup(group, tables: tables, context: context), universe: universe)
    }

    func planCalendarItemCandidates(
        group: FilterGroup,
        archived: ArchiveFilterMode,
        context: SavedViewEvaluator.Context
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
            byTag: calItemsByTag,
            byPropertyKey: calItemsByPropertyKey,
            byPropertyKeyValue: calItemsByPropertyKeyValue,
            byStatus: calItemsByFrontmatterStatus,
            byAssignedMember: calItemsByAssignedMember,
            unassignedIDs: nil,
            byMentionedMember: calItemsByMentionedMember,
            byPathPrefix: calItemsByPathPrefix,
            dueDate: calItemsDueDate,
            effectiveDate: calItemsEffectiveDate,
            dateRange: calItemsDateRange,
            createdAt: calItemsCreatedAt,
            updatedAt: calItemsUpdatedAt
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
        context: SavedViewEvaluator.Context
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
        context: SavedViewEvaluator.Context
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
            return planDateRule(op: rule.op, value: rule.value, index: tables.dueDate, context: context)
        case .date:
            return planDateRule(op: rule.op, value: rule.value, index: tables.effectiveDate, context: context)
        case .dateRange:
            return planDateRule(op: rule.op, value: rule.value, index: tables.dateRange, context: context)
        case .createdAt:
            return planDateRule(op: rule.op, value: rule.value, index: tables.createdAt, context: context)
        case .updatedAt:
            return planDateRule(op: rule.op, value: rule.value, index: tables.updatedAt, context: context)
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
        let matched = PostingList.unionAll(wanted.compactMap { tables.byTag[$0] })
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
        let rawPrefixes = value.listValue
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !rawPrefixes.isEmpty else { return .unindexed }
        var lists: [[Int32]] = []
        for raw in rawPrefixes {
            let normalized = Self.normalizedPathPrefixQuery(raw)
            if normalized.isEmpty {
                // Empty prefix matches everything.
                if op == .notEquals || op == .notInList {
                    return .bounded([])
                }
                return .unindexed
            }
            if let ids = tables.byPathPrefix[normalized] {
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
        let canonical = Self.canonicalPropertyKey(key)
        guard !canonical.isEmpty else { return .unindexed }
        switch op {
        case .exists:
            return .bounded(tables.byPropertyKey[canonical] ?? [])
        case .isEmpty:
            return .exclude(tables.byPropertyKey[canonical] ?? [])
        case .equals, .inList:
            let wanted = value.listValue
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
            guard !wanted.isEmpty else { return .unindexed }
            let lists = wanted.compactMap { tables.byPropertyKeyValue[PropertyKeyValue(key: canonical, value: $0)] }
            return .bounded(PostingList.unionAll(lists))
        case .notEquals, .notInList:
            let wanted = value.listValue
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
            guard !wanted.isEmpty else { return .unindexed }
            let lists = wanted.compactMap { tables.byPropertyKeyValue[PropertyKeyValue(key: canonical, value: $0)] }
            return .exclude(PostingList.unionAll(lists))
        case .contains, .startsWith:
            let wanted = value.listValue
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !wanted.isEmpty else { return .unindexed }
            // Narrow to documents that even define this property key.
            return .bounded(tables.byPropertyKey[canonical] ?? [])
        case .lessThan, .lessThanOrEqual, .greaterThan, .greaterThanOrEqual:
            return .bounded(tables.byPropertyKey[canonical] ?? [])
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
        let matched = PostingList.unionAll(wanted.compactMap { tables.byStatus[$0] })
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
                if let custom = tables.byPropertyKeyValue[PropertyKeyValue(key: "type", value: raw)] {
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
            if lower == SavedViewAssigneeToken.unassigned {
                if let unassigned = tables.unassignedIDs {
                    lists.append(unassigned)
                } else {
                    return .unindexed
                }
            } else if lower == SavedViewAssigneeToken.currentUser || lower == "me" {
                if let currentMemberID, let ids = tables.byAssignedMember[currentMemberID] {
                    lists.append(ids)
                }
            } else if let uuid = UUID(uuidString: token), let ids = tables.byAssignedMember[uuid] {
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
            if lower == SavedViewAssigneeToken.currentUser || lower == "me" {
                if let currentMemberID, let ids = tables.byMentionedMember[currentMemberID] {
                    lists.append(ids)
                }
            } else if let uuid = UUID(uuidString: token), let ids = tables.byMentionedMember[uuid] {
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
        context: SavedViewEvaluator.Context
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
            guard let target = context.calendar.date(byAdding: .day, value: offsetDays, to: today) else { return nil }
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
                guard let window = preset.legacyWindow,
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
        for (tag, ids) in tables.byTag where tag.contains(tagQuery) {
            lists.append(ids)
        }
        return .bounded(PostingList.unionAll(lists))
    }
}
