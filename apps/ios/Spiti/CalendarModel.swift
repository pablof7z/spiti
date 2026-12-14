import Foundation

enum WorkspaceCalendarItemKind: String, Equatable, Hashable, CaseIterable {
    case date
    case due
    case dateRange = "date-range"

    var sortPriority: Int {
        switch self {
        case .dateRange: return 0
        case .date: return 1
        case .due: return 2
        }
    }

    var badgeLabel: String {
        switch self {
        case .date: return "All day"
        case .due: return "Due"
        case .dateRange: return "Range"
        }
    }
}

struct WorkspaceCalendarItem: Equatable, Identifiable, Hashable {
    let id: String
    let pagePath: String
    let title: String
    let icon: String?
    let isContact: Bool
    let directoryLabel: String?
    let topLevelFolder: String?
    let updatedAt: Date
    let dueDate: Date?
    let kind: WorkspaceCalendarItemKind
    let startDate: Date
    let endDate: Date
    let isAllDay: Bool
    let effectiveTags: Set<String>
    let effectiveMemberIDs: Set<UUID>
    let mentionedFallbackNames: [String]
    let frontmatterProperties: [String: String]

    func spansDay(_ day: Date, calendar: Calendar = .current) -> Bool {
        let dayStart = calendar.startOfDay(for: day)
        if isAllDay {
            let startDay = calendar.startOfDay(for: startDate)
            let endDay = calendar.startOfDay(for: endDate)
            return startDay <= dayStart && dayStart <= endDay
        }
        guard let nextDayStart = calendar.date(byAdding: .day, value: 1, to: dayStart) else {
            return calendar.isDate(startDate, inSameDayAs: dayStart)
        }
        if endDate == startDate {
            return calendar.isDate(startDate, inSameDayAs: dayStart)
        }
        return startDate < nextDayStart && endDate > dayStart
    }

    func overlaps(rangeStart: Date, rangeEndExclusive: Date, calendar: Calendar = .current) -> Bool {
        if isAllDay {
            let startDay = calendar.startOfDay(for: startDate)
            let endDay = calendar.startOfDay(for: endDate)
            guard let endExclusive = calendar.date(byAdding: .day, value: 1, to: endDay) else {
                return startDay >= rangeStart && startDay < rangeEndExclusive
            }
            return startDay < rangeEndExclusive && endExclusive > rangeStart
        }
        if endDate == startDate {
            return startDate >= rangeStart && startDate < rangeEndExclusive
        }
        return startDate < rangeEndExclusive && endDate > rangeStart
    }

    func isMultiDay(calendar: Calendar = .current) -> Bool {
        if isAllDay {
            return !calendar.isDate(startDate, inSameDayAs: endDate)
        }
        let startDay = calendar.startOfDay(for: startDate)
        let effectiveEnd = endDate > startDate
            ? endDate.addingTimeInterval(-1)
            : endDate
        return !calendar.isDate(startDay, inSameDayAs: effectiveEnd)
    }

    func timedSegment(on day: Date, calendar: Calendar = .current) -> (startMinute: Int, endMinute: Int)? {
        guard !isAllDay, spansDay(day, calendar: calendar) else { return nil }
        let dayStart = calendar.startOfDay(for: day)
        guard let nextDayStart = calendar.date(byAdding: .day, value: 1, to: dayStart) else { return nil }

        let clampedStart = max(startDate, dayStart)
        let clampedEnd = min(endDate, nextDayStart)
        let startComps = calendar.dateComponents([.hour, .minute], from: clampedStart)
        let startMin = max(0, min(1440, (startComps.hour ?? 0) * 60 + (startComps.minute ?? 0)))
        var endMin: Int
        if clampedEnd >= nextDayStart {
            endMin = 1440
        } else {
            let endComps = calendar.dateComponents([.hour, .minute], from: clampedEnd)
            endMin = max(startMin, min(1440, (endComps.hour ?? 0) * 60 + (endComps.minute ?? 0)))
        }
        if endMin == startMin {
            endMin = min(1440, startMin + 30)
        }
        return (startMin, endMin)
    }

