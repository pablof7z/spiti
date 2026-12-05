import Foundation

enum LiveCursor {
    static func project(_ range: Range<Int>, from source: String, to target: String,
                        collapseInsertedCaret: Bool = false) -> Range<Int>? {
        let old = Array(source.utf16)
        let new = Array(target.utf16)
        let oldBoundaries = boundaries(in: source)
        guard oldBoundaries.contains(range.lowerBound), oldBoundaries.contains(range.upperBound) else { return nil }
        if old == new { return range }

        let edges = commonEdges(old, new, oldBoundaries, boundaries(in: target))
        let prefix = edges.prefix
        let suffix = edges.suffix
        let oldEnd = old.count - suffix
        let newEnd = new.count - suffix
        guard prefix + suffix <= min(old.count, new.count) else { return nil }

        if range.upperBound <= prefix && range.lowerBound < prefix { return range }
        if range.lowerBound >= oldEnd && range.upperBound > oldEnd {
            let shift = new.count - old.count
            return (range.lowerBound + shift)..<(range.upperBound + shift)
        }
        if collapseInsertedCaret, range.isEmpty, prefix == newEnd, (prefix...oldEnd).contains(range.lowerBound) {
            return prefix..<prefix
        }
        return nil
    }

    static func visibleRange(_ range: LiveRange, revision: Int?, shared: String, displayed: String) -> Range<Int>? {
        guard range.revision == revision, range.start >= 0, range.end >= range.start else { return nil }
        return project(range.start..<range.end, from: shared, to: displayed)
    }

    static func visibleBodyRange(_ range: LiveRange, revision: Int?, shared: NoteDocument,
                                 displayed: NoteDocument) -> Range<Int>? {
        guard range.revision == revision, range.start >= 0, range.end >= range.start,
              let bodyRange = bodyRange(range.start..<range.end, in: shared) else { return nil }
        return project(bodyRange, from: shared.body, to: displayed.body)
    }

    static func sharedDocumentRange(_ range: Range<Int>, displayedBody: String,
                                    shared: NoteDocument) -> Range<Int>? {
        guard let projected = project(range, from: displayedBody, to: shared.body,
                                      collapseInsertedCaret: true) else { return nil }
        let offset = shared.bodyOffset
        return (projected.lowerBound + offset)..<(projected.upperBound + offset)
    }

    static func visibleBodyHighlights(_ highlights: [AuthoredRange], shared: NoteDocument,
                                      displayed: NoteDocument) -> [AuthoredRange] {
        let bodyHighlights = highlights.compactMap { highlight -> AuthoredRange? in
            guard let range = bodyRange(highlight.range, in: shared), !range.isEmpty else { return nil }
            return AuthoredRange(author: highlight.author, range: range)
        }
        return projectHighlights(bodyHighlights, from: shared.body, to: displayed.body)
    }

    private static func bodyRange(_ range: Range<Int>, in document: NoteDocument) -> Range<Int>? {
        let offset = document.bodyOffset
        guard range.upperBound >= offset,
              range.upperBound - offset <= document.body.utf16.count else { return nil }
        return (max(range.lowerBound, offset) - offset)..<(range.upperBound - offset)
    }

    static func boundary(atOrBefore offset: Int, in text: String) -> Int {
        boundaries(in: text).last(where: { $0 <= offset }) ?? 0
    }

    static func projectHighlights(_ highlights: [AuthoredRange], from source: String, to target: String) -> [AuthoredRange] {
        guard !highlights.isEmpty else { return [] }
        let old = Array(source.utf16)
        let new = Array(target.utf16)
        if old == new { return highlights }
        let edges = commonEdges(old, new, boundaries(in: source), boundaries(in: target))
        let shortest = min(old.count, new.count)
        // Keep only the independently aligned parts when an edit has several possible positions.
        let prefix = min(edges.prefix, shortest - edges.suffix)
        let suffixStart = old.count - min(edges.suffix, shortest - edges.prefix)
        let delta = new.count - old.count
        return highlights.flatMap { highlight -> [AuthoredRange] in
            var visible: [AuthoredRange] = []
            let leftEnd = min(highlight.range.upperBound, prefix)
            if highlight.range.lowerBound < leftEnd {
                visible.append(AuthoredRange(author: highlight.author, range: highlight.range.lowerBound..<leftEnd))
            }
            let rightStart = max(highlight.range.lowerBound, suffixStart)
            if rightStart < highlight.range.upperBound {
                visible.append(AuthoredRange(author: highlight.author,
                    range: (rightStart + delta)..<(highlight.range.upperBound + delta)))
            }
            return visible
        }
    }

    private static func commonEdges(_ old: [UInt16], _ new: [UInt16], _ oldBoundaries: [Int],
                                    _ newBoundaries: [Int]) -> (prefix: Int, suffix: Int) {
        var prefix = 0
        for (oldEnd, newEnd) in zip(oldBoundaries.dropFirst(), newBoundaries.dropFirst()) {
            guard old[prefix..<oldEnd].elementsEqual(new[prefix..<newEnd]) else { break }
            prefix = oldEnd
        }
        var suffix = 0
        var oldEnd = old.count
        var newEnd = new.count
        for (oldStart, newStart) in zip(oldBoundaries.dropLast().reversed(), newBoundaries.dropLast().reversed()) {
            guard old[oldStart..<oldEnd].elementsEqual(new[newStart..<newEnd]) else { break }
            suffix += oldEnd - oldStart
            oldEnd = oldStart
            newEnd = newStart
        }
        return (prefix, suffix)
    }

    private static func boundaries(in text: String) -> [Int] {
        var offset = 0
        var result = [0]
        for character in text {
            offset += String(character).utf16.count
            result.append(offset)
        }
        return result
    }
}
