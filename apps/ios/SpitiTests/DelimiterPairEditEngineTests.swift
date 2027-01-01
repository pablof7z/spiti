import SwiftUI
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import UIKit
import XCTest
@testable import Spiti
@testable import SpitiCore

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

    func testEscapedAsymmetricBracketsDoNotAutoClose() {
        XCTAssertNil(DelimiterPairEditEngine.typingEdit("(", in: "\\", selection: NSRange(location: 1, length: 0)))
        XCTAssertNil(DelimiterPairEditEngine.typingEdit("[", in: "\\", selection: NSRange(location: 1, length: 0)))
        XCTAssertNil(DelimiterPairEditEngine.typingEdit("{", in: "\\", selection: NSRange(location: 1, length: 0)))
        // Prose Markdown link `[label](` must not auto-close `(` prematurely.
        XCTAssertNil(DelimiterPairEditEngine.typingEdit("(", in: "[doc]", selection: NSRange(location: 5, length: 0)))
        // Inside fenced code blocks, `arr[0](` still auto-closes `(`.
        XCTAssertNotNil(DelimiterPairEditEngine.typingEdit("(", in: "```swift\narr[0]\n```", selection: NSRange(location: 15, length: 0)))
    }

    func testBacktickSurroundAcrossMultipleCodeSpansDoesNotCorruptInnerBackticks() throws {
        let source = "run `a` `b` now"
        let sel = NSRange(location: 5, length: 5) // "a` `b"
        let res = try XCTUnwrap(DelimiterPairEditEngine.typingEdit("`", in: source, selection: sel))
        XCTAssertNotEqual(apply(res.edit, to: source), "run a` `b now")
    }

    // MARK: - Live SegmentedProseTextView Integration Regressions

    private final class DocHolder: ObservableObject {
        @Published var markdown: String
        init(_ markdown: String) { self.markdown = markdown }
    }

    private struct ProseHost: View {
        @ObservedObject var doc: DocHolder
        var onSpawnChecklist: (String, String, String) -> Void = { _, _, _ in }

        var body: some View {
            SegmentedProseTextView(
                markdown: $doc.markdown,
                actionTrigger: .constant(.none),
                isEditable: true,
                accentUIColor: .systemBlue,
                requestFocusToken: 0,
                workspaceRevisionTick: 0,
                resolveLinkPresentation: { _ in nil },
                onFocusChanged: { _ in },
                onActiveStateChanged: { _ in },
                onOpenLink: { _ in },
                onOpenTag: { _ in },
                onPromoteLine: { _ in nil },
                onSpawnChecklist: onSpawnChecklist,
                onAttach: { _ in },
                onInsertAttachments: { _, _, _ in },
                onBackspaceAtStart: { false }
            )
        }
    }

    @MainActor
    private func withLiveEditor(
        markdown: String,
        onSpawnChecklist: @escaping (String, String, String) -> Void = { _, _, _ in },
        _ body: (UITextView, DocHolder) throws -> Void
    ) throws {
        let doc = DocHolder(markdown)
        let host = UIHostingController(rootView: ProseHost(doc: doc, onSpawnChecklist: onSpawnChecklist))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previousWindow?.makeKey()
        }
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        func findTV(in view: UIView) -> UITextView? {
            if let tv = view as? UITextView { return tv }
            for sub in view.subviews {
                if let tv = findTV(in: sub) { return tv }
            }
            return nil
        }
        let editor = try XCTUnwrap(findTV(in: host.view))
        XCTAssertTrue(editor.becomeFirstResponder())
        defer { editor.resignFirstResponder() }
        try body(editor, doc)
    }

    @MainActor
    private func typeKey(_ ch: String, into editor: UITextView) {
        let range = editor.selectedRange
        if editor.delegate?.textView?(editor, shouldChangeTextIn: range, replacementText: ch) ?? true {
            editor.insertText(ch)
        }
    }

    @MainActor
    func testLiveOvertypeAfterTypingInsidePairsInProseAndCodeBlock() throws {
        for (open, close) in [("(", ")"), ("[", "]"), ("{", "}"), ("\"", "\""), ("'", "'")] {
            try withLiveEditor(markdown: "") { editor, doc in
                typeKey(open, into: editor)
                typeKey("h", into: editor)
                typeKey("i", into: editor)
                typeKey(close, into: editor)
                XCTAssertEqual(doc.markdown, "\(open)hi\(close)", "Overtype failed for \(open)\(close)")
            }
        }

        try withLiveEditor(markdown: "```swift\n\n```") { editor, doc in
            let bodyOffset = (editor.text as NSString).range(of: "\n\n").location + 1
            editor.selectedRange = NSRange(location: bodyOffset, length: 0)
            editor.delegate?.textViewDidChangeSelection?(editor)
            typeKey("(", into: editor)
            typeKey("a", into: editor)
            typeKey("*", into: editor)
            typeKey("b", into: editor)
            typeKey(")", into: editor)
            XCTAssertEqual(doc.markdown, "```swift\n(a*b)\n```")
        }
    }

    @MainActor
    func testLiveInlineCodeBacktickOvertypeAndNestedParenStayInsideCodeSpan() throws {
        try withLiveEditor(markdown: "run ") { editor, doc in
            editor.selectedRange = NSRange(location: 4, length: 0)
            editor.delegate?.textViewDidChangeSelection?(editor)
            typeKey("`", into: editor)
            typeKey("f", into: editor)
            typeKey("(", into: editor)
            typeKey(")", into: editor)
            typeKey("`", into: editor)
            XCTAssertEqual(doc.markdown, "run `f()`")
            XCTAssertEqual(editor.text, "run f()")
        }
    }

    @MainActor
    func testLiveMidWordApostropheInsideBoldStaysInsideBold() throws {
        try withLiveEditor(markdown: "**don**") { editor, doc in
            editor.selectedRange = NSRange(location: 2, length: 0) // after "do"
            editor.delegate?.textViewDidChangeSelection?(editor)
            typeKey("'", into: editor)
            XCTAssertEqual(doc.markdown, "**do'n**")
        }

        try withLiveEditor(markdown: "") { editor, doc in
            for ch in "**do" {
                typeKey(String(ch), into: editor)
            }
            // Close bold, then place caret inside at end of "do" by typing inside **do**
            typeKey("*", into: editor)
            typeKey("*", into: editor)
            XCTAssertEqual(doc.markdown, "**do**")
            // Select inside "do" (between 'd' and 'o'), type 'o', 'n', "'", 't' -> stays inside bold without auto-closing ''
            editor.selectedRange = NSRange(location: 1, length: 0)
            editor.delegate?.textViewDidChangeSelection?(editor)
            typeKey("'", into: editor)
            XCTAssertEqual(doc.markdown, "**d'o**")
        }
    }

    @MainActor
    func testLiveChecklistShorthandBracketsSpawnsChecklist() throws {
        var spawned: [String] = []
        try withLiveEditor(markdown: "", onSpawnChecklist: { _, title, _ in
            spawned.append(title)
        }) { editor, _ in
            typeKey("[", into: editor)
            XCTAssertEqual(spawned.count, 0, "Opening '[' alone must not spawn checklist")
            typeKey("]", into: editor)
            XCTAssertEqual(spawned, [""], "Closing ']' on empty '[]' must spawn checklist")
        }
    }

    @MainActor
    func testLiveForwardDeleteAndSelectedOpenerDeletePreserveCloser() throws {
        try withLiveEditor(markdown: "()") { editor, doc in
            // Forward Delete from offset 0 (`|()`) deletes range (0, 1) while selectedRange is (0, 0).
            editor.selectedRange = NSRange(location: 0, length: 0)
            editor.delegate?.textViewDidChangeSelection?(editor)
            let allow = editor.delegate?.textView?(editor, shouldChangeTextIn: NSRange(location: 0, length: 1), replacementText: "") ?? true
            if allow {
                editor.textStorage.replaceCharacters(in: NSRange(location: 0, length: 1), with: "")
                editor.delegate?.textViewDidChange?(editor)
            }
            XCTAssertEqual(doc.markdown, ")")
        }

        try withLiveEditor(markdown: "()") { editor, doc in
            // Deleting an explicit 1-char selection of '(' must leave ')'.
            editor.selectedRange = NSRange(location: 0, length: 1)
            editor.delegate?.textViewDidChangeSelection?(editor)
            let allow = editor.delegate?.textView?(editor, shouldChangeTextIn: NSRange(location: 0, length: 1), replacementText: "") ?? true
            if allow {
                editor.textStorage.replaceCharacters(in: NSRange(location: 0, length: 1), with: "")
                editor.delegate?.textViewDidChange?(editor)
            }
            XCTAssertEqual(doc.markdown, ")")
        }
    }

    @MainActor
    func testLiveAutoSurroundPreservesHiddenMarkdownDelimiters() throws {
        try withLiveEditor(markdown: "hello **world**") { editor, doc in
            editor.selectedRange = NSRange(location: 0, length: 11) // "hello world"
            editor.delegate?.textViewDidChangeSelection?(editor)
            typeKey("`", into: editor)
            XCTAssertEqual(doc.markdown, "`hello **world**`")
        }

        try withLiveEditor(markdown: "**hello** world") { editor, doc in
            editor.selectedRange = NSRange(location: 0, length: 11) // "hello world"
            editor.delegate?.textViewDidChangeSelection?(editor)
            typeKey("~", into: editor)
            XCTAssertEqual(doc.markdown, "~**hello** world~")
        }
    }

    @MainActor
    func testLiveDeadKeyCompositionOvertypesAutoInsertedQuote() throws {
        try withLiveEditor(markdown: "") { editor, doc in
            typeKey("\"", into: editor)
            XCTAssertEqual(doc.markdown, "\"\"")
            XCTAssertEqual(editor.selectedRange, NSRange(location: 1, length: 0))
            // Simulate dead-key composition committing '"' at offset 1.
            editor.setMarkedText("\"", selectedRange: NSRange(location: 1, length: 0))
            editor.unmarkText()
            XCTAssertEqual(doc.markdown, "\"\"")
            XCTAssertEqual(editor.selectedRange, NSRange(location: 2, length: 0))
        }
    }

    @MainActor
    func testLiveSmartQuotesExplicitlyDisabledInProse() throws {
        try withLiveEditor(markdown: "hello world") { editor, _ in
            XCTAssertEqual(editor.smartQuotesType, .no)
        }
    }
}
