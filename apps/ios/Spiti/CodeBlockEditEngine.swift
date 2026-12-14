import Foundation

/// Pure, deterministic state machine for code-editor typing behavior inside and around
/// fenced Markdown code blocks. Returns atomic `MarkdownEdit`s so every transformation
/// is a single undoable step.
enum CodeBlockEditEngine {
    static let defaultIndentSpaces = 4
    static let defaultIndentUnit = String(repeating: " ", count: defaultIndentSpaces)

    /// Returns the fenced code block containing `offset` (inclusive of EOF for unclosed blocks).
    static func enclosingBlock(
        at offset: Int,
        in source: String
    ) -> SegmentedDocumentCodec.FencedCodeBlockDescriptor? {
        SegmentedDocumentCodec.fencedCodeBlocks(in: source).first { $0.contains(offset: offset) }
    }

    /// Handles typing the 3rd backtick (`` ` ``) or tilde (`~`) at the start of a line (Obsidian style):
    /// immediately inserts the closing fence on the next line while leaving the cursor at the end of
    /// line 1 (` ```| `) so the user can optionally type a language tag and press Return.
    static func openingFenceTypingEdit(
        _ char: Character,
        in source: String,
        selection: NSRange
    ) -> MarkdownEdit? {
        guard (char == "`" || char == "~"), selection.length == 0 else { return nil }
        let ns = source as NSString
        guard selection.location >= 2, selection.location <= ns.length else { return nil }
        // Do not auto-close if cursor is already inside an existing fenced code block.
        if enclosingBlock(at: selection.location, in: source) != nil { return nil }

        let lineRange = currentLineRange(in: ns, at: selection.location)
        // Must be at the end of the line (no trailing text on this line).
        guard selection.location == NSMaxRange(lineRange) else { return nil }
        let lineText = ns.substring(with: lineRange)
        let leadingSpaces = lineText.prefix(while: { $0 == " " }).count
        guard leadingSpaces <= 3 else { return nil }
        let rest = lineText.dropFirst(leadingSpaces)
        let twoChars = String(repeating: String(char), count: 2)
        guard rest == twoChars else { return nil }

        let indent = String(repeating: " ", count: leadingSpaces)
        let closingFence = String(repeating: String(char), count: 3)
        let insertion = "\(char)\n\(indent)\(closingFence)"
        // Place cursor right after the 3rd backtick/tilde on line 1 (` ```| `).
        return MarkdownEdit(
            range: selection,
            replacement: insertion,
            selection: NSRange(location: selection.location + 1, length: 0)
        )
    }

