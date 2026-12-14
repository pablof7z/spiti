import Foundation

struct SegmentedChecklistItem: Identifiable, Equatable, Hashable {
    var id: UUID = UUID()
    var isChecked: Bool
    var title: String
    var linkTarget: String?
    var wikilinkAlias: String? = nil
    var usesWikilink: Bool = true
    var usesBareFileLink: Bool = false
    var indentLevel: Int = 0

    func toMarkdownLine() -> String {
        let indent = String(repeating: "  ", count: max(0, indentLevel))
        let box = isChecked ? "- [x] " : "- [ ] "
        let core: String
        if let linkTarget, !linkTarget.isEmpty {
            if usesBareFileLink {
                core = "[\(linkTarget)]"
            } else if usesWikilink {
                if let alias = wikilinkAlias, !alias.isEmpty {
                    core = "[[\(linkTarget)|\(alias)]]"
                } else {
                    core = "[[\(linkTarget)]]"
                }
            } else {
                let safeTitle = title.isEmpty ? WorkspacePath.displayName(for: linkTarget) : title
                core = "[\(safeTitle)](\(linkTarget))"
            }
        } else {
            core = title
        }
        return "\(indent)\(box)\(core)"
    }
}

enum SegmentedBlock: Identifiable, Equatable {
    case prose(id: UUID = UUID(), text: String)
    case checklist(id: UUID = UUID(), items: [SegmentedChecklistItem])
    case image(id: UUID = UUID(), alt: String, target: String)

    var id: UUID {
        switch self {
        case .prose(let id, _): return id
        case .checklist(let id, _): return id
        case .image(let id, _, _): return id
        }
    }
}

struct SegmentedDocument: Equatable {
    var title: String
    var hasLeadingTitle: Bool
    var blocks: [SegmentedBlock]
    var blockRanges: [NSRange] = []
}

enum SegmentedDocumentCodec {
    private static let standaloneImageRegex = try! NSRegularExpression(
        pattern: #"^!\[([^\[\]\r\n]*)\]\(([^)\r\n]+)\)$"#
    )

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

