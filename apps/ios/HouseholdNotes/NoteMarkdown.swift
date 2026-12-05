import Foundation

struct MarkdownEdit {
    let range: NSRange
    let replacement: String
    let selection: NSRange
}

struct NoteMarkdown {
    enum ListKind: Equatable {
        case bullet
        case checklist(Bool)

        var prefix: String {
            switch self {
            case .bullet: return "- "
            case .checklist(let checked): return checked ? "- [x] " : "- [ ] "
            }
        }

        func matches(_ other: ListKind) -> Bool {
            switch (self, other) {
            case (.bullet, .bullet), (.checklist, .checklist): return true
            default: return false
            }
        }
    }

    struct ListItem {
        let marker: NSRange
        let prefix: NSRange
        let state: NSRange?
        let kind: ListKind
        let line: NSRange
        let label: String
    }

    struct MentionQuery: Equatable {
        let range: NSRange
        let text: String
    }

    let source: NSString
    let listItems: [ListItem]
    let boldSpans: [NSTextCheckingResult]
    let mentionSpans: [NSTextCheckingResult]

    private let literalRanges: [NSRange]

    private static let list = try! NSRegularExpression(
        pattern: #"(?m)^([ \t]{0,3})([-+*])([ \t]+)(?:\[([ xX])\]([ \t]+|$))?"#
    )
    private static let bold = try! NSRegularExpression(pattern: #"(?<![\\*])\*\*(?![\s*])((?:[^*\r\n]|\*(?!\*))+?)(?<!\s)\*\*(?!\*)"#)
    private static let mention = try! NSRegularExpression(
        pattern: #"\[(@[^\[\]\r\n]+)\]\(household-member:[0-9a-fA-F-]{36}\)"#
    )
    private static let query = try! NSRegularExpression(pattern: #"(?:^|[\s(\[{])(@([\p{L}\p{M}\p{N}_.’'\-]*))$"#)
    private static let inlineCode = try! NSRegularExpression(pattern: #"(`+)[^`\r\n]+\1"#)
    private static let fence = try! NSRegularExpression(pattern: #"^[ \t]{0,3}(`{3,}|~{3,})"#)

    init(_ text: String) {
        let source = text as NSString
        let all = NSRange(location: 0, length: source.length)
        let literalRanges = Self.findLiteralRanges(in: source)
        func isLiteral(_ range: NSRange) -> Bool {
            literalRanges.contains { NSIntersectionRange($0, range).length > 0 }
        }

        self.source = source
        self.literalRanges = literalRanges
        listItems = Self.list.matches(in: text, range: all).compactMap { match in
            guard !isLiteral(match.range) else { return nil }
            let bullet = match.range(at: 2)
            let prefix = NSRange(location: bullet.location, length: NSMaxRange(match.range) - bullet.location)
            let stateRange = match.range(at: 4)
            let state = stateRange.location == NSNotFound ? nil : stateRange
            let marker = state.map { NSRange(location: bullet.location, length: NSMaxRange($0) + 1 - bullet.location) } ?? bullet
            let kind = state.map { ListKind.checklist(source.substring(with: $0) != " ") } ?? .bullet
            var end = 0
            var contentsEnd = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: match.range)
            let line = NSRange(location: match.range.location, length: end - match.range.location)
            let content = NSRange(location: NSMaxRange(match.range), length: contentsEnd - NSMaxRange(match.range))
            return ListItem(marker: marker, prefix: prefix, state: state, kind: kind, line: line,
                            label: source.substring(with: content))
        }
        mentionSpans = Self.mention.matches(in: text, range: all).filter { !isLiteral($0.range) }
        let mentionRanges = mentionSpans.map(\.range)
        boldSpans = Self.bold.matches(in: text, range: all).filter { match in
            !isLiteral(match.range) && !mentionRanges.contains { NSIntersectionRange($0, match.range).length > 0 }
        }
    }

    func boldEdit(at selection: NSRange) -> MarkdownEdit? {
        guard contains(selection), !isLiteral(selection) else { return nil }
        if let match = boldSpans.first(where: { match in
            selection == match.range || selection == match.range(at: 1) ||
            selection.length == 0 && NSLocationInRange(selection.location, match.range(at: 1))
        }) {
            let content = match.range(at: 1)
            return MarkdownEdit(range: match.range, replacement: source.substring(with: content),
                                selection: NSRange(location: match.range.location, length: content.length))
        }
        let selected = source.substring(with: selection)
        let content = (selected as NSString).range(of: selected.trimmingCharacters(in: .whitespaces))
        guard selection.length == 0 || !selected.contains(where: \.isNewline) && content.length > 0 else { return nil }
        let range = selection.length == 0 ? selection : NSRange(location: selection.location + content.location, length: content.length)
        return MarkdownEdit(range: range, replacement: "**\(source.substring(with: range))**",
                            selection: NSRange(location: range.location + 2, length: range.length))
    }

    func listEdit(_ kind: ListKind, at selection: NSRange) -> MarkdownEdit? {
        guard contains(selection), !isLiteral(selection) else { return nil }
        let last = selection.length == 0 ? selection.location : NSMaxRange(selection) - 1
        let firstLine = source.lineRange(for: NSRange(location: selection.location, length: 0))
        let lastLine = source.lineRange(for: NSRange(location: last, length: 0))
        let range = NSUnionRange(firstLine, lastLine)
        if range.length == 0 {
            return MarkdownEdit(range: range, replacement: kind.prefix,
                                selection: NSRange(location: range.location + kind.prefix.utf16.count, length: 0))
        }
        var lines: [NSRange] = []
        var offset = range.location
        while offset < NSMaxRange(range) {
            let line = source.lineRange(for: NSRange(location: offset, length: 0))
            guard !isLiteral(line) else { return nil }
            lines.append(line)
            offset = NSMaxRange(line)
        }
        let items = Dictionary(uniqueKeysWithValues: listItems.map { ($0.line.location, $0) })
        let remove = lines.allSatisfy { items[$0.location]?.kind.matches(kind) == true }
        let replacement = NSMutableString(string: source.substring(with: range))
        var changes: [(NSRange, String)] = []
        for line in lines {
            if let item = items[line.location] {
                if remove || !item.kind.matches(kind) {
                    changes.append((item.prefix, remove ? "" : kind.prefix))
                }
            } else {
                let text = source.substring(with: line)
                let leading = text.prefix { $0 == " " || $0 == "\t" }.utf16.count
                changes.append((NSRange(location: line.location + min(leading, 3), length: 0), kind.prefix))
            }
        }
        for (prefix, value) in changes.reversed() {
            replacement.replaceCharacters(in: NSRange(location: prefix.location - range.location, length: prefix.length), with: value)
        }
        func map(_ position: Int) -> Int {
            var delta = 0
            for (prefix, value) in changes where position >= prefix.location {
                let length = value.utf16.count
                if position <= NSMaxRange(prefix) { return prefix.location + delta + length }
                delta += length - prefix.length
            }
            return position + delta
        }
        let start = map(selection.location)
        let end = map(NSMaxRange(selection))
        return MarkdownEdit(range: range, replacement: replacement as String,
                            selection: NSRange(location: start, length: max(0, end - start)))
    }

    func checklistEdit(marker: Int, selection: NSRange) -> MarkdownEdit? {
        guard let item = listItems.first(where: { $0.marker.location == marker }), let state = item.state,
              case .checklist(let checked) = item.kind else { return nil }
        return MarkdownEdit(range: state, replacement: checked ? " " : "x", selection: selection)
    }

    func mentionQuery(at selection: NSRange) -> MentionQuery? {
        guard contains(selection), selection.length == 0 else { return nil }
        let line = source.lineRange(for: selection)
        let prefix = NSRange(location: line.location, length: selection.location - line.location)
        let text = source.substring(with: prefix)
        guard let match = Self.query.firstMatch(in: text, range: NSRange(location: 0, length: prefix.length)) else { return nil }
        let token = match.range(at: 1)
        let range = NSRange(location: prefix.location + token.location, length: token.length)
        guard !isLiteral(range), !mentionSpans.contains(where: { NSIntersectionRange($0.range, range).length > 0 }) else { return nil }
        return MentionQuery(range: range, text: (text as NSString).substring(with: match.range(at: 2)))
    }

    private func contains(_ range: NSRange) -> Bool {
        range.location != NSNotFound && range.location <= source.length && range.length <= source.length - range.location
    }

    private func isLiteral(_ range: NSRange) -> Bool {
        literalRanges.contains {
            range.length == 0 ? NSLocationInRange(range.location, $0) : NSIntersectionRange($0, range).length > 0
        }
    }

    private static func findLiteralRanges(in source: NSString) -> [NSRange] {
        let document = source as String
        var ranges: [NSRange] = []
        var opening: (start: Int, marker: String)?
        var offset = 0
        while offset < source.length {
            let line = source.lineRange(for: NSRange(location: offset, length: 0))
            let text = source.substring(with: line)
            if let match = fence.firstMatch(in: text, range: NSRange(location: 0, length: line.length)) {
                let run = (text as NSString).substring(with: match.range(at: 1))
                if let current = opening {
                    let remainder = (text as NSString).substring(from: NSMaxRange(match.range))
                    if run.first == current.marker.first && run.count >= current.marker.count &&
                        remainder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ranges.append(NSRange(location: current.start, length: NSMaxRange(line) - current.start))
                        opening = nil
                    }
                } else {
                    opening = (offset, run)
                }
            } else if opening == nil {
                ranges.append(contentsOf: inlineCode.matches(in: document, range: line).map(\.range))
            }
            offset = NSMaxRange(line)
        }
        if let opening {
            ranges.append(NSRange(location: opening.start, length: source.length - opening.start))
        }
        return ranges
    }
}
