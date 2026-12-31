import Foundation

/// Tracks auto-inserted closing delimiter offsets in the current typing sequence so
/// `autoClosingOvertype` only skips over closers inserted by the editor (VS Code `auto` mode).
public struct DelimiterPairSessionState: Equatable {
    public private(set) var autoClosedOffsets: [Int] = []

    public init() {}

    public var isEmpty: Bool { autoClosedOffsets.isEmpty }

    public mutating func recordAutoClosed(at offset: Int) {
        autoClosedOffsets.append(offset)
    }

    public func canOvertype(at offset: Int) -> Bool {
        autoClosedOffsets.last == offset
    }

    public mutating func consumeOvertype(at offset: Int) {
        if autoClosedOffsets.last == offset {
            autoClosedOffsets.removeLast()
        }
    }

    /// Relocates tracked closer offsets after a source edit, dropping any closer that was
    /// itself deleted or overwritten by the edit.
    public mutating func adjustForEdit(range: NSRange, replacementLength: Int) {
        guard !autoClosedOffsets.isEmpty else { return }
        let delta = replacementLength - range.length
        let editEnd = NSMaxRange(range)
        var updated: [Int] = []
        updated.reserveCapacity(autoClosedOffsets.count)
        for offset in autoClosedOffsets {
            if offset < range.location {
                updated.append(offset)
            } else if offset >= editEnd {
                updated.append(offset + delta)
            }
            // Offsets strictly inside [range.location, editEnd) were overwritten and are dropped.
        }
        autoClosedOffsets = updated
    }

    public mutating func reset() {
        autoClosedOffsets.removeAll(keepingCapacity: true)
    }
}

/// Pure, deterministic state machine for power-user delimiter-pair editing:
/// - `autoSurround` on non-empty selections (preserving inner selection, plus toggle-unwrap for `` ` ``)
/// - `autoClosingPairs` on collapsed carets with word-boundary and `autoCloseBefore` guards
/// - `autoClosingOvertype` (`auto` mode)
/// - `autoClosingDelete` (empty-pair Backspace)
///
/// Returns atomic `MarkdownEdit`s so every transformation is a single undoable step.
public enum DelimiterPairEditEngine {
    public struct EditResult: Equatable {
        public let edit: MarkdownEdit
        public let autoInsertedClosingOffset: Int?
        public let consumedOvertypeOffset: Int?

        public init(
            edit: MarkdownEdit,
            autoInsertedClosingOffset: Int? = nil,
            consumedOvertypeOffset: Int? = nil
        ) {
            self.edit = edit
            self.autoInsertedClosingOffset = autoInsertedClosingOffset
            self.consumedOvertypeOffset = consumedOvertypeOffset
        }
    }

    private static let asymmetricSurroundPairs: [Character: Character] = [
        "(": ")",
        "[": "]",
        "{": "}",
        "<": ">",
    ]

    private static let autoClosePairs: [Character: Character] = [
        "(": ")",
        "[": "]",
        "{": "}",
        "\"": "\"",
        "'": "'",
        "`": "`",
    ]

    private static let overtypeClosers: Set<Character> = [")", "]", "}", "\"", "'", "`"]
    private static let symmetricQuotesAndCode: Set<Character> = ["\"", "'", "`"]
    private static let proseOnlySurroundDelimiters: Set<Character> = ["*", "_", "~"]

    /// Fast UTF-16 check used by code-block fast-edit guards for characters that can
    /// auto-close or overtype at a collapsed caret (leaves `*`, `_`, `<`, `>` on the fast path).
    public static func isAutoCloseOrOvertypeCodeUnit(_ u: UInt16) -> Bool {
        switch u {
        case 34,  // "
             39,  // '
             40,  // (
             41,  // )
             91,  // [
             93,  // ]
             96,  // `
             123, // {
             125: // }
            return true
        default:
            return false
        }
    }

    /// Handles typing a single character `char` at `selection` in `source`.
    /// Call `CodeBlockEditEngine.openingFenceTypingEdit` and `closingDelimiterEdit` before this
    /// so triple-backtick fences and closing-brace outdents take precedence.
    public static func typingEdit(
        _ char: Character,
        in source: String,
        selection: NSRange,
        state: DelimiterPairSessionState = DelimiterPairSessionState()
    ) -> EditResult? {
        let ns = source as NSString
        guard selection.location >= 0, NSMaxRange(selection) <= ns.length else { return nil }

        if selection.length > 0 {
            return surroundEdit(char, in: source, ns: ns, selection: selection)
        }

        // Collapsed caret: check overtype before auto-close so symmetric delimiters
        // (`"`, `'`, `` ` ``) skip an auto-inserted closer rather than inserting a nested pair.
        if overtypeClosers.contains(char),
           selection.location < ns.length,
           state.canOvertype(at: selection.location),
           character(in: ns, at: selection.location) == char {
            return EditResult(
                edit: MarkdownEdit(
                    range: selection,
                    replacement: "",
                    selection: NSRange(location: selection.location + 1, length: 0)
                ),
                consumedOvertypeOffset: selection.location
            )
        }

        guard let closer = autoClosePairs[char] else { return nil }
        guard shouldAutoClose(char, in: source, ns: ns, at: selection.location) else { return nil }

        let insertion = "\(char)\(closer)"
        return EditResult(
            edit: MarkdownEdit(
                range: selection,
                replacement: insertion,
                selection: NSRange(location: selection.location + 1, length: 0)
            ),
            autoInsertedClosingOffset: selection.location + 1
        )
    }

