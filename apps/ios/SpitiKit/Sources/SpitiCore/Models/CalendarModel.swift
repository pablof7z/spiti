import Foundation

public struct WorkspaceCalendarItem: Equatable, Identifiable, Hashable, Sendable {
    public let id: String
    public let pagePath: String
    public let title: String
    public let icon: String?
    public let documentKind: NoteDocument.DocumentKind
    public var isContact: Bool { documentKind == .contact }
    public let directoryLabel: String?
    public let updatedAt: Date
    public let propertyKey: String
    public let propertyType: PropertyType
    public let startDate: Date
    public let endDate: Date
    public let isAllDay: Bool

    public var sortPriority: Int {
        switch propertyType {
        case .dateRange: return 0
        case .datetime: return 1
        case .date: return 2
        default: return 3
        }
    }

    public var badgeLabel: String {
        propertyKey
    }

    public func spansDay(_ day: Date, calendar: Calendar = .current) -> Bool {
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

    public func overlaps(rangeStart: Date, rangeEndExclusive: Date, calendar: Calendar = .current) -> Bool {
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

    public func isMultiDay(calendar: Calendar = .current) -> Bool {
        if isAllDay {
            return !calendar.isDate(startDate, inSameDayAs: endDate)
        }
        let startDay = calendar.startOfDay(for: startDate)
        let effectiveEnd = endDate > startDate
            ? endDate.addingTimeInterval(-1)
            : endDate
        return !calendar.isDate(startDay, inSameDayAs: effectiveEnd)
    }

    public func timedSegment(on day: Date, calendar: Calendar = .current) -> (startMinute: Int, endMinute: Int)? {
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

    public func isPastDay(relativeTo now: Date = Date(), calendar: Calendar = .current) -> Bool {
        calendar.startOfDay(for: endDate) < calendar.startOfDay(for: now)
    }

    public func shortTimeLabel(for day: Date, calendar: Calendar = .current) -> String? {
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

    public func timeSubtitle(for day: Date, relativeTo now: Date = Date(), calendar: Calendar = .current) -> String {
        _ = now
        switch propertyType {
        case .date:
            return "\(propertyKey) · All day"
        case .datetime:
            return "\(propertyKey) · \(startDate.formatted(date: .omitted, time: .shortened))"
        case .dateRange:
            if isAllDay {
                if isMultiDay(calendar: calendar) {
                    return "\(propertyKey) · \(startDate.formatted(.dateTime.month(.abbreviated).day())) – \(endDate.formatted(.dateTime.month(.abbreviated).day()))"
                }
                return "\(propertyKey) · All day"
            }
            guard let segment = timedSegment(on: day, calendar: calendar) else {
                return "\(propertyKey) · \(startDate.formatted(date: .abbreviated, time: .shortened)) – \(endDate.formatted(date: .abbreviated, time: .shortened))"
            }
            if segment.startMinute == 0 && segment.endMinute == 1440 {
                return "\(propertyKey) · All day · \(startDate.formatted(.dateTime.month(.abbreviated).day())) – \(endDate.formatted(.dateTime.month(.abbreviated).day()))"
            }
            let dayStart = calendar.startOfDay(for: day)
            let segStart = calendar.date(byAdding: .minute, value: segment.startMinute, to: dayStart) ?? startDate
            let segEnd = calendar.date(byAdding: .minute, value: min(segment.endMinute, 1439), to: dayStart) ?? endDate
            let startText = segStart.formatted(date: .omitted, time: .shortened)
            let endText = segment.endMinute >= 1440
                ? "12:00 AM"
                : segEnd.formatted(date: .omitted, time: .shortened)
            if isMultiDay(calendar: calendar) {
                return "\(propertyKey) · \(startText) – \(endText) · \(startDate.formatted(.dateTime.month(.abbreviated).day())) – \(endDate.formatted(.dateTime.month(.abbreviated).day()))"
            }
            return "\(propertyKey) · \(startText) – \(endText)"
        default:
            return propertyKey
        }
    }

    public var sourceLabel: String {
        isContact ? "Contact" : (directoryLabel ?? "Home")
    }

    public func accessibilityDescription(for day: Date, relativeTo now: Date = Date(), calendar: Calendar = .current) -> String {
        var parts = [title, timeSubtitle(for: day, relativeTo: now, calendar: calendar)]
        if let dir = directoryLabel {
            parts.append(isContact ? "Contact" : dir)
        } else if isContact {
            parts.append("Contact")
        }
        return parts.joined(separator: ", ")
    }

    public init(
        id: String,
        pagePath: String,
        title: String,
        icon: String?,
        documentKind: NoteDocument.DocumentKind,
        directoryLabel: String?,
        updatedAt: Date,
        propertyKey: String,
        propertyType: PropertyType,
        startDate: Date,
        endDate: Date,
        isAllDay: Bool
    ) {
        self.id = id
        self.pagePath = pagePath
        self.title = title
        self.icon = icon
        self.documentKind = documentKind
        self.directoryLabel = directoryLabel
        self.updatedAt = updatedAt
        self.propertyKey = propertyKey
        self.propertyType = propertyType
        self.startDate = startDate
        self.endDate = endDate
        self.isAllDay = isAllDay
    }
}

public struct CalendarAgendaSection: Identifiable {
    public let day: Date
    public let items: [WorkspaceCalendarItem]

    public var id: Date { day }

    public init(
        day: Date,
        items: [WorkspaceCalendarItem]
    ) {
        self.day = day
        self.items = items
    }
}

public struct WorkspaceCalendarSnapshot: Equatable {
    public static let empty = WorkspaceCalendarSnapshot(items: [])

    public let items: [WorkspaceCalendarItem]

    public static func dayBuckets(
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

    public static func agendaSections(from items: [WorkspaceCalendarItem], calendar: Calendar = .current) -> [CalendarAgendaSection] {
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
            if lhs.propertyKey != rhs.propertyKey {
                return lhs.propertyKey.localizedCaseInsensitiveCompare(rhs.propertyKey) == .orderedAscending
            }
            let titleOrder = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
            if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
            return lhs.id < rhs.id
        }
    }

    public static func nearestItemDate(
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

    public init(
        items: [WorkspaceCalendarItem]
    ) {
        self.items = items
    }
}

public enum WorkspaceCalendarExtractor {
    public static func extractItems(
        summary: WorkspaceEntrySummary,
        document: NoteDocument,
        pageMetadata: WorkspacePageFilterMetadata? = nil,
        roster: HouseholdRoster? = nil,
        propertyRegistry: PropertyRegistry = .empty,
        calendar: Calendar = .current
    ) -> (items: [WorkspaceCalendarItem], fallbackNames: [UUID: String]) {
        let typed = document.typedProperties(registry: propertyRegistry, calendar: calendar)
        var temporalEntries: [(key: String, type: PropertyType, start: Date, end: Date, isAllDay: Bool)] = []
        for entry in typed {
            switch entry.parsed {
            case .date(_, let date):
                let day = calendar.startOfDay(for: date)
                temporalEntries.append((entry.property.key, .date, day, day, true))
            case .datetime(_, let date, _):
                let end = calendar.date(byAdding: .minute, value: 30, to: date) ?? date
                temporalEntries.append((entry.property.key, .datetime, date, end, false))
            case .dateRange(let range):
                temporalEntries.append((entry.property.key, .dateRange, range.start, range.end, !range.hasTime))
            default:
                break
            }
        }
        guard !temporalEntries.isEmpty else {
            return ([], [:])
        }

        let extracted = temporalEntries.map { item in
            WorkspaceCalendarItem(
                id: "\(summary.path)#\(PropertySchema.normalizeKey(item.key))",
                pagePath: summary.path,
                title: summary.title,
                icon: summary.icon,
                documentKind: summary.documentKind,
                directoryLabel: summary.directoryLabel,
                updatedAt: summary.updatedAt,
                propertyKey: item.key,
                propertyType: item.type,
                startDate: item.start,
                endDate: item.end,
                isAllDay: item.isAllDay
            )
        }

        return (extracted, [:])
    }

    public static func buildSnapshot(
        items: [WorkspaceCalendarItem],
        fallbackNames: [UUID: String] = [:]
    ) -> WorkspaceCalendarSnapshot {
        _ = fallbackNames
        let sortedItems = items.sorted { lhs, rhs in
            if lhs.startDate != rhs.startDate { return lhs.startDate < rhs.startDate }
            if lhs.isAllDay != rhs.isAllDay { return lhs.isAllDay }
            if lhs.sortPriority != rhs.sortPriority {
                return lhs.sortPriority < rhs.sortPriority
            }
            let titleOrder = lhs.title.localizedCaseInsensitiveCompare(rhs.title)
            if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
            return lhs.id < rhs.id
        }

        return WorkspaceCalendarSnapshot(items: sortedItems)
    }
}

public enum CalendarDateGrid {
    public static func startOfWeek(containing date: Date, calendar: Calendar = .current) -> Date {
        let dayStart = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: dayStart)
        let delta = (weekday - calendar.firstWeekday + 7) % 7
        return calendar.date(byAdding: .day, value: -delta, to: dayStart) ?? dayStart
    }

    public static func startOfMonth(containing date: Date, calendar: Calendar = .current) -> Date {
        let comps = calendar.dateComponents([.year, .month], from: date)
        return calendar.date(from: comps) ?? calendar.startOfDay(for: date)
    }

    public static func monthGridDays(containing date: Date, calendar: Calendar = .current) -> [Date] {
        let monthStart = startOfMonth(containing: date, calendar: calendar)
        guard let dayRange = calendar.range(of: .day, in: .month, for: monthStart),
              let lastDayOfMonth = calendar.date(byAdding: .day, value: dayRange.count - 1, to: monthStart) else {
            return [monthStart]
        }
        let gridStart = startOfWeek(containing: monthStart, calendar: calendar)
        let lastWeekStart = startOfWeek(containing: lastDayOfMonth, calendar: calendar)
        let totalDays = (calendar.dateComponents([.day], from: gridStart, to: lastWeekStart).day ?? 0) + 7
        return (0..<totalDays).compactMap { calendar.date(byAdding: .day, value: $0, to: gridStart) }
    }

    public static func weekdaySymbols(calendar: Calendar = .current) -> [String] {
        let symbols = calendar.shortWeekdaySymbols
        guard !symbols.isEmpty else { return ["S", "M", "T", "W", "T", "F", "S"] }
        let startIdx = max(0, min(symbols.count - 1, calendar.firstWeekday - 1))
        return Array(symbols[startIdx...]) + Array(symbols[..<startIdx])
    }

    public static func veryShortWeekdaySymbols(calendar: Calendar = .current) -> [String] {
        let symbols = calendar.veryShortWeekdaySymbols
        guard !symbols.isEmpty else { return ["S", "M", "T", "W", "T", "F", "S"] }
        let startIdx = max(0, min(symbols.count - 1, calendar.firstWeekday - 1))
        return Array(symbols[startIdx...]) + Array(symbols[..<startIdx])
    }

    public static func shifted(_ date: Date, mode: CalendarViewLayout, delta: Int, calendar: Calendar = .current) -> Date {
        switch mode {
        case .agenda:
            return calendar.date(byAdding: .day, value: delta, to: date) ?? date
        case .month:
            let monthStart = startOfMonth(containing: date, calendar: calendar)
            return calendar.date(byAdding: .month, value: delta, to: monthStart) ?? date
        }
    }

    public static func periodTitle(for mode: CalendarViewLayout, focusedDate: Date, calendar: Calendar = .current) -> String {
        switch mode {
        case .agenda:
            return focusedDate.formatted(.dateTime.weekday(.wide).month(.abbreviated).day().year())
        case .month:
            return focusedDate.formatted(.dateTime.year().month(.wide))
        }
    }
}
