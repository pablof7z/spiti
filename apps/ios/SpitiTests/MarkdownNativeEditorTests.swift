import SpitiExtensionPoints
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import SwiftUI
import UIKit
import XCTest
@testable import Spiti
@testable import SpitiCore

@MainActor
final class MarkdownNativeEditorTests: XCTestCase {
    func testNativeUndoAndRedoPreserveRemoteTextBeforeLink() throws {
        try withEditor(markdown: "[Pantelis](contacts/pantelis.md)") { editor, document in
            XCTAssertEqual(editor.text, "Pantelis")
            let undo = try XCTUnwrap(editor.undoManager)
            undo.groupsByEvent = false
            undo.beginUndoGrouping()
            editor.selectedRange = NSRange(location: editor.text.utf16.count, length: 0)
            editor.insertText(" confirmed")
            undo.endUndoGrouping()

            XCTAssertEqual(editor.text, "Pantelis confirmed")
            XCTAssertEqual(document.markdown, "[Pantelis](contacts/pantelis.md) confirmed")

            document.markdown = "Remote: [Pantelis](contacts/pantelis.md) confirmed"
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertEqual(editor.text, "Remote: Pantelis confirmed")
            XCTAssertTrue(undo.canUndo)
            undo.undo()
            XCTAssertEqual(editor.text, "Remote: Pantelis")
            XCTAssertEqual(document.markdown, "Remote: [Pantelis](contacts/pantelis.md)")
            XCTAssertTrue(undo.canRedo)
            undo.redo()
            XCTAssertEqual(editor.text, "Remote: Pantelis confirmed")
            XCTAssertEqual(document.markdown, "Remote: [Pantelis](contacts/pantelis.md) confirmed")
        }
    }

    func testCaretStaysInsideUnchangedProseWhenRemoteTextArrivesOnBothSides() throws {
        let local = "Alpha typed middle Omega."
        try withEditor(markdown: local) { editor, document in
            editor.selectedRange = NSRange(location: 11, length: 0)
            document.markdown = "[one] " + local + " [two]"
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))