    func isOverdue(relativeTo now: Date = Date(), calendar: Calendar = .current) -> Bool {
        kind == .due && calendar.startOfDay(for: startDate) < calendar.startOfDay(for: now)
    }

    func isDueToday(relativeTo now: Date = Date(), calendar: Calendar = .current) -> Bool {
        kind == .due && calendar.isDate(startDate, inSameDayAs: now)
    }

    func shortTimeLabel(for day: Date, calendar: Calendar = .current) -> String? {
        guard !isAllDay, let segment = timedSegment(on: day, calendar: calendar) else { return nil }
        if segment.startMinute == 0 && segment.endMinute == 1440 {
            return "All day"
        }
        let hour = min(23, max(0, segment.startMinute / 60))
        let minute = min(59, max(0, segment.startMinute % 60))
        guard let segStart = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) else {
            return nil
        }
        return segStart.formatted(date: .omitted, time: .shortened)
    }

    func timeSubtitle(for day: Date, relativeTo now: Date = Date(), calendar: Calendar = .current) -> String {
        switch kind {
        case .date:
            return "All day"
        case .due:
            if isOverdue(relativeTo: now, calendar: calendar) {
                return "Due · Overdue"
            }
            if isDueToday(relativeTo: now, calendar: calendar) {
                return "Due today"
            }
            return "Due"
        case .dateRange:
            if isAllDay {
                if isMultiDay(calendar: calendar) {
                    return "\(startDate.formatted(.dateTime.month(.abbreviated).day())) – \(endDate.formatted(.dateTime.month(.abbreviated).day()))"
                }
                return "All day"
            }
            guard let segment = timedSegment(on: day, calendar: calendar) else {
                return "\(startDate.formatted(date: .abbreviated, time: .shortened)) – \(endDate.formatted(date: .abbreviated, time: .shortened))"
            }
            if segment.startMinute == 0 && segment.endMinute == 1440 {
                return "All day · \(startDate.formatted(.dateTime.month(.abbreviated).day())) – \(endDate.formatted(.dateTime.month(.abbreviated).day()))"
            }
            let dayStart = calendar.startOfDay(for: day)
            let segStart = calendar.date(byAdding: .minute, value: segment.startMinute, to: dayStart) ?? startDate
            let segEnd = calendar.date(byAdding: .minute, value: min(segment.endMinute, 1439), to: dayStart) ?? endDate
            let startText = segStart.formatted(date: .omitted, time: .shortened)
            let endText = segment.endMinute >= 1440
                ? "12:00 AM"
                : segEnd.formatted(date: .omitted, time: .shortened)
            if isMultiDay(calendar: calendar) {
                return "\(startText) – \(endText) · \(startDate.formatted(.dateTime.month(.abbreviated).day())) – \(endDate.formatted(.dateTime.month(.abbreviated).day()))"
            }
            return "\(startText) – \(endText)"
        }
    }

    var sourceLabel: String {
        isContact ? "Contact" : (directoryLabel ?? "Home")
    }

    func accessibilityDescription(for day: Date, relativeTo now: Date = Date(), calendar: Calendar = .current) -> String {
        var parts = [title, timeSubtitle(for: day, relativeTo: now, calendar: calendar)]
        if let dir = directoryLabel {
            parts.append(isContact ? "Contact" : dir)
        } else if isContact {
            parts.append("Contact")
        }
        return parts.joined(separator: ", ")
    }
}

struct CalendarTimedBlockLayout: Equatable, Identifiable {
    let item: WorkspaceCalendarItem
    let startMinute: Int
    let endMinute: Int
    let column: Int
    let columnCount: Int

    var id: String { item.id }
}

struct CalendarAgendaSection: Identifiable {
    let day: Date
    let items: [WorkspaceCalendarItem]

    var id: Date { day }
}

struct WorkspaceCalendarSnapshot: Equatable {
    static let empty = WorkspaceCalendarSnapshot(
        items: [],
        facets: .empty
    )

    let items: [WorkspaceCalendarItem]
    let facets: WorkspaceFilterFacets

    var totalItemCount: Int { items.count }

