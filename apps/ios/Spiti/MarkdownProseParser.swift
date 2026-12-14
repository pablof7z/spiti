import Foundation
import Markdown
import UIKit

// MARK: - Inline Traits

struct MarkdownInlineTraits: OptionSet, Equatable, Hashable {
    let rawValue: Int

    static let bold = MarkdownInlineTraits(rawValue: 1 << 0)
    static let italic = MarkdownInlineTraits(rawValue: 1 << 1)
    static let strikethrough = MarkdownInlineTraits(rawValue: 1 << 2)
}

// MARK: - Read-Mode AST Models

enum MarkdownTableAlignment: Equatable {
    case left
    case center
    case right
}

struct MarkdownReadTableCell: Equatable, Identifiable {
    let id: Int
    let inlines: [MarkdownReadInline]
    let colspan: Int
    let rowspan: Int
}

struct MarkdownReadListItem: Equatable, Identifiable {
    let id: Int
    let blocks: [MarkdownReadBlock]
    var sourceLines: Range<Int>? = nil
    var extraLeadingBlankLines: Int = 0
}

enum MarkdownReadInline: Equatable {
    case text(String, traits: MarkdownInlineTraits)
    case code(String)
    case link(target: String, label: String, explicitAlias: String?, usesWikilink: Bool, traits: MarkdownInlineTraits)
    case hashtag(tag: String, displayText: String, traits: MarkdownInlineTraits)
    case softBreak
    case lineBreak
}

enum MarkdownReadBlock: Equatable, Identifiable {
    case heading(id: Int, level: Int, inlines: [MarkdownReadInline])
    case paragraph(id: Int, inlines: [MarkdownReadInline])
    case blockquote(id: Int, children: [MarkdownReadBlock])
    case unorderedList(id: Int, items: [MarkdownReadListItem])
    case orderedList(id: Int, startIndex: Int, items: [MarkdownReadListItem])
    case table(id: Int, alignments: [MarkdownTableAlignment], header: [MarkdownReadTableCell], rows: [[MarkdownReadTableCell]])
    case codeBlock(id: Int, language: String?, code: String)
    case thematicBreak(id: Int)
    case rawHTML(id: Int, text: String)
    case blankLines(id: Int, count: Int)

    var id: Int {
        switch self {
        case .heading(let id, _, _),
             .paragraph(let id, _),
             .blockquote(let id, _),
             .unorderedList(let id, _),
             .orderedList(let id, _, _),
             .table(let id, _, _, _),
             .codeBlock(let id, _, _),
             .thematicBreak(let id),
             .rawHTML(let id, _),
             .blankLines(let id, _):
            return id
        }
    }
}

// MARK: - UTF-8 Byte Column to UTF-16 NSRange Mapper

struct UTF8ToUTF16SourceMapper {
    private struct LineMeta {
        let utf16Start: Int
        let utf8ToUTF16: [Int]
    }

    private let lines: [LineMeta]
    let totalUTF16Length: Int

    init(source: String) {
        self.totalUTF16Length = source.utf16.count
        var result: [LineMeta] = []
        var lineStart = 0
        var lineLength = 0
        var offsets = [0]
        var followsCarriageReturn = false
        for scalar in source.unicodeScalars {
            if scalar == "\r" || scalar == "\n" {
                if !(scalar == "\n" && followsCarriageReturn) {
                    result.append(LineMeta(utf16Start: lineStart, utf8ToUTF16: offsets))
                    lineStart += lineLength
                    lineLength = 0
                    offsets = [0]
                }
                lineStart += 1
                followsCarriageReturn = scalar == "\r"
            } else {
                followsCarriageReturn = false
                offsets.append(contentsOf: repeatElement(lineLength, count: scalar.utf8.count - 1))
                lineLength += scalar.utf16.count
                offsets.append(lineLength)
            }
        }
        result.append(LineMeta(utf16Start: lineStart, utf8ToUTF16: offsets))
        self.lines = result
    }

    func utf16Offset(for location: SourceLocation) -> Int {
        let lineIdx = location.line - 1
        guard lineIdx >= 0 else { return 0 }
        guard lineIdx < lines.count else { return totalUTF16Length }
        let meta = lines[lineIdx]
        let byteCol = max(0, location.column - 1)
        let clampedCol = min(byteCol, meta.utf8ToUTF16.count - 1)
        return min(totalUTF16Length, meta.utf16Start + meta.utf8ToUTF16[clampedCol])
    }

    func nsRange(for range: SourceRange) -> NSRange {
        let start = utf16Offset(for: range.lowerBound)
        let end = max(start, utf16Offset(for: range.upperBound))
        return NSRange(location: start, length: end - start)
    }
}

// MARK: - Code-Aware Wikilink Masking

fileprivate struct MaskedWikilink {
    let target: String
    let explicitAlias: String?
    let fallbackLabel: String
    let originalRange: NSRange
}

private struct ParserInput {
    struct Replacement {
        let range: NSRange
        let text: String
    }

    let text: String
    private let replacements: [Replacement]

    init(_ source: String, replacements: [Replacement] = []) {
        self.replacements = replacements.sorted { $0.range.location < $1.range.location }
        if self.replacements.isEmpty {
            self.text = source
        } else {
            let text = NSMutableString(string: source)
            for edit in self.replacements.reversed() {
                text.replaceCharacters(in: edit.range, with: edit.text)
            }
            self.text = text as String
        }
    }

    var hasReplacements: Bool { !replacements.isEmpty }

