import Foundation

struct MarkdownEdit: Equatable {
    let range: NSRange
    let replacement: String
    let selection: NSRange
}

struct NoteMarkdown {
    enum ListKind: Equatable {
        case bullet
        case checklist(Bool)
        case ordered(Int)

        var prefix: String {
            switch self {
            case .bullet: return "- "
            case .checklist(let checked): return checked ? "- [x] " : "- [ ] "
            case .ordered(let number): return "\(number). "
            }
        }

        var nextPrefix: String {
            switch self {
            case .bullet: return "- "
            case .checklist: return "- [ ] "
            case .ordered(let number): return "\(number + 1). "
            }
        }

        func matches(_ other: ListKind) -> Bool {
            switch (self, other) {
            case (.bullet, .bullet), (.checklist, .checklist), (.ordered, .ordered): return true
            default: return false
            }
        }
    }

    struct ListItem {
        let indent: NSRange
        let indentLevel: Int
        let marker: NSRange
        let prefix: NSRange
        let state: NSRange?
        let kind: ListKind
        let line: NSRange
        let content: NSRange
        let label: String
    }

    struct Heading {
        let level: Int
        let marker: NSRange
        let content: NSRange
        let line: NSRange
    }

    struct MentionQuery: Equatable {
        let range: NSRange
        let text: String
    }

    struct ActiveFormats: Equatable {
        let isBold: Bool
        let isBullet: Bool
        let isChecklist: Bool
        let isOrdered: Bool
    }

    let source: NSString
    let listItems: [ListItem]
    let headings: [Heading]
    let titleLine: NSRange?
    let boldSpans: [NSTextCheckingResult]
    let italicSpans: [NSTextCheckingResult]
    let codeSpans: [NSTextCheckingResult]
    let mentionSpans: [NSTextCheckingResult]

    private let literalRanges: [NSRange]

