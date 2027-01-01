import XCTest
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
@testable import Spiti
@testable import SpitiCore

final class CodeBlockEditEngineTests: XCTestCase {
    private func apply(_ edit: MarkdownEdit, to source: String) -> String {
        (source as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
    }

    func testAutoCloseBacktickAndTildeFencesOnReturn() throws {
        let source = "hello world\n```json"
        let sel = NSRange(location: (source as NSString).length, length: 0)
        let edit = try XCTUnwrap(CodeBlockEditEngine.returnEdit(in: source, selection: sel))
        XCTAssertEqual(apply(edit, to: source), "hello world\n```json\n\n```")
        XCTAssertEqual(edit.selection, NSRange(location: sel.location + 1, length: 0))

        let tilde = "~~~yaml"
        let tSel = NSRange(location: (tilde as NSString).length, length: 0)
        let tEdit = try XCTUnwrap(CodeBlockEditEngine.returnEdit(in: tilde, selection: tSel))
        XCTAssertEqual(apply(tEdit, to: tilde), "~~~yaml\n\n~~~")

        let four = "````markdown"
        let fSel = NSRange(location: (four as NSString).length, length: 0)
        let fEdit = try XCTUnwrap(CodeBlockEditEngine.returnEdit(in: four, selection: fSel))
        XCTAssertEqual(apply(fEdit, to: four), "````markdown\n\n````")
    }

    func testAutoCloseDoesNotDuplicateExistingClosingFence() throws {
        let source = "```json\n{\"a\": 1}\n```"
        let sel = NSRange(location: 7, length: 0) // end of ```json
        let edit = try XCTUnwrap(CodeBlockEditEngine.returnEdit(in: source, selection: sel))
        XCTAssertEqual(apply(edit, to: source), "```json\n\n{\"a\": 1}\n```")
    }

    func testAutoCloseDoesNotStealLowerBlocksClosingFence() throws {
        let source = "```json\n\nSome prose\n\n```swift\nlet x = 1\n```"
        let sel = NSRange(location: 7, length: 0) // end of ```json
        let edit = try XCTUnwrap(CodeBlockEditEngine.returnEdit(in: source, selection: sel))
        XCTAssertEqual(apply(edit, to: source), "```json\n\n```\n\nSome prose\n\n```swift\nlet x = 1\n```")
    }

    func testInstantOpeningFenceAutoCloseOnThirdBacktickOrTilde() throws {
        // Typing 3rd backtick at start of line immediately adds closing ``` and leaves cursor on line 1
        let s1 = "hello world\n``"
        let e1 = try XCTUnwrap(CodeBlockEditEngine.openingFenceTypingEdit("`", in: s1, selection: NSRange(location: (s1 as NSString).length, length: 0)))
        XCTAssertEqual(apply(e1, to: s1), "hello world\n```\n```")
        XCTAssertEqual(e1.selection, NSRange(location: 15, length: 0)) // right after ``` on line 1

        // Typing 3rd tilde does the same
        let s2 = "~~"
        let e2 = try XCTUnwrap(CodeBlockEditEngine.openingFenceTypingEdit("~", in: s2, selection: NSRange(location: 2, length: 0)))
        XCTAssertEqual(apply(e2, to: s2), "~~~\n~~~")
        XCTAssertEqual(e2.selection, NSRange(location: 3, length: 0))

        // Typing 4th backtick inside an already-open fence does NOT re-trigger
        let s3 = "```\n```"
        XCTAssertNil(CodeBlockEditEngine.openingFenceTypingEdit("`", in: s3, selection: NSRange(location: 3, length: 0)))
    }

    func testSmartReturnIndentationAndPairSplit() throws {
        // After `{` -> indent by 4 spaces
        let s1 = "```json\n{\n```"
        let e1 = try XCTUnwrap(CodeBlockEditEngine.returnEdit(in: s1, selection: NSRange(location: 9, length: 0)))
        XCTAssertEqual(apply(e1, to: s1), "```json\n{\n    \n```")
        XCTAssertEqual(e1.selection, NSRange(location: 14, length: 0))

        // Nested `"here": {` -> indent by 8 spaces
        let s2 = "```json\n{\n    \"here\": {\n```"
        let e2 = try XCTUnwrap(CodeBlockEditEngine.returnEdit(in: s2, selection: NSRange(location: 23, length: 0)))
        XCTAssertEqual(apply(e2, to: s2), "```json\n{\n    \"here\": {\n        \n```")
        XCTAssertEqual(e2.selection, NSRange(location: 32, length: 0))

        // Split `{|}` onto 3 aligned lines
        let s3 = "```json\n    {}\n```"
        let e3 = try XCTUnwrap(CodeBlockEditEngine.returnEdit(in: s3, selection: NSRange(location: 13, length: 0)))
        XCTAssertEqual(apply(e3, to: s3), "```json\n    {\n        \n    }\n```")
        XCTAssertEqual(e3.selection, NSRange(location: 22, length: 0))

        // Preserve existing indent on regular line
        let s4 = "```json\n    \"a\": 1,\n```"
        let e4 = try XCTUnwrap(CodeBlockEditEngine.returnEdit(in: s4, selection: NSRange(location: 19, length: 0)))
        XCTAssertEqual(apply(e4, to: s4), "```json\n    \"a\": 1,\n    \n```")
    }

    func testClosingDelimiterOutdent() throws {
        let source = "```json\n{\n    \n```"
        let edit = try XCTUnwrap(CodeBlockEditEngine.closingDelimiterEdit("}", in: source, selection: NSRange(location: 14, length: 0)))
        XCTAssertEqual(apply(edit, to: source), "```json\n{\n}\n```")
        XCTAssertEqual(edit.selection, NSRange(location: 11, length: 0))
    }

    func testTabAndShiftTabSingleAndMultiLine() throws {
        let source = "```json\n\"a\": 1,\n\"b\": 2\n```"
        // Collapsed Tab -> 4 spaces
        let tab1 = try XCTUnwrap(CodeBlockEditEngine.indentEdit(in: source, selection: NSRange(location: 8, length: 0), outdent: false))
        XCTAssertEqual(apply(tab1, to: source), "```json\n    \"a\": 1,\n\"b\": 2\n```")

        // Multi-line Tab -> 4 spaces per line
        let multi = try XCTUnwrap(CodeBlockEditEngine.indentEdit(in: source, selection: NSRange(location: 8, length: 14), outdent: false))
        let indented = apply(multi, to: source)
        XCTAssertEqual(indented, "```json\n    \"a\": 1,\n    \"b\": 2\n```")

        // Multi-line Shift-Tab -> removes 4 spaces per line
        let out = try XCTUnwrap(CodeBlockEditEngine.indentEdit(in: indented, selection: multi.selection, outdent: true))
        XCTAssertEqual(apply(out, to: indented), source)
    }

    func testSoftIndentBackspace() throws {
        let source = "```json\n        \n```"
        let edit = try XCTUnwrap(CodeBlockEditEngine.softIndentBackspaceEdit(in: source, selection: NSRange(location: 16, length: 0)))
        XCTAssertEqual(apply(edit, to: source), "```json\n    \n```")
        XCTAssertEqual(edit.selection, NSRange(location: 12, length: 0))
    }

    func testAdversarialRegressionsAutoCloseCRLFIndentAndClosingFence() throws {
        // 1. Auto-close above untagged lower code block
        let aboveUntagged = "```json\n\nSome prose\n\n```\nplain\n```"
        let e1 = try XCTUnwrap(CodeBlockEditEngine.returnEdit(in: aboveUntagged, selection: NSRange(location: 7, length: 0)))
        XCTAssertEqual(apply(e1, to: aboveUntagged), "```json\n\n```\n\nSome prose\n\n```\nplain\n```")

        // 2. Closed 4-backtick block wrapping 3-backtick example does NOT duplicate closing fence
        let fourBacktick = "````markdown\n```swift\nlet x = 1\n```\n````"
        let e2 = try XCTUnwrap(CodeBlockEditEngine.returnEdit(in: fourBacktick, selection: NSRange(location: 12, length: 0)))
        XCTAssertEqual(apply(e2, to: fourBacktick), "````markdown\n\n```swift\nlet x = 1\n```\n````")

        // 3. CRLF auto-close
        let crlf = "Intro\r\n```json\r\nOutro"
        let e3 = try XCTUnwrap(CodeBlockEditEngine.returnEdit(in: crlf, selection: NSRange(location: 14, length: 0)))
        XCTAssertEqual(apply(e3, to: crlf), "Intro\r\n```json\n\n```\r\nOutro")

        // 4. Return at column 0 before leading spaces does NOT double indentation
        let col0 = "```json\n  \"a\": 1\n```"
        let e4 = try XCTUnwrap(CodeBlockEditEngine.returnEdit(in: col0, selection: NSRange(location: 8, length: 0)))
        XCTAssertEqual(apply(e4, to: col0), "```json\n\n  \"a\": 1\n```")

        // 5. Return at end of closing fence exits block cleanly
        let atClose = "```swift\nlet x = 1\n```"
        let e5 = try XCTUnwrap(CodeBlockEditEngine.returnEdit(in: atClose, selection: NSRange(location: (atClose as NSString).length, length: 0)))
        XCTAssertEqual(apply(e5, to: atClose), "```swift\nlet x = 1\n```\n")

        // 6. Multi-line Tab overlapping closing fence never indents the closing fence
        let overlap = "```swift\nlet a = 1\n```\nAfter"
        let e6 = try XCTUnwrap(CodeBlockEditEngine.indentEdit(in: overlap, selection: NSRange(location: 9, length: 13), outdent: false))
        let afterTab = apply(e6, to: overlap)
        XCTAssertTrue(afterTab.contains("\n```\nAfter"))

        // 7. Down arrow on closing fence at EOF exits block by appending a newline
        let atEOF = "```json\n```"
        let e7 = try XCTUnwrap(CodeBlockEditEngine.exitBottomBlockEdit(in: atEOF, selection: NSRange(location: 11, length: 0)))
        XCTAssertEqual(apply(e7, to: atEOF), "```json\n```\n")
        XCTAssertEqual(e7.selection, NSRange(location: 12, length: 0))
        // Down arrow does not trigger when a trailing newline already exists
        XCTAssertNil(CodeBlockEditEngine.exitBottomBlockEdit(in: "```json\n```\n", selection: NSRange(location: 11, length: 0)))
    }
}
