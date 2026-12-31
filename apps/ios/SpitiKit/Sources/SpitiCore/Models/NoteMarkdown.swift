import Foundation

public struct MarkdownEdit: Equatable {
    public let range: NSRange
    public let replacement: String
    public let selection: NSRange

    public init(
        range: NSRange,
        replacement: String,
        selection: NSRange
    ) {
        self.range = range
        self.replacement = replacement
        self.selection = selection
    }
}

public struct NoteMarkdown {
    public enum ListKind: Equatable {
        case bullet
        case checklist(Bool)
        case ordered(Int)

        public var nextPrefix: String {
            switch self {
            case .bullet: return "- "
            case .checklist: return "- [ ] "
            case .ordered(let number): return "\(number + 1). "
            }
        }
    }

    public struct ListItem {
        public let indent: NSRange
        public let indentLevel: Int
        public let prefix: NSRange
        public let kind: ListKind
        public let line: NSRange
        public let content: NSRange
        public let label: String

        public init(
            indent: NSRange,
            indentLevel: Int,
            prefix: NSRange,
            kind: ListKind,
            line: NSRange,
            content: NSRange,
            label: String
        ) {
            self.indent = indent
            self.indentLevel = indentLevel
            self.prefix = prefix
            self.kind = kind
            self.line = line
            self.content = content
            self.label = label
        }
    }

    public struct LinkSpan: Equatable {
        public let fullRange: NSRange
        public let labelRange: NSRange
        public let target: String

        public init(
            fullRange: NSRange,
            labelRange: NSRange,
            target: String
        ) {
            self.fullRange = fullRange
            self.labelRange = labelRange
            self.target = target
        }
    }

    public struct ListAppendResult: Equatable {
        public let markdown: String
        public let selection: NSRange

        public init(
            markdown: String,
            selection: NSRange
        ) {
            self.markdown = markdown
            self.selection = selection
        }
    }

    public let source: NSString
    public let listItems: [ListItem]
    public let codeSpans: [NSTextCheckingResult]
    public let mentionSpans: [NSTextCheckingResult]
    public let imageRanges: [NSRange]
    public let linkSpans: [LinkSpan]

    internal let literalRanges: [NSRange]

