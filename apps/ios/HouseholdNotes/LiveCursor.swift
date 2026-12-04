import Foundation

enum LiveCursor {
    static func project(_ range: Range<Int>, from source: String, to target: String,
                        collapseInsertedCaret: Bool = false) -> Range<Int>? {
        let old = Array(source.utf16)
        let new = Array(target.utf16)
        let oldBoundaries = boundaries(in: source)
        guard oldBoundaries.contains(range.lowerBound), oldBoundaries.contains(range.upperBound) else { return nil }
        if old == new { return range }

        let newBoundaries = boundaries(in: target)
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

    static func boundary(atOrBefore offset: Int, in text: String) -> Int {
        boundaries(in: text).last(where: { $0 <= offset }) ?? 0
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
