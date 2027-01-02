import Foundation

public struct MarkdownBlock: Hashable, Identifiable, Sendable {
    public enum Kind: Hashable, Sendable {
        case heading(level: Int, isImplicitTitle: Bool)
        case paragraph
        case bullet(indentLevel: Int, marker: String)
        case checklist(checked: Bool, indentLevel: Int)
        case ordered(number: Int, indentLevel: Int)
        case codeBlock
    }

    public let id: String
    public let kind: Kind
    public let rawRange: NSRange
    public let lineRange: NSRange
    public let prefixRange: NSRange
    public let contentRange: NSRange
    public let rawText: String
    public let displayText: String
    public let linkTarget: String?
    public let isExternalLink: Bool

    public var isListItem: Bool {
        switch kind {
        case .bullet, .checklist, .ordered: return true
        case .heading, .paragraph, .codeBlock: return false
        }
    }

    public var isChecklist: Bool {
        if case .checklist = kind { return true }
        return false
    }

    public var isChecked: Bool {
        if case .checklist(let checked, _) = kind { return checked }
        return false
    }

    public var indentLevel: Int {
        switch kind {
        case .bullet(let level, _), .checklist(_, let level), .ordered(_, let level):
            return level
        case .heading, .paragraph, .codeBlock:
            return 0
        }
    }

    public init(
        id: String,
        kind: Kind,
        rawRange: NSRange,
        lineRange: NSRange,
        prefixRange: NSRange,
        contentRange: NSRange,
        rawText: String,
        displayText: String,
        linkTarget: String?,
        isExternalLink: Bool
    ) {
        self.id = id
        self.kind = kind
        self.rawRange = rawRange
        self.lineRange = lineRange
        self.prefixRange = prefixRange
        self.contentRange = contentRange
        self.rawText = rawText
        self.displayText = displayText
        self.linkTarget = linkTarget
        self.isExternalLink = isExternalLink
    }
}