    func filtered(
        by filter: WorkspaceFilterState,
        scope: WorkspaceScope = .home,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [WorkspaceCalendarItem] {
        let prepared = WorkspaceFilterMatcher.PreparedQuery(filter: filter, now: now, calendar: calendar)

        return items.filter { item in
            guard scope.contains(path: item.pagePath) else { return false }

            guard WorkspaceFilterMatcher.matchesScope(
                isContact: item.isContact,
                topLevelFolder: item.topLevelFolder,
                pagePath: item.pagePath,
                scope: filter.scope
            ) else { return false }

            guard WorkspaceFilterMatcher.matchesDue(
                dueDate: item.dueDate,
                due: filter.due,
                prepared: prepared,
                calendar: calendar
            ) else { return false }

            guard WorkspaceFilterMatcher.matchesPathPattern(
                pagePath: item.pagePath,
                pathPattern: filter.pathPattern
            ) else { return false }

            guard WorkspaceFilterMatcher.matchesPropertyFilters(
                frontmatterProperties: item.frontmatterProperties,
                propertyFilters: filter.propertyFilters
            ) else { return false }

            guard WorkspaceFilterMatcher.matchesTags(
                effectiveTags: item.effectiveTags,
                prepared: prepared
            ) else { return false }

            guard WorkspaceFilterMatcher.matchesPerson(
                effectiveMemberIDs: item.effectiveMemberIDs,
                person: filter.person
            ) else { return false }

            if !prepared.query.isEmpty {
                let exactFields = [item.title, item.pagePath, item.kind.badgeLabel]
                    + [item.directoryLabel].compactMap { $0 }
                    + item.mentionedFallbackNames
                    + Array(item.effectiveTags)
                let typoFields = [item.title, item.pagePath]
                    + [item.directoryLabel].compactMap { $0 }
                    + item.mentionedFallbackNames
                guard WorkspaceFilterMatcher.matchesSearchFields(
                    prepared: prepared,
                    tags: item.effectiveTags,
                    exactFields: exactFields,
                    typoFields: typoFields
                ) else { return false }
            }

            return true
        }
    }

    static func items(
        overlapping rangeStart: Date,
        to rangeEndExclusive: Date,
        from items: [WorkspaceCalendarItem],
        calendar: Calendar = .current
    ) -> [WorkspaceCalendarItem] {
        items.filter { $0.overlaps(rangeStart: rangeStart, rangeEndExclusive: rangeEndExclusive, calendar: calendar) }
    }

    static func dayBuckets(
        for days: [Date],
        from items: [WorkspaceCalendarItem],
        calendar: Calendar = .current
    ) -> [Date: [WorkspaceCalendarItem]] {
        var result: [Date: [WorkspaceCalendarItem]] = [:]
        for day in days {
            let key = calendar.startOfDay(for: day)
            result[key] = ordered(items.filter { $0.spansDay(key, calendar: calendar) }, on: key, calendar: calendar)
        }
        return result
    }

    static func agendaSections(from items: [WorkspaceCalendarItem], calendar: Calendar = .current) -> [CalendarAgendaSection] {
        let groups = Dictionary(grouping: items) { calendar.startOfDay(for: $0.startDate) }
        return groups.map { day, items in CalendarAgendaSection(day: day, items: ordered(items, on: day, calendar: calendar)) }
            .sorted { $0.day < $1.day }
    }

    private static func ordered(_ items: [WorkspaceCalendarItem], on day: Date, calendar: Calendar) -> [WorkspaceCalendarItem] {
        items.sorted { lhs, rhs in
            if lhs.isAllDay != rhs.isAllDay {
                return lhs.isAllDay
            }
            if !lhs.isAllDay {
                let leftStart = lhs.timedSegment(on: day, calendar: calendar)?.startMinute ?? 0
                let rightStart = rhs.timedSegment(on: day, calendar: calendar)?.startMinute ?? 0
                if leftStart != rightStart { return leftStart < rightStart }
            }
            if lhs.kind.sortPriority != rhs.kind.sortPriority {
                return lhs.kind.sortPriority < rhs.kind.sortPriority
            }
            let titleOrder = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
            if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
            return lhs.id < rhs.id
        }
    }

    static func nearestItemDate(
        to referenceDate: Date,
        in items: [WorkspaceCalendarItem],
        calendar: Calendar = .current
    ) -> Date? {
        guard !items.isEmpty else { return nil }
        let refDay = calendar.startOfDay(for: referenceDate)
        let upcoming = items
            .map { calendar.startOfDay(for: $0.startDate) }
            .filter { $0 >= refDay }
            .min()
        if let upcoming { return upcoming }
        return items
            .map { calendar.startOfDay(for: $0.startDate) }
            .max()
    }

    static func overlapLayout(
        for timedItems: [WorkspaceCalendarItem],
        on day: Date,
        calendar: Calendar = .current
    ) -> [CalendarTimedBlockLayout] {
        struct SegmentEntry {
            let item: WorkspaceCalendarItem
            let startMinute: Int
            let endMinute: Int
        }

        let entries: [SegmentEntry] = timedItems.compactMap { item in
            guard let seg = item.timedSegment(on: day, calendar: calendar) else { return nil }
            return SegmentEntry(item: item, startMinute: seg.startMinute, endMinute: seg.endMinute)
        }.sorted { lhs, rhs in
            if lhs.startMinute != rhs.startMinute { return lhs.startMinute < rhs.startMinute }
            if lhs.endMinute != rhs.endMinute { return lhs.endMinute > rhs.endMinute }
            return lhs.item.id < rhs.item.id
        }

        guard !entries.isEmpty else { return [] }

        // Group overlapping entries into connected clusters, then assign columns greedily inside each cluster.
        var clusters: [[SegmentEntry]] = []
        var currentCluster: [SegmentEntry] = []
        var clusterMaxEnd = -1

        for entry in entries {
            if currentCluster.isEmpty || entry.startMinute < clusterMaxEnd {
                currentCluster.append(entry)
                clusterMaxEnd = max(clusterMaxEnd, entry.endMinute)
            } else {
                clusters.append(currentCluster)
                currentCluster = [entry]
                clusterMaxEnd = entry.endMinute
            }
        }
        if !currentCluster.isEmpty {
            clusters.append(currentCluster)
        }

        var layouts: [CalendarTimedBlockLayout] = []
        layouts.reserveCapacity(entries.count)

        for cluster in clusters {
            var columnEndMinutes: [Int] = []
            var assignments: [(entry: SegmentEntry, column: Int)] = []

            for entry in cluster {
                if let colIndex = columnEndMinutes.firstIndex(where: { $0 <= entry.startMinute }) {
                    columnEndMinutes[colIndex] = entry.endMinute
                    assignments.append((entry, colIndex))
                } else {
                    let colIndex = columnEndMinutes.count
                    columnEndMinutes.append(entry.endMinute)
                    assignments.append((entry, colIndex))
                }
            }

            let totalColumns = max(1, columnEndMinutes.count)
            for assigned in assignments {
                layouts.append(CalendarTimedBlockLayout(
                    item: assigned.entry.item,
                    startMinute: assigned.entry.startMinute,
                    endMinute: assigned.entry.endMinute,
                    column: assigned.column,
                    columnCount: totalColumns
                ))
            }
        }

        return layouts
    }
}

enum WorkspaceCalendarExtractor {
    static func extractItems(
        summary: WorkspaceEntrySummary,
        document: NoteDocument,
        pageMetadata: WorkspacePageFilterMetadata? = nil,
        calendar: Calendar = .current
    ) -> (items: [WorkspaceCalendarItem], fallbackNames: [UUID: String]) {
        let calDate = document.calendarDate
        let dueDate = document.dueDate
        let dateRange = document.dateRange
        guard calDate != nil || dueDate != nil || dateRange != nil else {
            return ([], [:])
        }

        let metadata = pageMetadata ?? WorkspacePageFilterMetadata.extract(summary: summary, document: document)
        var fallbackNames = metadata.fallbackNames
        var mentionedFallbackNames = metadata.bodyMentionedFallbackNames
        if let assignedName = metadata.assignedToFallbackName, !assignedName.isEmpty {
            mentionedFallbackNames.append(assignedName)
        }

        func makeItem(
            kind: WorkspaceCalendarItemKind,
            startDate: Date,
            endDate: Date,
            isAllDay: Bool
        ) -> WorkspaceCalendarItem {
            WorkspaceCalendarItem(
                id: "\(summary.path)#\(kind.rawValue)",
                pagePath: summary.path,
                title: summary.title,
                icon: summary.icon,
                isContact: summary.isContact,
                directoryLabel: summary.directoryLabel,
                topLevelFolder: metadata.topLevelFolder,
                updatedAt: summary.updatedAt,
                dueDate: summary.dueDate,
                kind: kind,
                startDate: startDate,
                endDate: endDate,
                isAllDay: isAllDay,
                effectiveTags: metadata.allPageTagSet,
                effectiveMemberIDs: metadata.effectiveMemberIDs,
                mentionedFallbackNames: mentionedFallbackNames,
                frontmatterProperties: metadata.frontmatterProperties
            )
        }

        var extracted: [WorkspaceCalendarItem] = []
        if let calDate {
            let day = calendar.startOfDay(for: calDate)
            extracted.append(makeItem(kind: .date, startDate: day, endDate: day, isAllDay: true))
        }
        if let dueDate {
            let day = calendar.startOfDay(for: dueDate)
            extracted.append(makeItem(kind: .due, startDate: day, endDate: day, isAllDay: true))
        }
        if let dateRange {
            extracted.append(makeItem(
                kind: .dateRange,
                startDate: dateRange.start,
                endDate: dateRange.end,
                isAllDay: !dateRange.hasTime
            ))
        }

        if let assignedID = metadata.assignedToMemberID,
           let assignedName = metadata.assignedToFallbackName,
           fallbackNames[assignedID] == nil {
            fallbackNames[assignedID] = assignedName
        }

        return (extracted, fallbackNames)
    }