    /// Handles Backspace at a collapsed caret immediately inside an empty auto-closing pair
    /// (`(|)`, `[|]`, `{|}`, `"|"`, `'|'`, `` `|` ``), removing both delimiters atomically.
    public static func backspaceEdit(in source: String, selection: NSRange) -> MarkdownEdit? {
        let ns = source as NSString
        guard selection.length == 0,
              selection.location > 0,
              selection.location < ns.length else { return nil }

        guard let prev = character(in: ns, at: selection.location - 1),
              let expectedCloser = autoClosePairs[prev],
              let next = character(in: ns, at: selection.location),
              next == expectedCloser else { return nil }

        return MarkdownEdit(
            range: NSRange(location: selection.location - 1, length: 2),
            replacement: "",
            selection: NSRange(location: selection.location - 1, length: 0)
        )
    }

    // MARK: - Private Helpers

    private static func surroundEdit(
        _ char: Character,
        in source: String,
        ns: NSString,
        selection: NSRange
    ) -> EditResult? {
        let insideFencedCode = CodeBlockEditEngine.enclosingBlock(at: selection.location, in: source) != nil

        let closer: Character
        if let mapped = asymmetricSurroundPairs[char] {
            closer = mapped
        } else if symmetricQuotesAndCode.contains(char) {
            closer = char
        } else if !insideFencedCode, proseOnlySurroundDelimiters.contains(char) {
            closer = char
        } else {
            return nil
        }

        let selectedText = ns.substring(with: selection)

        // Toggle-unwrap for inline code (`` ` ``) in prose when the selection is already
        // bounded by single backticks on both sides and does not contain inner backticks.
        if char == "`",
           !insideFencedCode,
           !selectedText.contains("`"),
           selection.location > 0,
           NSMaxRange(selection) < ns.length,
           character(in: ns, at: selection.location - 1) == "`",
           character(in: ns, at: NSMaxRange(selection)) == "`" {
            let doubledBefore = selection.location >= 2 && character(in: ns, at: selection.location - 2) == "`"
            let doubledAfter = NSMaxRange(selection) + 1 < ns.length && character(in: ns, at: NSMaxRange(selection) + 1) == "`"
            if !doubledBefore && !doubledAfter {
                return EditResult(
                    edit: MarkdownEdit(
                        range: NSRange(location: selection.location - 1, length: selection.length + 2),
                        replacement: selectedText,
                        selection: NSRange(location: selection.location - 1, length: selection.length)
                    )
                )
            }
        }

        let wrapped = "\(char)\(selectedText)\(closer)"
        return EditResult(
            edit: MarkdownEdit(
                range: selection,
                replacement: wrapped,
                selection: NSRange(location: selection.location + 1, length: selection.length)
            )
        )
    }

    private static func shouldAutoClose(_ char: Character, in source: String, ns: NSString, at offset: Int) -> Bool {
        // autoCloseBefore: only auto-close at EOF or before whitespace / closing punctuation.
        if offset < ns.length {
            guard let next = character(in: ns, at: offset), isAutoCloseBeforeCharacter(next) else {
                return false
            }
        }

        // Never auto-close any escaped opener (`\(`, `\[`, `\{`, `\"`, `\'`, `\``).
        if offset > 0, character(in: ns, at: offset - 1) == "\\" {
            return false
        }

        // In prose, do not auto-close `(` immediately after `]` (`[label](|`) so Markdown
        // link URLs stay visible while typing instead of collapsing on the first URL character.
        if char == "(", offset > 0, character(in: ns, at: offset - 1) == "]",
           CodeBlockEditEngine.enclosingBlock(at: offset, in: source) == nil {
            return false
        }

        // Symmetric delimiters (`"`, `'`, `` ` ``) must not fire mid-word (e.g. `don't`),
        // or immediately after the same delimiter (`""` / `` `` ``).
        if symmetricQuotesAndCode.contains(char), offset > 0, let prev = character(in: ns, at: offset - 1) {
            if prev == char || isWordCharacter(prev) {
                return false
            }
        }

        return true
    }

    private static func isAutoCloseBeforeCharacter(_ char: Character) -> Bool {
        if char.isWhitespace || char.isNewline { return true }
        switch char {
        case ")", "]", "}", ",", ".", ";", ":", "!", "?", "\"", "'", "`":
            return true
        default:
            return false
        }
    }

    private static func isWordCharacter(_ char: Character) -> Bool {
        char.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) }
    }

    private static func character(in ns: NSString, at utf16Offset: Int) -> Character? {
        guard utf16Offset >= 0, utf16Offset < ns.length else { return nil }
        let u = ns.character(at: utf16Offset)
        // Only single-code-unit BMP characters can match our ASCII delimiter table.
        guard let scalar = UnicodeScalar(u) else { return nil }
        return Character(scalar)
    }
}
