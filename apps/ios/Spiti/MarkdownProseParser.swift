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
             .rawHTML(let id, _):
            return id
        }
    }
}

// MARK: - UTF-8 Byte Column to UTF-16 NSRange Mapper

struct UTF8ToUTF16SourceMapper {
    private struct LineMeta {
        let utf16Start: Int
        let utf8Bytes: [UInt8]
        let utf8ToUTF16: [Int]
    }

    private let lines: [LineMeta]
    let totalUTF16Length: Int

    init(source: String) {
        self.totalUTF16Length = source.utf16.count
        var result: [LineMeta] = []
        var utf16Cursor = 0
        let rawLines = source.components(separatedBy: "\n")
        for raw in rawLines {
            let utf8 = Array(raw.utf8)
            var mapping = Array(repeating: raw.utf16.count, count: utf8.count + 1)
            var byteIdx = 0
            var utf16Idx = 0
            for scalar in raw.unicodeScalars {
                let scalarUTF8Count = scalar.utf8.count
                let scalarUTF16Count = scalar.utf16.count
                for offset in 0..<scalarUTF8Count {
                    if byteIdx + offset < mapping.count {
                        mapping[byteIdx + offset] = utf16Idx
                    }
                }
                byteIdx += scalarUTF8Count
                utf16Idx += scalarUTF16Count
            }
            mapping[utf8.count] = utf16Idx
            result.append(LineMeta(utf16Start: utf16Cursor, utf8Bytes: utf8, utf8ToUTF16: mapping))
            utf16Cursor += raw.utf16.count + 1
        }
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

struct MaskedWikilink {
    let token: String
    let target: String
    let explicitAlias: String?
    let fallbackLabel: String
    let originalRange: NSRange
}

struct WikilinkMaskResult {
    let maskedSource: String
    let linksByToken: [String: MaskedWikilink]
    let originalRanges: [NSRange]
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

        let mask = maskWikilinksOutsideCode(in: markdown)
        let normalizedSource = normalizeSpacedLinkDestinationsOutsideCode(in: mask.maskedSource)
        let document = Document(parsing: normalizedSource, options: [.disableSmartOpts])
        let mapper = UTF8ToUTF16SourceMapper(source: normalizedSource)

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

        var nextID = 0
        func makeID() -> Int {
            defer { nextID += 1 }
            return nextID
        }

        func convertBlocks(_ children: MarkupChildren) -> [MarkdownReadBlock] {
            var blocks: [MarkdownReadBlock] = []
            for child in children {
                switch child {
                case let heading as Heading:
                    let inlines = convertInlines(heading.children, traits: [])
                    blocks.append(.heading(id: makeID(), level: heading.level, inlines: inlines))

                case let paragraph as Paragraph:
                    let inlines = convertInlines(paragraph.children, traits: [])
                    blocks.append(.paragraph(id: makeID(), inlines: inlines))

                case let quote as BlockQuote:
                    let nested = convertBlocks(quote.children)
                    blocks.append(.blockquote(id: makeID(), children: nested))

                case let list as UnorderedList:
                    let items: [MarkdownReadListItem] = list.listItems.map { item in
                        MarkdownReadListItem(id: makeID(), blocks: convertBlocks(item.children))
                    }
                    blocks.append(.unorderedList(id: makeID(), items: items))

                case let list as OrderedList:
                    let items: [MarkdownReadListItem] = list.listItems.map { item in
                        MarkdownReadListItem(id: makeID(), blocks: convertBlocks(item.children))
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
                    let label = restoreWikilinksPlain(in: link.plainText, linksByToken: mask.linksByToken)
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
                if let wiki = mask.linksByToken[token] {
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

    // MARK: - Wikilink Masking Outside Code Spans & Fences

    static func maskWikilinksOutsideCode(in source: String) -> WikilinkMaskResult {
        guard source.contains("[[") else {
            return WikilinkMaskResult(maskedSource: source, linksByToken: [:], originalRanges: [])
        }

        let codeRanges = collectLiteralCodeRanges(in: source)
        let ns = source as NSString
        let wikiRegex = try! NSRegularExpression(pattern: #"\[\[([^\]|\r\n]+)(?:\|([^\]\r\n]+))?\]\]"#)
        let matches = wikiRegex.matches(in: source, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else {
            return WikilinkMaskResult(maskedSource: source, linksByToken: [:], originalRanges: [])
        }

        let mutable = NSMutableString(string: source)
        var linksByToken: [String: MaskedWikilink] = [:]
        var originalRanges: [NSRange] = []
        var counter = 0

        for match in matches.reversed() {
            if codeRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                continue
            }
            let target = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            guard !target.isEmpty else { continue }
            let rawAlias = match.range(at: 2).location != NSNotFound
                ? ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespaces)
                : nil
            let alias = (rawAlias?.isEmpty == false) ? rawAlias : nil
            let fallback = alias ?? WorkspacePath.displayName(for: target)
            let token = "SPITIWIKILINK\(counter)END"
            counter += 1
            let entry = MaskedWikilink(
                token: token,
                target: target,
                explicitAlias: alias,
                fallbackLabel: fallback,
                originalRange: match.range
            )
            linksByToken[token] = entry
            originalRanges.append(match.range)
            mutable.replaceCharacters(in: match.range, with: token)
        }

        return WikilinkMaskResult(
            maskedSource: mutable as String,
            linksByToken: linksByToken,
            originalRanges: originalRanges.reversed()
        )
    }

    private static let spacedMarkdownLinkRegex = try! NSRegularExpression(
        pattern: #"(?<!!)\[([^\]\r\n]+)\]\(([^()\r\n<>\"']+\s[^()\r\n<>\"']+)\)"#
    )

    /// Wraps relative Markdown link destinations containing unencoded spaces (e.g. `[This week](this week.md)`)
    /// in CommonMark angle brackets (`<this week.md>`) outside code blocks/spans so `cmark-gfm` parses them as links.
    static func normalizeSpacedLinkDestinationsOutsideCode(in source: String) -> String {
        guard source.contains("](") else { return source }
        let codeRanges = collectLiteralCodeRanges(in: source)
        let ns = source as NSString
        let matches = spacedMarkdownLinkRegex.matches(in: source, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return source }

        let mutable = NSMutableString(string: source)
        for match in matches.reversed() {
            if codeRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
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
            mutable.replaceCharacters(in: destRange, with: "<\(trimmed)>")
        }
        return mutable as String
    }

    static func collectLiteralCodeRanges(in source: String) -> [NSRange] {
        var ranges = SegmentedDocumentCodec.fencedCodeRanges(in: source)
        let ns = source as NSString
        let inlineCodeRegex = try! NSRegularExpression(pattern: #"(`+)([^\r\n]+?)\1"#)
        for match in inlineCodeRegex.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
            if !ranges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                ranges.append(match.range)
            }
        }
        return ranges
    }

    private static func restoreWikilinksPlain(in text: String, linksByToken: [String: MaskedWikilink]) -> String {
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

// MARK: - Step 2: In-Place Styled Markdown Source Styler (Lossless)

enum MarkdownProseStyler {
    struct StyledLinkRange {
        let range: NSRange
        let target: String
    }

    struct StyledResult {
        let attributedText: NSAttributedString
        let links: [StyledLinkRange]
        let hashtags: [(range: NSRange, tag: String)]
    }

    private static let wikilinkRegex = try! NSRegularExpression(
        pattern: #"\[\[([^\]|\r\n]+)(?:\|([^\]\r\n]+))?\]\]"#
    )

    static func style(
        markdown: String,
        accentColor: UIColor,
        fontSetting: FontSetting = .default
    ) -> StyledResult {
        let bodyFont = AppearanceTypography.uiFont(for: fontSetting, textStyle: .body)
        let monoFont = UIFont.monospacedSystemFont(ofSize: max(12, bodyFont.pointSize - 1.5), weight: .regular)
        let baseParagraph = NSMutableParagraphStyle()
        baseParagraph.lineSpacing = 4
        baseParagraph.paragraphSpacing = 4

        let output = NSMutableAttributedString(string: markdown, attributes: [
            .font: bodyFont,
            .foregroundColor: UIColor.label,
            .paragraphStyle: baseParagraph
        ])

        guard !markdown.isEmpty else {
            return StyledResult(attributedText: output, links: [], hashtags: [])
        }

        let ns = markdown as NSString
        let fullLength = ns.length
        let document = Document(parsing: markdown, options: [.disableSmartOpts])
        let mapper = UTF8ToUTF16SourceMapper(source: markdown)

        var links: [StyledLinkRange] = []
        var excludedForHashtags = MarkdownProseParser.collectExcludedHashtagRanges(in: document, mapper: mapper)
        var codeRanges: [NSRange] = []

        func clamped(_ range: NSRange) -> NSRange? {
            guard range.location >= 0, range.location < fullLength, range.length > 0 else { return nil }
            let len = min(range.length, fullLength - range.location)
            return len > 0 ? NSRange(location: range.location, length: len) : nil
        }

        func applySymbolicTrait(_ trait: UIFontDescriptor.SymbolicTraits, to range: NSRange) {
            guard let safe = clamped(range) else { return }
            output.enumerateAttribute(.font, in: safe, options: []) { value, subRange, _ in
                let current = (value as? UIFont) ?? bodyFont
                let combined = current.fontDescriptor.symbolicTraits.union(trait)
                if let desc = current.fontDescriptor.withSymbolicTraits(combined) {
                    output.addAttribute(.font, value: UIFont(descriptor: desc, size: current.pointSize), range: subRange)
                }
            }
        }

        func muteDelimiters(in range: NSRange, leading: Int, trailing: Int) {
            if leading > 0, let leadRange = clamped(NSRange(location: range.location, length: leading)) {
                output.addAttribute(.foregroundColor, value: UIColor.tertiaryLabel, range: leadRange)
            }
            if trailing > 0, let trailRange = clamped(NSRange(location: NSMaxRange(range) - trailing, length: trailing)) {
                output.addAttribute(.foregroundColor, value: UIColor.tertiaryLabel, range: trailRange)
            }
        }

        func walk(_ node: Markup) {
            switch node {
            case let heading as Heading:
                if let sr = heading.range, let range = clamped(mapper.nsRange(for: sr)) {
                    let font: UIFont
                    switch heading.level {
                    case 1: font = AppearanceTypography.uiFont(for: fontSetting, pointSize: bodyFont.pointSize + 9, weight: .bold)
                    case 2: font = AppearanceTypography.uiFont(for: fontSetting, pointSize: bodyFont.pointSize + 4, weight: .bold)
                    case 3: font = AppearanceTypography.uiFont(for: fontSetting, pointSize: bodyFont.pointSize + 2, weight: .semibold)
                    case 4: font = AppearanceTypography.uiFont(for: fontSetting, pointSize: bodyFont.pointSize + 1, weight: .semibold)
                    default: font = AppearanceTypography.uiFont(for: fontSetting, pointSize: bodyFont.pointSize, weight: .semibold)
                    }
                    let para = NSMutableParagraphStyle()
                    para.lineSpacing = 4
                    para.paragraphSpacingBefore = range.location == 0 ? 0 : (heading.level <= 2 ? 12 : 8)
                    para.paragraphSpacing = 4
                    output.addAttributes([.font: font, .paragraphStyle: para], range: range)

                    let lineStr = ns.substring(with: range)
                    let hashes = lineStr.prefix(while: { $0 == "#" }).count
                    if hashes > 0 {
                        let prefixLen = min(range.length, hashes + (lineStr.dropFirst(hashes).hasPrefix(" ") ? 1 : 0))
                        muteDelimiters(in: range, leading: prefixLen, trailing: 0)
                    }
                }
                for child in heading.children { walk(child) }

            case let quote as BlockQuote:
                if let sr = quote.range, let range = clamped(mapper.nsRange(for: sr)) {
                    let para = NSMutableParagraphStyle()
                    para.lineSpacing = 4
                    para.paragraphSpacing = 5
                    para.firstLineHeadIndent = 12
                    para.headIndent = 12
                    output.addAttributes([
                        .paragraphStyle: para,
                        .foregroundColor: UIColor.secondaryLabel
                    ], range: range)
                    applySymbolicTrait(.traitItalic, to: range)
                }
                for child in quote.children { walk(child) }

            case let listItem as ListItem:
                if let sr = listItem.range, let range = clamped(mapper.nsRange(for: sr)) {
                    let lineStr = ns.substring(with: range)
                    let leadingSpaces = lineStr.prefix(while: { $0 == " " || $0 == "\t" })
                    let rest = lineStr.dropFirst(leadingSpaces.count)
                    var markerLen = 0
                    if rest.hasPrefix("- ") || rest.hasPrefix("* ") || rest.hasPrefix("+ ") {
                        markerLen = 1
                    } else {
                        let digits = rest.prefix(while: { $0.isNumber })
                        if !digits.isEmpty && rest.dropFirst(digits.count).hasPrefix(". ") {
                            markerLen = digits.count + 1
                        }
                    }
                    if markerLen > 0, let markerRange = clamped(NSRange(location: range.location + leadingSpaces.utf16.count, length: markerLen)) {
                        output.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: markerRange)
                    }
                }
                for child in listItem.children { walk(child) }

            case let codeBlock as CodeBlock:
                if let sr = codeBlock.range, let range = clamped(mapper.nsRange(for: sr)) {
                    codeRanges.append(range)
                    output.addAttributes([
                        .font: monoFont,
                        .backgroundColor: UIColor.secondarySystemFill.withAlphaComponent(0.6)
                    ], range: range)
                }

            case let table as Table:
                if let sr = table.range, let range = clamped(mapper.nsRange(for: sr)) {
                    output.addAttribute(.font, value: monoFont, range: range)
                }
                for child in table.children { walk(child) }

            case is ThematicBreak:
                if let sr = node.range, let range = clamped(mapper.nsRange(for: sr)) {
                    output.addAttribute(.foregroundColor, value: UIColor.tertiaryLabel, range: range)
                }

            case let strong as Strong:
                if let sr = strong.range, let range = clamped(mapper.nsRange(for: sr)) {
                    applySymbolicTrait(.traitBold, to: range)
                    let raw = ns.substring(with: range)
                    if (raw.hasPrefix("**") && raw.hasSuffix("**")) || (raw.hasPrefix("__") && raw.hasSuffix("__")),
                       range.length > 4 {
                        muteDelimiters(in: range, leading: 2, trailing: 2)
                    }
                }
                for child in strong.children { walk(child) }

            case let emphasis as Emphasis:
                if let sr = emphasis.range, let range = clamped(mapper.nsRange(for: sr)) {
                    applySymbolicTrait(.traitItalic, to: range)
                    let raw = ns.substring(with: range)
                    if (raw.hasPrefix("*") && raw.hasSuffix("*")) || (raw.hasPrefix("_") && raw.hasSuffix("_")),
                       range.length > 2 {
                        muteDelimiters(in: range, leading: 1, trailing: 1)
                    }
                }
                for child in emphasis.children { walk(child) }

            case let strike as Strikethrough:
                if let sr = strike.range, let range = clamped(mapper.nsRange(for: sr)) {
                    output.addAttributes([
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                        .strikethroughColor: UIColor.secondaryLabel,
                        .foregroundColor: UIColor.secondaryLabel
                    ], range: range)
                    let raw = ns.substring(with: range)
                    if raw.hasPrefix("~~") && raw.hasSuffix("~~") && range.length > 4 {
                        muteDelimiters(in: range, leading: 2, trailing: 2)
                    }
                }
                for child in strike.children { walk(child) }

            case let inlineCode as InlineCode:
                if let sr = inlineCode.range, let range = clamped(mapper.nsRange(for: sr)) {
                    codeRanges.append(range)
                    output.addAttributes([
                        .font: monoFont,
                        .backgroundColor: UIColor.secondarySystemFill
                    ], range: range)
                }

            case let link as Markdown.Link:
                if let sr = link.range, let range = clamped(mapper.nsRange(for: sr)) {
                    output.addAttributes([
                        .foregroundColor: accentColor,
                        .segmentedPillColor: accentColor
                    ], range: range)
                    if let dest = link.destination, !dest.isEmpty {
                        links.append(StyledLinkRange(range: range, target: dest))
                    }
                }
                for child in link.children { walk(child) }

            default:
                for child in node.children { walk(child) }
            }
        }

        walk(document)

        // Style [[wikilinks]] outside code ranges
        for match in wikilinkRegex.matches(in: markdown, range: NSRange(location: 0, length: fullLength)) {
            if codeRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                continue
            }
            let target = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
            guard !target.isEmpty else { continue }
            excludedForHashtags.append(match.range)
            output.addAttribute(.foregroundColor, value: accentColor, range: match.range)
            output.addAttribute(.segmentedPillColor, value: accentColor, range: match.range)
            muteDelimiters(in: match.range, leading: 2, trailing: 2)
            links.append(StyledLinkRange(range: match.range, target: target))
        }

        // Style #hashtags using WorkspaceHashtags.spans(in:) filtered outside code, links, and wikilinks
        var styledHashtags: [(range: NSRange, tag: String)] = []
        for span in WorkspaceHashtags.spans(in: markdown) {
            if excludedForHashtags.contains(where: { NSIntersectionRange($0, span.range).length > 0 }) {
                continue
            }
            if let safe = clamped(span.range) {
                let color = HashtagColor.foreground(for: span.tag)
                output.addAttributes([
                    .foregroundColor: color,
                    .segmentedPillColor: color
                ], range: safe)
                styledHashtags.append((safe, span.tag))
            }
        }

        return StyledResult(attributedText: output, links: links, hashtags: styledHashtags)
    }
}
