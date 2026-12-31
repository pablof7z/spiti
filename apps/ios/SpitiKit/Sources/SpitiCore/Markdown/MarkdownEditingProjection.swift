import Foundation

public struct MarkdownEditingProjection {
    public struct Replacement {
        public let range: NSRange
        public let text: String
        public var leadingAttachmentCount: Int = 0
        public var startsHeading = false
        public var isCodeFenceOpening = false
        public var isCodeFenceClosing = false
        public var codeFenceGroupID: Int? = nil

        public init(
            range: NSRange,
            text: String,
            leadingAttachmentCount: Int = 0,
            startsHeading: Bool = false,
            isCodeFenceOpening: Bool = false,
            isCodeFenceClosing: Bool = false,
            codeFenceGroupID: Int? = nil
        ) {
            self.range = range
            self.text = text
            self.leadingAttachmentCount = leadingAttachmentCount
            self.startsHeading = startsHeading
            self.isCodeFenceOpening = isCodeFenceOpening
            self.isCodeFenceClosing = isCodeFenceClosing
            self.codeFenceGroupID = codeFenceGroupID
        }
    }

    public struct Delimiters {
        public let opening: NSRange
        public let closing: NSRange

        public init(
            opening: NSRange,
            closing: NSRange
        ) {
            self.opening = opening
            self.closing = closing
        }
    }

    private struct Span {
        let source: NSRange
        let display: NSRange
        let leadingAttachmentCount: Int
        let startsHeading: Bool
        let isHeadingSuffix: Bool
        let isCodeFenceOpening: Bool
        let isCodeFenceClosing: Bool
        let codeFenceGroupID: Int?
    }

    private enum Boundary {
        case start
        case end
        case caret
    }

    public let source: String
    public let displayText: String
    public let replacements: [Replacement]
    public let inlineDelimiters: [Delimiters]

    private let spans: [Span]
    private let delimiters: [Delimiters]
    private let sourceLength: Int
    private let displayLength: Int

    public init(source: String, replacements: [Replacement] = [], delimiters: [Delimiters] = []) {
        let original = source as NSString
        var sourceOffset = 0
        var displayOffset = 0
        var text = ""
        var spans: [Span] = []
        var acceptedReplacements: [Replacement] = []

        let validDelimiters = delimiters.filter { pair in
            pair.opening.location >= 0 && pair.opening.length >= 0 &&
                pair.opening.location <= pair.closing.location &&
                pair.opening.length <= pair.closing.location - pair.opening.location &&
                pair.closing.location <= original.length && pair.closing.length > 0 &&
                pair.closing.length <= original.length - pair.closing.location
        }
        let headingSuffixClosings = Set(validDelimiters.lazy.filter { $0.opening.length == 0 }.map(\.closing))

        let ordered = replacements.sorted {
            if $0.range.location == $1.range.location { return $0.range.length > $1.range.length }
            return $0.range.location < $1.range.location
        }
        for replacement in ordered {
            let range = replacement.range
            guard range.length > 0, range.location >= sourceOffset,
                  range.length <= original.length - range.location else { continue }
            let gap = range.location - sourceOffset
            let display = NSRange(location: displayOffset + gap, length: replacement.text.utf16.count)
            text += original.substring(with: NSRange(location: sourceOffset, length: gap))
            text += replacement.text
            spans.append(Span(
                source: range,
                display: display,
                leadingAttachmentCount: replacement.leadingAttachmentCount,
                startsHeading: replacement.startsHeading,
                isHeadingSuffix: headingSuffixClosings.contains(range),
                isCodeFenceOpening: replacement.isCodeFenceOpening,
                isCodeFenceClosing: replacement.isCodeFenceClosing,
                codeFenceGroupID: replacement.codeFenceGroupID
            ))
            acceptedReplacements.append(replacement)
            sourceOffset = NSMaxRange(range)
            displayOffset = NSMaxRange(display)
        }
        text += original.substring(from: sourceOffset)

        self.source = source
        self.sourceLength = original.length
        self.displayText = text
        self.displayLength = displayOffset + original.length - sourceOffset
        self.spans = spans
        self.replacements = acceptedReplacements
        self.delimiters = validDelimiters
        self.inlineDelimiters = validDelimiters.filter { pair in
            let marker = original.substring(with: pair.opening)
            switch marker {
            case "*", "**", "_", "__", "~", "~~":
                return marker == original.substring(with: pair.closing)
            default:
                return false
            }
        }
    }