    /// Handles pressing Return (`\n`) at `selection` in `source`.
    /// Returns `nil` if the cursor is neither opening a new fenced block nor inside an existing fenced block.
    static func returnEdit(in source: String, selection: NSRange) -> MarkdownEdit? {
        let ns = source as NSString
        guard selection.location >= 0, NSMaxRange(selection) <= ns.length else { return nil }

        let lineRange = currentLineRange(in: ns, at: selection.location)
        let lineText = ns.substring(with: lineRange)
        let blocks = SegmentedDocumentCodec.fencedCodeBlocks(in: source)

        // 1. Check if cursor is at the end of a valid opening fence line (auto-close fence).
        if selection.length == 0,
           selection.location == NSMaxRange(lineRange),
           let opened = SegmentedDocumentCodec.parseOpeningFenceLine(lineText) {
            // Check whether this line is the opening fence of an *unclosed* block (not a closing fence
            // of a prior block and not an already-closed block).
            let matchingBlock = blocks.first { $0.openingFenceRange == lineRange }
            if let block = matchingBlock {
                // Only auto-close if this block is currently unclosed OR if the fence below belongs
                // to a *separate* fenced block (e.g. user just typed ```json above an existing ```swift ... ```).
                if !block.isClosed || closingFenceBelongsToLowerBlock(openingBlock: block, in: source) {
                    let fence = String(repeating: String(opened.marker), count: opened.count)
                    let indent = opened.leadingIndent
                    let insertion = "\n\(indent)\n\(indent)\(fence)"
                    return MarkdownEdit(
                        range: selection,
                        replacement: insertion,
                        selection: NSRange(location: selection.location + 1 + indent.utf16.count, length: 0)
                    )
                }
                // Already closed properly — let ordinary newline inside block run below.
            }
        }

        // 2. Check if cursor is inside a fenced code block (body or after opening fence).
        guard let block = blocks.first(where: { $0.contains(offset: selection.location) }) else {
            return nil
        }

        // If cursor is on the opening fence line itself (e.g. mid-line or already closed), insert plain newline.
        if selection.location >= block.openingFenceRange.location &&
            selection.location <= NSMaxRange(block.openingFenceRange) {
            return MarkdownEdit(
                range: selection,
                replacement: "\n",
                selection: NSRange(location: selection.location + 1, length: 0)
            )
        }

        // If cursor is on the closing fence line itself (e.g. end of closing ```), insert plain newline to exit block.
        if let closeRange = block.closingFenceRange,
           selection.location >= closeRange.location && selection.location <= NSMaxRange(closeRange) {
            return MarkdownEdit(
                range: selection,
                replacement: "\n",
                selection: NSRange(location: selection.location + 1, length: 0)
            )
        }

        // Inside the code body: compute smart indentation.
        let indentUnit = detectIndentUnit(in: ns, block: block, currentLine: lineText)
        let cursorInLine = max(0, selection.location - lineRange.location)
        let beforeCursor = (lineText as NSString).substring(to: min(cursorInLine, (lineText as NSString).length))
        // Compute leadingIndent only from text BEFORE the cursor so pressing Return at column 0
        // before leading whitespace never doubles the existing indentation.
        let leadingIndent = String(beforeCursor.prefix { $0 == " " || $0 == "\t" })
        let afterSelectionStart = max(0, NSMaxRange(selection) - lineRange.location)
        let afterCursor = afterSelectionStart <= (lineText as NSString).length
            ? (lineText as NSString).substring(from: afterSelectionStart)
            : ""

        let trimmedBefore = beforeCursor.trimmingCharacters(in: .whitespaces)
        let trimmedAfter = afterCursor.trimmingCharacters(in: .whitespaces)

        // 2a. Split matched empty pair: `{|}`, `[|]`, `(|)`
        if let lastBefore = trimmedBefore.last, let firstAfter = trimmedAfter.first,
           isMatchedPair(lastBefore, firstAfter) {
            let inner = "\n\(leadingIndent)\(indentUnit)"
            let outer = "\n\(leadingIndent)"
            return MarkdownEdit(
                range: selection,
                replacement: inner + outer,
                selection: NSRange(location: selection.location + inner.utf16.count, length: 0)
            )
        }

        // 2b. Increase indent after opening delimiter (`{`, `[`, `(`, or trailing `:`)
        if let lastBefore = trimmedBefore.last,
           (lastBefore == "{" || lastBefore == "[" || lastBefore == "(" || lastBefore == ":"),
           !isInsideLineComment(beforeCursor) {
            let insertion = "\n\(leadingIndent)\(indentUnit)"
            return MarkdownEdit(
                range: selection,
                replacement: insertion,
                selection: NSRange(location: selection.location + insertion.utf16.count, length: 0)
            )
        }

        // 2c. Preserve current line's leading indentation
        let insertion = "\n\(leadingIndent)"
        return MarkdownEdit(
            range: selection,
            replacement: insertion,
            selection: NSRange(location: selection.location + insertion.utf16.count, length: 0)
        )
    }

    /// Handles typing a closing delimiter (`}`, `]`, `)`) inside a fenced code block.
    /// Outdents by one indent unit if the text before the cursor on the current line is purely whitespace.
    static func closingDelimiterEdit(
        _ char: Character,
        in source: String,
        selection: NSRange
    ) -> MarkdownEdit? {
        guard char == "}" || char == "]" || char == ")", selection.length == 0 else { return nil }
        let ns = source as NSString
        guard selection.location >= 0, selection.location <= ns.length else { return nil }
        guard let block = enclosingBlock(at: selection.location, in: source),
              isInBody(offset: selection.location, block: block) else { return nil }

        let lineRange = currentLineRange(in: ns, at: selection.location)
        let prefixLen = selection.location - lineRange.location
        guard prefixLen > 0 else { return nil }
        let prefix = ns.substring(with: NSRange(location: lineRange.location, length: prefixLen))
        guard prefix.allSatisfy({ $0 == " " || $0 == "\t" }) else { return nil }

        let removeCount: Int
        if prefix.hasSuffix("\t") {
            removeCount = 1
        } else {
            let trailingSpaces = prefix.reversed().prefix(while: { $0 == " " }).count
            guard trailingSpaces >= defaultIndentSpaces else { return nil }
            removeCount = defaultIndentSpaces
        }

        let replaceRange = NSRange(location: selection.location - removeCount, length: removeCount)
        let replacement = String(char)
        return MarkdownEdit(
            range: replaceRange,
            replacement: replacement,
            selection: NSRange(location: replaceRange.location + 1, length: 0)
        )
    }

