import Foundation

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

        static func isReserved(_ key: String) -> Bool {
            PersonField.contains(key: key) || ["due", "icon", "pinned", "lock"].contains(NoteDocument.normalizedKey(key))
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
            case .unavailable: return "This note’s frontmatter can’t be safely edited here."
            case .invalidKey: return "Enter a property key on a single line."
            case .reservedKey: return "Choose a key that isn’t used by a built-in property."
            case .duplicateKey: return "A property with that key already exists."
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
        var prefix: String { opening.source + rows.map(\.line.source).joined() + closing.source }

        func document(with body: String) -> String {
            let separator = closing.ending.isEmpty && !body.isEmpty ? opening.ending : ""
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
                body = String(decoding: bytes, as: UTF8.self)
                header = .editable(Frontmatter(opening: opening, rows: rows, closing: line))
                return
            }
            guard let row = Self.parseRow(line) else { break }
            if let id = row.id, !keys.insert(id).inserted { break }
            rows.append(row)
        }

        body = source
        header = .opaque
    }

    var bodyOffset: Int {
        guard case .editable(let frontmatter) = header else { return 0 }
        return frontmatter.prefix.utf16.count
    }

    var canEditProperties: Bool {
        if case .opaque = header { return false }
        return true
    }

    var customProperties: [Property] {
        rows.compactMap { row in
            guard let key = row.key, let value = row.value, !BuiltInField.isReserved(key) else { return nil }
            return Property(key: key, value: value)
        }
    }

    var hasUnsupportedProperties: Bool {
        rows.contains { row in
            row.key != nil && row.value == nil && row.id != "due" && row.id != "pinned" && row.id != "lock"
        }
    }

    var createdBy: String? { personValue(.createdBy) }
    var assignedTo: String? { personValue(.assignedTo) }

    var icon: String? {
        guard let value = propertyValue(forKey: "icon"), Self.isEmoji(value) else { return nil }
        return value
    }

    var isPinned: Bool {
        guard let row = rows.first(where: { $0.id == "pinned" }) else { return false }
        return (row.value ?? Self.extractRawValue(from: row.line.text))?.lowercased() == "true"
    }

    var isLocked: Bool {
        guard let row = rows.first(where: { $0.id == "lock" }) else { return false }
        return (row.value ?? Self.extractRawValue(from: row.line.text))?.lowercased() == "true"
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

    func settingPinned(_ pinned: Bool) throws -> String {
        let previous = rows.first { $0.id == "pinned" }?.key
        return try changingRawScalarProperty(key: previous ?? "pinned", rawValue: pinned ? "true" : nil,
                                             replacingKey: previous)
    }

    func settingLocked(_ locked: Bool) throws -> String {
        let previous = rows.first { $0.id == "lock" }?.key
        return try changingRawScalarProperty(key: previous ?? "lock", rawValue: locked ? "true" : "false",
                                             replacingKey: previous)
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

            if lineIndex == 0 && trimmed.hasPrefix("#") {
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
                guard Self.isValidISODate(parsed.value),
                      let result = try? updatedDoc.settingDueDate(parsed.value) else { return nil }
                return (result, "due")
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

    private static let contactInlinePropertyKeys: Set<String> = [
        "role", "phone", "mobile", "tel", "telephone", "email", "mail",
        "address", "location", "city", "company", "organization", "org",
        "website", "url", "birthday", "nickname", "specialty", "trade",
        "profession", "job", "iban", "vat", "afm", "tax id", "whatsapp",
        "viber", "instagram", "linkedin", "handle", "rate", "price",
        "relation", "relationship", "referred by", "source", "status",
        "category", "due", "assigned to", "created by"
    ]

    private static let noteInlinePropertyKeys: Set<String> = [
        "due", "assigned to", "created by", "status", "role", "phone",
        "email", "address", "company", "website"
    ]

    private static let inlinePropertyLineRegex = try! NSRegularExpression(
        pattern: #"^[ \t]*([A-Za-z][A-Za-z0-9 _-]{0,24})[ \t]*:[ \t]+(.+?)[ \t]*$"#
    )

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
        let normalized = normalizedKey(rawKey)
        let allowed = isContact ? contactInlinePropertyKeys : noteInlinePropertyKeys
        guard allowed.contains(normalized) else { return nil }
        let canonicalKey: String
        switch normalized {
        case "phone", "email", "role", "address", "company", "website", "url", "due":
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
            frontmatter = Frontmatter(opening: fence, rows: [], closing: fence)
        }

        let previousID = replacingKey.map(Self.normalizedKey)
        let index = previousID.flatMap { previous in frontmatter.rows.firstIndex { $0.id == previous } }
        if let index, let existing = frontmatter.rows[index].key, BuiltInField.isDueKey(existing),
           dueDateString == nil, frontmatter.rows[index].value == nil {
            throw EditError.unsupportedProperty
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
            frontmatter = Frontmatter(opening: fence, rows: [], closing: fence)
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

    private static func normalizedKey(_ key: String) -> String {
        key.precomposedStringWithCanonicalMapping.trimmingCharacters(in: keyWhitespace).lowercased()
    }

    private static func isValidKey(_ key: String) -> Bool {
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