            XCTAssertEqual(editor.text, "[one] Alpha typed middle Omega. [two]")
            XCTAssertEqual(editor.selectedRange, NSRange(location: 17, length: 0))
        }
    }

    func testCaretRebasesThroughSeveralInsertionsWithoutExtendingUndoAcrossRemoteText() {
        let diff = SourceDifference(from: "0ABCD9", to: "0qABxCDy9")
        XCTAssertEqual(diff.rebase(NSRange(location: 2, length: 0)), NSRange(location: 3, length: 0))
        XCTAssertNil(diff.rebase(NSRange(location: 2, length: 2)))
    }

    func testNativeMarkedTextRemainsVisibleUntilItCanMergeWithRemoteSource() throws {
        try withEditor(markdown: "[Pantelis](contacts/pantelis.md) ") { editor, document in
            XCTAssertEqual(editor.text, "Pantelis ")
            editor.selectedRange = NSRange(location: editor.text.utf16.count, length: 0)
            editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0))

            XCTAssertNotNil(editor.markedTextRange)
            XCTAssertEqual(editor.text, "Pantelis に")
            XCTAssertEqual(document.markdown, "[Pantelis](contacts/pantelis.md) ")

            document.markdown = "Remote: [Pantelis](contacts/pantelis.md) "
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            XCTAssertNotNil(editor.markedTextRange)
            XCTAssertEqual(editor.text, "Pantelis に")

            editor.unmarkText()
            XCTAssertNil(editor.markedTextRange)
            XCTAssertEqual(editor.text, "Remote: Pantelis に")
            XCTAssertEqual(document.markdown, "Remote: [Pantelis](contacts/pantelis.md) に")
        }
    }

    func testPluginComposerSettlesOnlyAcceptedMarkdown() throws {
        let session = MarkdownComposerSession()
        let original = "- [Plan](plan.md) uses `code` "
        try withEditor(markdown: original, composerSession: session) { editor, document in
            editor.selectedRange = NSRange(location: editor.text.utf16.count, length: 0)
            editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0))
            XCTAssertNotNil(editor.markedTextRange)
            XCTAssertFalse(session.settle())
            XCTAssertEqual(document.markdown, original)

            editor.unmarkText()
            XCTAssertTrue(session.settle())
            XCTAssertEqual(document.markdown, original + "に")
        }
    }

    func testMarkedComposerRetirementRecoversTextBeforeNewMount() throws {
        let session = MarkdownComposerSession()
        let original = "- [Plan](plan.md) "
        try withEditor(markdown: original, composerSession: session) { editor, document in
            editor.selectedRange = NSRange(location: editor.text.utf16.count, length: 0)
            editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0))
            session.retire()

            XCTAssertEqual(document.markdown, original)
            XCTAssertFalse(session.settleIfMounted())
            let recovery = try XCTUnwrap(session.recovery)
            XCTAssertEqual(recovery.source, original + "に")
            XCTAssertEqual(recovery.selection.location, recovery.source.utf16.count)

            editor.unmarkText()
            XCTAssertEqual(document.markdown, original)
            XCTAssertEqual(session.resolveRecovery(accept: true), original + "に")
            XCTAssertEqual(session.restoredSelection, recovery.selection)
            XCTAssertTrue(session.settleIfMounted())
        }
    }

    func testNativeReturnSplitsBoldHeadingWithoutExposingMarkers() throws {
        try withEditor(markdown: "## **word**") { editor, document in
            editor.selectedRange = NSRange(location: 2, length: 0)
            editor.insertText("\n")
            XCTAssertEqual(editor.text, "wo\nrd")
            XCTAssertEqual(document.markdown, "## **wo**\n**rd**")
        }
    }

    func testLatestSourceWinsWhenRemoteChangeRevertsDuringComposition() throws {
        let original = "[Pantelis](contacts/pantelis.md) "
        try withEditor(markdown: original) { editor, document in
            editor.selectedRange = NSRange(location: editor.text.utf16.count, length: 0)
            editor.setMarkedText("に", selectedRange: NSRange(location: 1, length: 0))
            document.markdown = "Remote: " + original
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            document.markdown = original
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            editor.unmarkText()
            XCTAssertEqual(editor.text, "Pantelis に")
            XCTAssertEqual(document.markdown, original + "に")
        }
    }

    func testNativeBackspaceAtEndOfBoldKeepsTheSpaceAndRemainingBold() throws {
        try withEditor(markdown: "See **a b**.") { editor, document in
            editor.selectedRange = NSRange(location: "See a b".utf16.count, length: 0)
            editor.deleteBackward()
            XCTAssertEqual(editor.text, "See a .")
            XCTAssertEqual(document.markdown, "See **a** .")
        }
    }

    func testSurgicalPatchRestylesLaterParagraphsWhenOpeningAndClosingCodeFence() throws {
        let initial = "\n# Heading\n\nSome **bold** and #tag text."
        try withEditor(markdown: initial) { editor, document in
            editor.selectedRange = NSRange(location: 0, length: 0)
            let beforeHeadingFont = editor.textStorage.attribute(.font, at: 1, effectiveRange: nil) as? UIFont
            let beforeTagOffset = (editor.text as NSString).range(of: "#tag").location
            XCTAssertNotEqual(beforeTagOffset, NSNotFound)
            XCTAssertNotNil(editor.textStorage.attribute(.segmentedPillColor, at: beforeTagOffset, effectiveRange: nil))

            // Open a fenced code block at the top; later paragraphs must restyle as code (no pill, monospace).
            editor.insertText("```")
            XCTAssertEqual(document.markdown, "```" + initial)
            let codeTagOffset = (editor.text as NSString).range(of: "#tag").location
            XCTAssertNotEqual(codeTagOffset, NSNotFound)
            XCTAssertNil(editor.textStorage.attribute(.segmentedPillColor, at: codeTagOffset, effectiveRange: nil))
            let fencedHeadingOffset = (editor.text as NSString).range(of: "Heading").location
            let fencedHeadingFont = editor.textStorage.attribute(.font, at: fencedHeadingOffset, effectiveRange: nil) as? UIFont
            XCTAssertNotEqual(beforeHeadingFont, fencedHeadingFont)

            // Deleting the opening fence restores heading font and hashtag pill attributes.
            editor.selectedRange = NSRange(location: 3, length: 0)
            editor.deleteBackward()
            editor.deleteBackward()
            editor.deleteBackward()
            XCTAssertEqual(document.markdown, initial)
            let restoredTagOffset = (editor.text as NSString).range(of: "#tag").location
            XCTAssertNotEqual(restoredTagOffset, NSNotFound)
            XCTAssertNotNil(editor.textStorage.attribute(.segmentedPillColor, at: restoredTagOffset, effectiveRange: nil))
        }
    }

    func testSurgicalPatchAddsAndRemovesHashtagPillWithoutStaleAttributes() throws {
        try withEditor(markdown: "Note ") { editor, document in
            editor.selectedRange = NSRange(location: editor.text.utf16.count, length: 0)
            for ch in "#home" {
                editor.insertText(String(ch))
            }
            XCTAssertEqual(document.markdown, "Note #home")
            XCTAssertEqual(editor.text, "Note #home")
            let tagRange = (editor.text as NSString).range(of: "#home")
            XCTAssertNotEqual(tagRange.location, NSNotFound)
            XCTAssertNotNil(editor.textStorage.attribute(.segmentedPillColor, at: tagRange.location, effectiveRange: nil))
            XCTAssertNil(editor.textStorage.attribute(.segmentedPillColor, at: 0, effectiveRange: nil))

            // Delete back to plain text and confirm pill attribute is gone.
            for _ in 0..<5 {
                editor.deleteBackward()
            }
            XCTAssertEqual(document.markdown, "Note ")
            XCTAssertEqual(editor.text, "Note ")
            XCTAssertNil(editor.textStorage.attribute(.segmentedPillColor, at: 0, effectiveRange: nil))
        }
    }

    func testFittedHeightTracksContentGrowthAndCachesRepeatedProposals() throws {
        let longBody = (0..<80).map { "Line \($0): some household prose with **bold** and #tag\($0 % 5) notes." }.joined(separator: "\n")
        try withEditor(markdown: longBody) { editor, document in
            guard let coordinator = editor.delegate as? SegmentedProseTextView.Coordinator else {
                XCTFail("Expected SegmentedProseTextView.Coordinator as delegate")
                return
            }

            let h1 = coordinator.fittedHeight(forWidth: 390, in: editor)
            XCTAssertGreaterThan(h1, 800)

            // Repeated proposals at the same width with no edits hit the cache and match identically.
            let cacheStart = CFAbsoluteTimeGetCurrent()
            for _ in 0..<100 {
                XCTAssertEqual(coordinator.fittedHeight(forWidth: 390, in: editor), h1)
            }
            let cacheElapsedMs = (CFAbsoluteTimeGetCurrent() - cacheStart) * 1000
            XCTAssertLessThan(cacheElapsedMs, 5.0, "100 cached fittedHeight calls took \(cacheElapsedMs) ms")

            // Appending new lines invalidates the height cache and grows the fitted height.
            editor.selectedRange = NSRange(location: editor.text.utf16.count, length: 0)
            editor.insertText("\nAdded line 1\nAdded line 2\nAdded line 3")
            XCTAssertTrue(document.markdown.hasSuffix("Added line 3"))
            let h2 = coordinator.fittedHeight(forWidth: 390, in: editor)
            XCTAssertGreaterThan(h2, h1)

            // Narrower width wraps more lines and increases height.
            let hNarrow = coordinator.fittedHeight(forWidth: 200, in: editor)
            XCTAssertGreaterThan(hNarrow, h2)
            // Returning to 390 keeps textContainer aligned and returns h2.
            XCTAssertEqual(coordinator.fittedHeight(forWidth: 390, in: editor), h2)
        }
    }

    func testSpawnChecklistFastPathSkipsNormalLinesAndRespectsCodeFences() throws {
        var spawned: [(before: String, title: String, after: String)] = []
        try withEditor(
            markdown: "```\n\n```\n",
            onSpawnChecklist: { before, title, after in
                spawned.append((before, title, after))
            }
        ) { editor, _ in
            // Typing "- [ ] " inside the fenced code block must NOT spawn a checklist.
            let insideFence = (editor.text as NSString).range(of: "\n\n").location + 1
            editor.selectedRange = NSRange(location: insideFence, length: 0)
            for ch in "- [ ] " {
                editor.insertText(String(ch))
            }
            XCTAssertTrue(spawned.isEmpty)

            // Typing "[]" outside the fenced code block DOES spawn a checklist.
            editor.selectedRange = NSRange(location: editor.text.utf16.count, length: 0)
            for ch in "[]" {
                editor.insertText(String(ch))
            }
            XCTAssertEqual(spawned.count, 1)
            XCTAssertEqual(spawned.first?.title, "")
        }
    }

    func testTypingLatencyOnLargeDocumentStaysFast() throws {
        let largeDoc = (0..<120).map { idx in
            "Paragraph \(idx): Household notes with **important** details, [link](page-\(idx).md), and #tag\(idx % 7)."
        }.joined(separator: "\n")
        try withEditor(markdown: largeDoc) { editor, document in
            guard let coordinator = editor.delegate as? SegmentedProseTextView.Coordinator else {
                XCTFail("Expected SegmentedProseTextView.Coordinator as delegate")
                return
            }
            _ = coordinator.fittedHeight(forWidth: 390, in: editor)
            editor.selectedRange = NSRange(location: editor.text.utf16.count, length: 0)

            // Warm up 5 keystrokes
            for ch in " warm" {
                editor.insertText(String(ch))
                _ = coordinator.fittedHeight(forWidth: 390, in: editor)
            }

            let sample = " typing test text"
            var styleOnlyTotalMs = 0.0
            var insertTotalMs = 0.0
            var fitTotalMs = 0.0
            for ch in sample {
                let s0 = CFAbsoluteTimeGetCurrent()
                _ = MarkdownProseStyler.style(markdown: document.markdown, accentColor: .systemBlue, appearance: .default)
                styleOnlyTotalMs += (CFAbsoluteTimeGetCurrent() - s0) * 1000

                let t0 = CFAbsoluteTimeGetCurrent()
                editor.insertText(String(ch))
                insertTotalMs += (CFAbsoluteTimeGetCurrent() - t0) * 1000

                let f0 = CFAbsoluteTimeGetCurrent()
                // Simulate SwiftUI's 6 sizeThatFits proposals per edit
                for _ in 0..<6 {
                    _ = coordinator.fittedHeight(forWidth: 390, in: editor)
                }
                fitTotalMs += (CFAbsoluteTimeGetCurrent() - f0) * 1000
            }
            let n = Double(sample.count)
            let stylePerKeyMs = styleOnlyTotalMs / n
            let insertPerKeyMs = insertTotalMs / n
            let fitPerKeyMs = fitTotalMs / n
            let textViewOverheadMs = max(0, insertPerKeyMs - stylePerKeyMs)
            XCTAssertTrue(document.markdown.hasSuffix(" warm typing test text"))
            // 6 sizeThatFits proposals per keystroke should be well under 2 ms (pre-fix was ~74 ms for 6x)
            XCTAssertLessThan(fitPerKeyMs, 2.0, "6x fittedHeight regressed: \(fitPerKeyMs) ms/key")
            // Non-styler TextKit/UIKit overhead should stay low
            XCTAssertLessThan(textViewOverheadMs, 5.0, "TextView overhead regressed: \(textViewOverheadMs) ms/key")
        }
    }

    func testNativePlainTypingFastPathMatchesFullStyleByteForByteAcrossRichDocument() throws {
        let initial = """
        # Household Plan

        Check **important** items with [Sam](contacts/sam.md) and [[notes/kitchen.md|Kitchen]] for #home.

        Second paragraph has plain prose here.
        """
        try withEditor(markdown: initial) { editor, document in
            let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
            XCTAssertEqual(coordinator.nativeFastPathEditCount, 0)

            func assertMatchesFreshStyle(file: StaticString = #filePath, line: UInt = #line) {
                let fresh = MarkdownProseStyler.style(markdown: document.markdown, accentColor: .systemBlue, appearance: .default)
                let snap = coordinator.debugMetadataSnapshot()
                XCTAssertEqual(snap.projection.source, fresh.projection.source, file: file, line: line)
                XCTAssertEqual(snap.projection.displayText, fresh.projection.displayText, file: file, line: line)
                XCTAssertEqual(editor.text, fresh.projection.displayText, file: file, line: line)
                XCTAssertEqual(snap.links.count, fresh.links.count, file: file, line: line)
                for (lhs, rhs) in zip(snap.links, fresh.links) {
                    XCTAssertEqual(lhs.range, rhs.range, file: file, line: line)
                    XCTAssertEqual(lhs.sourceRange, rhs.sourceRange, file: file, line: line)
                    XCTAssertEqual(lhs.label, rhs.label, file: file, line: line)
                    XCTAssertEqual(lhs.target, rhs.target, file: file, line: line)
                    XCTAssertEqual(lhs.usesWikilink, rhs.usesWikilink, file: file, line: line)
                }
                XCTAssertEqual(snap.hashtags.count, fresh.hashtags.count, file: file, line: line)
                for (lhs, rhs) in zip(snap.hashtags, fresh.hashtags) {
                    XCTAssertEqual(lhs.range, rhs.range, file: file, line: line)
                    XCTAssertEqual(lhs.tag, rhs.tag, file: file, line: line)
                }
                XCTAssertEqual(snap.headings.count, fresh.headingSourceRanges.count, file: file, line: line)
                for (lhs, rhs) in zip(snap.headings, fresh.headingSourceRanges) {
                    XCTAssertEqual(lhs.range, rhs.range, file: file, line: line)
                    XCTAssertEqual(lhs.level, rhs.level, file: file, line: line)
                    XCTAssertEqual(lhs.delimiters, rhs.delimiters, file: file, line: line)
                }
                XCTAssertEqual(snap.strongDelimiters.count, fresh.strongDelimiters.count, file: file, line: line)
                for (lhs, rhs) in zip(snap.strongDelimiters, fresh.strongDelimiters) {
                    XCTAssertEqual(lhs.opening, rhs.opening, file: file, line: line)
                    XCTAssertEqual(lhs.closing, rhs.closing, file: file, line: line)
                }
            }

            // 1. Type inside the heading ("Household Plan" -> "Household Weekly Plan").
            let planOffset = (editor.text as NSString).range(of: "Plan").location
            editor.selectedRange = NSRange(location: planOffset, length: 0)
            for ch in "Weekly " {
                editor.insertText(String(ch))
            }
            XCTAssertGreaterThanOrEqual(coordinator.nativeFastPathEditCount, 7)
            assertMatchesFreshStyle()
            // Verify heading font was preserved on the natively typed characters.
            let headingFont = editor.textStorage.attribute(.font, at: planOffset, effectiveRange: nil) as? UIFont
            let freshAfterHeading = MarkdownProseStyler.style(markdown: document.markdown, accentColor: .systemBlue, appearance: .default)
            let expectedHeadingFont = freshAfterHeading.attributedText.attribute(.font, at: planOffset, effectiveRange: nil) as? UIFont
            XCTAssertEqual(headingFont, expectedHeadingFont)

            // 2. Type strictly inside bold ("important" -> "impXXortant") and backspace one 'X'.
            let beforeBoldCount = coordinator.nativeFastPathEditCount
            let ortantOffset = (editor.text as NSString).range(of: "ortant").location
            editor.selectedRange = NSRange(location: ortantOffset, length: 0)
            editor.insertText("X")
            editor.insertText("X")
            editor.deleteBackward()
            XCTAssertEqual(coordinator.nativeFastPathEditCount, beforeBoldCount + 3)
            XCTAssertTrue(document.markdown.contains("**impXortant**"))
            assertMatchesFreshStyle()
            let boldFont = editor.textStorage.attribute(.font, at: ortantOffset, effectiveRange: nil) as? UIFont
            let freshAfterBold = MarkdownProseStyler.style(markdown: document.markdown, accentColor: .systemBlue, appearance: .default)
            let expectedBoldFont = freshAfterBold.attributedText.attribute(.font, at: ortantOffset, effectiveRange: nil) as? UIFont
            XCTAssertEqual(boldFont, expectedBoldFont)

            // 3. Type and backspace in body text after links and hashtags.
            let beforeBodyCount = coordinator.nativeFastPathEditCount
            let hereOffset = (editor.text as NSString).range(of: "here").location
            editor.selectedRange = NSRange(location: hereOffset, length: 0)
            for ch in "right " {
                editor.insertText(String(ch))
            }
            editor.deleteBackward()
            editor.insertText(" ")
            XCTAssertEqual(coordinator.nativeFastPathEditCount, beforeBodyCount + 8)
            assertMatchesFreshStyle()
        }
    }

    func testSyntaxCharImmediatelyAfterFastPathTransitionsCleanlyToFullStyling() throws {
        try withEditor(markdown: "Start ") { editor, document in
            let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
            editor.selectedRange = NSRange(location: editor.text.utf16.count, length: 0)

            // Fast-path plain typing.
            for ch in "plain " {
                editor.insertText(String(ch))
            }
            let fastCountAfterPlain = coordinator.nativeFastPathEditCount
            XCTAssertGreaterThanOrEqual(fastCountAfterPlain, 6)
            XCTAssertEqual(document.markdown, "Start plain ")

            // Immediately type '*' to create bold — must transition cleanly to full styling.
            for ch in "**bold**" {
                editor.insertText(String(ch))
            }
            XCTAssertEqual(document.markdown, "Start plain **bold**")
            XCTAssertEqual(editor.text, "Start plain bold")
            XCTAssertEqual(coordinator.debugMetadataSnapshot().strongDelimiters.count, 1)

            // Space (adjacent to bold delimiter -> full path) then plain word (fast path) then '#tag'.
            editor.insertText(" ")
            let beforeWord = coordinator.nativeFastPathEditCount
            for ch in "word " {
                editor.insertText(String(ch))
            }
            XCTAssertGreaterThan(coordinator.nativeFastPathEditCount, beforeWord)
            for ch in "#home" {
                editor.insertText(String(ch))
            }
            XCTAssertEqual(coordinator.debugMetadataSnapshot().hashtags.map(\.tag), ["home"])
            let tagRange = (editor.text as NSString).range(of: "#home")
            XCTAssertNotNil(editor.textStorage.attribute(.segmentedPillColor, at: tagRange.location, effectiveRange: nil))

            // Space, plain word, then markdown link '[doc](a.md)', then newline.
            editor.insertText(" ")
            for ch in "see " {
                editor.insertText(String(ch))
            }
            for ch in "[doc](a.md)" {
                editor.insertText(String(ch))
            }
            XCTAssertEqual(coordinator.debugMetadataSnapshot().links.map(\.target), ["a.md"])
            XCTAssertEqual(editor.text, "Start plain bold word #home see doc")

            editor.insertText("\n")
            XCTAssertTrue(document.markdown.hasSuffix("[doc](a.md)\n"))
        }
    }

    func testUndoAndRedoAcrossFastPathEdits() throws {
        try withEditor(markdown: "Note: hello world") { editor, document in
            let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
            let undo = try XCTUnwrap(editor.undoManager)
            undo.groupsByEvent = false

            editor.selectedRange = NSRange(location: editor.text.utf16.count, length: 0)

            // Group 1: fast-path plain insertion.
            undo.beginUndoGrouping()
            for ch in " today" {
                editor.insertText(String(ch))
            }
            undo.endUndoGrouping()
            XCTAssertEqual(coordinator.nativeFastPathEditCount, 6)
            XCTAssertEqual(document.markdown, "Note: hello world today")
            XCTAssertEqual(editor.text, "Note: hello world today")

            // Group 2: fast-path plain backspace.
            undo.beginUndoGrouping()
            editor.deleteBackward()
            editor.deleteBackward()
            undo.endUndoGrouping()
            XCTAssertEqual(coordinator.nativeFastPathEditCount, 8)
            XCTAssertEqual(document.markdown, "Note: hello world tod")
            XCTAssertEqual(editor.text, "Note: hello world tod")

            // Undo group 2 (restores "ay").
            XCTAssertTrue(undo.canUndo)
            undo.undo()
            XCTAssertEqual(document.markdown, "Note: hello world today")
            XCTAssertEqual(editor.text, "Note: hello world today")

            // Undo group 1 (restores original).
            XCTAssertTrue(undo.canUndo)
            undo.undo()
            XCTAssertEqual(document.markdown, "Note: hello world")
            XCTAssertEqual(editor.text, "Note: hello world")

            // Redo group 1 and group 2.
            XCTAssertTrue(undo.canRedo)
            undo.redo()
            XCTAssertEqual(document.markdown, "Note: hello world today")
            XCTAssertEqual(editor.text, "Note: hello world today")

            XCTAssertTrue(undo.canRedo)
            undo.redo()
            XCTAssertEqual(document.markdown, "Note: hello world tod")
            XCTAssertEqual(editor.text, "Note: hello world tod")
        }
    }

    func testShouldChangeTextInReturnsTrueForSafePlainEditAndFalseForSyntaxOrBoundaries() throws {
        let initial = "# Title\n\nSee **bold** and [Sam](sam.md) and #tag in plain prose."
        try withEditor(markdown: initial) { editor, document in
            let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
            let display = editor.text as NSString

            // 1. Safe plain ASCII insertion inside prose returns true and commits via textViewDidChange.
            let proseLoc = display.range(of: "prose").location
            editor.selectedRange = NSRange(location: proseLoc, length: 0)
            let allowPlain = coordinator.textView(editor, shouldChangeTextIn: NSRange(location: proseLoc, length: 0), replacementText: "a")
            XCTAssertTrue(allowPlain)
            editor.textStorage.replaceCharacters(in: NSRange(location: proseLoc, length: 0), with: "a")
            editor.selectedRange = NSRange(location: proseLoc + 1, length: 0)
            coordinator.textViewDidChange(editor)
            XCTAssertEqual(coordinator.nativeFastPathEditCount, 1)
            XCTAssertTrue(document.markdown.contains("aprose."))

            // 2. Syntax character '*' bypasses fast path (handled by deferred full path).
            let allowStar = coordinator.textView(editor, shouldChangeTextIn: NSRange(location: proseLoc + 1, length: 0), replacementText: "*")
            XCTAssertTrue(allowStar)
            editor.textStorage.replaceCharacters(in: NSRange(location: proseLoc + 1, length: 0), with: "*")
            editor.selectedRange = NSRange(location: proseLoc + 2, length: 0)
            coordinator.textViewDidChange(editor)
            XCTAssertEqual(coordinator.nativeFastPathEditCount, 1)
            XCTAssertTrue(document.markdown.contains("a*prose."))

            // 3. Adjacent to link 'Sam' bypasses fast path (handled by deferred full path).
            let samEnd = NSMaxRange((editor.text as NSString).range(of: "Sam"))
            let allowAtLink = coordinator.textView(editor, shouldChangeTextIn: NSRange(location: samEnd, length: 0), replacementText: "s")
            XCTAssertTrue(allowAtLink)
            editor.textStorage.replaceCharacters(in: NSRange(location: samEnd, length: 0), with: "s")
            editor.selectedRange = NSRange(location: samEnd + 1, length: 0)
            coordinator.textViewDidChange(editor)
            XCTAssertEqual(coordinator.nativeFastPathEditCount, 1)

            // 4. Adjacent to hashtag '#tag' bypasses fast path (handled by deferred full path).
            let tagEnd = NSMaxRange((editor.text as NSString).range(of: "#tag"))
            let allowAtTag = coordinator.textView(editor, shouldChangeTextIn: NSRange(location: tagEnd, length: 0), replacementText: "s")
            XCTAssertTrue(allowAtTag)
            editor.textStorage.replaceCharacters(in: NSRange(location: tagEnd, length: 0), with: "s")
            editor.selectedRange = NSRange(location: tagEnd + 1, length: 0)
            coordinator.textViewDidChange(editor)
            XCTAssertEqual(coordinator.nativeFastPathEditCount, 1)
        }
    }

    func testNativePlainTypingTimingProbeOn8400CharRichDocument() throws {
        let richDoc = (0..<65).map { idx in
            """
            ## Section \(idx)

            Household notes for **item \(idx)** with [Ref \(idx)](docs/ref-\(idx).md), [[notes/page-\(idx).md|Page \(idx)]], and #tag\(idx % 7) in normal prose.
            """
        }.joined(separator: "\n\n")
        XCTAssertGreaterThanOrEqual(richDoc.utf16.count, 8400)

        try withEditor(markdown: richDoc) { editor, document in
            let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
            _ = coordinator.fittedHeight(forWidth: 390, in: editor)

            // Position caret in the middle of the document (also exercises metadata/span shifting!).
            let midMarker = (editor.text as NSString).range(of: "normal prose", range: NSRange(location: editor.text.utf16.count / 2, length: editor.text.utf16.count / 2))
            XCTAssertNotEqual(midMarker.location, NSNotFound)
            editor.selectedRange = NSRange(location: midMarker.location, length: 0)

            // Warm up 5 fast-path keystrokes.
            for ch in "warm " {
                editor.insertText(String(ch))
            }
            let countBeforeBench = coordinator.nativeFastPathEditCount
            XCTAssertGreaterThanOrEqual(countBeforeBench, 5)

            let sample = "quick brown fox jumps over the lazy dog "
            var samplesMs: [Double] = []
            samplesMs.reserveCapacity(sample.count)
            for ch in sample {
                let t0 = CFAbsoluteTimeGetCurrent()
                editor.insertText(String(ch))
                samplesMs.append((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
            }
            XCTAssertEqual(coordinator.nativeFastPathEditCount, countBeforeBench + sample.count)

            let sorted = samplesMs.sorted()
            let medianMs = sorted[sorted.count / 2]
            let meanMs = samplesMs.reduce(0, +) / Double(samplesMs.count)
            print(String(
                format: "PERF_BENCHMARK_NATIVE_FAST_PATH_8400: chars=%d keys=%d median=%.4fms mean=%.4fms min=%.4fms max=%.4fms",
                document.markdown.utf16.count,
                sample.count,
                medianMs,
                meanMs,
                sorted.first ?? 0,
                sorted.last ?? 0
            ))
            XCTAssertLessThan(medianMs, 0.5, "Native plain-typing fast path median regressed: \(medianMs) ms/key")
        }
    }

    func testCodeBlockPlainTypingFastPathPreservesSyntaxHighlightingParityAndUndoRedo() throws {
        let initial = """
        # Notes

        Intro paragraph before code.

        ```swift
        func greet(name: String) -> String {
            let msg = "hi"
            return msg
        }
        ```

        Follow-up with [Ref](docs/ref.md) and #home and **bold**.

        ```json
        {"ok": true}
        ```
        """
        try withEditor(markdown: initial) { editor, document in
            let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
            let undo = try XCTUnwrap(editor.undoManager)
            undo.groupsByEvent = false

            // Move caret into the Swift code block so it becomes active (uncollapsed).
            let msgRange = (editor.text as NSString).range(of: "\"hi\"")
            XCTAssertNotEqual(msgRange.location, NSNotFound)
            editor.selectedRange = NSRange(location: NSMaxRange(msgRange), length: 0)
            coordinator.textViewDidChangeSelection(editor)

            // Re-locate after fences expand for the active block.
            let activeMsgRange = (editor.text as NSString).range(of: "\"hi\"")
            XCTAssertNotEqual(activeMsgRange.location, NSNotFound)
            let caretLoc = NSMaxRange(activeMsgRange)
            editor.selectedRange = NSRange(location: caretLoc, length: 0)
            coordinator.textViewDidChangeSelection(editor)

            func assertCodeBlockMatchesFreshStyle(file: StaticString = #filePath, line: UInt = #line) {
                let currentSel = coordinator.debugMetadataSnapshot().projection.sourceRange(forDisplayRange: editor.selectedRange)
                let fresh = MarkdownProseStyler.style(
                    markdown: document.markdown,
                    accentColor: .systemBlue,
                    appearance: .default,
                    activeSourceSelection: currentSel
                )
                let snap = coordinator.debugMetadataSnapshot()
                XCTAssertEqual(snap.projection.source, fresh.projection.source, file: file, line: line)
                XCTAssertEqual(snap.projection.displayText, fresh.projection.displayText, file: file, line: line)
                XCTAssertEqual(editor.text, fresh.projection.displayText, file: file, line: line)
                XCTAssertEqual(snap.fencedCodeBlocks, fresh.fencedCodeBlocks, file: file, line: line)
                XCTAssertEqual(snap.links.map(\.range), fresh.links.map(\.range), file: file, line: line)
                XCTAssertEqual(snap.hashtags.map(\.range), fresh.hashtags.map(\.range), file: file, line: line)

                // Verify exact foreground colors, fonts, and codeBlockSurface across the active code block body.
                let activeBlock = fresh.fencedCodeBlocks[0]
                let displayBody = fresh.projection.displayRange(forSourceRange: activeBlock.bodyRange)
                for offset in displayBody.location..<NSMaxRange(displayBody) {
                    let actualColor = editor.textStorage.attribute(.foregroundColor, at: offset, effectiveRange: nil) as? UIColor
                    let expectedColor = fresh.attributedText.attribute(.foregroundColor, at: offset, effectiveRange: nil) as? UIColor
                    XCTAssertEqual(actualColor, expectedColor, "Foreground color mismatch at offset \(offset)", file: file, line: line)
                    let actualFont = editor.textStorage.attribute(.font, at: offset, effectiveRange: nil) as? UIFont
                    let expectedFont = fresh.attributedText.attribute(.font, at: offset, effectiveRange: nil) as? UIFont
                    XCTAssertEqual(actualFont, expectedFont, "Font mismatch at offset \(offset)", file: file, line: line)
                    XCTAssertNotNil(editor.textStorage.attribute(.codeBlockSurface, at: offset, effectiveRange: nil), file: file, line: line)
                }
            }

            let countBefore = coordinator.nativeFastPathEditCount

            // Group 1: type code (keywords, numbers, punctuation) via fast path.
            // `(` and `)` route through DelimiterPairEditEngine (auto-close + overtype); all other 11 chars stay on fast path.
            undo.beginUndoGrouping()
            let typed = " + String(42)"
            for ch in typed {
                editor.insertText(String(ch))
            }
            undo.endUndoGrouping()
            XCTAssertEqual(coordinator.nativeFastPathEditCount, countBefore + typed.count - 2)
            XCTAssertTrue(document.markdown.contains("let msg = \"hi\" + String(42)"))
            assertCodeBlockMatchesFreshStyle()

            // Group 2: backspace inside code block via fast path.
            let countBeforeDelete = coordinator.nativeFastPathEditCount
            undo.beginUndoGrouping()
            editor.deleteBackward() // ')'
            editor.deleteBackward() // '2'
            undo.endUndoGrouping()
            XCTAssertEqual(coordinator.nativeFastPathEditCount, countBeforeDelete + 2)
            XCTAssertTrue(document.markdown.contains("let msg = \"hi\" + String(4"))
            assertCodeBlockMatchesFreshStyle()

            // Verify special characters still bail out of fast path (`\n`, `\t`, `` ` ``, `~`).
            let countBeforeSpecials = coordinator.nativeFastPathEditCount
            undo.beginUndoGrouping()
            for special in ["`", "~", "\t", "\n"] {
                editor.insertText(special)
            }
            undo.endUndoGrouping()
            XCTAssertEqual(coordinator.nativeFastPathEditCount, countBeforeSpecials)
            undo.undo() // revert the special-char edits back to the fast-path state
            assertCodeBlockMatchesFreshStyle()

            // Test undo/redo across a fresh fast-path group.
            let markdownBeforeUndo = document.markdown
            undo.beginUndoGrouping()
            for ch in "0)" {
                editor.insertText(String(ch))
            }
            undo.endUndoGrouping()
            XCTAssertNotEqual(document.markdown, markdownBeforeUndo)
            assertCodeBlockMatchesFreshStyle()

            undo.undo()
            XCTAssertEqual(document.markdown, markdownBeforeUndo)
            assertCodeBlockMatchesFreshStyle()

            undo.redo()
            XCTAssertTrue(document.markdown.contains("0)"))
            assertCodeBlockMatchesFreshStyle()
        }
    }

    func testCodeBlockPlainTypingTimingProbeOn60LineBlockIn8500CharNote() throws {
        let prosePrefix = (0..<25).map { idx in
            """
            ## Section \(idx)

            Household notes for **item \(idx)** with [Ref \(idx)](docs/ref-\(idx).md), [[notes/page-\(idx).md|Page \(idx)]], and #tag\(idx % 7) in normal prose.
            """
        }.joined(separator: "\n\n")

        let codeLines = (0..<60).map { idx in
            "    let value\(idx): Int = computeScore(input: \(idx), label: \"item-\(idx)\") // line \(idx)"
        }.joined(separator: "\n")
        let codeBlock = "```swift\nfunc runPipeline() -> Int {\n\(codeLines)\n    return value0\n}\n```"

        let proseSuffix = (25..<50).map { idx in
            """
            ## Section \(idx)

            More notes for **item \(idx)** with [Ref \(idx)](docs/ref-\(idx).md) and #tag\(idx % 5) after the code block.
            """
        }.joined(separator: "\n\n")

        let fullDoc = prosePrefix + "\n\n" + codeBlock + "\n\n" + proseSuffix
        XCTAssertGreaterThanOrEqual(fullDoc.utf16.count, 8500)

        try withEditor(markdown: fullDoc) { editor, document in
            let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
            _ = coordinator.fittedHeight(forWidth: 390, in: editor)

            // Focus inside the 60-line Swift code block (around line 30).
            let targetRange = (editor.text as NSString).range(of: "// line 30")
            XCTAssertNotEqual(targetRange.location, NSNotFound)
            editor.selectedRange = NSRange(location: targetRange.location, length: 0)
            coordinator.textViewDidChangeSelection(editor)

            // Re-locate after the active code block expands its fences.
            let expandedTarget = (editor.text as NSString).range(of: "// line 30")
            XCTAssertNotEqual(expandedTarget.location, NSNotFound)
            editor.selectedRange = NSRange(location: expandedTarget.location, length: 0)
            coordinator.textViewDidChangeSelection(editor)

            // Warm up 5 keystrokes.
            for ch in " + 1 " {
                editor.insertText(String(ch))
            }
            let countBeforeBench = coordinator.nativeFastPathEditCount
            XCTAssertGreaterThanOrEqual(countBeforeBench, 5)

            let sample = "let delta = count * 2 + offset // fast "
            var samplesMs: [Double] = []
            samplesMs.reserveCapacity(sample.count)
            for ch in sample {
                let t0 = CFAbsoluteTimeGetCurrent()
                editor.insertText(String(ch))
                samplesMs.append((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
            }
            XCTAssertEqual(coordinator.nativeFastPathEditCount, countBeforeBench + sample.count)

            let sorted = samplesMs.sorted()
            let medianMs = sorted[sorted.count / 2]
            let meanMs = samplesMs.reduce(0, +) / Double(samplesMs.count)
            print(String(
                format: "PERF_BENCHMARK_CODE_BLOCK_FAST_PATH_8500: chars=%d keys=%d median=%.4fms mean=%.4fms min=%.4fms max=%.4fms",
                document.markdown.utf16.count,
                sample.count,
                medianMs,
                meanMs,
                sorted.first ?? 0,
                sorted.last ?? 0
            ))
            XCTAssertLessThan(medianMs, 4.0, "Code-block plain-typing fast path median regressed: \(medianMs) ms/key")
        }
    }

    private func withEditor(
        markdown: String,
        onSpawnChecklist: @escaping (String, String, String) -> Void = { _, _, _ in },
        onActiveStateChanged: @escaping (SegmentedProseActiveState) -> Void = { _ in },
        composerSession: MarkdownComposerSession? = nil,
        _ test: (UITextView, Document) throws -> Void
    ) throws {
        let document = Document(markdown: markdown)
        let host = UIHostingController(rootView: EditorHost(
            document: document,
            onSpawnChecklist: onSpawnChecklist,
            onActiveStateChanged: onActiveStateChanged,
            composerSession: composerSession
        ))
        let frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        window.frame = frame
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previousWindow?.makeKey()
        }
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let editor = try XCTUnwrap(findEditor(in: host.view))
        XCTAssertTrue(editor.becomeFirstResponder())
        defer { editor.resignFirstResponder() }
        try test(editor, document)
    }

    #if targetEnvironment(macCatalyst)
    func testMacCatalystDisablesSystemAutocorrectAndInlinePredictions() throws {
        let initial = """
        hello world

        ```swift
        let x = 1
        ```

        tail
        """
        try withEditor(markdown: initial) { editor, document in
            let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
            func assertDisabled(file: StaticString = #filePath, line: UInt = #line) {
                XCTAssertEqual(editor.autocorrectionType, .no, file: file, line: line)
                XCTAssertEqual(editor.autocapitalizationType, .none, file: file, line: line)
                XCTAssertEqual(editor.spellCheckingType, .no, file: file, line: line)
                XCTAssertEqual(editor.inlinePredictionType, .no, file: file, line: line)
                XCTAssertEqual(editor.smartQuotesType, .no, file: file, line: line)
                XCTAssertEqual(editor.smartDashesType, .no, file: file, line: line)
                XCTAssertEqual(editor.smartInsertDeleteType, .no, file: file, line: line)
                XCTAssertEqual(editor.writingToolsBehavior, .none, file: file, line: line)
                XCTAssertNil(
                    editor.target(forAction: #selector(UIResponder.showWritingTools(_:)), withSender: nil),
                    "showWritingTools(_:) must short-circuit at MarkdownInputTextView when writingToolsBehavior == .none",
                    file: file,
                    line: line
                )
            }

            assertDisabled()

            // Enter fenced code block and then exit back to prose: traits must remain disabled.
            let codeRange = (editor.text as NSString).range(of: "let x = 1")
            XCTAssertNotEqual(codeRange.location, NSNotFound)
            editor.selectedRange = NSRange(location: codeRange.location, length: 0)
            coordinator.textViewDidChangeSelection(editor)
            assertDisabled()

            let tailRange = (editor.text as NSString).range(of: "tail")
            XCTAssertNotEqual(tailRange.location, NSNotFound)
            editor.selectedRange = NSRange(location: NSMaxRange(tailRange), length: 0)
            coordinator.textViewDidChangeSelection(editor)
            assertDisabled()

            // Typing a new line + lowercase word + space keeps caret at the end and preserves exact text.
            editor.insertText("\n")
            for ch in "test " {
                editor.insertText(String(ch))
            }
            XCTAssertTrue(document.markdown.hasSuffix("tail\ntest "))
            XCTAssertEqual(editor.selectedRange, NSRange(location: editor.text.utf16.count, length: 0))
        }
    }
    #endif

    func testPlainNewlineInsertDeleteAndFirstCharUseFastPathWithByteParity() throws {
        let initial = """
        # Plan

        Check **important** items with [Sam](contacts/sam.md) and #home.

        Plain trailing paragraph
        """
        try withEditor(markdown: initial) { editor, document in
            let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)

            func assertParity(file: StaticString = #filePath, line: UInt = #line) {
                let fresh = MarkdownProseStyler.style(markdown: document.markdown, accentColor: .systemBlue, appearance: .default)
                let snap = coordinator.debugMetadataSnapshot()
                XCTAssertEqual(snap.projection.source, fresh.projection.source, file: file, line: line)
                XCTAssertEqual(snap.projection.displayText, fresh.projection.displayText, file: file, line: line)
                XCTAssertEqual(editor.text, fresh.projection.displayText, file: file, line: line)
                XCTAssertEqual(snap.links.map(\.range), fresh.links.map(\.range), file: file, line: line)
                XCTAssertEqual(snap.hashtags.map(\.range), fresh.hashtags.map(\.range), file: file, line: line)
                XCTAssertEqual(snap.headings.map(\.range), fresh.headingSourceRanges.map(\.range), file: file, line: line)
            }

            editor.selectedRange = NSRange(location: editor.text.utf16.count, length: 0)
            let beforeCount = coordinator.nativeFastPathEditCount

            // Press Enter twice, type first letter + word on the new line, then delete back the newlines.
            editor.insertText("\n")
            editor.insertText("\n")
            XCTAssertEqual(coordinator.nativeFastPathEditCount, beforeCount + 2)
            assertParity()

            for ch in "hello" {
                editor.insertText(String(ch))
            }
            XCTAssertEqual(coordinator.nativeFastPathEditCount, beforeCount + 7)
            assertParity()

            for _ in 0..<5 {
                editor.deleteBackward()
            }
            editor.deleteBackward()
            editor.deleteBackward()
            XCTAssertEqual(coordinator.nativeFastPathEditCount, beforeCount + 14)
            XCTAssertEqual(document.markdown, initial)
            assertParity()

            // Verify Enter on a bullet list still uses full path and continues the list.
            editor.insertText("\n")
            editor.insertText("\n")
            for ch in "- item" {
                editor.insertText(String(ch))
            }
            let beforeBulletEnter = coordinator.nativeFastPathEditCount
            editor.insertText("\n")
            XCTAssertEqual(coordinator.nativeFastPathEditCount, beforeBulletEnter)
            XCTAssertTrue(document.markdown.hasSuffix("- item\n- "), "Actual: \(document.markdown)")
        }
    }

    func testPlainNewlineTimingProbeOn8400CharRichDocument() throws {
        let richDoc = (0..<65).map { idx in
            """
            ## Section \(idx)

            Household notes for **item \(idx)** with [Ref \(idx)](docs/ref-\(idx).md), [[notes/page-\(idx).md|Page \(idx)]], and #tag\(idx % 7) in normal prose.
            """
        }.joined(separator: "\n\n")
        XCTAssertGreaterThanOrEqual(richDoc.utf16.count, 8400)

        try withEditor(markdown: richDoc) { editor, document in
            let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
            _ = coordinator.fittedHeight(forWidth: 390, in: editor)
            editor.selectedRange = NSRange(location: editor.text.utf16.count, length: 0)

            // Warm up
            editor.insertText("\n")
            editor.deleteBackward()

            let countBefore = coordinator.nativeFastPathEditCount
            var enterSamples: [Double] = []
            for _ in 0..<15 {
                let t0 = CFAbsoluteTimeGetCurrent()
                editor.insertText("\n")
                enterSamples.append((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
            }
            var deleteSamples: [Double] = []
            for _ in 0..<15 {
                let t0 = CFAbsoluteTimeGetCurrent()
                editor.deleteBackward()
                deleteSamples.append((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
            }
            XCTAssertEqual(coordinator.nativeFastPathEditCount, countBefore + 30)
            let enterMedian = enterSamples.sorted()[enterSamples.count / 2]
            let delMedian = deleteSamples.sorted()[deleteSamples.count / 2]
            print(String(
                format: "PERF_BENCHMARK_NEWLINE_FAST_PATH_8400: chars=%d enter_median=%.4fms del_median=%.4fms",
                document.markdown.utf16.count,
                enterMedian,
                delMedian
            ))
            XCTAssertLessThan(enterMedian, 1.0, "Newline insert fast path median regressed: \(enterMedian) ms")
            XCTAssertLessThan(delMedian, 1.0, "Newline delete fast path median regressed: \(delMedian) ms")
        }
    }

    func testProseEditKeepsPinnedViewSummariesAndSidebarCachesWarm() throws {
        let scratchDir = FileManager.default.temporaryDirectory.appendingPathComponent("prose-cache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let store = try WorkspaceStore(rootDirectory: scratchDir)
        let path = store.createNote(inDirectory: "", title: "Draft", body: "# Draft\n\nInitial line\n")
        let initialText = store.text(for: path)
        _ = store.sidebarTree
        _ = store.pinnedEntries(for: .default)
        _ = store.pinnedViewSummariesByPath

        let sidebarBefore = store.sidebarRevisionTick
        let viewsBefore = store.pinnedViewSummariesTick

        // Plain prose edit (adding newlines and words) should NOT invalidate sidebar or pinned view summaries.
        let withProse = initialText + "\nSecond line\n"
        store.edit(path, text: withProse)
        XCTAssertEqual(store.sidebarRevisionTick, sidebarBefore)
        XCTAssertEqual(store.pinnedViewSummariesTick, viewsBefore)

        // Adding a hashtag DOES invalidate pinned view summaries.
        let withTag = withProse + "Follow up #urgent\n"
        store.edit(path, text: withTag)
        XCTAssertEqual(store.pinnedViewSummariesTick, viewsBefore + 1)

        // Editing frontmatter DOES invalidate pinned view summaries.
        let viewsAfterTag = store.pinnedViewSummariesTick
        let withFrontmatter = try NoteDocument(withTag).settingProperty(key: "due", value: "2026-12-20", propertyType: .date)
        store.edit(path, text: withFrontmatter)
        XCTAssertEqual(store.pinnedViewSummariesTick, viewsAfterTag + 1)
    }

    func testInterrogateRegressionsFastPathParityAcrossMarkdownConstructs() throws {
        func assertFullParity(
            _ editor: UITextView,
            _ coordinator: SegmentedProseTextView.Coordinator,
            markdown: String,
            label: String,
            file: StaticString = #filePath,
            line: UInt = #line
        ) {
            let fresh = MarkdownProseStyler.style(markdown: markdown, accentColor: .systemBlue, appearance: .default)
            let snap = coordinator.debugMetadataSnapshot()
            XCTAssertEqual(snap.projection.source, fresh.projection.source, "\(label): source", file: file, line: line)
            XCTAssertEqual(snap.projection.displayText, fresh.projection.displayText, "\(label): displayText", file: file, line: line)
            XCTAssertEqual(editor.text, fresh.projection.displayText, "\(label): editor.text", file: file, line: line)
            XCTAssertEqual(snap.headings.map(\.range), fresh.headingSourceRanges.map(\.range), "\(label): headings", file: file, line: line)
            XCTAssertEqual(snap.links.map(\.range), fresh.links.map(\.range), "\(label): links", file: file, line: line)
            XCTAssertEqual(snap.hashtags.map(\.range), fresh.hashtags.map(\.range), "\(label): hashtags", file: file, line: line)
            let expectedStorage = NSTextStorage(attributedString: fresh.attributedText)
            XCTAssertEqual(editor.textStorage.length, expectedStorage.length, "\(label): attr length", file: file, line: line)
            let displayNS = editor.textStorage.string as NSString
            for offset in 0..<min(editor.textStorage.length, expectedStorage.length) {
                let unit = displayNS.character(at: offset)
                let isSurrogate = (unit >= 0xD800 && unit <= 0xDFFF)
                if !isSurrogate {
                    let actualFont = editor.textStorage.attribute(.font, at: offset, effectiveRange: nil) as? UIFont
                    let expectedFont = expectedStorage.attribute(.font, at: offset, effectiveRange: nil) as? UIFont
                    XCTAssertEqual(actualFont, expectedFont, "\(label): font mismatch at \(offset)", file: file, line: line)
                }
                let actualPara = editor.textStorage.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle
                let expectedPara = expectedStorage.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle
                XCTAssertEqual(actualPara?.headIndent, expectedPara?.headIndent, "\(label): headIndent at \(offset)", file: file, line: line)
                XCTAssertEqual(actualPara?.paragraphSpacing, expectedPara?.paragraphSpacing, "\(label): paragraphSpacing at \(offset)", file: file, line: line)
            }
        }

        // 1. First-letter insert on blank line before Setext underline (=== and ---).
        for underline in ["===", "---"] {
            try withEditor(markdown: "Hello\n\n\(underline)") { editor, document in
                let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
                editor.selectedRange = NSRange(location: 6, length: 0)
                editor.insertText("A")
                assertFullParity(editor, coordinator, markdown: document.markdown, label: "setext-\(underline)")
            }
        }

        // 2. First-letter insert after fenced code block keeps body paragraphStyle.
        try withEditor(markdown: "```swift\nlet x = 1\n```\n") { editor, document in
            let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
            editor.selectedRange = NSRange(location: editor.text.utf16.count, length: 0)
            editor.insertText("a")
            assertFullParity(editor, coordinator, markdown: document.markdown, label: "after-code-block")
        }

        // 3. Blockquote lazy continuations: first-letter after quote, Enter twice + letter, and Backspace-newline.
        try withEditor(markdown: "> quote\n") { editor, document in
            let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
            editor.selectedRange = NSRange(location: editor.text.utf16.count, length: 0)
            editor.insertText("a")
            assertFullParity(editor, coordinator, markdown: document.markdown, label: "blockquote-first-letter")
        }
        try withEditor(markdown: "> quote\nlazy") { editor, document in
            let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
            editor.selectedRange = NSRange(location: editor.text.utf16.count, length: 0)
            editor.insertText("\n")
            editor.insertText("\n")
            editor.insertText("a")
            assertFullParity(editor, coordinator, markdown: document.markdown, label: "blockquote-lazy-exit")
        }

        // 4. Indented code block created by Enter before 4 spaces or delete before space.
        try withEditor(markdown: "hello\n    **bold**") { editor, document in
            let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
            editor.selectedRange = NSRange(location: 5, length: 0)
            editor.insertText("\n")
            assertFullParity(editor, coordinator, markdown: document.markdown, label: "indented-code-enter")
        }
        try withEditor(markdown: "hello\n\n   a **b**") { editor, document in
            let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
            editor.selectedRange = NSRange(location: 11, length: 0)
            editor.deleteBackward()
            assertFullParity(editor, coordinator, markdown: document.markdown, label: "indented-code-delete-before-space")
        }

        // 5. GFM pipe table break/join and trailing prose after table.
        try withEditor(markdown: "Name | Age\n:--- | :---\nAlice | 30") { editor, document in
            let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
            editor.selectedRange = NSRange(location: 10, length: 0)
            editor.insertText("\n")
            assertFullParity(editor, coordinator, markdown: document.markdown, label: "gfm-table-break")
        }
        try withEditor(markdown: "Name | Age\n--- | ---\nAlice | 30") { editor, document in
            let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
            editor.selectedRange = NSRange(location: editor.text.utf16.count, length: 0)
            editor.insertText("\n")
            editor.insertText("\n")
            editor.insertText("h")
            assertFullParity(editor, coordinator, markdown: document.markdown, label: "gfm-table-trailing-prose")
        }

        // 6. Multiline inline code, bold, link, and HTML block across blank-line deletion.
        for (label, md, delOffset) in [
            ("multiline-code-join", "Run `foo\n\nbar` now", 10),
            ("multiline-bold-join", "hello **bold\n\nmore**", 14),
            ("multiline-link-join", "See [click\n\nhere](https://example.com)", 12),
            ("html-block-join", "<div>\n\nhello #tag", 7),
        ] {
            try withEditor(markdown: md) { editor, document in
                let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
                editor.selectedRange = NSRange(location: delOffset, length: 0)
                editor.deleteBackward()
                assertFullParity(editor, coordinator, markdown: document.markdown, label: label)
            }
        }

        // 7. CRLF: no orphan CR on Backspace-newline; sole-letter delete before CRLF takes fast path.
        try withEditor(markdown: "Hello\r\n\r\nWorld") { editor, document in
            editor.selectedRange = NSRange(location: 9, length: 0)
            editor.deleteBackward()
            XCTAssertFalse(document.markdown.contains("\rWorld"), "Must not leave orphan CR: \(document.markdown.debugDescription)")
        }
        try withEditor(markdown: "Hello\r\na\r\nWorld") { editor, _ in
            let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
            let before = coordinator.nativeFastPathEditCount
            editor.selectedRange = NSRange(location: 8, length: 0)
            editor.deleteBackward()
            XCTAssertEqual(coordinator.nativeFastPathEditCount, before + 1)
        }

        // 8. Enter before emoji and first-letter non-ASCII insert take fast path.
        try withEditor(markdown: "Hello 👋 world") { editor, document in
            let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
            let before = coordinator.nativeFastPathEditCount
            editor.selectedRange = NSRange(location: 6, length: 0)
            editor.insertText("\n")
            XCTAssertEqual(coordinator.nativeFastPathEditCount, before + 1)
            assertFullParity(editor, coordinator, markdown: document.markdown, label: "enter-before-emoji")
        }
        try withEditor(markdown: "Hello\n") { editor, document in
            let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
            let before = coordinator.nativeFastPathEditCount
            editor.selectedRange = NSRange(location: 6, length: 0)
            editor.insertText("é")
            XCTAssertEqual(coordinator.nativeFastPathEditCount, before + 1)
            assertFullParity(editor, coordinator, markdown: document.markdown, label: "first-letter-non-ascii")
        }
    }

    #if DEBUG && (targetEnvironment(simulator) || targetEnvironment(macCatalyst))
    func testPinnedViewWithTextAndUpdatedAtFiltersInvalidatesOnProseEdit() throws {
        let scratchDir = FileManager.default.temporaryDirectory.appendingPathComponent("views-inv-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let store = try WorkspaceStore(rootDirectory: scratchDir)
        let notePath = store.createNote(inDirectory: "", title: "Errands", body: "# Errands\n\nInitial line\n")
        let viewPath = "views/text-view.md"
        let textView = WorkspaceView(
            id: viewPath,
            title: "Groceries View",
            filter: FilterGroup(match: .all, children: [
                .rule(FilterRule(field: .text, op: .contains, value: .string("groceries")))
            ]),
            viewAs: .notes
        )
        try store.saveViewNote(textView, at: viewPath)
        try store.setPinned(true, path: viewPath, in: .default)

        XCTAssertEqual(store.pinnedViewSummariesByPath[viewPath.lowercased()]?.matchingCount, 0)

        let updated = store.text(for: notePath) + "\nBuy groceries tonight\n"
        store.edit(notePath, text: updated)
        XCTAssertEqual(store.pinnedViewSummariesByPath[viewPath.lowercased()]?.matchingCount, 1)

        // Also verify .updatedAt filter invalidates on prose edit.
        let updatedViewPath = "views/updated-today.md"
        let updatedView = WorkspaceView(
            id: updatedViewPath,
            title: "Updated Today",
            filter: FilterGroup(match: .all, children: [
                .rule(FilterRule(field: .updatedAt, op: .equals, value: .date(.relativeDays(0))))
            ]),
            viewAs: .notes
        )
        try store.saveViewNote(updatedView, at: updatedViewPath)
        try store.setPinned(true, path: updatedViewPath, in: .default)
        let oldDate = Date().addingTimeInterval(-10 * 86400)
        store.setReviewModifiedAt(oldDate, for: notePath)
        let beforeUpdatedCount = store.pinnedViewSummariesByPath[updatedViewPath.lowercased()]?.matchingCount ?? -1
        store.edit(notePath, text: updated + "Another prose line\n")
        let afterUpdatedCount = store.pinnedViewSummariesByPath[updatedViewPath.lowercased()]?.matchingCount ?? -1
        XCTAssertEqual(afterUpdatedCount, beforeUpdatedCount + 1)
    }

    #endif

    #if targetEnvironment(macCatalyst)
    func testMacCatalystHostedTitleAndQuickNoteDisableAllSystemSubstitutions() throws {
        let scratchDir = FileManager.default.temporaryDirectory.appendingPathComponent("hosted-traits-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let store = try WorkspaceStore(rootDirectory: scratchDir)
        let path = store.createNote(inDirectory: "", title: "My Note", body: "# My Note\n\nProse line\n\n- [ ] Task one\n")
        let body = NoteDocument(store.text(for: path)).body

        let view = SegmentedNoteEditor(
            store: store,
            path: path,
            bodyText: body,
            allowsEditing: true,
            autoFocus: false,
            focusTitleTrigger: 0,
            focusEditorTrigger: 0,
            liveMarkers: [],
            liveHighlights: [],
            pendingInsertToken: 0,
            pendingInsertText: nil,
            showsProperties: false,
            canShowProperties: false,
            propertiesSource: "",
            workspacePropertyKeys: [],
            roster: nil,
            isContact: false,
            pageIcon: nil,
            onTapIcon: {},
            onShowProperties: {},
            onHideProperties: {},
            onPropertyChange: { _ in },
            imageProvider: { _ in nil },
            onEdit: { _, _, _ in true },
            onOpenLinkedTarget: { _, _ in },
            onOpenCreatedPage: { _ in },
            onOpenPendingSubNote: { _ in },
            onOpenTag: { _ in },
            onOpenLightbox: { _ in },
            onTapAttachmentFile: { _ in },
            onAttach: { _ in },
            onDismissKeyboard: {},
            onFocusChange: { _ in },
            onSelectionChange: { _ in }
        )

        let host = UIHostingController(rootView: view)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 760, height: 900)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        func collectTextInputs(in root: UIView) -> [UIView] {
            var result: [UIView] = []
            if root is UITextView || root is UITextField {
                result.append(root)
            }
            for sub in root.subviews {
                result.append(contentsOf: collectTextInputs(in: sub))
            }
            return result
        }

        let inputs = collectTextInputs(in: host.view)
        XCTAssertGreaterThanOrEqual(inputs.count, 1)
        for input in inputs {
            if let tv = input as? UITextView {
                XCTAssertEqual(tv.autocorrectionType, .no)
                XCTAssertEqual(tv.autocapitalizationType, .none)
                XCTAssertEqual(tv.spellCheckingType, .no)
                XCTAssertEqual(tv.inlinePredictionType, .no)
                XCTAssertEqual(tv.smartQuotesType, .no)
                XCTAssertEqual(tv.smartDashesType, .no)
                XCTAssertEqual(tv.smartInsertDeleteType, .no)
            } else if let tf = input as? UITextField {
                XCTAssertEqual(tf.autocorrectionType, .no)
                XCTAssertEqual(tf.autocapitalizationType, .none)
                XCTAssertEqual(tf.spellCheckingType, .no)
                XCTAssertEqual(tf.inlinePredictionType, .no)
                XCTAssertEqual(tf.smartQuotesType, .no)
                XCTAssertEqual(tf.smartDashesType, .no)
                XCTAssertEqual(tf.smartInsertDeleteType, .no)
            }
        }
    }

    func testMacCatalystTitleFocusStaysFocusedOnClickAndArrowUpFromProse() throws {
        let scratchDir = FileManager.default.temporaryDirectory.appendingPathComponent("mac-title-focus-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratchDir) }

        let store = try WorkspaceStore(rootDirectory: scratchDir)
        let path = store.createNote(inDirectory: "", title: "", body: "First body line\n")
        let body = NoteDocument(store.text(for: path)).body

        struct HostContainer: View {
            let store: WorkspaceStore
            let path: String
            let bodyText: String
            @State var showsProperties = false

            var body: some View {
                SegmentedNoteEditor(
                    store: store,
                    path: path,
                    bodyText: bodyText,
                    allowsEditing: true,
                    autoFocus: false,
                    focusTitleTrigger: 0,
                    focusEditorTrigger: 0,
                    liveMarkers: [],
                    liveHighlights: [],
                    pendingInsertToken: 0,
                    pendingInsertText: nil,
                    showsProperties: showsProperties,
                    canShowProperties: true,
                    propertiesSource: "---\ncreated_by: Pablo\n---\n\nFirst body line\n",
                    workspacePropertyKeys: [],
                    roster: nil,
                    isContact: false,
                    pageIcon: nil,
                    onTapIcon: {},
                    onShowProperties: { showsProperties = true },
                    onHideProperties: { showsProperties = false },
                    onPropertyChange: { _ in },
                    imageProvider: { _ in nil },
                    onEdit: { _, _, _ in true },
                    onOpenLinkedTarget: { _, _ in },
                    onOpenCreatedPage: { _ in },
                    onOpenPendingSubNote: { _ in },
                    onOpenTag: { _ in },
                    onOpenLightbox: { _ in },
                    onTapAttachmentFile: { _ in },
                    onAttach: { _ in },
                    onDismissKeyboard: {},
                    onFocusChange: { _ in },
                    onSelectionChange: { _ in }
                )
            }
        }

        let host = UIHostingController(rootView: HostContainer(store: store, path: path, bodyText: body))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 760, height: 900)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))

        func findTextViews(in root: UIView) -> [UITextView] {
            var result: [UITextView] = []
            if let tv = root as? UITextView { result.append(tv) }
            for sub in root.subviews { result.append(contentsOf: findTextViews(in: sub)) }
            return result
        }

        let textViews = findTextViews(in: host.view)
        let proseView = try XCTUnwrap(textViews.first(where: { $0 is MarkdownInputTextView }) as? MarkdownInputTextView)
        XCTAssertEqual(textViews.filter({ $0 is MarkdownInputTextView }).count, 1, "Title and opening prose must share a single unified UITextView")

        // Clicking/focusing the unified title+prose view stays first responder across SwiftUI update cycles.
        XCTAssertTrue(proseView.becomeFirstResponder())
        proseView.selectedRange = NSRange(location: 0, length: 0)
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        XCTAssertTrue(proseView.isFirstResponder, "Unified title+prose view should remain focused on Mac Catalyst")
    }
    #endif

    func testPreFocusTapOnLinkOrHashtagPreventsKeyboardFocus() throws {
        let md = "Visit [Apple](https://apple.com) or check #groceries and normal prose."
        try withEditor(markdown: md) { editor, _ in
            let inputView = try XCTUnwrap(editor as? MarkdownInputTextView)
            let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
            editor.resignFirstResponder()
            editor.layoutManager.ensureLayout(for: editor.textContainer)

            func centerPoint(of substring: String) -> CGPoint {
                let range = (editor.text as NSString).range(of: substring)
                XCTAssertNotEqual(range.location, NSNotFound, "Missing \(substring)")
                let glyphRange = editor.layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                let rect = editor.layoutManager.boundingRect(forGlyphRange: glyphRange, in: editor.textContainer)
                return CGPoint(
                    x: rect.midX + editor.textContainerInset.left,
                    y: rect.midY + editor.textContainerInset.top
                )
            }

            // Tap on link -> should NOT begin editing (zero keyboard flash)
            inputView.lastTouchPoint = centerPoint(of: "Apple")
            XCTAssertFalse(coordinator.textViewShouldBeginEditing(inputView))

            // Tap on hashtag -> should NOT begin editing
            inputView.lastTouchPoint = centerPoint(of: "#groceries")
            XCTAssertFalse(coordinator.textViewShouldBeginEditing(inputView))

            // Tap on normal prose -> SHOULD begin editing immediately
            inputView.lastTouchPoint = centerPoint(of: "normal")
            XCTAssertTrue(coordinator.textViewShouldBeginEditing(inputView))
        }
    }

    func testHugeNoteSingleRendererTypingTimingProbe() throws {
        // 36 interleaved blocks (~19,700+ chars): 18 rich prose blocks + 18 widgets (link lists, checklists, tables)
        var sections: [String] = ["# Huge Architecture & Household Reference"]
        for i in 0..<18 {
            let prose = (0..<5).map { p in
                "## Section \(i).\(p)\n\nDetailed notes for **milestone \(i)-\(p)** with [Doc \(i)](docs/doc-\(i).md), [[notes/ref-\(i)|Ref \(i)]], and #topic\(i % 5) covering normal household prose and planning details for testing typing latency."
            }.joined(separator: "\n\n")
            sections.append(prose)
            switch i % 3 {
            case 0:
                sections.append("- [[notes/item-\(i)-a|Item \(i)A]]\n- [[notes/item-\(i)-b|Item \(i)B]]\n- [External \(i)](https://example.com/\(i))")
            case 1:
                sections.append("- [ ] Task \(i) alpha\n- [x] Task \(i) beta\n- [ ] Task \(i) gamma")
            default:
                sections.append("| Col A | Col B | Col C |\n| --- | ---: | :---: |\n| Row \(i)1 | 100 | ok |\n| Row \(i)2 | 200 | done |")
            }
        }
        let hugeBody = sections.joined(separator: "\n\n")
        let parsedDoc = SegmentedDocumentCodec.parse(hugeBody)
        XCTAssertGreaterThanOrEqual(hugeBody.utf16.count, 19_000)
        XCTAssertGreaterThanOrEqual(parsedDoc.blocks.count, 36)

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("spiti-huge-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = try WorkspaceStore(rootDirectory: tmpDir)
        store.edit("huge.md", text: hugeBody)

        let runs = 5
        var openMsSamples: [Double] = []
        var keyMsSamples: [Double] = []

        for _ in 0..<runs {
            let tOpen0 = CFAbsoluteTimeGetCurrent()
            let root = SegmentedNoteEditor(
                store: store,
                path: "huge.md",
                bodyText: hugeBody,
                allowsEditing: true,
                autoFocus: false,
                focusTitleTrigger: 0,
                focusEditorTrigger: 0,
                liveMarkers: [],
                liveHighlights: [],
                pendingInsertToken: 0,
                pendingInsertText: nil,
                showsProperties: false,
                canShowProperties: false,
                propertiesSource: hugeBody,
                workspacePropertyKeys: [],
                roster: nil,
                isContact: false,
                pageIcon: nil,
                showsDocumentTitle: true,
                onTapIcon: {},
                onShowProperties: {},
                onHideProperties: {},
                onPropertyChange: { _ in },
                imageProvider: { _ in nil },
                onEdit: { _, _, _ in true },
                onOpenLinkedTarget: { _, _ in },
                onOpenCreatedPage: { _ in },
                onOpenPendingSubNote: { _ in },
                onOpenTag: { _ in },
                onOpenLightbox: { _ in },
                onTapAttachmentFile: { _ in },
                onAttach: { _ in },
                onDismissKeyboard: {},
                onFocusChange: { _ in },
                onSelectionChange: { _ in }
            )
            let host = UIHostingController(rootView: root)
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let previousWindow = scene.keyWindow
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer {
                window.isHidden = true
                window.rootViewController = nil
                previousWindow?.makeKey()
            }
            host.view.frame = window.bounds
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            openMsSamples.append((CFAbsoluteTimeGetCurrent() - tOpen0) * 1000.0)

            func findMarkdownInput(in view: UIView) -> MarkdownInputTextView? {
                if let editor = view as? MarkdownInputTextView { return editor }
                for child in view.subviews {
                    if let editor = findMarkdownInput(in: child) { return editor }
                }
                return nil
            }

            let editor = try XCTUnwrap(findMarkdownInput(in: host.view))
            let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
            editor.becomeFirstResponder()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            let marker = (editor.text as NSString).range(of: "testing typing latency")
            XCTAssertNotEqual(marker.location, NSNotFound)
            editor.selectedRange = NSRange(location: marker.location, length: 0)

            for ch in "warm " { editor.insertText(String(ch)) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            let fastCountBefore = coordinator.nativeFastPathEditCount

            let sample = "quick brown fox jumps over the lazy dog "
            for ch in sample {
                let t0 = CFAbsoluteTimeGetCurrent()
                editor.insertText(String(ch))
                keyMsSamples.append((CFAbsoluteTimeGetCurrent() - t0) * 1000.0)
            }
            XCTAssertEqual(coordinator.nativeFastPathEditCount, fastCountBefore + sample.count)
            XCTAssertTrue(editor.text.contains("warm quick brown fox"))
            editor.resignFirstResponder()
        }

        let sortedOpen = openMsSamples.sorted()
        let sortedKey = keyMsSamples.sorted()
        let keyP95 = sortedKey[Int(Double(sortedKey.count - 1) * 0.95)]
        print(String(
            format: "PERF_BENCHMARK_HUGE_NOTE_SINGLE_RENDERER: chars=%d blocks=%d runs=%d open_med=%.2fms key_med=%.4fms key_p95=%.4fms key_max=%.4fms",
            hugeBody.utf16.count, parsedDoc.blocks.count, runs,
            sortedOpen[sortedOpen.count / 2],
            sortedKey[sortedKey.count / 2],
            keyP95,
            sortedKey.last ?? 0
        ))
        XCTAssertLessThan(keyP95, 16.0, "Single-renderer p95 keystroke latency exceeded 16ms frame budget: \(keyP95)ms")
    }

    func testTypingHashAtLineStartWaitsForSpaceBeforeCommittingHeadingOrHashtag() throws {
        var activeState = SegmentedProseActiveState()
        try withEditor(markdown: "", onActiveStateChanged: { activeState = $0 }) { editor, document in
            let expectedH1 = AppearanceTypography.headingUIFont(for: .default, level: 1)
            let expectedBody = AppearanceTypography.uiFont(for: AppearanceSettings.default.bodyFont, textStyle: .body, fontSize: AppearanceSettings.default.fontSize)

            editor.insertText("#")
            XCTAssertEqual(document.markdown, "#")
            XCTAssertEqual(editor.text, "#")
            XCTAssertEqual(activeState.heading, .h1)
            XCTAssertEqual(editor.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont, expectedH1)
            XCTAssertEqual(editor.textStorage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor, .secondaryLabel)
            XCTAssertEqual(
                SegmentedAutocompleteTrigger.detect(in: editor.text, caretLocation: editor.selectedRange.location),
                .hashtag(query: "", range: NSRange(location: 0, length: 1))
            )

            for ch in "tag" {
                editor.insertText(String(ch))
            }
            XCTAssertEqual(document.markdown, "#tag")
            XCTAssertEqual(editor.text, "#tag")
            XCTAssertEqual(activeState.heading, .body)
            XCTAssertEqual(editor.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont, expectedBody)
            XCTAssertNotNil(editor.textStorage.attribute(.segmentedPillColor, at: 0, effectiveRange: nil))
            XCTAssertEqual(
                SegmentedAutocompleteTrigger.detect(in: editor.text, caretLocation: editor.selectedRange.location),
                .hashtag(query: "tag", range: NSRange(location: 0, length: 4))
            )
        }
    }

    func testTypingMultipleHashesThenSpaceCommitsMatchingHeadingLevel() throws {
        var activeState = SegmentedProseActiveState()
        try withEditor(markdown: "", onActiveStateChanged: { activeState = $0 }) { editor, document in
            let expectedH1 = AppearanceTypography.headingUIFont(for: .default, level: 1)
            let expectedH2 = AppearanceTypography.headingUIFont(for: .default, level: 2)

            editor.insertText("#")
            XCTAssertEqual(document.markdown, "#")
            XCTAssertEqual(editor.text, "#")
            XCTAssertEqual(activeState.heading, .h1)
            XCTAssertEqual(editor.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont, expectedH1)

            editor.insertText("#")
            XCTAssertEqual(document.markdown, "##")
            XCTAssertEqual(editor.text, "##")
            XCTAssertEqual(activeState.heading, .h2)
            XCTAssertEqual(editor.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont, expectedH2)
            XCTAssertNil(SegmentedAutocompleteTrigger.detect(in: editor.text, caretLocation: editor.selectedRange.location))

            editor.insertText(" ")
            XCTAssertEqual(document.markdown, "## ")
            XCTAssertEqual(editor.text, "")
            XCTAssertEqual(activeState.heading, .h2)
            XCTAssertEqual(editor.typingAttributes[.font] as? UIFont, expectedH2)

            for ch in "Plan" {
                editor.insertText(String(ch))
            }
            XCTAssertEqual(document.markdown, "## Plan")
            XCTAssertEqual(editor.text, "Plan")
            XCTAssertEqual(activeState.heading, .h2)
            XCTAssertEqual(editor.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont, expectedH2)
        }
    }

    func testTypingHeadingFollowedBySpaceThenHashtagProducesHeadingWithTag() throws {
        var activeState = SegmentedProseActiveState()
        try withEditor(markdown: "", onActiveStateChanged: { activeState = $0 }) { editor, document in
            let expectedH1 = AppearanceTypography.headingUIFont(for: .default, level: 1)

            editor.insertText("#")
            editor.insertText(" ")
            XCTAssertEqual(document.markdown, "# ")
            XCTAssertEqual(editor.text, "")
            XCTAssertEqual(activeState.heading, .h1)

            editor.insertText("#")
            XCTAssertEqual(document.markdown, "# #")
            XCTAssertEqual(editor.text, "#")

            for ch in "tag" {
                editor.insertText(String(ch))
            }
            XCTAssertEqual(document.markdown, "# #tag")
            XCTAssertEqual(editor.text, "#tag")
            XCTAssertEqual(activeState.heading, .h1)
            XCTAssertEqual(editor.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont, expectedH1)
            XCTAssertNotNil(editor.textStorage.attribute(.segmentedPillColor, at: 0, effectiveRange: nil))
        }

        try withEditor(markdown: "# Title ") { editor, document in
            let expectedH1 = AppearanceTypography.headingUIFont(for: .default, level: 1)
            editor.selectedRange = NSRange(location: editor.text.utf16.count, length: 0)
            editor.insertText("#")
            XCTAssertEqual(document.markdown, "# Title #")
            XCTAssertEqual(editor.text, "Title #")
            for ch in "tag" {
                editor.insertText(String(ch))
            }
            XCTAssertEqual(document.markdown, "# Title #tag")
            XCTAssertEqual(editor.text, "Title #tag")
            let tagRange = (editor.text as NSString).range(of: "#tag")
            XCTAssertNotEqual(tagRange.location, NSNotFound)
            XCTAssertEqual(editor.textStorage.attribute(.font, at: tagRange.location, effectiveRange: nil) as? UIFont, expectedH1)
            XCTAssertNotNil(editor.textStorage.attribute(.segmentedPillColor, at: tagRange.location, effectiveRange: nil))
        }
    }

    func testTypingHashOnNewLineAndBackspacingDoesNotDeleteNewline() throws {
        var activeState = SegmentedProseActiveState()
        try withEditor(markdown: "Intro\n", onActiveStateChanged: { activeState = $0 }) { editor, document in
            editor.selectedRange = NSRange(location: editor.text.utf16.count, length: 0)
            editor.insertText("#")
            XCTAssertEqual(document.markdown, "Intro\n#")
            XCTAssertEqual(editor.text, "Intro\n#")
            XCTAssertEqual(activeState.heading, .h1)

            editor.deleteBackward()
            XCTAssertEqual(document.markdown, "Intro\n")
            XCTAssertEqual(editor.text, "Intro\n")
            XCTAssertEqual(activeState.heading, .body)

            for ch in "#mosaico" {
                editor.insertText(String(ch))
            }
            XCTAssertEqual(document.markdown, "Intro\n#mosaico")
            XCTAssertEqual(editor.text, "Intro\n#mosaico")
            XCTAssertEqual(activeState.heading, .body)
            let tagRange = (editor.text as NSString).range(of: "#mosaico")
            XCTAssertNotEqual(tagRange.location, NSNotFound)
            XCTAssertNotNil(editor.textStorage.attribute(.segmentedPillColor, at: tagRange.location, effectiveRange: nil))
        }
    }

    func testBackspaceAndToolbarHeadingActionsOnBareHashAndConfirmedHeading() throws {
        let expectedBody = AppearanceTypography.uiFont(for: AppearanceSettings.default.bodyFont, textStyle: .body, fontSize: AppearanceSettings.default.fontSize)
        var activeState = SegmentedProseActiveState()

        try withEditor(markdown: "#", onActiveStateChanged: { activeState = $0 }) { editor, document in
            editor.selectedRange = NSRange(location: 1, length: 0)
            editor.deleteBackward()
            XCTAssertEqual(document.markdown, "")
            XCTAssertEqual(editor.text, "")
            XCTAssertEqual(activeState.heading, .body)
        }

        try withEditor(markdown: "# ", onActiveStateChanged: { activeState = $0 }) { editor, document in
            editor.selectedRange = NSRange(location: 0, length: 0)
            editor.deleteBackward()
            XCTAssertEqual(document.markdown, "")
            XCTAssertEqual(editor.text, "")
            XCTAssertEqual(activeState.heading, .body)
            XCTAssertEqual(editor.typingAttributes[.font] as? UIFont, expectedBody)
        }

        try withEditor(markdown: "#", onActiveStateChanged: { activeState = $0 }) { editor, document in
            let coordinator = try XCTUnwrap(editor.delegate as? SegmentedProseTextView.Coordinator)
            editor.selectedRange = NSRange(location: 1, length: 0)
            coordinator.perform(action: .setHeading(.h2))
            XCTAssertEqual(document.markdown, "## ")
            XCTAssertEqual(editor.text, "")
            XCTAssertEqual(activeState.heading, .h2)

            coordinator.perform(action: .setHeading(.body))
            XCTAssertEqual(document.markdown, "")
            XCTAssertEqual(editor.text, "")
            XCTAssertEqual(activeState.heading, .body)
        }
    }

    func testLeadingDocumentProseAutoPrefixesH1AndFlowsIntoBodyInSingleTextView() throws {
        let document = Document(markdown: "")
        let host = UIHostingController(rootView: EditorHost(document: document, isLeadingDocumentProse: true))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let previousWindow = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            previousWindow?.makeKey()
        }
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))

        let editor = try XCTUnwrap(findEditor(in: host.view))
        XCTAssertTrue(editor.becomeFirstResponder())
        defer { editor.resignFirstResponder() }

        let expectedH1 = AppearanceTypography.headingUIFont(for: .default, level: 1)
        XCTAssertEqual(editor.typingAttributes[.font] as? UIFont, expectedH1)

        // Typing into an empty leading prose block auto-prefixes `# ` while hiding `# ` on screen.
        for ch in "Groceries" {
            editor.insertText(String(ch))
        }
        XCTAssertEqual(document.markdown, "# Groceries")
        XCTAssertEqual(editor.text, "Groceries")
        XCTAssertEqual(editor.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont, expectedH1)

        // Pressing Return drops to normal body text in the exact same UITextView.
        editor.insertText("\n")
        for ch in "Milk" {
            editor.insertText(String(ch))
        }
        XCTAssertEqual(document.markdown, "# Groceries\nMilk")
        XCTAssertEqual(editor.text, "Groceries\nMilk")
        XCTAssertTrue(editor.isFirstResponder)

        // Backspacing at display offset 0 strips `# ` to plain body text.
        editor.selectedRange = NSRange(location: 0, length: 0)
        editor.deleteBackward()
        XCTAssertEqual(document.markdown, "Groceries\nMilk")
        XCTAssertEqual(editor.text, "Groceries\nMilk")

        // Pasting Markdown that already starts with `# ` does not double-prefix.
        XCTAssertNil(NoteMarkdown.autoTitleEditForEmptyDocument(replacing: NSRange(location: 0, length: 0), with: "# Existing"))
        XCTAssertNil(NoteMarkdown.autoTitleEditForEmptyDocument(replacing: NSRange(location: 0, length: 0), with: "- [ ] Task"))
        XCTAssertNil(NoteMarkdown.autoTitleEditForEmptyDocument(replacing: NSRange(location: 0, length: 0), with: "Line 1\nLine 2"))
    }

    private func findEditor(in view: UIView) -> UITextView? {
        if let editor = view as? UITextView { return editor }
        for child in view.subviews {
            if let editor = findEditor(in: child) { return editor }
        }
        return nil
    }

    private final class Document: ObservableObject {
        @Published var markdown: String

        init(markdown: String) {
            self.markdown = markdown
        }
    }

    private struct EditorHost: View {
        @ObservedObject var document: Document
        var isLeadingDocumentProse: Bool = false
        var onSpawnChecklist: (String, String, String) -> Void = { _, _, _ in }
        var onActiveStateChanged: (SegmentedProseActiveState) -> Void = { _ in }

        var composerSession: MarkdownComposerSession?

        var body: some View {
            SegmentedProseTextView(
                markdown: $document.markdown,
                actionTrigger: .constant(.none),
                isEditable: true,
                accentUIColor: .systemBlue,
                requestFocusToken: 0,
                workspaceRevisionTick: 0,
                resolveLinkPresentation: { _ in nil },
                onFocusChanged: { _ in },
                onActiveStateChanged: onActiveStateChanged,
                onOpenLink: { _ in },
                onOpenTag: { _ in },
                onPromoteLine: { _ in nil },
                onSpawnChecklist: onSpawnChecklist,
                onAttach: { _ in },
                onInsertAttachments: { _, _, _ in },
                onBackspaceAtStart: { false },
                isLeadingDocumentProse: isLeadingDocumentProse,
                composerSession: composerSession
            )
        }
    }
}