    /// Handles `Tab` (indent) or `Shift-Tab` (outdent) inside a fenced code block.
    static func indentEdit(
        in source: String,
        selection: NSRange,
        outdent: Bool
    ) -> MarkdownEdit? {
        let ns = source as NSString
        guard selection.location >= 0, NSMaxRange(selection) <= ns.length else { return nil }
        guard let block = enclosingBlock(at: selection.location, in: source),
              isInBody(offset: selection.location, block: block) else { return nil }

        let firstLine = currentLineRange(in: ns, at: selection.location)
        let firstLineText = ns.substring(with: firstLine)
        let indentUnit = detectIndentUnit(in: ns, block: block, currentLine: firstLineText)

        // Single collapsed caret + Tab -> insert indent unit directly at caret.
        if !outdent && selection.length == 0 {
            return MarkdownEdit(
                range: selection,
                replacement: indentUnit,
                selection: NSRange(location: selection.location + indentUnit.utf16.count, length: 0)
            )
        }

        // Line-based indent or outdent clamped strictly to code body lines (never indenting fences).
        guard block.bodyRange.length > 0 else { return nil }
        let clampedStart = max(selection.location, block.bodyRange.location)
        let bodyEnd = NSMaxRange(block.bodyRange)
        let rawEndAnchor = selection.length > 0 && NSMaxRange(selection) > selection.location
            ? NSMaxRange(selection) - 1
            : clampedStart
        let clampedEndAnchor = max(clampedStart, min(rawEndAnchor, max(block.bodyRange.location, bodyEnd - 1)))
        let bodyFirstLine = currentLineRange(in: ns, at: clampedStart)
        let lastLine = currentLineRange(in: ns, at: clampedEndAnchor)
        let spanRange = NSUnionRange(bodyFirstLine, lastLine)
        let spanText = ns.substring(with: spanRange)
        let lines = spanText.components(separatedBy: "\n")

        var transformed: [String] = []
        var firstDelta = 0
        var totalDelta = 0

        for (idx, line) in lines.enumerated() {
            if outdent {
                let removed: Int
                if line.hasPrefix("\t") {
                    transformed.append(String(line.dropFirst(1)))
                    removed = 1
                } else {
                    let leadingSpaces = min(defaultIndentSpaces, line.prefix(while: { $0 == " " }).count)
                    if leadingSpaces > 0 {
                        transformed.append(String(line.dropFirst(leadingSpaces)))
                        removed = leadingSpaces
                    } else {
                        transformed.append(line)
                        removed = 0
                    }
                }
                if idx == 0 { firstDelta = -removed }
                totalDelta -= removed
            } else {
                transformed.append(indentUnit + line)
                if idx == 0 { firstDelta = indentUnit.utf16.count }
                totalDelta += indentUnit.utf16.count
            }
        }

        let replacement = transformed.joined(separator: "\n")
        if replacement == spanText { return nil }

        let newSelection: NSRange
        if selection.length == 0 {
            let nextLoc = max(bodyFirstLine.location, selection.location + firstDelta)
            newSelection = NSRange(location: nextLoc, length: 0)
        } else {
            let nextLoc = max(bodyFirstLine.location, selection.location + firstDelta)
            // Keep selection spanning through the end of the last outdented/indented line if it ended on that line.
            let rawNextEnd = NSMaxRange(selection) + totalDelta
            let newSpanEnd = spanRange.location + replacement.utf16.count
            let nextEnd = max(nextLoc, min(newSpanEnd, max(rawNextEnd, newSpanEnd - (lastLine.length - (lines.last?.utf16.count ?? 0)))))
            newSelection = NSRange(location: nextLoc, length: nextEnd - nextLoc)
        }

        return MarkdownEdit(range: spanRange, replacement: replacement, selection: newSelection)
    }

    /// Handles pressing Down arrow when the caret is on the closing fence line of a closed code block
    /// at the very end of the document (no trailing line below to move into): appends a newline and
    /// moves the cursor onto the new prose line below the block.
    static func exitBottomBlockEdit(in source: String, selection: NSRange) -> MarkdownEdit? {
        guard selection.length == 0 else { return nil }
        let ns = source as NSString
        guard selection.location >= 0, selection.location <= ns.length else { return nil }
        guard let block = SegmentedDocumentCodec.fencedCodeBlocks(in: source).last,
              block.isClosed,
              let closeRange = block.closingFenceRange,
              NSMaxRange(block.fullRange) == ns.length,
              selection.location >= closeRange.location,
              selection.location <= NSMaxRange(closeRange) else { return nil }
        return MarkdownEdit(
            range: NSRange(location: ns.length, length: 0),
            replacement: "\n",
            selection: NSRange(location: ns.length + 1, length: 0)
        )
    }