    private static let unorderedList = try! NSRegularExpression(
        pattern: #"(?m)^([ \t]*)([-+*])([ \t]+)(?:\[([ xX])\]([ \t]+|$))?"#
    )
    private static let orderedList = try! NSRegularExpression(
        pattern: #"(?m)^([ \t]*)(\d+)([.)])([ \t]+)"#
    )
    private static let headingPattern = try! NSRegularExpression(
        pattern: #"(?m)^([ \t]{0,3})(#{1,3})([ \t]+)([^\r\n]*)"#
    )
    private static let bold = try! NSRegularExpression(pattern: #"(?<![\\*])\*\*(?![\s*])((?:[^*\r\n]|\*(?!\*))+?)(?<!\s)\*\*(?!\*)"#)
    private static let italic = try! NSRegularExpression(pattern: #"(?<![\\*])\*(?![\s*])([^*\r\n]+?)(?<!\s)\*(?!\*)"#)
    private static let mention = try! NSRegularExpression(
        pattern: #"\[(@[^\[\]\r\n]+)\]\(household-member:[0-9a-fA-F-]{36}\)"#
    )
    private static let query = try! NSRegularExpression(pattern: #"(?:^|[\s(\[{])(@([\p{L}\p{M}\p{N}_.’'\-]*))$"#)
    private static let inlineCode = try! NSRegularExpression(pattern: #"(`+)([^`\r\n]+)\1"#)
    private static let fence = try! NSRegularExpression(pattern: #"^[ \t]{0,3}(`{3,}|~{3,})"#)

    init(_ text: String) {
        let source = text as NSString
        let all = NSRange(location: 0, length: source.length)
        let (literalRanges, inlineCodeMatches) = Self.findLiteralRanges(in: source)
        func isLiteral(_ range: NSRange) -> Bool {
            literalRanges.contains { NSIntersectionRange($0, range).length > 0 }
        }

        self.source = source
        self.literalRanges = literalRanges
        self.codeSpans = inlineCodeMatches

        var items: [ListItem] = []
        for match in Self.unorderedList.matches(in: text, range: all) where !isLiteral(match.range) {
            let indent = match.range(at: 1)
            let indentText = source.substring(with: indent)
            let indentLevel = Self.computeIndentLevel(indentText)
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
            let content = NSRange(location: NSMaxRange(match.range), length: max(0, contentsEnd - NSMaxRange(match.range)))
            items.append(ListItem(indent: indent, indentLevel: indentLevel, marker: marker, prefix: prefix,
                                  state: state, kind: kind, line: line, content: content,
                                  label: source.substring(with: content)))
        }
        for match in Self.orderedList.matches(in: text, range: all) where !isLiteral(match.range) {
            let indent = match.range(at: 1)
            let indentLevel = Self.computeIndentLevel(source.substring(with: indent))
            let digits = match.range(at: 2)
            let number = Int(source.substring(with: digits)) ?? 1
            let marker = NSRange(location: digits.location, length: NSMaxRange(match.range(at: 3)) - digits.location)
            let prefix = NSRange(location: digits.location, length: NSMaxRange(match.range) - digits.location)
            var end = 0
            var contentsEnd = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: match.range)
            let line = NSRange(location: match.range.location, length: end - match.range.location)
            let content = NSRange(location: NSMaxRange(match.range), length: max(0, contentsEnd - NSMaxRange(match.range)))
            items.append(ListItem(indent: indent, indentLevel: indentLevel, marker: marker, prefix: prefix,
                                  state: nil, kind: .ordered(number), line: line, content: content,
                                  label: source.substring(with: content)))
        }
        listItems = items.sorted { $0.line.location < $1.line.location }

        headings = Self.headingPattern.matches(in: text, range: all).compactMap { match in
            guard !isLiteral(match.range) else { return nil }
            let hashes = match.range(at: 2)
            let space = match.range(at: 3)
            let content = match.range(at: 4)
            let marker = NSRange(location: hashes.location, length: NSMaxRange(space) - hashes.location)
            var end = 0
            source.getLineStart(nil, end: &end, contentsEnd: nil, for: match.range)
            let line = NSRange(location: match.range.location, length: end - match.range.location)
            return Heading(level: hashes.length, marker: marker, content: content, line: line)
        }

        mentionSpans = Self.mention.matches(in: text, range: all).filter { !isLiteral($0.range) }
        let mentionRanges = mentionSpans.map(\.range)
        boldSpans = Self.bold.matches(in: text, range: all).filter { match in
            !isLiteral(match.range) && !mentionRanges.contains { NSIntersectionRange($0, match.range).length > 0 }
        }
        let boldRanges = boldSpans.map(\.range)
        italicSpans = Self.italic.matches(in: text, range: all).filter { match in
            !isLiteral(match.range)
                && !mentionRanges.contains { NSIntersectionRange($0, match.range).length > 0 }
                && !boldRanges.contains { NSIntersectionRange($0, match.range).length > 0 }
        }

        titleLine = Self.findTitleLine(in: source, listItems: listItems, headings: headings, literalRanges: literalRanges)
    }

    func activeFormats(at selection: NSRange) -> ActiveFormats {
        guard contains(selection) else {
            return ActiveFormats(isBold: false, isBullet: false, isChecklist: false, isOrdered: false)
        }
        let isBold = boldSpans.contains { match in
            selection == match.range || selection == match.range(at: 1) ||
            (selection.length == 0 && selection.location >= match.range(at: 1).location
                && selection.location <= NSMaxRange(match.range(at: 1)))
        }
        let line = source.lineRange(for: NSRange(location: min(selection.location, source.length), length: 0))
        let item = listItems.first { $0.line.location == line.location }
        switch item?.kind {
        case .bullet:
            return ActiveFormats(isBold: isBold, isBullet: true, isChecklist: false, isOrdered: false)
        case .checklist:
            return ActiveFormats(isBold: isBold, isBullet: false, isChecklist: true, isOrdered: false)
        case .ordered:
            return ActiveFormats(isBold: isBold, isBullet: false, isChecklist: false, isOrdered: true)
        case nil:
            return ActiveFormats(isBold: isBold, isBullet: false, isChecklist: false, isOrdered: false)
        }
    }

    func titleSelectionRange() -> NSRange {
        guard source.length > 0 else { return NSRange(location: 0, length: 0) }
        var offset = 0
        while offset < source.length {
            var lineEnd = 0
            var contentsEnd = 0
            source.getLineStart(nil, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
            let contentRange = NSRange(location: offset, length: max(0, contentsEnd - offset))
            let lineText = source.substring(with: contentRange)
            if !lineText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let heading = headings.first(where: { $0.line.location == offset }) {
                    return heading.content
                }
                if let item = listItems.first(where: { $0.line.location == offset }) {
                    return item.content
                }
                return contentRange
            }
            if lineEnd <= offset { break }
            offset = lineEnd
        }
        return NSRange(location: 0, length: 0)
    }

    func normalizedSelection(_ selection: NSRange) -> NSRange {
        guard contains(selection), selection.length == 0 else { return selection }
        let loc = selection.location
        if let item = listItems.first(where: { item in
            switch item.kind {
            case .bullet, .checklist:
                return loc >= item.prefix.location && loc < NSMaxRange(item.prefix)
            case .ordered:
                return false
            }
        }) {
            return NSRange(location: NSMaxRange(item.prefix), length: 0)
        }
        if let mention = mentionSpans.first(where: { NSLocationInRange(loc, $0.range) && loc > $0.range.location }) {
            let label = mention.range(at: 1)
            let midpoint = label.location + label.length / 2
            let target = loc <= midpoint ? mention.range.location : NSMaxRange(mention.range)
            return NSRange(location: target, length: 0)
        }
        return selection
    }

    func returnEdit(at selection: NSRange, preserveParagraphIndent: Bool = false) -> MarkdownEdit? {
        guard contains(selection), !isLiteral(selection) else { return nil }
        let line = source.lineRange(for: NSRange(location: selection.location, length: 0))
        if let item = listItems.first(where: { $0.line.location == line.location }) {
            let contentStart = NSMaxRange(item.prefix)
            guard selection.location >= contentStart else { return nil }

            let trimmedLabel = item.label.trimmingCharacters(in: .whitespaces)
            if selection.length == 0 && trimmedLabel.isEmpty {
                if item.indent.length > 0 {
                    let removeLen = outdentCount(in: item.indent)
                    let removeRange = NSRange(location: item.indent.location, length: removeLen)
                    let newCaret = max(item.indent.location, selection.location - removeLen)
                    return MarkdownEdit(range: removeRange, replacement: "", selection: NSRange(location: newCaret, length: 0))
                }
                let prefixRange = NSRange(location: item.line.location, length: NSMaxRange(item.prefix) - item.line.location)
                return MarkdownEdit(range: prefixRange, replacement: "", selection: NSRange(location: item.line.location, length: 0))
            }

            let indentText = source.substring(with: item.indent)
            let inserted = "\n" + indentText + item.kind.nextPrefix
            let newCaret = selection.location + inserted.utf16.count
            return MarkdownEdit(range: selection, replacement: inserted, selection: NSRange(location: newCaret, length: 0))
        }

        guard preserveParagraphIndent else { return nil }
        let rawLine = source.substring(with: line)
        let lineBody = rawLine.trimmingCharacters(in: .newlines)
        let indentLen = leadingWhitespaceUTF16Length(in: lineBody)
        guard indentLen > 0 else { return nil }
        let indentRange = NSRange(location: line.location, length: indentLen)
        guard selection.location >= NSMaxRange(indentRange) else { return nil }

        let remainder = lineBody.trimmingCharacters(in: .whitespaces)
        if selection.length == 0 && remainder.isEmpty {
            let removeLen = outdentCount(in: indentRange)
            guard removeLen > 0 else { return nil }
            let removeRange = NSRange(location: line.location, length: removeLen)
            let newCaret = max(line.location, selection.location - removeLen)
            return MarkdownEdit(range: removeRange, replacement: "", selection: NSRange(location: newCaret, length: 0))
        }

        let indentText = source.substring(with: indentRange)
        let inserted = "\n" + indentText
        let newCaret = selection.location + inserted.utf16.count
        return MarkdownEdit(range: selection, replacement: inserted, selection: NSRange(location: newCaret, length: 0))
    }

    func backspaceEdit(at selection: NSRange) -> MarkdownEdit? {
        guard contains(selection), selection.length == 0, selection.location > 0 else { return nil }
        let loc = selection.location

        if let mention = mentionSpans.first(where: {
            loc == NSMaxRange($0.range) || (loc > $0.range.location && loc < NSMaxRange($0.range))
        }) {
            return MarkdownEdit(range: mention.range, replacement: "",
                                selection: NSRange(location: mention.range.location, length: 0))
        }

        let line = source.lineRange(for: NSRange(location: loc, length: 0))
        if let item = listItems.first(where: { $0.line.location == line.location }),
           loc > item.prefix.location && loc <= NSMaxRange(item.prefix) {
            if item.indent.length > 0 {
                let removeLen = outdentCount(in: item.indent)
                let removeRange = NSRange(location: item.indent.location, length: removeLen)
                let newCaret = max(item.indent.location, NSMaxRange(item.prefix) - removeLen)
                return MarkdownEdit(range: removeRange, replacement: "", selection: NSRange(location: newCaret, length: 0))
            }
            return MarkdownEdit(range: item.prefix, replacement: "",
                                selection: NSRange(location: item.prefix.location, length: 0))
        }

        return nil
    }

    func indentEdit(outdent: Bool, at selection: NSRange, includeNonListLines: Bool = false) -> MarkdownEdit? {
        guard contains(selection), !isLiteral(selection) else { return nil }
        let last = selection.length == 0 ? selection.location : NSMaxRange(selection) - 1
        let firstLine = source.lineRange(for: NSRange(location: selection.location, length: 0))
        let lastLine = source.lineRange(for: NSRange(location: last, length: 0))
        let range = NSUnionRange(firstLine, lastLine)

        let items = Dictionary(uniqueKeysWithValues: listItems.map { ($0.line.location, $0) })
        var lines: [NSRange] = []
        if range.length == 0 {
            if includeNonListLines {
                lines.append(range)
            }
        } else {
            var offset = range.location
            while offset < NSMaxRange(range) {
                let line = source.lineRange(for: NSRange(location: offset, length: 0))
                if includeNonListLines || items[line.location] != nil {
                    lines.append(line)
                }
                if NSMaxRange(line) <= offset { break }
                offset = NSMaxRange(line)
            }
        }
        guard !lines.isEmpty else { return nil }

        var changes: [(NSRange, String)] = []
        for line in lines {
            let indentRange: NSRange
            if let item = items[line.location] {
                indentRange = item.indent
            } else {
                let rawLine = source.substring(with: line).trimmingCharacters(in: .newlines)
                indentRange = NSRange(location: line.location, length: leadingWhitespaceUTF16Length(in: rawLine))
            }
            if outdent {
                let count = outdentCount(in: indentRange)
                if count > 0 {
                    changes.append((NSRange(location: indentRange.location, length: count), ""))
                }
            } else {
                changes.append((NSRange(location: indentRange.location, length: 0), "  "))
            }
        }
        guard !changes.isEmpty else { return nil }

        let replacement = NSMutableString(string: source.substring(with: range))
        for (editRange, value) in changes.reversed() {
            replacement.replaceCharacters(in: NSRange(location: editRange.location - range.location, length: editRange.length), with: value)
        }
        func map(_ position: Int) -> Int {
            var delta = 0
            for (editRange, value) in changes where position >= editRange.location {
                let length = value.utf16.count
                if position <= NSMaxRange(editRange) { return editRange.location + delta + length }
                delta += length - editRange.length
            }
            return position + delta
        }
        let start = map(selection.location)
        let end = map(NSMaxRange(selection))
        return MarkdownEdit(range: range, replacement: replacement as String,
                            selection: NSRange(location: start, length: max(0, end - start)))
    }

    private func leadingWhitespaceUTF16Length(in line: String) -> Int {
        var length = 0
        for unit in line.utf16 {
            if unit == 0x20 || unit == 0x09 {
                length += 1
            } else {
                break
            }
        }
        return length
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
        for (index, line) in lines.enumerated() {
            let effectivePrefix: String
            if case .ordered(let start) = kind {
                effectivePrefix = "\(start + index). "
            } else {
                effectivePrefix = kind.prefix
            }
            if let item = items[line.location] {
                if remove || !item.kind.matches(kind) {
                    changes.append((item.prefix, remove ? "" : effectivePrefix))
                }
            } else {
                let text = source.substring(with: line)
                let leading = text.prefix { $0 == " " || $0 == "\t" }.utf16.count
                changes.append((NSRange(location: line.location + leading, length: 0), effectivePrefix))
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

    private func outdentCount(in indent: NSRange) -> Int {
        guard indent.length > 0 else { return 0 }
        let text = source.substring(with: indent)
        if text.hasPrefix("\t") { return 1 }
        if text.hasPrefix("  ") { return 2 }
        return 1
    }

    private static func computeIndentLevel(_ indentText: String) -> Int {
        var columns = 0
        for ch in indentText {
            columns += (ch == "\t") ? 2 : 1
        }
        return columns / 2
    }

    private static func findTitleLine(in source: NSString, listItems: [ListItem], headings: [Heading],
                                      literalRanges: [NSRange]) -> NSRange? {
        guard source.length > 0 else { return nil }
        var offset = 0
        while offset < source.length {
            var lineEnd = 0
            var contentsEnd = 0
            source.getLineStart(nil, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
            let contentRange = NSRange(location: offset, length: max(0, contentsEnd - offset))
            let lineText = source.substring(with: contentRange)
            if !lineText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let lineRange = NSRange(location: offset, length: max(0, lineEnd - offset))
                if listItems.contains(where: { $0.line.location == offset }) { return nil }
                if headings.contains(where: { $0.line.location == offset }) { return nil }
                if literalRanges.contains(where: { NSIntersectionRange($0, lineRange).length > 0 }) { return nil }
                return contentRange
            }
            if lineEnd <= offset { break }
            offset = lineEnd
        }
        return nil
    }

    private func contains(_ range: NSRange) -> Bool {
        range.location != NSNotFound && range.location <= source.length && range.length <= source.length - range.location
    }

    private func isLiteral(_ range: NSRange) -> Bool {
        literalRanges.contains {
            range.length == 0 ? NSLocationInRange(range.location, $0) : NSIntersectionRange($0, range).length > 0
        }
    }

    private static func findLiteralRanges(in source: NSString) -> ([NSRange], [NSTextCheckingResult]) {
        let document = source as String
        var ranges: [NSRange] = []
        var inlineMatches: [NSTextCheckingResult] = []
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
                let matches = inlineCode.matches(in: document, range: line)
                inlineMatches.append(contentsOf: matches)
                ranges.append(contentsOf: matches.map(\.range))
            }
            offset = NSMaxRange(line)
        }
        if let opening {
            ranges.append(NSRange(location: opening.start, length: source.length - opening.start))
        }
        return (ranges, inlineMatches)
    }
}
