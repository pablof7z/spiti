import Foundation
import Yams

struct WorkspaceDateRange: Equatable, Hashable {
    let start: Date
    let end: Date
    let hasTime: Bool
    let rawValue: String

    init(start: Date, end: Date, hasTime: Bool, rawValue: String? = nil, calendar: Calendar = .current) {
        self.start = start
        self.end = end
        self.hasTime = hasTime
        if let rawValue {
            self.rawValue = rawValue
        } else {
            self.rawValue = Self.formatYAML(start: start, end: end, hasTime: hasTime, calendar: calendar)
        }
    }

    func formattedYAML(calendar: Calendar = .current) -> String {
        Self.formatYAML(start: start, end: end, hasTime: hasTime, calendar: calendar)
    }

    private static func formatYAML(start: Date, end: Date, hasTime: Bool, calendar: Calendar) -> String {
        if hasTime {
            return "\(NoteDocument.formatISODateTime(start, calendar: calendar)) to \(NoteDocument.formatISODateTime(end, calendar: calendar))"
        }
        return "\(NoteDocument.formatISODate(start, calendar: calendar)) to \(NoteDocument.formatISODate(end, calendar: calendar))"
    }

    private static let wordToRegex = try! NSRegularExpression(pattern: #"\s+to\s+"#, options: .caseInsensitive)
    private static let dotsRegex = try! NSRegularExpression(pattern: #"\s*\.\.\s*"#)
    private static let slashRegex = try! NSRegularExpression(pattern: #"\s*/\s*"#)
    private static let spacedDashRegex = try! NSRegularExpression(pattern: #"\s+[–—-]\s+"#)
    private static let dateTimeEndpointRegex = try! NSRegularExpression(
        pattern: #"^(\d{4}-\d{2}-\d{2})(?:[Tt ](\d{1,2}):(\d{2})(?::(\d{2}))?)?(?:[Zz]|[+-]\d{2}:?\d{2})?$"#
    )
    private static let timeOnlyEndpointRegex = try! NSRegularExpression(
        pattern: #"^(\d{1,2}):(\d{2})(?::(\d{2}))?$"#
    )

    static func parse(_ raw: String, calendar: Calendar = .current) -> WorkspaceDateRange? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let unquoted = stripOuterQuotes(trimmed)
        guard let (lhsRaw, rhsRaw) = splitEndpoints(unquoted) else { return nil }
        let lhs = stripOuterQuotes(lhsRaw)
        let rhs = stripOuterQuotes(rhsRaw)

        guard let startParsed = parseDateTimeEndpoint(lhs, isEnd: false, calendar: calendar) else {
            return nil
        }

        let endParsed: ParsedEndpoint
        if let fullEnd = parseDateTimeEndpoint(rhs, isEnd: true, calendar: calendar) {
            endParsed = fullEnd
        } else if startParsed.hasTime,
                  let sameDayEnd = parseTimeOnlyEndpoint(rhs, baseYear: startParsed.year, baseMonth: startParsed.month, baseDay: startParsed.day, calendar: calendar) {
            endParsed = sameDayEnd
        } else {
            return nil
        }

        let hasTime = startParsed.hasTime || endParsed.hasTime
        let finalStart: Date
        let finalEnd: Date

        if hasTime {
            finalStart = startParsed.date
            if endParsed.hasTime {
                finalEnd = endParsed.date
            } else {
                var comps = DateComponents(year: endParsed.year, month: endParsed.month, day: endParsed.day, hour: 23, minute: 59)
                comps.calendar = calendar
                guard let endOfDay = calendar.date(from: comps) else { return nil }
                finalEnd = endOfDay
            }
        } else {
            finalStart = calendar.startOfDay(for: startParsed.date)
            finalEnd = calendar.startOfDay(for: endParsed.date)
        }

        guard finalEnd >= finalStart else { return nil }
        return WorkspaceDateRange(start: finalStart, end: finalEnd, hasTime: hasTime, rawValue: unquoted)
    }

    private struct ParsedEndpoint {
        let date: Date
        let year: Int
        let month: Int
        let day: Int
        let hasTime: Bool
    }

    private static func stripOuterQuotes(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return trimmed }
        if (trimmed.first == "\"" && trimmed.last == "\"") || (trimmed.first == "'" && trimmed.last == "'") {
            return String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    private static func splitEndpoints(_ text: String) -> (String, String)? {
        if text.hasPrefix("[") && text.hasSuffix("]") {
            let inner = String(text.dropFirst().dropLast())
            let parts = inner.split(separator: ",", omittingEmptySubsequences: false).map {
                String($0).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
            return (parts[0], parts[1])
        }

        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        for regex in [wordToRegex, dotsRegex, slashRegex, spacedDashRegex] {
            let matches = regex.matches(in: text, range: fullRange)
            if matches.count == 1, let match = matches.first {
                let lhs = ns.substring(to: match.range.location).trimmingCharacters(in: .whitespacesAndNewlines)
                let rhs = ns.substring(from: NSMaxRange(match.range)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !lhs.isEmpty && !rhs.isEmpty {
                    return (lhs, rhs)
                }
            }
        }
        return nil
    }

    private static func parseDateTimeEndpoint(_ text: String, isEnd: Bool, calendar: Calendar) -> ParsedEndpoint? {
        let ns = text as NSString
        guard let match = dateTimeEndpointRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        let dateStr = ns.substring(with: match.range(at: 1))
        guard NoteDocument.isValidISODate(dateStr) else { return nil }
        let parts = dateStr.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }

        let hourRange = match.range(at: 2)
        let minuteRange = match.range(at: 3)
        if hourRange.location == NSNotFound || minuteRange.location == NSNotFound {
            var comps = DateComponents(year: year, month: month, day: day)
            comps.calendar = calendar
            guard let date = calendar.date(from: comps) else { return nil }
            return ParsedEndpoint(date: date, year: year, month: month, day: day, hasTime: false)
        }

        guard let hour = Int(ns.substring(with: hourRange)),
              let minute = Int(ns.substring(with: minuteRange)) else { return nil }
        let secRange = match.range(at: 4)
        let second = secRange.location != NSNotFound ? (Int(ns.substring(with: secRange)) ?? -1) : 0
        guard (0...59).contains(minute), (0...59).contains(second) else { return nil }

        if hour == 24 && minute == 0 && second == 0 && isEnd {
            var base = DateComponents(year: year, month: month, day: day)
            base.calendar = calendar
            guard let dayStart = calendar.date(from: base),
                  let nextDay = calendar.date(byAdding: .day, value: 1, to: dayStart) else { return nil }
            let nextComps = calendar.dateComponents([.year, .month, .day], from: nextDay)
            return ParsedEndpoint(
                date: nextDay,
                year: nextComps.year ?? year,
                month: nextComps.month ?? month,
                day: nextComps.day ?? day,
                hasTime: true
            )
        }

        guard (0...23).contains(hour) else { return nil }
        var comps = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        comps.calendar = calendar
        guard let date = calendar.date(from: comps) else { return nil }
        return ParsedEndpoint(date: date, year: year, month: month, day: day, hasTime: true)
    }

    private static func parseTimeOnlyEndpoint(
        _ text: String,
        baseYear: Int,
        baseMonth: Int,
        baseDay: Int,
        calendar: Calendar
    ) -> ParsedEndpoint? {
        let ns = text as NSString
        guard let match = timeOnlyEndpointRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              let hour = Int(ns.substring(with: match.range(at: 1))),
              let minute = Int(ns.substring(with: match.range(at: 2))) else { return nil }
        let secRange = match.range(at: 3)
        let second = secRange.location != NSNotFound ? (Int(ns.substring(with: secRange)) ?? -1) : 0
        guard (0...59).contains(minute), (0...59).contains(second) else { return nil }

        if hour == 24 && minute == 0 && second == 0 {
            var base = DateComponents(year: baseYear, month: baseMonth, day: baseDay)
            base.calendar = calendar
            guard let dayStart = calendar.date(from: base),
                  let nextDay = calendar.date(byAdding: .day, value: 1, to: dayStart) else { return nil }
            let nextComps = calendar.dateComponents([.year, .month, .day], from: nextDay)
            return ParsedEndpoint(
                date: nextDay,
                year: nextComps.year ?? baseYear,
                month: nextComps.month ?? baseMonth,
                day: nextComps.day ?? baseDay,
                hasTime: true
            )
        }

        guard (0...23).contains(hour) else { return nil }
        var comps = DateComponents(year: baseYear, month: baseMonth, day: baseDay, hour: hour, minute: minute, second: second)
        comps.calendar = calendar
        guard let date = calendar.date(from: comps) else { return nil }
        return ParsedEndpoint(date: date, year: baseYear, month: baseMonth, day: baseDay, hasTime: true)
    }
}

struct NoteDocument {
    struct Property: Identifiable, Equatable {
        let key: String
        let value: String
        var id: String { NoteDocument.normalizedKey(key) }
    }

    enum PersonField: String {
        case createdBy = "Created by"
        case assignedTo = "Assigned to"

        fileprivate static func contains(key: String) -> Bool {
            let normalized = NoteDocument.normalizedKey(key)
            return normalized == NoteDocument.normalizedKey(createdBy.rawValue)
                || normalized == NoteDocument.normalizedKey(assignedTo.rawValue)
        }
    }

    enum BuiltInField {
        static func isDueKey(_ key: String) -> Bool {
            NoteDocument.normalizedKey(key) == "due"
        }

        static func isDateKey(_ key: String) -> Bool {
            NoteDocument.normalizedKey(key) == "date"
        }

        static func isDateRangeKey(_ key: String) -> Bool {
            NoteDocument.normalizedKey(key) == "date-range"
        }

        static func isReserved(_ key: String) -> Bool {
            PersonField.contains(key: key) || ["due", "date", "date-range", "created_at", "icon", "pinned", "archived", "lock", "locked_by", "locked by", "views"].contains(NoteDocument.normalizedKey(key))
        }
    }

    enum EditError: LocalizedError {
        case unavailable
        case invalidKey
        case reservedKey
        case duplicateKey
        case missingProperty
        case unsupportedProperty
        case invalidIcon

        var errorDescription: String? {
            switch self {
            case .unavailable: return "This note’s properties can’t be edited."
            case .invalidKey: return "Enter a property name on one line."
            case .reservedKey: return "Choose another name. This one is reserved."
            case .duplicateKey: return "A property with that name already exists."
            case .missingProperty: return "This property changed. Reopen it to try again."
            case .unsupportedProperty: return "This property’s value can’t be edited here."
            case .invalidIcon: return "Enter a single emoji."
            }
        }
    }

    private struct Line {
        let text: String
        let ending: String
        var source: String { text + ending }

        static func take(from bytes: inout String.UTF8View.SubSequence) -> Line? {
            guard !bytes.isEmpty else { return nil }
            guard let newline = bytes.firstIndex(of: UInt8(ascii: "\n")) else {
                let text = String(decoding: bytes, as: UTF8.self)
                bytes = bytes[bytes.endIndex...]
                return Line(text: text, ending: "")
            }

            var content = bytes[..<newline]
            let hasCarriageReturn = content.last == UInt8(ascii: "\r")
            if hasCarriageReturn { content = content.dropLast() }
            bytes = bytes[bytes.index(after: newline)...]
            return Line(text: String(decoding: content, as: UTF8.self), ending: hasCarriageReturn ? "\r\n" : "\n")
        }
    }

    private struct Row {
        let line: Line
        let key: String?
        let value: String?

        var id: String? { key.map(NoteDocument.normalizedKey) }
    }

    private struct Frontmatter {
        let opening: Line
        var rows: [Row]
        let closing: Line
        let trailingBlankLines: String
        var prefix: String { opening.source + rows.map(\.line.source).joined() + closing.source + trailingBlankLines }

        func document(with body: String) -> String {
            let separator = closing.ending.isEmpty && trailingBlankLines.isEmpty && !body.isEmpty ? opening.ending : ""
            return prefix + separator + body
        }
    }

    private enum Header {
        case absent
        case opaque
        case editable(Frontmatter)
    }

    // One recognized leading block can be projected away from the editor without changing persisted text.
    let body: String
    private let header: Header

    init(_ source: String) {
        var bytes = source.utf8[...]
        guard Self.startsWithFence(source), let opening = Line.take(from: &bytes) else {
            body = source
            header = .absent
            return
        }

        var rows: [Row] = []
        var keys: Set<String> = []
        while let line = Line.take(from: &bytes) {
            if line.text == "---" {
                var trailingBlankLines = ""
                var remainder = bytes
                while let nextLine = Line.take(from: &remainder),
                      nextLine.text.trimmingCharacters(in: Self.horizontalWhitespace).isEmpty,
                      !nextLine.ending.isEmpty {
                    trailingBlankLines += nextLine.source
                    bytes = remainder
                }
                body = String(decoding: bytes, as: UTF8.self)
                header = .editable(Frontmatter(opening: opening, rows: rows, closing: line, trailingBlankLines: trailingBlankLines))
                return
            }
            guard let row = Self.parseRow(line) else { break }
            if let id = row.id, !keys.insert(id).inserted { break }
            if row.id == "views" && row.value == nil {
                var blockSource = line.source
                var lookahead = bytes
                while let next = Line.take(from: &lookahead) {
                    if next.text == "---" { break }
                    let isIndented = next.text.first == " " || next.text.first == "\t" || next.text.hasPrefix("- ") || next.text == "-"
                    let isBlank = next.text.trimmingCharacters(in: Self.horizontalWhitespace).isEmpty
                    if isIndented || isBlank {
                        blockSource += next.source
                        bytes = lookahead
                    } else {
                        break
                    }
                }
                rows.append(Row(line: Line(text: blockSource, ending: ""), key: row.key, value: nil))
                continue
            }
            rows.append(row)
        }

        body = source
        header = .opaque
    }

    var propertiesSource: String {
        switch header {
        case .absent: return ""
        case .editable(let frontmatter): return frontmatter.prefix
        case .opaque: return body
        }
    }

    var linkedDescriptions: (short: String?, long: String?) {
        let source = propertiesSource
        guard Self.startsWithFence(source) else { return (nil, nil) }
        var bytes = source.utf8[...]
        _ = Line.take(from: &bytes)
        let start = bytes.startIndex
        while !bytes.isEmpty {
            let end = bytes.startIndex
            guard let line = Line.take(from: &bytes) else { break }
            guard line.text == "---" || line.text == "..." else { continue }
            let yaml = String(decoding: source.utf8[start..<end], as: UTF8.self)
            guard yaml.contains("description"),
                  let node = try? Yams.compose(yaml: yaml), node.mapping != nil else { return (nil, nil) }

            func text(for key: String) -> String? {
                guard let value = node[key], value.tag == Tag(.str),
                      let text = value.scalar?.string,
                      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                return text
            }
            return (text(for: "short-description"), text(for: "description"))
        }
        return (nil, nil)
    }

    var bodyOffset: Int {
        guard case .editable(let frontmatter) = header else { return 0 }
        return frontmatter.prefix.utf16.count
    }

    var canEditProperties: Bool {
        if case .opaque = header { return false }
        return true
    }

    var hasDisplayableProperties: Bool {
        dueDate != nil || !canEditDueDate
            || calendarDate != nil || !canEditCalendarDate
            || dateRange != nil || !canEditDateRange
            || assignedTo != nil || !canEditPerson(.assignedTo)
            || createdBy != nil || !canEditPerson(.createdBy)
            || !customProperties.isEmpty
    }

    var customProperties: [Property] {
        rows.compactMap { row in
            guard let key = row.key, let value = row.value, !BuiltInField.isReserved(key) else { return nil }
            return Property(key: key, value: value)
        }
    }

    /// All scalar frontmatter properties normalized for structured search/filtering
    /// (including single-quoted strings, numbers, booleans, `Created by`, `Assigned to`, `created_at`, and `type`).
    var searchableScalarProperties: [(key: String, value: String)] {
        rows.compactMap { row in
            guard let key = row.key else { return nil }
            let normalizedID = row.id
            if normalizedID == "lock" || normalizedID == "locked_by" || normalizedID == "locked by" || normalizedID == "views" {
                return nil
            }
            if let value = row.value {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : (key, trimmed)
            }
            guard let raw = Self.extractRawValue(from: row.line.text) else { return nil }
            guard let first = raw.first, first != "[", first != "{" else { return nil }
            let unquoted: String
            if raw.count >= 2 && ((raw.first == "\"" && raw.last == "\"") || (raw.first == "'" && raw.last == "'")) {
                unquoted = String(raw.dropFirst().dropLast())
            } else {
                unquoted = raw
            }
            let trimmed = unquoted.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : (key, trimmed)
        }
    }

    var builtInSummaryPropertyKeys: [String] {
        [
            personRow(.createdBy)?.key,
            personRow(.assignedTo)?.key,
            dateRow?.key,
            dueRow?.key,
            dateRangeRow?.key,
        ].compactMap { $0 }
    }

    var hasUnsupportedProperties: Bool {
        rows.contains { row in
            guard row.key != nil && row.value == nil else { return false }
            switch row.id {
            case "due", "pinned", "archived", "lock", "views":
                return false
            case "locked_by", "locked by":
                return lockedBy == nil
            case "date":
                return calendarDateString == nil
            case "date-range":
                return dateRange == nil
            default:
                return true
            }
        }
    }

    var createdBy: String? { personValue(.createdBy) }
    var assignedTo: String? { personValue(.assignedTo) }

    var icon: String? {
        guard let value = propertyValue(forKey: "icon"), Self.isEmoji(value) else { return nil }
        return value
    }

    var rawIconProperty: String? {
        guard let value = propertyValue(forKey: "icon") else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var isPinned: Bool {
        guard let row = rows.first(where: { $0.id == "pinned" }) else { return false }
        return (row.value ?? Self.extractRawValue(from: row.line.text))?.lowercased() == "true"
    }

    var isArchived: Bool {
        guard let row = rows.first(where: { $0.id == "archived" }) else { return false }
        return (row.value ?? Self.extractRawValue(from: row.line.text))?.lowercased() == "true"
    }

    var isLocked: Bool {
        guard let row = rows.first(where: { $0.id == "lock" }) else { return false }
        return (row.value ?? Self.extractRawValue(from: row.line.text))?.lowercased() == "true"
    }

    var lockedBy: String? {
        guard let row = rows.first(where: { $0.id == "locked_by" || $0.id == "locked by" }) else { return nil }
        if let value = row.value {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        guard let raw = Self.extractRawValue(from: row.line.text) else { return nil }
        let unquoted: String
        if raw.count >= 2 && ((raw.first == "\"" && raw.last == "\"") || (raw.first == "'" && raw.last == "'")) {
            unquoted = String(raw.dropFirst().dropLast())
        } else {
            unquoted = raw
        }
        let trimmed = unquoted.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func canBeUnlocked(by roster: HouseholdRoster?, displayName: String? = nil) -> Bool {
        guard isLocked else { return true }
        guard let lockedBy else { return true }
        let trimmedDisplayName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let lockerID = HouseholdMember.id(for: lockedBy) {
            if let currentID = roster?.currentMemberID {
                return lockerID == currentID
            }
            guard !trimmedDisplayName.isEmpty else { return false }
            return HouseholdMember.fallbackName(for: lockedBy)
                .caseInsensitiveCompare(trimmedDisplayName) == .orderedSame
        }
        if let currentName = roster?.currentMember?.name.trimmingCharacters(in: .whitespacesAndNewlines),
           !currentName.isEmpty,
           lockedBy.caseInsensitiveCompare(currentName) == .orderedSame {
            return true
        }
        if !trimmedDisplayName.isEmpty,
           lockedBy.caseInsensitiveCompare(trimmedDisplayName) == .orderedSame {
            return true
        }
        return false
    }

    var noteType: String? {
        guard let row = rows.first(where: { $0.id == "type" }) else { return nil }
        if let value = row.value {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        guard let raw = Self.extractRawValue(from: row.line.text) else { return nil }
        let unquoted: String
        if raw.count >= 2 && ((raw.first == "\"" && raw.last == "\"") || (raw.first == "'" && raw.last == "'")) {
            unquoted = String(raw.dropFirst().dropLast())
        } else {
            unquoted = raw
        }
        let trimmed = unquoted.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var isContact: Bool {
        noteType?.lowercased() == "contact"
    }

    var isView: Bool {
        noteType?.lowercased() == "view"
    }

    func settingType(_ type: String?) throws -> String {
        let trimmed = type?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawValue = (trimmed?.isEmpty == false) ? trimmed : nil
        let previous = rows.first { $0.id == "type" }?.key
        if let rawValue, Self.parseValue(rawValue) == rawValue {
            return try changingRawScalarProperty(key: previous ?? "type", rawValue: rawValue, replacingKey: previous)
        }
        return try changingProperty(key: previous ?? "type", value: rawValue, replacingKey: previous)
    }

    static func isEmoji(_ value: String) -> Bool {
        value.count == 1 && value.unicodeScalars.contains {
            $0.properties.isEmojiPresentation || $0 == "\u{FE0F}" || $0 == "\u{20E3}"
        } && value.unicodeScalars.first?.properties.isEmoji == true
    }

    func settingIcon(_ icon: String?) throws -> String {
        if let icon, !Self.isEmoji(icon) { throw EditError.invalidIcon }
        let previous = rows.first { $0.id == "icon" }?.key
        return try changingProperty(key: previous ?? "icon", value: icon, replacingKey: previous)
    }

    func settingRawIconProperty(_ icon: String?) throws -> String {
        let trimmed = icon?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (trimmed?.isEmpty == false) ? trimmed : nil
        let previous = rows.first { $0.id == "icon" }?.key
        return try changingProperty(key: previous ?? "icon", value: value, replacingKey: previous)
    }

    var attachedViews: [AttachedViewSpec] {
        guard let row = rows.first(where: { $0.id == "views" }) else { return [] }
        let yaml = row.line.source
        guard let loaded = try? Yams.load(yaml: yaml) as? [String: Any],
              let rawList = loaded["views"] as? [Any] else {
            return []
        }
        return rawList.enumerated().compactMap { index, item in
            Self.parseAttachedViewEntry(item, index: index)
        }
    }

    func settingAttachedViews(_ views: [AttachedViewSpec]) throws -> String {
        var frontmatter: Frontmatter
        switch header {
        case .opaque: throw EditError.unavailable
        case .editable(let existing): frontmatter = existing
        case .absent:
            guard !views.isEmpty else { return body }
            let fence = Line(text: "---", ending: "\n")
            frontmatter = Frontmatter(opening: fence, rows: [], closing: fence, trailingBlankLines: "\n")
        }

        let existingIndex = frontmatter.rows.firstIndex { $0.id == "views" }
        guard !views.isEmpty else {
            if let existingIndex {
                frontmatter.rows.remove(at: existingIndex)
                return frontmatter.rows.isEmpty ? body : frontmatter.document(with: body)
            }
            return frontmatter.document(with: body)
        }

        let yamlArray = views.map { Self.encodeAttachedViewEntry($0) }
        let dumped = try Yams.dump(object: ["views": yamlArray], allowUnicode: true)
        let normalizedDump = dumped.hasSuffix("\n") ? dumped : dumped + "\n"
        let newRow = Row(line: Line(text: normalizedDump, ending: ""), key: "views", value: nil)
        if let existingIndex {
            frontmatter.rows[existingIndex] = newRow
        } else {
            frontmatter.rows.append(newRow)
        }
        return frontmatter.document(with: body)
    }

    private static func parseAttachedViewEntry(_ raw: Any, index: Int) -> AttachedViewSpec? {
        if let path = raw as? String {
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return .viewNote(path: SavedViewDocument.normalizedViewPath(trimmed))
        }
        guard let dict = raw as? [String: Any] else { return nil }
        let name = (dict["name"] as? String ?? dict["title"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let extendsRaw = (dict["extends"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let extendsPath = (extendsRaw?.isEmpty == false) ? SavedViewDocument.normalizedViewPath(extendsRaw!) : nil
        let id = (dict["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? (name.isEmpty ? "view-\(index)" : name.lowercased().replacingOccurrences(of: " ", with: "-"))

        var filter = FilterGroup(id: "where")
        if let whereObj = dict["where"] ?? dict["filters"] {
            if JSONSerialization.isValidJSONObject(whereObj),
               let data = try? JSONSerialization.data(withJSONObject: whereObj),
               let node = try? JSONDecoder().decode(FilterNode.self, from: data) {
                switch node {
                case .group(let group): filter = group
                case .rule(let rule): filter = FilterGroup(id: "where", children: [.rule(rule)])
                }
            } else if let shorthand = whereObj as? [String: Any] {
                var rules: [FilterNode] = []
                for (key, value) in shorthand.sorted(by: { $0.key < $1.key }) {
                    let strVal = String(describing: value).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !strVal.isEmpty else { continue }
                    let lowerKey = key.lowercased()
                    if lowerKey == "path" {
                        rules.append(.rule(FilterRule(id: "shorthand-path", field: .path, op: .startsWith, value: .string(strVal))))
                    } else if lowerKey == "type" {
                        rules.append(.rule(FilterRule(id: "shorthand-type", field: .type, op: .equals, value: .string(strVal))))
                    } else if lowerKey == "tags" || lowerKey == "tag" {
                        rules.append(.rule(FilterRule(id: "shorthand-tags", field: .tags, op: .inList, value: .stringList([strVal]))))
                    } else {
                        rules.append(.rule(FilterRule(id: "shorthand-\(lowerKey)", field: .property(key), op: .equals, value: .string(strVal))))
                    }
                }
                filter = FilterGroup(id: "where", match: .all, children: rules)
            }
        }

        let viewAs = (dict["viewAs"] as? String).flatMap(SavedViewPresentation.init(rawValue:))
        let notesLayout = (dict["notesLayout"] as? String).flatMap(NotesViewLayout.init(rawValue:))
        let todoLayout = (dict["todoLayout"] as? String).flatMap(TodoViewLayout.init(rawValue:))
        let calendarLayout = (dict["calendarLayout"] as? String).flatMap(CalendarViewLayout.init(rawValue:))
        let icon = (dict["icon"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let showMatchingCount = dict["showMatchingCount"] as? Bool
        let archived = (dict["archived"] as? String).flatMap { ArchiveFilterMode(rawValue: $0.lowercased()) }
        let showUnreadIndicator = dict["showUnreadIndicator"] as? Bool

        var sort: SavedViewSort?
        if let sortStr = dict["sort"] as? String,
           let data = try? JSONEncoder().encode(sortStr) {
            sort = try? JSONDecoder().decode(SavedViewSort.self, from: data)
        } else if let sortObj = dict["sort"],
                  JSONSerialization.isValidJSONObject(sortObj),
                  let data = try? JSONSerialization.data(withJSONObject: sortObj) {
            sort = try? JSONDecoder().decode(SavedViewSort.self, from: data)
        }
        var kanbanConfig: KanbanBoardConfig?
        if let kanbanObj = dict["kanbanConfig"],
           JSONSerialization.isValidJSONObject(kanbanObj),
           let data = try? JSONSerialization.data(withJSONObject: kanbanObj) {
            kanbanConfig = try? JSONDecoder().decode(KanbanBoardConfig.self, from: data)
        }

        return .overlay(SavedViewOverlay(
            id: id,
            name: name,
            icon: (icon?.isEmpty == false) ? icon : nil,
            extendsPath: extendsPath,
            filter: filter,
            archived: archived,
            sort: sort,
            viewAs: viewAs,
            notesLayout: notesLayout,
            todoLayout: todoLayout,
            calendarLayout: calendarLayout,
            kanbanConfig: kanbanConfig,
            showMatchingCount: showMatchingCount,
            showUnreadIndicator: showUnreadIndicator
        ))
    }

    private static func encodeAttachedViewEntry(_ spec: AttachedViewSpec) -> Any {
        switch spec {
        case .viewNote(let path):
            return path
        case .overlay(let overlay):
            var dict: [String: Any] = [
                "id": overlay.id,
                "name": overlay.name
            ]
            if let icon = overlay.icon, !icon.isEmpty { dict["icon"] = icon }
            if let extendsPath = overlay.extendsPath, !extendsPath.isEmpty { dict["extends"] = extendsPath }
            if !overlay.filter.children.isEmpty,
               let data = try? JSONEncoder().encode(overlay.filter),
               let json = try? JSONSerialization.jsonObject(with: data) {
                dict["where"] = nativeSwiftJSONValue(json)
            }
            if let archived = overlay.archived, archived != .exclude { dict["archived"] = archived.rawValue }
            if let viewAs = overlay.viewAs { dict["viewAs"] = viewAs.rawValue }
            if let notesLayout = overlay.notesLayout { dict["notesLayout"] = notesLayout.rawValue }
            if let todoLayout = overlay.todoLayout { dict["todoLayout"] = todoLayout.rawValue }
            if let calendarLayout = overlay.calendarLayout { dict["calendarLayout"] = calendarLayout.rawValue }
            if let sort = overlay.sort {
                dict["sort"] = (sort.direction == .descending ? "-" : "") + sort.field.rawValue
            }
            if let kanban = overlay.kanbanConfig,
               let data = try? JSONEncoder().encode(kanban),
               let json = try? JSONSerialization.jsonObject(with: data) {
                dict["kanbanConfig"] = nativeSwiftJSONValue(json)
            }
            if let showCount = overlay.showMatchingCount { dict["showMatchingCount"] = showCount }
            if let showUnread = overlay.showUnreadIndicator { dict["showUnreadIndicator"] = showUnread }
            return dict
        }
    }

    /// Converts Foundation JSON objects (`NSDictionary`/`NSArray`/`__NSCFBoolean`) into native Swift
    /// values so `Yams.dump` emits YAML booleans (`true`/`false`) instead of integer `1`/`0`.
    private static func nativeSwiftJSONValue(_ value: Any) -> Any {
        if let dict = value as? [String: Any] {
            return dict.mapValues { nativeSwiftJSONValue($0) }
        }
        if let array = value as? [Any] {
            return array.map { nativeSwiftJSONValue($0) }
        }
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            return number.boolValue
        }
        return value
    }

    func settingPinned(_ pinned: Bool) throws -> String {
        let previous = rows.first { $0.id == "pinned" }?.key
        return try changingRawScalarProperty(key: previous ?? "pinned", rawValue: pinned ? "true" : nil,
                                             replacingKey: previous)
    }

    func settingArchived(_ archived: Bool) throws -> String {
        let previous = rows.first { $0.id == "archived" }?.key
        return try changingRawScalarProperty(key: previous ?? "archived", rawValue: archived ? "true" : nil,
                                             replacingKey: previous)
    }

    func settingLocked(_ locked: Bool, by memberReference: String? = nil) throws -> String {
        let previousLockKey = rows.first { $0.id == "lock" }?.key
        let afterLock = try changingRawScalarProperty(
            key: previousLockKey ?? "lock",
            rawValue: locked ? "true" : "false",
            replacingKey: previousLockKey
        )
        let doc = NoteDocument(afterLock)
        let previousLockedBy = doc.rows.first { $0.id == "locked_by" || $0.id == "locked by" }
        let previousLockedByKey = previousLockedBy?.key
        guard locked else {
            guard let previousLockedByKey else { return afterLock }
            return try doc.changingRawScalarProperty(key: previousLockedByKey, rawValue: nil, replacingKey: previousLockedByKey)
        }
        guard let trimmedRef = memberReference?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmedRef.isEmpty else {
            return afterLock
        }
        let targetKey: String
        if let previousLockedBy, previousLockedBy.id == "locked_by", let key = previousLockedBy.key {
            targetKey = key
        } else {
            targetKey = "locked_by"
        }
        if Self.parseValue(trimmedRef) == trimmedRef {
            return try doc.changingRawScalarProperty(key: targetKey, rawValue: trimmedRef, replacingKey: previousLockedByKey)
        }
        if let previousLockedBy, previousLockedBy.value == nil {
            let cleared = try doc.changingRawScalarProperty(key: targetKey, rawValue: nil, replacingKey: previousLockedByKey)
            return try NoteDocument(cleared).changingProperty(key: targetKey, value: trimmedRef, replacingKey: nil)
        }
        return try doc.changingProperty(key: targetKey, value: trimmedRef, replacingKey: previousLockedByKey)
    }

    /// Frontmatter `created_at:` (supports ISO-8601 date-time or `YYYY-MM-DD`, quoted or unquoted).
    var createdAtString: String? {
        guard let row = rows.first(where: { $0.id == "created_at" }) else { return nil }
        if let value = row.value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
            return value
        }
        if let raw = Self.extractRawValue(from: row.line.text)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return raw
        }
        return nil
    }

    var createdAt: Date? {
        guard let raw = createdAtString else { return nil }
        return Self.parseCreatedAt(raw)
    }

    func settingCreatedAt(_ date: Date?) throws -> String {
        let existingKey = rows.first(where: { $0.id == "created_at" })?.key
        let formatted = date.map { Self.formatCreatedAtISO($0) }
        return try changingRawScalarProperty(key: existingKey ?? "created_at", rawValue: formatted, replacingKey: existingKey)
    }

    static func parseCreatedAt(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        guard !trimmed.isEmpty else { return nil }
        let isoWithFractional = ISO8601DateFormatter()
        isoWithFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = isoWithFractional.date(from: trimmed) {
            return date
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: trimmed) {
            return date
        }
        if let isoDate = Self.extractCalendarISODate(from: trimmed) {
            return Self.parseISODate(isoDate)
        }
        return nil
    }

    static func formatCreatedAtISO(_ date: Date) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        iso.timeZone = TimeZone(secondsFromGMT: 0)
        return iso.string(from: date)
    }

    /// Frontmatter `due: YYYY-MM-DD` (supports both unquoted `2026-12-10` and quoted `"2026-12-10"`).
    var dueDateString: String? {
        guard let row = dueRow else { return nil }
        if let value = row.value, Self.isValidISODate(value) { return value }
        if let raw = Self.extractRawValue(from: row.line.text), Self.isValidISODate(raw) { return raw }
        return nil
    }

    var dueDate: Date? {
        dueDateString.flatMap { Self.parseISODate($0) }
    }

    var canEditDueDate: Bool {
        guard let row = dueRow else { return canEditProperties }
        return dueDateString != nil || row.value != nil
    }

    /// Frontmatter `date: YYYY-MM-DD` (whole-day calendar date; supports unquoted, quoted, or ISO timestamp prefix).
    var calendarDateString: String? {
        guard let row = dateRow else { return nil }
        if let value = row.value, let normalized = Self.extractCalendarISODate(from: value) { return normalized }
        if let raw = Self.extractRawValue(from: row.line.text), let normalized = Self.extractCalendarISODate(from: raw) { return normalized }
        return nil
    }

    var calendarDate: Date? {
        calendarDateString.flatMap { Self.parseISODate($0) }
    }

    var canEditCalendarDate: Bool {
        guard let row = dateRow else { return canEditProperties }
        return calendarDateString != nil || row.value != nil
    }

    func settingCalendarDate(_ isoDate: String?) throws -> String {
        if let isoDate {
            guard Self.isValidISODate(isoDate) else { throw EditError.unsupportedProperty }
        }
        return try changingRawScalarProperty(key: dateRow?.key ?? "date", rawValue: isoDate, replacingKey: dateRow?.key)
    }

    /// Frontmatter `date-range:` (inclusive date-only span or timed start/end range).
    var dateRange: WorkspaceDateRange? {
        guard let row = dateRangeRow else { return nil }
        if let value = row.value, let parsed = WorkspaceDateRange.parse(value) { return parsed }
        if let raw = Self.extractRawValue(from: row.line.text), let parsed = WorkspaceDateRange.parse(raw) { return parsed }
        return nil
    }

    var dateRangeString: String? {
        dateRange?.rawValue
    }

    var canEditDateRange: Bool {
        guard let row = dateRangeRow else { return canEditProperties }
        return dateRange != nil || row.value != nil
    }

    func settingDateRange(_ range: WorkspaceDateRange?, calendar: Calendar = .current) throws -> String {
        let formatted = range?.formattedYAML(calendar: calendar)
        return try changingRawScalarProperty(key: dateRangeRow?.key ?? "date-range", rawValue: formatted, replacingKey: dateRangeRow?.key)
    }

    func propertyValue(forKey key: String) -> String? {
        let target = Self.normalizedKey(key)
        return rows.first(where: { $0.id == target })?.value
    }

    func settingDueDate(_ isoDate: String?) throws -> String {
        if let isoDate {
            guard Self.isValidISODate(isoDate) else { throw EditError.unsupportedProperty }
        }
        return try changingRawScalarProperty(key: dueRow?.key ?? "due", rawValue: isoDate, replacingKey: dueRow?.key)
    }

    static func formatISODate(_ date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        guard let y = comps.year, let m = comps.month, let d = comps.day else { return "" }
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    static func formatISODateTime(_ date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        guard let y = comps.year, let m = comps.month, let d = comps.day,
              let h = comps.hour, let min = comps.minute else { return "" }
        return String(format: "%04d-%02d-%02d %02d:%02d", y, m, d, h, min)
    }

    static func extractCalendarISODate(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let unquoted: String
        if trimmed.count >= 2 && ((trimmed.first == "\"" && trimmed.last == "\"") || (trimmed.first == "'" && trimmed.last == "'")) {
            unquoted = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            unquoted = trimmed
        }
        if isValidISODate(unquoted) {
            return unquoted
        }
        guard unquoted.count > 10 else { return nil }
        let prefix = String(unquoted.prefix(10))
        let sepIndex = unquoted.index(unquoted.startIndex, offsetBy: 10)
        let sep = unquoted[sepIndex]
        guard (sep == "T" || sep == "t" || sep == " "), isValidISODate(prefix) else { return nil }
        return prefix
    }

    static func parseISODate(_ string: String, calendar: Calendar = .current) -> Date? {
        guard isValidISODate(string) else { return nil }
        let parts = string.split(separator: "-")
        guard parts.count == 3,
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]) else { return nil }
        var comps = DateComponents()
        comps.calendar = calendar
        comps.year = y
        comps.month = m
        comps.day = d
        guard let date = calendar.date(from: comps) else { return nil }
        let verify = calendar.dateComponents([.year, .month, .day], from: date)
        guard verify.year == y, verify.month == m, verify.day == d else { return nil }
        return date
    }

    static func isValidISODate(_ string: String) -> Bool {
        let trimmed = string.trimmingCharacters(in: .whitespaces)
        guard trimmed.count == 10 else { return false }
        let chars = Array(trimmed)
        guard chars[4] == "-", chars[7] == "-" else { return false }
        let yStr = String(chars[0..<4]), mStr = String(chars[5..<7]), dStr = String(chars[8..<10])
        guard let y = Int(yStr), let m = Int(mStr), let d = Int(dStr),
              (1900...2200).contains(y), (1...12).contains(m), (1...31).contains(d) else { return false }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        var comps = DateComponents(year: y, month: m, day: d)
        comps.calendar = cal
        guard let date = cal.date(from: comps) else { return false }
        let check = cal.dateComponents([.year, .month, .day], from: date)
        return check.year == y && check.month == m && check.day == d
    }

    func canEditPerson(_ field: PersonField) -> Bool {
        guard let row = personRow(field) else { return canEditProperties }
        return row.value != nil
    }

    func replacingBody(with body: String) -> String {
        guard case .editable(let frontmatter) = header else { return body }
        return frontmatter.document(with: body)
    }

    func settingProperty(key: String, value: String, renaming oldKey: String? = nil) throws -> String {
        guard Self.isValidKey(key) else { throw EditError.invalidKey }
        if BuiltInField.isDueKey(key), oldKey == nil, Self.isValidISODate(value) {
            return try settingDueDate(value)
        }
        if BuiltInField.isDateKey(key), oldKey == nil, let iso = Self.extractCalendarISODate(from: value) {
            return try settingCalendarDate(iso)
        }
        if BuiltInField.isDateRangeKey(key), oldKey == nil, let range = WorkspaceDateRange.parse(value) {
            return try settingDateRange(range)
        }
        guard !BuiltInField.isReserved(key), oldKey.map(BuiltInField.isReserved) != true else {
            throw EditError.reservedKey
        }
        return try changingProperty(key: key, value: value, replacingKey: oldKey)
    }

    func removingProperty(key: String) throws -> String {
        guard !BuiltInField.isReserved(key) else { throw EditError.reservedKey }
        return try changingProperty(key: key, value: nil, replacingKey: key)
    }

    func settingPerson(_ field: PersonField, reference: String?) throws -> String {
        try changingProperty(key: field.rawValue, value: reference, replacingKey: personRow(field)?.key)
    }

    /// Detects a completed `Key: value` line typed in the top property zone immediately below `# Title`
    /// (for example `Role: civil engineer\n` on a Contact) and promotes it into YAML frontmatter,
    /// returning the updated full document source and promoted key.
    func promotingLeadingInlineProperty(
        in newBody: String,
        previousBody: String,
        isContact: Bool,
        roster: HouseholdRoster? = nil
    ) -> (source: String, key: String)? {
        guard canEditProperties else { return nil }
        // Only trigger when the user completes a line (newline added) so mid-word typing never jumps.
        let newNewlines = newBody.utf8.filter { $0 == UInt8(ascii: "\n") }.count
        let oldNewlines = previousBody.utf8.filter { $0 == UInt8(ascii: "\n") }.count
        guard newNewlines > oldNewlines else { return nil }

        let nsBody = newBody as NSString
        var offset = 0
        var lineIndex = 0
        var seenTitle = false

        while offset < nsBody.length {
            var lineEnd = 0
            var contentsEnd = 0
            nsBody.getLineStart(nil, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
            let hasLineBreak = lineEnd > contentsEnd
            let lineText = nsBody.substring(with: NSRange(location: offset, length: max(0, contentsEnd - offset)))
            let trimmed = lineText.trimmingCharacters(in: .whitespaces)

            if lineIndex == 0 && (trimmed.hasPrefix("#") || Self.isPlainLeadingTitleLine(lineText)) {
                seenTitle = true
                offset = lineEnd
                lineIndex += 1
                continue
            }

            if trimmed.isEmpty {
                offset = lineEnd
                lineIndex += 1
                continue
            }

            // Inspect only the first non-empty line in the leading property zone.
            guard hasLineBreak else { return nil }
            guard let parsed = Self.parseInlinePropertyCandidate(lineText, isContact: isContact, allowOnlyAfterTitle: !seenTitle) else {
                return nil
            }

            let strippedBody = nsBody.replacingCharacters(in: NSRange(location: offset, length: lineEnd - offset), with: "")
            let updatedDoc = NoteDocument(replacingBody(with: strippedBody))
            let normalized = Self.normalizedKey(parsed.key)

            if BuiltInField.isDueKey(parsed.key) {
                guard let iso = Self.parseFlexibleISODate(from: parsed.value),
                      let result = try? updatedDoc.settingDueDate(iso) else { return nil }
                return (result, "due")
            }
            if BuiltInField.isDateKey(parsed.key) {
                guard let iso = Self.parseFlexibleISODate(from: parsed.value),
                      let result = try? updatedDoc.settingCalendarDate(iso) else { return nil }
                return (result, "date")
            }
            if BuiltInField.isDateRangeKey(parsed.key) {
                guard let range = WorkspaceDateRange.parse(parsed.value),
                      let result = try? updatedDoc.settingDateRange(range) else { return nil }
                return (result, "date-range")
            }
            if PersonField.contains(key: parsed.key) {
                let field: PersonField = normalized == Self.normalizedKey(PersonField.createdBy.rawValue) ? .createdBy : .assignedTo
                guard let reference = Self.resolvePersonReference(parsed.value, roster: roster),
                      let result = try? updatedDoc.settingPerson(field, reference: reference) else { return nil }
                return (result, field.rawValue)
            }
            guard !BuiltInField.isReserved(parsed.key) else { return nil }
            let existingKey = updatedDoc.customProperties.first(where: { $0.id == normalized })?.key
            guard let result = try? updatedDoc.settingProperty(
                key: existingKey ?? parsed.key,
                value: parsed.value,
                renaming: existingKey
            ) else { return nil }
            return (result, existingKey ?? parsed.key)
        }

        return nil
    }

    private static let proseInlinePrefixes: Set<String> = [
        "note", "fyi", "nb", "ps", "todo"
    ]

    private static let inlinePropertyLineRegex = try! NSRegularExpression(
        pattern: #"^[ \t]*([\p{L}][\p{L}\p{N}_ -]{0,28})[ \t]*:[ \t]+(.+?)[ \t]*$"#
    )

    private static func isPlainLeadingTitleLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasPrefix("-") || trimmed.hasPrefix("*") || trimmed.hasPrefix("+")
            || trimmed.hasPrefix(">") || trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
            return false
        }
        let ns = line as NSString
        if inlinePropertyLineRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) != nil {
            return false
        }
        return true
    }

    private static func parseFlexibleISODate(from raw: String) -> String? {
        if let iso = extractCalendarISODate(from: raw) {
            return iso
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(whereSeparator: { $0 == "/" || $0 == "." })
        if parts.count == 3,
           let first = Int(parts[0]),
           let second = Int(parts[1]),
           let third = Int(parts[2]),
           (1900...2200).contains(third) {
            let day: Int
            let month: Int
            if first > 12 {
                day = first
                month = second
            } else if second > 12 {
                month = first
                day = second
            } else {
                // Match current locale order when ambiguous, falling back to DD/MM/YYYY.
                let format = DateFormatter.dateFormat(fromTemplate: "yMd", options: 0, locale: .current) ?? "dd/MM/yyyy"
                let monthFirst = (format.firstIndex(of: "M") ?? format.endIndex) < (format.firstIndex(of: "d") ?? format.endIndex)
                month = monthFirst ? first : second
                day = monthFirst ? second : first
            }
            let candidate = String(format: "%04d-%02d-%02d", third, month, day)
            if isValidISODate(candidate) {
                return candidate
            }
        }
        return nil
    }

    private static func parseInlinePropertyCandidate(
        _ line: String,
        isContact: Bool,
        allowOnlyAfterTitle: Bool
    ) -> (key: String, value: String)? {
        if allowOnlyAfterTitle && !isContact { return nil }
        let ns = line as NSString
        guard let match = inlinePropertyLineRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        let rawKey = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
        let rawValue = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
        guard !rawKey.isEmpty, !rawValue.isEmpty else { return nil }
        let wordCount = rawKey.split(whereSeparator: \.isWhitespace).count
        guard wordCount <= 3 else { return nil }
        let normalized = normalizedKey(rawKey)
        guard !proseInlinePrefixes.contains(normalized) else { return nil }
        let canonicalKey: String
        switch normalized {
        case "phone", "email", "role", "address", "company", "website", "url", "due", "date", "date-range":
            canonicalKey = normalized
        case "assigned to":
            canonicalKey = PersonField.assignedTo.rawValue
        case "created by":
            canonicalKey = PersonField.createdBy.rawValue
        default:
            canonicalKey = rawKey
        }
        return (canonicalKey, rawValue)
    }

    private static func resolvePersonReference(_ raw: String, roster: HouseholdRoster?) -> String? {
        guard let roster else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let exact = roster.member(for: trimmed) {
            return exact.reference(in: roster)
        }
        let lower = trimmed.lowercased()
        if let matched = roster.choices.first(where: {
            $0.name.lowercased() == lower || $0.choiceLabel(in: roster).lowercased() == lower
        }) {
            return matched.reference(in: roster)
        }
        return nil
    }

    private static func startsWithFence(_ text: String) -> Bool {
        text == "---" || text.utf8.starts(with: "---\n".utf8) || text.utf8.starts(with: "---\r\n".utf8)
    }

    private var rows: [Row] {
        if case .editable(let frontmatter) = header { return frontmatter.rows }
        return []
    }

    private func personValue(_ field: PersonField) -> String? {
        personRow(field)?.value
    }

    private func personRow(_ field: PersonField) -> Row? {
        rows.first { $0.id == Self.normalizedKey(field.rawValue) }
    }

    private var dueRow: Row? {
        rows.first { $0.id == "due" }
    }

    private var dateRow: Row? {
        rows.first { $0.id == "date" }
    }

    private var dateRangeRow: Row? {
        rows.first { $0.id == "date-range" }
    }

    private static func extractRawValue(from lineText: String) -> String? {
        guard let colon = lineText.firstIndex(of: ":") else { return nil }
        let tail = lineText[lineText.index(after: colon)...].trimmingCharacters(in: horizontalWhitespace)
        let comment = tail.range(of: #"[ \t]+#"#, options: .regularExpression)
        let value = String(tail[..<(comment?.lowerBound ?? tail.endIndex)]).trimmingCharacters(in: horizontalWhitespace)
        return value.isEmpty ? nil : value
    }

    private func changingRawScalarProperty(key: String, rawValue: String?, replacingKey: String?) throws -> String {
        var frontmatter: Frontmatter
        switch header {
        case .opaque: throw EditError.unavailable
        case .editable(let existing): frontmatter = existing
        case .absent:
            let fence = Line(text: "---", ending: "\n")
            frontmatter = Frontmatter(opening: fence, rows: [], closing: fence, trailingBlankLines: "")
        }

        let previousID = replacingKey.map(Self.normalizedKey)
        let index = previousID.flatMap { previous in frontmatter.rows.firstIndex { $0.id == previous } }
        if let index, let existing = frontmatter.rows[index].key {
            if BuiltInField.isDueKey(existing), dueDateString == nil, frontmatter.rows[index].value == nil {
                throw EditError.unsupportedProperty
            }
            if BuiltInField.isDateKey(existing), calendarDateString == nil, frontmatter.rows[index].value == nil {
                throw EditError.unsupportedProperty
            }
            if BuiltInField.isDateRangeKey(existing), dateRange == nil, frontmatter.rows[index].value == nil {
                throw EditError.unsupportedProperty
            }
        }

        if let rawValue {
            let old = index.map { frontmatter.rows[$0] }
            let text = "\(key): \(rawValue)"
            let row = Row(line: Line(text: text, ending: old?.line.ending ?? frontmatter.opening.ending),
                          key: key, value: nil)
            if let index { frontmatter.rows[index] = row }
            else { frontmatter.rows.append(row) }
        } else {
            guard let index else { return replacingBody(with: body) }
            frontmatter.rows.remove(at: index)
        }

        if frontmatter.rows.isEmpty && !Self.startsWithFence(body) { return body }
        return frontmatter.document(with: body)
    }

    private func changingProperty(key: String, value: String?, replacingKey: String?) throws -> String {
        var frontmatter: Frontmatter
        switch header {
        case .opaque: throw EditError.unavailable
        case .editable(let existing): frontmatter = existing
        case .absent:
            let fence = Line(text: "---", ending: "\n")
            frontmatter = Frontmatter(opening: fence, rows: [], closing: fence, trailingBlankLines: "")
        }

        let id = Self.normalizedKey(key)
        let previousID = replacingKey.map(Self.normalizedKey)
        let index = previousID.flatMap { previous in frontmatter.rows.firstIndex { $0.id == previous } }
        if previousID != nil && index == nil { throw EditError.missingProperty }
        if let index, frontmatter.rows[index].value == nil { throw EditError.unsupportedProperty }
        if id != previousID && frontmatter.rows.contains(where: { $0.id == id }) {
            throw EditError.duplicateKey
        }

        if let value {
            let old = index.map { frontmatter.rows[$0] }
            if old?.key == key && old?.value == value { return frontmatter.document(with: body) }
            let text = try Self.quoted(key) + ": " + Self.quoted(value)
            let row = Row(line: Line(text: text, ending: old?.line.ending ?? frontmatter.opening.ending),
                          key: key, value: value)
            if let index { frontmatter.rows[index] = row }
            else { frontmatter.rows.append(row) }
        } else {
            guard let index else { return replacingBody(with: body) }
            frontmatter.rows.remove(at: index)
        }

        // An empty outer block keeps a delimiter at the start of the body visible as text.
        if frontmatter.rows.isEmpty && !Self.startsWithFence(body) { return body }
        return frontmatter.document(with: body)
    }

    private static let horizontalWhitespace = CharacterSet(charactersIn: " \t")
    private static let keyWhitespace = CharacterSet.whitespacesAndNewlines
        .subtracting(CharacterSet(charactersIn: "\u{0085}\u{200B}"))
        .union(CharacterSet(charactersIn: "\u{FEFF}"))
    private static let invalidKeyCharacters = CharacterSet.newlines
        .union(CharacterSet(charactersIn: "\0"))
    private static let rowPattern = try! NSRegularExpression(
        pattern: #"\A("(?:[^"\\\u0000-\u001f]|\\.)*"[ \t]*|[\p{L}\p{M}\p{N}_][\p{L}\p{M}\p{N}_ .-]*):(?:[ \t]+([^\r\n]*))?\z"#
    )
    private static let quotedValuePattern = try! NSRegularExpression(
        pattern: #"\A("(?:[^"\\]|\\.)*")(?:[ \t]+#[^\r\n]*)?\z"#
    )
    private static let singleQuotedValuePattern = try! NSRegularExpression(
        pattern: #"\A'(?:[^']|'')*'(?:[ \t]+#[^\r\n]*)?\z"#
    )
    private static let typedValuePattern = try! NSRegularExpression(
        pattern: #"\A(?:null|~|true|false|yes|no|on|off|[-+]?(?:[0-9][0-9_]*(?:\.[0-9_]*)?|\.[0-9_]+)(?:e[-+]?[0-9_]+)?|[-+]?0[xob][a-f0-9_]+|[-+]?\.(?:inf|nan)|\d{4}-\d\d?-\d\d?(?:[Tt ].*)?)\z"#,
        options: .caseInsensitive
    )

    static func normalizedKey(_ key: String) -> String {
        key.precomposedStringWithCanonicalMapping.trimmingCharacters(in: keyWhitespace).lowercased()
    }

    static func isValidKey(_ key: String) -> Bool {
        !normalizedKey(key).isEmpty && key.rangeOfCharacter(from: invalidKeyCharacters) == nil
    }

    private static func parseRow(_ line: Line) -> Row? {
        guard !line.text.utf8.contains(0), !line.text.utf8.contains(UInt8(ascii: "\r")) else { return nil }
        let content = line.text.trimmingCharacters(in: horizontalWhitespace)
        if content.isEmpty || content.hasPrefix("#") { return Row(line: line, key: nil, value: nil) }

        let source = line.text as NSString
        guard let match = rowPattern.firstMatch(in: line.text, range: NSRange(location: 0, length: source.length)) else {
            return nil
        }

        let rawKey = source.substring(with: match.range(at: 1)).trimmingCharacters(in: horizontalWhitespace)
        let key = rawKey.first == "\"" ? decodedString(rawKey) : rawKey
        guard let key, isValidKey(key) else { return nil }
        let valueRange = match.range(at: 2)
        let rawValue = valueRange.location == NSNotFound ? "" : source.substring(with: valueRange)
        let value = rawValue.trimmingCharacters(in: horizontalWhitespace)
        guard isCompleteValue(value) else { return nil }
        return Row(line: line, key: key, value: parseValue(value))
    }

    // A row that might continue onto another line makes the whole block unsafe to edit.
    private static func isCompleteValue(_ value: String) -> Bool {
        let range = NSRange(value.startIndex..., in: value)
        switch value.first {
        case "\"": return quotedValuePattern.firstMatch(in: value, range: range) != nil
        case "'": return singleQuotedValuePattern.firstMatch(in: value, range: range) != nil
        case "[", "{": return isCompleteCollection(value)
        default: return true
        }
    }

    private static func isCompleteCollection(_ value: String) -> Bool {
        let bytes = value.utf8
        var expectedClosings: [UInt8] = []
        var quote: UInt8?
        var escaped = false
        var previous: UInt8?
        for index in bytes.indices {
            let byte = bytes[index]
            defer { previous = byte }
            if let delimiter = quote {
                if escaped { escaped = false }
                else if delimiter == UInt8(ascii: "\"") && byte == UInt8(ascii: "\\") { escaped = true }
                else if byte == delimiter { quote = nil }
                continue
            }
            switch byte {
            case UInt8(ascii: "["), UInt8(ascii: "{"):
                expectedClosings.append(byte == UInt8(ascii: "[") ? UInt8(ascii: "]") : UInt8(ascii: "}"))
            case UInt8(ascii: "]"), UInt8(ascii: "}"):
                guard expectedClosings.popLast() == byte else { return false }
                if expectedClosings.isEmpty {
                    let remainder = String(decoding: bytes.suffix(from: bytes.index(after: index)), as: UTF8.self)
                    let suffix = remainder.trimmingCharacters(in: horizontalWhitespace)
                    return suffix.isEmpty || (suffix.hasPrefix("#") && remainder != suffix)
                }
            case UInt8(ascii: "\""), UInt8(ascii: "'"):
                quote = byte
            case UInt8(ascii: "#") where previous.map({ " \t,[{".utf8.contains($0) }) == true:
                return false
            default: break
            }
        }
        return false
    }

    private static func parseValue(_ value: String) -> String? {
        if value.first == "\"" {
            let text = value as NSString
            guard let match = quotedValuePattern.firstMatch(in: value, range: NSRange(location: 0, length: text.length)) else {
                return nil
            }
            return decodedString(text.substring(with: match.range(at: 1)))
        }

        let comment = value.range(of: #"[ \t]+#"#, options: .regularExpression)
        let plain = String(value[..<(comment?.lowerBound ?? value.endIndex)])
            .trimmingCharacters(in: horizontalWhitespace)
        guard let first = plain.first, !"!&*#|>'\"%@`[]{},".contains(first),
              plain.range(of: #"^[-?:](?:[ \t]|$)|:(?:[ \t]|$)"#, options: .regularExpression) == nil,
              typedValuePattern.firstMatch(in: plain, range: NSRange(plain.startIndex..., in: plain)) == nil
        else { return nil }
        return plain
    }

    private static func decodedString(_ text: String) -> String? {
        try? JSONDecoder().decode(String.self, from: Data(text.utf8))
    }

    private static func quoted(_ text: String) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return String(decoding: try encoder.encode(text), as: UTF8.self)
    }
}