    func forward(_ range: NSRange) -> NSRange {
        guard !replacements.isEmpty else { return range }
        var delta = 0
        for edit in replacements {
            if NSMaxRange(edit.range) <= range.location {
                delta += edit.text.utf16.count - edit.range.length
            } else {
                break
            }
        }
        return NSRange(location: range.location + delta, length: range.length)
    }

    func restore(_ range: NSRange) -> NSRange? {
        func offset(_ parsedOffset: Int) -> Int? {
            var delta = 0
            for edit in replacements {
                let start = edit.range.location + delta
                let end = start + edit.text.utf16.count
                if parsedOffset <= start { return parsedOffset - delta }
                if parsedOffset < end { return nil }
                delta += edit.text.utf16.count - edit.range.length
            }
            return parsedOffset - delta
        }
        guard let start = offset(range.location), let end = offset(NSMaxRange(range)) else { return nil }
        return NSRange(location: start, length: end - start)
    }
}

fileprivate struct PreparedMarkdown {
    let document: Document
    let parsedSource: String
    let mapper: UTF8ToUTF16SourceMapper
    let linksByToken: [String: MaskedWikilink]
    private let wikiInput: ParserInput
    private let normalizedInput: ParserInput

    fileprivate init(
        wikiInput: ParserInput,
        normalizedInput: ParserInput,
        linksByToken: [String: MaskedWikilink],
        reusedParse: (document: Document, mapper: UTF8ToUTF16SourceMapper)? = nil
    ) {
        self.wikiInput = wikiInput
        self.normalizedInput = normalizedInput
        self.linksByToken = linksByToken
        self.parsedSource = normalizedInput.text
        if let reusedParse, !wikiInput.hasReplacements, !normalizedInput.hasReplacements {
            self.mapper = reusedParse.mapper
            self.document = reusedParse.document
        } else {
            self.mapper = UTF8ToUTF16SourceMapper(source: normalizedInput.text)
            self.document = Document(parsing: normalizedInput.text, options: [.disableSmartOpts])
        }
    }

    func originalRange(_ range: NSRange) -> NSRange? {
        normalizedInput.restore(range).flatMap(wikiInput.restore)
    }

    func originalRange(_ range: SourceRange?) -> NSRange? {
        range.flatMap { originalRange(mapper.nsRange(for: $0)) }
    }
}

// MARK: - Markdown Prose Parser (swift-markdown / cmark-gfm)

