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

    enum EditError: LocalizedError {
        case unavailable
        case invalidKey
        case reservedKey
        case duplicateKey
        case missingProperty
        case unsupportedProperty

        var errorDescription: String? {
            switch self {
            case .unavailable: return "This note’s frontmatter can’t be safely edited here."
            case .invalidKey: return "Enter a property key on a single line."
            case .reservedKey: return "Choose a key other than Created by or Assigned to."
            case .duplicateKey: return "A property with that key already exists."
            case .missingProperty: return "This property changed. Reopen it to try again."
            case .unsupportedProperty: return "This property’s value can’t be edited here."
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
            guard let key = row.key, let value = row.value, !PersonField.contains(key: key) else { return nil }
            return Property(key: key, value: value)
        }
    }

    var hasUnsupportedProperties: Bool {
        rows.contains { $0.key != nil && $0.value == nil }
    }

    var createdBy: String? { personValue(.createdBy) }
    var assignedTo: String? { personValue(.assignedTo) }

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
        guard !PersonField.contains(key: key), oldKey.map(PersonField.contains(key:)) != true else {
            throw EditError.reservedKey
        }
        return try changingProperty(key: key, value: value, replacingKey: oldKey)
    }

    func removingProperty(key: String) throws -> String {
        guard !PersonField.contains(key: key) else { throw EditError.reservedKey }
        return try changingProperty(key: key, value: nil, replacingKey: key)
    }

    func settingPerson(_ field: PersonField, reference: String?) throws -> String {
        try changingProperty(key: field.rawValue, value: reference, replacingKey: personRow(field)?.key)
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
