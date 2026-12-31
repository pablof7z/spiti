import Foundation

public struct SourceDifference {
    public let range: NSRange
    public let replacement: String
    private let previous: NSString

    public init(from old: String, to new: String) {
        previous = old as NSString
        let current = new as NSString
        var start = 0
        let sharedLength = min(previous.length, current.length)
        while start < sharedLength && previous.character(at: start) == current.character(at: start) {
            start += 1
        }
        if start < sharedLength {
            start = min(
                previous.rangeOfComposedCharacterSequence(at: start).location,
                current.rangeOfComposedCharacterSequence(at: start).location
            )
        }
        var suffix = 0
        while suffix < sharedLength - start,
              previous.character(at: previous.length - suffix - 1) == current.character(at: current.length - suffix - 1) {
            suffix += 1
        }
        if suffix > 0 {
            let oldStart = previous.length - suffix
            let newStart = current.length - suffix
            let trim = max(
                previous.rangeOfComposedCharacterSequence(at: oldStart).location == oldStart
                    ? 0 : NSMaxRange(previous.rangeOfComposedCharacterSequence(at: oldStart)) - oldStart,
                current.rangeOfComposedCharacterSequence(at: newStart).location == newStart
                    ? 0 : NSMaxRange(current.rangeOfComposedCharacterSequence(at: newStart)) - newStart
            )
            suffix = max(0, suffix - trim)
        }
        range = NSRange(location: start, length: previous.length - start - suffix)
        replacement = current.substring(with: NSRange(location: start, length: current.length - start - suffix))
    }

    public var isEmpty: Bool { range.length == 0 && replacement.isEmpty }
    private var delta: Int { replacement.utf16.count - range.length }

    public func rebase(_ selection: NSRange) -> NSRange? {
        if isEmpty || NSMaxRange(selection) <= range.location { return selection }
        if selection.location >= NSMaxRange(range) {
            return NSRange(location: selection.location + delta, length: selection.length)
        }
        // A remote update can insert on both sides of the caret so the
        // smallest enclosing difference looks like a replacement. Preserve an
        // interior selection if that old span survives intact at one offset.
        guard selection.location >= range.location, NSMaxRange(selection) <= NSMaxRange(range),
              range.length > 0 else { return nil }
        let original = previous.substring(with: range)
        let target = replacement as NSString
        let match = target.range(of: original, options: .literal)
        if match.location != NSNotFound,
           target.range(of: original, options: [.literal, .backwards]).location == match.location {
            return NSRange(location: selection.location + match.location, length: selection.length)
        }

        // A caret can survive several insertions inside the encompassing
        // difference. An edit or undo range must remain contiguous, so never
        // use subsequence alignment for a nonempty selection.
        guard selection.length == 0 else { return nil }
        let offset = selection.location - range.location
        let oldUnits = Array(original.utf16)
        let newUnits = Array(replacement.utf16)
        guard newUnits.count > oldUnits.count else { return nil }
        var matched = 0
        var forward = 0
        for (index, unit) in newUnits.enumerated() {
            if unit != oldUnits[matched] { continue }
            matched += 1
            if matched == offset { forward = index + 1 }
            if matched == oldUnits.count { break }
        }
        guard matched == oldUnits.count else { return nil }

        // Match from both directions. Repeated words inside an insertion can
        // lure one alignment away from the unchanged text beside the caret.
        var oldIndex = oldUnits.count - 1
        var backward = forward
        for index in newUnits.indices.reversed() where newUnits[index] == oldUnits[oldIndex] {
            if oldIndex + 1 == offset {
                backward = index + 1
                break
            }
            oldIndex -= 1
        }
        func sharedContext(at caret: Int) -> Int {
            let before = zip(oldUnits[..<offset].reversed(), newUnits[..<caret].reversed())
                .prefix(while: { $0 == $1 }).count
            let after = zip(oldUnits[offset...], newUnits[caret...])
                .prefix(while: { $0 == $1 }).count
            return before + after
        }
        let caret = backward != forward && sharedContext(at: backward) > sharedContext(at: forward)
            ? backward : forward
        return NSRange(location: range.location + caret, length: 0)
    }

    public func relocate(_ selection: NSRange) -> NSRange {
        rebase(selection) ?? NSRange(location: range.location + replacement.utf16.count, length: 0)
    }
}
