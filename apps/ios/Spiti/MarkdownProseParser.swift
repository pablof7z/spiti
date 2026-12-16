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
    case mention(displayText: String, traits: MarkdownInlineTraits)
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
        let lineLength: Int
        /// `nil` when the line is pure ASCII (UTF-8 byte column == UTF-16 offset).
        let utf8ToUTF16: [Int]?
    }

    private let lines: [LineMeta]
    let totalUTF16Length: Int

    init(source: String) {
        let utf16Count = source.utf16.count
        self.totalUTF16Length = utf16Count
        var result: [LineMeta] = []

        // Fast path: when UTF-8 and UTF-16 lengths match, every scalar in the string is ASCII
        // (1 UTF-8 byte == 1 UTF-16 code unit), so no per-line offset arrays are needed.
        if source.utf8.count == utf16Count {
            var lineStart = 0
            var lineLength = 0
            var followsCarriageReturn = false
            for byte in source.utf8 {
                if byte == 13 || byte == 10 { // '\r' or '\n'
                    if !(byte == 10 && followsCarriageReturn) {
                        result.append(LineMeta(utf16Start: lineStart, lineLength: lineLength, utf8ToUTF16: nil))
                        lineStart += lineLength
                        lineLength = 0
                    }
                    lineStart += 1
                    followsCarriageReturn = byte == 13
                } else {
                    followsCarriageReturn = false
                    lineLength += 1
                }
            }
            result.append(LineMeta(utf16Start: lineStart, lineLength: lineLength, utf8ToUTF16: nil))
            self.lines = result
            return
        }

        // General path: still skips per-line offset array allocation for ASCII-only lines.
        var lineStart = 0
        var lineLength = 0
        var offsets: [Int]? = nil
        var followsCarriageReturn = false
        for scalar in source.unicodeScalars {
            if scalar == "\r" || scalar == "\n" {
                if !(scalar == "\n" && followsCarriageReturn) {
                    result.append(LineMeta(utf16Start: lineStart, lineLength: lineLength, utf8ToUTF16: offsets))
                    lineStart += lineLength
                    lineLength = 0
                    offsets = nil
                }
                lineStart += 1
                followsCarriageReturn = scalar == "\r"
            } else {
                followsCarriageReturn = false
                if scalar.value < 0x80 {
                    lineLength += 1
                    offsets?.append(lineLength)
                } else {
                    if offsets == nil {
                        offsets = Array(0...lineLength)
                    }
                    offsets!.append(contentsOf: repeatElement(lineLength, count: scalar.utf8.count - 1))
                    lineLength += scalar.utf16.count
                    offsets!.append(lineLength)
                }
            }
        }
        result.append(LineMeta(utf16Start: lineStart, lineLength: lineLength, utf8ToUTF16: offsets))
        self.lines = result
    }

    func utf16Offset(for location: SourceLocation) -> Int {
        let lineIdx = location.line - 1
        guard lineIdx >= 0 else { return 0 }
        guard lineIdx < lines.count else { return totalUTF16Length }
        let meta = lines[lineIdx]
        let byteCol = max(0, location.column - 1)
        if let table = meta.utf8ToUTF16 {
            let clampedCol = min(byteCol, table.count - 1)
            return min(totalUTF16Length, meta.utf16Start + table[clampedCol])
        } else {
            let clampedCol = min(byteCol, meta.lineLength)
            return min(totalUTF16Length, meta.utf16Start + clampedCol)
        }
    }

    func nsRange(for range: SourceRange) -> NSRange {
        let start = utf16Offset(for: range.lowerBound)
        let end = max(start, utf16Offset(for: range.upperBound))
        return NSRange(location: start, length: end - start)
    }
}

// MARK: - Sorted Range Helpers

fileprivate func mergeSortedRanges(_ ranges: [NSRange]) -> [NSRange] {
    guard !ranges.isEmpty else { return [] }
    if ranges.count == 1 {
        return ranges[0].length > 0 ? ranges : []
    }
    let sorted = ranges.sorted { $0.location < $1.location }
    var merged: [NSRange] = []
    merged.reserveCapacity(sorted.count)
    for range in sorted {
        guard range.length > 0 else { continue }
        if let last = merged.last, range.location <= NSMaxRange(last) {
            let end = max(NSMaxRange(last), NSMaxRange(range))
            merged[merged.count - 1] = NSRange(location: last.location, length: end - last.location)
        } else {
            merged.append(range)
        }
    }
    return merged
}

