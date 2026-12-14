import CoreGraphics
import Foundation

enum CalendarEventCreationKind: String, CaseIterable, Identifiable, Equatable {
    case event
    case due

    var id: String { rawValue }

    var label: String {
        switch self {
        case .event: return "Event"
        case .due: return "Due"
        }
    }
}

enum CalendarEventDragSelection: Equatable {
    case timed(day: Date, anchorMinute: Int, currentMinute: Int)
    case days(anchorDay: Date, currentDay: Date)
}

enum CalendarEventDragMath {
    static let defaultSnapMinutes = 15
    static let minimumTimedDurationMinutes = 15

    static func snappedMinute(
        forY y: CGFloat,
        hourHeight: CGFloat,
        stepMinutes: Int = defaultSnapMinutes
    ) -> Int {
        guard hourHeight > 0, stepMinutes > 0 else { return 0 }
        let rawMinutes = (y / hourHeight) * 60.0
        let snapped = Int((rawMinutes / CGFloat(stepMinutes)).rounded()) * stepMinutes
        return max(0, min(1440, snapped))
    }

    static func wallClockDate(
        on dayStart: Date,
        minutes: Int,
        calendar: Calendar = .current
    ) -> Date {
        let clamped = max(0, min(1440, minutes))
        if clamped >= 1440 {
            if let nextDay = calendar.date(byAdding: .day, value: 1, to: dayStart) {
                return calendar.startOfDay(for: nextDay)
            }
            return dayStart.addingTimeInterval(86400)
        }
        let hour = clamped / 60
        let minute = clamped % 60
        if let exact = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: dayStart) {
            return exact
        }
        return calendar.date(byAdding: .minute, value: clamped, to: dayStart) ?? dayStart
    }

    static func normalizedTimedRange(
        day: Date,
        anchorMinute: Int,
        currentMinute: Int,
        minimumMinutes: Int = minimumTimedDurationMinutes,
        calendar: Calendar = .current
    ) -> (start: Date, end: Date, startMinute: Int, endMinute: Int) {
        let clampedMin = max(1, min(1440, minimumMinutes))
        let a = max(0, min(1440, anchorMinute))
        let b = max(0, min(1440, currentMinute))
        var startMin = min(a, b)
        var endMin = max(a, b)

        if startMin > 1440 - clampedMin {
            startMin = 1440 - clampedMin
            endMin = 1440
        } else if endMin - startMin < clampedMin {
            endMin = min(1440, startMin + clampedMin)
        }

        let dayStart = calendar.startOfDay(for: day)
        let startDate = wallClockDate(on: dayStart, minutes: startMin, calendar: calendar)
        let rawEnd = wallClockDate(on: dayStart, minutes: endMin, calendar: calendar)
        let endDate = max(startDate.addingTimeInterval(TimeInterval(clampedMin * 60)), rawEnd)
        return (startDate, endDate, startMin, endMin)
    }

    static func normalizedDayRange(
        anchorDay: Date,
        currentDay: Date,
        calendar: Calendar = .current
    ) -> (startDay: Date, endDay: Date) {
        let a = calendar.startOfDay(for: anchorDay)
        let b = calendar.startOfDay(for: currentDay)
        return a <= b ? (a, b) : (b, a)
    }

    /// Finds the day whose measured cell frame contains `point`, falling back to the nearest cell
    /// when `point` lands on a 1pt divider between cells.
    static func dayContaining(
        point: CGPoint,
        in frames: [Date: CGRect]
    ) -> Date? {
        guard !frames.isEmpty else { return nil }
        if let exact = frames.first(where: { $0.value.contains(point) }) {
            return exact.key
        }
        var bestDay: Date?
        var bestDistanceSquared = CGFloat.greatestFiniteMagnitude
        for (day, rect) in frames {
            let clampedX = min(max(point.x, rect.minX), rect.maxX)
            let clampedY = min(max(point.y, rect.minY), rect.maxY)
            let dx = point.x - clampedX
            let dy = point.y - clampedY
            let distSq = dx * dx + dy * dy
            if distSq < bestDistanceSquared {
                bestDistanceSquared = distSq
                bestDay = day
            }
        }
        return bestDay
    }

    static func formattedMinuteRange(
        day: Date,
        startMinute: Int,
        endMinute: Int,
        calendar: Calendar = .current
    ) -> String {
        let dayStart = calendar.startOfDay(for: day)
        let startDate = wallClockDate(on: dayStart, minutes: max(0, min(1439, startMinute)), calendar: calendar)
        let startText = startDate.formatted(date: .omitted, time: .shortened)
        let endText: String
        if endMinute >= 1440 {
            endText = "12:00 AM"
        } else {
            let endDate = wallClockDate(on: dayStart, minutes: max(0, min(1439, endMinute)), calendar: calendar)
            endText = endDate.formatted(date: .omitted, time: .shortened)
        }
        return "\(startText) – \(endText)"
    }

    static func isDayHighlighted(
        _ day: Date,
        in selection: CalendarEventDragSelection?,
        calendar: Calendar = .current
    ) -> Bool {
        guard case let .days(anchorDay, currentDay) = selection else { return false }
        let normalized = normalizedDayRange(
            anchorDay: anchorDay,
            currentDay: currentDay,
            calendar: calendar
        )
        let key = calendar.startOfDay(for: day)
        return normalized.startDay <= key && key <= normalized.endDay
    }

    static func prunedFrames(
        _ frames: [Date: CGRect],
        keeping days: [Date],
        calendar: Calendar = .current
    ) -> [Date: CGRect] {
        let visibleDays = Set(days.map { calendar.startOfDay(for: $0) })
        return frames.filter { visibleDays.contains($0.key) }
    }
}

