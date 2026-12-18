import Foundation

struct MarkdownBlock: Hashable, Identifiable {
    enum Kind: Hashable {
        case heading(level: Int, isImplicitTitle: Bool)
        case paragraph
        case bullet(indentLevel: Int, marker: String)
        case checklist(checked: Bool, indentLevel: Int)
        case ordered(number: Int, indentLevel: Int)
        case codeBlock
    }

    let id: String
    let kind: Kind
    let rawRange: NSRange
    let lineRange: NSRange
    let prefixRange: NSRange
    let contentRange: NSRange
    let rawText: String
    let displayText: String
    let linkTarget: String?
    let isExternalLink: Bool

    var isListItem: Bool {
        switch kind {
        case .bullet, .checklist, .ordered: return true
        case .heading, .paragraph, .codeBlock: return false
        }
    }

    var isChecklist: Bool {
        if case .checklist = kind { return true }
        return false
    }

    var isChecked: Bool {
        if case .checklist(let checked, _) = kind { return checked }
        return false
    }

    var indentLevel: Int {
        switch kind {
        case .bullet(let level, _), .checklist(_, let level), .ordered(_, let level):
            return level
        case .heading, .paragraph, .codeBlock:
            return 0
        }
    }
}

enum MarkdownBlocks {
    private static let fenceRegex = try! NSRegularExpression(pattern: #"^[ \t]{0,3}(`{3,}|~{3,})"#)
    private static let headingRegex = try! NSRegularExpression(pattern: #"^([ \t]{0,3})(#{1,3})([ \t]+)(.*)$"#)
    private static let checklistRegex = try! NSRegularExpression(pattern: #"^([ \t]*)([-+*])([ \t]+)\[([ xX])\](?:([ \t]+)(.*)|())$"#)
    private static let bulletRegex = try! NSRegularExpression(pattern: #"^([ \t]*)([-+*])([ \t]+)(.*)$"#)
    private static let orderedRegex = try! NSRegularExpression(pattern: #"^([ \t]*)(\d+)([.)])([ \t]+)(.*)$"#)
    private static let markdownLinkFullRegex = try! NSRegularExpression(pattern: #"^\[([^\[\]\r\n]+)\]\(([^)\r\n]+)\)$"#)
    private static let bareFileLinkFullRegex = try! NSRegularExpression(pattern: #"^\[([^\[\]\r\n]+\.md)\]$"#, options: .caseInsensitive)
    private static let wikilinkFullRegex = try! NSRegularExpression(pattern: #"^\\?\[\\?\[([^\[\]\r\n]+?)\\?\]\\?\]$"#)
    private static let anyMarkdownLinkRegex = try! NSRegularExpression(pattern: #"\[([^\[\]\r\n]+)\]\(([^)\r\n]+)\)"#)
    private static let anyBareFileLinkRegex = try! NSRegularExpression(pattern: #"(?<!\])\[([^\[\]\r\n]+\.md)\](?!\()"#, options: .caseInsensitive)
    private static let anyWikilinkRegex = try! NSRegularExpression(pattern: #"(?<!\\)\[\[([^\[\]\r\n]+?)\]\]"#)

    static func parse(_ body: String) -> [MarkdownBlock] {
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

    static func parseItemLink(_ content: String) -> (label: String, target: String?, isExternal: Bool) {
        let trimmed = content.trimmingCharacters(in: .whitespaces)
        let ns = trimmed as NSString
        let range = NSRange(location: 0, length: ns.length)

        if let match = markdownLinkFullRegex.firstMatch(in: trimmed, range: range) {
            let label = ns.substring(with: match.range(at: 1))
            let target = ns.substring(with: match.range(at: 2))
            if target.lowercased().hasPrefix("household-member:") {
                return (content, nil, false)
            }
            return (label, target, WorkspacePath.isExternalURL(target))
        }

        if let match = bareFileLinkFullRegex.firstMatch(in: trimmed, range: range) {
            let target = ns.substring(with: match.range(at: 1))
            return (WorkspacePath.displayName(for: target), target, false)
        }

        if let match = wikilinkFullRegex.firstMatch(in: trimmed, range: range) {
            let inner = ns.substring(with: match.range(at: 1))
            let parts = inner.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            let rawTarget = String(parts[0])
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
            let label: String
            if parts.count == 2 {
                let explicitLabel = String(parts[1]).trimmingCharacters(in: .whitespaces)
                label = explicitLabel.isEmpty ? WorkspacePath.displayName(for: target) : explicitLabel
            } else {
                label = WorkspacePath.displayName(for: target)
            }
            return (label, target, false)
        }

        return (content, nil, false)
    }

    static func extractLinkedWorkspacePaths(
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

    static func toggleChecklist(in body: String, block: MarkdownBlock) -> String {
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

    static func promoteItemToLink(in body: String, block: MarkdownBlock, relativeLink: String) -> String {
        guard block.isListItem else { return body }
        let ns = body as NSString
        let label = block.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeLabel = label.isEmpty ? WorkspacePath.displayName(for: relativeLink) : label
        let escapedLabel = safeLabel.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        let replacement = "[\(escapedLabel)](\(relativeLink))"
        return ns.replacingCharacters(in: block.contentRange, with: replacement)
    }

    static func replaceBlockContent(in body: String, block: MarkdownBlock, newRawContent: String) -> String {
        let sanitized = newRawContent
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        let ns = body as NSString
        return ns.replacingCharacters(in: block.contentRange, with: sanitized)
    }

    static func updateBlockText(in body: String, block: MarkdownBlock, newDisplayText: String) -> String {
        let sanitized = newDisplayText.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
        let ns = body as NSString
        if let target = block.linkTarget, block.isListItem {
            let trimmed = sanitized.trimmingCharacters(in: .whitespaces)
            let replacement = trimmed.isEmpty ? "" : "[\(sanitized)](\(target))"
            return ns.replacingCharacters(in: block.contentRange, with: replacement)
        }
        return ns.replacingCharacters(in: block.contentRange, with: sanitized)
    }

    static func replaceLinePrefix(in body: String, block: MarkdownBlock, with newPrefix: String) -> String {
        let ns = body as NSString
        return ns.replacingCharacters(in: block.prefixRange, with: newPrefix)
    }

    static func handleReturn(in body: String, blockIndex: Int, splitOffsetInContent: Int) -> (body: String, focusIndex: Int) {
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

    static func handleBackspaceAtStart(in body: String, blockIndex: Int) -> (body: String, focusIndex: Int) {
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

    static func toggleListKind(_ targetKind: NoteMarkdown.ListKind, in body: String, blockIndex: Int) -> String {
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

    static func indentBlock(outdent: Bool, in body: String, blockIndex: Int) -> String {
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

    static func subtreeRange(at index: Int, in blocks: [MarkdownBlock]) -> Range<Int> {
        guard blocks.indices.contains(index) else { return 0..<0 }
        guard blocks[index].isListItem else { return index..<(index + 1) }
        let baseIndent = blocks[index].indentLevel
        var end = index + 1
        while end < blocks.count && blocks[end].isListItem && blocks[end].indentLevel > baseIndent {
            end += 1
        }
        return index..<end
    }

    static func moveSubtree(from sourceIndex: Int, to destinationIndex: Int, in body: String) -> String? {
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

    static func moveSubtreeByStep(at sourceIndex: Int, delta: Int, in body: String) -> (body: String, newIndex: Int)? {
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

    struct ChecklistSortResult: Equatable {
        let body: String
        let movedFromLine: Int
        let movedToLine: Int
        let didReorder: Bool
    }

    static func toggleAndSortChecklist(in body: String, atLineLocation lineLocation: Int) -> ChecklistSortResult? {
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

extension MarkdownBlocks {
    /// Structural ranges use source columns so mixed indentation and continuation text
    /// stay with the same list item through a move or removal.
    struct ListStructure {
        private(set) var parents: [Int: Int] = [:]
        private var runs: [Int: Int] = [:]
        private var ends: [Int: Int] = [:]
        private var columns: [Int: Int] = [:]

        init(blocks: [MarkdownBlock]) {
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

        func areSiblings(_ lhs: Int, _ rhs: Int) -> Bool {
            lhs != rhs && parents[lhs] == parents[rhs] && runs[lhs] == runs[rhs]
                && columns[lhs] == columns[rhs]
        }

        func siblingGroup(at index: Int) -> String {
            "\(runs[index, default: 0]):\(parents[index] ?? -1):\(columns[index, default: 0])"
        }

        func end(of index: Int) -> Int { ends[index] ?? index }
    }

    static func editChecklistBranch(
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
}