enum MarkdownProseParser {
    private static let linkDetector: NSDataDetector? = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.link.rawValue
    )

    private static let wikilinkTokenRegex = try! NSRegularExpression(
        pattern: #"SPITIWIKILINK(\d+)END"#
    )

    static func parseReadBlocks(_ markdown: String) -> [MarkdownReadBlock] {
        guard !markdown.isEmpty else { return [] }

        let prepared = prepare(markdown)
        let normalizedSource = prepared.parsedSource
        let document = prepared.document
        let mapper = prepared.mapper

        // Compute valid hashtag ranges on the whole masked source (matching WorkspaceIndex semantics),
        // then filter out any span inside code, links, or wikilinks.
        let excludedRanges = collectExcludedHashtagRanges(in: document, mapper: mapper)
        let validTagRanges: [NSRange: String] = {
            var map: [NSRange: String] = [:]
            for span in WorkspaceHashtags.spans(in: normalizedSource) {
                if excludedRanges.contains(where: { NSIntersectionRange($0, span.range).length > 0 }) {
                    continue
                }
                map[span.range] = span.tag
            }
            return map
        }()

        let sourceLines = splitLines(normalizedSource)

        var nextID = 0
        func makeID() -> Int {
            defer { nextID += 1 }
            return nextID
        }

        func convertBlocks(_ children: MarkupChildren, insideBlockQuote: Bool = false) -> [MarkdownReadBlock] {
            var blocks: [MarkdownReadBlock] = []
            var previousChild: Markup?
            for child in children {
                if let previous = previousChild {
                    let extra = extraBlankLines(
                        after: previous,
                        before: child,
                        in: sourceLines,
                        insideBlockQuote: insideBlockQuote
                    )
                    if extra > 0 {
                        blocks.append(.blankLines(id: makeID(), count: extra))
                    }
                }
                previousChild = child
                switch child {
                case let heading as Heading:
                    let inlines = convertInlines(heading.children, traits: [])
                    blocks.append(.heading(id: makeID(), level: heading.level, inlines: inlines))

                case let paragraph as Paragraph:
                    let inlines = convertInlines(paragraph.children, traits: [])
                    blocks.append(.paragraph(id: makeID(), inlines: inlines))

                case let quote as BlockQuote:
                    let nested = convertBlocks(quote.children, insideBlockQuote: true)
                    blocks.append(.blockquote(id: makeID(), children: nested))

                case let list as UnorderedList:
                    var items: [MarkdownReadListItem] = []
                    var previousItem: ListItem?
                    for item in list.listItems {
                        let extra = previousItem.map {
                            extraBlankLines(
                                after: $0,
                                before: item,
                                in: sourceLines,
                                insideBlockQuote: insideBlockQuote
                            )
                        } ?? 0
                        previousItem = item
                        items.append(MarkdownReadListItem(
                            id: makeID(),
                            blocks: convertBlocks(item.children, insideBlockQuote: insideBlockQuote),
                            sourceLines: item.range.map { ($0.lowerBound.line - 1)..<$0.upperBound.line },
                            extraLeadingBlankLines: extra
                        ))
                    }
                    blocks.append(.unorderedList(id: makeID(), items: items))

                case let list as OrderedList:
                    var items: [MarkdownReadListItem] = []
                    var previousItem: ListItem?
                    for item in list.listItems {
                        let extra = previousItem.map {
                            extraBlankLines(
                                after: $0,
                                before: item,
                                in: sourceLines,
                                insideBlockQuote: insideBlockQuote
                            )
                        } ?? 0
                        previousItem = item
                        items.append(MarkdownReadListItem(
                            id: makeID(),
                            blocks: convertBlocks(item.children, insideBlockQuote: insideBlockQuote),
                            extraLeadingBlankLines: extra
                        ))
                    }
                    blocks.append(.orderedList(id: makeID(), startIndex: Int(list.startIndex), items: items))

                case let table as Table:
                    let alignments: [MarkdownTableAlignment] = table.columnAlignments.map { alignment in
                        switch alignment {
                        case .center: return .center
                        case .right: return .right
                        case .left, .none: return .left
                        }
                    }
                    let headerCells = convertTableCells(table.head.cells)
                    let bodyRows: [[MarkdownReadTableCell]] = table.body.rows.map { row in
                        convertTableCells(row.cells)
                    }
                    blocks.append(.table(id: makeID(), alignments: alignments, header: headerCells, rows: bodyRows))

                case let codeBlock as CodeBlock:
                    let trimmedCode = codeBlock.code.hasSuffix("\n")
                        ? String(codeBlock.code.dropLast())
                        : codeBlock.code
                    let lang = codeBlock.language?.trimmingCharacters(in: .whitespacesAndNewlines)
                    blocks.append(.codeBlock(id: makeID(), language: lang?.isEmpty == false ? lang : nil, code: trimmedCode))

                case is ThematicBreak:
                    blocks.append(.thematicBreak(id: makeID()))

                case let html as HTMLBlock:
                    blocks.append(.rawHTML(id: makeID(), text: html.rawHTML.trimmingCharacters(in: .newlines)))

                default:
                    let text = child.format().trimmingCharacters(in: .newlines)
                    if !text.isEmpty {
                        blocks.append(.paragraph(id: makeID(), inlines: [.text(text, traits: [])]))
                    }
                }
            }
            return blocks
        }

        func convertTableCells(_ cells: LazyMapSequence<MarkupChildren, Table.Cell>) -> [MarkdownReadTableCell] {
            var result: [MarkdownReadTableCell] = []
            for cell in cells {
                // Skip phantom merged cells emitted by CMARK_OPT_TABLE_SPANS (colspan == 0 or rowspan == 0)
                guard cell.colspan > 0 && cell.rowspan > 0 else { continue }
                result.append(MarkdownReadTableCell(
                    id: makeID(),
                    inlines: convertInlines(cell.children, traits: []),
                    colspan: Int(cell.colspan),
                    rowspan: Int(cell.rowspan)
                ))
            }
            return result
        }

        func convertInlines(_ children: MarkupChildren, traits: MarkdownInlineTraits) -> [MarkdownReadInline] {
            var result: [MarkdownReadInline] = []
            for child in children {
                switch child {
                case let text as Markdown.Text:
                    let nodeRange = text.range.map { mapper.nsRange(for: $0) }
                    result.append(contentsOf: splitPlainText(
                        text.string,
                        nodeSourceRange: nodeRange,
                        traits: traits
                    ))

                case let strong as Strong:
                    result.append(contentsOf: convertInlines(strong.children, traits: traits.union(.bold)))

                case let emphasis as Emphasis:
                    result.append(contentsOf: convertInlines(emphasis.children, traits: traits.union(.italic)))

                case let strike as Strikethrough:
                    result.append(contentsOf: convertInlines(strike.children, traits: traits.union(.strikethrough)))

                case let inlineCode as InlineCode:
                    result.append(.code(inlineCode.code))

                case let link as Markdown.Link:
                    let dest = link.destination ?? ""
                    let label = restoreWikilinksPlain(in: link.plainText, linksByToken: prepared.linksByToken)
                    let display = label.isEmpty ? dest : label
                    result.append(.link(
                        target: dest,
                        label: display,
                        explicitAlias: nil,
                        usesWikilink: false,
                        traits: traits
                    ))

                case let image as Markdown.Image:
                    let alt = image.plainText
                    let label = alt.isEmpty ? (image.source ?? "Image") : alt
                    result.append(.text("[\(label)]", traits: traits))

                case is SoftBreak:
                    result.append(.softBreak)

                case is LineBreak:
                    result.append(.lineBreak)

                case let inlineHTML as InlineHTML:
                    result.append(.text(inlineHTML.rawHTML, traits: traits))

                default:
                    result.append(.text(child.format(), traits: traits))
                }
            }
            return result
        }

        func splitPlainText(
            _ text: String,
            nodeSourceRange: NSRange?,
            traits: MarkdownInlineTraits
        ) -> [MarkdownReadInline] {
            guard !text.isEmpty else { return [] }

            // Collect wikilink placeholder matches inside this leaf Text node
            let ns = text as NSString
            let full = NSRange(location: 0, length: ns.length)
            let wikiMatches = wikilinkTokenRegex.matches(in: text, range: full)

            if wikiMatches.isEmpty {
                return splitTagsAndAutolinks(text, nodeSourceRange: nodeSourceRange, localOffsetInNode: 0, traits: traits)
            }

            var out: [MarkdownReadInline] = []
            var cursor = 0
            for match in wikiMatches {
                if match.range.location > cursor {
                    let prefixRange = NSRange(location: cursor, length: match.range.location - cursor)
                    let prefix = ns.substring(with: prefixRange)
                    out.append(contentsOf: splitTagsAndAutolinks(
                        prefix,
                        nodeSourceRange: nodeSourceRange,
                        localOffsetInNode: cursor,
                        traits: traits
                    ))
                }
                let token = ns.substring(with: match.range)
                if let wiki = prepared.linksByToken[token] {
                    out.append(.link(
                        target: wiki.target,
                        label: wiki.fallbackLabel,
                        explicitAlias: wiki.explicitAlias,
                        usesWikilink: true,
                        traits: traits
                    ))
                } else {
                    out.append(.text(token, traits: traits))
                }
                cursor = NSMaxRange(match.range)
            }
            if cursor < ns.length {
                let tail = ns.substring(from: cursor)
                out.append(contentsOf: splitTagsAndAutolinks(
                    tail,
                    nodeSourceRange: nodeSourceRange,
                    localOffsetInNode: cursor,
                    traits: traits
                ))
            }
            return out
        }

        func splitTagsAndAutolinks(
            _ text: String,
            nodeSourceRange: NSRange?,
            localOffsetInNode: Int,
            traits: MarkdownInlineTraits
        ) -> [MarkdownReadInline] {
            guard !text.isEmpty else { return [] }
            let ns = text as NSString
            let full = NSRange(location: 0, length: ns.length)

            struct SpanToken {
                let range: NSRange
                let inline: MarkdownReadInline
            }

            var tokens: [SpanToken] = []

            // 1. Whole-block verified hashtags falling inside this slice
            if let nodeSourceRange {
                let sliceStart = nodeSourceRange.location + localOffsetInNode
                let sliceRange = NSRange(location: sliceStart, length: ns.length)
                for (globalRange, tag) in validTagRanges {
                    let intersection = NSIntersectionRange(globalRange, sliceRange)
                    if intersection.length == globalRange.length {
                        let localRange = NSRange(location: globalRange.location - sliceStart, length: globalRange.length)
                        if NSMaxRange(localRange) <= ns.length {
                            let display = ns.substring(with: localRange)
                            tokens.append(SpanToken(range: localRange, inline: .hashtag(tag: tag, displayText: display, traits: traits)))
                        }
                    }
                }
            }

            // 2. Bare URL / email autolinks via NSDataDetector (cmark-gfm autolink extension isn't attached by swift-markdown)
            if let detector = linkDetector {
                for match in detector.matches(in: text, options: [], range: full) {
                    guard let url = match.url else { continue }
                    let overlaps = tokens.contains { NSIntersectionRange($0.range, match.range).length > 0 }
                    if overlaps { continue }
                    let raw = ns.substring(with: match.range)
                    tokens.append(SpanToken(
                        range: match.range,
                        inline: .link(
                            target: url.absoluteString,
                            label: raw,
                            explicitAlias: nil,
                            usesWikilink: false,
                            traits: traits
                        )
                    ))
                }
            }

            guard !tokens.isEmpty else {
                return [.text(text, traits: traits)]
            }

            tokens.sort { $0.range.location < $1.range.location }
            var out: [MarkdownReadInline] = []
            var cursor = 0
            for token in tokens {
                if token.range.location < cursor { continue }
                if token.range.location > cursor {
                    out.append(.text(ns.substring(with: NSRange(location: cursor, length: token.range.location - cursor)), traits: traits))
                }
                out.append(token.inline)
                cursor = NSMaxRange(token.range)
            }
            if cursor < ns.length {
                out.append(.text(ns.substring(from: cursor), traits: traits))
            }
            return out
        }

        return convertBlocks(document.children)
    }

    private static func splitLines(_ source: String) -> [Substring] {
        var lines: [Substring] = []
        var start = source.startIndex
        var index = start
        while index < source.endIndex {
            let ch = source[index]
            if ch == "\r\n" || ch == "\n" || ch == "\r" {
                lines.append(source[start..<index])
                index = source.index(after: index)
                start = index
            } else {
                index = source.index(after: index)
            }
        }
        lines.append(source[start..<source.endIndex])
        return lines
    }

    private static func isBlankSourceLine(_ line: Substring, insideBlockQuote: Bool) -> Bool {
        if insideBlockQuote {
            return line.allSatisfy { $0 == " " || $0 == "\t" || $0 == ">" }
        }
        return line.allSatisfy { $0 == " " || $0 == "\t" }
    }

    private static func extraBlankLines(
        after previous: Markup,
        before current: Markup,
        in lines: [Substring],
        insideBlockQuote: Bool
    ) -> Int {
        guard !lines.isEmpty,
              let prevRange = previous.range,
              let currRange = current.range else {
            return 0
        }
        let prevStart = max(1, min(prevRange.lowerBound.line, lines.count))
        var prevEnd = max(prevStart, min(prevRange.upperBound.line, lines.count))
        let currStart = max(1, min(currRange.lowerBound.line, lines.count))

        while prevEnd > prevStart && isBlankSourceLine(lines[prevEnd - 1], insideBlockQuote: insideBlockQuote) {
            prevEnd -= 1
        }
        guard currStart > prevEnd + 1 else { return 0 }

        var maxRun = 0
        var currentRun = 0
        for lineNum in (prevEnd + 1)..<currStart {
            if isBlankSourceLine(lines[lineNum - 1], insideBlockQuote: insideBlockQuote) {
                currentRun += 1
                if currentRun > maxRun {
                    maxRun = currentRun
                }
            } else {
                currentRun = 0
            }
        }
        return max(0, maxRun - 1)
    }

    // MARK: - Wikilink Masking Outside Code Spans & Fences

    fileprivate static func prepare(_ source: String) -> PreparedMarkdown {
        let sourceNS = source as NSString
        let sourceRange = NSRange(location: 0, length: sourceNS.length)
        let wikiMatches: [NSTextCheckingResult] = source.contains("[[")
            ? wikiRegex.matches(in: source, range: sourceRange)
            : []

        var cachedCodeScan: (ranges: [NSRange], document: Document, mapper: UTF8ToUTF16SourceMapper)?
        func literalCodeRangesInSource() -> [NSRange] {
            if let cachedCodeScan { return cachedCodeScan.ranges }
            let scan = scanLiteralCodeRanges(in: source)
            cachedCodeScan = scan
            return scan.ranges
        }

        let (wikiInput, wikilinks): (ParserInput, [String: MaskedWikilink])
        if wikiMatches.isEmpty {
            wikiInput = ParserInput(source)
            wikilinks = [:]
        } else {
            (wikiInput, wikilinks) = maskWikilinksOutsideCode(
                in: source,
                matches: wikiMatches,
                codeRanges: literalCodeRangesInSource()
            )
        }

        let normalizedInput: ParserInput
        let wikiText = wikiInput.text
        if wikiText.contains("](") {
            let wikiNS = wikiText as NSString
            let spacedMatches = spacedMarkdownLinkRegex.matches(
                in: wikiText,
                range: NSRange(location: 0, length: wikiNS.length)
            )
            if spacedMatches.isEmpty {
                normalizedInput = ParserInput(wikiText)
            } else {
                let codeRangesInWikiText = literalCodeRangesInSource().map(wikiInput.forward)
                normalizedInput = normalizeSpacedLinkDestinationsOutsideCode(
                    in: wikiText,
                    matches: spacedMatches,
                    codeRanges: codeRangesInWikiText
                )
            }
        } else {
            normalizedInput = ParserInput(wikiText)
        }

        return PreparedMarkdown(
            wikiInput: wikiInput,
            normalizedInput: normalizedInput,
            linksByToken: wikilinks,
            reusedParse: cachedCodeScan.map { ($0.document, $0.mapper) }
        )
    }

    private static let wikiRegex = try! NSRegularExpression(pattern: #"\[\[([^\]|\r\n]+)(?:\|([^\]\r\n]+))?\]\]"#)

    private static func maskWikilinksOutsideCode(
        in source: String,
        matches: [NSTextCheckingResult],
        codeRanges: [NSRange]
    ) -> (ParserInput, [String: MaskedWikilink]) {
        let ns = source as NSString
        var linksByToken: [String: MaskedWikilink] = [:]
        var replacements: [ParserInput.Replacement] = []
        var counter = 0

        for match in matches {
            if isEscaped(at: match.range.location, in: ns)
                || codeRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                continue
            }
            let target = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            guard !target.isEmpty else { continue }
            let rawAlias = match.range(at: 2).location != NSNotFound
                ? ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
                : nil
            let alias = (rawAlias?.isEmpty == false) ? rawAlias : nil
            let fallback = alias ?? WorkspacePath.displayName(for: target)
            var token: String
            repeat {
                token = "SPITIWIKILINK\(counter)END"
                counter += 1
            } while source.contains(token)
            let entry = MaskedWikilink(
                target: target,
                explicitAlias: alias,
                fallbackLabel: fallback,
                originalRange: match.range
            )
            linksByToken[token] = entry
            replacements.append(.init(range: match.range, text: token))
        }

        return (ParserInput(source, replacements: replacements), linksByToken)
    }

    private static let spacedMarkdownLinkRegex = try! NSRegularExpression(
        pattern: #"(?<!!)\[([^\]\r\n]+)\]\(([^()\r\n<>\"']+\s[^()\r\n<>\"']+)\)"#
    )

    /// Wraps relative Markdown link destinations containing unencoded spaces (e.g. `[This week](this week.md)`)
    /// in CommonMark angle brackets (`<this week.md>`) outside code blocks/spans so `cmark-gfm` parses them as links.
    private static func normalizeSpacedLinkDestinationsOutsideCode(
        in source: String,
        matches: [NSTextCheckingResult],
        codeRanges: [NSRange]
    ) -> ParserInput {
        let ns = source as NSString
        var replacements: [ParserInput.Replacement] = []
        for match in matches {
            if isEscaped(at: match.range.location, in: ns)
                || codeRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                continue
            }
            let destRange = match.range(at: 2)
            let dest = ns.substring(with: destRange)
            let trimmed = dest.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, trimmed.contains(" ") else { continue }
            // Skip external URLs with trailing text/titles rather than relative file paths.
            if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
                continue
            }
            replacements.append(.init(range: destRange, text: "<\(trimmed)>"))
        }
        return ParserInput(source, replacements: replacements)
    }

    private static func isEscaped(at location: Int, in source: NSString) -> Bool {
        var offset = location
        while offset > 0, source.character(at: offset - 1) == 92 {
            offset -= 1
        }
        return (location - offset).isMultiple(of: 2) == false
    }

    private static func scanLiteralCodeRanges(
        in source: String
    ) -> (ranges: [NSRange], document: Document, mapper: UTF8ToUTF16SourceMapper) {
        struct Walker: MarkupWalker {
            let mapper: UTF8ToUTF16SourceMapper
            var ranges: [NSRange] = []

            mutating func visitCodeBlock(_ code: CodeBlock) {
                if let range = code.range { ranges.append(mapper.nsRange(for: range)) }
            }

            mutating func visitInlineCode(_ code: InlineCode) {
                if let range = code.range { ranges.append(mapper.nsRange(for: range)) }
            }

            mutating func visitHTMLBlock(_ html: HTMLBlock) {
                if let range = html.range { ranges.append(mapper.nsRange(for: range)) }
            }

            mutating func visitInlineHTML(_ html: InlineHTML) {
                if let range = html.range { ranges.append(mapper.nsRange(for: range)) }
            }
        }
        let mapper = UTF8ToUTF16SourceMapper(source: source)
        let document = Document(parsing: source, options: [.disableSmartOpts])
        var walker = Walker(mapper: mapper)
        walker.visit(document)
        return (walker.ranges, document, mapper)
    }

    fileprivate static func restoreWikilinksPlain(in text: String, linksByToken: [String: MaskedWikilink]) -> String {
        guard !linksByToken.isEmpty, text.contains("SPITIWIKILINK") else { return text }
        var result = text
        for (token, wiki) in linksByToken {
            result = result.replacingOccurrences(of: token, with: wiki.fallbackLabel)
        }
        return result
    }

    static func collectExcludedHashtagRanges(
        in document: Document,
        mapper: UTF8ToUTF16SourceMapper
    ) -> [NSRange] {
        struct Walker: MarkupWalker {
            let mapper: UTF8ToUTF16SourceMapper
            var excluded: [NSRange] = []

            mutating func visitCodeBlock(_ codeBlock: CodeBlock) {
                if let range = codeBlock.range { excluded.append(mapper.nsRange(for: range)) }
            }

            mutating func visitInlineCode(_ inlineCode: InlineCode) {
                if let range = inlineCode.range { excluded.append(mapper.nsRange(for: range)) }
            }

            mutating func visitLink(_ link: Markdown.Link) {
                if let range = link.range { excluded.append(mapper.nsRange(for: range)) }
            }

            mutating func visitImage(_ image: Markdown.Image) {
                if let range = image.range { excluded.append(mapper.nsRange(for: range)) }
            }

            mutating func visitHTMLBlock(_ html: HTMLBlock) {
                if let range = html.range { excluded.append(mapper.nsRange(for: range)) }
            }

            mutating func visitInlineHTML(_ inlineHTML: InlineHTML) {
                if let range = inlineHTML.range { excluded.append(mapper.nsRange(for: range)) }
            }
        }
        var walker = Walker(mapper: mapper)
        walker.visit(document)
        return walker.excluded
    }
}