    static func parse(_ body: String, preservingIDsFrom existingBlocks: [SegmentedBlock] = []) -> SegmentedDocument {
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
            var lineOffset = segment.offset
            var proseBuffer: [(text: String, range: NSRange)] = []
            var checklistRanges: [NSRange] = []
            var checklistBuffer: [SegmentedChecklistItem] = []

            func flushProse() {
                while proseBuffer.first?.text.trimmingCharacters(in: .whitespaces).isEmpty == true {
                    proseBuffer.removeFirst()
                }
                while proseBuffer.last?.text.trimmingCharacters(in: .whitespaces).isEmpty == true {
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

            var activeFence: (marker: Character, count: Int)? = nil
            var previousLineWasBlank = true

            for (lineIndex, line) in lines.enumerated() {
                let range = NSRange(location: lineOffset, length: line.utf16.count)
                lineOffset += range.length + 1
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if let fence = activeFence {
                    proseBuffer.append((line, range))
                    if isClosingFence(trimmed, marker: fence.marker, minCount: fence.count) {
                        activeFence = nil
                    }
                    previousLineWasBlank = false
                    continue
                }
                if let opened = openingFence(trimmed),
                   hasMatchingClosingFence(in: lines, after: lineIndex, marker: opened.marker, minCount: opened.count) {
                    flushChecklist()
                    activeFence = opened
                    proseBuffer.append((line, range))
                    previousLineWasBlank = false
                    continue
                }
                let leadingSpaces = line.prefix(while: { $0 == " " }).count
                let isIndentedCodeCandidate = checklistBuffer.isEmpty && (line.hasPrefix("\t") || leadingSpaces >= 4) && (previousLineWasBlank || !proseBuffer.isEmpty)
                if !isIndentedCodeCandidate, let item = parseChecklistLine(line) {
                    flushProse()
                    checklistBuffer.append(item)
                    checklistRanges.append(range)
                    previousLineWasBlank = false
                } else if !isIndentedCodeCandidate, let img = parseStandaloneImageLine(line) {
                    flushChecklist()
                    flushProse()
                    blocks.append(.image(alt: img.alt, target: img.target))
                    blockRanges.append(range)
                    previousLineWasBlank = false
                } else {
                    flushChecklist()
                    proseBuffer.append((line, range))
                    previousLineWasBlank = trimmed.isEmpty
                }
            }

            flushChecklist()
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
        in body: String
    ) -> String {
        let source = body as NSString
        let projection = parse(body, preservingIDsFrom: previous.blocks)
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

    private static func markdown(for block: SegmentedBlock) -> String {
        switch block {
        case .prose(_, let text): return text
        case .checklist(_, let items): return items.map { $0.toMarkdownLine() }.joined(separator: "\n")
        case .image(_, let alt, let target): return "![\(alt)](\(target))"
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

    private static func openingFence(_ trimmed: String) -> (marker: Character, count: Int)? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let count = trimmed.prefix(while: { $0 == first }).count
        guard count >= 3 else { return nil }
        if first == "`" {
            let info = trimmed.dropFirst(count)
            if info.contains("`") { return nil }
        }
        return (first, count)
    }

    private static func isClosingFence(_ trimmed: String, marker: Character, minCount: Int) -> Bool {
        guard trimmed.first == marker else { return false }
        let count = trimmed.prefix(while: { $0 == marker }).count
        guard count >= minCount else { return false }
        return trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func hasMatchingClosingFence(
        in lines: [String],
        after index: Int,
        marker: Character,
        minCount: Int
    ) -> Bool {
        guard index + 1 < lines.count else { return false }
        for nextIndex in (index + 1)..<lines.count {
            let trimmed = lines[nextIndex].trimmingCharacters(in: .whitespacesAndNewlines)
            if isClosingFence(trimmed, marker: marker, minCount: minCount) {
                return true
            }
        }
        return false
    }

    static func reconcileIDs(from oldBlocks: [SegmentedBlock], into newBlocks: [SegmentedBlock]) -> [SegmentedBlock] {
        enum Kind { case prose, checklist, image }
        func kind(of block: SegmentedBlock) -> Kind {
            switch block {
            case .prose: return .prose
            case .checklist: return .checklist
            case .image: return .image
            }
        }
        func sameContent(_ a: SegmentedBlock, _ b: SegmentedBlock) -> Bool {
            switch (a, b) {
            case (.prose(_, let t1), .prose(_, let t2)): return t1 == t2
            case (.image(_, let a1, let t1), .image(_, let a2, let t2)): return a1 == a2 && t1 == t2
            case (.checklist(_, let i1), .checklist(_, let i2)):
                return i1.map(\.title) == i2.map(\.title) && i1.map(\.linkTarget) == i2.map(\.linkTarget)
            default: return false
            }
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
            case (.image(let id, _, _), .image(_, let alt, let target)):
                return .image(id: id, alt: alt, target: target)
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
            switch block {
            case .prose(_, let text):
                let trimmed = text.trimmingCharacters(in: .newlines)
                if !trimmed.isEmpty {
                    sections.append(trimmed)
                }
            case .checklist(_, let items):
                if !items.isEmpty {
                    sections.append(items.map { $0.toMarkdownLine() }.joined(separator: "\n"))
                }
            case .image(_, let alt, let target):
                sections.append("![\(alt)](\(target))")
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

        if let mdLink = parseExactMarkdownLink(remainder) {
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

    static func parseExactWikilink(_ text: String) -> (target: String, label: String?)? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("[["), trimmed.hasSuffix("]]") else { return nil }
        let inner = String(trimmed.dropFirst(2).dropLast(2))
        guard !inner.isEmpty, !inner.contains("[[") else { return nil }
        if let bar = inner.firstIndex(of: "|") {
            let target = String(inner[..<bar]).trimmingCharacters(in: .whitespaces)
            let label = String(inner[inner.index(after: bar)...]).trimmingCharacters(in: .whitespaces)
            guard !target.isEmpty else { return nil }
            return (target, label.isEmpty ? nil : label)
        }
        return (inner.trimmingCharacters(in: .whitespaces), nil)
    }

    static func parseExactMarkdownLink(_ text: String) -> (title: String, href: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("["),
              trimmed.hasSuffix(")"),
              let mid = trimmed.range(of: "](") else {
            return nil
        }
        let title = String(trimmed[trimmed.index(after: trimmed.startIndex)..<mid.lowerBound])
        let href = String(trimmed[mid.upperBound..<trimmed.index(before: trimmed.endIndex)])
        guard !title.isEmpty, !href.isEmpty, !title.contains("]") else { return nil }
        return (title, href)
    }

    private static func parseStandaloneImageLine(_ line: String) -> (alt: String, target: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let ns = trimmed as NSString
        guard let match = standaloneImageRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges == 3 else {
            return nil
        }
        let alt = ns.substring(with: match.range(at: 1))
        let target = ns.substring(with: match.range(at: 2))
        return (alt, target)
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

    /// Returns UTF-16 source ranges of fenced code blocks (` ``` ` / `~~~`) in a Markdown fragment.
    static func fencedCodeRanges(in text: String) -> [NSRange] {
        guard !text.isEmpty else { return [] }
        let lines = text.components(separatedBy: "\n")
        var ranges: [NSRange] = []
        var activeFence: (marker: Character, count: Int, startOffset: Int)? = nil
        var offset = 0

        for (idx, line) in lines.enumerated() {
            let lineLen = line.utf16.count
            let lineEnd = offset + lineLen + (idx < lines.count - 1 ? 1 : 0)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let fence = activeFence {
                if isClosingFence(trimmed, marker: fence.marker, minCount: fence.count) {
                    ranges.append(NSRange(location: fence.startOffset, length: lineEnd - fence.startOffset))
                    activeFence = nil
                }
            } else if let opened = openingFence(trimmed) {
                activeFence = (opened.marker, opened.count, offset)
            }
            offset = lineEnd
        }

        if let fence = activeFence {
            ranges.append(NSRange(location: fence.startOffset, length: offset - fence.startOffset))
        }
        return ranges
    }

    /// Resolves a checklist item's source `MarkdownBlock` for branch edits and pending sub-note promotion.
    static func sourceChecklistBlock(
        in persistedBody: String,
        persistedDocument: SegmentedDocument,
        itemID: UUID
    ) -> MarkdownBlock? {
        let projection = parse(persistedBody, preservingIDsFrom: persistedDocument.blocks)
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
        itemID: UUID
    ) -> String? {
        guard let source = sourceChecklistBlock(
            in: persistedBody,
            persistedDocument: persistedDocument,
            itemID: itemID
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
}