    /// Handles Backspace on soft-indented whitespace (spaces-only prefix before cursor >= 2 spaces, snapping to 4-space tab stops).
    static func softIndentBackspaceEdit(in source: String, selection: NSRange) -> MarkdownEdit? {
        guard selection.length == 0, selection.location >= 2 else { return nil }
        let ns = source as NSString
        guard selection.location <= ns.length else { return nil }
        guard let block = enclosingBlock(at: selection.location, in: source),
              isInBody(offset: selection.location, block: block) else { return nil }

        let lineRange = currentLineRange(in: ns, at: selection.location)
        let prefixLen = selection.location - lineRange.location
        guard prefixLen >= 2 else { return nil }
        let prefix = ns.substring(with: NSRange(location: lineRange.location, length: prefixLen))
        guard prefix.allSatisfy({ $0 == " " }) else { return nil }

        let remainder = prefixLen % defaultIndentSpaces
        let deleteCount = remainder == 0 ? defaultIndentSpaces : remainder
        let deleteRange = NSRange(location: selection.location - deleteCount, length: deleteCount)
        return MarkdownEdit(
            range: deleteRange,
            replacement: "",
            selection: NSRange(location: deleteRange.location, length: 0)
        )
    }

    // MARK: - Helpers

    private static func isInBody(
        offset: Int,
        block: SegmentedDocumentCodec.FencedCodeBlockDescriptor
    ) -> Bool {
        if offset >= block.bodyRange.location && offset <= NSMaxRange(block.bodyRange) {
            return true
        }
        return !block.isClosed && offset == NSMaxRange(block.fullRange)
    }

    private static func currentLineRange(in ns: NSString, at location: Int) -> NSRange {
        let safeLoc = max(0, min(location, ns.length))
        var start = 0
        var end = 0
        var contentsEnd = 0
        ns.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: safeLoc, length: 0))
        return NSRange(location: start, length: contentsEnd - start)
    }

    private static func detectIndentUnit(
        in ns: NSString,
        block: SegmentedDocumentCodec.FencedCodeBlockDescriptor,
        currentLine: String
    ) -> String {
        if currentLine.hasPrefix("\t") { return "\t" }
        if block.bodyRange.length > 0, NSMaxRange(block.bodyRange) <= ns.length {
            let body = ns.substring(with: block.bodyRange)
            for line in body.components(separatedBy: "\n") {
                if line.hasPrefix("\t") { return "\t" }
                if line.hasPrefix(defaultIndentUnit) { return defaultIndentUnit }
            }
        }
        return defaultIndentUnit
    }

    private static func isMatchedPair(_ open: Character, _ close: Character) -> Bool {
        (open == "{" && close == "}") ||
        (open == "[" && close == "]") ||
        (open == "(" && close == ")")
    }

    private static func isInsideLineComment(_ lineBeforeCursor: String) -> Bool {
        let trimmed = lineBeforeCursor.trimmingCharacters(in: .whitespaces)
        return trimmed.hasPrefix("//") || trimmed.hasPrefix("#") || trimmed.hasPrefix("--")
    }

    /// Detects when the user just typed a new opening fence (e.g. ```` ```json ````) above an already-existing
    /// fenced code block (tagged or untagged). Re-parses the remainder of the document *without* `openingBlock`'s
    /// opening line: if the closing fence `openingBlock` grabbed is actually the opening or closing fence of a
    /// balanced closed block below, then it belongs to that lower block and `openingBlock` still needs auto-closing.
    /// Conversely, if the remainder leaves `openingBlock`'s closing fence unmatched (e.g. an already-closed
    /// 4-backtick block wrapping a 3-backtick example), `openingBlock` is genuinely closed.
    private static func closingFenceBelongsToLowerBlock(
        openingBlock: SegmentedDocumentCodec.FencedCodeBlockDescriptor,
        in source: String
    ) -> Bool {
        guard let grabbedClose = openingBlock.closingFenceRange else { return false }
        let ns = source as NSString
        let afterOpenOffset = openingBlock.openingLineEndRange.location + openingBlock.openingLineEndRange.length
        guard afterOpenOffset <= ns.length else { return false }
        let remainder = ns.substring(from: afterOpenOffset)
        let remainderBlocks = SegmentedDocumentCodec.fencedCodeBlocks(in: remainder)
        let relativeCloseLoc = grabbedClose.location - afterOpenOffset
        return remainderBlocks.contains { lower in
            guard lower.isClosed else { return false }
            let isLowerOpen = lower.openingFenceRange.location == relativeCloseLoc
            let isLowerClose = lower.closingFenceRange?.location == relativeCloseLoc
            return isLowerOpen || isLowerClose
        }
    }
}