// MARK: - Editable Prose Projection

enum MarkdownProseStyler {
    struct StyledLinkRange {
        let range: NSRange
        let sourceRange: NSRange
        let label: String
        let target: String
        let usesWikilink: Bool
    }

    struct StyledResult {
        let attributedText: NSAttributedString
        let projection: MarkdownEditingProjection
        let links: [StyledLinkRange]
        let hashtags: [(range: NSRange, tag: String)]
        let headingSourceRanges: [(range: NSRange, level: Int, delimiters: [NSRange])]
        let strongDelimiters: [MarkdownEditingProjection.Delimiters]
    }

    static func style(
        markdown: String,
        accentColor: UIColor,
        appearance: AppearanceSettings = .default
    ) -> StyledResult {
        let bodyFont = AppearanceTypography.uiFont(
            for: appearance.bodyFont,
            textStyle: .body,
            fontSize: appearance.fontSize
        )
        let monoFont = UIFont.monospacedSystemFont(ofSize: max(11, bodyFont.pointSize - 1.5), weight: .regular)
        let baseParagraph = NSMutableParagraphStyle()
        baseParagraph.lineSpacing = 4
        baseParagraph.paragraphSpacing = 4
        let output = NSMutableAttributedString(string: markdown, attributes: [
            .font: bodyFont,
            .foregroundColor: UIColor.label,
            .paragraphStyle: baseParagraph
        ])

        let source = markdown as NSString
        let prepared = MarkdownProseParser.prepare(markdown)
        var replacements: [MarkdownEditingProjection.Replacement] = []
        var delimiters: [MarkdownEditingProjection.Delimiters] = []
        var strongDelimiters: [MarkdownEditingProjection.Delimiters] = []
        var headings: [(range: NSRange, level: Int, delimiters: [NSRange])] = []
        var links: [(range: NSRange, label: String, target: String, usesWikilink: Bool)] = []
        var excludedForHashtags = MarkdownProseParser.collectExcludedHashtagRanges(
            in: prepared.document,
            mapper: prepared.mapper
        ).compactMap { prepared.originalRange($0) }

        func sourceRange(_ node: Markup) -> NSRange? {
            guard let range = prepared.originalRange(node.range),
                  range.length > 0, NSMaxRange(range) <= source.length else { return nil }
            return range
        }

        func applySymbolicTrait(_ trait: UIFontDescriptor.SymbolicTraits, to range: NSRange) {
            output.enumerateAttribute(.font, in: range, options: []) { value, subRange, _ in
                let current = (value as? UIFont) ?? bodyFont
                let combined = current.fontDescriptor.symbolicTraits.union(trait)
                if let desc = current.fontDescriptor.withSymbolicTraits(combined) {
                    output.addAttribute(.font, value: UIFont(descriptor: desc, size: current.pointSize), range: subRange)
                }
            }
        }

        func hide(_ range: NSRange) {
            guard range.length > 0 else { return }
            replacements.append(.init(range: range, text: ""))
        }

        func pairedMarkers(
            in range: NSRange,
            width: Int,
            acceptsMarker: (String) -> Bool
        ) -> MarkdownEditingProjection.Delimiters? {
            guard range.length > width * 2 else { return nil }
            let opening = NSRange(location: range.location, length: width)
            let closing = NSRange(location: NSMaxRange(range) - width, length: width)
            let marker = source.substring(with: opening)
            guard acceptsMarker(marker), marker == source.substring(with: closing) else { return nil }
            let pair = MarkdownEditingProjection.Delimiters(opening: opening, closing: closing)
            hide(opening)
            hide(closing)
            delimiters.append(pair)
            return pair
        }

        func content(of pair: MarkdownEditingProjection.Delimiters) -> NSRange {
            NSRange(location: NSMaxRange(pair.opening), length: pair.closing.location - NSMaxRange(pair.opening))
        }

        func lineContentEnd(at location: Int) -> Int {
            var end = 0
            source.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: location, length: 0))
            return end
        }

        func headingDetails(_ heading: Heading, range: NSRange) -> (range: NSRange, delimiters: [NSRange])? {
            let firstLineEnd = lineContentEnd(at: range.location)
            let firstLine = source.substring(with: NSRange(location: range.location, length: firstLineEnd - range.location))
            let hashes = firstLine.prefix(while: { $0 == "#" })
            let afterHashes = firstLine.dropFirst(hashes.count)
            if !hashes.isEmpty, hashes.count == heading.level,
               afterHashes.first.map({ $0 == " " || $0 == "\t" }) ?? true {
                let padding = afterHashes.prefix(while: { $0 == " " || $0 == "\t" })
                let prefix = NSRange(location: range.location, length: hashes.utf16.count + padding.utf16.count)
                let suffixStart = max(NSMaxRange(prefix), NSMaxRange(range))
                var markers = [prefix]
                if suffixStart < firstLineEnd {
                    let suffix = NSRange(location: suffixStart, length: firstLineEnd - suffixStart)
                    let trimmed = source.substring(with: suffix).trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty, trimmed.allSatisfy({ $0 == "#" }) {
                        markers.append(suffix)
                    }
                }
                return (NSRange(location: range.location, length: firstLineEnd - range.location), markers)
            }

            // cmark can report the end of a setext heading on the following paragraph.
            // Find the actual underline just after the source line containing the last inline.
            guard let lastInline = heading.children.compactMap(sourceRange).last else { return nil }
            let lastContentEnd = lineContentEnd(at: max(lastInline.location, NSMaxRange(lastInline) - 1))
            let nextLineStart = NSMaxRange(source.lineRange(for: NSRange(location: lastContentEnd, length: 0)))
            guard nextLineStart < source.length else { return nil }
            let underlineEnd = lineContentEnd(at: nextLineStart)
            let underline = source.substring(with: NSRange(location: nextLineStart, length: underlineEnd - nextLineStart))
                .trimmingCharacters(in: .whitespaces)
            let marker: Character = heading.level == 1 ? "=" : "-"
            guard !underline.isEmpty, underline.allSatisfy({ $0 == marker }) else { return nil }
            return (
                NSRange(location: range.location, length: underlineEnd - range.location),
                [NSRange(location: lastContentEnd, length: underlineEnd - lastContentEnd)]
            )
        }

        func registerLink(_ range: NSRange, label: String, target: String, usesWikilink: Bool = false) {
            guard !label.isEmpty, !target.isEmpty else { return }
            replacements.append(.init(range: range, text: label))
            links.append((range, label, target, usesWikilink))
            excludedForHashtags.append(range)
            output.addAttributes([
                .foregroundColor: accentColor,
                .segmentedPillColor: accentColor
            ], range: range)
        }

        func projectEscapes(in text: Markdown.Text) {
            guard let astRange = text.range else { return }
            let parsed = prepared.parsedSource as NSString
            let range = prepared.mapper.nsRange(for: astRange)
            let raw = parsed.substring(with: range)
            guard raw.contains("\\") else { return }

            var offset = range.location
            var escapes: [(range: NSRange, text: String)] = []
            while offset + 1 < NSMaxRange(range) {
                if parsed.character(at: offset) == 92 {
                    let next = parsed.character(at: offset + 1)
                    // CommonMark backslash escapes cover ASCII punctuation.
                    if (33...47).contains(next) || (58...64).contains(next)
                        || (91...96).contains(next) || (123...126).contains(next) {
                        let escaped = NSRange(location: offset, length: 2)
                        let punctuation = parsed.substring(with: NSRange(location: offset + 1, length: 1))
                        escapes.append((escaped, punctuation))
                        offset += 2
                        continue
                    }
                }
                offset += 1
            }
            guard !escapes.isEmpty else { return }
            let decoded = NSMutableString(string: raw)
            for escape in escapes.reversed() {
                decoded.deleteCharacters(in: NSRange(location: escape.range.location - range.location, length: 1))
            }
            // Text nodes can also decode entities. Project only escapes whose ranges produce
            // exactly the parser's text without depending on its other transformations.
            guard (decoded as String).utf8.elementsEqual(text.string.utf8) else { return }
            for escape in escapes {
                if let original = prepared.originalRange(escape.range) {
                    replacements.append(.init(range: original, text: escape.text))
                }
            }
        }

        func walk(_ node: Markup, within enclosing: NSRange? = nil) {
            let range = sourceRange(node).map { range in enclosing.map { NSIntersectionRange($0, range) } ?? range }
            var childBounds = enclosing
            switch node {
            case let heading as Heading:
                if let range {
                    let details = headingDetails(heading, range: range)
                    let font = AppearanceTypography.headingUIFont(for: appearance, level: heading.level)
                    let para = NSMutableParagraphStyle()
                    para.lineSpacing = 4
                    para.paragraphSpacingBefore = range.location == 0 ? 0 : (heading.level <= 2 ? 12 : 8)
                    para.paragraphSpacing = 4
                    output.addAttributes([.font: font, .paragraphStyle: para], range: details?.range ?? range)
                    if let details {
                        headings.append((details.range, heading.level, details.delimiters))
                        for marker in details.delimiters {
                            replacements.append(.init(
                                range: marker,
                                text: "",
                                startsHeading: marker.location == details.range.location
                            ))
                        }
                        if let suffix = details.delimiters.last, suffix.location > details.range.location {
                            let contentStart = details.delimiters.count == 2
                                ? NSMaxRange(details.delimiters[0])
                                : details.range.location
                            delimiters.append(.init(opening: NSRange(location: contentStart, length: 0), closing: suffix))
                        }
                    }
                }
            case is BlockQuote:
                if let range, range.length > 0 {
                    let para = NSMutableParagraphStyle()
                    para.lineSpacing = 4
                    para.paragraphSpacing = 5
                    para.firstLineHeadIndent = 12
                    para.headIndent = 12
                    output.addAttributes([.paragraphStyle: para, .foregroundColor: UIColor.secondaryLabel], range: range)
                    applySymbolicTrait(.traitItalic, to: range)
                }
            case is ListItem:
                if let range, range.length > 0 {
                    let marker = NSRange(location: range.location, length: 1)
                    if ["-", "*", "+"].contains(source.substring(with: marker)) {
                        replacements.append(.init(range: marker, text: "•"))
                        output.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: marker)
                    }
                }
            case is CodeBlock, is Table:
                if let range, range.length > 0 {
                    output.addAttribute(.font, value: monoFont, range: range)
                    if node is CodeBlock {
                        output.addAttribute(.backgroundColor, value: UIColor.secondarySystemFill.withAlphaComponent(0.6), range: range)
                    }
                    excludedForHashtags.append(range)
                }
                return
            case is ThematicBreak:
                if let range, range.length > 0 {
                    output.addAttribute(.foregroundColor, value: UIColor.tertiaryLabel, range: range)
                }
            case is Strong:
                if let range, range.length > 0 {
                    applySymbolicTrait(.traitBold, to: range)
                    if let pair = pairedMarkers(in: range, width: 2, acceptsMarker: { $0 == "**" || $0 == "__" }) {
                        strongDelimiters.append(pair)
                        childBounds = content(of: pair)
                    }
                }
            case is Emphasis:
                if let range, range.length > 0 {
                    applySymbolicTrait(.traitItalic, to: range)
                    if let pair = pairedMarkers(in: range, width: 1, acceptsMarker: { $0 == "*" || $0 == "_" }) {
                        childBounds = content(of: pair)
                    }
                }
            case is Strikethrough:
                if let range, range.length > 0 {
                    output.addAttributes([
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                        .foregroundColor: UIColor.secondaryLabel
                    ], range: range)
                    let width = source.substring(with: range).hasPrefix("~~") ? 2 : 1
                    if let pair = pairedMarkers(in: range, width: width, acceptsMarker: { $0 == "~" || $0 == "~~" }) {
                        childBounds = content(of: pair)
                    }
                }
            case let code as InlineCode:
                if let range, range.length > 0 {
                    output.addAttributes([.font: monoFont, .backgroundColor: UIColor.secondarySystemFill], range: range)
                    let literal = source.substring(with: range)
                    let width = literal.prefix(while: { $0 == "`" }).count
                    if width > 0, range.length > width * 2,
                       String(literal.dropFirst(width).dropLast(width)).utf8.elementsEqual(code.code.utf8) {
                        _ = pairedMarkers(in: range, width: width, acceptsMarker: { $0.allSatisfy { $0 == "`" } })
                    }
                }
                return
            case let link as Markdown.Link:
                if let range, range.length > 0, let target = link.destination {
                    let label = MarkdownProseParser.restoreWikilinksPlain(in: link.plainText, linksByToken: prepared.linksByToken)
                    registerLink(range, label: label.isEmpty ? target : label, target: target)
                }
                return
            case let text as Markdown.Text:
                projectEscapes(in: text)
                if let range, text.string.contains("SPITIWIKILINK") {
                    for (token, wiki) in prepared.linksByToken where text.string.contains(token) {
                        if NSIntersectionRange(range, wiki.originalRange) == wiki.originalRange {
                            registerLink(wiki.originalRange, label: wiki.fallbackLabel, target: wiki.target, usesWikilink: true)
                        }
                    }
                }
                return
            case is Markdown.Image, is InlineHTML, is HTMLBlock:
                return
            default:
                break
            }
            for child in node.children { walk(child, within: childBounds) }
        }

        walk(prepared.document)
        var hashtags: [(range: NSRange, tag: String)] = []
        for span in WorkspaceHashtags.spans(in: markdown) {
            if excludedForHashtags.contains(where: { NSIntersectionRange($0, span.range).length > 0 }) {
                continue
            }
            let color = HashtagColor.foreground(for: span.tag)
            output.addAttributes([.foregroundColor: color, .segmentedPillColor: color], range: span.range)
            hashtags.append((span.range, span.tag))
        }

        let projection = MarkdownEditingProjection(source: markdown, replacements: replacements, delimiters: delimiters)
        for replacement in projection.replacements.reversed() {
            output.replaceCharacters(in: replacement.range, with: replacement.text)
        }
        return StyledResult(
            attributedText: output,
            projection: projection,
            links: links.map { link in
                StyledLinkRange(
                    range: projection.displayRange(forSourceRange: link.range),
                    sourceRange: link.range,
                    label: link.label,
                    target: link.target,
                    usesWikilink: link.usesWikilink
                )
            }.sorted { $0.range.location < $1.range.location },
            hashtags: hashtags.map { (projection.displayRange(forSourceRange: $0.range), $0.tag) },
            headingSourceRanges: headings,
            strongDelimiters: strongDelimiters
        )
    }
}
