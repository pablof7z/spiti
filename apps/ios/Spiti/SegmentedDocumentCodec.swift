import Foundation
import NotesPeer

struct SegmentedChecklistItem: Identifiable, Equatable, Hashable {
    var id: UUID = UUID()
    var isChecked: Bool
    var title: String
    var linkTarget: String?
    var wikilinkAlias: String? = nil
    var usesWikilink: Bool = true
    var usesBareFileLink: Bool = false
    var indentLevel: Int = 0

    func toInlineMarkdown() -> String {
        if let linkTarget, !linkTarget.isEmpty {
            if usesBareFileLink {
                return "[\(linkTarget)]"
            } else if usesWikilink {
                if let alias = wikilinkAlias, !alias.isEmpty {
                    return "[[\(linkTarget)|\(alias)]]"
                } else {
                    return "[[\(linkTarget)]]"
                }
            } else {
                let safeTitle = title.isEmpty ? WorkspacePath.displayName(for: linkTarget) : title
                return "[\(safeTitle)](\(linkTarget))"
            }
        }
        return title
    }

    func toMarkdownLine() -> String {
        let indent = String(repeating: "  ", count: max(0, indentLevel))
        let box = isChecked ? "- [x] " : "- [ ] "
        return "\(indent)\(box)\(toInlineMarkdown())"
    }
}

struct SegmentedLinkListItem: Identifiable, Equatable, Hashable {
    var id: UUID = UUID()
    var bulletMarker: String = "-"
    var target: String
    var label: String
    var alias: String? = nil
    var usesWikilink: Bool = true

    func toMarkdownLine() -> String {
        let marker = bulletMarker.isEmpty ? "-" : bulletMarker
        let cleanTarget = target
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if usesWikilink {
            let safeTarget = cleanTarget
                .replacingOccurrences(of: "|", with: "")
                .replacingOccurrences(of: "]]", with: "")
                .replacingOccurrences(of: "[[", with: "")
            if let alias = alias?.trimmingCharacters(in: .whitespacesAndNewlines), !alias.isEmpty {
                let safeAlias = alias
                    .replacingOccurrences(of: "|", with: "")
                    .replacingOccurrences(of: "]]", with: "")
                    .replacingOccurrences(of: "[[", with: "")
                if !safeAlias.isEmpty {
                    return "\(marker) [[\(safeTarget)|\(safeAlias)]]"
                }
            }
            return "\(marker) [[\(safeTarget)]]"
        }
        let rawLabel = label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? WorkspacePath.displayName(for: cleanTarget)
            : label
        let safeLabel = rawLabel
            .replacingOccurrences(of: "[", with: "(")
            .replacingOccurrences(of: "]", with: ")")
            .replacingOccurrences(of: "\n", with: " ")
        let safeURL = cleanTarget
            .replacingOccurrences(of: "(", with: "%28")
            .replacingOccurrences(of: ")", with: "%29")
        return "\(marker) [\(safeLabel)](\(safeURL))"
    }
}

enum MarkdownTableAlignment: Equatable {
    case left
    case center
    case right
}

struct SegmentedTable: Equatable {
    var alignments: [MarkdownTableAlignment]
    var header: [String]
    var rows: [[String]]

    var columnCount: Int {
        max(header.count, alignments.count, rows.map(\.count).max() ?? 0)
    }

    func toMarkdown() -> String {
        let cols = max(1, columnCount)
        func escapeCell(_ text: String) -> String {
            text
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "|", with: "\\|")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func formatRow(_ cells: [String]) -> String {
            let padded = (0..<cols).map { idx in
                idx < cells.count ? escapeCell(cells[idx]) : ""
            }
            return "| " + padded.joined(separator: " | ") + " |"
        }
        let sep = "| " + (0..<cols).map { idx -> String in
            let align = idx < alignments.count ? alignments[idx] : .left
            switch align {
            case .left: return "---"
            case .center: return ":---:"
            case .right: return "---:"
            }
        }.joined(separator: " | ") + " |"

        var lines: [String] = [formatRow(header), sep]
        for row in rows {
            lines.append(formatRow(row))
        }
        return lines.joined(separator: "\n")
    }
}

enum SegmentedBlock: Identifiable, Equatable {
    case prose(id: UUID = UUID(), text: String)
    case checklist(id: UUID = UUID(), items: [SegmentedChecklistItem])
    case linkList(id: UUID = UUID(), items: [SegmentedLinkListItem])
    case table(id: UUID = UUID(), table: SegmentedTable)
    case cards(id: UUID = UUID(), rawCode: String, fence: String = "```")
    case inlineView(id: UUID = UUID(), rawCode: String, fence: String = "```")
    case kanbanColumn(id: UUID = UUID(), rawCode: String, fence: String = "```")
    case mermaid(id: UUID = UUID(), rawCode: String, fence: String = "```")
    case pluginBlock(id: UUID = UUID(), language: String, rawCode: String, fence: String = "```")
    case attachment(id: UUID = UUID(), label: String, target: String)

    var id: UUID {
        switch self {
        case .prose(let id, _): return id
        case .checklist(let id, _): return id
        case .linkList(let id, _): return id
        case .table(let id, _): return id
        case .cards(let id, _, _): return id
        case .inlineView(let id, _, _): return id
        case .kanbanColumn(let id, _, _): return id
        case .mermaid(let id, _, _): return id
        case .pluginBlock(let id, _, _, _): return id
        case .attachment(let id, _, _): return id
        }
    }
}

struct SegmentedDocument: Equatable {
    var title: String
    var hasLeadingTitle: Bool
    var blocks: [SegmentedBlock]
    var blockRanges: [NSRange] = []
}

/// Declarative specification for an embedded `` ```kanban-column `` fenced block inside a note.
struct KanbanColumnBlockSpec: Equatable, Hashable, Sendable {
    static let fenceLanguage = "kanban-column"

    var path: String
    var column: String

