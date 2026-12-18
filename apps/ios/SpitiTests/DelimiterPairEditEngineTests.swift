import XCTest
@testable import Spiti

final class DelimiterPairEditEngineTests: XCTestCase {
    private func apply(_ edit: MarkdownEdit, to source: String) -> String {
        (source as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
    }

    func testAutoSurroundBracketsQuotesAndBacktick() throws {
        let source = "hello world"
        let sel = NSRange(location: 6, length: 5) // "world"

        let cases: [(Character, String)] = [
            ("`", "hello `world`"),
            ("\"", "hello \"world\""),
            ("'", "hello 'world'"),
            ("(", "hello (world)"),
            ("[", "hello [world]"),
            ("{", "hello {world}"),
            ("<", "hello <world>"),
            ("*", "hello *world*"),
            ("_", "hello _world_"),
            ("~", "hello ~world~"),
        ]

        for (ch, expected) in cases {
            let res = try XCTUnwrap(DelimiterPairEditEngine.typingEdit(ch, in: source, selection: sel))
            XCTAssertEqual(apply(res.edit, to: source), expected, "Failed for \(ch)")
            // Inner text stays selected so wraps can be stacked.
            XCTAssertEqual(res.edit.selection, NSRange(location: 7, length: 5), "Selection mismatch for \(ch)")
        }
    }

    func testStackedSurroundAndMarkdownBoldTilde() throws {
        // Select "foo", type * -> *foo*, type * again -> **foo**
        let s0 = "foo"
        let r1 = try XCTUnwrap(DelimiterPairEditEngine.typingEdit("*", in: s0, selection: NSRange(location: 0, length: 3)))
        let s1 = apply(r1.edit, to: s0)
        XCTAssertEqual(s1, "*foo*")
        XCTAssertEqual(r1.edit.selection, NSRange(location: 1, length: 3))

        let r2 = try XCTUnwrap(DelimiterPairEditEngine.typingEdit("*", in: s1, selection: r1.edit.selection))
        let s2 = apply(r2.edit, to: s1)
        XCTAssertEqual(s2, "**foo**")
        XCTAssertEqual(r2.edit.selection, NSRange(location: 2, length: 3))
    }

    func testBacktickToggleUnwrapInProse() throws {
        let s0 = "run `git status` now"
        let sel = NSRange(location: 5, length: 10) // "git status" inside backticks
        let res = try XCTUnwrap(DelimiterPairEditEngine.typingEdit("`", in: s0, selection: sel))
        XCTAssertEqual(apply(res.edit, to: s0), "run git status now")
        XCTAssertEqual(res.edit.selection, NSRange(location: 4, length: 10))
    }

    func testProseOnlySurroundDelimitersDisabledInsideFencedCodeBlock() throws {
        let code = "```swift\nlet x = foo\n```"
        let sel = NSRange(location: 17, length: 3) // "foo"

        // Markdown formatting chars should NOT surround inside fenced code blocks.
        XCTAssertNil(DelimiterPairEditEngine.typingEdit("*", in: code, selection: sel))
        XCTAssertNil(DelimiterPairEditEngine.typingEdit("_", in: code, selection: sel))
        XCTAssertNil(DelimiterPairEditEngine.typingEdit("~", in: code, selection: sel))

        // Standard code brackets/quotes still surround inside fenced code blocks.
        let rParen = try XCTUnwrap(DelimiterPairEditEngine.typingEdit("(", in: code, selection: sel))
        XCTAssertEqual(apply(rParen.edit, to: code), "```swift\nlet x = (foo)\n```")
        let rQuote = try XCTUnwrap(DelimiterPairEditEngine.typingEdit("\"", in: code, selection: sel))
        XCTAssertEqual(apply(rQuote.edit, to: code), "```swift\nlet x = \"foo\"\n```")
    }

    func testAutoClosingPairsAndGuards() throws {
        // Basic auto-close at EOF and before whitespace/closing bracket
        let r1 = try XCTUnwrap(DelimiterPairEditEngine.typingEdit("(", in: "call", selection: NSRange(location: 4, length: 0)))
        XCTAssertEqual(apply(r1.edit, to: "call"), "call()")
        XCTAssertEqual(r1.edit.selection, NSRange(location: 5, length: 0))
        XCTAssertEqual(r1.autoInsertedClosingOffset, 5)

        // Never auto-close before a word character (`|foo`)
        XCTAssertNil(DelimiterPairEditEngine.typingEdit("(", in: "foo", selection: NSRange(location: 0, length: 0)))
        XCTAssertNil(DelimiterPairEditEngine.typingEdit("\"", in: "foo", selection: NSRange(location: 0, length: 0)))

        // Never auto-close apostrophe mid-word (`don|` + `'`)
        XCTAssertNil(DelimiterPairEditEngine.typingEdit("'", in: "don", selection: NSRange(location: 3, length: 0)))

        // Never auto-close escaped quote (`\"`)
        XCTAssertNil(DelimiterPairEditEngine.typingEdit("\"", in: "\\", selection: NSRange(location: 1, length: 0)))

        // Never auto-close `<`, `*`, `_`, `~` at collapsed caret
        XCTAssertNil(DelimiterPairEditEngine.typingEdit("<", in: "a ", selection: NSRange(location: 2, length: 0)))
        XCTAssertNil(DelimiterPairEditEngine.typingEdit("*", in: "", selection: NSRange(location: 0, length: 0)))
        XCTAssertNil(DelimiterPairEditEngine.typingEdit("_", in: "foo", selection: NSRange(location: 3, length: 0)))
        XCTAssertNil(DelimiterPairEditEngine.typingEdit("~", in: "", selection: NSRange(location: 0, length: 0)))
    }

    func testAutoClosingOvertypeInAutoModeAndNestedAdjustments() throws {
        var state = DelimiterPairSessionState()
        var doc = ""
        var caret = 0

        // Type `(` -> `(|)`
        let r1 = try XCTUnwrap(DelimiterPairEditEngine.typingEdit("(", in: doc, selection: NSRange(location: caret, length: 0), state: state))
        doc = apply(r1.edit, to: doc)
        caret = r1.edit.selection.location
        if let closeOffset = r1.autoInsertedClosingOffset { state.recordAutoClosed(at: closeOffset) }
        XCTAssertEqual(doc, "()")
        XCTAssertEqual(caret, 1)

        // Type `"` inside `(|)` -> `("|")`
        let r2 = try XCTUnwrap(DelimiterPairEditEngine.typingEdit("\"", in: doc, selection: NSRange(location: caret, length: 0), state: state))
        state.adjustForEdit(range: r2.edit.range, replacementLength: r2.edit.replacement.utf16.count)
        doc = apply(r2.edit, to: doc)
        caret = r2.edit.selection.location
        if let closeOffset = r2.autoInsertedClosingOffset { state.recordAutoClosed(at: closeOffset) }
        XCTAssertEqual(doc, "(\"\")")
        XCTAssertEqual(caret, 2)

        // Simulate plain fast-edit typing "hi" at offset 2
        doc = (doc as NSString).replacingCharacters(in: NSRange(location: 2, length: 0), with: "hi")
        state.adjustForEdit(range: NSRange(location: 2, length: 0), replacementLength: 2)
        caret = 4
        XCTAssertEqual(doc, "(\"hi\")")

        // Type `"` -> overtypes to `("hi"|)`
        let r3 = try XCTUnwrap(DelimiterPairEditEngine.typingEdit("\"", in: doc, selection: NSRange(location: caret, length: 0), state: state))
        XCTAssertEqual(r3.edit.replacement, "")
        XCTAssertEqual(r3.consumedOvertypeOffset, 4)
        state.consumeOvertype(at: 4)
        caret = r3.edit.selection.location
        XCTAssertEqual(caret, 5)

        // Type `)` -> overtypes to `("hi")|`
        let r4 = try XCTUnwrap(DelimiterPairEditEngine.typingEdit(")", in: doc, selection: NSRange(location: caret, length: 0), state: state))
        XCTAssertEqual(r4.edit.replacement, "")
        XCTAssertEqual(r4.consumedOvertypeOffset, 5)
        state.consumeOvertype(at: 5)
        caret = r4.edit.selection.location
        XCTAssertEqual(caret, 6)
        XCTAssertTrue(state.isEmpty)

        // Pre-existing closer NOT in state does NOT overtype
        XCTAssertNil(DelimiterPairEditEngine.typingEdit(")", in: "(a)", selection: NSRange(location: 2, length: 0), state: DelimiterPairSessionState()))
    }

    func testTripleBacktickFenceCoordinatesWithInlineBacktickAutoClose() throws {
        var state = DelimiterPairSessionState()
        var doc = ""
        var caret = 0

        // 1st backtick: openingFenceTypingEdit returns nil; DelimiterPairEditEngine auto-closes to `` `|` ``
        XCTAssertNil(CodeBlockEditEngine.openingFenceTypingEdit("`", in: doc, selection: NSRange(location: caret, length: 0)))
        let r1 = try XCTUnwrap(DelimiterPairEditEngine.typingEdit("`", in: doc, selection: NSRange(location: caret, length: 0), state: state))
        doc = apply(r1.edit, to: doc)
        caret = r1.edit.selection.location
        if let closeOffset = r1.autoInsertedClosingOffset { state.recordAutoClosed(at: closeOffset) }
        XCTAssertEqual(doc, "``")
        XCTAssertEqual(caret, 1)

        // 2nd backtick: overtypes auto-inserted closer -> `` ``| ``
        XCTAssertNil(CodeBlockEditEngine.openingFenceTypingEdit("`", in: doc, selection: NSRange(location: caret, length: 0)))
        let r2 = try XCTUnwrap(DelimiterPairEditEngine.typingEdit("`", in: doc, selection: NSRange(location: caret, length: 0), state: state))
        XCTAssertEqual(r2.edit.replacement, "")
        state.consumeOvertype(at: r2.consumedOvertypeOffset!)
        caret = r2.edit.selection.location
        XCTAssertEqual(doc, "``")
        XCTAssertEqual(caret, 2)

        // 3rd backtick: CodeBlockEditEngine.openingFenceTypingEdit takes precedence and opens a fenced block
        let fence = try XCTUnwrap(CodeBlockEditEngine.openingFenceTypingEdit("`", in: doc, selection: NSRange(location: caret, length: 0)))
        doc = apply(fence, to: doc)
        XCTAssertEqual(doc, "```\n```")
        XCTAssertEqual(fence.selection, NSRange(location: 3, length: 0))
    }

    func testAutoClosingDeleteRemovesEmptyPairsAtomically() throws {
        let pairs = ["()", "[]", "{}", "\"\"", "''", "``"]
        for pair in pairs {
            let edit = try XCTUnwrap(DelimiterPairEditEngine.backspaceEdit(in: pair, selection: NSRange(location: 1, length: 0)))
            XCTAssertEqual(apply(edit, to: pair), "")
            XCTAssertEqual(edit.selection, NSRange(location: 0, length: 0))
        }

        // Non-empty pair does not trigger pair backspace
        XCTAssertNil(DelimiterPairEditEngine.backspaceEdit(in: "(a)", selection: NSRange(location: 2, length: 0)))
        // Mismatched characters do not trigger
        XCTAssertNil(DelimiterPairEditEngine.backspaceEdit(in: "(]", selection: NSRange(location: 1, length: 0)))
    }
}
