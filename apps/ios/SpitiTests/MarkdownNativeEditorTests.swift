import SwiftUI
import UIKit
import XCTest
@testable import Spiti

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

    private func withEditor(
        markdown: String,
        onSpawnChecklist: @escaping (String, String, String) -> Void = { _, _, _ in },
        _ test: (UITextView, Document) throws -> Void
    ) throws {
        let document = Document(markdown: markdown)
        let host = UIHostingController(rootView: EditorHost(document: document, onSpawnChecklist: onSpawnChecklist))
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
        var onSpawnChecklist: (String, String, String) -> Void = { _, _, _ in }

        var body: some View {
            SegmentedProseTextView(
                markdown: $document.markdown,
                actionTrigger: .constant(.none),
                isEditable: true,
                accentUIColor: .systemBlue,
                requestFocusToken: 0,
                workspaceRevisionTick: 0,
                resolveLinkedEntry: { _ in nil },
                onFocusChanged: { _ in },
                onActiveStateChanged: { _ in },
                onOpenLink: { _ in },
                onOpenTag: { _ in },
                onPromoteLine: { _ in nil },
                onSpawnChecklist: onSpawnChecklist,
                onInsertPhoto: {},
                onPasteImage: { _ in },
                onBackspaceAtStart: { false }
            )
        }
    }
}