    init(path: String, column: String) {
        self.path = path.trimmingCharacters(in: .whitespacesAndNewlines)
        self.column = column.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum SegmentedDocumentCodec {
    static func removingProseLines(
        from body: String,
        blockRange: NSRange,
        expectedSource: String,
        lines: Range<Int>
    ) -> String? {
        let source = body as NSString
        guard NSMaxRange(blockRange) <= source.length,
              source.substring(with: blockRange).utf16.elementsEqual(expectedSource.utf16) else { return nil }

        let sourceLines = expectedSource.components(separatedBy: "\n")
        guard !lines.isEmpty, lines.lowerBound >= 0, lines.upperBound <= sourceLines.count else { return nil }
        let start = blockRange.location + sourceLines.prefix(lines.lowerBound).reduce(0) { $0 + $1.utf16.count + 1 }
        let length = sourceLines[lines].reduce(0) { $0 + $1.utf16.count + 1 } - 1
        let removal = source.lineRange(for: NSRange(location: start, length: length))
        return source.replacingCharacters(in: removal, with: "")
    }

    static func parse(
        _ body: String,
        preservingIDsFrom existingBlocks: [SegmentedBlock] = [],
        pluginFenceLanguages: Set<String> = []
    ) -> SegmentedDocument {
        let normalizedPluginFenceLanguages = Set(
            pluginFenceLanguages.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        )
        let rawLines = body.components(separatedBy: "\n")
        var title = ""
        var hasLeadingTitle = false
        var startIndex = 0

        for (idx, line) in rawLines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            let leadingSpaces = line.prefix(while: { $0 == " " }).count
            let isIndentedCode = line.hasPrefix("\t") || leadingSpaces >= 4
            if !isIndentedCode && (trimmed == "#" || trimmed.hasPrefix("# ")) {
                title = trimmed == "#" ? "" : String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                hasLeadingTitle = true
                startIndex = idx + 1
                while startIndex < rawLines.count && rawLines[startIndex].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    startIndex += 1
                }
            }
            break
        }

        let nsBody = body as NSString
        let bodyStart = min(rawLines.prefix(startIndex).reduce(0) { $0 + $1.utf16.count + 1 }, nsBody.length)
        let segments: [(offset: Int, text: String)] = bodyStart < nsBody.length
            ? [(bodyStart, nsBody.substring(from: bodyStart))]
            : []

        var blocks: [SegmentedBlock] = []
        var blockRanges: [NSRange] = []

        for segment in segments {

            let lines = segment.text.components(separatedBy: "\n")
            var lineOffsets: [Int] = []
            lineOffsets.reserveCapacity(lines.count)
            do {
                var offset = segment.offset
                for line in lines {
                    lineOffsets.append(offset)
                    offset += line.utf16.count + 1
                }
            }
            var proseBuffer: [(text: String, range: NSRange)] = []
            var checklistRanges: [NSRange] = []
            var checklistBuffer: [SegmentedChecklistItem] = []
            var linkListBuffer: [(item: SegmentedLinkListItem, rawLine: String, range: NSRange)] = []
            var linkListPrecededByNonLinkBullet = false

            func flushProse() {
                while proseBuffer.first?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
                    proseBuffer.removeFirst()
                }
                while proseBuffer.last?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true {
                    proseBuffer.removeLast()
                }
                if let first = proseBuffer.first, let last = proseBuffer.last {
                    blocks.append(.prose(text: proseBuffer.map(\.text).joined(separator: "\n")))
                    blockRanges.append(NSUnionRange(first.range, last.range))
                    proseBuffer.removeAll()
                }
            }

            func flushChecklist() {
                if let first = checklistRanges.first, let last = checklistRanges.last {
                    blocks.append(.checklist(items: checklistBuffer))
                    blockRanges.append(NSUnionRange(first, last))
                    checklistRanges.removeAll()
                    checklistBuffer.removeAll()
                }
            }

            func flushLinkList(followedByNonLinkBullet: Bool = false) {
                guard let first = linkListBuffer.first, let last = linkListBuffer.last else { return }
                let isStandaloneSingle = linkListBuffer.count == 1 && !linkListPrecededByNonLinkBullet && !followedByNonLinkBullet
                if linkListBuffer.count >= 2 || isStandaloneSingle {
                    flushProse()
                    blocks.append(.linkList(items: linkListBuffer.map(\.item)))
                    blockRanges.append(NSUnionRange(first.range, last.range))
                } else {
                    for entry in linkListBuffer {
                        proseBuffer.append((entry.rawLine, entry.range))
                    }
                }
                linkListBuffer.removeAll()
                linkListPrecededByNonLinkBullet = false
            }

            var activeFence: (marker: Character, count: Int)? = nil
            var previousLineWasBlank = true
            var previousLineWasNonLinkBullet = false
            var lineIndex = 0

            while lineIndex < lines.count {
                let line = lines[lineIndex]
                let range = NSRange(location: lineOffsets[lineIndex], length: line.utf16.count)
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)

                if let fence = activeFence {
                    proseBuffer.append((line, range))
                    if isClosingFence(line, marker: fence.marker, minCount: fence.count) {
                        activeFence = nil
                    }
                    previousLineWasBlank = false
                    previousLineWasNonLinkBullet = false
                    lineIndex += 1
                    continue
                }
                if let opened = openingFence(line),
                   let closingIdx = matchingClosingFenceIndex(in: lines, after: lineIndex, marker: opened.marker, minCount: opened.count) {
                    flushChecklist()
                    flushLinkList()
                    #if canImport(UIKit)
                    if let rendererName = MarkdownBlockRendererRegistry.normalizedRendererName(opened.language) {
                        let bodyLines = Array(lines[(lineIndex + 1)..<closingIdx])
                        let rawCode = bodyLines.joined(separator: "\n")
                        if let resolved = MarkdownBlockRendererRegistry.resolve(language: rendererName, code: rawCode) {
                            flushProse()
                            let closeRange = NSRange(location: lineOffsets[closingIdx], length: lines[closingIdx].utf16.count)
                            let fenceStr = String(repeating: String(opened.marker), count: opened.count)
                            switch resolved {
                            case .cards:
                                blocks.append(.cards(rawCode: rawCode, fence: fenceStr))
                            case .inlineView:
                                blocks.append(.inlineView(rawCode: rawCode, fence: fenceStr))
                            case .kanbanColumn:
                                blocks.append(.kanbanColumn(rawCode: rawCode, fence: fenceStr))
                            case .mermaid:
                                blocks.append(.mermaid(rawCode: rawCode, fence: fenceStr))
                            }
                            blockRanges.append(NSUnionRange(range, closeRange))
                            previousLineWasBlank = false
                            previousLineWasNonLinkBullet = false
                            lineIndex = closingIdx + 1
                            continue
                        }
                    }
                    #endif
                    if let rawLang = opened.language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                       !rawLang.isEmpty,
                       normalizedPluginFenceLanguages.contains(rawLang) {
                        let bodyLines = Array(lines[(lineIndex + 1)..<closingIdx])
                        let rawCode = bodyLines.joined(separator: "\n")
                        flushProse()
                        let closeRange = NSRange(location: lineOffsets[closingIdx], length: lines[closingIdx].utf16.count)
                        let fenceStr = String(repeating: String(opened.marker), count: opened.count)
                        blocks.append(.pluginBlock(language: rawLang, rawCode: rawCode, fence: fenceStr))
                        blockRanges.append(NSUnionRange(range, closeRange))
                        previousLineWasBlank = false
                        previousLineWasNonLinkBullet = false
                        lineIndex = closingIdx + 1
                        continue
                    }
                    activeFence = (opened.marker, opened.count)
                    proseBuffer.append((line, range))
                    previousLineWasBlank = false
                    previousLineWasNonLinkBullet = false
                    lineIndex += 1
                    continue
                }

                let leadingSpaces = line.prefix(while: { $0 == " " }).count
                let isIndentedCodeCandidate = checklistBuffer.isEmpty && linkListBuffer.isEmpty
                    && (line.hasPrefix("\t") || leadingSpaces >= 4)
                    && (previousLineWasBlank || !proseBuffer.isEmpty)

                if !isIndentedCodeCandidate, let item = parseChecklistLine(line) {
                    flushLinkList()
                    flushProse()
                    checklistBuffer.append(item)
                    checklistRanges.append(range)
                    previousLineWasBlank = false
                    previousLineWasNonLinkBullet = false
                    lineIndex += 1
                    continue
                }

                if !isIndentedCodeCandidate, let img = parseStandaloneImageLine(line) {
                    flushChecklist()
                    flushLinkList()
                    flushProse()
                    blocks.append(.attachment(label: img.alt, target: img.target))
                    blockRanges.append(range)
                    previousLineWasBlank = false
                    previousLineWasNonLinkBullet = false
                    lineIndex += 1
                    continue
                }

                if !isIndentedCodeCandidate,
                   let parsedTable = parseTableBlock(in: lines, startingAt: lineIndex) {
                    flushChecklist()
                    flushLinkList()
                    flushProse()
                    let lastRowIdx = parsedTable.endIndex - 1
                    let endRange = NSRange(location: lineOffsets[lastRowIdx], length: lines[lastRowIdx].utf16.count)
                    blocks.append(.table(table: parsedTable.table))
                    blockRanges.append(NSUnionRange(range, endRange))
                    previousLineWasBlank = false
                    previousLineWasNonLinkBullet = false
                    lineIndex = parsedTable.endIndex
                    continue
                }

                if !isIndentedCodeCandidate,
                   let linkItem = parseLinkListLine(line),
                   !hasIndentedContinuation(in: lines, after: lineIndex) {
                    flushChecklist()
                    if linkListBuffer.isEmpty {
                        linkListPrecededByNonLinkBullet = previousLineWasNonLinkBullet
                    }
                    linkListBuffer.append((linkItem, line, range))
                    previousLineWasBlank = false
                    previousLineWasNonLinkBullet = false
                    lineIndex += 1
                    continue
                }

                let isNonLinkBullet = !isIndentedCodeCandidate && isUnorderedBulletLine(line)
                flushChecklist()
                flushLinkList(followedByNonLinkBullet: isNonLinkBullet)
                proseBuffer.append((line, range))
                previousLineWasBlank = trimmed.isEmpty
                previousLineWasNonLinkBullet = isNonLinkBullet
                lineIndex += 1
            }

