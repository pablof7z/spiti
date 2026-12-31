import UIKit

/// Fast O(1)-per-code-unit UTF-16 tokenizer for Mac Catalyst `UITextView`.
///
/// Replaces `UITextInputStringTokenizer` for character, word, sentence,
/// paragraph, and document queries so `UIKBRTIPartner` never triggers
/// `CoreNLP::WordTagger`, `icu::RuleBasedTokenizer::init`, or `NLLangid`
/// on every keystroke. Visual `.line` queries and private
/// `_UITextInputControllerTokenizer` selectors forward to `fallback`.
final class FastMacTextInputTokenizer: NSObject, UITextInputTokenizer {
    private weak var textInput: UITextView?
    private let fallback: UITextInputTokenizer

    init(textInput: UITextView, fallback: UITextInputTokenizer) {
        self.textInput = textInput
        self.fallback = fallback
        super.init()
    }

    static func resolve(
        for textInput: UITextView,
        fallback: @autoclosure () -> UITextInputTokenizer,
        cache: inout UITextInputTokenizer?
    ) -> UITextInputTokenizer {
        if let existing = cache { return existing }
        let created = FastMacTextInputTokenizer(textInput: textInput, fallback: fallback())
        cache = created
        return created
    }

    override func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) { return true }
        return (fallback as AnyObject).responds(to: aSelector)
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if (fallback as AnyObject).responds(to: aSelector) {
            return fallback
        }
        return super.forwardingTarget(for: aSelector)
    }

    func isPosition(
        _ position: UITextPosition,
        atBoundary granularity: UITextGranularity,
        inDirection direction: UITextDirection
    ) -> Bool {
        if granularity == .line {
            return fallback.isPosition(position, atBoundary: granularity, inDirection: direction)
        }
        guard let textInput else { return false }
        let ns = (textInput.text ?? "") as NSString
        let len = ns.length
        let offset = textInput.offset(from: textInput.beginningOfDocument, to: position)
        guard offset >= 0 && offset <= len else { return false }
        let backward = isBackward(direction)

        switch granularity {
        case .character:
            return !splitsSurrogatePair(at: offset, in: ns, len: len)
        case .document:
            return backward ? offset == 0 : offset == len
        case .paragraph:
            return backward
                ? (offset == 0 || ns.character(at: offset - 1) == 0x0A)
                : (offset == len || ns.character(at: offset) == 0x0A)
        case .word:
            if backward {
                return offset < len
                    && isWordUnit(ns.character(at: offset))
                    && (offset == 0 || !isWordUnit(ns.character(at: offset - 1)))
            }
            return offset > 0
                && isWordUnit(ns.character(at: offset - 1))
                && (offset == len || !isWordUnit(ns.character(at: offset)))
        case .sentence:
            if backward {
                return offset < len && sentenceBounds(containing: offset, in: ns, len: len)?.0 == offset
            }
            return offset > 0 && sentenceBounds(containing: offset - 1, in: ns, len: len)?.1 == offset
        case .line:
            return fallback.isPosition(position, atBoundary: granularity, inDirection: direction)
        @unknown default:
            return fallback.isPosition(position, atBoundary: granularity, inDirection: direction)
        }
    }

    func isPosition(
        _ position: UITextPosition,
        withinTextUnit granularity: UITextGranularity,
        inDirection direction: UITextDirection
    ) -> Bool {
        if granularity == .line {
            return fallback.isPosition(position, withinTextUnit: granularity, inDirection: direction)
        }
        guard let textInput else { return false }
        let ns = (textInput.text ?? "") as NSString
        let len = ns.length
        let offset = textInput.offset(from: textInput.beginningOfDocument, to: position)
        guard offset >= 0 && offset <= len else { return false }
        let backward = isBackward(direction)

        switch granularity {
        case .character:
            return backward ? offset > 0 : offset < len
        case .document:
            return len > 0 && (backward ? offset > 0 : offset < len)
        case .paragraph:
            return backward
                ? (offset > 0 && ns.character(at: offset - 1) != 0x0A)
                : (offset < len && ns.character(at: offset) != 0x0A)
        case .word:
            return backward
                ? (offset > 0 && isWordUnit(ns.character(at: offset - 1)))
                : (offset < len && isWordUnit(ns.character(at: offset)))
        case .sentence:
            let probe = backward ? offset - 1 : offset
            return probe >= 0 && probe < len && sentenceBounds(containing: probe, in: ns, len: len) != nil
        case .line:
            return fallback.isPosition(position, withinTextUnit: granularity, inDirection: direction)
        @unknown default:
            return fallback.isPosition(position, withinTextUnit: granularity, inDirection: direction)
        }
    }

    func position(
        from position: UITextPosition,
        toBoundary granularity: UITextGranularity,
        inDirection direction: UITextDirection
    ) -> UITextPosition? {
        if granularity == .line {
            return fallback.position(from: position, toBoundary: granularity, inDirection: direction)
        }
        guard let textInput else { return nil }
        let ns = (textInput.text ?? "") as NSString
        let len = ns.length
        let offset = textInput.offset(from: textInput.beginningOfDocument, to: position)
        guard offset >= 0 && offset <= len else { return nil }
        let backward = isBackward(direction)

        let target: Int?
        switch granularity {
        case .document:
            target = backward ? 0 : len
        case .character:
            if backward {
                target = offset > 0 ? stepBackward(from: offset, in: ns) : nil
            } else {
                target = offset < len ? stepForward(from: offset, in: ns, len: len) : nil
            }
        case .word:
            if backward {
                if offset == 0 {
                    target = nil
                } else {
                    var i = offset
                    while i > 0 && !isWordUnit(ns.character(at: i - 1)) { i -= 1 }
                    while i > 0 && isWordUnit(ns.character(at: i - 1)) { i -= 1 }
                    target = i
                }
            } else {
                if offset == len {
                    target = nil
                } else {
                    var i = offset
                    while i < len && !isWordUnit(ns.character(at: i)) { i += 1 }
                    while i < len && isWordUnit(ns.character(at: i)) { i += 1 }
                    target = i
                }
            }
        case .paragraph:
            if backward {
                if offset == 0 {
                    target = nil
                } else {
                    var i = offset
                    if ns.character(at: i - 1) == 0x0A { i -= 1 }
                    while i > 0 && ns.character(at: i - 1) != 0x0A { i -= 1 }
                    target = i
                }
            } else {
                if offset == len {
                    target = nil
                } else {
                    var i = offset
                    if ns.character(at: i) == 0x0A { i += 1 }
                    while i < len && ns.character(at: i) != 0x0A { i += 1 }
                    target = i
                }
            }
        case .sentence:
            if backward {
                if offset == 0 {
                    target = nil
                } else {
                    var i = offset
                    while i > 0 && isWhitespace(ns.character(at: i - 1)) { i -= 1 }
                    if i == 0 {
                        target = 0
                    } else if let bounds = sentenceBounds(containing: i - 1, in: ns, len: len) {
                        target = bounds.0
                    } else {
                        target = 0
                    }
                }
            } else {
                if offset == len {
                    target = nil
                } else {
                    var i = offset
                    while i < len && isWhitespace(ns.character(at: i)) { i += 1 }
                    if i == len {
                        target = len
                    } else if let bounds = sentenceBounds(containing: i, in: ns, len: len) {
                        target = bounds.1
                    } else {
                        target = len
                    }
                }
            }
        case .line:
            return fallback.position(from: position, toBoundary: granularity, inDirection: direction)
        @unknown default:
            return fallback.position(from: position, toBoundary: granularity, inDirection: direction)
        }

        return target.flatMap { textInput.position(from: textInput.beginningOfDocument, offset: $0) }
    }

    func rangeEnclosingPosition(
        _ position: UITextPosition,
        with granularity: UITextGranularity,
        inDirection direction: UITextDirection
    ) -> UITextRange? {
        if granularity == .line {
            return fallback.rangeEnclosingPosition(position, with: granularity, inDirection: direction)
        }
        guard let textInput else { return nil }
        let ns = (textInput.text ?? "") as NSString
        let len = ns.length
        guard len > 0 else { return nil }
        let offset = textInput.offset(from: textInput.beginningOfDocument, to: position)
        guard offset >= 0 && offset <= len else { return nil }
        let backward = isBackward(direction)

        switch granularity {
        case .document:
            return textRange(in: textInput, start: 0, end: len)
        case .character:
            if backward {
                guard offset > 0 else { return nil }
                let start = stepBackward(from: offset, in: ns)
                let end = stepForward(from: start, in: ns, len: len)
                return textRange(in: textInput, start: start, end: end)
            }
            guard offset < len else { return nil }
            let start = splitsSurrogatePair(at: offset, in: ns, len: len) ? offset - 1 : offset
            let end = stepForward(from: start, in: ns, len: len)
            return textRange(in: textInput, start: start, end: end)
        case .word:
            let probe = backward ? offset - 1 : offset
            guard probe >= 0 && probe < len && isWordUnit(ns.character(at: probe)) else { return nil }
            var start = probe
            while start > 0 && isWordUnit(ns.character(at: start - 1)) { start -= 1 }
            var end = probe + 1
            while end < len && isWordUnit(ns.character(at: end)) { end += 1 }
            return textRange(in: textInput, start: start, end: end)
        case .paragraph:
            let probe = backward ? offset - 1 : offset
            guard probe >= 0 && probe < len && ns.character(at: probe) != 0x0A else { return nil }
            var start = probe
            while start > 0 && ns.character(at: start - 1) != 0x0A { start -= 1 }
            var end = probe + 1
            while end < len && ns.character(at: end) != 0x0A { end += 1 }
            return textRange(in: textInput, start: start, end: end)
        case .sentence:
            let probe = backward ? offset - 1 : offset
            guard probe >= 0 && probe < len,
                  let (start, end) = sentenceBounds(containing: probe, in: ns, len: len) else {
                return nil
            }
            return textRange(in: textInput, start: start, end: end)
        case .line:
            return fallback.rangeEnclosingPosition(position, with: granularity, inDirection: direction)
        @unknown default:
            return fallback.rangeEnclosingPosition(position, with: granularity, inDirection: direction)
        }
    }

    // MARK: - Fast UTF-16 Helpers

    private func isBackward(_ direction: UITextDirection) -> Bool {
        direction == UITextDirection.storage(.backward)
            || direction == UITextDirection.layout(.left)
            || direction == UITextDirection.layout(.up)
    }

    private func textRange(in textInput: UITextView, start: Int, end: Int) -> UITextRange? {
        guard let startPos = textInput.position(from: textInput.beginningOfDocument, offset: start),
              let endPos = textInput.position(from: textInput.beginningOfDocument, offset: end) else {
            return nil
        }
        return textInput.textRange(from: startPos, to: endPos)
    }

    private func isHighSurrogate(_ unit: unichar) -> Bool {
        unit >= 0xD800 && unit <= 0xDBFF
    }

    private func isLowSurrogate(_ unit: unichar) -> Bool {
        unit >= 0xDC00 && unit <= 0xDFFF
    }

    private func splitsSurrogatePair(at offset: Int, in ns: NSString, len: Int) -> Bool {
        offset > 0 && offset < len
            && isLowSurrogate(ns.character(at: offset))
            && isHighSurrogate(ns.character(at: offset - 1))
    }

    private func stepForward(from offset: Int, in ns: NSString, len: Int) -> Int {
        guard offset < len else { return len }
        if isHighSurrogate(ns.character(at: offset)),
           offset + 1 < len,
           isLowSurrogate(ns.character(at: offset + 1)) {
            return offset + 2
        }
        return offset + 1
    }

    private func stepBackward(from offset: Int, in ns: NSString) -> Int {
        guard offset > 0 else { return 0 }
        if isLowSurrogate(ns.character(at: offset - 1)),
           offset >= 2,
           isHighSurrogate(ns.character(at: offset - 2)) {
            return offset - 2
        }
        return offset - 1
    }

    private func isWordUnit(_ unit: unichar) -> Bool {
        if unit < 0x80 {
            return (unit >= 0x30 && unit <= 0x39)
                || (unit >= 0x41 && unit <= 0x5A)
                || (unit >= 0x61 && unit <= 0x7A)
                || unit == 0x5F
        }
        if isHighSurrogate(unit) || isLowSurrogate(unit) {
            return false
        }
        guard let scalar = UnicodeScalar(unit) else { return false }
        return CharacterSet.alphanumerics.contains(scalar)
    }

    private func isHorizontalWhitespace(_ unit: unichar) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0xA0
    }

    private func isWhitespace(_ unit: unichar) -> Bool {
        unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D || unit == 0x0B || unit == 0x0C || unit == 0xA0
    }

    private func isSentenceTerminal(_ unit: unichar) -> Bool {
        unit == 0x2E || unit == 0x21 || unit == 0x3F
    }

    private func sentenceBounds(containing index: Int, in ns: NSString, len: Int) -> (Int, Int)? {
        guard index >= 0 && index < len, ns.character(at: index) != 0x0A else { return nil }

        var i = index
        while i > 0 {
            let prev = ns.character(at: i - 1)
            if prev == 0x0A { break }
            if isSentenceTerminal(prev) && i < len && isWhitespace(ns.character(at: i)) {
                break
            }
            i -= 1
        }
        var start = i
        while start < len && isHorizontalWhitespace(ns.character(at: start)) {
            start += 1
        }
        guard index >= start else { return nil }

        var end = index
        while end < len {
            let unit = ns.character(at: end)
            if unit == 0x0A { break }
            if isSentenceTerminal(unit) {
                var afterTerm = end + 1
                while afterTerm < len && isSentenceTerminal(ns.character(at: afterTerm)) {
                    afterTerm += 1
                }
                if afterTerm == len || isWhitespace(ns.character(at: afterTerm)) {
                    end = afterTerm
                    break
                }
                end = afterTerm
                continue
            }
            end += 1
        }
        guard start < end && index < end else { return nil }
        return (start, end)
    }
}