    private static let unorderedList = try! NSRegularExpression(
        pattern: #"(?m)^([ \t]*)([-+*])([ \t]+)(?:\[([ xX])\]([ \t]+|$))?"#
    )
    private static let orderedList = try! NSRegularExpression(
        pattern: #"(?m)^([ \t]*)(\d+)([.)])([ \t]+)"#
    )
    private static let mention = try! NSRegularExpression(
        pattern: #"\[(@[^\[\]\r\n]+)\]\(household-member:[0-9a-fA-F-]{36}\)"#
    )
    private static let markdownImage = try! NSRegularExpression(pattern: #"!\[([^\[\]\r\n]*)\]\(([^)\r\n]+)\)"#)
    private static let markdownLink = try! NSRegularExpression(pattern: #"(?<!\!)\[([^\[\]\r\n]+)\]\(([^)\r\n]+)\)"#)
    private static let wikiListLink = try! NSRegularExpression(
        pattern: #"\A\[\[([^\]#|]+)(?:#[^\]|]*)?(?:\|([^\]]+))?\]\][ \t]*\z"#
    )
    private static let bareFileLink = try! NSRegularExpression(pattern: #"(?<!\])\[([^\[\]\r\n]+\.md)\](?!\()"#, options: .caseInsensitive)
    private static let inlineCode = try! NSRegularExpression(pattern: #"(`+)([^`\r\n]+)\1"#)
    private static let fence = try! NSRegularExpression(pattern: #"^[ \t]{0,3}(`{3,}|~{3,})"#)

    public init(_ text: String) {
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
            let kind = state.map { ListKind.checklist(source.substring(with: $0) != " ") } ?? .bullet
            var end = 0
            var contentsEnd = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: match.range)
            let line = NSRange(location: match.range.location, length: end - match.range.location)
            let content = NSRange(location: NSMaxRange(match.range), length: max(0, contentsEnd - NSMaxRange(match.range)))
            items.append(ListItem(indent: indent, indentLevel: indentLevel, prefix: prefix,
                                  kind: kind, line: line, content: content,
                                  label: source.substring(with: content)))
        }
        for match in Self.orderedList.matches(in: text, range: all) where !isLiteral(match.range) {
            let indent = match.range(at: 1)
            let indentLevel = Self.computeIndentLevel(source.substring(with: indent))
            let digits = match.range(at: 2)
            let number = Int(source.substring(with: digits)) ?? 1
            let prefix = NSRange(location: digits.location, length: NSMaxRange(match.range) - digits.location)
            var end = 0
            var contentsEnd = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: match.range)
            let line = NSRange(location: match.range.location, length: end - match.range.location)
            let content = NSRange(location: NSMaxRange(match.range), length: max(0, contentsEnd - NSMaxRange(match.range)))
            items.append(ListItem(indent: indent, indentLevel: indentLevel, prefix: prefix,
                                  kind: .ordered(number), line: line, content: content,
                                  label: source.substring(with: content)))
        }
        listItems = items.sorted { $0.line.location < $1.line.location }

        mentionSpans = Self.mention.matches(in: text, range: all).filter { !isLiteral($0.range) }
        let mentionRanges = mentionSpans.map(\.range)
        func overlapsMention(_ range: NSRange) -> Bool {
            mentionRanges.contains { NSIntersectionRange($0, range).length > 0 }
        }

        let detectedImageRanges = Self.markdownImage.matches(in: text, range: all)
            .filter { !isLiteral($0.range) && !overlapsMention($0.range) }
            .map(\.range)
        imageRanges = detectedImageRanges
        func overlapsImage(_ range: NSRange) -> Bool {
            detectedImageRanges.contains { NSIntersectionRange($0, range).length > 0 }
        }

        var detectedLinks: [LinkSpan] = []
        for match in Self.markdownLink.matches(in: text, range: all)
            where !isLiteral(match.range) && !overlapsMention(match.range) && !overlapsImage(match.range) {
            let labelRange = match.range(at: 1)
            let targetRange = match.range(at: 2)
            let target = source.substring(with: targetRange).trimmingCharacters(in: .whitespaces)
            guard !target.hasPrefix("household-member:") else { continue }
            detectedLinks.append(LinkSpan(
                fullRange: match.range,
                labelRange: labelRange,
                target: target
            ))
        }
        for match in Self.bareFileLink.matches(in: text, range: all)
            where !isLiteral(match.range) && !overlapsMention(match.range) && !overlapsImage(match.range) {
            guard !detectedLinks.contains(where: { NSIntersectionRange($0.fullRange, match.range).length > 0 }) else { continue }
            let targetRange = match.range(at: 1)
            let target = source.substring(with: targetRange).trimmingCharacters(in: .whitespaces)
            detectedLinks.append(LinkSpan(
                fullRange: match.range,
                labelRange: targetRange,
                target: target
            ))
        }
        for item in listItems where !isLiteral(item.content) && !overlapsMention(item.content) {
            guard item.label.hasPrefix("[["),
                  let match = Self.wikiListLink.firstMatch(
                    in: item.label, range: NSRange(location: 0, length: item.content.length)
                  ) else { continue }
            let target = MarkdownBlocks.parseItemLink(item.label).target
            guard let target else { continue }
            let alias = match.range(at: 2)
            let localLabel = alias.location == NSNotFound ? match.range(at: 1) : alias
            let label = NSRange(location: item.content.location + localLabel.location, length: localLabel.length)
            let length = (item.label.trimmingCharacters(in: .whitespaces) as NSString).length
            detectedLinks.append(LinkSpan(
                fullRange: NSRange(location: item.content.location, length: length),
                labelRange: label,
                target: target
            ))
        }
        linkSpans = detectedLinks.sorted { $0.fullRange.location < $1.fullRange.location }
    }

    public func returnEdit(at selection: NSRange, preserveParagraphIndent: Bool = false) -> MarkdownEdit? {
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

    public static func appendItems(
        _ items: [String],
        toLastListIn body: String,
        defaultKind: ListKind = .bullet
    ) -> ListAppendResult {
        let doc = NoteMarkdown(body)
        if let lastItem = doc.listItems.last(where: { item in
            switch item.kind {
            case .bullet, .checklist: return true
            case .ordered: return false
            }
        }) {
            if items == [""], lastItem.content.length == 0, lastItem.indentLevel == 0 {
                let isUncheckedOrBullet: Bool
                switch lastItem.kind {
                case .bullet: isUncheckedOrBullet = true
                case .checklist(let checked): isUncheckedOrBullet = !checked
                case .ordered: isUncheckedOrBullet = false
                }
                if isUncheckedOrBullet {
                    return ListAppendResult(
                        markdown: body,
                        selection: NSRange(location: NSMaxRange(lastItem.prefix), length: 0)
                    )
                }
            }

            let prefix: String
            switch lastItem.kind {
            case .checklist: prefix = "- [ ] "
            case .bullet, .ordered: prefix = "- "
            }
            let insertLoc = NSMaxRange(lastItem.content)
            guard !items.isEmpty else {
                return ListAppendResult(markdown: body, selection: NSRange(location: insertLoc, length: 0))
            }
            let insertion = items.map { "\n\(prefix)\($0)" }.joined()
            let updated = (body as NSString).replacingCharacters(in: NSRange(location: insertLoc, length: 0), with: insertion)
            let caret = insertLoc + (insertion as NSString).length
            return ListAppendResult(markdown: updated, selection: NSRange(location: caret, length: 0))
        }

        let defaultPrefix: String
        switch defaultKind {
        case .checklist: defaultPrefix = "- [ ] "
        case .bullet, .ordered: defaultPrefix = "- "
        }
        guard !items.isEmpty else {
            return ListAppendResult(
                markdown: body,
                selection: NSRange(location: (body as NSString).length, length: 0)
            )
        }
        let block = items.map { "\(defaultPrefix)\($0)" }.joined(separator: "\n")
        if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ListAppendResult(
                markdown: block,
                selection: NSRange(location: (block as NSString).length, length: 0)
            )
        }
        let separator: String
        if body.hasSuffix("\n\n") || body.hasSuffix("\r\n\r\n") {
            separator = ""
        } else if body.hasSuffix("\n") || body.hasSuffix("\r") {
            separator = "\n"
        } else {
            separator = "\n\n"
        }
        let updated = body + separator + block
        return ListAppendResult(
            markdown: updated,
            selection: NSRange(location: (updated as NSString).length, length: 0)
        )
    }

    public static func directoryLinkItem(from sourcePath: String, entry: WorkspaceEntrySummary) -> String {
        let collapsed = entry.title
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .replacingOccurrences(of: "[", with: "(")
            .replacingOccurrences(of: "]", with: ")")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let title = collapsed.isEmpty ? WorkspacePath.displayName(for: entry.path) : collapsed
        let target = WorkspacePath.relativeLink(from: sourcePath, to: entry.path)
        return "[\(title)](\(target))"
    }

    public static func synthesizedDirectoryBody(
        forDocumentPath documentPath: String,
        descendants: [WorkspaceEntrySummary]
    ) -> String {
        let heading = "# \(WorkspacePath.displayName(for: documentPath))\n\n"
        guard !descendants.isEmpty else { return heading }
        let lines = descendants.map { "- \(directoryLinkItem(from: documentPath, entry: $0))" }
        return heading + lines.joined(separator: "\n")
    }

    internal func contains(_ range: NSRange) -> Bool {
        range.location != NSNotFound && range.location <= source.length && range.length <= source.length - range.location
    }

    internal func isProtectedForSmartURLPaste(_ range: NSRange) -> Bool {
        guard contains(range) else { return true }

        let inlineCodeRanges = codeSpans.map(\.range)
        for literal in literalRanges {
            if range.length == 0 {
                let isInline = inlineCodeRanges.contains(literal)
                if isInline {
                    if range.location > literal.location && range.location < NSMaxRange(literal) {
                        return true
                    }
                } else {
                    // Fenced code block: protect everything inside the fence, including EOF of an unclosed fence.
                    if range.location >= literal.location && range.location < NSMaxRange(literal) {
                        return true
                    }
                    if range.location == NSMaxRange(literal) && NSMaxRange(literal) == source.length && range.location > literal.location {
                        let text = source.substring(with: literal)
                        if !text.hasSuffix("\n") && !text.hasSuffix("\r") {
                            return true
                        }
                        // Unclosed fence ending with a newline (last non-empty line is not a closing fence).
                        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
                        let lastNonEmpty = lines.last(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) ?? ""
                        let lastLineNS = String(lastNonEmpty) as NSString
                        let isClosingFence = lines.count > 1 && Self.fence.firstMatch(
                            in: String(lastNonEmpty),
                            range: NSRange(location: 0, length: lastLineNS.length)
                        ) != nil
                        if !isClosingFence {
                            return true
                        }
                    }
                }
            } else if NSIntersectionRange(literal, range).length > 0 {
                return true
            }
        }

        let protectedSpans = linkSpans.map(\.fullRange)
            + imageRanges
            + mentionSpans.map(\.range)
        for span in protectedSpans {
            if range.length == 0 {
                if range.location > span.location && range.location < NSMaxRange(span) {
                    return true
                }
            } else if NSIntersectionRange(span, range).length > 0 {
                return true
            }
        }

        // Protect inline wikilinks (`[[...]]`) and in-progress wikilinks (`[[|]]` or `[[...|`).
        let line = source.lineRange(for: NSRange(location: min(range.location, source.length), length: 0))
        let lineText = source.substring(with: line)
        let lineNS = lineText as NSString
        for match in Self.inlineWikilinkRegex.matches(in: lineText, range: NSRange(location: 0, length: lineNS.length)) {
            let span = NSRange(location: line.location + match.range.location, length: match.range.length)
            if range.length == 0 {
                if range.location > span.location && range.location < NSMaxRange(span) {
                    return true
                }
            } else if NSIntersectionRange(span, range).length > 0 {
                return true
            }
        }

        // Also guard inside an empty or in-progress Markdown link destination such as `[label](|)` or `[label](|`,
        // or an unclosed wikilink `[[|`.
        let beforeLen = range.location - line.location
        if beforeLen >= 2 {
            let before = source.substring(with: NSRange(location: line.location, length: beforeLen))
            if Self.isInsideMarkdownLinkDestination(before) || Self.isInsideOpenWikilink(before) {
                return true
            }
        }

        return false
    }

    private static let inlineWikilinkRegex = try! NSRegularExpression(pattern: #"\[\[[^\]\r\n]*\]\]"#)

    private static func isInsideOpenWikilink(_ prefixOnLine: String) -> Bool {
        guard let open = prefixOnLine.range(of: "[[", options: .backwards) else {
            return false
        }
        let afterOpen = prefixOnLine[open.upperBound...]
        return !afterOpen.contains("]]")
    }

    private static func isInsideMarkdownLinkDestination(_ prefixOnLine: String) -> Bool {
        guard let destOpen = prefixOnLine.range(of: "](", options: .backwards) else {
            return false
        }
        // Require a matching `[` earlier on the line.
        guard prefixOnLine[..<destOpen.lowerBound].contains("[") else {
            return false
        }
        // Track nested parentheses after `](`: if depth drops below 0, the link destination is already closed.
        var depth = 0
        for ch in prefixOnLine[destOpen.upperBound...] {
            if ch == "(" {
                depth += 1
            } else if ch == ")" {
                depth -= 1
                if depth < 0 {
                    return false
                }
            }
        }
        return true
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

    /// When typing plain single-line text into an empty leading prose block (e.g. a brand-new note),
    /// auto-prefixes `# ` so line 1 is saved as an explicit Markdown H1 title.
    public static func autoTitleEditForEmptyDocument(
        replacing range: NSRange,
        with text: String
    ) -> MarkdownEdit? {
        guard range.location == 0, range.length == 0, !text.isEmpty else { return nil }
        guard !text.contains("\n"), !text.contains("\r"), !text.contains("\t") else { return nil }
        guard let first = text.first else { return nil }
        if first == "#" || first == "-" || first == "*" || first == "+"
            || first == ">" || first == "`" || first == "~" || first == "|"
            || first == "[" || first.isWhitespace {
            return nil
        }
        let replacement = "# " + text
        return MarkdownEdit(
            range: NSRange(location: 0, length: 0),
            replacement: replacement,
            selection: NSRange(location: replacement.utf16.count, length: 0)
        )
    }
}

// MARK: - Smart URL Paste

public enum SmartURLPaste {
    public enum PasteDecision: Equatable {
        case wrapSelection(MarkdownEdit)
        case insertBareURL(edit: MarkdownEdit, urlRange: NSRange, url: URL)
        case insertLink(MarkdownEdit)
        case passthrough
    }

    private static let titleRegex = try! NSRegularExpression(
        pattern: #"<title\b[^>]*>(.*?)</title>"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators]
    )
    private static let metaTagRegex = try! NSRegularExpression(
        pattern: #"<meta\b[^>]*>"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators]
    )
    private static let metaAttrRegex = try! NSRegularExpression(
        pattern: #"([a-zA-Z0-9_:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))"#,
        options: [.dotMatchesLineSeparators]
    )
    private static let htmlEntityRegex = try! NSRegularExpression(
        pattern: #"&(#x[0-9a-fA-F]+|#\d+|[a-zA-Z]+);"#
    )
    private static let whitespaceRunRegex = try! NSRegularExpression(pattern: #"\s+"#)

    public static func normalizedHTTPURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    private static let nonAutoLinkableSchemes: Set<String> = ["javascript", "data", "about", "blob"]

    public static func normalizedHierarchicalURI(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let range = trimmed.range(of: "://") else {
            return nil
        }
        let scheme = trimmed[..<range.lowerBound].lowercased()
        if scheme == "http" || scheme == "https" {
            return normalizedHTTPURL(from: trimmed)
        }
        guard !nonAutoLinkableSchemes.contains(scheme),
              WorkspacePath.isExternalURL(trimmed) else {
            return nil
        }
        let remainder = trimmed[range.upperBound...]
        guard !remainder.isEmpty, remainder != "/" else { return nil }
        return URL(string: trimmed)
    }

    public static func isPublicFetchableURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              var host = url.host?.lowercased(),
              !host.isEmpty else {
            return false
        }

        while host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty else { return false }

        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        guard !host.isEmpty, !host.contains("%") else { return false }

        if host == "localhost" || host.hasSuffix(".localhost") || host == "local" || host.hasSuffix(".local") {
            return false
        }

        var addr4 = in_addr()
        if inet_pton(AF_INET, host, &addr4) == 1 {
            let ip = UInt32(bigEndian: addr4.s_addr)
            return isPublicIPv4(
                UInt8((ip >> 24) & 0xFF),
                UInt8((ip >> 16) & 0xFF),
                UInt8((ip >> 8) & 0xFF),
                UInt8(ip & 0xFF)
            )
        }

        var addr6 = in6_addr()
        if inet_pton(AF_INET6, host, &addr6) == 1 {
            let bytes = withUnsafeBytes(of: &addr6) { Array($0) }
            return isPublicIPv6(bytes)
        }

        // Reject single-label hostnames (e.g. `intranet`, `2130706433`, `0x7f000001`) and numeric-TLD shorthand IPs (`127.1`, `0177.0.0.1`).
        guard host.contains(".") else { return false }
        if let tld = host.split(separator: ".").last, tld.allSatisfy(\.isNumber) {
            return false
        }

        return true
    }

    private static func isPublicIPv4(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) -> Bool {
        if a == 0 { return false }                          // 0.0.0.0/8
        if a == 10 { return false }                         // 10.0.0.0/8 (RFC1918)
        if a == 100 && (64...127).contains(b) { return false } // 100.64.0.0/10 (CGNAT)
        if a == 127 { return false }                        // 127.0.0.0/8 (loopback)
        if a == 169 && b == 254 { return false }            // 169.254.0.0/16 (link-local)
        if a == 172 && (16...31).contains(b) { return false } // 172.16.0.0/12 (RFC1918)
        if a == 192 && b == 168 { return false }            // 192.168.0.0/16 (RFC1918)
        if a >= 224 { return false }                        // multicast / reserved
        _ = (c, d)
        return true
    }

    private static func isPublicIPv6(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return false }
        // Unspecified `::`
        if bytes.allSatisfy({ $0 == 0 }) { return false }
        // Loopback `::1`
        if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return false }
        // ULA `fc00::/7` (`fc00::` / `fd00::`)
        if (bytes[0] & 0xFE) == 0xFC { return false }
        // Link-local `fe80::/10`
        if bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80 { return false }
        // Multicast `ff00::/8`
        if bytes[0] == 0xFF { return false }
        // IPv4-mapped `::ffff:0:0/96`
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
            return isPublicIPv4(bytes[12], bytes[13], bytes[14], bytes[15])
        }
        return true
    }

    public static func formatMarkdownLink(label: String, url: String) -> String {
        let collapsed = collapseWhitespace(label)
        let escapedLabel = collapsed
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
        let encodedURL = encodeMarkdownDestinationURL(url)
        return "[\(escapedLabel)](\(encodedURL))"
    }

    public static func decidePaste(in document: NoteMarkdown, selection: NSRange, pastedText: String) -> PasteDecision {
        guard document.contains(selection) else { return .passthrough }
        guard let url = normalizedHierarchicalURI(from: pastedText) else { return .passthrough }
        guard !document.isProtectedForSmartURLPaste(selection) else { return .passthrough }

        let urlString = url.absoluteString

        if selection.length > 0 {
            let selected = document.source.substring(with: selection)
            guard !selected.contains("\n"), !selected.contains("\r") else { return .passthrough }

            let leadingWS = String(selected.prefix { $0 == " " || $0 == "\t" })
            let withoutLeading = String(selected.dropFirst(leadingWS.count))
            let trailingWS = String(withoutLeading.reversed().prefix { $0 == " " || $0 == "\t" }.reversed())
            let core = String(withoutLeading.dropLast(trailingWS.count))

            guard !core.isEmpty else { return .passthrough }
            guard normalizedHierarchicalURI(from: core) == nil else { return .passthrough }

            let link = formatMarkdownLink(label: core, url: urlString)
            let replacement = leadingWS + link + trailingWS
            let caretLocation = selection.location + (leadingWS as NSString).length + (link as NSString).length
            let edit = MarkdownEdit(
                range: selection,
                replacement: replacement,
                selection: NSRange(location: caretLocation, length: 0)
            )
            return .wrapSelection(edit)
        }

        if normalizedHTTPURL(from: urlString) != nil {
            let insertedLength = (urlString as NSString).length
            let urlRange = NSRange(location: selection.location, length: insertedLength)
            let edit = MarkdownEdit(
                range: selection,
                replacement: urlString,
                selection: NSRange(location: selection.location + insertedLength, length: 0)
            )
            return .insertBareURL(edit: edit, urlRange: urlRange, url: url)
        }

        let linked = (!urlString.contains("[") && !urlString.contains("]"))
            ? "[[\(urlString)]]"
            : "<\(urlString)>"
        let insertedLength = (linked as NSString).length
        let edit = MarkdownEdit(
            range: selection,
            replacement: linked,
            selection: NSRange(location: selection.location + insertedLength, length: 0)
        )
        return .insertLink(edit)
    }

    public static func extractHTMLTitle(from html: String) -> String? {
        let ns = html as NSString
        let fullRange = NSRange(location: 0, length: ns.length)

        if let match = titleRegex.firstMatch(in: html, range: fullRange),
           match.range(at: 1).location != NSNotFound {
            let raw = ns.substring(with: match.range(at: 1))
            let cleaned = collapseWhitespace(decodeHTMLEntities(raw))
            if !cleaned.isEmpty {
                return cleaned
            }
        }

        if let og = extractMetaContent(in: html, keys: ["og:title"]) {
            return og
        }
        if let twitter = extractMetaContent(in: html, keys: ["twitter:title"]) {
            return twitter
        }

        return nil
    }

    public static func upgradeBareURLEdit(
        in currentText: String,
        originalURL: String,
        preferredRange: NSRange,
        title: String,
        currentSelection: NSRange
    ) -> MarkdownEdit? {
        let cleanedTitle = collapseWhitespace(title)
        guard !cleanedTitle.isEmpty, !originalURL.isEmpty else { return nil }

        let ns = currentText as NSString
        let document = NoteMarkdown(currentText)

        func isUnmodifiedBareURL(at range: NSRange) -> Bool {
            guard range.location != NSNotFound,
                  range.location >= 0,
                  NSMaxRange(range) <= ns.length,
                  ns.substring(with: range) == originalURL else {
                return false
            }
            if range.location >= 2 && ns.substring(with: NSRange(location: range.location - 2, length: 2)) == "](" {
                return false
            }
            if document.isProtectedForSmartURLPaste(range) {
                return false
            }
            // If the user appended URL-continuing characters immediately before or after, the URL was edited.
            if range.location > 0 {
                let prev = ns.character(at: range.location - 1)
                if isURLContinuationChar(prev) {
                    return false
                }
            }
            if NSMaxRange(range) < ns.length {
                let next = ns.character(at: NSMaxRange(range))
                if isURLContinuationChar(next) {
                    return false
                }
            }
            return true
        }

        var foundRange: NSRange?
        if isUnmodifiedBareURL(at: preferredRange) {
            foundRange = preferredRange
        } else {
            var searchStart = 0
            while searchStart < ns.length {
                let candidate = ns.range(
                    of: originalURL,
                    options: [],
                    range: NSRange(location: searchStart, length: ns.length - searchStart)
                )
                if candidate.location == NSNotFound { break }
                if isUnmodifiedBareURL(at: candidate) {
                    foundRange = candidate
                    break
                }
                searchStart = NSMaxRange(candidate)
            }
        }

        guard let targetRange = foundRange else { return nil }
        let replacement = formatMarkdownLink(label: cleanedTitle, url: originalURL)
        let replacementLength = (replacement as NSString).length
        let delta = replacementLength - targetRange.length
        let targetEnd = NSMaxRange(targetRange)

        let updatedSelection: NSRange
        if currentSelection.location == NSNotFound {
            updatedSelection = NSRange(location: targetRange.location + replacementLength, length: 0)
        } else if currentSelection.location >= targetEnd {
            updatedSelection = NSRange(location: currentSelection.location + delta, length: currentSelection.length)
        } else if NSMaxRange(currentSelection) <= targetRange.location {
            updatedSelection = currentSelection
        } else {
            updatedSelection = NSRange(location: targetRange.location + replacementLength, length: 0)
        }

        return MarkdownEdit(range: targetRange, replacement: replacement, selection: updatedSelection)
    }

    private static func isURLContinuationChar(_ unit: unichar) -> Bool {
        guard let scalar = UnicodeScalar(unit) else { return false }
        let ch = Character(scalar)
        if ch.isLetter || ch.isNumber { return true }
        switch ch {
        case "/", "?", "#", "&", "=", "%", "-", "_", "~", "+":
            return true
        default:
            return false
        }
    }

    private static func encodeMarkdownDestinationURL(_ url: String) -> String {
        let chars = Array(url)
        var openStack: [Int] = []
        var unbalanced = Set<Int>()

        for (index, ch) in chars.enumerated() {
            if ch == "(" {
                openStack.append(index)
            } else if ch == ")" {
                if openStack.isEmpty {
                    unbalanced.insert(index)
                } else {
                    openStack.removeLast()
                }
            }
        }
        for index in openStack {
            unbalanced.insert(index)
        }

        var output = String()
        output.reserveCapacity(url.count + unbalanced.count * 2)
        for (index, ch) in chars.enumerated() {
            if ch == "(" && unbalanced.contains(index) {
                output.append("%28")
            } else if ch == ")" && unbalanced.contains(index) {
                output.append("%29")
            } else if ch == "<" {
                output.append("%3C")
            } else if ch == ">" {
                output.append("%3E")
            } else {
                output.append(ch)
            }
        }
        return output
    }

    private static func extractMetaContent(in html: String, keys: Set<String>) -> String? {
        let ns = html as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        for tagMatch in metaTagRegex.matches(in: html, range: fullRange) {
            let tag = ns.substring(with: tagMatch.range)
            let tagNS = tag as NSString
            var attrs: [String: String] = [:]
            for attrMatch in metaAttrRegex.matches(in: tag, range: NSRange(location: 0, length: tagNS.length)) {
                let key = tagNS.substring(with: attrMatch.range(at: 1)).lowercased()
                let valueRange: NSRange
                if attrMatch.range(at: 2).location != NSNotFound {
                    valueRange = attrMatch.range(at: 2)
                } else if attrMatch.range(at: 3).location != NSNotFound {
                    valueRange = attrMatch.range(at: 3)
                } else if attrMatch.range(at: 4).location != NSNotFound {
                    valueRange = attrMatch.range(at: 4)
                } else {
                    continue
                }
                attrs[key] = tagNS.substring(with: valueRange)
            }
            let identifier = (attrs["property"] ?? attrs["name"])?.lowercased()
            if let identifier, keys.contains(identifier), let content = attrs["content"] {
                let cleaned = collapseWhitespace(decodeHTMLEntities(content))
                if !cleaned.isEmpty {
                    return cleaned
                }
            }
        }
        return nil
    }

    private static func decodeHTMLEntities(_ raw: String) -> String {
        let ns = raw as NSString
        let matches = htmlEntityRegex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return raw }

        var result = ""
        var cursor = 0
        for match in matches {
            if match.range.location > cursor {
                result.append(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            }
            let token = ns.substring(with: match.range(at: 1))
            if let decoded = decodeSingleHTMLEntity(token) {
                result.append(decoded)
            } else {
                result.append(ns.substring(with: match.range))
            }
            cursor = NSMaxRange(match.range)
        }
        if cursor < ns.length {
            result.append(ns.substring(from: cursor))
        }
        return result
    }

    private static func decodeSingleHTMLEntity(_ token: String) -> String? {
        if token.hasPrefix("#x") || token.hasPrefix("#X") {
            let hex = String(token.dropFirst(2))
            if let value = UInt32(hex, radix: 16), let scalar = UnicodeScalar(value) {
                return String(scalar)
            }
            return nil
        }
        if token.hasPrefix("#") {
            let dec = String(token.dropFirst())
            if let value = UInt32(dec, radix: 10), let scalar = UnicodeScalar(value) {
                return String(scalar)
            }
            return nil
        }
        switch token.lowercased() {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "nbsp": return " "
        case "mdash": return "—"
        case "ndash": return "–"
        case "hellip": return "…"
        case "rsquo": return "’"
        case "lsquo": return "‘"
        case "rdquo": return "”"
        case "ldquo": return "“"
        default: return nil
        }
    }

    private static func collapseWhitespace(_ text: String) -> String {
        let ns = text as NSString
        let collapsed = whitespaceRunRegex.stringByReplacingMatches(
            in: text,
            range: NSRange(location: 0, length: ns.length),
            withTemplate: " "
        )
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