    static func buildSnapshot(
        items: [WorkspaceCalendarItem],
        fallbackNames: [UUID: String]
    ) -> WorkspaceCalendarSnapshot {
        let sortedItems = items.sorted { lhs, rhs in
            if lhs.startDate != rhs.startDate { return lhs.startDate < rhs.startDate }
            if lhs.isAllDay != rhs.isAllDay { return lhs.isAllDay }
            if lhs.kind.sortPriority != rhs.kind.sortPriority {
                return lhs.kind.sortPriority < rhs.kind.sortPriority
            }
            let titleOrder = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
            if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
            return lhs.id < rhs.id
        }

        var tagCounts: [String: Int] = [:]
        var folderSet = Set<String>()
        var memberIDs = Set<UUID>()
        var pageCounts: [String: (title: String, count: Int)] = [:]

        for item in sortedItems {
            let existing = pageCounts[item.pagePath]
            pageCounts[item.pagePath] = (item.title, (existing?.count ?? 0) + 1)
            if !item.isContact, let folder = item.topLevelFolder {
                folderSet.insert(folder)
            }
            for tag in item.effectiveTags {
                tagCounts[tag, default: 0] += 1
            }
            memberIDs.formUnion(item.effectiveMemberIDs)
        }

        let tags = tagCounts
            .map { WorkspaceTagSummary(tag: $0.key, count: $0.value) }
            .sorted { ($0.count, $1.tag) > ($1.count, $0.tag) }
        let folders = folderSet.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        let pages = pageCounts
            .map { WorkspaceFilterPageOption(path: $0.key, title: $0.value.title, count: $0.value.count) }
            .sorted { lhs, rhs in
                let order = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
                return order == .orderedSame
                    ? lhs.path.localizedCaseInsensitiveCompare(rhs.path) == .orderedAscending
                    : order == .orderedAscending
            }

        return WorkspaceCalendarSnapshot(
            items: sortedItems,
            facets: WorkspaceFilterFacets(
                tags: tags,
                folders: folders,
                pages: pages,
                mentionedMemberIDs: memberIDs,
                fallbackNamesByMemberID: fallbackNames
            )
        )
    }
}

enum CalendarDateGrid {
    static func startOfWeek(containing date: Date, calendar: Calendar = .current) -> Date {
        let dayStart = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: dayStart)
        let delta = (weekday - calendar.firstWeekday + 7) % 7
        return calendar.date(byAdding: .day, value: -delta, to: dayStart) ?? dayStart
    }