struct CalendarEventDraft: Equatable, Identifiable {
    let id: UUID
    var kind: CalendarEventCreationKind
    var title: String
    var startDate: Date
    var endDate: Date
    var isAllDay: Bool
    var destinationDirectory: String
    var notes: String
    var startsExpandedDateControls: Bool

    init(
        id: UUID = UUID(),
        kind: CalendarEventCreationKind = .event,
        title: String = "",
        startDate: Date,
        endDate: Date,
        isAllDay: Bool,
        destinationDirectory: String = "",
        notes: String = "",
        startsExpandedDateControls: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.startDate = startDate
        self.endDate = max(startDate, endDate)
        self.isAllDay = kind == .due ? true : isAllDay
        self.destinationDirectory = destinationDirectory
        self.notes = notes
        self.startsExpandedDateControls = startsExpandedDateControls
    }

    static func defaultNewEvent(
        on day: Date,
        mode: CalendarViewLayout,
        destinationDirectory: String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> CalendarEventDraft {
        let dayStart = calendar.startOfDay(for: day)
        switch mode {
        case .month:
            return CalendarEventDraft(
                kind: .event,
                startDate: dayStart,
                endDate: dayStart,
                isAllDay: true,
                destinationDirectory: destinationDirectory,
                startsExpandedDateControls: true
            )
        case .week, .agenda:
            let nextHour: Int
            if calendar.isDate(dayStart, inSameDayAs: now) {
                let currentHour = calendar.component(.hour, from: now)
                nextHour = min(23, currentHour + 1)
            } else {
                nextHour = 9
            }
            let start = CalendarEventDragMath.wallClockDate(on: dayStart, minutes: nextHour * 60, calendar: calendar)
            let end = CalendarEventDragMath.wallClockDate(on: dayStart, minutes: (nextHour + 1) * 60, calendar: calendar)
            return CalendarEventDraft(
                kind: .event,
                startDate: start,
                endDate: max(start.addingTimeInterval(TimeInterval(CalendarEventDragMath.minimumTimedDurationMinutes * 60)), end),
                isAllDay: false,
                destinationDirectory: destinationDirectory,
                startsExpandedDateControls: true
            )
        }
    }

    var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var canSave: Bool {
        !trimmedTitle.isEmpty
    }

    mutating func setKind(_ newKind: CalendarEventCreationKind, calendar: Calendar = .current) {
        kind = newKind
        if newKind == .due {
            setAllDay(true, calendar: calendar)
            endDate = startDate
        }
    }

    mutating func setStartDate(_ newStart: Date, calendar: Calendar = .current) {
        if isAllDay || kind == .due {
            let newDay = calendar.startOfDay(for: newStart)
            let oldStartDay = calendar.startOfDay(for: startDate)
            let oldEndDay = calendar.startOfDay(for: endDate)
            let spanDays = max(0, calendar.dateComponents([.day], from: oldStartDay, to: oldEndDay).day ?? 0)
            startDate = newDay
            if kind == .due {
                endDate = newDay
            } else if newDay > oldEndDay {
                endDate = calendar.date(byAdding: .day, value: spanDays, to: newDay) ?? newDay
            }
        } else {
            let minDuration = TimeInterval(CalendarEventDragMath.minimumTimedDurationMinutes * 60)
            let previousDuration = max(minDuration, endDate.timeIntervalSince(startDate))
            startDate = newStart
            if endDate < newStart.addingTimeInterval(minDuration) {
                endDate = newStart.addingTimeInterval(previousDuration)
            }
        }
    }

    mutating func setEndDate(_ newEnd: Date, calendar: Calendar = .current) {
        if isAllDay || kind == .due {
            let newEndDay = calendar.startOfDay(for: newEnd)
            let startDay = calendar.startOfDay(for: startDate)
            endDate = max(startDay, newEndDay)
        } else {
            let minEnd = startDate.addingTimeInterval(TimeInterval(CalendarEventDragMath.minimumTimedDurationMinutes * 60))
            endDate = max(minEnd, newEnd)
        }
    }

    mutating func setAllDay(_ allDay: Bool, calendar: Calendar = .current) {
        if allDay {
            let startDay = calendar.startOfDay(for: startDate)
            // Treat an exclusive midnight end (e.g. 22:00 – 24:00 next day 00:00) as ending on the previous day.
            let adjustedEnd: Date
            if endDate > startDate && endDate == calendar.startOfDay(for: endDate) {
                adjustedEnd = endDate.addingTimeInterval(-1)
            } else {
                adjustedEnd = endDate
            }
            let endDay = max(startDay, calendar.startOfDay(for: adjustedEnd))
            startDate = startDay
            endDate = endDay
            isAllDay = true
        } else {
            let startDay = calendar.startOfDay(for: startDate)
            let endDay = max(startDay, calendar.startOfDay(for: endDate))
            let startWithTime = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: startDay) ?? startDay
            let endWithTime: Date
            if calendar.isDate(startDay, inSameDayAs: endDay) {
                endWithTime = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: endDay) ?? startWithTime.addingTimeInterval(3600)
            } else {
                endWithTime = calendar.date(bySettingHour: 17, minute: 0, second: 0, of: endDay) ?? endDay
            }
            startDate = startWithTime
            endDate = max(startWithTime.addingTimeInterval(900), endWithTime)
            isAllDay = false
        }
    }

    func summaryDateText(calendar: Calendar = .current) -> String {
        if kind == .due {
            return "Due \(startDate.formatted(.dateTime.month(.abbreviated).day().year()))"
        }
        if isAllDay {
            let startDay = calendar.startOfDay(for: startDate)
            let endDay = max(startDay, calendar.startOfDay(for: endDate))
            if calendar.isDate(startDay, inSameDayAs: endDay) {
                return "\(startDay.formatted(.dateTime.month(.abbreviated).day().year())) · All day"
            }
            let sameYear = calendar.isDate(startDay, equalTo: endDay, toGranularity: .year)
            if sameYear {
                return "\(startDay.formatted(.dateTime.month(.abbreviated).day())) – \(endDay.formatted(.dateTime.month(.abbreviated).day().year())) · All day"
            }
            return "\(startDay.formatted(.dateTime.month(.abbreviated).day().year())) – \(endDay.formatted(.dateTime.month(.abbreviated).day().year())) · All day"
        }

        let effectiveEnd = endDate > startDate ? endDate.addingTimeInterval(-1) : endDate
        let sameDay = calendar.isDate(startDate, inSameDayAs: effectiveEnd)
        if sameDay {
            let datePart = startDate.formatted(.dateTime.month(.abbreviated).day().year())
            let startTime = startDate.formatted(date: .omitted, time: .shortened)
            let endTime = endDate == calendar.startOfDay(for: endDate) && endDate > startDate
                ? "12:00 AM"
                : endDate.formatted(date: .omitted, time: .shortened)
            return "\(datePart)  \(startTime) – \(endTime)"
        }
        return "\(startDate.formatted(date: .abbreviated, time: .shortened)) – \(endDate.formatted(date: .abbreviated, time: .shortened))"
    }

    func safeFileSlug() -> String {
        let base = WorkspacePath.slugify(trimmedTitle.isEmpty ? "event" : trimmedTitle)
        if WorkspacePath.normalize("\(base).md") != nil {
            return base
        }
        return "\(base)-event"
    }

    func previewRelativePath() -> String {
        let slug = safeFileSlug()
        let dir = destinationDirectory.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        return dir.isEmpty ? "\(slug).md" : "\(dir)/\(slug).md"
    }

    func buildMarkdown(calendar: Calendar = .current) throws -> String {
        let cleanTitle = trimmedTitle.isEmpty ? "Untitled Event" : trimmedTitle
        let cleanNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let body: String
        if cleanNotes.isEmpty {
            body = "# \(cleanTitle)\n"
        } else {
            body = "# \(cleanTitle)\n\n\(cleanNotes)\n"
        }

        let doc = NoteDocument(body)
        switch kind {
        case .due:
            let iso = NoteDocument.formatISODate(startDate, calendar: calendar)
            return try doc.settingDueDate(iso)
        case .event:
            if isAllDay {
                let startDay = calendar.startOfDay(for: startDate)
                let endDay = max(startDay, calendar.startOfDay(for: endDate))
                if calendar.isDate(startDay, inSameDayAs: endDay) {
                    let iso = NoteDocument.formatISODate(startDay, calendar: calendar)
                    return try doc.settingCalendarDate(iso)
                }
                let range = WorkspaceDateRange(start: startDay, end: endDay, hasTime: false, calendar: calendar)
                return try doc.settingDateRange(range, calendar: calendar)
            } else {
                let effectiveEnd = max(startDate.addingTimeInterval(TimeInterval(CalendarEventDragMath.minimumTimedDurationMinutes * 60)), endDate)
                let range = WorkspaceDateRange(start: startDate, end: effectiveEnd, hasTime: true, calendar: calendar)
                return try doc.settingDateRange(range, calendar: calendar)
            }
        }
    }

    @MainActor
    func save(
        to store: WorkspaceStore,
        calendar: Calendar = .current
    ) -> CalendarEventSaveResult {
        guard !store.folderUnavailable else {
            return .failure("Workspace folder is unavailable.")
        }
        guard !trimmedTitle.isEmpty else {
            return .failure("Enter an event title.")
        }

        let existingDirs = CalendarDestinationPickerModel
            .buildTreeOptions(from: store.sidebarTree)
            .map(\.directory)
            .filter { !$0.isEmpty }
        let rawDir = destinationDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        let destinationDir: String
        if rawDir.isEmpty {
            destinationDir = ""
        } else if let normalized = CalendarDestinationPickerModel.normalizeDestinationDirectory(rawDir, existingDirectories: existingDirs) {
            destinationDir = normalized
        } else {
            return .failure("Destination folder path is not valid.")
        }

        let markdown: String
        do {
            markdown = try buildMarkdown(calendar: calendar)
        } catch {
            return .failure("Couldn’t save the event. Try again.")
        }

        let titleForSlug = WorkspacePath.normalize("\(WorkspacePath.slugify(trimmedTitle)).md") != nil
            ? trimmedTitle
            : safeFileSlug()
        let createdPath = store.createNote(
            inDirectory: destinationDir,
            title: titleForSlug,
            body: markdown
        )
        guard store.exists(createdPath), !store.didFailSave(createdPath) else {
            return .failure("Couldn’t save the event. Try again.")
        }

        return .saved(path: createdPath)
    }
}

