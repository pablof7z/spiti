import Foundation

struct MarkdownEditingProjection {
    struct Replacement {
        let range: NSRange
        let text: String
        var startsHeading = false
    }

    struct Delimiters {
        let opening: NSRange
        let closing: NSRange
    }

    private struct Span {
        let source: NSRange
        let display: NSRange
        let startsHeading: Bool
    }

    private enum Boundary {
        case start
        case end
        case caret
    }

    let source: String
    let displayText: String

    private let spans: [Span]
    private let delimiters: [Delimiters]
    private let sourceLength: Int
    private let displayLength: Int

    init(source: String, replacements: [Replacement] = [], delimiters: [Delimiters] = []) {
        let original = source as NSString
        var sourceOffset = 0
        var displayOffset = 0
        var text = ""
        var spans: [Span] = []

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
            spans.append(Span(source: range, display: display, startsHeading: replacement.startsHeading))
            sourceOffset = NSMaxRange(range)
            displayOffset = NSMaxRange(display)
        }
        text += original.substring(from: sourceOffset)

        self.source = source
        self.sourceLength = original.length
        self.displayText = text
        self.displayLength = displayOffset + original.length - sourceOffset
        self.spans = spans
        self.delimiters = delimiters.filter { pair in
            pair.opening.location >= 0 && pair.opening.length >= 0 &&
                pair.opening.location <= pair.closing.location &&
                pair.opening.length <= pair.closing.location - pair.opening.location &&
                pair.closing.location <= original.length && pair.closing.length > 0 &&
                pair.closing.length <= original.length - pair.closing.location
        }
    }

    func sourceRange(forDisplayRange range: NSRange) -> NSRange {
        let range = Self.clamp(range, to: displayLength)
        let lower = sourceOffset(at: range.location, boundary: range.length == 0 ? .caret : .start)
        let upper = range.length == 0 ? lower : sourceOffset(at: NSMaxRange(range), boundary: .end)
        return NSRange(location: lower, length: max(0, upper - lower))
    }

    func displayRange(forSourceRange range: NSRange) -> NSRange {
        let range = Self.clamp(range, to: sourceLength)
        let lower = displayOffset(at: range.location, boundary: range.length == 0 ? .caret : .start)
        let upper = range.length == 0 ? lower : displayOffset(at: NSMaxRange(range), boundary: .end)
        return NSRange(location: lower, length: max(0, upper - lower))
    }

    func edit(in displayRange: NSRange, replacement: String) -> MarkdownEdit {
        let selected = sourceRange(forDisplayRange: displayRange)
        let replacementLength = replacement.utf16.count
        guard selected.length > 0 else {
            return MarkdownEdit(range: selected, replacement: replacement,
                                selection: NSRange(location: selected.location + replacementLength, length: 0))
        }

        let original = source as NSString
        let selectedDisplay = self.displayRange(forSourceRange: selected)
        var removals: [NSRange] = []
        var cursor = selected.location

        // A displayed selection can straddle Markdown syntax that still belongs to surviving text.
        let replacesLineBreak = replacement.hasSuffix("\n") || replacement.hasSuffix("\r")
        for span in spans where span.display.length == 0 {
            let hidden = NSIntersectionRange(selected, span.source)
            let absorbsHeading = span.startsHeading && !replacesLineBreak && span.source.location > selected.location
            if absorbsHeading && span.source.location <= NSMaxRange(selected) {
                removals.append(span.source)
                continue
            }
            guard hidden.length > 0 else { continue }
            if hidden.location > cursor {
                removals.append(NSRange(location: cursor, length: hidden.location - cursor))
            }
            cursor = NSMaxRange(hidden)
        }
        if cursor < NSMaxRange(selected) {
            removals.append(NSRange(location: cursor, length: NSMaxRange(selected) - cursor))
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
        var insertAt = selected.location - patch.location
        for range in merged.reversed() {
            updated.deleteCharacters(in: NSRange(location: range.location - patch.location, length: range.length))
            insertAt -= max(0, min(selected.location, NSMaxRange(range)) - range.location)
        }
        updated.insert(replacement, at: insertAt)
        return MarkdownEdit(range: patch, replacement: updated as String,
                            selection: NSRange(location: patch.location + insertAt + replacementLength, length: 0))
    }

    private func sourceOffset(at offset: Int, boundary: Boundary) -> Int {
        var difference = 0
        for span in spans {
            let visible = span.display
            if offset < visible.location { break }
            if offset == visible.location {
                let headingSuffix = boundary == .caret && delimiters.contains {
                    $0.opening.length == 0 && $0.closing == span.source
                }
                if visible.length > 0 || boundary == .end || headingSuffix { break }
            }
            if offset < NSMaxRange(visible) {
                return boundaryIn(span.source, at: offset, within: visible, boundary: boundary)
            }
            difference += span.source.length - visible.length
        }
        return offset + difference
    }

    private func displayOffset(at offset: Int, boundary: Boundary) -> Int {
        var difference = 0
        for span in spans {
            if offset <= span.source.location { break }
            if offset < NSMaxRange(span.source) {
                return boundaryIn(span.display, at: offset, within: span.source, boundary: boundary)
            }
            difference += span.display.length - span.source.length
        }
        return offset + difference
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
