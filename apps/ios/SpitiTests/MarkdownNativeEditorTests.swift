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

    private func withEditor(markdown: String, _ test: (UITextView, Document) throws -> Void) throws {
        let document = Document(markdown: markdown)
        let host = UIHostingController(rootView: EditorHost(document: document))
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
                onSpawnChecklist: { _, _, _ in },
                onInsertPhoto: {},
                onPasteImage: { _ in },
                onBackspaceAtStart: { false }
            )
        }
    }
}