            flushChecklist()
            flushLinkList()
            flushProse()
        }

        let reconciledBlocks = existingBlocks.isEmpty
            ? blocks
            : reconcileIDs(from: existingBlocks, into: blocks)
        return SegmentedDocument(title: title, hasLeadingTitle: hasLeadingTitle, blocks: reconciledBlocks, blockRanges: blockRanges)
    }

    /// Returns true if the given UTF-16 selection falls within a checklist block in the body.
    static func isChecklistSelection(_ selection: NSRange, in body: String) -> Bool {
        let doc = parse(body)
        return doc.blockRanges.indices.contains { index in
            let range = doc.blockRanges[index]
            guard selection.location >= range.location && selection.location <= NSMaxRange(range) else {
                return false
            }
            if case .checklist = doc.blocks[index] {
                return true
            }
            return false
        }
    }

    /// Projects local changes onto the source spans owned by the previous canvas.
    static func applyingChanges(
        from previous: SegmentedDocument,
        to edited: SegmentedDocument,
        in body: String,
        pluginFenceLanguages: Set<String> = []
    ) -> String {
        let source = body as NSString
        let projection = parse(
            body,
            preservingIDsFrom: previous.blocks,
            pluginFenceLanguages: pluginFenceLanguages
        )
        let old = projection.blocks
        let new = edited.blocks.filter { markdown(for: $0) != "" }
        let ranges = projection.blockRanges
        let removed = Set(new.map(\.id).difference(from: old.map(\.id)).removals.compactMap { change -> UUID? in
            guard case .remove(_, let id, _) = change else { return nil }
            return id
        })
        let oldByID = Dictionary(uniqueKeysWithValues: old.indices.map { (old[$0].id, $0) })
        let result = NSMutableString(string: body)

        func render(_ block: SegmentedBlock) -> String {
            guard let index = oldByID[block.id] else { return markdown(for: block) }
            let raw = source.substring(with: ranges[index])
            if old[index] == block { return raw }
            if case .checklist(_, let oldItems) = old[index],
               case .checklist(_, let items) = block {
                let lines = raw.components(separatedBy: "\n")
                let oldLines = Dictionary(uniqueKeysWithValues: zip(oldItems.map(\.id), zip(oldItems, lines)))
                return items.map { item in
                    guard let (before, line) = oldLines[item.id] else { return item.toMarkdownLine() }
                    return updatingChecklistLine(line, from: before, to: item)
                }.joined(separator: "\n")
            }
            if case .linkList(_, let oldItems) = old[index],
               case .linkList(_, let items) = block {
                let lines = raw.components(separatedBy: "\n")
                let oldLines = Dictionary(uniqueKeysWithValues: zip(oldItems.map(\.id), zip(oldItems, lines)))
                return items.map { item in
                    guard let (before, line) = oldLines[item.id] else { return item.toMarkdownLine() }
                    return before == item ? line : item.toMarkdownLine()
                }.joined(separator: "\n")
            }
            return markdown(for: block)
        }

        // Stable blocks delimit independent replacements. Apply from the end so earlier ranges stay valid.
        let anchors = new.enumerated().compactMap { index, block -> (Int, Int)? in
            guard !removed.contains(block.id), let oldIndex = oldByID[block.id] else { return nil }
            return (oldIndex, index)
        }
        let boundaries = [(-1, -1)] + anchors + [(old.count, new.count)]
        for index in (1..<boundaries.count).reversed() {
            let (leftOld, leftNew) = boundaries[index - 1]
            let (rightOld, rightNew) = boundaries[index]
            let inserted = new[(leftNew + 1)..<rightNew].map(render).joined(separator: "\n\n")
            if leftOld + 1 < rightOld {
                let first = ranges[leftOld + 1]
                let last = ranges[rightOld - 1]
                var span = NSUnionRange(first, last)
                if inserted.isEmpty, rightOld < old.count {
                    span.length = ranges[rightOld].location - span.location
                }
                result.replaceCharacters(in: span, with: inserted)
            } else if !inserted.isEmpty {
                if rightOld < old.count {
                    result.insert(inserted + "\n\n", at: ranges[rightOld].location)
                } else if leftOld >= 0 {
                    result.insert("\n\n" + inserted, at: NSMaxRange(ranges[leftOld]))
                } else {
                    let separator = body.isEmpty || body.hasSuffix("\n\n") ? "" : body.hasSuffix("\n") ? "\n" : "\n\n"
                    result.append(separator + inserted + "\n")
                }
            }
            if leftOld >= 0, old[leftOld] != new[leftNew] {
                result.replaceCharacters(in: ranges[leftOld], with: render(new[leftNew]))
            }
        }
        let updated = result as String
        guard edited.title != previous.title || edited.hasLeadingTitle != previous.hasLeadingTitle else { return updated }
        return updatingLeadingTitle(inBody: updated, to: edited.title)
    }

    static func markdown(for block: SegmentedBlock) -> String {
        switch block {
        case .prose(_, let text): return text
        case .checklist(_, let items): return items.map { $0.toMarkdownLine() }.joined(separator: "\n")
        case .linkList(_, let items): return items.map { $0.toMarkdownLine() }.joined(separator: "\n")
        case .table(_, let table): return table.toMarkdown()
        case .cards(_, let rawCode, let fence):
            return Self.formatFencedBlock(language: "cards", rawCode: rawCode, preferredFence: fence)
        case .inlineView(_, let rawCode, let fence):
            return Self.formatFencedBlock(language: ViewDocument.fenceLanguage, rawCode: rawCode, preferredFence: fence)
        case .kanbanColumn(_, let rawCode, let fence):
            return Self.formatFencedBlock(language: KanbanColumnBlockSpec.fenceLanguage, rawCode: rawCode, preferredFence: fence)
        case .mermaid(_, let rawCode, let fence):
            return Self.formatFencedBlock(language: "mermaid", rawCode: rawCode, preferredFence: fence)
        case .pluginBlock(_, let language, let rawCode, let fence):
            return Self.formatFencedBlock(language: language, rawCode: rawCode, preferredFence: fence)
        case .attachment(_, let label, let target):
            return "![\(label)](\(WorkspacePath.markdownDestination(for: target)))"
        }
    }

    private static func updatingChecklistLine(
        _ line: String,
        from before: SegmentedChecklistItem,
        to after: SegmentedChecklistItem
    ) -> String {
        if before == after { return line }
        var result = line
        if before.title != after.title || before.linkTarget != after.linkTarget ||
            before.usesWikilink != after.usesWikilink || before.usesBareFileLink != after.usesBareFileLink ||
            before.wikilinkAlias != after.wikilinkAlias {
            let oldIndent = line.prefix { $0 == " " || $0 == "\t" }
            let prefix = line.dropFirst(oldIndent.count).prefix(5)
            let newContent = after.toMarkdownLine().dropFirst(after.indentLevel * 2 + 6)
            result = String(oldIndent) + prefix + " " + newContent
        }
        if before.isChecked != after.isChecked {
            let indent = result.prefix { $0 == " " || $0 == "\t" }
            let mark = result.index(result.startIndex, offsetBy: indent.count + 3)
            result.replaceSubrange(mark...mark, with: after.isChecked ? "x" : " ")
        }
        if before.indentLevel != after.indentLevel {
            let content = result.drop(while: { $0 == " " || $0 == "\t" })
            result = String(repeating: "  ", count: after.indentLevel) + content
        }
        return result
    }

    private static func openingFence(_ line: String) -> (marker: Character, count: Int, leadingIndent: String, language: String?)? {
        let leadingSpaces = line.prefix(while: { $0 == " " }).count
        guard leadingSpaces <= 3 else { return nil }
        let rest = line.dropFirst(leadingSpaces)
        guard let first = rest.first, first == "`" || first == "~" else { return nil }
        let count = rest.prefix(while: { $0 == first }).count
        guard count >= 3 else { return nil }
        let info = rest.dropFirst(count)
        if first == "`", info.contains("`") { return nil }
        let trimmedInfo = info.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstToken = trimmedInfo.prefix { !$0.isWhitespace }
        let language = firstToken.isEmpty ? nil : String(firstToken)
        return (first, count, String(repeating: " ", count: leadingSpaces), language)
    }

    private static func isClosingFence(_ line: String, marker: Character, minCount: Int) -> Bool {
        let leadingSpaces = line.prefix(while: { $0 == " " }).count
        guard leadingSpaces <= 3 else { return false }
        let rest = line.dropFirst(leadingSpaces)
        guard rest.first == marker else { return false }
        let count = rest.prefix(while: { $0 == marker }).count
        guard count >= minCount else { return false }
        return rest.dropFirst(count).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func matchingClosingFenceIndex(
        in lines: [String],
        after index: Int,
        marker: Character,
        minCount: Int
    ) -> Int? {
        guard index + 1 < lines.count else { return nil }
        for nextIndex in (index + 1)..<lines.count {
            if isClosingFence(lines[nextIndex], marker: marker, minCount: minCount) {
                return nextIndex
            }
        }
        return nil
    }

    private static func hasMatchingClosingFence(
        in lines: [String],
        after index: Int,
        marker: Character,
        minCount: Int
    ) -> Bool {
        matchingClosingFenceIndex(in: lines, after: index, marker: marker, minCount: minCount) != nil
    }

    static func reconcileIDs(from oldBlocks: [SegmentedBlock], into newBlocks: [SegmentedBlock]) -> [SegmentedBlock] {
        enum Kind { case prose, checklist, linkList, table, cards, inlineView, kanbanColumn, mermaid, pluginBlock, image }
        func kind(of block: SegmentedBlock) -> Kind {
            switch block {
            case .prose: return .prose
            case .checklist: return .checklist
            case .linkList: return .linkList
            case .table: return .table
            case .cards: return .cards
            case .inlineView: return .inlineView
            case .kanbanColumn: return .kanbanColumn
            case .mermaid: return .mermaid
            case .pluginBlock: return .pluginBlock
            case .attachment: return .image
            }
        }
        func sameContent(_ a: SegmentedBlock, _ b: SegmentedBlock) -> Bool {
            switch (a, b) {
            case (.prose(_, let t1), .prose(_, let t2)): return t1 == t2
            case (.attachment(_, let a1, let t1), .attachment(_, let a2, let t2)): return a1 == a2 && t1 == t2
            case (.checklist(_, let i1), .checklist(_, let i2)):
                return i1.map(\.title) == i2.map(\.title) && i1.map(\.linkTarget) == i2.map(\.linkTarget)
            case (.linkList(_, let i1), .linkList(_, let i2)):
                return i1.map(\.target) == i2.map(\.target) && i1.map(\.alias) == i2.map(\.alias)
            case (.table(_, let t1), .table(_, let t2)):
                return t1 == t2
            case (.cards(_, let c1, _), .cards(_, let c2, _)):
                return c1 == c2
            case (.inlineView(_, let v1, _), .inlineView(_, let v2, _)):
                return v1 == v2
            case (.kanbanColumn(_, let k1, _), .kanbanColumn(_, let k2, _)):
                return k1 == k2
            case (.mermaid(_, let m1, _), .mermaid(_, let m2, _)):
                return m1 == m2
            case (.pluginBlock(_, let l1, let c1, _), .pluginBlock(_, let l2, let c2, _)):
                return l1 == l2 && c1 == c2
            default: return false
            }
        }
        func reconcileLinkListItems(from oldItems: [SegmentedLinkListItem], into newItems: [SegmentedLinkListItem]) -> [SegmentedLinkListItem] {
            var usedOld = Set<Int>()
            var result = newItems
            for (newIdx, item) in newItems.enumerated() {
                if let matchIdx = oldItems.indices.first(where: { idx in
                    !usedOld.contains(idx) && oldItems[idx].target == item.target
                }) {
                    usedOld.insert(matchIdx)
                    result[newIdx].id = oldItems[matchIdx].id
                }
            }
            for newIdx in result.indices {
                if oldItems.contains(where: { $0.id == result[newIdx].id }) { continue }
                if let matchIdx = oldItems.indices.first(where: { !usedOld.contains($0) }) {
                    usedOld.insert(matchIdx)
                    result[newIdx].id = oldItems[matchIdx].id
                }
            }
            return result
        }
        func reconcileChecklistItems(from oldItems: [SegmentedChecklistItem], into newItems: [SegmentedChecklistItem]) -> [SegmentedChecklistItem] {
            var usedOld = Set<Int>()
            var result = newItems
            // First pass: exact linkTarget or title match
            for (newIdx, item) in newItems.enumerated() {
                if let matchIdx = oldItems.indices.first(where: { idx in
                    !usedOld.contains(idx) && (
                        (item.linkTarget != nil && oldItems[idx].linkTarget == item.linkTarget)
                        || (item.linkTarget == nil && oldItems[idx].linkTarget == nil && oldItems[idx].title == item.title)
                    )
                }) {
                    usedOld.insert(matchIdx)
                    result[newIdx].id = oldItems[matchIdx].id
                }
            }
            // Second pass: positional fallback
            for newIdx in result.indices {
                if oldItems.contains(where: { $0.id == result[newIdx].id }) { continue }
                if let matchIdx = oldItems.indices.first(where: { !usedOld.contains($0) }) {
                    usedOld.insert(matchIdx)
                    result[newIdx].id = oldItems[matchIdx].id
                }
            }
            return result
        }
        func applyingID(from oldBlock: SegmentedBlock, to newBlock: SegmentedBlock) -> SegmentedBlock {
            switch (oldBlock, newBlock) {
            case (.prose(let id, _), .prose(_, let text)):
                return .prose(id: id, text: text)
            case (.checklist(let id, let oldItems), .checklist(_, let newItems)):
                return .checklist(id: id, items: reconcileChecklistItems(from: oldItems, into: newItems))
            case (.linkList(let id, let oldItems), .linkList(_, let newItems)):
                return .linkList(id: id, items: reconcileLinkListItems(from: oldItems, into: newItems))
            case (.table(let id, _), .table(_, let table)):
                return .table(id: id, table: table)
            case (.cards(let id, _, _), .cards(_, let rawCode, let fence)):
                return .cards(id: id, rawCode: rawCode, fence: fence)
            case (.inlineView(let id, _, _), .inlineView(_, let rawCode, let fence)):
                return .inlineView(id: id, rawCode: rawCode, fence: fence)
            case (.kanbanColumn(let id, _, _), .kanbanColumn(_, let rawCode, let fence)):
                return .kanbanColumn(id: id, rawCode: rawCode, fence: fence)
            case (.mermaid(let id, _, _), .mermaid(_, let rawCode, let fence)):
                return .mermaid(id: id, rawCode: rawCode, fence: fence)
            case (.pluginBlock(let id, _, _, _), .pluginBlock(_, let language, let rawCode, let fence)):
                return .pluginBlock(id: id, language: language, rawCode: rawCode, fence: fence)
            case (.attachment(let id, _, _), .attachment(_, let label, let target)):
                return .attachment(id: id, label: label, target: target)
            default:
                return newBlock
            }
        }

        var usedOld = Set<Int>()
        var matched = Array<Int?>(repeating: nil, count: newBlocks.count)

        // Pass 1: exact content matches
        for (newIdx, newBlock) in newBlocks.enumerated() {
            if let oldIdx = oldBlocks.indices.first(where: { !usedOld.contains($0) && sameContent(oldBlocks[$0], newBlock) }) {
                usedOld.insert(oldIdx)
                matched[newIdx] = oldIdx
            }
        }
        // Pass 2: positional match within same block kind
        for (newIdx, newBlock) in newBlocks.enumerated() where matched[newIdx] == nil {
            let targetKind = kind(of: newBlock)
            if let oldIdx = oldBlocks.indices.first(where: { !usedOld.contains($0) && kind(of: oldBlocks[$0]) == targetKind }) {
                usedOld.insert(oldIdx)
                matched[newIdx] = oldIdx
            }
        }

        return newBlocks.enumerated().map { newIdx, newBlock in
            if let oldIdx = matched[newIdx] {
                return applyingID(from: oldBlocks[oldIdx], to: newBlock)
            }
            return newBlock
        }
    }

    static func serialize(_ document: SegmentedDocument) -> String {
        var sections: [String] = []
        let trimmedTitle = document.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty || document.hasLeadingTitle {
            sections.append("# \(trimmedTitle)")
        }

        for block in document.blocks {
            let rendered = markdown(for: block).trimmingCharacters(in: .newlines)
            if !rendered.isEmpty {
                sections.append(rendered)
            }
        }

        guard !sections.isEmpty else { return "" }
        return sections.joined(separator: "\n\n") + "\n"
    }

    static func parseChecklistLine(_ line: String) -> SegmentedChecklistItem? {
        let leadingSpaces = line.prefix(while: { $0 == " " || $0 == "\t" })
        let indentCount = leadingSpaces.reduce(0) { acc, ch in acc + (ch == "\t" ? 2 : 1) } / 2
        let trimmed = String(line.dropFirst(leadingSpaces.count))

        let isChecked: Bool
        let remainder: String
        if trimmed.hasPrefix("- [ ] ") || trimmed.hasPrefix("* [ ] ") || trimmed.hasPrefix("+ [ ] ") {
            isChecked = false
            remainder = String(trimmed.dropFirst(6))
        } else if trimmed == "- [ ]" || trimmed == "* [ ]" || trimmed == "+ [ ]" {
            isChecked = false
            remainder = ""
        } else if trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ")
                    || trimmed.hasPrefix("* [x] ") || trimmed.hasPrefix("* [X] ")
                    || trimmed.hasPrefix("+ [x] ") || trimmed.hasPrefix("+ [X] ") {
            isChecked = true
            remainder = String(trimmed.dropFirst(6))
        } else if trimmed == "- [x]" || trimmed == "- [X]"
                    || trimmed == "* [x]" || trimmed == "* [X]"
                    || trimmed == "+ [x]" || trimmed == "+ [X]" {
            isChecked = true
            remainder = ""
        } else {
            return nil
        }

        if let wiki = parseExactWikilink(remainder) {
            return SegmentedChecklistItem(
                isChecked: isChecked,
                title: wiki.label ?? WorkspacePath.displayName(for: wiki.target),
                linkTarget: wiki.target,
                wikilinkAlias: wiki.label,
                usesWikilink: true,
                indentLevel: max(0, indentCount)
            )
        }

        if let mdLink = parseExactMarkdownLink(remainder),
           !mdLink.href.lowercased().hasPrefix("household-member:") {
            return SegmentedChecklistItem(
                isChecked: isChecked,
                title: mdLink.title,
                linkTarget: mdLink.href,
                usesWikilink: false,
                indentLevel: max(0, indentCount)
            )
        }

        if let bareTarget = parseExactBareFileLink(remainder) {
            return SegmentedChecklistItem(
                isChecked: isChecked,
                title: WorkspacePath.displayName(for: bareTarget),
                linkTarget: bareTarget,
                usesWikilink: false,
                usesBareFileLink: true,
                indentLevel: max(0, indentCount)
            )
        }

        return SegmentedChecklistItem(
            isChecked: isChecked,
            title: remainder,
            linkTarget: nil,
            usesWikilink: true,
            indentLevel: max(0, indentCount)
        )
    }

    static func parseExactBareFileLink(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("["), trimmed.hasSuffix("]"), !trimmed.hasPrefix("[[") else { return nil }
        let inner = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        guard !inner.isEmpty, !inner.contains("["), !inner.contains("]"),
              inner.lowercased().hasSuffix(".md") else { return nil }
        return inner
    }

    private static let exactWikilinkRegex = try! NSRegularExpression(pattern: #"^\\?\[\\?\[([^\[\]\r\n]+?)\\?\]\\?\]$"#)

    static func parseExactWikilink(_ text: String) -> (target: String, label: String?)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let ns = trimmed as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard let match = exactWikilinkRegex.firstMatch(in: trimmed, range: range) else { return nil }
        let inner = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !inner.isEmpty, !inner.contains("["), !inner.contains("]") else { return nil }
        if let bar = inner.firstIndex(of: "|") {
            let target = String(inner[..<bar]).trimmingCharacters(in: .whitespacesAndNewlines)
            let label = String(inner[inner.index(after: bar)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !target.isEmpty, !target.contains(":") else { return nil }
            return (target, label.isEmpty ? nil : label)
        }
        guard !inner.contains(":") else { return nil }
        return (inner, nil)
    }

    static func parseExactMarkdownLink(_ text: String) -> (title: String, href: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("["),
              trimmed.hasSuffix(")"),
              let mid = trimmed.range(of: "](") else {
            return nil
        }
        let title = String(trimmed[trimmed.index(after: trimmed.startIndex)..<mid.lowerBound])
        let href = String(trimmed[mid.upperBound..<trimmed.index(before: trimmed.endIndex)])
        guard !title.isEmpty, !href.isEmpty, !title.contains("]"), !title.contains("[") else { return nil }
        // Verify balanced parentheses inside href so `[A](a) and [B](b)` or `[A](a) (note)` are rejected.
        var depth = 0
        for ch in href {
            if ch == "(" {
                depth += 1
            } else if ch == ")" {
                depth -= 1
                if depth < 0 { return nil }
            }
        }
        guard depth == 0 else { return nil }
        return (title, href)
    }

    static func formatFencedBlock(language: String, rawCode: String, preferredFence: String = "```") -> String {
        let marker: Character = preferredFence.first == "~" ? "~" : "`"
        let trimmed = rawCode.trimmingCharacters(in: .newlines)
        var maxRun = 0
        for line in trimmed.components(separatedBy: .newlines) {
            let stripped = line.drop(while: { $0 == " " })
            if stripped.first == marker {
                let run = stripped.prefix(while: { $0 == marker }).count
                maxRun = max(maxRun, run)
            }
        }
        let fenceLen = max(max(3, preferredFence.count), maxRun + 1)
        let fence = String(repeating: String(marker), count: fenceLen)
        return "\(fence)\(language)\n\(trimmed)\n\(fence)"
    }

    private static func isUnorderedBulletLine(_ line: String) -> Bool {
        let cleaned = line.hasSuffix("\r") ? String(line.dropLast()) : line
        let leadingSpaces = cleaned.prefix(while: { $0 == " " }).count
        guard leadingSpaces <= 3, !cleaned.hasPrefix("\t") else { return false }
        let rest = cleaned.dropFirst(leadingSpaces)
        return rest.hasPrefix("- ") || rest.hasPrefix("* ") || rest.hasPrefix("+ ")
    }

    private static func hasIndentedContinuation(in lines: [String], after index: Int) -> Bool {
        guard index + 1 < lines.count else { return false }
        let next = lines[index + 1]
        guard !next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return next.hasPrefix("\t") || next.prefix(while: { $0 == " " }).count >= 2
    }

    static func parseLinkListLine(_ line: String) -> SegmentedLinkListItem? {
        let cleaned = line.hasSuffix("\r") ? String(line.dropLast()) : line
        // Only top-level unindented bullets form link-list widgets; nested indented bullets stay inside their parent list.
        guard !cleaned.hasPrefix(" "), !cleaned.hasPrefix("\t") else { return nil }
        guard let marker = ["-", "*", "+"].first(where: { cleaned.hasPrefix("\($0) ") }) else {
            return nil
        }
        let remainder = String(cleaned.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !remainder.isEmpty,
              !remainder.hasPrefix("[ ]"), !remainder.hasPrefix("[x]"), !remainder.hasPrefix("[X]") else {
            return nil
        }
        if let wiki = parseExactWikilink(remainder) {
            return SegmentedLinkListItem(
                bulletMarker: marker,
                target: wiki.target,
                label: wiki.label ?? WorkspacePath.displayName(for: wiki.target),
                alias: wiki.label,
                usesWikilink: true
            )
        }
        if let mdLink = parseExactMarkdownLink(remainder) {
            return SegmentedLinkListItem(
                bulletMarker: marker,
                target: mdLink.href,
                label: mdLink.title,
                alias: nil,
                usesWikilink: false
            )
        }
        return nil
    }

    private static func splitTableCells(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("|") {
            trimmed = String(trimmed.dropFirst())
        }
        if trimmed.hasSuffix("|") && !trimmed.hasSuffix("\\|") {
            trimmed = String(trimmed.dropLast())
        }
        var cells: [String] = []
        var current = ""
        let chars = Array(trimmed)
        var i = 0
        while i < chars.count {
            if chars[i] == "\\", i + 1 < chars.count, chars[i + 1] == "|" {
                current.append("|")
                i += 2
            } else if chars[i] == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                i += 1
            } else {
                current.append(chars[i])
                i += 1
            }
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func parseTableSeparatorLine(_ line: String) -> [MarkdownTableAlignment]? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.contains("-") else { return nil }
        guard trimmed.contains("|") || trimmed.hasPrefix(":") || trimmed.hasPrefix("-") else { return nil }
        let rawCells = splitTableCells(trimmed)
        guard !rawCells.isEmpty else { return nil }
        // A 1-column separator without any pipe (`---`) is a Setext H2 underline, not a GFM table.
        if rawCells.count == 1 && !trimmed.contains("|") {
            return nil
        }
        var alignments: [MarkdownTableAlignment] = []
        alignments.reserveCapacity(rawCells.count)
        for cell in rawCells {
            guard !cell.isEmpty else { return nil }
            let startsColon = cell.hasPrefix(":")
            let endsColon = cell.hasSuffix(":")
            var inner = Substring(cell)
            if startsColon { inner = inner.dropFirst() }
            if endsColon && !inner.isEmpty { inner = inner.dropLast() }
            guard !inner.isEmpty, inner.allSatisfy({ $0 == "-" }) else { return nil }
            if startsColon && endsColon {
                alignments.append(.center)
            } else if endsColon {
                alignments.append(.right)
            } else {
                alignments.append(.left)
            }
        }
        return alignments
    }

    private static func isTableTerminatingBlockLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || !trimmed.contains("|") || openingFence(line) != nil {
            return true
        }
        if trimmed.hasPrefix("#") || trimmed.hasPrefix(">") {
            return true
        }
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
            return true
        }
        // Ordered list starter (`1. `, `2) `)
        let digits = trimmed.prefix(while: { $0.isNumber })
        if !digits.isEmpty {
            let afterDigits = trimmed.dropFirst(digits.count)
            if afterDigits.hasPrefix(". ") || afterDigits.hasPrefix(") ") {
                return true
            }
        }
        return false
    }

    private static func parseTableBlock(
        in lines: [String],
        startingAt startIndex: Int
    ) -> (table: SegmentedTable, endIndex: Int)? {
        guard startIndex + 1 < lines.count else { return nil }
        let headerLine = lines[startIndex]
        guard !isTableTerminatingBlockLine(headerLine) else { return nil }
        guard let alignments = parseTableSeparatorLine(lines[startIndex + 1]) else { return nil }
        let headerCells = splitTableCells(headerLine)
        guard headerCells.count == alignments.count, !headerCells.isEmpty else { return nil }

        var rows: [[String]] = []
        var idx = startIndex + 2
        while idx < lines.count {
            let rowLine = lines[idx]
            if isTableTerminatingBlockLine(rowLine) {
                break
            }
            var cells = splitTableCells(rowLine)
            if cells.count < alignments.count {
                cells.append(contentsOf: Array(repeating: "", count: alignments.count - cells.count))
            } else if cells.count > alignments.count {
                cells = Array(cells.prefix(alignments.count))
            }
            rows.append(cells)
            idx += 1
        }
        return (
            SegmentedTable(alignments: alignments, header: headerCells, rows: rows),
            idx
        )
    }

    private static func parseStandaloneImageLine(_ line: String) -> (alt: String, target: String)? {
        guard let parsed = parseStandaloneAttachmentLine(line: line) else { return nil }
        return (parsed.label, parsed.target)
    }

    /// Updates or inserts the leading `# H1` title in a note's raw source (preserving YAML frontmatter).
    static func updatingLeadingTitle(in source: String, to newTitle: String) -> String {
        let doc = NoteDocument(source)
        return doc.replacingBody(with: updatingLeadingTitle(inBody: doc.body, to: newTitle))
    }

    private static func updatingLeadingTitle(inBody body: String, to newTitle: String) -> String {
        let text = body as NSString
        let title = "# \(newTitle.trimmingCharacters(in: .whitespacesAndNewlines))"
        let newline = body.contains("\r\n") ? "\r\n" : "\n"
        var offset = 0
        while offset < text.length {
            var end = 0
            var contentsEnd = 0
            text.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
            let range = NSRange(location: offset, length: contentsEnd - offset)
            let line = text.substring(with: range).trimmingCharacters(in: .whitespaces)
            if line == "#" || line.hasPrefix("# ") {
                return text.replacingCharacters(in: range, with: title + (end == text.length && end == contentsEnd ? newline : ""))
            }
            if !line.isEmpty {
                return text.replacingCharacters(in: NSRange(location: offset, length: 0), with: title + newline + newline)
            }
            offset = end
        }
        let separator = body.isEmpty || body.hasSuffix(newline) ? "" : newline
        return body + separator + title + newline
    }

    private static func leadNoteRange(in document: SegmentedDocument) -> NSRange? {
        guard case .prose(_, let text) = document.blocks.first,
              let span = document.blockRanges.first else { return nil }
        let lines = text.components(separatedBy: "\n")
        var offset = span.location
        for (idx, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            // Structural Markdown remains part of the child note.
            if openingFence(trimmed) != nil { return nil }
            if !trimmed.isEmpty {
                if trimmed.hasPrefix("#") || trimmed.hasPrefix("|") {
                    return nil
                }
                if trimmed.contains("|"), idx + 1 < lines.count, isTableDelimiterRow(lines[idx + 1]) {
                    return nil
                }
                return NSRange(location: offset, length: line.utf16.count)
            }
            offset += line.utf16.count + 1
        }
        return nil
    }

    private static func isTableDelimiterRow(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-") else { return false }
        let allowed = CharacterSet(charactersIn: "|:- ")
        return trimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    static func extractLeadNoteText(from source: String) -> String {
        let body = NoteDocument(source).body
        guard let range = leadNoteRange(in: parse(body)) else { return "" }
        return (body as NSString).substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    enum LeadNoteEdit: Equatable {
        case unchanged
        case conflicting
        case replace(String)
    }

    static func leadNoteEdit(
        in source: String, baseline: String, draft: String, titleFallback: String
    ) -> LeadNoteEdit {
        let proposed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard proposed != baseline else { return .unchanged }
        let current = extractLeadNoteText(from: source)
        guard proposed != current else { return .unchanged }
        guard current == baseline else { return .conflicting }
        return .replace(updatingLeadNoteText(in: source, titleFallback: titleFallback, noteText: proposed))
    }

    static func updatingLeadNoteText(in source: String, titleFallback: String, noteText: String) -> String {
        let doc = NoteDocument(source)
        let trimmed = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        let original = parse(doc.body)
        let body = original.hasLeadingTitle || trimmed.isEmpty
            ? doc.body
            : updatingLeadingTitle(inBody: doc.body, to: titleFallback)
        let projection = parse(body)
        let text = body as NSString
        if let range = leadNoteRange(in: projection) {
            var replacementRange = range
            if trimmed.isEmpty {
                replacementRange = text.lineRange(for: range)
            }
            return doc.replacingBody(with: text.replacingCharacters(in: replacementRange, with: trimmed))
        }
        guard !trimmed.isEmpty else { return source }
        if let location = projection.blockRanges.first?.location {
            return doc.replacingBody(with: text.replacingCharacters(
                in: NSRange(location: location, length: 0), with: trimmed + "\n\n"
            ))
        }
        let separator = body.isEmpty || body.hasSuffix("\n\n") ? "" : body.hasSuffix("\n") ? "\n" : "\n\n"
        return doc.replacingBody(with: body + separator + trimmed + "\n")
    }

    /// Parsed CommonMark fenced code block descriptor with strictly disjoint fence/body UTF-16 ranges.
    struct FencedCodeBlockDescriptor: Equatable {
        let fullRange: NSRange
        let openingFenceRange: NSRange
        let openingLineEndRange: NSRange
        let bodyRange: NSRange
        let closingFenceRange: NSRange?
        let closingCollapseRange: NSRange?
        let fenceCharacter: Character
        let fenceLength: Int
        let leadingIndent: String
        let containerPrefix: String?
        let language: String?

        var isClosed: Bool { closingFenceRange != nil }
        var canCollapseFences: Bool { isClosed && bodyRange.length > 0 && containerPrefix == nil }

        func contains(offset: Int) -> Bool {
            offset >= fullRange.location && offset <= NSMaxRange(fullRange)
        }

        func intersects(selection: NSRange) -> Bool {
            if selection.length == 0 {
                return contains(offset: selection.location)
            }
            return NSIntersectionRange(selection, fullRange).length > 0
        }

        func shifted(by delta: Int) -> FencedCodeBlockDescriptor {
            FencedCodeBlockDescriptor(
                fullRange: NSRange(location: fullRange.location + delta, length: fullRange.length),
                openingFenceRange: NSRange(location: openingFenceRange.location + delta, length: openingFenceRange.length),
                openingLineEndRange: NSRange(location: openingLineEndRange.location + delta, length: openingLineEndRange.length),
                bodyRange: NSRange(location: bodyRange.location + delta, length: bodyRange.length),
                closingFenceRange: closingFenceRange.map { NSRange(location: $0.location + delta, length: $0.length) },
                closingCollapseRange: closingCollapseRange.map { NSRange(location: $0.location + delta, length: $0.length) },
                fenceCharacter: fenceCharacter,
                fenceLength: fenceLength,
                leadingIndent: leadingIndent,
                containerPrefix: containerPrefix,
                language: language
            )
        }
    }

    /// Parses a single line as a CommonMark opening fence (`0...3` leading spaces, `>= 3` backticks or tildes).
    static func parseOpeningFenceLine(_ line: String) -> (marker: Character, count: Int, leadingIndent: String, language: String?)? {
        openingFence(line)
    }

    /// Returns CommonMark-compliant fenced code block descriptors in a Markdown fragment.
    static func fencedCodeBlocks(in text: String) -> [FencedCodeBlockDescriptor] {
        guard !text.isEmpty else { return [] }
        let lines = text.components(separatedBy: "\n")
        var descriptors: [FencedCodeBlockDescriptor] = []
        var active: (
            marker: Character,
            count: Int,
            leadingIndent: String,
            language: String?,
            openStart: Int,
            openLen: Int,
            openLineEnd: Int
        )? = nil
        var offset = 0

        for (idx, rawLine) in lines.enumerated() {
            let hasCR = rawLine.hasSuffix("\r")
            let line = hasCR ? String(rawLine.dropLast()) : rawLine
            let lineLen = line.utf16.count
            let rawLineLen = rawLine.utf16.count
            let hasNewline = idx < lines.count - 1
            let lineBreakLen = (hasCR ? 1 : 0) + (hasNewline ? 1 : 0)
            let lineEnd = offset + rawLineLen + (hasNewline ? 1 : 0)

            if let fence = active {
                if isClosingFence(line, marker: fence.marker, minCount: fence.count) {
                    let bodyStart = fence.openLineEnd
                    // Exclude the line break (`\n` or `\r\n`) immediately preceding the closing fence.
                    var precedingBreakLen = 0
                    if offset > bodyStart {
                        let nsText = text as NSString
                        if offset >= 2 && nsText.character(at: offset - 1) == 10 && nsText.character(at: offset - 2) == 13 {
                            precedingBreakLen = 2
                        } else if nsText.character(at: offset - 1) == 10 {
                            precedingBreakLen = 1
                        }
                    }
                    let bodyEnd = max(bodyStart, offset - precedingBreakLen)
                    let bodyLen = max(0, bodyEnd - bodyStart)
                    let openRange = NSRange(location: fence.openStart, length: fence.openLen)
                    let openEndRange = NSRange(location: fence.openStart, length: fence.openLineEnd - fence.openStart)
                    let bodyRange = NSRange(location: bodyStart, length: bodyLen)
                    let closeRange = NSRange(location: offset, length: lineLen)
                    let closeCollapseRange: NSRange? = bodyLen > 0
                        ? NSRange(location: max(bodyStart, offset - precedingBreakLen), length: lineLen + precedingBreakLen)
                        : nil
                    let fullRange = NSRange(location: fence.openStart, length: (offset + lineLen) - fence.openStart)
                    descriptors.append(FencedCodeBlockDescriptor(
                        fullRange: fullRange,
                        openingFenceRange: openRange,
                        openingLineEndRange: openEndRange,
                        bodyRange: bodyRange,
                        closingFenceRange: closeRange,
                        closingCollapseRange: closeCollapseRange,
                        fenceCharacter: fence.marker,
                        fenceLength: fence.count,
                        leadingIndent: fence.leadingIndent,
                        containerPrefix: nil,
                        language: fence.language
                    ))
                    active = nil
                }
            } else if let opened = openingFence(line) {
                let openLineEnd = offset + lineLen + lineBreakLen
                active = (opened.marker, opened.count, opened.leadingIndent, opened.language, offset, lineLen, openLineEnd)
            }
            offset = lineEnd
        }

        if let fence = active {
            let bodyStart = min(fence.openLineEnd, offset)
            let bodyLen = max(0, offset - bodyStart)
            descriptors.append(FencedCodeBlockDescriptor(
                fullRange: NSRange(location: fence.openStart, length: offset - fence.openStart),
                openingFenceRange: NSRange(location: fence.openStart, length: fence.openLen),
                openingLineEndRange: NSRange(location: fence.openStart, length: fence.openLineEnd - fence.openStart),
                bodyRange: NSRange(location: bodyStart, length: bodyLen),
                closingFenceRange: nil,
                closingCollapseRange: nil,
                fenceCharacter: fence.marker,
                fenceLength: fence.count,
                leadingIndent: fence.leadingIndent,
                containerPrefix: nil,
                language: fence.language
            ))
        }
        return descriptors
    }

    /// Returns UTF-16 source ranges of fenced code blocks (` ``` ` / `~~~`) in a Markdown fragment.
    static func fencedCodeRanges(in text: String) -> [NSRange] {
        fencedCodeBlocks(in: text).map(\.fullRange)
    }

    /// Resolves a checklist item's source `MarkdownBlock` for branch edits and pending sub-note promotion.
    static func sourceChecklistBlock(
        in persistedBody: String,
        persistedDocument: SegmentedDocument,
        itemID: UUID,
        pluginFenceLanguages: Set<String> = []
    ) -> MarkdownBlock? {
        let projection = parse(
            persistedBody,
            preservingIDsFrom: persistedDocument.blocks,
            pluginFenceLanguages: pluginFenceLanguages
        )
        for (index, block) in projection.blocks.enumerated() {
            guard case .checklist(_, let items) = block,
                  let row = items.firstIndex(where: { $0.id == itemID }) else { continue }
            let range = projection.blockRanges[index]
            let lines = (persistedBody as NSString).substring(with: range).components(separatedBy: "\n")
            let offset = range.location + lines.prefix(row).reduce(0) { $0 + $1.utf16.count + 1 }
            return MarkdownBlocks.parse(persistedBody).first { $0.rawRange.location == offset && $0.isChecklist }
        }
        return nil
    }

    /// Applies a checklist branch move or deletion in `persistedBody` while preserving nested sub-items.
    static func applyingChecklistBranchEdit(
        in persistedBody: String,
        from source: MarkdownBlock,
        to target: MarkdownBlock?
    ) -> String? {
        let blocks = MarkdownBlocks.parse(persistedBody)
        guard let from = blocks.firstIndex(of: source) else { return nil }
        let to = target.flatMap { blocks.firstIndex(of: $0) }
        guard target == nil || to != nil else { return nil }
        return MarkdownBlocks.editChecklistBranch(in: persistedBody, blocks: blocks, from: from, to: to)
    }

    /// Toggles a checklist item and auto-sorts completed items (with their nested children) to the bottom of the list.
    static func togglingAndSortingChecklist(
        in persistedBody: String,
        persistedDocument: SegmentedDocument,
        itemID: UUID,
        pluginFenceLanguages: Set<String> = []
    ) -> String? {
        guard let source = sourceChecklistBlock(
            in: persistedBody,
            persistedDocument: persistedDocument,
            itemID: itemID,
            pluginFenceLanguages: pluginFenceLanguages
        ) else { return nil }
        return MarkdownBlocks.toggleAndSortChecklist(in: persistedBody, atLineLocation: source.rawRange.location)?.body
    }

    /// Extracts an `@member` mention matching a household roster member from a todo title,
    /// returning the cleaned title (with the `@mention` removed) and the matched member.
    static func extractingMemberMention(
        from text: String,
        roster: HouseholdRoster?
    ) -> (cleanedText: String, member: HouseholdMember)? {
        guard let roster, !roster.choices.isEmpty, text.contains("@") else { return nil }
        let ns = text as NSString
        let pattern = #"(?:^|\s)@([^\s@#]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            guard match.numberOfRanges >= 2 else { continue }
            let token = ns.substring(with: match.range(at: 1))
                .trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?)]}"))
            guard !token.isEmpty else { continue }
            if let member = roster.choices.first(where: {
                $0.name.caseInsensitiveCompare(token) == .orderedSame
                || $0.name.split(separator: " ").first.map({ String($0).caseInsensitiveCompare(token) == .orderedSame }) == true
            }) {
                let fullRange = match.range
                let stripped = ns.replacingCharacters(in: fullRange, with: "")
                    .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return (stripped, member)
            }
        }
        return nil
    }

    /// Splits a prose block cleanly at a line boundary around a UTF-16 source offset so an inserted
    /// block (such as a pasted or dropped image) lands at the intended spot without splitting a word
    /// or breaking a fenced code block.
    static func splitProseForBlockInsertion(
        _ source: String,
        atUTF16Offset rawOffset: Int
    ) -> (before: String, after: String) {
        let ns = source as NSString
        guard ns.length > 0, !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ("", "")
        }
        let offset = max(0, min(rawOffset, ns.length))
        if offset == 0 {
            return ("", source.trimmingCharacters(in: .newlines))
        }
        if offset == ns.length {
            return (source.trimmingCharacters(in: .newlines), "")
        }

        // Never split inside a fenced code block; snap after its closing fence.
        var splitIndex = offset
        for codeBlock in fencedCodeBlocks(in: source) {
            let blockStart = codeBlock.fullRange.location
            let blockEnd = NSMaxRange(codeBlock.fullRange)
            if blockStart < offset && offset < blockEnd {
                splitIndex = blockEnd
                break
            }
        }

        if splitIndex == offset {
            let lineRange = ns.lineRange(for: NSRange(location: offset, length: 0))
            if offset == lineRange.location {
                splitIndex = lineRange.location
            } else {
                splitIndex = NSMaxRange(lineRange)
            }
        }

        let clamped = max(0, min(splitIndex, ns.length))
        let before = ns.substring(to: clamped).trimmingCharacters(in: .newlines)
        let after = ns.substring(from: clamped).trimmingCharacters(in: .newlines)
        return (before, after)
    }
}