public enum MarkdownBlocks {
    private static let fenceRegex = try! NSRegularExpression(pattern: #"^[ \t]{0,3}(`{3,}|~{3,})"#)
    private static let headingRegex = try! NSRegularExpression(pattern: #"^([ \t]{0,3})(#{1,3})([ \t]+)(.*)$"#)
    private static let checklistRegex = try! NSRegularExpression(pattern: #"^([ \t]*)([-+*])([ \t]+)\[([ xX])\](?:([ \t]+)(.*)|())$"#)
    private static let bulletRegex = try! NSRegularExpression(pattern: #"^([ \t]*)([-+*])([ \t]+)(.*)$"#)
    private static let orderedRegex = try! NSRegularExpression(pattern: #"^([ \t]*)(\d+)([.)])([ \t]+)(.*)$"#)
    private static let anyMarkdownLinkRegex = try! NSRegularExpression(pattern: #"\[([^\[\]\r\n]+)\]\(([^)\r\n]+)\)"#)
    private static let anyBareFileLinkRegex = try! NSRegularExpression(pattern: #"(?<!\])\[([^\[\]\r\n]+\.md)\](?!\()"#, options: .caseInsensitive)
    private static let anyWikilinkRegex = try! NSRegularExpression(pattern: #"(?<!\\)\[\[([^\[\]\r\n]+?)\]\]"#)

    public static func parse(_ body: String) -> [MarkdownBlock] {
        let ns = body as NSString
        if ns.length == 0 {
            return [
                MarkdownBlock(
                    id: "block-0",
                    kind: .heading(level: 1, isImplicitTitle: true),
                    rawRange: NSRange(location: 0, length: 0),
                    lineRange: NSRange(location: 0, length: 0),
                    prefixRange: NSRange(location: 0, length: 0),
                    contentRange: NSRange(location: 0, length: 0),
                    rawText: "",
                    displayText: "",
                    linkTarget: nil,
                    isExternalLink: false
                ),
            ]
        }

        var blocks: [MarkdownBlock] = []
        var offset = 0
        var sawFirstNonEmpty = false

        while offset < ns.length {
            var lineEnd = 0
            var contentsEnd = 0
            ns.getLineStart(nil, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
            let rawRange = NSRange(location: offset, length: max(0, contentsEnd - offset))
            let lineRange = NSRange(location: offset, length: max(0, lineEnd - offset))
            let lineText = ns.substring(with: rawRange)
            let localAll = NSRange(location: 0, length: (lineText as NSString).length)

            // Fenced code block
            if let fenceMatch = fenceRegex.firstMatch(in: lineText, range: localAll) {
                let marker = (lineText as NSString).substring(with: fenceMatch.range(at: 1))
                let blockStart = offset
                var cursor = lineEnd
                var blockContentsEnd = contentsEnd
                var blockLineEnd = lineEnd
                while cursor < ns.length {
                    var nextEnd = 0
                    var nextContentsEnd = 0
                    ns.getLineStart(nil, end: &nextEnd, contentsEnd: &nextContentsEnd, for: NSRange(location: cursor, length: 0))
                    let sub = ns.substring(with: NSRange(location: cursor, length: max(0, nextContentsEnd - cursor)))
                    blockContentsEnd = nextContentsEnd
                    blockLineEnd = nextEnd
                    cursor = nextEnd
                    if let closeMatch = fenceRegex.firstMatch(in: sub, range: NSRange(location: 0, length: (sub as NSString).length)) {
                        let closeMarker = (sub as NSString).substring(with: closeMatch.range(at: 1))
                        let rem = (sub as NSString).substring(from: NSMaxRange(closeMatch.range))
                        if closeMarker.first == marker.first && closeMarker.count >= marker.count
                            && rem.trimmingCharacters(in: .whitespaces).isEmpty {
                            break
                        }
                    }
                    if nextEnd <= cursor && cursor >= ns.length { break }
                }
                let codeRawRange = NSRange(location: blockStart, length: max(0, blockContentsEnd - blockStart))
                let codeLineRange = NSRange(location: blockStart, length: max(0, blockLineEnd - blockStart))
                let raw = ns.substring(with: codeRawRange)
                blocks.append(MarkdownBlock(
                    id: "block-\(blocks.count)",
                    kind: .codeBlock,
                    rawRange: codeRawRange,
                    lineRange: codeLineRange,
                    prefixRange: NSRange(location: blockStart, length: 0),
                    contentRange: codeRawRange,
                    rawText: raw,
                    displayText: raw,
                    linkTarget: nil,
                    isExternalLink: false
                ))
                sawFirstNonEmpty = true
                offset = blockLineEnd
                continue
            }

            // Checklist item
            if let match = checklistRegex.firstMatch(in: lineText, range: localAll) {
                let indentText = (lineText as NSString).substring(with: match.range(at: 1))
                let stateChar = (lineText as NSString).substring(with: match.range(at: 4))
                let checked = stateChar != " "
                let contentLocal = match.range(at: 6).location != NSNotFound ? match.range(at: 6) : NSRange(location: localAll.length, length: 0)
                let prefixRange = NSRange(location: offset, length: contentLocal.location)
                let contentRange = NSRange(location: offset + contentLocal.location, length: contentLocal.length)
                let contentText = (lineText as NSString).substring(with: contentLocal)
                let (label, target, external) = parseItemLink(contentText)
                blocks.append(MarkdownBlock(
                    id: "block-\(blocks.count)",
                    kind: .checklist(checked: checked, indentLevel: indentLevel(indentText)),
                    rawRange: rawRange,
                    lineRange: lineRange,
                    prefixRange: prefixRange,
                    contentRange: contentRange,
                    rawText: lineText,
                    displayText: label,
                    linkTarget: target,
                    isExternalLink: external
                ))
                sawFirstNonEmpty = true
                offset = lineEnd
                continue
            }

            // Bullet item
            if let match = bulletRegex.firstMatch(in: lineText, range: localAll) {
                let indentText = (lineText as NSString).substring(with: match.range(at: 1))
                let marker = (lineText as NSString).substring(with: match.range(at: 2))
                let contentLocal = match.range(at: 4)
                let prefixRange = NSRange(location: offset, length: contentLocal.location)
                let contentRange = NSRange(location: offset + contentLocal.location, length: contentLocal.length)
                let contentText = (lineText as NSString).substring(with: contentLocal)
                let (label, target, external) = parseItemLink(contentText)
                blocks.append(MarkdownBlock(
                    id: "block-\(blocks.count)",
                    kind: .bullet(indentLevel: indentLevel(indentText), marker: marker),
                    rawRange: rawRange,
                    lineRange: lineRange,
                    prefixRange: prefixRange,
                    contentRange: contentRange,
                    rawText: lineText,
                    displayText: label,
                    linkTarget: target,
                    isExternalLink: external
                ))
                sawFirstNonEmpty = true
                offset = lineEnd
                continue
            }

            // Ordered list item
            if let match = orderedRegex.firstMatch(in: lineText, range: localAll) {
                let indentText = (lineText as NSString).substring(with: match.range(at: 1))
                let number = Int((lineText as NSString).substring(with: match.range(at: 2))) ?? 1
                let contentLocal = match.range(at: 5)
                let prefixRange = NSRange(location: offset, length: contentLocal.location)
                let contentRange = NSRange(location: offset + contentLocal.location, length: contentLocal.length)
                let contentText = (lineText as NSString).substring(with: contentLocal)
                let (label, target, external) = parseItemLink(contentText)
                blocks.append(MarkdownBlock(
                    id: "block-\(blocks.count)",
                    kind: .ordered(number: number, indentLevel: indentLevel(indentText)),
                    rawRange: rawRange,
                    lineRange: lineRange,
                    prefixRange: prefixRange,
                    contentRange: contentRange,
                    rawText: lineText,
                    displayText: label,
                    linkTarget: target,
                    isExternalLink: external
                ))
                sawFirstNonEmpty = true
                offset = lineEnd
                continue
            }

            // Explicit Markdown heading
            if let match = headingRegex.firstMatch(in: lineText, range: localAll) {
                let hashes = match.range(at: 2)
                let contentLocal = match.range(at: 4)
                let prefixRange = NSRange(location: offset, length: contentLocal.location)
                let contentRange = NSRange(location: offset + contentLocal.location, length: contentLocal.length)
                let contentText = (lineText as NSString).substring(with: contentLocal)
                blocks.append(MarkdownBlock(
                    id: "block-\(blocks.count)",
                    kind: .heading(level: hashes.length, isImplicitTitle: false),
                    rawRange: rawRange,
                    lineRange: lineRange,
                    prefixRange: prefixRange,
                    contentRange: contentRange,
                    rawText: lineText,
                    displayText: contentText,
                    linkTarget: nil,
                    isExternalLink: false
                ))
                sawFirstNonEmpty = true
                offset = lineEnd
                continue
            }

            // Plain paragraph (no implicit title promotion)
            let isBlank = lineText.trimmingCharacters(in: .whitespaces).isEmpty
            if !isBlank {
                sawFirstNonEmpty = true
            }
            blocks.append(MarkdownBlock(
                id: "block-\(blocks.count)",
                kind: .paragraph,
                rawRange: rawRange,
                lineRange: lineRange,
                prefixRange: NSRange(location: offset, length: 0),
                contentRange: rawRange,
                rawText: lineText,
                displayText: lineText,
                linkTarget: nil,
                isExternalLink: false
            ))
            if lineEnd <= offset { break }
            offset = lineEnd
        }

        // Trailing newline adds an editable empty paragraph at the bottom.
        if body.hasSuffix("\n") {
            let endLoc = ns.length
            blocks.append(MarkdownBlock(
                id: "block-\(blocks.count)",
                kind: .paragraph,
                rawRange: NSRange(location: endLoc, length: 0),
                lineRange: NSRange(location: endLoc, length: 0),
                prefixRange: NSRange(location: endLoc, length: 0),
                contentRange: NSRange(location: endLoc, length: 0),
                rawText: "",
                displayText: "",
                linkTarget: nil,
                isExternalLink: false
            ))
        }

        return blocks
    }

    public static func parseItemLink(_ content: String) -> (label: String, target: String?, isExternal: Bool) {
        let trimmed = content.trimmingCharacters(in: .whitespaces)

        if let mdLink = parseExactMarkdownLink(trimmed) {
            if mdLink.href.lowercased().hasPrefix("household-member:") {
                return (content, nil, false)
            }
            return (mdLink.title, mdLink.href, WorkspacePath.isExternalURL(mdLink.href))
        }

        if let target = parseExactBareFileLink(trimmed) {
            return (WorkspacePath.displayName(for: target), target, false)
        }

        if let wiki = parseExactWikilink(trimmed) {
            let rawTarget = wiki.target
                .split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first
                .map(String.init)?
                .trimmingCharacters(in: .whitespaces) ?? ""
            guard !rawTarget.isEmpty, !rawTarget.contains(":") else { return (content, nil, false) }
            let target: String
            if rawTarget.lowercased().hasSuffix(".md") {
                target = rawTarget
            } else {
                target = "\(rawTarget).md"
            }
            let label = wiki.label ?? WorkspacePath.displayName(for: target)
            return (label, target, false)
        }

        return (content, nil, false)
    }

    public static func extractLinkedWorkspacePaths(
        from body: String,
        sourcePath: String,
        catalog: LogicalPathCatalog? = nil
    ) -> Set<String> {
        let ns = body as NSString
        let all = NSRange(location: 0, length: ns.length)
        var linked = Set<String>()

        let effectiveCatalog = catalog ?? .empty
        for match in anyMarkdownLinkRegex.matches(in: body, range: all) {
            let target = ns.substring(with: match.range(at: 2))
            if let resolved = effectiveCatalog.resolveNoteLink(target, from: sourcePath) {
                linked.insert(resolved)
            }
        }
        for match in anyBareFileLinkRegex.matches(in: body, range: all) {
            let target = ns.substring(with: match.range(at: 1))
            if let resolved = effectiveCatalog.resolveNoteLink(target, from: sourcePath) {
                linked.insert(resolved)
            }
        }
        for match in anyWikilinkRegex.matches(in: body, range: all) {
            let inner = ns.substring(with: match.range(at: 1))
            let rawTarget = inner
                .split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).first
                .flatMap { $0.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first }
                .map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
            guard !rawTarget.isEmpty, !rawTarget.contains(":") else { continue }
            if let resolved = effectiveCatalog.resolveNoteLink(rawTarget, from: sourcePath) {
                linked.insert(resolved)
            }
        }
        return linked
    }

    public static func toggleChecklist(in body: String, block: MarkdownBlock) -> String {
        guard case .checklist(let checked, _) = block.kind else { return body }
        let ns = body as NSString
        let prefix = ns.substring(with: block.prefixRange)
        let updatedPrefix: String
        if checked {
            updatedPrefix = prefix.replacingOccurrences(of: "[x]", with: "[ ]", options: .caseInsensitive)
        } else {
            updatedPrefix = prefix.replacingOccurrences(of: "[ ]", with: "[x]")
        }
        return ns.replacingCharacters(in: block.prefixRange, with: updatedPrefix)
    }

    public static func promoteItemToLink(in body: String, block: MarkdownBlock, relativeLink: String) -> String {
        guard block.isListItem else { return body }
        let ns = body as NSString
        let label = block.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeLabel = label.isEmpty ? WorkspacePath.displayName(for: relativeLink) : label
        let escapedLabel = safeLabel.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        let replacement = "[\(escapedLabel)](\(relativeLink))"
        return ns.replacingCharacters(in: block.contentRange, with: replacement)
    }

    public static func replaceBlockContent(in body: String, block: MarkdownBlock, newRawContent: String) -> String {
        let sanitized = newRawContent
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        let ns = body as NSString
        return ns.replacingCharacters(in: block.contentRange, with: sanitized)
    }

    public static func replaceLinePrefix(in body: String, block: MarkdownBlock, with newPrefix: String) -> String {
        let ns = body as NSString
        return ns.replacingCharacters(in: block.prefixRange, with: newPrefix)
    }

    public static func handleReturn(in body: String, blockIndex: Int, splitOffsetInContent: Int) -> (body: String, focusIndex: Int) {
        let blocks = parse(body)
        guard blocks.indices.contains(blockIndex) else { return (body, blockIndex) }
        let block = blocks[blockIndex]
        let ns = body as NSString

        // Empty list item exits list to plain paragraph on the same line.
        if block.isListItem && block.displayText.trimmingCharacters(in: .whitespaces).isEmpty && block.linkTarget == nil {
            let updated = ns.replacingCharacters(in: block.prefixRange, with: "")
            return (updated, blockIndex)
        }

        let clampedOffset = max(0, min(splitOffsetInContent, block.contentRange.length))
        let splitPoint = block.contentRange.location + clampedOffset
        let indent = String(repeating: "  ", count: block.indentLevel)
        let nextPrefix: String
        switch block.kind {
        case .bullet(_, let marker):
            nextPrefix = "\(indent)\(marker) "
        case .checklist:
            nextPrefix = "\(indent)- [ ] "
        case .ordered(let number, _):
            nextPrefix = "\(indent)\(number + 1). "
        case .heading, .paragraph, .codeBlock:
            nextPrefix = ""
        }
        let updated = ns.replacingCharacters(in: NSRange(location: splitPoint, length: 0), with: "\n" + nextPrefix)
        return (updated, blockIndex + 1)
    }

    public static func handleBackspaceAtStart(in body: String, blockIndex: Int) -> (body: String, focusIndex: Int) {
        let blocks = parse(body)
        guard blocks.indices.contains(blockIndex) else { return (body, blockIndex) }
        let block = blocks[blockIndex]
        let ns = body as NSString

        // If it's a list item or explicit heading, strip its prefix first (Apple Notes / Bear behavior).
        if block.prefixRange.length > 0 {
            let updated = ns.replacingCharacters(in: block.prefixRange, with: "")
            return (updated, blockIndex)
        }

        // Otherwise merge with previous block if one exists.
        guard blockIndex > 0 else { return (body, 0) }
        let prev = blocks[blockIndex - 1]
        let newlineRange = NSRange(location: NSMaxRange(prev.rawRange), length: block.rawRange.location - NSMaxRange(prev.rawRange))
        guard newlineRange.length > 0 else { return (body, blockIndex - 1) }
        let updated = ns.replacingCharacters(in: newlineRange, with: "")
        return (updated, blockIndex - 1)
    }

    public static func toggleListKind(_ targetKind: NoteMarkdown.ListKind, in body: String, blockIndex: Int) -> String {
        let blocks = parse(body)
        guard blocks.indices.contains(blockIndex) else { return body }
        let block = blocks[blockIndex]
        let indent = String(repeating: "  ", count: block.indentLevel)

        switch (block.kind, targetKind) {
        case (.bullet, .bullet), (.checklist, .checklist), (.ordered, .ordered):
            return replaceLinePrefix(in: body, block: block, with: "")
        case (_, .bullet):
            return replaceLinePrefix(in: body, block: block, with: "\(indent)- ")
        case (_, .checklist):
            return replaceLinePrefix(in: body, block: block, with: "\(indent)- [ ] ")
        case (_, .ordered(let n)):
            return replaceLinePrefix(in: body, block: block, with: "\(indent)\(n). ")
        }
    }

    public static func indentBlock(outdent: Bool, in body: String, blockIndex: Int) -> String {
        let blocks = parse(body)
        guard blocks.indices.contains(blockIndex) else { return body }
        let block = blocks[blockIndex]
        guard block.isListItem else { return body }
        let ns = body as NSString
        let lineStart = block.rawRange.location
        if outdent {
            let lineText = block.rawText
            if lineText.hasPrefix("\t") {
                return ns.replacingCharacters(in: NSRange(location: lineStart, length: 1), with: "")
            } else if lineText.hasPrefix("  ") {
                return ns.replacingCharacters(in: NSRange(location: lineStart, length: 2), with: "")
            } else if lineText.hasPrefix(" ") {
                return ns.replacingCharacters(in: NSRange(location: lineStart, length: 1), with: "")
            }
            return body
        } else {
            return ns.replacingCharacters(in: NSRange(location: lineStart, length: 0), with: "  ")
        }
    }

    public static func subtreeRange(at index: Int, in blocks: [MarkdownBlock]) -> Range<Int> {
        guard blocks.indices.contains(index) else { return 0..<0 }
        guard blocks[index].isListItem else { return index..<(index + 1) }
        let baseIndent = blocks[index].indentLevel
        var end = index + 1
        while end < blocks.count && blocks[end].isListItem && blocks[end].indentLevel > baseIndent {
            end += 1
        }
        return index..<end
    }

    public static func moveSubtree(from sourceIndex: Int, to destinationIndex: Int, in body: String) -> String? {
        let blocks = parse(body)
        guard blocks.indices.contains(sourceIndex), blocks[sourceIndex].isListItem else { return nil }
        let sub = subtreeRange(at: sourceIndex, in: blocks)
        let hasSyntheticTrailing = body.hasSuffix("\n") && blocks.last?.kind == .paragraph && blocks.last?.rawText.isEmpty == true
        let contentCount = hasSyntheticTrailing ? blocks.count - 1 : blocks.count
        guard destinationIndex >= 0, destinationIndex < contentCount else { return nil }
        guard !sub.contains(destinationIndex) else { return nil }

        let insertBefore: Int
        if destinationIndex > sub.lowerBound {
            if blocks[destinationIndex].isListItem {
                insertBefore = min(contentCount, subtreeRange(at: destinationIndex, in: blocks).upperBound)
            } else {
                insertBefore = destinationIndex + 1
            }
        } else {
            insertBefore = destinationIndex
        }

        if insertBefore == sub.lowerBound || insertBefore == sub.upperBound {
            return nil
        }

        var rawBlocks = blocks.prefix(contentCount).map(\.rawText)
        let moved = Array(rawBlocks[sub])
        rawBlocks.removeSubrange(sub)
        let adjustedInsert = insertBefore > sub.lowerBound ? insertBefore - sub.count : insertBefore
        rawBlocks.insert(contentsOf: moved, at: adjustedInsert)
        var result = rawBlocks.joined(separator: "\n")
        if hasSyntheticTrailing {
            result += "\n"
        }
        return result == body ? nil : result
    }

    public static func moveSubtreeByStep(at sourceIndex: Int, delta: Int, in body: String) -> (body: String, newIndex: Int)? {
        guard delta != 0 else { return nil }
        let blocks = parse(body)
        guard blocks.indices.contains(sourceIndex), blocks[sourceIndex].isListItem else { return nil }
        let sub = subtreeRange(at: sourceIndex, in: blocks)
        let hasSyntheticTrailing = body.hasSuffix("\n") && blocks.last?.kind == .paragraph && blocks.last?.rawText.isEmpty == true
        let contentCount = hasSyntheticTrailing ? blocks.count - 1 : blocks.count

        if delta < 0 {
            guard sourceIndex > 0 else { return nil }
            let baseIndent = blocks[sourceIndex].indentLevel
            var target = sourceIndex - 1
            // Walk back past any deeper children belonging to the preceding sibling.
            while target > 0 && blocks[target].isListItem && blocks[target].indentLevel > baseIndent {
                target -= 1
            }
            guard blocks[target].isListItem else { return nil }
            guard let updated = moveSubtree(from: sourceIndex, to: target, in: body) else { return nil }
            return (updated, target)
        } else {
            let nextIndex = sub.upperBound
            guard nextIndex < contentCount, blocks[nextIndex].isListItem else { return nil }
            let nextSub = subtreeRange(at: nextIndex, in: blocks)
            guard let updated = moveSubtree(from: sourceIndex, to: nextIndex, in: body) else { return nil }
            return (updated, sourceIndex + nextSub.count)
        }
    }

    public struct ChecklistSortResult: Equatable {
        public let body: String
        public let movedFromLine: Int
        public let movedToLine: Int
        public let didReorder: Bool

        public init(
            body: String,
            movedFromLine: Int,
            movedToLine: Int,
            didReorder: Bool
        ) {
            self.body = body
            self.movedFromLine = movedFromLine
            self.movedToLine = movedToLine
            self.didReorder = didReorder
        }
    }

    public static func toggleAndSortChecklist(in body: String, atLineLocation lineLocation: Int) -> ChecklistSortResult? {
        let blocks = parse(body)
        let hasSyntheticTrailing = body.hasSuffix("\n") && blocks.last?.kind == .paragraph && blocks.last?.rawText.isEmpty == true
        let contentCount = hasSyntheticTrailing ? blocks.count - 1 : blocks.count
        guard let toggledIndex = blocks.prefix(contentCount).firstIndex(where: { $0.rawRange.location == lineLocation }),
              case .checklist(let wasChecked, let targetIndent) = blocks[toggledIndex].kind else {
            return nil
        }

        // 1. Toggle the checkbox character in place.
        let newChecked = !wasChecked
        var rawLines = blocks.prefix(contentCount).map(\.rawText)
        let originalLine = rawLines[toggledIndex]
        guard let bracketRange = originalLine.range(of: wasChecked ? "[x]" : "[ ]", options: .caseInsensitive) else {
            return nil
        }
        rawLines[toggledIndex] = originalLine.replacingCharacters(in: bracketRange, with: newChecked ? "[x]" : "[ ]")

        // 2. Find contiguous checklist run at `targetIndent` (carrying deeper child subtrees with each sibling).
        var runStart = toggledIndex
        while runStart > 0 {
            let prev = blocks[runStart - 1]
            if prev.isListItem && prev.indentLevel > targetIndent {
                runStart -= 1
            } else if case .checklist(_, let ind) = prev.kind, ind == targetIndent {
                runStart -= 1
            } else {
                break
            }
        }
        // Ensure runStart actually sits on a sibling at targetIndent.
        while runStart < toggledIndex {
            if case .checklist(_, let ind) = blocks[runStart].kind, ind == targetIndent { break }
            runStart += 1
        }

        var runEnd = toggledIndex
        while runEnd < contentCount {
            let cur = blocks[runEnd]
            if case .checklist(_, let ind) = cur.kind, ind == targetIndent {
                runEnd = min(contentCount, subtreeRange(at: runEnd, in: blocks).upperBound)
            } else {
                break
            }
        }

        // 3. Slice the run into sibling groups (each group = sibling + its deeper child lines).
        struct Group {
            let startIndex: Int
            let lines: [String]
            let isChecked: Bool
            let isToggled: Bool
        }
        var groups: [Group] = []
        var cursor = runStart
        while cursor < runEnd {
            let sub = subtreeRange(at: cursor, in: blocks)
            let clampedEnd = min(sub.upperBound, runEnd)
            let isToggled = (cursor == toggledIndex)
            let checked: Bool
            if isToggled {
                checked = newChecked
            } else if case .checklist(let c, _) = blocks[cursor].kind {
                checked = c
            } else {
                checked = false
            }
            groups.append(Group(
                startIndex: cursor,
                lines: Array(rawLines[cursor..<clampedEnd]),
                isChecked: checked,
                isToggled: isToggled
            ))
            cursor = clampedEnd
        }

        // 4. Partition: unchecked items stay at top, checked items go to the bottom.
        var unchecked = groups.filter { !$0.isChecked && !$0.isToggled }
        var checked = groups.filter { $0.isChecked && !$0.isToggled }
        if let toggledGroup = groups.first(where: \.isToggled) {
            if newChecked {
                checked.append(toggledGroup)
            } else {
                unchecked.append(toggledGroup)
            }
        }
        let ordered = unchecked + checked
        let didReorder = ordered.map(\.startIndex) != groups.map(\.startIndex)

        let reorderedLines = ordered.flatMap(\.lines)
        rawLines.replaceSubrange(runStart..<runEnd, with: reorderedLines)

        var newToggledBlockIndex = runStart
        for g in ordered {
            if g.isToggled { break }
            newToggledBlockIndex += g.lines.count
        }

        var result = rawLines.joined(separator: "\n")
        if hasSyntheticTrailing {
            result += "\n"
        }

        var newLineLocation = 0
        for idx in 0..<newToggledBlockIndex {
            newLineLocation += (rawLines[idx] as NSString).length + 1
        }
        return ChecklistSortResult(
            body: result,
            movedFromLine: lineLocation,
            movedToLine: newLineLocation,
            didReorder: didReorder
        )
    }

    private static func indentLevel(_ indent: String) -> Int {
        var cols = 0
        for ch in indent { cols += (ch == "\t") ? 2 : 1 }
        return cols / 2
    }
}

public extension MarkdownBlocks {
    /// Structural ranges use source columns so mixed indentation and continuation text
    /// stay with the same list item through a move or removal.
    public struct ListStructure {
        public private(set) var parents: [Int: Int] = [:]
        private var runs: [Int: Int] = [:]
        private var ends: [Int: Int] = [:]
        private var columns: [Int: Int] = [:]

        public init(blocks: [MarkdownBlock]) {
            var stack: [Int] = []
            var run = 0
            for (index, block) in blocks.enumerated() {
                let indent = block.rawText.prefix { $0 == " " || $0 == "\t" }
                let column = indent.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) }
                if indent.count == block.rawText.count { continue }

                while let last = stack.last, column <= columns[last, default: 0] {
                    stack.removeLast()
                }
                if !block.isListItem && stack.isEmpty { run += 1 }
                for ancestor in stack { ends[ancestor] = index }
                if block.isListItem {
                    parents[index] = stack.last
                    runs[index] = run
                    columns[index] = column
                    ends[index] = index
                    stack.append(index)
                }
            }
        }

        public func areSiblings(_ lhs: Int, _ rhs: Int) -> Bool {
            lhs != rhs && parents[lhs] == parents[rhs] && runs[lhs] == runs[rhs]
                && columns[lhs] == columns[rhs]
        }

        public func siblingGroup(at index: Int) -> String {
            "\(runs[index, default: 0]):\(parents[index] ?? -1):\(columns[index, default: 0])"
        }

        public func end(of index: Int) -> Int { ends[index] ?? index }
    }

    public static func editChecklistBranch(
        in body: String, blocks: [MarkdownBlock], from: Int, to destination: Int?
    ) -> String? {
        let structure = ListStructure(blocks: blocks)
        let text = body as NSString
        let start = blocks[from].rawRange.location
        let end = NSMaxRange(blocks[structure.end(of: from)].rawRange)
        let after = NSMaxRange(blocks[structure.end(of: from)].lineRange)
        if let to = destination {
            guard structure.areSiblings(from, to) else { return nil }
            let branch = text.substring(with: NSRange(location: start, length: end - start))
            if from < to {
                let separator = text.substring(with: NSRange(location: end, length: after - end))
                let targetEnd = NSMaxRange(blocks[structure.end(of: to)].rawRange)
                let crossedText = text.substring(with: NSRange(location: after, length: targetEnd - after))
                return text.replacingCharacters(in: NSRange(location: start, length: targetEnd - start), with: crossedText + separator + branch)
            }
            let targetStart = blocks[to].rawRange.location
            // The preceding block owns the line ending that separates it from this branch.
            let previousEnd = NSMaxRange(blocks[from - 1].rawRange)
            let separator = text.substring(with: NSRange(location: previousEnd, length: start - previousEnd))
            let crossedText = text.substring(with: NSRange(location: targetStart, length: previousEnd - targetStart))
            return text.replacingCharacters(in: NSRange(location: targetStart, length: end - targetStart), with: branch + separator + crossedText)
        }
        return text.replacingCharacters(in: NSRange(location: start, length: after - start), with: "")
    }

    // MARK: - Pure Link & Fenced Code Block Syntax Helpers

    public static func parseExactBareFileLink(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("["), trimmed.hasSuffix("]"), !trimmed.hasPrefix("[[") else { return nil }
        let inner = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        guard !inner.isEmpty, !inner.contains("["), !inner.contains("]"),
              inner.lowercased().hasSuffix(".md") else { return nil }
        return inner
    }

    private static let exactWikilinkRegex = try! NSRegularExpression(pattern: #"^\\?\[\\?\[([^\[\]\r\n]+?)\\?\]\\?\]$"#)

    public static func parseExactWikilink(_ text: String) -> (target: String, label: String?)? {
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

    public static func parseExactMarkdownLink(_ text: String) -> (title: String, href: String)? {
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

    /// Parsed CommonMark fenced code block descriptor with strictly disjoint fence/body UTF-16 ranges.
    public struct FencedCodeBlockDescriptor: Equatable {
        public let fullRange: NSRange
        public let openingFenceRange: NSRange
        public let openingLineEndRange: NSRange
        public let bodyRange: NSRange
        public let closingFenceRange: NSRange?
        public let closingCollapseRange: NSRange?
        public let fenceCharacter: Character
        public let fenceLength: Int
        public let leadingIndent: String
        public let containerPrefix: String?
        public let language: String?

        public init(
            fullRange: NSRange,
            openingFenceRange: NSRange,
            openingLineEndRange: NSRange,
            bodyRange: NSRange,
            closingFenceRange: NSRange?,
            closingCollapseRange: NSRange?,
            fenceCharacter: Character,
            fenceLength: Int,
            leadingIndent: String,
            containerPrefix: String?,
            language: String?
        ) {
            self.fullRange = fullRange
            self.openingFenceRange = openingFenceRange
            self.openingLineEndRange = openingLineEndRange
            self.bodyRange = bodyRange
            self.closingFenceRange = closingFenceRange
            self.closingCollapseRange = closingCollapseRange
            self.fenceCharacter = fenceCharacter
            self.fenceLength = fenceLength
            self.leadingIndent = leadingIndent
            self.containerPrefix = containerPrefix
            self.language = language
        }

        public var isClosed: Bool { closingFenceRange != nil }
        public var canCollapseFences: Bool { isClosed && bodyRange.length > 0 && containerPrefix == nil }

        public func contains(offset: Int) -> Bool {
            offset >= fullRange.location && offset <= NSMaxRange(fullRange)
        }

        public func intersects(selection: NSRange) -> Bool {
            if selection.length == 0 {
                return contains(offset: selection.location)
            }
            return NSIntersectionRange(selection, fullRange).length > 0
        }

        public func shifted(by delta: Int) -> FencedCodeBlockDescriptor {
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
    public static func parseOpeningFenceLine(_ line: String) -> (marker: Character, count: Int, leadingIndent: String, language: String?)? {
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

    public static func isClosingFenceLine(_ line: String, marker: Character, minCount: Int) -> Bool {
        let leadingSpaces = line.prefix(while: { $0 == " " }).count
        guard leadingSpaces <= 3 else { return false }
        let rest = line.dropFirst(leadingSpaces)
        guard rest.first == marker else { return false }
        let count = rest.prefix(while: { $0 == marker }).count
        guard count >= minCount else { return false }
        return rest.dropFirst(count).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Returns CommonMark-compliant fenced code block descriptors in a Markdown fragment.
    public static func fencedCodeBlocks(in text: String) -> [FencedCodeBlockDescriptor] {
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
                if isClosingFenceLine(line, marker: fence.marker, minCount: fence.count) {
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
            } else if let opened = parseOpeningFenceLine(line) {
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
    public static func fencedCodeRanges(in text: String) -> [NSRange] {
        fencedCodeBlocks(in: text).map(\.fullRange)
    }
}