    private init(
        source: String,
        displayText: String,
        sourceLength: Int,
        displayLength: Int,
        spans: [Span],
        replacements: [Replacement],
        delimiters: [Delimiters],
        inlineDelimiters: [Delimiters]
    ) {
        self.source = source
        self.displayText = displayText
        self.sourceLength = sourceLength
        self.displayLength = displayLength
        self.spans = spans
        self.replacements = replacements
        self.delimiters = delimiters
        self.inlineDelimiters = inlineDelimiters
    }

    /// Returns true when `displayRange` neither overlaps nor touches any projected span
    /// (hidden delimiters, heading prefixes/suffixes, links, bullets, or escapes).
    public func isOutsideAllSpans(displayRange: NSRange) -> Bool {
        guard !spans.isEmpty else { return true }
        let editStart = displayRange.location
        let editEnd = NSMaxRange(displayRange)
        var lo = 0
        var hi = spans.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if NSMaxRange(spans[mid].display) >= editStart {
                hi = mid
            } else {
                lo = mid + 1
            }
        }
        if lo < spans.count && spans[lo].display.location <= editEnd {
            return false
        }
        return true
    }

    /// Incrementally updates the projection for a plain-text edit that does not touch any span.
    public func applyingPlainEdit(
        displayRange: NSRange,
        sourceRange: NSRange,
        replacement: String,
        updatedSource: String,
        updatedDisplay: String
    ) -> MarkdownEditingProjection {
        let delta = replacement.utf16.count - sourceRange.length
        let sourceThreshold = NSMaxRange(sourceRange)

        let shiftedSpans: [Span]
        if delta == 0 || spans.isEmpty || spans[spans.count - 1].source.location < sourceThreshold {
            shiftedSpans = spans
        } else {
            var copy = spans
            var lo = 0
            var hi = copy.count
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                if copy[mid].source.location >= sourceThreshold { hi = mid } else { lo = mid + 1 }
            }
            for i in lo..<copy.count {
                let span = copy[i]
                copy[i] = Span(
                    source: NSRange(location: span.source.location + delta, length: span.source.length),
                    display: NSRange(location: span.display.location + delta, length: span.display.length),
                    leadingAttachmentCount: span.leadingAttachmentCount,
                    startsHeading: span.startsHeading,
                    isHeadingSuffix: span.isHeadingSuffix,
                    isCodeFenceOpening: span.isCodeFenceOpening,
                    isCodeFenceClosing: span.isCodeFenceClosing,
                    codeFenceGroupID: span.codeFenceGroupID
                )
            }
            shiftedSpans = copy
        }

        let shiftedReplacements: [Replacement]
        if delta == 0 || replacements.isEmpty || replacements[replacements.count - 1].range.location < sourceThreshold {
            shiftedReplacements = replacements
        } else {
            var copy = replacements
            var lo = 0
            var hi = copy.count
            while lo < hi {
                let mid = lo + (hi - lo) / 2
                if copy[mid].range.location >= sourceThreshold { hi = mid } else { lo = mid + 1 }
            }
            for i in lo..<copy.count {
                let item = copy[i]
                copy[i] = Replacement(
                    range: NSRange(location: item.range.location + delta, length: item.range.length),
                    text: item.text,
                    startsHeading: item.startsHeading,
                    isCodeFenceOpening: item.isCodeFenceOpening,
                    isCodeFenceClosing: item.isCodeFenceClosing,
                    codeFenceGroupID: item.codeFenceGroupID
                )
            }
            shiftedReplacements = copy
        }

        func shiftDelimiters(_ items: [Delimiters]) -> [Delimiters] {
            guard delta != 0, !items.isEmpty else { return items }
            return items.map { pair in
                let opening = pair.opening.location >= sourceThreshold
                    ? NSRange(location: pair.opening.location + delta, length: pair.opening.length)
                    : pair.opening
                let closing = pair.closing.location >= sourceThreshold
                    ? NSRange(location: pair.closing.location + delta, length: pair.closing.length)
                    : pair.closing
                return Delimiters(opening: opening, closing: closing)
            }
        }

        return MarkdownEditingProjection(
            source: updatedSource,
            displayText: updatedDisplay,
            sourceLength: sourceLength + delta,
            displayLength: displayLength + delta,
            spans: shiftedSpans,
            replacements: shiftedReplacements,
            delimiters: shiftDelimiters(delimiters),
            inlineDelimiters: shiftDelimiters(inlineDelimiters)
        )
    }

    public func provisionalEdit(display: String, selection: NSRange) -> (source: String, selection: NSRange) {
        let change = SourceDifference(from: displayText, to: display)
        let range = change.range.length == 0
            ? sourceRange(forDisplayRange: change.range)
            : balancedSourceRange(forDisplayRange: change.range)
        let updatedSource = (source as NSString).replacingCharacters(in: range, with: change.replacement)
        let insertedLength = change.replacement.utf16.count
        let insertedEnd = change.range.location + insertedLength

        func sourceOffset(for displayOffset: Int) -> Int {
            if displayOffset < change.range.location {
                return sourceRange(forDisplayRange: NSRange(location: displayOffset, length: 0)).location
            }
            if displayOffset <= insertedEnd {
                return range.location + displayOffset - change.range.location
            }
            let previousOffset = displayOffset - insertedLength + change.range.length
            let previous = sourceRange(forDisplayRange: NSRange(location: previousOffset, length: 0))
            return previous.location + insertedLength - range.length
        }

        let start = sourceOffset(for: selection.location)
        let end = sourceOffset(for: NSMaxRange(selection))
        return (updatedSource, NSRange(location: start, length: max(0, end - start)))
    }

    public func sourceRange(forDisplayRange range: NSRange) -> NSRange {
        let range = Self.clamp(range, to: displayLength)
        let lower = sourceOffset(at: range.location, boundary: range.length == 0 ? .caret : .start)
        let upper = range.length == 0 ? lower : sourceOffset(at: NSMaxRange(range), boundary: .end)
        return NSRange(location: lower, length: max(0, upper - lower))
    }

    /// Maps a non-empty display range to source while keeping any hidden Markdown delimiter pair
    /// balanced when the selection encompasses its entire visible content (so wrapping `"hello bold"`
    /// in `"hello **bold** world"` wraps `"hello **bold**"` instead of splitting `**`).
    public func balancedSourceRange(forDisplayRange range: NSRange) -> NSRange {
        let base = sourceRange(forDisplayRange: range)
        guard range.length > 0, base.length > 0 else { return base }
        var lower = base.location
        var upper = NSMaxRange(base)
        var changed = true
        while changed {
            changed = false
            for pair in delimiters where pair.opening.length > 0 && pair.closing.length > 0 {
                let openStart = pair.opening.location
                let openEnd = NSMaxRange(pair.opening)
                let closeStart = pair.closing.location
                let closeEnd = NSMaxRange(pair.closing)
                if lower <= openStart && upper >= closeStart && upper < closeEnd {
                    upper = closeEnd
                    changed = true
                }
                if upper >= closeEnd && lower <= openEnd && lower > openStart {
                    lower = openStart
                    changed = true
                }
            }
        }
        return NSRange(location: lower, length: max(0, upper - lower))
    }

    public func displayRange(forSourceRange range: NSRange) -> NSRange {
        let range = Self.clamp(range, to: sourceLength)
        let lower = displayOffset(at: range.location, boundary: range.length == 0 ? .caret : .start)
        let upper = range.length == 0 ? lower : displayOffset(at: NSMaxRange(range), boundary: .end)
        return NSRange(location: lower, length: max(0, upper - lower))
    }

    public func edit(in displayRange: NSRange, replacement: String) -> MarkdownEdit {
        let selected = sourceRange(forDisplayRange: displayRange)
        let replacementLength = replacement.utf16.count
        guard selected.length > 0 else {
            let insertion = MarkdownEdit(
                range: selected, replacement: replacement,
                selection: NSRange(location: selected.location + replacementLength, length: 0)
            )
            return placingInlineWhitespaceOutside(insertion, selected: selected, removals: [], insertedLength: replacementLength)
        }

        let original = source as NSString
        let selectedDisplay = self.displayRange(forSourceRange: selected)
        var removals: [NSRange] = []
        var cursor = selected.location

        // A displayed selection can straddle Markdown syntax that still belongs to surviving text.
        let replacesLineBreak = replacement.hasSuffix("\n") || replacement.hasSuffix("\r")
        let selectedText = original.substring(with: selected)
        let isSingleNewlineDelete = replacement.isEmpty && selected.length == 1 && selectedText == "\n"
        if isSingleNewlineDelete {
            // Never fuse prose onto a collapsed code fence line when backspacing an adjacent newline.
            if let closingSpan = spans.first(where: {
                $0.display.length == 0 && $0.isCodeFenceClosing && NSMaxRange($0.source) == selected.location
            }) {
                // Move caret into the end of the code body (revealing fences cleanly) instead of fusing Outro onto ```.
                return MarkdownEdit(range: NSRange(location: closingSpan.source.location, length: 0), replacement: "",
                                    selection: NSRange(location: closingSpan.source.location, length: 0))
            }
            if spans.contains(where: {
                $0.display.length == 0 && $0.isCodeFenceOpening && $0.source.location == NSMaxRange(selected)
            }) {
                return MarkdownEdit(range: NSRange(location: selected.location, length: 0), replacement: "",
                                    selection: NSRange(location: selected.location, length: 0))
            }
        }

        // Guard multi-character deletions adjacent to a collapsed fence so we never delete the separating
        // newline and fuse surviving prose onto ```lang or ```.
        var effectiveSelected = selected
        if !replacesLineBreak {
            if selectedText.hasSuffix("\n"),
               spans.contains(where: { $0.display.length == 0 && $0.isCodeFenceOpening && $0.source.location == NSMaxRange(effectiveSelected) }),
               effectiveSelected.length > 1 {
                effectiveSelected.length -= 1
            }
            if effectiveSelected.length > 1,
               original.substring(with: effectiveSelected).hasPrefix("\n"),
               spans.contains(where: { $0.display.length == 0 && $0.isCodeFenceClosing && NSMaxRange($0.source) == effectiveSelected.location }) {
                effectiveSelected.location += 1
                effectiveSelected.length -= 1
            }
        }
        cursor = effectiveSelected.location

        var breachedCodeFenceGroups = Set<Int>()
        for span in spans where span.display.length == 0 {
            let hidden = NSIntersectionRange(effectiveSelected, span.source)
            let absorbsHeading = span.startsHeading && !replacesLineBreak && span.source.location > effectiveSelected.location
            if absorbsHeading && span.source.location <= NSMaxRange(effectiveSelected) {
                removals.append(span.source)
                continue
            }
            if (span.isCodeFenceOpening || span.isCodeFenceClosing),
               hidden.length > 0 {
                // Cross-boundary selection straddling a collapsed fence: remove this fence AND its
                // partner fence so neither an unclosed opening fence nor an orphan closing ``` survives.
                if let gid = span.codeFenceGroupID {
                    breachedCodeFenceGroups.insert(gid)
                }
                if span.source.location > cursor {
                    removals.append(NSRange(location: cursor, length: span.source.location - cursor))
                }
                removals.append(span.source)
                cursor = max(cursor, NSMaxRange(span.source))
                continue
            }
            guard hidden.length > 0 else { continue }
            if hidden.location > cursor {
                removals.append(NSRange(location: cursor, length: hidden.location - cursor))
            }
            cursor = NSMaxRange(hidden)
        }
        if cursor < NSMaxRange(effectiveSelected) {
            removals.append(NSRange(location: cursor, length: NSMaxRange(effectiveSelected) - cursor))
        }
        if !breachedCodeFenceGroups.isEmpty {
            for span in spans where span.display.length == 0 {
                if let gid = span.codeFenceGroupID, breachedCodeFenceGroups.contains(gid) {
                    removals.append(span.source)
                }
            }
        }

        let insertsText = replacement.contains { !$0.isWhitespace }
        for pair in delimiters {
            let contentStart = NSMaxRange(pair.opening)
            let content = NSRange(location: contentStart, length: pair.closing.location - contentStart)
            guard selected.location <= NSMaxRange(content), NSMaxRange(selected) >= content.location else { continue }
            let visible = self.displayRange(forSourceRange: content)
            guard visible.length > 0, selectedDisplay.location <= visible.location,
                  NSMaxRange(selectedDisplay) >= NSMaxRange(visible) else { continue }
            let replacesInsideStyle = insertsText && selectedDisplay.location == visible.location
            if !replacesInsideStyle {
                if pair.opening.length > 0 { removals.append(pair.opening) }
                removals.append(pair.closing)
            }
        }

        let merged = Self.merge(removals)
        guard let first = merged.first, let last = merged.last else {
            return MarkdownEdit(range: selected, replacement: replacement,
                                selection: NSRange(location: selected.location + replacementLength, length: 0))
        }
        let patch = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        let updated = NSMutableString(string: original.substring(with: patch))
        var insertAt = effectiveSelected.location - patch.location
        for range in merged.reversed() {
            updated.deleteCharacters(in: NSRange(location: range.location - patch.location, length: range.length))
            insertAt -= max(0, min(effectiveSelected.location, NSMaxRange(range)) - range.location)
        }
        updated.insert(replacement, at: insertAt)
        let edit = MarkdownEdit(range: patch, replacement: updated as String,
                                selection: NSRange(location: patch.location + insertAt + replacementLength, length: 0))
        return placingInlineWhitespaceOutside(edit, selected: effectiveSelected, removals: merged, insertedLength: replacementLength)
    }

    private func placingInlineWhitespaceOutside(
        _ edit: MarkdownEdit,
        selected: NSRange,
        removals: [NSRange],
        insertedLength: Int
    ) -> MarkdownEdit {
        let survivingPairs = inlineDelimiters.filter { pair in
            selected.location <= pair.closing.location && NSMaxRange(selected) >= NSMaxRange(pair.opening) &&
                !removals.contains { removal in
                    NSIntersectionRange(removal, pair.opening).length > 0 ||
                        NSIntersectionRange(removal, pair.closing).length > 0
                }
        }.sorted {
            NSMaxRange($0.closing) - $0.opening.location < NSMaxRange($1.closing) - $1.opening.location
        }
        guard !survivingPairs.isEmpty else { return edit }

        let scope = survivingPairs.reduce(edit.range) { NSUnionRange($0, NSUnionRange($1.opening, $1.closing)) }
        let text = NSMutableString(string: (source as NSString).substring(with: scope))
        text.replaceCharacters(
            in: NSRange(location: edit.range.location - scope.location, length: edit.range.length),
            with: edit.replacement
        )
        var caret = edit.selection.location - scope.location
        var movedWhitespace = false

        func position(of marker: NSRange) -> Int {
            let removedBefore = removals.reduce(0) { count, removal in
                count + max(0, min(marker.location, NSMaxRange(removal)) - removal.location)
            }
            let insertedBefore = selected.location <= marker.location ? insertedLength : 0
            return marker.location - scope.location - removedBefore + insertedBefore
        }

        for pair in survivingPairs {
            let opening = position(of: pair.opening)
            let contentStart = opening + pair.opening.length
            let closing = position(of: pair.closing)
            var leadingEnd = contentStart
            while leadingEnd < closing, Self.isHorizontalWhitespace(text.character(at: leadingEnd)) {
                leadingEnd += 1
            }
            guard leadingEnd < closing else { continue }
            if leadingEnd > contentStart {
                let whitespace = text.substring(with: NSRange(location: contentStart, length: leadingEnd - contentStart))
                let marker = text.substring(with: NSRange(location: opening, length: pair.opening.length))
                text.replaceCharacters(in: NSRange(location: opening, length: leadingEnd - opening), with: whitespace + marker)
                if caret >= contentStart && caret < leadingEnd {
                    caret -= pair.opening.length
                }
                movedWhitespace = true
            }

            var trailingStart = closing
            while trailingStart > leadingEnd, Self.isHorizontalWhitespace(text.character(at: trailingStart - 1)) {
                trailingStart -= 1
            }
            if trailingStart < closing {
                let whitespace = text.substring(with: NSRange(location: trailingStart, length: closing - trailingStart))
                let marker = text.substring(with: NSRange(location: closing, length: pair.closing.length))
                let end = closing + pair.closing.length
                text.replaceCharacters(in: NSRange(location: trailingStart, length: end - trailingStart), with: marker + whitespace)
                if caret >= trailingStart && caret <= closing {
                    caret += pair.closing.length
                }
                movedWhitespace = true
            }
        }

        guard movedWhitespace else { return edit }
        return MarkdownEdit(range: scope, replacement: text as String,
                            selection: NSRange(location: scope.location + caret, length: 0))
    }

    private static func isHorizontalWhitespace(_ codeUnit: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(codeUnit) else { return false }
        return CharacterSet.whitespaces.contains(scalar)
    }

    private func sourceOffset(at offset: Int, boundary: Boundary) -> Int {
        guard !spans.isEmpty else { return offset }
        // Binary search for the first span where offset <= display.location || offset < NSMaxRange(display).
        // Because display ranges are sorted and non-overlapping, this predicate is monotonic.
        var lo = 0
        var hi = spans.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            let visible = spans[mid].display
            if offset <= visible.location || offset < NSMaxRange(visible) {
                hi = mid
            } else {
                lo = mid + 1
            }
        }
        var idx = lo
        while idx < spans.count {
            let span = spans[idx]
            let visible = span.display
            if offset < visible.location {
                return offset + (span.source.location - visible.location)
            }
            if offset == visible.location {
                let headingSuffix = boundary == .caret && span.isHeadingSuffix
                let codeFenceClosing = boundary == .caret && span.isCodeFenceClosing
                if visible.length > 0 || boundary == .end || headingSuffix || codeFenceClosing {
                    return offset + (span.source.location - visible.location)
                }
                idx += 1
                continue
            }
            if offset < NSMaxRange(visible) {
                return boundaryIn(span.source, at: offset, within: visible, boundary: boundary)
            }
            idx += 1
        }
        let last = spans[spans.count - 1]
        return offset + (NSMaxRange(last.source) - NSMaxRange(last.display))
    }

    private func displayOffset(at offset: Int, boundary: Boundary) -> Int {
        guard !spans.isEmpty else { return offset }
        // Binary search for the first span where offset < NSMaxRange(source).
        // Because source ranges are sorted, non-empty, and non-overlapping, NSMaxRange(source) is strictly increasing.
        var lo = 0
        var hi = spans.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if offset < NSMaxRange(spans[mid].source) {
                hi = mid
            } else {
                lo = mid + 1
            }
        }
        if lo == spans.count {
            let last = spans[spans.count - 1]
            return offset + (NSMaxRange(last.display) - NSMaxRange(last.source))
        }
        let span = spans[lo]
        if offset <= span.source.location {
            return offset + (span.display.location - span.source.location)
        }
        return boundaryIn(span.display, at: offset, within: span.source, boundary: boundary)
    }

    private func boundaryIn(_ destination: NSRange, at offset: Int, within origin: NSRange, boundary: Boundary) -> Int {
        switch boundary {
        case .start:
            return destination.location
        case .end:
            return NSMaxRange(destination)
        case .caret:
            let fromStart = offset - origin.location
            return fromStart < origin.length - fromStart ? destination.location : NSMaxRange(destination)
        }
    }

    private static func clamp(_ range: NSRange, to length: Int) -> NSRange {
        let start = min(length, max(0, range.location))
        return NSRange(location: start, length: max(0, min(range.length, length - start)))
    }

    private static func merge(_ ranges: [NSRange]) -> [NSRange] {
        var result: [NSRange] = []
        for range in ranges.sorted(by: { $0.location < $1.location }) {
            if let last = result.last, range.location <= NSMaxRange(last) {
                result[result.count - 1] = NSUnionRange(last, range)
            } else {
                result.append(range)
            }
        }
        return result
    }
}