enum CalendarEventSaveResult: Equatable {
    case saved(path: String)
    case failure(String)
}

struct CalendarDestinationOption: Equatable, Identifiable, Hashable {
    let id: String
    let directory: String
    let title: String
    let breadcrumb: String?
    let depth: Int
    let icon: String?
    let isDirectory: Bool
    let isNewPath: Bool

    static let home = CalendarDestinationOption(
        id: "dir:",
        directory: "",
        title: "Home",
        breadcrumb: nil,
        depth: 0,
        icon: nil,
        isDirectory: true,
        isNewPath: false
    )

    var displaySummary: String {
        if directory.isEmpty {
            return "Home"
        }
        if let breadcrumb, !breadcrumb.isEmpty {
            return "\(breadcrumb) / \(title)"
        }
        return title
    }
}

enum CalendarDestinationPickerModel {
    static func buildTreeOptions(from nodes: [WorkspaceSidebarNode]) -> [CalendarDestinationOption] {
        var result: [CalendarDestinationOption] = [.home]
        var seen: Set<String> = [""]

        func appendNodes(_ list: [WorkspaceSidebarNode], depth: Int) {
            for node in list {
                let dir = node.childDirectory.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let key = dir.lowercased()
                if !seen.contains(key) {
                    seen.insert(key)
                    let parent = WorkspacePath.parentDirectory(of: dir)
                    result.append(CalendarDestinationOption(
                        id: "dir:\(key)",
                        directory: dir,
                        title: node.title,
                        breadcrumb: parent.isEmpty ? nil : parent,
                        depth: depth,
                        icon: node.icon,
                        isDirectory: node.isDirectory,
                        isNewPath: false
                    ))
                }
                if let children = node.children, !children.isEmpty {
                    appendNodes(children, depth: depth + 1)
                }
            }
        }

        appendNodes(nodes, depth: 1)
        return result
    }

