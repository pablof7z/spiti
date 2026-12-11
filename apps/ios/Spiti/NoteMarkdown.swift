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

    struct ImageSpan: Equatable {
        let fullRange: NSRange
        let lineRange: NSRange
        let alt: String
        let target: String
        let isStandaloneLine: Bool
    }

    struct LinkSpan: Equatable {
        let fullRange: NSRange
        let labelRange: NSRange
        let target: String
        let isExternal: Bool
        let isBareFileLink: Bool
        let lineLocation: Int
    }

    struct DeletionContext: Equatable {
        struct WidgetRange: Equatable {
            let fullRange: NSRange
            let lineRange: NSRange
        }

        let renderedWidgetRanges: [WidgetRange]
        let hiddenProseIndentRanges: [NSRange]

        static let empty = DeletionContext(
            renderedWidgetRanges: [],
            hiddenProseIndentRanges: []
        )
    }

    struct MentionQuery: Equatable {
        let range: NSRange
        let text: String
    }

    struct ActiveFormats: Equatable {
        let headingLevel: Int?
        let isBold: Bool
        let isBullet: Bool
        let isChecklist: Bool
        let isOrdered: Bool
    }

    struct ListAppendResult: Equatable {
        let markdown: String
        let selection: NSRange
    }

    let source: NSString
    let listItems: [ListItem]
    let headings: [Heading]

    /// The leading document title line — only an explicit leading `# ` (H1) Markdown heading
    /// at the top of the document. Plain first lines are rendered as normal body paragraphs.
    var leadingTitleRange: NSRange? {
        if let firstHeading = headings.first, firstHeading.level == 1 {
            let prefix = source.substring(to: firstHeading.line.location)
            if prefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return firstHeading.line
            }
        }
        return nil
    }

    var leadingTitleAnchorLocation: Int? {
        if let firstHeading = headings.first, firstHeading.level == 1 {
            let prefix = source.substring(to: firstHeading.line.location)
            if prefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return firstHeading.content.location
            }
        }
        return nil
    }
    let boldSpans: [NSTextCheckingResult]
    let italicSpans: [NSTextCheckingResult]
    let codeSpans: [NSTextCheckingResult]
    let mentionSpans: [NSTextCheckingResult]
    let imageSpans: [ImageSpan]
    let linkSpans: [LinkSpan]

    internal let literalRanges: [NSRange]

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
    private static let markdownImage = try! NSRegularExpression(pattern: #"!\[([^\[\]\r\n]*)\]\(([^)\r\n]+)\)"#)
    private static let markdownLink = try! NSRegularExpression(pattern: #"(?<!\!)\[([^\[\]\r\n]+)\]\(([^)\r\n]+)\)"#)
    private static let wikiListLink = try! NSRegularExpression(
        pattern: #"\A\[\[([^\]#|]+)(?:#[^\]|]*)?(?:\|([^\]]+))?\]\][ \t]*\z"#
    )
    private static let bareFileLink = try! NSRegularExpression(pattern: #"(?<!\])\[([^\[\]\r\n]+\.md)\](?!\()"#, options: .caseInsensitive)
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
        func overlapsMention(_ range: NSRange) -> Bool {
            mentionRanges.contains { NSIntersectionRange($0, range).length > 0 }
        }

        var detectedImages: [ImageSpan] = []
        for match in Self.markdownImage.matches(in: text, range: all)
            where !isLiteral(match.range) && !overlapsMention(match.range) {
            let altRange = match.range(at: 1)
            let targetRange = match.range(at: 2)
            let alt = altRange.location != NSNotFound ? source.substring(with: altRange) : "Photo"
            let target = source.substring(with: targetRange).trimmingCharacters(in: .whitespaces)
            let lineRange = source.lineRange(for: NSRange(location: match.range.location, length: 0))
            let trimmedLine = source.substring(with: lineRange).trimmingCharacters(in: .whitespacesAndNewlines)
            let rawImage = source.substring(with: match.range)
            detectedImages.append(ImageSpan(
                fullRange: match.range,
                lineRange: lineRange,
                alt: alt.isEmpty ? "Photo" : alt,
                target: target,
                isStandaloneLine: trimmedLine == rawImage
            ))
        }
        imageSpans = detectedImages
        let imageRanges = detectedImages.map(\.fullRange)
        func overlapsImage(_ range: NSRange) -> Bool {
            imageRanges.contains { NSIntersectionRange($0, range).length > 0 }
        }

        var detectedLinks: [LinkSpan] = []
        for match in Self.markdownLink.matches(in: text, range: all)
            where !isLiteral(match.range) && !overlapsMention(match.range) && !overlapsImage(match.range) {
            let labelRange = match.range(at: 1)
            let targetRange = match.range(at: 2)
            let target = source.substring(with: targetRange).trimmingCharacters(in: .whitespaces)
            guard !target.hasPrefix("household-member:") else { continue }
            let lower = target.lowercased()
            let isExternal = lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:")
            let lineRange = source.lineRange(for: NSRange(location: match.range.location, length: 0))
            detectedLinks.append(LinkSpan(
                fullRange: match.range,
                labelRange: labelRange,
                target: target,
                isExternal: isExternal,
                isBareFileLink: false,
                lineLocation: lineRange.location
            ))
        }
        for match in Self.bareFileLink.matches(in: text, range: all)
            where !isLiteral(match.range) && !overlapsMention(match.range) && !overlapsImage(match.range) {
            guard !detectedLinks.contains(where: { NSIntersectionRange($0.fullRange, match.range).length > 0 }) else { continue }
            let targetRange = match.range(at: 1)
            let target = source.substring(with: targetRange).trimmingCharacters(in: .whitespaces)
            let lineRange = source.lineRange(for: NSRange(location: match.range.location, length: 0))
            detectedLinks.append(LinkSpan(
                fullRange: match.range,
                labelRange: targetRange,
                target: target,
                isExternal: false,
                isBareFileLink: true,
                lineLocation: lineRange.location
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
                target: target,
                isExternal: false,
                isBareFileLink: false,
                lineLocation: item.line.location
            ))
        }
        linkSpans = detectedLinks.sorted { $0.fullRange.location < $1.fullRange.location }

        let linkSyntaxRanges: [NSRange] = linkSpans.flatMap { link -> [NSRange] in
            if link.isBareFileLink { return [link.fullRange] }
            var parts: [NSRange] = []
            if link.labelRange.location > link.fullRange.location {
                parts.append(NSRange(location: link.fullRange.location, length: link.labelRange.location - link.fullRange.location))
            }
            if NSMaxRange(link.labelRange) < NSMaxRange(link.fullRange) {
                parts.append(NSRange(location: NSMaxRange(link.labelRange), length: NSMaxRange(link.fullRange) - NSMaxRange(link.labelRange)))
            }
            return parts
        }
        func overlapsNonStyledSyntax(_ range: NSRange) -> Bool {
            overlapsMention(range)
                || overlapsImage(range)
                || linkSyntaxRanges.contains { NSIntersectionRange($0, range).length > 0 }
        }

        boldSpans = Self.bold.matches(in: text, range: all).filter { match in
            !isLiteral(match.range) && !overlapsNonStyledSyntax(match.range)
        }
        let boldRanges = boldSpans.map(\.range)
        italicSpans = Self.italic.matches(in: text, range: all).filter { match in
            !isLiteral(match.range)
                && !overlapsNonStyledSyntax(match.range)
                && !boldRanges.contains { NSIntersectionRange($0, match.range).length > 0 }
        }
    }

    func activeFormats(at selection: NSRange) -> ActiveFormats {
        guard contains(selection) else {
            return ActiveFormats(headingLevel: nil, isBold: false, isBullet: false, isChecklist: false, isOrdered: false)
        }
        let isBold = boldSpans.contains { match in
            selection == match.range || selection == match.range(at: 1) ||
            (selection.length == 0 && selection.location >= match.range(at: 1).location
                && selection.location <= NSMaxRange(match.range(at: 1)))
        }
        let line = source.lineRange(for: NSRange(location: min(selection.location, source.length), length: 0))
        let headingLevel = headings.first { $0.line.location == line.location }?.level
        let item = listItems.first { $0.line.location == line.location }
        switch item?.kind {
        case .bullet:
            return ActiveFormats(headingLevel: headingLevel, isBold: isBold, isBullet: true, isChecklist: false, isOrdered: false)
        case .checklist:
            return ActiveFormats(headingLevel: headingLevel, isBold: isBold, isBullet: false, isChecklist: true, isOrdered: false)
        case .ordered:
            return ActiveFormats(headingLevel: headingLevel, isBold: isBold, isBullet: false, isChecklist: false, isOrdered: true)
        case nil:
            return ActiveFormats(headingLevel: headingLevel, isBold: isBold, isBullet: false, isChecklist: false, isOrdered: false)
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
        var loc = selection.location

        for _ in 0..<4 {
            let previous = loc

            if let item = listItems.first(where: { item in
                switch item.kind {
                case .bullet, .checklist:
                    return loc >= item.line.location && loc < NSMaxRange(item.prefix)
                case .ordered:
                    return item.indent.length > 0 && loc >= item.line.location && loc < item.prefix.location
                }
            }) {
                switch item.kind {
                case .bullet, .checklist:
                    loc = NSMaxRange(item.prefix)
                case .ordered:
                    loc = item.prefix.location
                }
            }

            if let heading = headings.first(where: { loc >= $0.line.location && loc < $0.content.location }) {
                loc = heading.content.location
            }

            if let mention = mentionSpans.first(where: { NSLocationInRange(loc, $0.range) && loc > $0.range.location }) {
                let label = mention.range(at: 1)
                let midpoint = label.location + label.length / 2
                loc = loc <= midpoint ? mention.range.location : NSMaxRange(mention.range)
            }

            if let img = imageSpans.first(where: {
                (loc > $0.fullRange.location && loc < NSMaxRange($0.fullRange))
                    || ($0.isStandaloneLine && loc == NSMaxRange($0.fullRange) && NSMaxRange($0.lineRange) > NSMaxRange($0.fullRange))
            }) {
                if img.isStandaloneLine && NSMaxRange(img.lineRange) > NSMaxRange(img.fullRange) {
                    loc = NSMaxRange(img.lineRange)
                } else {
                    loc = NSMaxRange(img.fullRange)
                }
            }

            if let link = linkSpans.first(where: { loc > $0.fullRange.location && loc < NSMaxRange($0.fullRange) }) {
                if link.isBareFileLink {
                    let midpoint = link.fullRange.location + link.fullRange.length / 2
                    loc = loc <= midpoint ? link.fullRange.location : NSMaxRange(link.fullRange)
                } else if loc < link.labelRange.location {
                    loc = link.labelRange.location
                } else if loc > NSMaxRange(link.labelRange) {
                    loc = NSMaxRange(link.labelRange)
                }
            }

            for span in boldSpans + italicSpans {
                let label = span.range(at: 1)
                if loc > span.range.location && loc < label.location {
                    loc = label.location
                    break
                }
                if loc > NSMaxRange(label) && loc < NSMaxRange(span.range) {
                    loc = NSMaxRange(label)
                    break
                }
            }

            if loc == previous { break }
        }

        return NSRange(location: loc, length: 0)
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

    func backspaceEdit(at selection: NSRange, context: DeletionContext = .empty) -> MarkdownEdit? {
        backspaceEdit(at: selection, context: context, depth: 0)
    }

    func editForChange(
        in range: NSRange,
        replacementText text: String,
        currentSelection: NSRange,
        context: DeletionContext = .empty
    ) -> MarkdownEdit? {
        guard contains(range), contains(currentSelection) else { return nil }

        // Typing onto the end of a standalone image line without a trailing newline inserts on a new line below the card.
        if !text.isEmpty && range.length == 0,
           let img = imageSpans.first(where: {
               $0.isStandaloneLine && range.location == NSMaxRange($0.fullRange)
                   && NSMaxRange($0.lineRange) == NSMaxRange($0.fullRange)
           }) {
            let inserted = "\n" + text
            return MarkdownEdit(
                range: range,
                replacement: inserted,
                selection: NSRange(location: NSMaxRange(img.fullRange) + inserted.utf16.count, length: 0)
            )
        }

        // Never allow a zero-length insertion to land inside hidden Markdown syntax (such as `- [ ] `).
        if !text.isEmpty && range.length == 0 {
            let normalized = normalizedSelection(range)
            if normalized != range {
                return MarkdownEdit(
                    range: normalized,
                    replacement: text,
                    selection: NSRange(location: normalized.location + text.utf16.count, length: 0)
                )
            }
        }

        // Single composed-character Backspace with collapsed caret.
        if text.isEmpty && currentSelection.length == 0 && range.length > 0 && NSMaxRange(range) == currentSelection.location {
            let singleCharRange = source.rangeOfComposedCharacterSequence(at: currentSelection.location - 1)
            if range == singleCharRange {
                return backspaceEdit(at: currentSelection, context: context)
            }
        }

        // Single Forward Delete (e.g. Mac/hardware keyboard ⌦) with collapsed caret.
        if text.isEmpty && currentSelection.length == 0 && range.length > 0 && range.location == currentSelection.location {
            let singleCharRange = source.rangeOfComposedCharacterSequence(at: currentSelection.location)
            if range == singleCharRange {
                return forwardDeleteEdit(at: currentSelection, context: context)
            }
        }

        // Multi-character deletion / word-delete / selection replacement overlapping hidden Markdown syntax.
        if range.length > 0 {
            return rangeChangeEdit(in: range, replacementText: text, currentSelection: currentSelection, context: context)
        }

        return nil
    }

    /// Advances a collapsed Return position past hidden closing delimiters (links, bold, italic)
    /// so pressing Return at the visual end of formatted text never splits syntax onto the next line.
    func returnRangeAdjustedForHiddenSuffix(_ range: NSRange) -> NSRange {
        guard contains(range), range.length == 0 else { return range }
        var loc = range.location
        for _ in 0..<3 {
            let previous = loc
            for span in boldSpans + italicSpans {
                let label = span.range(at: 1)
                if loc >= NSMaxRange(label) && loc < NSMaxRange(span.range) {
                    loc = NSMaxRange(span.range)
                    break
                }
            }
            if let link = linkSpans.first(where: {
                !$0.isBareFileLink && loc >= NSMaxRange($0.labelRange) && loc < NSMaxRange($0.fullRange)
            }) {
                loc = NSMaxRange(link.fullRange)
            }
            if loc == previous { break }
        }
        return NSRange(location: loc, length: 0)
    }

    private func backspaceEdit(at selection: NSRange, context: DeletionContext, depth: Int) -> MarkdownEdit? {
        guard depth < 6, contains(selection), selection.length == 0, selection.location > 0 else { return nil }
        let loc = selection.location

        // 1. Rendered embedded widget card (not in source-edit mode): remove whole widget block atomically.
        if let widget = context.renderedWidgetRanges.first(where: {
            (loc > $0.fullRange.location && loc <= NSMaxRange($0.fullRange))
                || (NSMaxRange($0.lineRange) > NSMaxRange($0.fullRange) && loc == NSMaxRange($0.lineRange))
        }) {
            let deleteRange = widget.lineRange.length > 0 ? widget.lineRange : widget.fullRange
            return MarkdownEdit(
                range: deleteRange,
                replacement: "",
                selection: NSRange(location: widget.fullRange.location, length: 0)
            )
        }

        // 2. Inline / block images: remove whole image block atomically; never merge text behind an image card.
        if let img = imageSpans.first(where: {
            (loc > $0.fullRange.location && loc <= NSMaxRange($0.fullRange))
                || ($0.isStandaloneLine && NSMaxRange($0.lineRange) > NSMaxRange($0.fullRange) && loc == NSMaxRange($0.lineRange))
        }) {
            let deleteRange = img.isStandaloneLine ? img.lineRange : img.fullRange
            return MarkdownEdit(
                range: deleteRange,
                replacement: "",
                selection: NSRange(location: img.fullRange.location, length: 0)
            )
        }
        if let img = imageSpans.first(where: { $0.isStandaloneLine && loc == $0.fullRange.location }) {
            let prevChar = source.character(at: loc - 1)
            if prevChar == 0x0A || prevChar == 0x0D {
                let prevLineLoc = max(0, loc - 1)
                let prevLineRange = source.lineRange(for: NSRange(location: prevLineLoc, length: 0))
                let prevLineContent = source.substring(with: prevLineRange).trimmingCharacters(in: .whitespacesAndNewlines)
                if !prevLineContent.isEmpty {
                    // Don't merge the previous text line behind the image card; move caret to end of previous line.
                    return MarkdownEdit(
                        range: NSRange(location: loc, length: 0),
                        replacement: "",
                        selection: NSRange(location: loc - 1, length: 0)
                    )
                }
            }
        }

        // 3. Mentions: atomic removal.
        if let mention = mentionSpans.first(where: {
            loc == NSMaxRange($0.range) || (loc > $0.range.location && loc < NSMaxRange($0.range))
        }) {
            return MarkdownEdit(
                range: mention.range,
                replacement: "",
                selection: NSRange(location: mention.range.location, length: 0)
            )
        }

        // 5. Bare file links `[file.md]`: atomic removal (editing inside breaks `.md` link syntax).
        if let bareLink = linkSpans.first(where: {
            $0.isBareFileLink && loc > $0.fullRange.location && loc <= NSMaxRange($0.fullRange)
        }) {
            return MarkdownEdit(
                range: bareLink.fullRange,
                replacement: "",
                selection: NSRange(location: bareLink.fullRange.location, length: 0)
            )
        }

        // 6. Standard Markdown links `[label](target)`: edit label cleanly, remove whole link if label empties.
        if let link = linkSpans.first(where: {
            !$0.isBareFileLink && loc > $0.fullRange.location && loc <= NSMaxRange($0.fullRange)
        }) {
            // 6a. Caret at start of visible label (right after hidden `[`): backspace before `[` instead of deleting `[`.
            if loc <= link.labelRange.location {
                return backspaceBefore(
                    location: link.fullRange.location,
                    originalSelection: selection,
                    openingDelimiter: "[",
                    context: context,
                    depth: depth + 1
                )
            }
            // 6b. Caret at end of link or inside hidden `](target)` suffix: delete last visible char of label.
            if loc > NSMaxRange(link.labelRange) {
                let endOfLabel = NSMaxRange(link.labelRange)
                if let innerEdit = backspaceStyledSpan(at: endOfLabel, enclosingLink: link, context: context, depth: depth + 1) {
                    return innerEdit
                }
                let lastChar = source.rangeOfComposedCharacterSequence(at: endOfLabel - 1)
                if lastChar.location <= link.labelRange.location {
                    return MarkdownEdit(
                        range: link.fullRange,
                        replacement: "",
                        selection: NSRange(location: link.fullRange.location, length: 0)
                    )
                }
                return MarkdownEdit(
                    range: lastChar,
                    replacement: "",
                    selection: NSRange(location: lastChar.location, length: 0)
                )
            }
            // 6c. Caret inside label: check nested bold/italic first, then ensure deleting last char removes full link.
            if let innerEdit = backspaceStyledSpan(at: loc, enclosingLink: link, context: context, depth: depth + 1) {
                return innerEdit
            }
            let charRange = source.rangeOfComposedCharacterSequence(at: loc - 1)
            if charRange.location <= link.labelRange.location && NSMaxRange(charRange) >= NSMaxRange(link.labelRange) {
                return MarkdownEdit(
                    range: link.fullRange,
                    replacement: "",
                    selection: NSRange(location: link.fullRange.location, length: 0)
                )
            }
            return nil
        }

        // 7. Bold (`**text**`) and Italic (`*text*`) spans.
        if let styledEdit = backspaceStyledSpan(at: loc, enclosingLink: nil, context: context, depth: depth + 1) {
            return styledEdit
        }

        // 8. Headings (`# `, `## `, `### `): strip marker instead of deleting space into `#Word`.
        let line = source.lineRange(for: NSRange(location: loc, length: 0))
        if let heading = headings.first(where: { $0.line.location == line.location }),
           loc > heading.line.location && loc <= heading.content.location {
            let markerRange = NSRange(location: heading.line.location, length: heading.content.location - heading.line.location)
            return MarkdownEdit(
                range: markerRange,
                replacement: "",
                selection: NSRange(location: heading.line.location, length: 0)
            )
        }

        // 9. List items (bullets, checklists, ordered): outdent then strip prefix.
        if let item = listItems.first(where: { $0.line.location == line.location }) {
            if item.indent.length > 0 && loc >= item.prefix.location && loc <= NSMaxRange(item.prefix) {
                let removeLen = outdentCount(in: item.indent)
                let removeRange = NSRange(location: item.indent.location, length: removeLen)
                let targetLoc = loc == item.prefix.location ? item.prefix.location : NSMaxRange(item.prefix)
                let newCaret = max(item.indent.location, targetLoc - removeLen)
                return MarkdownEdit(range: removeRange, replacement: "", selection: NSRange(location: newCaret, length: 0))
            }
            if loc > item.prefix.location && loc <= NSMaxRange(item.prefix) {
                return MarkdownEdit(
                    range: item.prefix,
                    replacement: "",
                    selection: NSRange(location: item.prefix.location, length: 0)
                )
            }
        }

        // 10. Outline Mode hidden prose indent: outdent one level cleanly.
        if let indent = context.hiddenProseIndentRanges.first(where: { loc > $0.location && loc <= NSMaxRange($0) }) {
            let removeLen = outdentCount(in: indent)
            if removeLen > 0 {
                let removeRange = NSRange(location: indent.location, length: removeLen)
                let newCaret = max(indent.location, NSMaxRange(indent) - removeLen)
                return MarkdownEdit(range: removeRange, replacement: "", selection: NSRange(location: newCaret, length: 0))
            }
        }

        return nil
    }

    private func backspaceBefore(
        location: Int,
        originalSelection: NSRange,
        openingDelimiter: String,
        context: DeletionContext,
        depth: Int
    ) -> MarkdownEdit {
        guard location > 0 else {
            // Start of document: never delete hidden opening syntax.
            return MarkdownEdit(range: NSRange(location: 0, length: 0), replacement: "", selection: originalSelection)
        }
        if let delegated = backspaceEdit(at: NSRange(location: location, length: 0), context: context, depth: depth) {
            return delegated
        }
        let prevCharRange = source.rangeOfComposedCharacterSequence(at: location - 1)
        // Avoid fusing `!` into `[` (which would turn a link into an image) or `*` into `*`/`**`.
        if prevCharRange.location > 0 {
            let charBeforeDeleted = source.character(at: prevCharRange.location - 1)
            if openingDelimiter == "[" && charBeforeDeleted == 0x21 {
                return MarkdownEdit(range: NSRange(location: location, length: 0), replacement: "", selection: originalSelection)
            }
            if openingDelimiter.hasPrefix("*") && charBeforeDeleted == 0x2A {
                return MarkdownEdit(range: NSRange(location: location, length: 0), replacement: "", selection: originalSelection)
            }
        }
        return MarkdownEdit(
            range: prevCharRange,
            replacement: "",
            selection: NSRange(location: prevCharRange.location, length: 0)
        )
    }

    private func styledSpanContaining(location: Int, includeEnd: Bool) -> (fullRange: NSRange, labelRange: NSRange, delimiter: String)? {
        for match in boldSpans {
            let upper = NSMaxRange(match.range)
            if location > match.range.location && (includeEnd ? location <= upper : location < upper) {
                return (match.range, match.range(at: 1), "**")
            }
        }
        for match in italicSpans {
            let upper = NSMaxRange(match.range)
            if location > match.range.location && (includeEnd ? location <= upper : location < upper) {
                return (match.range, match.range(at: 1), "*")
            }
        }
        return nil
    }

    private func backspaceStyledSpan(
        at loc: Int,
        enclosingLink: LinkSpan?,
        context: DeletionContext,
        depth: Int
    ) -> MarkdownEdit? {
        guard let span = styledSpanContaining(location: loc, includeEnd: true) else { return nil }
        if loc <= span.labelRange.location {
            if let enclosingLink, span.fullRange.location == enclosingLink.labelRange.location {
                return backspaceBefore(
                    location: enclosingLink.fullRange.location,
                    originalSelection: NSRange(location: loc, length: 0),
                    openingDelimiter: "[",
                    context: context,
                    depth: depth
                )
            }
            return backspaceBefore(
                location: span.fullRange.location,
                originalSelection: NSRange(location: loc, length: 0),
                openingDelimiter: span.delimiter,
                context: context,
                depth: depth
            )
        }
        let deleteCharRange: NSRange
        if loc > NSMaxRange(span.labelRange) {
            deleteCharRange = source.rangeOfComposedCharacterSequence(at: NSMaxRange(span.labelRange) - 1)
        } else {
            deleteCharRange = source.rangeOfComposedCharacterSequence(at: loc - 1)
        }
        return editReplacingInsideStyledSpan(
            fullRange: span.fullRange,
            labelRange: span.labelRange,
            delimiter: span.delimiter,
            deleteRange: deleteCharRange,
            replacementText: "",
            enclosingLink: enclosingLink
        )
    }

    private func editReplacingInsideStyledSpan(
        fullRange: NSRange,
        labelRange: NSRange,
        delimiter: String,
        deleteRange: NSRange,
        replacementText: String,
        enclosingLink: LinkSpan?
    ) -> MarkdownEdit {
        let localRange = NSRange(location: deleteRange.location - labelRange.location, length: deleteRange.length)
        let labelText = source.substring(with: labelRange) as NSString
        let updatedLabel = labelText.replacingCharacters(in: localRange, with: replacementText)

        // If the styled content is now empty, remove the whole span (and any enclosing link whose entire label it was).
        if updatedLabel.isEmpty {
            if let enclosingLink, fullRange == enclosingLink.labelRange {
                return MarkdownEdit(
                    range: enclosingLink.fullRange,
                    replacement: "",
                    selection: NSRange(location: enclosingLink.fullRange.location, length: 0)
                )
            }
            return MarkdownEdit(
                range: fullRange,
                replacement: "",
                selection: NSRange(location: fullRange.location, length: 0)
            )
        }

        // Split leading/trailing horizontal whitespace so bold/italic delimiters never become broken `**foo **`.
        let leadingWS = String(updatedLabel.prefix { $0 == " " || $0 == "\t" })
        let withoutLeading = String(updatedLabel.dropFirst(leadingWS.count))
        let trailingWS = String(withoutLeading.reversed().prefix { $0 == " " || $0 == "\t" }.reversed())
        let core = String(withoutLeading.dropLast(trailingWS.count))

        if core.isEmpty {
            // Only whitespace remains: unwrap cleanly (no broken `** **` delimiters).
            if let enclosingLink, fullRange == enclosingLink.labelRange,
               updatedLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return MarkdownEdit(
                    range: enclosingLink.fullRange,
                    replacement: "",
                    selection: NSRange(location: enclosingLink.fullRange.location, length: 0)
                )
            }
            let caret = fullRange.location + localRange.location + replacementText.utf16.count
            return MarkdownEdit(
                range: fullRange,
                replacement: updatedLabel,
                selection: NSRange(location: min(caret, fullRange.location + updatedLabel.utf16.count), length: 0)
            )
        }

        let coreInvalidForDelimiter = core.hasPrefix("*") || core.hasSuffix("*") || core.contains("\n") || core.contains("\r")
            || (delimiter == "*" && core.contains("*"))
            || (delimiter == "**" && core.contains("**"))

        if coreInvalidForDelimiter {
            let caret = fullRange.location + localRange.location + replacementText.utf16.count
            return MarkdownEdit(
                range: fullRange,
                replacement: updatedLabel,
                selection: NSRange(location: min(caret, fullRange.location + updatedLabel.utf16.count), length: 0)
            )
        }

        if !leadingWS.isEmpty || !trailingWS.isEmpty {
            let wrapped = leadingWS + delimiter + core + delimiter + trailingWS
            let caretInLabel = localRange.location + replacementText.utf16.count
            let newCaret: Int
            if caretInLabel <= leadingWS.utf16.count {
                newCaret = fullRange.location + caretInLabel
            } else if caretInLabel >= leadingWS.utf16.count + core.utf16.count {
                let tailOffset = caretInLabel - (leadingWS.utf16.count + core.utf16.count)
                newCaret = fullRange.location + leadingWS.utf16.count + delimiter.utf16.count + core.utf16.count + delimiter.utf16.count + tailOffset
            } else {
                newCaret = fullRange.location + leadingWS.utf16.count + delimiter.utf16.count + (caretInLabel - leadingWS.utf16.count)
            }
            return MarkdownEdit(
                range: fullRange,
                replacement: wrapped,
                selection: NSRange(location: newCaret, length: 0)
            )
        }

        let caret = deleteRange.location + replacementText.utf16.count
        return MarkdownEdit(
            range: deleteRange,
            replacement: replacementText,
            selection: NSRange(location: caret, length: 0)
        )
    }

    private func forwardDeleteEdit(at selection: NSRange, context: DeletionContext) -> MarkdownEdit? {
        guard contains(selection), selection.length == 0, selection.location < source.length else { return nil }
        let loc = selection.location

        if let widget = context.renderedWidgetRanges.first(where: { loc == $0.fullRange.location }) {
            let deleteRange = widget.lineRange.length > 0 ? widget.lineRange : widget.fullRange
            return MarkdownEdit(range: deleteRange, replacement: "", selection: NSRange(location: loc, length: 0))
        }

        if let img = imageSpans.first(where: { loc == $0.fullRange.location }) {
            let deleteRange = img.isStandaloneLine ? img.lineRange : img.fullRange
            return MarkdownEdit(range: deleteRange, replacement: "", selection: NSRange(location: loc, length: 0))
        }

        if let mention = mentionSpans.first(where: { loc == $0.range.location }) {
            return MarkdownEdit(range: mention.range, replacement: "", selection: NSRange(location: loc, length: 0))
        }

        if let bareLink = linkSpans.first(where: { $0.isBareFileLink && loc == $0.fullRange.location }) {
            return MarkdownEdit(range: bareLink.fullRange, replacement: "", selection: NSRange(location: loc, length: 0))
        }

        if let link = linkSpans.first(where: {
            !$0.isBareFileLink && loc >= $0.fullRange.location && loc < NSMaxRange($0.fullRange)
        }) {
            if loc < link.labelRange.location {
                let firstChar = source.rangeOfComposedCharacterSequence(at: link.labelRange.location)
                if NSMaxRange(firstChar) >= NSMaxRange(link.labelRange) {
                    return MarkdownEdit(range: link.fullRange, replacement: "", selection: NSRange(location: link.fullRange.location, length: 0))
                }
                return MarkdownEdit(range: firstChar, replacement: "", selection: NSRange(location: link.labelRange.location, length: 0))
            }
            if loc >= NSMaxRange(link.labelRange) {
                let afterLink = NSMaxRange(link.fullRange)
                guard afterLink < source.length else {
                    return MarkdownEdit(range: NSRange(location: loc, length: 0), replacement: "", selection: selection)
                }
                let nextChar = source.rangeOfComposedCharacterSequence(at: afterLink)
                return MarkdownEdit(range: nextChar, replacement: "", selection: NSRange(location: afterLink, length: 0))
            }
            let nextChar = source.rangeOfComposedCharacterSequence(at: loc)
            if nextChar == link.labelRange {
                return MarkdownEdit(range: link.fullRange, replacement: "", selection: NSRange(location: link.fullRange.location, length: 0))
            }
            return nil
        }

        for (match, delimiter) in boldSpans.map({ ($0, "**") }) + italicSpans.map({ ($0, "*") }) {
            let full = match.range
            let label = match.range(at: 1)
            guard loc >= full.location && loc < NSMaxRange(full) else { continue }
            if loc < label.location {
                let firstChar = source.rangeOfComposedCharacterSequence(at: label.location)
                return editReplacingInsideStyledSpan(
                    fullRange: full,
                    labelRange: label,
                    delimiter: delimiter,
                    deleteRange: firstChar,
                    replacementText: "",
                    enclosingLink: nil
                )
            }
            if loc >= NSMaxRange(label) {
                let afterSpan = NSMaxRange(full)
                guard afterSpan < source.length else {
                    return MarkdownEdit(range: NSRange(location: loc, length: 0), replacement: "", selection: selection)
                }
                let nextChar = source.rangeOfComposedCharacterSequence(at: afterSpan)
                return MarkdownEdit(range: nextChar, replacement: "", selection: NSRange(location: afterSpan, length: 0))
            }
            let nextChar = source.rangeOfComposedCharacterSequence(at: loc)
            return editReplacingInsideStyledSpan(
                fullRange: full,
                labelRange: label,
                delimiter: delimiter,
                deleteRange: nextChar,
                replacementText: "",
                enclosingLink: nil
            )
        }

        // Forward-deleting a newline right before a heading, list item, or standalone image.
        let ch = source.character(at: loc)
        if ch == 0x0A || ch == 0x0D {
            let nextLineLoc = NSMaxRange(source.rangeOfComposedCharacterSequence(at: loc))
            if let img = imageSpans.first(where: { $0.isStandaloneLine && $0.fullRange.location == nextLineLoc }) {
                let deleteRange = img.isStandaloneLine ? img.lineRange : img.fullRange
                return MarkdownEdit(range: deleteRange, replacement: "", selection: NSRange(location: loc, length: 0))
            }
            if let heading = headings.first(where: { $0.line.location == nextLineLoc }) {
                let mergeRange = NSRange(location: loc, length: heading.content.location - loc)
                return MarkdownEdit(range: mergeRange, replacement: "", selection: NSRange(location: loc, length: 0))
            }
            if let item = listItems.first(where: { $0.line.location == nextLineLoc }) {
                let mergeRange = NSRange(location: loc, length: NSMaxRange(item.prefix) - loc)
                return MarkdownEdit(range: mergeRange, replacement: "", selection: NSRange(location: loc, length: 0))
            }
        }

        return nil
    }

    private func rangeChangeEdit(
        in range: NSRange,
        replacementText text: String,
        currentSelection: NSRange,
        context: DeletionContext
    ) -> MarkdownEdit? {
        // Option+Backspace / word-delete that only lands inside a hidden closing suffix (e.g. `](target)` or `**`).
        if text.isEmpty && currentSelection.length == 0 && NSMaxRange(range) == currentSelection.location {
            if let link = linkSpans.first(where: {
                !$0.isBareFileLink && range.location >= NSMaxRange($0.labelRange) && NSMaxRange(range) == NSMaxRange($0.fullRange)
            }) {
                let wordRange = trailingWordRange(in: link.labelRange)
                if wordRange.location <= link.labelRange.location {
                    return MarkdownEdit(
                        range: link.fullRange,
                        replacement: "",
                        selection: NSRange(location: link.fullRange.location, length: 0)
                    )
                }
                return MarkdownEdit(
                    range: wordRange,
                    replacement: "",
                    selection: NSRange(location: wordRange.location, length: 0)
                )
            }
            for (match, delimiter) in boldSpans.map({ ($0, "**") }) + italicSpans.map({ ($0, "*") }) {
                let label = match.range(at: 1)
                if range.location >= NSMaxRange(label) && NSMaxRange(range) == NSMaxRange(match.range) {
                    let wordRange = trailingWordRange(in: label)
                    return editReplacingInsideStyledSpan(
                        fullRange: match.range,
                        labelRange: label,
                        delimiter: delimiter,
                        deleteRange: wordRange,
                        replacementText: "",
                        enclosingLink: nil
                    )
                }
            }
        }

        // Direct single-span edit inside one standard Markdown link.
        if let link = linkSpans.first(where: {
            !$0.isBareFileLink && range.location >= $0.fullRange.location && NSMaxRange(range) <= NSMaxRange($0.fullRange)
        }) {
            let coversLabel = range.location <= link.labelRange.location && NSMaxRange(range) >= NSMaxRange(link.labelRange)
            if coversLabel {
                let safeInlineLabel = !text.isEmpty
                    && !text.contains("[")
                    && !text.contains("]")
                    && !text.contains("\n")
                    && !text.contains("\r")
                if range == link.labelRange && safeInlineLabel {
                    return MarkdownEdit(
                        range: link.labelRange,
                        replacement: text,
                        selection: NSRange(location: link.labelRange.location + text.utf16.count, length: 0)
                    )
                }
                return MarkdownEdit(
                    range: link.fullRange,
                    replacement: text,
                    selection: NSRange(location: link.fullRange.location + text.utf16.count, length: 0)
                )
            }
            if range.location >= link.labelRange.location && NSMaxRange(range) <= NSMaxRange(link.labelRange) {
                return nil
            }
        }

        // Direct single-span edit inside one bold or italic span.
        for (match, delimiter) in boldSpans.map({ ($0, "**") }) + italicSpans.map({ ($0, "*") }) {
            let full = match.range
            let label = match.range(at: 1)
            guard range.location >= full.location && NSMaxRange(range) <= NSMaxRange(full) else { continue }
            let enclosingLink = linkSpans.first(where: {
                !$0.isBareFileLink && full.location >= $0.labelRange.location && NSMaxRange(full) <= NSMaxRange($0.labelRange)
            })
            let coversLabel = range.location <= label.location && NSMaxRange(range) >= NSMaxRange(label)
            if coversLabel {
                if range == label && !text.isEmpty {
                    return editReplacingInsideStyledSpan(
                        fullRange: full,
                        labelRange: label,
                        delimiter: delimiter,
                        deleteRange: label,
                        replacementText: text,
                        enclosingLink: enclosingLink
                    )
                }
                let deleteRange = (enclosingLink != nil && full == enclosingLink?.labelRange && text.isEmpty)
                    ? enclosingLink!.fullRange
                    : full
                return MarkdownEdit(
                    range: deleteRange,
                    replacement: text,
                    selection: NSRange(location: deleteRange.location + text.utf16.count, length: 0)
                )
            }
            let clampedStart = max(label.location, range.location)
            let clampedEnd = min(NSMaxRange(label), NSMaxRange(range))
            if clampedStart < clampedEnd {
                return editReplacingInsideStyledSpan(
                    fullRange: full,
                    labelRange: label,
                    delimiter: delimiter,
                    deleteRange: NSRange(location: clampedStart, length: clampedEnd - clampedStart),
                    replacementText: text,
                    enclosingLink: enclosingLink
                )
            }
        }

        // General multi-span / cross-boundary range edit:
        // Expand atomic spans & rebuild any partially-crossed links/bold/italic so no orphaned syntax remains.
        var editStart = range.location
        var editEnd = NSMaxRange(range)
        var leftPrefix = ""
        var rightSuffix = ""
        var touchedHiddenSyntax = false

        // Expand over any overlapped atomic spans.
        var expanded = true
        while expanded {
            expanded = false
            let current = NSRange(location: editStart, length: editEnd - editStart)

            for widget in context.renderedWidgetRanges where NSIntersectionRange(current, widget.fullRange).length > 0 {
                let target = widget.lineRange.length > 0 ? widget.lineRange : widget.fullRange
                if target.location < editStart || NSMaxRange(target) > editEnd {
                    editStart = min(editStart, target.location)
                    editEnd = max(editEnd, NSMaxRange(target))
                    touchedHiddenSyntax = true
                    expanded = true
                }
            }
            for img in imageSpans where NSIntersectionRange(current, img.fullRange).length > 0 {
                let spansLines = source.substring(with: current).contains("\n")
                let target = (img.isStandaloneLine && (spansLines || (editStart <= img.fullRange.location && editEnd >= NSMaxRange(img.fullRange))))
                    ? img.lineRange
                    : img.fullRange
                if target.location < editStart || NSMaxRange(target) > editEnd {
                    editStart = min(editStart, target.location)
                    editEnd = max(editEnd, NSMaxRange(target))
                    touchedHiddenSyntax = true
                    expanded = true
                }
            }
            for mention in mentionSpans where NSIntersectionRange(current, mention.range).length > 0 {
                if mention.range.location < editStart || NSMaxRange(mention.range) > editEnd {
                    editStart = min(editStart, mention.range.location)
                    editEnd = max(editEnd, NSMaxRange(mention.range))
                    touchedHiddenSyntax = true
                    expanded = true
                }
            }
            for bareLink in linkSpans where bareLink.isBareFileLink && NSIntersectionRange(current, bareLink.fullRange).length > 0 {
                if bareLink.fullRange.location < editStart || NSMaxRange(bareLink.fullRange) > editEnd {
                    editStart = min(editStart, bareLink.fullRange.location)
                    editEnd = max(editEnd, NSMaxRange(bareLink.fullRange))
                    touchedHiddenSyntax = true
                    expanded = true
                }
            }
        }

        // Check if editStart splits a standard link or bold/italic span.
        if let leftLink = linkSpans.first(where: {
            !$0.isBareFileLink && editStart > $0.fullRange.location && editStart < NSMaxRange($0.fullRange)
        }) {
            touchedHiddenSyntax = true
            let survivingLen = max(0, min(editStart, NSMaxRange(leftLink.labelRange)) - leftLink.labelRange.location)
            if survivingLen > 0 {
                let surviving = source.substring(with: NSRange(location: leftLink.labelRange.location, length: survivingLen))
                if !surviving.trimmingCharacters(in: .whitespaces).isEmpty {
                    leftPrefix = "[\(surviving)](\(leftLink.target))"
                }
            }
            editStart = leftLink.fullRange.location
            if editEnd < NSMaxRange(leftLink.fullRange) {
                editEnd = NSMaxRange(leftLink.fullRange)
            }
        } else if let leftStyled = styledSpanContaining(location: editStart, includeEnd: false) {
            touchedHiddenSyntax = true
            let survivingLen = max(0, min(editStart, NSMaxRange(leftStyled.labelRange)) - leftStyled.labelRange.location)
            if survivingLen > 0 {
                let surviving = source.substring(with: NSRange(location: leftStyled.labelRange.location, length: survivingLen))
                leftPrefix = Self.wrapPreservingWhitespace(surviving, delimiter: leftStyled.delimiter)
            }
            editStart = leftStyled.fullRange.location
            if editEnd < NSMaxRange(leftStyled.fullRange) {
                editEnd = NSMaxRange(leftStyled.fullRange)
            }
        }

        // Check if editEnd splits a standard link or bold/italic span.
        if let rightLink = linkSpans.first(where: {
            !$0.isBareFileLink && editEnd > $0.fullRange.location && editEnd < NSMaxRange($0.fullRange)
        }) {
            touchedHiddenSyntax = true
            let survivingStart = max(editEnd, rightLink.labelRange.location)
            let survivingLen = max(0, NSMaxRange(rightLink.labelRange) - survivingStart)
            if survivingLen > 0 {
                let surviving = source.substring(with: NSRange(location: survivingStart, length: survivingLen))
                if !surviving.trimmingCharacters(in: .whitespaces).isEmpty {
                    rightSuffix = "[\(surviving)](\(rightLink.target))"
                }
            }
            editEnd = NSMaxRange(rightLink.fullRange)
        } else if let rightStyled = styledSpanContaining(location: editEnd, includeEnd: false) {
            touchedHiddenSyntax = true
            let survivingStart = max(editEnd, rightStyled.labelRange.location)
            let survivingLen = max(0, NSMaxRange(rightStyled.labelRange) - survivingStart)
            if survivingLen > 0 {
                let surviving = source.substring(with: NSRange(location: survivingStart, length: survivingLen))
                rightSuffix = Self.wrapPreservingWhitespace(surviving, delimiter: rightStyled.delimiter)
            }
            editEnd = NSMaxRange(rightStyled.fullRange)
        }

        // Expand if range partially slices a heading marker or list prefix.
        let currentSpan = NSRange(location: editStart, length: editEnd - editStart)
        if let heading = headings.first(where: {
            NSIntersectionRange(currentSpan, NSRange(location: $0.line.location, length: $0.content.location - $0.line.location)).length > 0
        }) {
            if editStart > heading.line.location && editStart < heading.content.location {
                editStart = heading.line.location
                touchedHiddenSyntax = true
            }
            if editEnd > heading.line.location && editEnd < heading.content.location {
                editEnd = heading.content.location
                touchedHiddenSyntax = true
            }
        }
        if let item = listItems.first(where: {
            NSIntersectionRange(currentSpan, NSRange(location: $0.line.location, length: NSMaxRange($0.prefix) - $0.line.location)).length > 0
        }) {
            if editStart > item.line.location && editStart < NSMaxRange(item.prefix) {
                editStart = item.line.location
                touchedHiddenSyntax = true
            }
            if editEnd > item.line.location && editEnd < NSMaxRange(item.prefix) {
                editEnd = NSMaxRange(item.prefix)
                touchedHiddenSyntax = true
            }
        }

        guard touchedHiddenSyntax else { return nil }
        let replacement = leftPrefix + text + rightSuffix
        let caret = editStart + (leftPrefix as NSString).length + (text as NSString).length
        return MarkdownEdit(
            range: NSRange(location: editStart, length: editEnd - editStart),
            replacement: replacement,
            selection: NSRange(location: caret, length: 0)
        )
    }

    private func trailingWordRange(in range: NSRange) -> NSRange {
        guard range.length > 0 else { return range }
        let end = NSMaxRange(range)
        var cursor = end
        // Skip trailing whitespace
        while cursor > range.location {
            let charRange = source.rangeOfComposedCharacterSequence(at: cursor - 1)
            let s = source.substring(with: charRange)
            if s.trimmingCharacters(in: .whitespaces).isEmpty {
                cursor = charRange.location
            } else {
                break
            }
        }
        // Consume word characters
        while cursor > range.location {
            let charRange = source.rangeOfComposedCharacterSequence(at: cursor - 1)
            let s = source.substring(with: charRange)
            if s.trimmingCharacters(in: .whitespaces).isEmpty {
                break
            }
            cursor = charRange.location
        }
        return NSRange(location: max(range.location, cursor), length: end - max(range.location, cursor))
    }

    private static func wrapPreservingWhitespace(_ text: String, delimiter: String) -> String {
        let leadingWS = String(text.prefix { $0 == " " || $0 == "\t" })
        let withoutLeading = String(text.dropFirst(leadingWS.count))
        let trailingWS = String(withoutLeading.reversed().prefix { $0 == " " || $0 == "\t" }.reversed())
        let core = String(withoutLeading.dropLast(trailingWS.count))
        guard !core.isEmpty else { return text }
        let invalid = core.hasPrefix("*") || core.hasSuffix("*") || core.contains("\n") || core.contains("\r")
            || (delimiter == "*" && core.contains("*"))
            || (delimiter == "**" && core.contains("**"))
        if invalid { return text }
        return leadingWS + delimiter + core + delimiter + trailingWS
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

    func cycleHeadingEdit(at selection: NSRange) -> MarkdownEdit? {
        guard contains(selection) else { return nil }
        let line = source.lineRange(for: NSRange(location: selection.location, length: 0))
        let inlineRanges = Set(codeSpans.map(\.range))
        let fencedRanges = literalRanges.filter { !inlineRanges.contains($0) }
        guard !fencedRanges.contains(where: { NSLocationInRange(line.location, $0) }) else {
            return nil
        }

        let oldPrefixRange: NSRange
        let replacementPrefix: String

        if let heading = headings.first(where: { $0.line.location == line.location }) {
            oldPrefixRange = NSRange(
                location: heading.line.location,
                length: heading.content.location - heading.line.location
            )
            switch heading.level {
            case 1: replacementPrefix = "## "
            case 2: replacementPrefix = "### "
            default: replacementPrefix = ""
            }
        } else if let item = listItems.first(where: { $0.line.location == line.location }) {
            oldPrefixRange = NSRange(
                location: item.line.location,
                length: NSMaxRange(item.prefix) - item.line.location
            )
            replacementPrefix = "# "
        } else {
            oldPrefixRange = NSRange(location: line.location, length: 0)
            replacementPrefix = "# "
        }

        let newPrefixLen = (replacementPrefix as NSString).length
        let oldPrefixEnd = NSMaxRange(oldPrefixRange)
        func map(_ pos: Int) -> Int {
            if pos <= oldPrefixEnd {
                return oldPrefixRange.location + newPrefixLen
            }
            return pos + (newPrefixLen - oldPrefixRange.length)
        }
        let start = map(selection.location)
        let end = map(NSMaxRange(selection))
        return MarkdownEdit(
            range: oldPrefixRange,
            replacement: replacementPrefix,
            selection: NSRange(location: start, length: max(0, end - start))
        )
    }

    static func appendItems(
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

    static func directoryLinkItem(from sourcePath: String, entry: WorkspaceEntrySummary) -> String {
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

    static func synthesizedDirectoryBody(
        forDocumentPath documentPath: String,
        descendants: [WorkspaceEntrySummary]
    ) -> String {
        let heading = "# \(WorkspacePath.displayName(for: documentPath))\n\n"
        guard !descendants.isEmpty else { return heading }
        let lines = descendants.map { "- \(directoryLinkItem(from: documentPath, entry: $0))" }
        return heading + lines.joined(separator: "\n")
    }

    /// When typing plain single-line text into an empty document (e.g. a brand-new note),
    /// auto-prefixes `# ` so the first line is saved as an explicit Markdown H1 title.
    static func autoTitleEditForEmptyDocument(replacing range: NSRange, with text: String) -> MarkdownEdit? {
        guard range.location == 0, range.length == 0 else { return nil }
        guard !text.isEmpty, !text.contains("\n"), !text.contains("\r") else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        guard let first = trimmed.first, !["#", "-", "*", "+", ">", "`"].contains(first) else {
            return nil
        }
        let prefixed = "# \(text)"
        return MarkdownEdit(
            range: range,
            replacement: prefixed,
            selection: NSRange(location: (prefixed as NSString).length, length: 0)
        )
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
            + imageSpans.map(\.fullRange)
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

        // Also guard inside an empty or in-progress Markdown link destination such as `[label](|)` or `[label](|`.
        let line = source.lineRange(for: NSRange(location: min(range.location, source.length), length: 0))
        let beforeLen = range.location - line.location
        if beforeLen >= 2 {
            let before = source.substring(with: NSRange(location: line.location, length: beforeLen))
            if Self.isInsideMarkdownLinkDestination(before) {
                return true
            }
        }

        return false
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
}

// MARK: - Smart URL Paste

enum SmartURLPaste {
    enum PasteDecision: Equatable {
        case wrapSelection(MarkdownEdit)
        case insertBareURL(edit: MarkdownEdit, urlRange: NSRange, url: URL)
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

    static func normalizedHTTPURL(from raw: String) -> URL? {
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

    static func isPublicFetchableURL(_ url: URL) -> Bool {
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

    static func formatMarkdownLink(label: String, url: String) -> String {
        let collapsed = collapseWhitespace(label)
        let escapedLabel = collapsed
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
        let encodedURL = encodeMarkdownDestinationURL(url)
        return "[\(escapedLabel)](\(encodedURL))"
    }

    static func decidePaste(in document: NoteMarkdown, selection: NSRange, pastedText: String) -> PasteDecision {
        guard document.contains(selection) else { return .passthrough }
        guard let url = normalizedHTTPURL(from: pastedText) else { return .passthrough }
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
            guard normalizedHTTPURL(from: core) == nil else { return .passthrough }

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

        let insertedLength = (urlString as NSString).length
        let urlRange = NSRange(location: selection.location, length: insertedLength)
        let edit = MarkdownEdit(
            range: selection,
            replacement: urlString,
            selection: NSRange(location: selection.location + insertedLength, length: 0)
        )
        return .insertBareURL(edit: edit, urlRange: urlRange, url: url)
    }

    static func extractHTMLTitle(from html: String) -> String? {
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

    static func upgradeBareURLEdit(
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
