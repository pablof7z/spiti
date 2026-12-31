import Foundation
import NotesPeer

public struct WorkspaceDateRange: Equatable, Hashable {
    public let start: Date
    public let end: Date
    public let hasTime: Bool
    public let rawValue: String

    public init(start: Date, end: Date, hasTime: Bool, rawValue: String? = nil, calendar: Calendar = .current) {
        self.start = start
        self.end = end
        self.hasTime = hasTime
        if let rawValue {
            self.rawValue = rawValue
        } else {
            self.rawValue = Self.formatYAML(start: start, end: end, hasTime: hasTime, calendar: calendar)
        }
    }

    public func formattedYAML(calendar: Calendar = .current) -> String {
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

    public static func parse(_ raw: String, calendar: Calendar = .current) -> WorkspaceDateRange? {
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

public struct NoteDocument {
    public typealias DocumentKind = NotesPeer.DocumentKind

    public struct Property: Identifiable, Equatable, Sendable {
        public let key: String
        public let value: String
        public var id: String { NoteDocument.normalizedKey(key) }

        public init(
            key: String,
            value: String
        ) {
            self.key = key
            self.value = value
        }
    }

    public enum EditError: LocalizedError {
        case unavailable
        case invalidKey
        case reservedKey
        case duplicateKey
        case missingProperty
        case unsupportedProperty
        case invalidIcon
        case templateVariablesChanged

        public var errorDescription: String? {
            switch self {
            case .unavailable: return "This note’s properties can’t be edited."
            case .invalidKey: return "Enter a property name on one line."
            case .reservedKey: return "Choose another name. This one is reserved."
            case .duplicateKey: return "A property with that name already exists."
            case .missingProperty: return "This property changed. Reopen it to try again."
            case .unsupportedProperty: return "This property’s value can’t be edited here."
            case .invalidIcon: return "Enter a single emoji."
            case .templateVariablesChanged: return "The variables changed. Reopen the editor to see the latest list."
            }
        }
    }

    private struct Row {
        let key: String?
        let value: String?
        let searchableValue: String?
        let authoredScalar: EditorAuthoredScalar?

        var id: String? { key.map(NoteDocument.normalizedKey) }
    }

    private enum Header {
        case absent(EditorFrontmatterHeader?)
        case opaque
        case parsed(EditorFrontmatterHeader, rows: [Row], editable: Bool)
    }

    public let body: String
    public let templateSource: NoteTemplateSource?
    public let documentKind: DocumentKind
    public let isArchived: Bool
    private let propertyTexts: [String: String]
    private let header: Header
    private let source: String

    public init(_ source: String) {
        self.source = source
        let projection = editorFrontmatter(markdown: source)
        switch projection {
        case let .parsed(frontmatter, body, rawKind, archived, properties, editable, template):
            self.body = body
            templateSource = template
            documentKind = rawKind ?? .note
            isArchived = archived
            propertyTexts = Dictionary(uniqueKeysWithValues: properties.compactMap { property in
                property.text.map { (Self.normalizedKey(property.key), $0) }
            })
            let rows = properties.map {
                Row(key: $0.key, value: $0.value, searchableValue: $0.searchableValue, authoredScalar: $0.authoredScalar)
            }
            header = .parsed(frontmatter, rows: rows, editable: editable)
        case let .absent(preamble, body):
            self.body = body
            templateSource = nil
            documentKind = .note
            isArchived = false
            propertyTexts = [:]
            header = .absent(preamble)
        case .opaque:
            body = source
            templateSource = nil
            documentKind = .note
            isArchived = false
            propertyTexts = [:]
            header = .opaque
        }
    }

    public var linkedDescriptions: (short: String?, long: String?) {
        func text(for key: String) -> String? {
            guard let value = propertyTexts[Self.normalizedKey(key)], !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return value
        }
        return (text(for: "short-description"), text(for: "description"))
    }

    public var propertiesSource: String {
        switch header {
        case .absent: return ""
        case .parsed(let frontmatter, _, _): return frontmatter.displaySource()
        case .opaque: return body
        }
    }

    public var bodyOffset: Int {
        bodyEnvelope.map { Int($0.bodyOffsetUtf16()) } ?? 0
    }

    private var bodyEnvelope: EditorFrontmatterHeader? {
        switch header {
        case .absent(let preamble): return preamble
        case .parsed(let frontmatter, _, _): return frontmatter
        case .opaque: return nil
        }
    }

    public var canEditProperties: Bool {
        switch header {
        case .absent: return true
        case .parsed(_, _, let editable): return editable
        case .opaque: return false
        }
    }

    public var canEditStructuredProperties: Bool {
        switch header {
        case .absent: return true
        case .parsed(let frontmatter, _, _): return frontmatter.canEditStructuredProperties()
        case .opaque: return false
        }
    }

    public var hasDisplayableProperties: Bool {
        !userProperties.isEmpty || isArchived
    }

    /// All editable user frontmatter properties in document order (everything except mechanical/system keys).
    public var userProperties: [Property] {
        rows.compactMap { row in
            guard let key = row.key, let value = row.value, !isReservedUserPropertyKey(key) else { return nil }
            return Property(key: key, value: value)
        }
    }

    public struct AuthoredProperty: Equatable, Sendable {
        public let key: String
        public let scalar: EditorAuthoredScalar

        public var id: String { NoteDocument.normalizedKey(key) }
        public var value: String { scalar.value }
        public var type: PropertyType { PropertyType(ffi: scalar.propertyType) }

        public init(
            key: String,
            scalar: EditorAuthoredScalar
        ) {
            self.key = key
            self.scalar = scalar
        }
    }

    /// Authored scalars, including values whose source cannot be edited in one inspector row.
    public var authoredUserProperties: [AuthoredProperty] {
        rows.compactMap { row in
            guard let key = row.key, let scalar = row.authoredScalar,
                  !isReservedUserPropertyKey(key) else { return nil }
            return AuthoredProperty(key: key, scalar: scalar)
        }
    }

    public func isReservedUserPropertyKey(_ key: String) -> Bool {
        PropertySchema.isSystemKey(key) || reservesTemplateVariablesKey(kind: documentKind, key: key)
    }

    /// All scalar frontmatter properties normalized for structured search/filtering.
    public var searchableScalarProperties: [(key: String, value: String)] {
        rows.compactMap { row in
            guard let key = row.key, let value = row.searchableValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { return nil }
            return (key, value)
        }
    }

    public var hasUnsupportedProperties: Bool {
        rows.contains { row in
            guard let key = row.key, row.value == nil else { return false }
            return !isReservedUserPropertyKey(key)
        }
    }

    /// Returns all user properties parsed according to `registry` (falling back to syntax-only inference).
    public func typedProperties(
        registry: PropertyRegistry,
        calendar: Calendar = .current
    ) -> [(property: Property, type: PropertyType, parsed: ParsedPropertyValue)] {
        userProperties.map { prop in
            let ty = registry.resolvedType(forKey: prop.key, sampleRawValue: prop.value)
            let parsed = PropertySchema.parseValue(prop.value, as: ty, calendar: calendar)
            return (prop, ty, parsed)
        }
    }

    public var icon: String? {
        guard let value = rawIconProperty,
              Self.isEmoji(value) || WorkspacePath.attachmentKind(for: value) == .image else {
            return nil
        }
        return value
    }

    public var rawIconProperty: String? {
        guard let value = rows.first(where: { $0.id == "icon" })?.searchableValue else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public var isPinned: Bool { propertyValue(forKey: "pinned")?.lowercased() == "true" }

    public var noteType: String? {
        let type = propertyValue(forKey: "type")?.trimmingCharacters(in: .whitespacesAndNewlines)
        return type?.isEmpty == false ? type : nil
    }

    public var isContact: Bool {
        documentKind == .contact
    }

    public var isView: Bool {
        documentKind == .view
    }

    public var isTemplate: Bool {
        documentKind == .template
    }

    public func writeAuthoredTemplateVariables(_ variables: [TemplateVariableDefinition]) throws -> String {
        guard let updated = writeTemplateVariables(markdown: source, variables: variables) else {
            throw EditError.unavailable
        }
        return updated
    }

    public func settingType(_ type: String?) throws -> String {
        let trimmed = type?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawValue = (trimmed?.isEmpty == false) ? trimmed : nil
        let previous = rows.first { $0.id == "type" }?.key
        return try changingProperty(key: previous ?? "type", value: rawValue, propertyType: .string, replacingKey: previous)
    }

    public static func isEmoji(_ value: String) -> Bool {
        value.count == 1 && value.unicodeScalars.contains {
            $0.properties.isEmojiPresentation || $0 == "\u{FE0F}" || $0 == "\u{20E3}"
        } && value.unicodeScalars.first?.properties.isEmoji == true
    }

    public func settingIcon(_ icon: String?) throws -> String {
        if let icon, !Self.isEmoji(icon) { throw EditError.invalidIcon }
        let previous = rows.first { $0.id == "icon" }?.key
        return try changingProperty(key: previous ?? "icon", value: icon, replacingKey: previous)
    }

    public func settingRawIconProperty(_ icon: String?) throws -> String {
        let trimmed = icon?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (trimmed?.isEmpty == false) ? trimmed : nil
        let previous = rows.first { $0.id == "icon" }?.key
        return try changingProperty(key: previous ?? "icon", value: value, replacingKey: previous)
    }

    public func settingPinned(_ pinned: Bool) throws -> String {
        let previous = rows.first { $0.id == "pinned" }?.key
        return try writingScalarProperty(key: previous ?? "pinned", value: pinned ? "true" : nil,
                                         propertyType: .boolean, replacingKey: previous, allowsStructuredReplacement: true)
    }

    public func settingArchived(_ archived: Bool) throws -> String {
        let previous = rows.first { $0.id == "archived" }?.key
        return try writingScalarProperty(key: previous ?? "archived", value: archived ? "true" : nil,
                                         propertyType: .boolean, replacingKey: previous, allowsStructuredReplacement: true)
    }

    private static let flexibleDateLock = NSLock()
    private static let isoWithFractionalFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()

    /// Parses an ISO-8601 timestamp (with or without fractional seconds) or `YYYY-MM-DD` date string.
    public static func parseFlexibleDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        guard !trimmed.isEmpty else { return nil }
        if let date = flexibleDateLock.withLock({ isoWithFractionalFormatter.date(from: trimmed) ?? isoFormatter.date(from: trimmed) }) {
            return date
        }
        if let isoDate = Self.extractCalendarISODate(from: trimmed) {
            return Self.parseISODate(isoDate)
        }
        return nil
    }

    public func propertyValue(forKey key: String) -> String? {
        let target = Self.normalizedKey(key)
        return rows.first(where: { $0.id == target })?.value
    }

    public func propertyKey(matching key: String) -> String? {
        let target = Self.normalizedKey(key)
        return rows.first(where: { $0.id == target })?.key
    }

    public static func formatISODate(_ date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        guard let y = comps.year, let m = comps.month, let d = comps.day else { return "" }
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    public static func formatISODateTime(_ date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        guard let y = comps.year, let m = comps.month, let d = comps.day,
              let h = comps.hour, let min = comps.minute else { return "" }
        return String(format: "%04d-%02d-%02d %02d:%02d", y, m, d, h, min)
    }

    public static func extractCalendarISODate(from raw: String) -> String? {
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

    public static func parseISODate(_ string: String, calendar: Calendar = .current) -> Date? {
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

    public static func isValidISODate(_ string: String) -> Bool {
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

    public func replacingBody(with body: String) -> String {
        bodyEnvelope?.replacingBody(body: body) ?? body
    }

    public func settingProperty(
        key: String,
        value: String?,
        propertyType: PropertyType? = nil,
        renaming oldKey: String? = nil
    ) throws -> String {
        guard Self.isValidKey(key) else { throw EditError.invalidKey }
        guard !isReservedUserPropertyKey(key), oldKey.map(isReservedUserPropertyKey) != true else {
            throw EditError.reservedKey
        }
        guard let value else {
            return try changingProperty(key: key, value: nil, propertyType: propertyType, replacingKey: oldKey ?? key)
        }
        let effectiveType = propertyType ?? PropertySchema.inferType(fromRawValue: value)
        return try changingProperty(key: key, value: value, propertyType: effectiveType, replacingKey: oldKey)
    }

    public static func propertyInputContext(registry: PropertyRegistry, roster: HouseholdRoster?) -> PropertyInputContext {
        PropertyInputContext(
            registry: registry.wireMap, members: roster?.memberPropertyChoices ?? [],
            knownMemberReferences: roster.map { household in
                household.members.map { $0.reference(in: household) }
            } ?? [],
            monthFirst: monthFirstInLocalDates
        )
    }

    public func settingTypedProperty(
        key: String,
        value: String?,
        renaming oldKey: String?,
        registry: PropertyRegistry,
        roster: HouseholdRoster?
    ) throws -> String {
        guard Self.isValidKey(key) else { throw EditError.invalidKey }
        guard !isReservedUserPropertyKey(key), oldKey.map(isReservedUserPropertyKey) != true else {
            throw EditError.reservedKey
        }
        return try performPropertyEdit {
            try editorSetTypedFrontmatter(
                markdown: source, key: key, replacingKey: oldKey, value: value,
                context: Self.propertyInputContext(registry: registry, roster: roster)
            )
        }
    }

    public func removingProperty(key: String) throws -> String {
        guard !isReservedUserPropertyKey(key) else { throw EditError.reservedKey }
        return try changingProperty(key: key, value: nil, propertyType: nil, replacingKey: key)
    }

    /// Detects a completed `Key: value` line typed in the top property zone immediately below `# Title`
    /// (for example `Role: civil engineer\n` on a Contact) and promotes it into YAML frontmatter,
    /// returning the updated full document source and promoted key.
    public func promotingLeadingInlineProperty(
        in newBody: String,
        previousBody: String,
        isContact: Bool,
        roster: HouseholdRoster? = nil,
        registry: PropertyRegistry = .empty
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

            let existingKey = updatedDoc.userProperties.first(where: { $0.id == normalized })?.key
            let targetKey = existingKey ?? parsed.key
            guard let result = try? updatedDoc.settingTypedProperty(
                key: targetKey,
                value: parsed.value,
                renaming: existingKey,
                registry: registry,
                roster: roster
            ) else { return nil }
            return (result, targetKey)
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

    public static var monthFirstInLocalDates: Bool {
        let format = DateFormatter.dateFormat(fromTemplate: "yMd", options: 0, locale: .current) ?? "dd/MM/yyyy"
        return (format.firstIndex(of: "M") ?? format.endIndex) < (format.firstIndex(of: "d") ?? format.endIndex)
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
        return (rawKey, rawValue)
    }

    private var rows: [Row] {
        if case .parsed(_, let rows, _) = header { return rows }
        return []
    }

    private func writingScalarProperty(
        key: String, value: String?, propertyType: PropertyType, replacingKey: String?,
        allowsStructuredReplacement: Bool = false
    ) throws -> String {
        try performPropertyEdit {
            try editorSetScalarFrontmatter(
                markdown: source, key: key, replacingKey: replacingKey, value: value,
                propertyType: propertyType.ffi, allowsStructuredReplacement: allowsStructuredReplacement
            )
        }
    }

    private func performPropertyEdit(_ edit: () throws -> String) throws -> String {
        do {
            return try edit()
        } catch EditorPropertyError.DuplicateKey {
            throw EditError.duplicateKey
        } catch EditorPropertyError.MissingProperty {
            throw EditError.missingProperty
        } catch EditorPropertyError.UnsupportedProperty {
            throw EditError.unsupportedProperty
        } catch EditorPropertyError.ReservedProperty {
            throw EditError.reservedKey
        } catch {
            throw EditError.unavailable
        }
    }

    private func changingProperty(
        key: String,
        value: String?,
        propertyType: PropertyType? = nil,
        replacingKey: String?
    ) throws -> String {
        let effectiveType = propertyType ?? value.map(PropertySchema.inferType(fromRawValue:)) ?? .string
        return try writingScalarProperty(key: key, value: value, propertyType: effectiveType, replacingKey: replacingKey)
    }

    public static func normalizedKey(_ key: String) -> String {
        PropertySchema.normalizeKey(key)
    }

    public static func isPluginComputedPropertyKey(_ rawKey: String) -> Bool {
        PropertySchema.isPluginComputedKey(rawKey)
    }

    public static func isNonWritableReservedPropertyKey(_ rawKey: String) -> Bool {
        PropertySchema.isSystemKey(rawKey)
    }

    public static func isValidKey(_ key: String) -> Bool {
        isValidFrontmatterKey(key: key)
    }
}

public extension NotesPeer.DocumentKind {
    private static let byToken = documentKindTokens()
    private static let tokens = Dictionary(uniqueKeysWithValues: byToken.map { (token, kind) in (kind, token) })
    static let excludedContentKinds = Set(excludedContentDocumentKinds())

    init?(rawValue: String) {
        guard let kind = Self.byToken[rawValue] else { return nil }
        self = kind
    }

    var rawValue: String { Self.tokens[self] ?? "" }
    var excludesFromContentViews: Bool { Self.excludedContentKinds.contains(self) }
}