    static func weekDays(containing date: Date, calendar: Calendar = .current) -> [Date] {
        let start = startOfWeek(containing: date, calendar: calendar)
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    static func startOfMonth(containing date: Date, calendar: Calendar = .current) -> Date {
        let comps = calendar.dateComponents([.year, .month], from: date)
        return calendar.date(from: comps) ?? calendar.startOfDay(for: date)
    }

    static func monthGridDays(containing date: Date, calendar: Calendar = .current) -> [Date] {
        let monthStart = startOfMonth(containing: date, calendar: calendar)
        guard let dayRange = calendar.range(of: .day, in: .month, for: monthStart),
              let lastDayOfMonth = calendar.date(byAdding: .day, value: dayRange.count - 1, to: monthStart) else {
            return weekDays(containing: date, calendar: calendar)
        }
        let gridStart = startOfWeek(containing: monthStart, calendar: calendar)
        let lastWeekStart = startOfWeek(containing: lastDayOfMonth, calendar: calendar)
        let totalDays = (calendar.dateComponents([.day], from: gridStart, to: lastWeekStart).day ?? 0) + 7
        return (0..<totalDays).compactMap { calendar.date(byAdding: .day, value: $0, to: gridStart) }
    }

    static func weekdaySymbols(calendar: Calendar = .current) -> [String] {
        let symbols = calendar.shortWeekdaySymbols
        guard !symbols.isEmpty else { return ["S", "M", "T", "W", "T", "F", "S"] }
        let startIdx = max(0, min(symbols.count - 1, calendar.firstWeekday - 1))
        return Array(symbols[startIdx...]) + Array(symbols[..<startIdx])
    }

    static func veryShortWeekdaySymbols(calendar: Calendar = .current) -> [String] {
        let symbols = calendar.veryShortWeekdaySymbols
        guard !symbols.isEmpty else { return ["S", "M", "T", "W", "T", "F", "S"] }
        let startIdx = max(0, min(symbols.count - 1, calendar.firstWeekday - 1))
        return Array(symbols[startIdx...]) + Array(symbols[..<startIdx])
    }

    static func shifted(_ date: Date, mode: CalendarViewLayout, delta: Int, calendar: Calendar = .current) -> Date {
        switch mode {
        case .week:
            return calendar.date(byAdding: .day, value: delta * 7, to: date) ?? date
        case .agenda:
            return calendar.date(byAdding: .day, value: delta, to: date) ?? date
        case .month:
            let monthStart = startOfMonth(containing: date, calendar: calendar)
            return calendar.date(byAdding: .month, value: delta, to: monthStart) ?? date
        }
    }

    static func periodTitle(for mode: CalendarViewLayout, focusedDate: Date, calendar: Calendar = .current) -> String {
        switch mode {
        case .agenda:
            return focusedDate.formatted(.dateTime.weekday(.wide).month(.abbreviated).day().year())
        case .month:
            return focusedDate.formatted(.dateTime.year().month(.wide))
        case .week:
            let days = weekDays(containing: focusedDate, calendar: calendar)
            guard let first = days.first, let last = days.last else {
                return focusedDate.formatted(.dateTime.month(.abbreviated).day().year())
            }
            let sameMonth = calendar.isDate(first, equalTo: last, toGranularity: .month)
            let sameYear = calendar.isDate(first, equalTo: last, toGranularity: .year)
            if sameMonth {
                let startMonth = first.formatted(.dateTime.month(.abbreviated))
                let firstDay = calendar.component(.day, from: first)
                let lastDay = calendar.component(.day, from: last)
                let year = calendar.component(.year, from: last)
                return "\(startMonth) \(firstDay) – \(lastDay), \(year)"
            } else if sameYear {
                let firstStr = first.formatted(.dateTime.month(.abbreviated).day())
                let lastStr = last.formatted(.dateTime.month(.abbreviated).day())
                let year = calendar.component(.year, from: last)
                return "\(firstStr) – \(lastStr), \(year)"
            } else {
                let firstStr = first.formatted(.dateTime.month(.abbreviated).day().year())
                let lastStr = last.formatted(.dateTime.month(.abbreviated).day().year())
                return "\(firstStr) – \(lastStr)"
            }
        }
    }
}