    static func resolvedOption(
        for directory: String,
        in options: [CalendarDestinationOption]
    ) -> CalendarDestinationOption {
        let cleaned = directory.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if cleaned.isEmpty {
            return .home
        }
        if let existing = options.first(where: { $0.directory.caseInsensitiveCompare(cleaned) == .orderedSame }) {
            return existing
        }
        let parts = cleaned.split(separator: "/").map(String.init)
        let leaf = parts.last ?? cleaned
        let parent = parts.dropLast().joined(separator: "/")
        return CalendarDestinationOption(
            id: "dir:\(cleaned.lowercased())",
            directory: cleaned,
            title: leaf,
            breadcrumb: parent.isEmpty ? nil : parent,
            depth: parts.count,
            icon: nil,
            isDirectory: true,
            isNewPath: false
        )
    }

    static func normalizeDestinationDirectory(
        _ raw: String,
        existingDirectories: [String] = []
    ) -> String? {
        let replaced = raw
            .replacingOccurrences(of: ">", with: "/")
            .replacingOccurrences(of: "\\", with: "/")
        let rawSegments = replaced
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { segment -> String in
                var trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.lowercased().hasSuffix(".md") {
                    trimmed = String(trimmed.dropLast(3))
                }
                return trimmed
            }
            .filter { !$0.isEmpty }

        guard !rawSegments.isEmpty else { return nil }

        // Resolve existing directory prefix casing case-insensitively so "TRIPS/rome" reuses "trips".
        let existingLowerMap: [String: String] = Dictionary(
            existingDirectories.map { ($0.lowercased(), $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var resolvedSegments: [String] = []
        for segment in rawSegments {
            let candidatePrefix = (resolvedSegments + [segment]).joined(separator: "/")
            if let existing = existingLowerMap[candidatePrefix.lowercased()] {
                resolvedSegments = existing.split(separator: "/").map(String.init)
            } else {
                resolvedSegments.append(segment)
            }
        }

        let joined = resolvedSegments.joined(separator: "/")
        guard WorkspacePath.normalize("\(joined)/note.md") != nil else {
            return nil
        }
        return joined
    }

    static func filterOptions(
        _ options: [CalendarDestinationOption],
        query: String
    ) -> [CalendarDestinationOption] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return options
        }

        let tokens = trimmed
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)

        struct Ranked {
            let option: CalendarDestinationOption
            let tier: Int
            let score: Int
        }

        var ranked: [Ranked] = []
        for option in options {
            let spaceNormalizedDir = option.directory.replacingOccurrences(of: "/", with: " ")
            let combined = option.directory.isEmpty
                ? option.title
                : "\(option.title) \(spaceNormalizedDir)"
            let candidates = [option.title, option.directory, spaceNormalizedDir, combined]

            let fullMatchScore: Int? = candidates
                .compactMap { QuickOpenFuzzyMatcher.match(query: trimmed, candidate: $0)?.score }
                .max()

            let multiTokenScore: Int? = {
                guard tokens.count > 1 else { return nil }
                var sum = 0
                for token in tokens {
                    guard let best = candidates.compactMap({ QuickOpenFuzzyMatcher.match(query: token, candidate: $0)?.score }).max() else {
                        return nil
                    }
                    sum += best
                }
                return sum
            }()

            guard let bestScore = [fullMatchScore, multiTokenScore].compactMap({ $0 }).max() else {
                continue
            }

            let lowerQuery = trimmed.lowercased()
            let lowerTitle = option.title.lowercased()
            let lowerDir = option.directory.lowercased()

            let tier: Int
            if lowerDir == lowerQuery || lowerTitle == lowerQuery {
                tier = 0
            } else if lowerTitle.hasPrefix(lowerQuery) || lowerDir.hasPrefix(lowerQuery) {
                tier = 1
            } else if lowerTitle.contains(lowerQuery) || lowerDir.contains(lowerQuery) || spaceNormalizedDir.lowercased().contains(lowerQuery) {
                tier = 2
            } else if fullMatchScore != nil {
                tier = 3
            } else {
                tier = 4
            }

            ranked.append(Ranked(option: option, tier: tier, score: bestScore))
        }

        ranked.sort { lhs, rhs in
            if lhs.tier != rhs.tier { return lhs.tier < rhs.tier }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.option.depth != rhs.option.depth { return lhs.option.depth < rhs.option.depth }
            return lhs.option.directory.localizedCaseInsensitiveCompare(rhs.option.directory) == .orderedAscending
        }

        var output = ranked.map(\.option)

        let existingDirs = options.map(\.directory).filter { !$0.isEmpty }
        if let normalizedNew = normalizeDestinationDirectory(trimmed, existingDirectories: existingDirs) {
            let alreadyExists = options.contains { $0.directory.caseInsensitiveCompare(normalizedNew) == .orderedSame }
            if !alreadyExists {
                let parts = normalizedNew.split(separator: "/").map(String.init)
                let leaf = parts.last ?? normalizedNew
                let parent = parts.dropLast().joined(separator: "/")
                output.append(CalendarDestinationOption(
                    id: "new:\(normalizedNew.lowercased())",
                    directory: normalizedNew,
                    title: leaf,
                    breadcrumb: parent.isEmpty ? nil : parent,
                    depth: parts.count,
                    icon: nil,
                    isDirectory: true,
                    isNewPath: true
                ))
            }
        }

        return output
    }
}