fileprivate func intersectsAnySortedRange(_ sorted: [NSRange], range: NSRange) -> Bool {
    guard !sorted.isEmpty, range.length > 0 else { return false }
    var lo = 0
    var hi = sorted.count
    while lo < hi {
        let mid = lo + (hi - lo) / 2
        if NSMaxRange(sorted[mid]) > range.location {
            hi = mid
        } else {
            lo = mid + 1
        }
    }
    return lo < sorted.count && sorted[lo].location < NSMaxRange(range)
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

    private struct Entry {
        let origEnd: Int
        let parsedStart: Int
        let parsedEnd: Int
        let deltaBefore: Int
        let deltaAfter: Int
    }

    let text: String
    private let entries: [Entry]

    init(_ source: String, replacements: [Replacement] = []) {
        let sorted = replacements.sorted { $0.range.location < $1.range.location }
        if sorted.isEmpty {
            self.text = source
            self.entries = []
        } else {
            var built: [Entry] = []
            built.reserveCapacity(sorted.count)
            var runningDelta = 0
            for edit in sorted {
                let textLen = edit.text.utf16.count
                let parsedStart = edit.range.location + runningDelta
                let parsedEnd = parsedStart + textLen
                let deltaBefore = runningDelta
                runningDelta += textLen - edit.range.length
                built.append(Entry(
                    origEnd: NSMaxRange(edit.range),
                    parsedStart: parsedStart,
                    parsedEnd: parsedEnd,
                    deltaBefore: deltaBefore,
                    deltaAfter: runningDelta
                ))
            }
            self.entries = built

            let mutable = NSMutableString(string: source)
            for edit in sorted.reversed() {
                mutable.replaceCharacters(in: edit.range, with: edit.text)
            }
            self.text = mutable as String
        }
    }

    var hasReplacements: Bool { !entries.isEmpty }

    func forward(_ range: NSRange) -> NSRange {
        guard !entries.isEmpty else { return range }
        // Binary search for the first entry with origEnd > range.location.
        var lo = 0
        var hi = entries.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if entries[mid].origEnd > range.location {
                hi = mid
            } else {
                lo = mid + 1
            }
        }
        let delta = lo > 0 ? entries[lo - 1].deltaAfter : 0
        return NSRange(location: range.location + delta, length: range.length)
    }

    func restore(_ range: NSRange) -> NSRange? {
        guard !entries.isEmpty else { return range }
        func offset(_ parsedOffset: Int) -> Int? {
            // Binary search for the first entry where parsedOffset <= parsedStart || parsedOffset < parsedEnd.
            // Because parsedStart <= parsedEnd <= next.parsedStart, this predicate is monotonic.
            var lo = 0
            var hi = entries.count
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                let entry = entries[mid]
                if parsedOffset <= entry.parsedStart || parsedOffset < entry.parsedEnd {
                    hi = mid
                } else {
                    lo = mid + 1
                }
            }
            if lo == entries.count {
                return parsedOffset - entries[entries.count - 1].deltaAfter
            }
            let entry = entries[lo]
            if parsedOffset <= entry.parsedStart {
                return parsedOffset - entry.deltaBefore
            }
            return nil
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
        linksByToken: [String: MaskedWikilink]
    ) {
        self.wikiInput = wikiInput
        self.normalizedInput = normalizedInput
        self.linksByToken = linksByToken
        self.parsedSource = normalizedInput.text
        self.mapper = UTF8ToUTF16SourceMapper(source: normalizedInput.text)
        self.document = Document(parsing: normalizedInput.text, options: [.disableSmartOpts])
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

    fileprivate static let wikilinkTokenRegex = try! NSRegularExpression(
        pattern: #"SPITIWIKILINK(\d+)END"#
    )

    static func parseReadBlocks(_ markdown: String, roster: HouseholdRoster? = nil) -> [MarkdownReadBlock] {
        guard !markdown.isEmpty else { return [] }

        let prepared = prepare(markdown)
        let normalizedSource = prepared.parsedSource
        let document = prepared.document
        let mapper = prepared.mapper

        // Compute valid hashtag ranges on the whole masked source (matching WorkspaceIndex semantics),
        // then filter out any span inside code, links, or wikilinks.
        let excludedRanges = mergeSortedRanges(collectExcludedHashtagRanges(in: document, mapper: mapper))
        let validTagRanges: [NSRange: String] = {
            var map: [NSRange: String] = [:]
            for span in WorkspaceHashtags.spans(in: normalizedSource) {
                if intersectsAnySortedRange(excludedRanges, range: span.range) {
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
                    let rawLang = codeBlock.language?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let firstToken = rawLang.prefix { !$0.isWhitespace }
                    let lang = firstToken.isEmpty ? nil : String(firstToken)
                    blocks.append(.codeBlock(id: makeID(), language: lang, code: trimmedCode))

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
                    if dest.lowercased().hasPrefix("household-member:") {
                        result.append(.mention(displayText: display, traits: traits))
                    } else {
                        result.append(.link(
                            target: dest,
                            label: display,
                            explicitAlias: nil,
                            usesWikilink: false,
                            traits: traits
                        ))
                    }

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

            // 1b. Plain-text member @mentions directly on the decoded leaf text slice
            // (immune to backslash-escape UTF-16 offset drift).
            if let roster, !roster.choices.isEmpty {
                for span in WorkspaceMentions.spans(in: text, roster: roster) where !span.isStructured {
                    if NSMaxRange(span.range) <= ns.length,
                       !tokens.contains(where: { NSIntersectionRange($0.range, span.range).length > 0 }) {
                        let display = ns.substring(with: span.range)
                        tokens.append(SpanToken(range: span.range, inline: .mention(displayText: display, traits: traits)))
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

        var cachedCodeRanges: [NSRange]?
        func literalCodeRangesInSource() -> [NSRange] {
            if let cachedCodeRanges { return cachedCodeRanges }
            let scanned = scanLiteralCodeRanges(in: source)
            cachedCodeRanges = scanned
            return scanned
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
            linksByToken: wikilinks
        )
    }

    private static let wikiRegex = try! NSRegularExpression(pattern: #"\[\[([^\]|\r\n]+)(?:\|([^\]\r\n]+))?\]\]"#)

    private static func maskWikilinksOutsideCode(
        in source: String,
        matches: [NSTextCheckingResult],
        codeRanges: [NSRange]
    ) -> (ParserInput, [String: MaskedWikilink]) {
        let ns = source as NSString
        let hasCollisionRisk = source.contains("SPITIWIKILINK")
        var linksByToken: [String: MaskedWikilink] = [:]
        linksByToken.reserveCapacity(matches.count)
        var replacements: [ParserInput.Replacement] = []
        replacements.reserveCapacity(matches.count)
        var counter = 0

        for match in matches {
            if isEscaped(at: match.range.location, in: ns)
                || intersectsAnySortedRange(codeRanges, range: match.range) {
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
            } while hasCollisionRisk && source.contains(token)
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
                || intersectsAnySortedRange(codeRanges, range: match.range) {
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

    /// Lightweight single-pass UTF-16 scanner for literal code blocks (fenced and indented),
    /// CommonMark inline code spans (including multi-line spans within a paragraph), and HTML comments.
    /// Returns sorted, non-overlapping UTF-16 `NSRange`s without running `cmark-gfm` a second time.
    static func scanLiteralCodeRanges(in source: String) -> [NSRange] {
        let units = Array(source.utf16)
        let n = units.count
        guard n > 0 else { return [] }

        let space: UInt16 = 32      // ' '
        let tab: UInt16 = 9         // '\t'
        let lf: UInt16 = 10         // '\n'
        let cr: UInt16 = 13         // '\r'
        let gt: UInt16 = 62         // '>'
        let backtick: UInt16 = 96   // '`'
        let tilde: UInt16 = 126     // '~'
        let backslash: UInt16 = 92  // '\\'
        let lt: UInt16 = 60         // '<'
        let bang: UInt16 = 33       // '!'
        let dash: UInt16 = 45       // '-'
        let star: UInt16 = 42       // '*'
        let plus: UInt16 = 43       // '+'
        let dot: UInt16 = 46        // '.'
        let rparen: UInt16 = 41     // ')'
        let zero: UInt16 = 48       // '0'
        let nine: UInt16 = 57       // '9'

        func isLineBreak(_ u: UInt16) -> Bool { u == lf || u == cr }
        func isASCIIPunctuation(_ u: UInt16) -> Bool {
            (u >= 33 && u <= 47) || (u >= 58 && u <= 64) || (u >= 91 && u <= 96) || (u >= 123 && u <= 126)
        }

        func isListMarker(at pos: Int, end: Int) -> Bool {
            guard pos < end else { return false }
            let ch = units[pos]
            if ch == dash || ch == star || ch == plus {
                let next = pos + 1
                return next == end || units[next] == space || units[next] == tab
            }
            if ch >= zero && ch <= nine {
                var p = pos
                var digits = 0
                while p < end && units[p] >= zero && units[p] <= nine && digits < 10 {
                    p += 1
                    digits += 1
                }
                if digits >= 1 && digits <= 9 && p < end && (units[p] == dot || units[p] == rparen) {
                    let next = p + 1
                    return next == end || units[next] == space || units[next] == tab
                }
            }
            return false
        }

        /// Searches forward from `start` for a matching run of exactly `tickCount` backticks
        /// within the current paragraph (stopping at a blank line or EOF).
        func findClosingBackticks(from start: Int, tickCount: Int) -> Int? {
            var p = start
            while p < n {
                let u = units[p]
                if u == backtick {
                    var runEnd = p + 1
                    while runEnd < n && units[runEnd] == backtick {
                        runEnd += 1
                    }
                    if runEnd - p == tickCount {
                        return runEnd
                    }
                    p = runEnd
                } else if isLineBreak(u) {
                    // Advance past this line break and check if the next line is blank.
                    if u == cr && p + 1 < n && units[p + 1] == lf {
                        p += 2
                    } else {
                        p += 1
                    }
                    var lineCheck = p
                    while lineCheck < n && (units[lineCheck] == space || units[lineCheck] == tab || units[lineCheck] == gt) {
                        lineCheck += 1
                    }
                    if lineCheck == n || isLineBreak(units[lineCheck]) {
                        return nil
                    }
                } else {
                    p += 1
                }
            }
            return nil
        }

        func findClosingHTMLComment(from start: Int) -> Int? {
            var p = start
            while p + 2 < n {
                if units[p] == dash && units[p + 1] == dash && units[p + 2] == gt {
                    return p + 3
                }
                p += 1
            }
            return nil
        }

        var ranges: [NSRange] = []
        var activeFence: (char: UInt16, count: Int, start: Int, bqDepth: Int)?
        var inIndentedCode = false
        var prevLineWasBlank = true
        var inListContext = false
        var prevLineContentEnd = 0
        var inlineCursor = 0
        var lineStart = 0

        while lineStart < n {
            var lineContentEnd = lineStart
            while lineContentEnd < n && !isLineBreak(units[lineContentEnd]) {
                lineContentEnd += 1
            }
            let nextLineStart: Int
            if lineContentEnd < n {
                if units[lineContentEnd] == cr && lineContentEnd + 1 < n && units[lineContentEnd + 1] == lf {
                    nextLineStart = lineContentEnd + 2
                } else {
                    nextLineStart = lineContentEnd + 1
                }
            } else {
                nextLineStart = n
            }

            if inlineCursor > lineStart {
                // Previous multi-line inline code span or HTML comment extended into/past this line.
                if inlineCursor < lineContentEnd {
                    var i = inlineCursor
                    while i < lineContentEnd {
                        let u = units[i]
                        if u == backslash && i + 1 < lineContentEnd && isASCIIPunctuation(units[i + 1]) {
                            i += 2
                            continue
                        }
                        if u == backtick {
                            var runEnd = i + 1
                            while runEnd < lineContentEnd && units[runEnd] == backtick {
                                runEnd += 1
                            }
                            let runLen = runEnd - i
                            if let closeEnd = findClosingBackticks(from: runEnd, tickCount: runLen) {
                                ranges.append(NSRange(location: i, length: closeEnd - i))
                                inlineCursor = closeEnd
                                i = closeEnd
                            } else {
                                i = runEnd
                            }
                        } else if u == lt && i + 3 < n && units[i + 1] == bang && units[i + 2] == dash && units[i + 3] == dash {
                            if let closeEnd = findClosingHTMLComment(from: i + 4) {
                                ranges.append(NSRange(location: i, length: closeEnd - i))
                                inlineCursor = closeEnd
                                i = closeEnd
                            } else {
                                i += 4
                            }
                        } else {
                            i += 1
                        }
                    }
                }
                prevLineContentEnd = lineContentEnd
                lineStart = nextLineStart
                continue
            }

            // Parse optional blockquote prefixes (`>` with up to 3 leading spaces).
            var pos = lineStart
            var bqDepth = 0
            while true {
                var probe = pos
                var sp = 0
                while probe < lineContentEnd && units[probe] == space && sp < 3 {
                    probe += 1
                    sp += 1
                }
                if probe < lineContentEnd && units[probe] == gt {
                    bqDepth += 1
                    pos = probe + 1
                    if pos < lineContentEnd && (units[pos] == space || units[pos] == tab) {
                        pos += 1
                    }
                } else {
                    break
                }
            }

            // Count leading indentation columns after blockquote prefix.
            var indentCols = 0
            var contentPos = pos
            while contentPos < lineContentEnd {
                let u = units[contentPos]
                if u == space {
                    indentCols += 1
                    contentPos += 1
                } else if u == tab {
                    indentCols += 4 - (indentCols % 4)
                    contentPos += 1
                } else {
                    break
                }
            }
            let isBlank = contentPos == lineContentEnd

            // Handle active fenced code block.
            if let fence = activeFence {
                if bqDepth < fence.bqDepth {
                    // Blockquote ended before this line; close fence at previous line end.
                    if prevLineContentEnd > fence.start {
                        ranges.append(NSRange(location: fence.start, length: prevLineContentEnd - fence.start))
                    }
                    activeFence = nil
                    // Fall through to process current line normally.
                } else {
                    if indentCols <= 3 && contentPos < lineContentEnd && units[contentPos] == fence.char {
                        var runEnd = contentPos + 1
                        while runEnd < lineContentEnd && units[runEnd] == fence.char {
                            runEnd += 1
                        }
                        if runEnd - contentPos >= fence.count {
                            var trail = runEnd
                            while trail < lineContentEnd && (units[trail] == space || units[trail] == tab) {
                                trail += 1
                            }
                            if trail == lineContentEnd {
                                ranges.append(NSRange(location: fence.start, length: lineContentEnd - fence.start))
                                activeFence = nil
                                prevLineWasBlank = false
                                prevLineContentEnd = lineContentEnd
                                lineStart = nextLineStart
                                continue
                            }
                        }
                    }
                    prevLineContentEnd = lineContentEnd
                    lineStart = nextLineStart
                    continue
                }
            }

            if isBlank {
                prevLineWasBlank = true
                prevLineContentEnd = lineContentEnd
                lineStart = nextLineStart
                continue
            }

            // Check for opening code fence (3+ backticks or tildes with <= 3 leading spaces).
            if indentCols <= 3 && contentPos < lineContentEnd {
                let ch = units[contentPos]
                if ch == backtick || ch == tilde {
                    var runEnd = contentPos + 1
                    while runEnd < lineContentEnd && units[runEnd] == ch {
                        runEnd += 1
                    }
                    let runLen = runEnd - contentPos
                    if runLen >= 3 {
                        var validInfo = true
                        if ch == backtick {
                            var info = runEnd
                            while info < lineContentEnd {
                                if units[info] == backtick {
                                    validInfo = false
                                    break
                                }
                                info += 1
                            }
                        }
                        if validInfo {
                            activeFence = (ch, runLen, lineStart, bqDepth)
                            inIndentedCode = false
                            prevLineWasBlank = false
                            prevLineContentEnd = lineContentEnd
                            lineStart = nextLineStart
                            continue
                        }
                    }
                }
            }

            // Check for 4-space indented code block (outside list continuations).
            if indentCols >= 4 && (inIndentedCode || (prevLineWasBlank && !inListContext)) {
                inIndentedCode = true
                prevLineWasBlank = false
                ranges.append(NSRange(location: lineStart, length: lineContentEnd - lineStart))
                prevLineContentEnd = lineContentEnd
                lineStart = nextLineStart
                continue
            }

            inIndentedCode = false
            if indentCols <= 3 {
                if isListMarker(at: contentPos, end: lineContentEnd) {
                    inListContext = true
                } else if bqDepth == 0 && indentCols == 0 {
                    inListContext = false
                }
            }
            prevLineWasBlank = false

            // Scan inline code spans and HTML comments on this line.
            var i = contentPos
            while i < lineContentEnd {
                let u = units[i]
                if u == backslash && i + 1 < lineContentEnd && isASCIIPunctuation(units[i + 1]) {
                    i += 2
                    continue
                }
                if u == backtick {
                    var runEnd = i + 1
                    while runEnd < lineContentEnd && units[runEnd] == backtick {
                        runEnd += 1
                    }
                    let runLen = runEnd - i
                    if let closeEnd = findClosingBackticks(from: runEnd, tickCount: runLen) {
                        ranges.append(NSRange(location: i, length: closeEnd - i))
                        inlineCursor = closeEnd
                        i = closeEnd
                    } else {
                        i = runEnd
                    }
                } else if u == lt && i + 3 < n && units[i + 1] == bang && units[i + 2] == dash && units[i + 3] == dash {
                    if let closeEnd = findClosingHTMLComment(from: i + 4) {
                        ranges.append(NSRange(location: i, length: closeEnd - i))
                        inlineCursor = closeEnd
                        i = closeEnd
                    } else {
                        i += 4
                    }
                } else {
                    i += 1
                }
            }

            prevLineContentEnd = lineContentEnd
            lineStart = nextLineStart
        }

        if let fence = activeFence, n > fence.start {
            ranges.append(NSRange(location: fence.start, length: n - fence.start))
        }

        return ranges
    }

    fileprivate static func restoreWikilinksPlain(in text: String, linksByToken: [String: MaskedWikilink]) -> String {
        guard !linksByToken.isEmpty, text.contains("SPITIWIKILINK") else { return text }
        let ns = text as NSString
        let matches = wikilinkTokenRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }
        let mutable = NSMutableString(string: text)
        for match in matches.reversed() {
            let token = ns.substring(with: match.range)
            if let wiki = linksByToken[token] {
                mutable.replaceCharacters(in: match.range, with: wiki.fallbackLabel)
            }
        }
        return mutable as String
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

extension NSAttributedString.Key {
    static let codeBlockSurface = NSAttributedString.Key("SpitiCodeBlockSurface")
    static let blockquoteBar = NSAttributedString.Key("SpitiBlockquoteBar")
    static let thematicBreakRule = NSAttributedString.Key("SpitiThematicBreakRule")
}

/// `NSObject`-backed metadata attached to visible fenced code block ranges so
/// `SegmentedProseTextView.Coordinator.attributesEqual` accurately skips unchanged blocks
/// during `patchTextStorage` and `SegmentedPillLayoutManager` draws one continuous surface.
final class CodeBlockSurfaceInfo: NSObject {
    let blockID: Int
    let language: String?
    let showsBadge: Bool
    let hasLeadingProse: Bool
    let hasTrailingProse: Bool

    init(
        blockID: Int,
        language: String?,
        showsBadge: Bool,
        hasLeadingProse: Bool,
        hasTrailingProse: Bool
    ) {
        self.blockID = blockID
        self.language = language
        self.showsBadge = showsBadge
        self.hasLeadingProse = hasLeadingProse
        self.hasTrailingProse = hasTrailingProse
        super.init()
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? CodeBlockSurfaceInfo else { return false }
        return blockID == other.blockID
            && language == other.language
            && showsBadge == other.showsBadge
            && hasLeadingProse == other.hasLeadingProse
            && hasTrailingProse == other.hasTrailingProse
    }

    override var hash: Int {
        var hasher = Hasher()
        hasher.combine(blockID)
        hasher.combine(language)
        hasher.combine(showsBadge)
        hasher.combine(hasLeadingProse)
        hasher.combine(hasTrailingProse)
        return hasher.finalize()
    }
}

enum MarkdownProseStyler {
    private struct FontPaletteKey: Hashable {
        let appearance: AppearanceSettings
        let preferredBodyPointSize: CGFloat
    }

    private final class FontPalette {
        let body: UIFont
        let bold: UIFont
        let italic: UIFont
        let boldItalic: UIFont
        let mono: UIFont
        let headings: [UIFont]
        let headingBold: [UIFont]
        let headingItalic: [UIFont]
        let headingBoldItalic: [UIFont]

        init(appearance: AppearanceSettings) {
            func adding(_ trait: UIFontDescriptor.SymbolicTraits, to base: UIFont) -> UIFont {
                let combined = base.fontDescriptor.symbolicTraits.union(trait)
                guard let desc = base.fontDescriptor.withSymbolicTraits(combined) else { return base }
                return UIFont(descriptor: desc, size: base.pointSize)
            }

            let body = AppearanceTypography.uiFont(
                for: appearance.bodyFont,
                textStyle: .body,
                fontSize: appearance.fontSize
            )
            self.body = body
            self.bold = adding(.traitBold, to: body)
            self.italic = adding(.traitItalic, to: body)
            self.boldItalic = adding(.traitItalic, to: self.bold)
            self.mono = UIFont.monospacedSystemFont(ofSize: max(11, body.pointSize - 1.5), weight: .regular)

            var headings: [UIFont] = []
            var headingBold: [UIFont] = []
            var headingItalic: [UIFont] = []
            var headingBoldItalic: [UIFont] = []
            headings.reserveCapacity(5)
            headingBold.reserveCapacity(5)
            headingItalic.reserveCapacity(5)
            headingBoldItalic.reserveCapacity(5)
            for level in 1...5 {
                let h = AppearanceTypography.headingUIFont(for: appearance, level: level)
                let hb = adding(.traitBold, to: h)
                let hi = adding(.traitItalic, to: h)
                let hbi = adding(.traitItalic, to: hb)
                headings.append(h)
                headingBold.append(hb)
                headingItalic.append(hi)
                headingBoldItalic.append(hbi)
            }
            self.headings = headings
            self.headingBold = headingBold
            self.headingItalic = headingItalic
            self.headingBoldItalic = headingBoldItalic
        }

        func headingFont(level: Int) -> UIFont {
            headings[min(max(level, 1), 5) - 1]
        }

        func font(adding trait: UIFontDescriptor.SymbolicTraits, to current: UIFont) -> UIFont? {
            if trait == .traitBold {
                if current === body { return bold }
                if current === bold || current === boldItalic { return current }
                if current === italic { return boldItalic }
                for i in 0..<headings.count {
                    if current === headings[i] { return headingBold[i] }
                    if current === headingBold[i] || current === headingBoldItalic[i] { return current }
                    if current === headingItalic[i] { return headingBoldItalic[i] }
                }
            } else if trait == .traitItalic {
                if current === body { return italic }
                if current === italic || current === boldItalic { return current }
                if current === bold { return boldItalic }
                for i in 0..<headings.count {
                    if current === headings[i] { return headingItalic[i] }
                    if current === headingItalic[i] || current === headingBoldItalic[i] { return current }
                    if current === headingBold[i] { return headingBoldItalic[i] }
                }
            }
            let combined = current.fontDescriptor.symbolicTraits.union(trait)
            guard let desc = current.fontDescriptor.withSymbolicTraits(combined) else { return nil }
            return UIFont(descriptor: desc, size: current.pointSize)
        }
    }

    private static let paletteLock = NSLock()
    private static var paletteCache: [FontPaletteKey: FontPalette] = [:]

    private static func fontPalette(for appearance: AppearanceSettings) -> FontPalette {
        let key = FontPaletteKey(
            appearance: appearance,
            preferredBodyPointSize: UIFont.preferredFont(forTextStyle: .body).pointSize
        )
        paletteLock.lock()
        if let cached = paletteCache[key] {
            paletteLock.unlock()
            return cached
        }
        paletteLock.unlock()

        let created = FontPalette(appearance: appearance)
        paletteLock.lock()
        if paletteCache.count >= 16 {
            paletteCache.removeAll(keepingCapacity: true)
        }
        paletteCache[key] = created
        paletteLock.unlock()
        return created
    }

    private static let baseParagraphStyle: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 4
        p.paragraphSpacing = 4
        return p.copy() as! NSParagraphStyle
    }()

    private static let blockQuoteParagraphStyle: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 4
        p.paragraphSpacing = 5
        p.firstLineHeadIndent = 14
        p.headIndent = 14
        return p.copy() as! NSParagraphStyle
    }()

    private static let listItemParagraphStyle: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 4
        p.paragraphSpacing = 5
        p.firstLineHeadIndent = 0
        p.headIndent = 16
        return p.copy() as! NSParagraphStyle
    }()

    private static let headingStartParagraphStyle: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 4
        p.paragraphSpacingBefore = 0
        p.paragraphSpacing = 4
        return p.copy() as! NSParagraphStyle
    }()

    private static let headingMajorParagraphStyle: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 4
        p.paragraphSpacingBefore = 12
        p.paragraphSpacing = 4
        return p.copy() as! NSParagraphStyle
    }()

    private static let headingMinorParagraphStyle: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 4
        p.paragraphSpacingBefore = 8
        p.paragraphSpacing = 4
        return p.copy() as! NSParagraphStyle
    }()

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
        let mentions: [NSRange]
        let headingSourceRanges: [(range: NSRange, level: Int, delimiters: [NSRange])]
        let strongDelimiters: [MarkdownEditingProjection.Delimiters]
        let fencedCodeBlocks: [SegmentedDocumentCodec.FencedCodeBlockDescriptor]
    }

    private static let codeBodyParagraphStyle: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 2
        p.paragraphSpacing = 0
        p.paragraphSpacingBefore = 0
        p.firstLineHeadIndent = 12
        p.headIndent = 12
        p.tailIndent = -12
        return p.copy() as! NSParagraphStyle
    }()

    private static func codeParagraphStyle(
        spacingBefore: CGFloat = 0,
        spacingAfter: CGFloat = 0,
        extraTailIndent: CGFloat = 0
    ) -> NSParagraphStyle {
        if spacingBefore == 0 && spacingAfter == 0 && extraTailIndent == 0 {
            return codeBodyParagraphStyle
        }
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 2
        p.paragraphSpacingBefore = spacingBefore
        p.paragraphSpacing = spacingAfter
        p.firstLineHeadIndent = 12
        p.headIndent = 12
        p.tailIndent = -12 - extraTailIndent
        return p.copy() as! NSParagraphStyle
    }

    static func badgeWidth(for language: String) -> CGFloat {
        let font = UIFont.monospacedSystemFont(ofSize: 11, weight: .medium)
        let size = (language as NSString).size(withAttributes: [.font: font])
        return ceil(size.width) + 12
    }

    static func style(
        markdown: String,
        accentColor: UIColor,
        appearance: AppearanceSettings = .default,
        activeSourceSelection: NSRange? = nil,
        roster: HouseholdRoster? = nil
    ) -> StyledResult {
        let palette = fontPalette(for: appearance)
        let bodyFont = palette.body
        let monoFont = palette.mono
        let output = NSMutableAttributedString(string: markdown, attributes: [
            .font: bodyFont,
            .foregroundColor: UIColor.label,
            .paragraphStyle: baseParagraphStyle
        ])

        let source = markdown as NSString
        let prepared = MarkdownProseParser.prepare(markdown)
        let topLevelFencedBlocks = SegmentedDocumentCodec.fencedCodeBlocks(in: markdown)
        var replacements: [MarkdownEditingProjection.Replacement] = []
        var delimiters: [MarkdownEditingProjection.Delimiters] = []
        var strongDelimiters: [MarkdownEditingProjection.Delimiters] = []
        var headings: [(range: NSRange, level: Int, delimiters: [NSRange])] = []
        var links: [(range: NSRange, label: String, target: String, usesWikilink: Bool)] = []
        var mentionSourceRanges: [NSRange] = []
        var excludedForHashtags: [NSRange] = []
        var styledFencedBlockIndices = Set<Int>()
        var htmlBlockRanges: [NSRange] = []

        func applySyntaxHighlighting(to bodyRange: NSRange, language: String?) {
            guard bodyRange.length > 0, NSMaxRange(bodyRange) <= source.length else { return }
            let bodyText = source.substring(with: bodyRange)
            for token in CodeSyntaxHighlighter.tokens(in: bodyText, language: language) {
                let global = NSRange(location: bodyRange.location + token.range.location, length: token.range.length)
                guard NSMaxRange(global) <= source.length else { continue }
                output.addAttribute(.foregroundColor, value: token.kind.color, range: global)
            }
        }

        func applyFencedBlockStyling(_ block: SegmentedDocumentCodec.FencedCodeBlockDescriptor, blockID: Int) {
            guard block.fullRange.length > 0, NSMaxRange(block.fullRange) <= source.length else { return }
            let isActive = activeSourceSelection.map { block.intersects(selection: $0) } ?? false
            let collapsesFences = !isActive && block.canCollapseFences
            let displayLang = block.language
            let showsBadge = collapsesFences && (displayLang?.isEmpty == false)
            let hasLeadingProse = block.fullRange.location > 0
            let hasTrailingProse = NSMaxRange(block.fullRange) < source.length

            let surfaceInfo = CodeBlockSurfaceInfo(
                blockID: blockID,
                language: displayLang,
                showsBadge: showsBadge,
                hasLeadingProse: hasLeadingProse,
                hasTrailingProse: hasTrailingProse
            )

            output.addAttributes([
                .font: monoFont,
                .foregroundColor: UIColor.label,
                .paragraphStyle: codeBodyParagraphStyle,
                .codeBlockSurface: surfaceInfo
            ], range: block.fullRange)

            let visibleRange = collapsesFences ? block.bodyRange : block.fullRange
            if visibleRange.length > 0 {
                let firstLine = source.lineRange(for: NSRange(location: visibleRange.location, length: 0))
                let firstVisible = NSIntersectionRange(firstLine, visibleRange)
                let lastAnchor = max(visibleRange.location, NSMaxRange(visibleRange) - 1)
                let lastLine = source.lineRange(for: NSRange(location: lastAnchor, length: 0))
                let lastVisible = NSIntersectionRange(lastLine, visibleRange)

                let badgeClearance: CGFloat = showsBadge ? min(badgeWidth(for: displayLang ?? "") + 8, 64) : 0
                let topSpacing: CGFloat = hasLeadingProse ? 12 : 0
                let bottomSpacing: CGFloat = hasTrailingProse ? 12 : 0

                if firstVisible == lastVisible {
                    output.addAttribute(
                        .paragraphStyle,
                        value: codeParagraphStyle(spacingBefore: topSpacing, spacingAfter: bottomSpacing, extraTailIndent: badgeClearance),
                        range: firstVisible
                    )
                } else {
                    if topSpacing > 0 || badgeClearance > 0 {
                        output.addAttribute(
                            .paragraphStyle,
                            value: codeParagraphStyle(spacingBefore: topSpacing, extraTailIndent: badgeClearance),
                            range: firstVisible
                        )
                    }
                    if bottomSpacing > 0 {
                        output.addAttribute(
                            .paragraphStyle,
                            value: codeParagraphStyle(spacingAfter: bottomSpacing),
                            range: lastVisible
                        )
                    }
                }
            }

            if collapsesFences, let closeCollapse = block.closingCollapseRange {
                replacements.append(.init(range: block.openingLineEndRange, text: "", isCodeFenceOpening: true, codeFenceGroupID: blockID))
                replacements.append(.init(range: closeCollapse, text: "", isCodeFenceClosing: true, codeFenceGroupID: blockID))
            } else {
                output.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: block.openingFenceRange)
                if let closeRange = block.closingFenceRange {
                    output.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: closeRange)
                }
            }

            applySyntaxHighlighting(to: block.bodyRange, language: displayLang)
            excludedForHashtags.append(block.fullRange)
        }

        func sourceRange(_ node: Markup) -> NSRange? {
            guard let range = prepared.originalRange(node.range),
                  range.length > 0, NSMaxRange(range) <= source.length else { return nil }
            return range
        }

        func applySymbolicTrait(_ trait: UIFontDescriptor.SymbolicTraits, to range: NSRange) {
            output.enumerateAttribute(.font, in: range, options: []) { value, subRange, _ in
                let current = (value as? UIFont) ?? bodyFont
                if let resolved = palette.font(adding: trait, to: current), resolved !== current {
                    output.addAttribute(.font, value: resolved, range: subRange)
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

        func headingDetails(_ heading: Heading, range: NSRange) -> (range: NSRange, delimiters: [NSRange], hidesPrefix: Bool)? {
            let firstLineEnd = lineContentEnd(at: range.location)
            let firstLine = source.substring(with: NSRange(location: range.location, length: firstLineEnd - range.location))
            let hashes = firstLine.prefix(while: { $0 == "#" })
            let afterHashes = firstLine.dropFirst(hashes.count)
            if !hashes.isEmpty, hashes.count == heading.level {
                if let first = afterHashes.first, first == " " || first == "\t" {
                    let padding = afterHashes.prefix(while: { $0 == " " || $0 == "\t" })
                    let prefix = NSRange(location: range.location, length: hashes.utf16.count + padding.utf16.count)
                    let suffixStart = max(NSMaxRange(prefix), NSMaxRange(range))
                    var markers = [prefix]
                    if heading.childCount > 0, suffixStart < firstLineEnd {
                        let suffix = NSRange(location: suffixStart, length: firstLineEnd - suffixStart)
                        let trimmed = source.substring(with: suffix).trimmingCharacters(in: .whitespaces)
                        let isTypingTrailingHash = trimmed == "#"
                            && activeSourceSelection?.length == 0
                            && activeSourceSelection?.location == firstLineEnd
                        if !isTypingTrailingHash, !trimmed.isEmpty, trimmed.allSatisfy({ $0 == "#" }) {
                            markers.append(suffix)
                        }
                    }
                    return (NSRange(location: range.location, length: firstLineEnd - range.location), markers, true)
                } else if afterHashes.isEmpty {
                    // Bare `#` / `##` / ... without trailing whitespace: preview heading typography
                    // while keeping the `#` characters visible so typing `#tag` or adding `#` works naturally.
                    let prefix = NSRange(location: range.location, length: hashes.utf16.count)
                    return (NSRange(location: range.location, length: firstLineEnd - range.location), [prefix], false)
                }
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
                [NSRange(location: lastContentEnd, length: underlineEnd - lastContentEnd)],
                true
            )
        }

        func registerLink(_ range: NSRange, label: String, target: String, usesWikilink: Bool = false) {
            guard !label.isEmpty, !target.isEmpty else { return }
            replacements.append(.init(range: range, text: label))
            if target.lowercased().hasPrefix("household-member:") {
                mentionSourceRanges.append(range)
            } else {
                links.append((range, label, target, usesWikilink))
            }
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
                    let font = palette.headingFont(level: heading.level)
                    let para: NSParagraphStyle
                    if range.location == 0 {
                        para = headingStartParagraphStyle
                    } else if heading.level <= 2 {
                        para = headingMajorParagraphStyle
                    } else {
                        para = headingMinorParagraphStyle
                    }
                    output.addAttributes([.font: font, .paragraphStyle: para], range: details?.range ?? range)
                    if let details {
                        headings.append((details.range, heading.level, details.delimiters))
                        if details.hidesPrefix {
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
                        } else {
                            output.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: details.range)
                        }
                    }
                }
            case is BlockQuote:
                if let range, range.length > 0 {
                    output.addAttributes([
                        .paragraphStyle: blockQuoteParagraphStyle,
                        .foregroundColor: UIColor.secondaryLabel,
                        .blockquoteBar: true
                    ], range: range)
                    applySymbolicTrait(.traitItalic, to: range)
                }
            case is ListItem:
                if let range, range.length > 0 {
                    output.addAttribute(.paragraphStyle, value: listItemParagraphStyle, range: range)
                    let marker = NSRange(location: range.location, length: 1)
                    if ["-", "*", "+"].contains(source.substring(with: marker)) {
                        replacements.append(.init(range: marker, text: "•"))
                        output.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: marker)
                    }
                }
            case let codeBlock as CodeBlock:
                if let range, range.length > 0 {
                    if let idx = topLevelFencedBlocks.firstIndex(where: { NSIntersectionRange($0.fullRange, range).length > 0 }) {
                        if styledFencedBlockIndices.insert(idx).inserted {
                            applyFencedBlockStyling(topLevelFencedBlocks[idx], blockID: idx + 1)
                        }
                    } else {
                        let rawSlice = source.substring(with: range)
                        let lines = rawSlice.components(separatedBy: "\n")
                        let firstTrimmed = lines.first?.trimmingCharacters(in: .whitespaces) ?? ""
                        let isNestedFenced = firstTrimmed.hasPrefix("```") || firstTrimmed.hasPrefix("~~~")
                        output.addAttribute(.font, value: monoFont, range: range)
                        if isNestedFenced {
                            let lang = CodeSyntaxHighlighter.normalizedLanguage(codeBlock.language)
                            let surfaceInfo = CodeBlockSurfaceInfo(
                                blockID: 10_000 + range.location,
                                language: lang,
                                showsBadge: false,
                                hasLeadingProse: range.location > 0,
                                hasTrailingProse: NSMaxRange(range) < source.length
                            )
                            output.addAttributes([
                                .foregroundColor: UIColor.label,
                                .codeBlockSurface: surfaceInfo
                            ], range: range)
                            var lineOffset = range.location
                            for (lineIdx, rawLine) in lines.enumerated() {
                                let lineLen = rawLine.utf16.count
                                let lineRange = NSRange(location: lineOffset, length: lineLen)
                                let trimmedLine = rawLine.trimmingCharacters(in: .whitespaces)
                                let isFenceLine = lineIdx == 0 || (lineIdx == lines.count - 1 && (
                                    trimmedLine.hasPrefix("```") || trimmedLine.hasPrefix("~~~")
                                    || trimmedLine.hasPrefix("> ```") || trimmedLine.hasPrefix("> ~~~")
                                ))
                                if isFenceLine {
                                    output.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: lineRange)
                                } else if lang != nil {
                                    var prefixLen = 0
                                    if rawLine.hasPrefix("> ") { prefixLen = 2 }
                                    else if rawLine.hasPrefix(">") { prefixLen = 1 }
                                    let stripped = (rawLine as NSString).substring(from: prefixLen)
                                    for token in CodeSyntaxHighlighter.tokens(in: stripped, language: lang) {
                                        let global = NSRange(location: lineOffset + prefixLen + token.range.location, length: token.range.length)
                                        if NSMaxRange(global) <= source.length {
                                            output.addAttribute(.foregroundColor, value: token.kind.color, range: global)
                                        }
                                    }
                                }
                                lineOffset += lineLen + 1
                            }
                        } else {
                            output.addAttribute(.backgroundColor, value: UIColor.secondarySystemFill.withAlphaComponent(0.35), range: range)
                        }
                        excludedForHashtags.append(range)
                    }
                }
                return
            case is Table:
                if let range, range.length > 0 {
                    output.addAttribute(.font, value: monoFont, range: range)
                    excludedForHashtags.append(range)
                }
                return
            case is ThematicBreak:
                if let range, range.length > 0 {
                    let isCaretOnRule = activeSourceSelection.map { sel in
                        sel.location >= range.location && sel.location <= NSMaxRange(range)
                    } ?? false
                    if isCaretOnRule {
                        output.addAttribute(.foregroundColor, value: UIColor.tertiaryLabel, range: range)
                    } else {
                        output.addAttributes([
                            .foregroundColor: UIColor.clear,
                            .thematicBreakRule: true
                        ], range: range)
                    }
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
                    excludedForHashtags.append(range)
                    if let parsedColor = CardColorSpec.parseInlineCodeColor(code.code) {
                        output.addAttributes([
                            .font: monoFont,
                            .foregroundColor: parsedColor.contrastingTextUIColor,
                            .backgroundColor: parsedColor.uiColor
                        ], range: range)
                    } else {
                        output.addAttributes([.font: monoFont, .backgroundColor: UIColor.secondarySystemFill], range: range)
                    }
                    let literal = source.substring(with: range)
                    let width = literal.prefix(while: { $0 == "`" }).count
                    if width > 0, range.length > width * 2,
                       String(literal.dropFirst(width).dropLast(width)).utf8.elementsEqual(code.code.utf8) {
                        _ = pairedMarkers(in: range, width: width, acceptsMarker: { $0.allSatisfy { $0 == "`" } })
                    }
                }
                return
            case let link as Markdown.Link:
                if let range, range.length > 0 {
                    excludedForHashtags.append(range)
                    if let target = link.destination {
                        let label = MarkdownProseParser.restoreWikilinksPlain(in: link.plainText, linksByToken: prepared.linksByToken)
                        registerLink(range, label: label.isEmpty ? target : label, target: target)
                    }
                }
                return
            case let text as Markdown.Text:
                projectEscapes(in: text)
                if let range, !prepared.linksByToken.isEmpty, text.string.contains("SPITIWIKILINK") {
                    let textNS = text.string as NSString
                    let matches = MarkdownProseParser.wikilinkTokenRegex.matches(
                        in: text.string,
                        range: NSRange(location: 0, length: textNS.length)
                    )
                    for match in matches {
                        let token = textNS.substring(with: match.range)
                        if let wiki = prepared.linksByToken[token],
                           NSIntersectionRange(range, wiki.originalRange) == wiki.originalRange {
                            registerLink(wiki.originalRange, label: wiki.fallbackLabel, target: wiki.target, usesWikilink: true)
                        }
                    }
                }
                return
            case is Markdown.Image, is InlineHTML, is HTMLBlock:
                if let range, range.length > 0 {
                    if node is HTMLBlock { htmlBlockRanges.append(range) }
                    excludedForHashtags.append(range)
                }
                return
            default:
                break
            }
            for child in node.children { walk(child, within: childBounds) }
        }

        walk(prepared.document)

        for (idx, block) in topLevelFencedBlocks.enumerated() where !styledFencedBlockIndices.contains(idx) {
            let insideHTML = htmlBlockRanges.contains { NSIntersectionRange($0, block.fullRange).length > 0 }
            if !insideHTML {
                applyFencedBlockStyling(block, blockID: idx + 1)
            }
        }
        let mergedExcludedForHashtags = mergeSortedRanges(excludedForHashtags)
        var hashtags: [(range: NSRange, tag: String)] = []
        for span in WorkspaceHashtags.spans(in: markdown) {
            if intersectsAnySortedRange(mergedExcludedForHashtags, range: span.range) {
                continue
            }
            let color = HashtagColor.foreground(for: span.tag)
            output.addAttributes([.foregroundColor: color, .segmentedPillColor: color], range: span.range)
            hashtags.append((span.range, span.tag))
        }
        if let roster, !roster.choices.isEmpty {
            for span in WorkspaceMentions.spans(in: markdown, roster: roster) where !span.isStructured {
                if intersectsAnySortedRange(mergedExcludedForHashtags, range: span.range) {
                    continue
                }
                output.addAttributes([.foregroundColor: accentColor, .segmentedPillColor: accentColor], range: span.range)
                mentionSourceRanges.append(span.range)
            }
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
            mentions: mentionSourceRanges.map { projection.displayRange(forSourceRange: $0) }.sorted { $0.location < $1.location },
            headingSourceRanges: headings,
            strongDelimiters: strongDelimiters,
            fencedCodeBlocks: topLevelFencedBlocks
        )
    }
}
