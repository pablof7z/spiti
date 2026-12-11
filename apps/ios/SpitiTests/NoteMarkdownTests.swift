import Foundation
import SwiftUI
import UIKit
import XCTest
@testable import Spiti

final class NoteMarkdownTests: XCTestCase {
    @MainActor
    func testListMarkerGutterKeepsFirstAndWrappedLinesAligned() throws {
        for prefix in ["- ", "  - ", "\t- ", "    - [ ] ", "    - [x] "] {
            let editor = MarkdownTextView(frame: CGRect(x: 0, y: 0, width: 250, height: 300))
            editor.textContainer.lineFragmentPadding = 0
            editor.text = prefix + "Pack a warm jacket, some dry socks, and a flashlight for the evening walk."
            let presentation = MarkdownPresentation()
            let layout = editor.layoutManager
            layout.delegate = presentation
            presentation.update(editor, sourcePath: "packing.md", focusedListLine: 0)
            layout.ensureLayout(for: editor.textContainer)

            let item = try XCTUnwrap(presentation.document.listItems.first)
            let first = layout.glyphIndexForCharacter(at: item.content.location)
            var firstLine = NSRange()
            let firstFragment = layout.lineFragmentRect(forGlyphAt: first, effectiveRange: &firstLine)
            let next = NSMaxRange(firstLine)
            XCTAssertLessThan(next, layout.numberOfGlyphs, editor.text)
            guard next < layout.numberOfGlyphs else { continue }
            let wrappedFragment = layout.lineFragmentRect(forGlyphAt: next, effectiveRange: nil)

            let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: editor.traitCollection)
            let textColumn = MarkdownPresentation.indentWidth(for: item.indentLevel)
                + MarkdownPresentation.gutterWidth(for: item.kind, font: font)
            let firstX = firstFragment.minX + layout.location(forGlyphAt: first).x
            let wrappedX = wrappedFragment.minX + layout.location(forGlyphAt: next).x
            XCTAssertEqual(firstX, textColumn, accuracy: 0.5, editor.text)
            XCTAssertEqual(wrappedX, firstX, accuracy: 0.5, editor.text)
        }
    }

    @MainActor
    func testWrappedNestedBulletAlignsAtMaximumTextSize() throws {
        let editor = MarkdownTextView(frame: CGRect(x: 0, y: 0, width: 315, height: 600))
        editor.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        editor.updateTraitsIfNeeded()
        XCTAssertEqual(editor.traitCollection.preferredContentSizeCategory, .accessibilityExtraExtraExtraLarge)
        editor.textContainer.lineFragmentPadding = 0
        editor.text = "- [ ] Pack socks\n\t- Warm clothes\n\t\t- [ ] Pack a warm jacket"
        let presentation = MarkdownPresentation()
        let layout = editor.layoutManager
        layout.delegate = presentation
        presentation.update(editor, sourcePath: "packing.md", focusedListLine: nil)
        layout.ensureLayout(for: editor.textContainer)

        let item = try XCTUnwrap(presentation.document.listItems.first { $0.label == "Warm clothes" })
        let first = layout.glyphIndexForCharacter(at: item.content.location)
        let firstFragment = layout.lineFragmentRect(forGlyphAt: first, effectiveRange: nil)
        let wrapped = layout.glyphIndexForCharacter(at: item.content.location + "Warm ".utf16.count)
        let wrappedFragment = layout.lineFragmentRect(forGlyphAt: wrapped, effectiveRange: nil)

        XCTAssertGreaterThan(wrappedFragment.minY, firstFragment.minY)
        XCTAssertEqual(
            firstFragment.minX + layout.location(forGlyphAt: first).x,
            wrappedFragment.minX + layout.location(forGlyphAt: wrapped).x,
            accuracy: 0.5
        )
    }

    @MainActor
    func testEmptyNestedListItemKeepsItsOwnMarkerAndCaretLine() throws {
        for prefix in ["\t- ", "\t- [ ] "] {
            let editor = MarkdownTextView(frame: CGRect(x: 0, y: 0, width: 250, height: 300))
            editor.textContainer.lineFragmentPadding = 0
            editor.text = "- Parent\n" + prefix
            let presentation = MarkdownPresentation()
            let layout = editor.layoutManager
            layout.delegate = presentation
            let item = try XCTUnwrap(NoteMarkdown(editor.text).listItems.last)
            editor.selectedRange = NSRange(location: editor.textStorage.length, length: 0)
            presentation.update(editor, sourcePath: "packing.md", focusedListLine: item.line.location)
            layout.ensureLayout(for: editor.textContainer)

            let marker = layout.glyphIndexForCharacter(at: item.prefix.location)
            let line = layout.lineFragmentUsedRect(forGlyphAt: marker, effectiveRange: nil)
            let parent = layout.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil)
            let font = UIFont.preferredFont(forTextStyle: .body, compatibleWith: editor.traitCollection)
            let caret = editor.caretRect(for: editor.endOfDocument)
            let textColumn = editor.textContainerInset.left + MarkdownPresentation.indentWidth(for: item.indentLevel)
                + MarkdownPresentation.gutterWidth(for: item.kind, font: font)

            XCTAssertGreaterThan(line.minY, parent.minY, editor.text)
            XCTAssertGreaterThan(line.height, 0, editor.text)
            XCTAssertEqual(caret.minY, line.minY + editor.textContainerInset.top, accuracy: 1, editor.text)
            XCTAssertEqual(caret.minX, textColumn, accuracy: 1, editor.text)
        }
    }

    func testBoldPreservesUTF16PositionsAndCanBeRemoved() throws {
        let start = "🥭 ".utf16.count
        let text = "🥭 bring rope"
        let selection = NSRange(location: start, length: 5)
        let bold = try XCTUnwrap(NoteMarkdown(text).boldEdit(at: selection))
        let formatted = applying(bold, to: text)
        XCTAssertEqual(formatted, "🥭 **bring** rope")
        XCTAssertEqual(bold.selection, NSRange(location: start + 2, length: 5))
        let unbold = try XCTUnwrap(NoteMarkdown(formatted).boldEdit(at: bold.selection))
        XCTAssertEqual(applying(unbold, to: formatted), text)
    }

    func testChecklistFormatsAndTogglesOnlyItsState() throws {
        let note = "🥭\nrope"
        let position = "🥭\n".utf16.count
        let checklist = try XCTUnwrap(NoteMarkdown(note).listEdit(.checklist(false), at: NSRange(location: position, length: 0)))
        let text = applying(checklist, to: note)
        XCTAssertEqual(text, "🥭\n- [ ] rope")
        let parsed = NoteMarkdown(text)
        XCTAssertEqual(parsed.listItems.map(\.label), ["rope"])
        let toggle = try XCTUnwrap(parsed.checklistEdit(marker: position, selection: checklist.selection))
        XCTAssertEqual(applying(toggle, to: text), "🥭\n- [x] rope")
        XCTAssertEqual(toggle.selection, checklist.selection)
    }

    func testChecklistCanStartOnBlankLineAndSwitchToBullet() throws {
        let text = "Packing\n"
        let blank = NSRange(location: text.utf16.count, length: 0)
        let add = try XCTUnwrap(NoteMarkdown(text).listEdit(.checklist(false), at: blank))
        let checklist = applying(add, to: text)
        XCTAssertEqual(checklist, "Packing\n- [ ] ")
        let bullet = try XCTUnwrap(NoteMarkdown(checklist).listEdit(.bullet, at: add.selection))
        let bulleted = applying(bullet, to: checklist)
        XCTAssertEqual(bulleted, "Packing\n- ")
        let plain = try XCTUnwrap(NoteMarkdown(bulleted).listEdit(.bullet, at: bullet.selection))
        XCTAssertEqual(applying(plain, to: bulleted), text)
    }

    func testMentionQueryLeavesEmailAndStoredReferenceAlone() throws {
        let source = "🥭 ask @Al"
        let query = try XCTUnwrap(NoteMarkdown(source).mentionQuery(at: NSRange(location: source.utf16.count, length: 0)))
        XCTAssertEqual(query.text, "Al")
        XCTAssertEqual((source as NSString).substring(with: query.range), "@Al")
        let email = "name@example"
        XCTAssertNil(NoteMarkdown(email).mentionQuery(at: NSRange(location: email.utf16.count, length: 0)))
        let stored = "[@Al](household-member:24de3d5d-8019-4cca-9e7a-863f99e6d758)"
        let parsed = NoteMarkdown(stored)
        XCTAssertEqual(parsed.mentionSpans.count, 1)
        XCTAssertNil(parsed.mentionQuery(at: NSRange(location: 4, length: 0)))
    }

    func testDoesNotRenderFormattingInsideLiteralCode() {
        let text = "```md\n- [x] literal\n```\n`**literal**` and **bold**"
        let markdown = NoteMarkdown(text)
        XCTAssertTrue(markdown.listItems.isEmpty)
        XCTAssertEqual(markdown.boldSpans.map { markdown.source.substring(with: $0.range(at: 1)) }, ["bold"])
    }

    func testReturnContinuesAndExitsBulletChecklistAndOrderedLists() throws {
        // Bullet continuation & split
        let bullet = "- Buy milk"
        let split = try XCTUnwrap(NoteMarkdown(bullet).returnEdit(at: NSRange(location: 6, length: 0)))
        XCTAssertEqual(applying(split, to: bullet), "- Buy \n- milk")

        // Checked checklist continues as unchecked
        let checked = "- [x] Done"
        let nextCheck = try XCTUnwrap(NoteMarkdown(checked).returnEdit(at: NSRange(location: checked.utf16.count, length: 0)))
        XCTAssertEqual(applying(nextCheck, to: checked), "- [x] Done\n- [ ] ")

        // Ordered list increments number
        let ordered = "1. First"
        let nextOrdered = try XCTUnwrap(NoteMarkdown(ordered).returnEdit(at: NSRange(location: ordered.utf16.count, length: 0)))
        XCTAssertEqual(applying(nextOrdered, to: ordered), "1. First\n2. ")

        // Empty list item exits list; nested empty item outdents first
        let emptyCheck = "- [ ] "
        let exitEdit = try XCTUnwrap(NoteMarkdown(emptyCheck).returnEdit(at: NSRange(location: emptyCheck.utf16.count, length: 0)))
        XCTAssertEqual(applying(exitEdit, to: emptyCheck), "")

        let nestedEmpty = "  - "
        let outdentEdit = try XCTUnwrap(NoteMarkdown(nestedEmpty).returnEdit(at: NSRange(location: nestedEmpty.utf16.count, length: 0)))
        XCTAssertEqual(applying(outdentEdit, to: nestedEmpty), "- ")
    }

    func testBackspaceAtomicallyRemovesListPrefixesAndMentions() throws {
        let checklist = "- [ ] Milk"
        let removePrefix = try XCTUnwrap(NoteMarkdown(checklist).backspaceEdit(at: NSRange(location: 6, length: 0)))
        XCTAssertEqual(applying(removePrefix, to: checklist), "Milk")

        let mention = "Hi [@Alex](household-member:24de3d5d-8019-4cca-9e7a-863f99e6d758)"
        let removeMention = try XCTUnwrap(NoteMarkdown(mention).backspaceEdit(at: NSRange(location: mention.utf16.count, length: 0)))
        XCTAssertEqual(applying(removeMention, to: mention), "Hi ")
    }

    func testNormalizesCaretOutOfHiddenPrefixesAndSelectsTitle() {
        let text = "Weekend plan\n- [ ] Oats"
        let md = NoteMarkdown(text)
        let prefixMiddle = "Weekend plan\n".utf16.count + 2
        XCTAssertEqual(md.normalizedSelection(NSRange(location: prefixMiddle, length: 0)).location,
                       "Weekend plan\n- [ ] ".utf16.count)
        XCTAssertEqual((text as NSString).substring(with: md.titleSelectionRange()), "Weekend plan")
    }

    func testBackspaceRemovesImageBlockAtomicallyWithoutBreakingMarkdown() throws {
        // After inserting a photo, cursor sits on the line immediately after `![Photo](...)\n`.
        let withTrailingNewline = "Use Contacts.\n![Photo](assets/20261208-b78b2a82.jpg)\n"
        let end = withTrailingNewline.utf16.count
        let edit1 = try XCTUnwrap(
            NoteMarkdown(withTrailingNewline).editForChange(
                in: NSRange(location: end - 1, length: 1),
                replacementText: "",
                currentSelection: NSRange(location: end, length: 0)
            )
        )
        XCTAssertEqual(applying(edit1, to: withTrailingNewline), "Use Contacts.\n")
        XCTAssertEqual(edit1.selection, NSRange(location: "Use Contacts.\n".utf16.count, length: 0))

        // Without trailing newline, cursor at end of `![Photo](...)` also removes the whole image.
        let noTrailingNewline = "Use Contacts.\n![Photo](assets/20261208-b78b2a82.jpg)"
        let end2 = noTrailingNewline.utf16.count
        let edit2 = try XCTUnwrap(
            NoteMarkdown(noTrailingNewline).editForChange(
                in: NSRange(location: end2 - 1, length: 1),
                replacementText: "",
                currentSelection: NSRange(location: end2, length: 0)
            )
        )
        XCTAssertEqual(applying(edit2, to: noTrailingNewline), "Use Contacts.\n")

        // Backspace at start of text line right below an image removes the image block instead of merging behind it.
        let withFollowingText = "Use Contacts.\n![Photo](assets/a.jpg)\nNext line"
        let nextLineStart = "Use Contacts.\n![Photo](assets/a.jpg)\n".utf16.count
        let edit3 = try XCTUnwrap(
            NoteMarkdown(withFollowingText).editForChange(
                in: NSRange(location: nextLineStart - 1, length: 1),
                replacementText: "",
                currentSelection: NSRange(location: nextLineStart, length: 0)
            )
        )
        XCTAssertEqual(applying(edit3, to: withFollowingText), "Use Contacts.\nNext line")

        // Inline image preserves text on the same line.
        let inline = "Look ![Photo](assets/a.jpg)"
        let inlineEnd = inline.utf16.count
        let edit4 = try XCTUnwrap(
            NoteMarkdown(inline).editForChange(
                in: NSRange(location: inlineEnd - 1, length: 1),
                replacementText: "",
                currentSelection: NSRange(location: inlineEnd, length: 0)
            )
        )
        XCTAssertEqual(applying(edit4, to: inline), "Look ")

        // Forward delete right before a photo removes the whole photo block.
        let imgStart = "Use Contacts.\n".utf16.count
        let forwardEdit = try XCTUnwrap(
            NoteMarkdown(withTrailingNewline).editForChange(
                in: NSRange(location: imgStart, length: 1),
                replacementText: "",
                currentSelection: NSRange(location: imgStart, length: 0)
            )
        )
        XCTAssertEqual(applying(forwardEdit, to: withTrailingNewline), "Use Contacts.\n")

        // Typing at the end of a standalone photo without a trailing newline inserts on a new line below.
        let typeBelow = try XCTUnwrap(
            NoteMarkdown(noTrailingNewline).editForChange(
                in: NSRange(location: end2, length: 0),
                replacementText: "Caption",
                currentSelection: NSRange(location: end2, length: 0)
            )
        )
        XCTAssertEqual(applying(typeBelow, to: noTrailingNewline), "Use Contacts.\n![Photo](assets/20261208-b78b2a82.jpg)\nCaption")
    }

    func testBackspaceEditsAndRemovesLinksWithoutBreakingMarkdown() throws {
        // Backspace right after `)` deletes the last character of the visible label, keeping link syntax valid.
        let line = "- [Deliveries and errands](deliveries-and-errands.md)current"
        let linkEnd = "- [Deliveries and errands](deliveries-and-errands.md)".utf16.count
        let edit1 = try XCTUnwrap(
            NoteMarkdown(line).editForChange(
                in: NSRange(location: linkEnd - 1, length: 1),
                replacementText: "",
                currentSelection: NSRange(location: linkEnd, length: 0)
            )
        )
        XCTAssertEqual(applying(edit1, to: line), "- [Deliveries and errand](deliveries-and-errands.md)current")
        XCTAssertEqual(edit1.selection, NSRange(location: "- [Deliveries and errand".utf16.count, length: 0))

        // Deleting the last remaining character of a link label removes the entire link cleanly.
        let oneCharLink = "- [D](deliveries-and-errands.md)current"
        let afterD = "- [D".utf16.count
        let edit2 = try XCTUnwrap(
            NoteMarkdown(oneCharLink).editForChange(
                in: NSRange(location: afterD - 1, length: 1),
                replacementText: "",
                currentSelection: NSRange(location: afterD, length: 0)
            )
        )
        XCTAssertEqual(applying(edit2, to: oneCharLink), "- current")
        XCTAssertEqual(edit2.selection, NSRange(location: 2, length: 0))

        // Backspace at the start of a link label in a bullet strips the bullet prefix instead of deleting `[`.
        let bulletLink = "- [Family](family.md)"
        let beforeF = "- [".utf16.count
        let edit3 = try XCTUnwrap(
            NoteMarkdown(bulletLink).editForChange(
                in: NSRange(location: beforeF - 1, length: 1),
                replacementText: "",
                currentSelection: NSRange(location: beforeF, length: 0)
            )
        )
        XCTAssertEqual(applying(edit3, to: bulletLink), "[Family](family.md)")

        // Backspace at the start of a link at index 0 never deletes `[`.
        let docStartLink = "[Family](family.md)"
        let edit4 = try XCTUnwrap(
            NoteMarkdown(docStartLink).editForChange(
                in: NSRange(location: 0, length: 1),
                replacementText: "",
                currentSelection: NSRange(location: 1, length: 0)
            )
        )
        XCTAssertEqual(applying(edit4, to: docStartLink), docStartLink)

        // Backspace at start of inline link deletes the space before `[`, not `[`.
        let inlineLink = "See [Family](family.md)"
        let inlineBeforeF = "See [".utf16.count
        let edit5 = try XCTUnwrap(
            NoteMarkdown(inlineLink).editForChange(
                in: NSRange(location: inlineBeforeF - 1, length: 1),
                replacementText: "",
                currentSelection: NSRange(location: inlineBeforeF, length: 0)
            )
        )
        XCTAssertEqual(applying(edit5, to: inlineLink), "See[Family](family.md)")

        // Bare file link deletes atomically instead of breaking `.md`.
        let bare = "Open [notes.md] now"
        let bareEnd = "Open [notes.md]".utf16.count
        let edit6 = try XCTUnwrap(
            NoteMarkdown(bare).editForChange(
                in: NSRange(location: bareEnd - 1, length: 1),
                replacementText: "",
                currentSelection: NSRange(location: bareEnd, length: 0)
            )
        )
        XCTAssertEqual(applying(edit6, to: bare), "Open  now")
    }

    func testSelectionAndWordDeletionPreserveLinkAndStyledMarkdown() throws {
        // Selecting the whole link label and pressing Backspace removes the entire link.
        let text = "See [Family](family.md) now"
        let labelRange = NSRange(location: "See [".utf16.count, length: "Family".utf16.count)
        let delLabel = try XCTUnwrap(
            NoteMarkdown(text).editForChange(in: labelRange, replacementText: "", currentSelection: labelRange)
        )
        XCTAssertEqual(applying(delLabel, to: text), "See  now")

        // Typing over the selected link label updates the label while keeping the link target intact.
        let renameLabel = try XCTUnwrap(
            NoteMarkdown(text).editForChange(in: labelRange, replacementText: "Home", currentSelection: labelRange)
        )
        XCTAssertEqual(applying(renameLabel, to: text), "See [Home](family.md) now")

        // Selecting across hidden `](target)` from inside label into following text never leaves an orphan `[`.
        let cross = "[Deliveries and errands](deliveries-and-errands.md) · current"
        let crossStart = "[Deliveries and ".utf16.count
        let crossEnd = cross.utf16.count
        let crossEdit = try XCTUnwrap(
            NoteMarkdown(cross).editForChange(
                in: NSRange(location: crossStart, length: crossEnd - crossStart),
                replacementText: "",
                currentSelection: NSRange(location: crossStart, length: crossEnd - crossStart)
            )
        )
        XCTAssertEqual(applying(crossEdit, to: cross), "[Deliveries and ](deliveries-and-errands.md)")

        // Option+Backspace hitting hidden `](target)` deletes the last word of the visible label.
        let linkOnly = "[Deliveries and errands](deliveries-and-errands.md)"
        let optStart = "[Deliveries and errands](deliveries-and-errands.".utf16.count
        let optEnd = linkOnly.utf16.count
        let optEdit = try XCTUnwrap(
            NoteMarkdown(linkOnly).editForChange(
                in: NSRange(location: optStart, length: optEnd - optStart),
                replacementText: "",
                currentSelection: NSRange(location: optEnd, length: 0)
            )
        )
        XCTAssertEqual(applying(optEdit, to: linkOnly), "[Deliveries and ](deliveries-and-errands.md)")
    }

    func testRemovedViewLinksStayPlainText() {
        for token in ["[[todo:|Open Todos]]", "[[calendar:view=week|Open Calendar]]"] {
            let text = "- " + token
            let markdown = NoteMarkdown(text)
            XCTAssertTrue(markdown.linkSpans.isEmpty)
            XCTAssertNil(MarkdownBlocks.parseItemLink(token).target)

            let end = text.utf16.count
            let edit = markdown.editForChange(
                in: NSRange(location: end - 1, length: 1),
                replacementText: "",
                currentSelection: NSRange(location: end, length: 0)
            )
            if let edit {
                XCTAssertEqual(applying(edit, to: text), String(text.dropLast()))
            }
        }
    }

    func testBackspaceOnBoldItalicHeadingsAndWidgetsNeverBreaksMarkdown() throws {
        // Bold: backspace at end deletes last char; trailing whitespace hoists outside `**`; empty removes `**`.
        let bold = "Hello **big a**!"
        let boldEnd = "Hello **big a**".utf16.count
        let edit1 = try XCTUnwrap(
            NoteMarkdown(bold).editForChange(
                in: NSRange(location: boldEnd - 1, length: 1),
                replacementText: "",
                currentSelection: NSRange(location: boldEnd, length: 0)
            )
        )
        XCTAssertEqual(applying(edit1, to: bold), "Hello **big** !")

        let oneBold = "Hi **x**"
        let edit2 = try XCTUnwrap(
            NoteMarkdown(oneBold).editForChange(
                in: NSRange(location: oneBold.utf16.count - 1, length: 1),
                replacementText: "",
                currentSelection: NSRange(location: oneBold.utf16.count, length: 0)
            )
        )
        XCTAssertEqual(applying(edit2, to: oneBold), "Hi ")

        // Bold: backspace right after opening `**` deletes preceding space instead of `*`.
        let beforeBoldLabel = "Hello **".utf16.count
        let edit3 = try XCTUnwrap(
            NoteMarkdown(bold).editForChange(
                in: NSRange(location: beforeBoldLabel - 1, length: 1),
                replacementText: "",
                currentSelection: NSRange(location: beforeBoldLabel, length: 0)
            )
        )
        XCTAssertEqual(applying(edit3, to: bold), "Hello**big a**!")

        // Italic: backspace at end deletes last char and hoists trailing space cleanly.
        let italic = "Note *one a*"
        let italicEdit = try XCTUnwrap(
            NoteMarkdown(italic).editForChange(
                in: NSRange(location: italic.utf16.count - 1, length: 1),
                replacementText: "",
                currentSelection: NSRange(location: italic.utf16.count, length: 0)
            )
        )
        XCTAssertEqual(applying(italicEdit, to: italic), "Note *one* ")

        // Heading: backspace at start of heading content strips `# ` instead of producing `#Day`.
        let heading = "# Day to day"
        let editHeading = try XCTUnwrap(
            NoteMarkdown(heading).editForChange(
                in: NSRange(location: 1, length: 1),
                replacementText: "",
                currentSelection: NSRange(location: 2, length: 0)
            )
        )
        XCTAssertEqual(applying(editHeading, to: heading), "Day to day")

        // Rendered embedded widget: backspace on the line immediately after deletes the whole widget block.
        let withWidget = "# Home\n```recent\nlimit: 10\n```\n"
        let widgets = EmbeddedWidgetParser.parse(withWidget)
        XCTAssertEqual(widgets.count, 1)
        let ctx = NoteMarkdown.DeletionContext(
            renderedWidgetRanges: [
                NoteMarkdown.DeletionContext.WidgetRange(fullRange: widgets[0].fullRange, lineRange: widgets[0].lineRange)
            ],
            hiddenProseIndentRanges: []
        )
        let widgetEnd = withWidget.utf16.count
        let editWidget = try XCTUnwrap(
            NoteMarkdown(withWidget).editForChange(
                in: NSRange(location: widgetEnd - 1, length: 1),
                replacementText: "",
                currentSelection: NSRange(location: widgetEnd, length: 0),
                context: ctx
            )
        )
        XCTAssertEqual(applying(editWidget, to: withWidget), "# Home\n")

        // Return at visual end of bold advances past `**` so Return never splits bold syntax.
        let boldLine = "**Title**"
        let beforeCloseStars = "**Title".utf16.count
        XCTAssertEqual(
            NoteMarkdown(boldLine).returnRangeAdjustedForHiddenSuffix(NSRange(location: beforeCloseStars, length: 0)),
            NSRange(location: boldLine.utf16.count, length: 0)
        )
    }

    func testNormalizesCaretOutOfHiddenHeadingBoldImageAndBareLinkSyntax() {
        let heading = "## Section"
        XCTAssertEqual(NoteMarkdown(heading).normalizedSelection(NSRange(location: 1, length: 0)).location, 3)

        let bold = "**hello**"
        XCTAssertEqual(NoteMarkdown(bold).normalizedSelection(NSRange(location: 1, length: 0)).location, 2)
        XCTAssertEqual(NoteMarkdown(bold).normalizedSelection(NSRange(location: 8, length: 0)).location, 7)

        let img = "Top\n![Photo](assets/a.jpg)\nBottom"
        let insideImg = "Top\n![Pho".utf16.count
        XCTAssertEqual(NoteMarkdown(img).normalizedSelection(NSRange(location: insideImg, length: 0)).location,
                       "Top\n![Photo](assets/a.jpg)\n".utf16.count)
    }

    @MainActor
    func testTypingSpaceAtEndOfChecklistItemDoesNotJumpIntoNextItem() throws {
        let initial = """
        Storage options

        - [ ] Building
        - [ ] If building is impractical, look for an existing storage unit.
        """
        var editedBody = initial
        let controller = BlockNoteEditorController()
        let parent = BlockNoteEditor(
            path: "storage-options.md",
            body: initial,
            autoFocus: false,
            focusTitleTrigger: 0,
            assetRevisionTick: 0,
            pendingInsertToken: 0,
            pendingInsertText: nil,
            liveMarkers: [],
            liveHighlights: [],
            localCollaboratorColor: .systemRed,
            linkIcons: [:],
            imageProvider: { _ in nil },
            onEdit: { editedBody = $0 },
            onCreateOrOpenSubNote: { _ in },
            onOpenLinkedTarget: { _, _ in },
            onOpenTag: { _ in },
            onTapImage: { _, _ in },
            onInsertPhoto: {},
            onFocusChange: { _ in },
            onSelectionChange: { _ in }
        )
        controller.configure(from: parent)
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 600, height: 600)
        controller.view.layoutIfNeeded()

        let textView = try XCTUnwrap(controller.view.subviews.first(where: { $0 is UITextView }) as? UITextView)
        let endOfBuilding = (initial as NSString).range(of: "Building").upperBound
        textView.selectedRange = NSRange(location: endOfBuilding, length: 0)

        // Simulate user typing " " then "to" at the end of "Building".
        textView.insertText(" ")
        XCTAssertEqual(textView.selectedRange, NSRange(location: endOfBuilding + 1, length: 0))

        textView.insertText("t")
        textView.insertText("o")

        let expected = """
        Storage options

        - [ ] Building to
        - [ ] If building is impractical, look for an existing storage unit.
        """
        XCTAssertEqual(textView.text, expected)
        XCTAssertEqual(editedBody, expected)
        XCTAssertEqual(textView.selectedRange, NSRange(location: endOfBuilding + 3, length: 0))
    }

    @MainActor
    func testTypingAtEndOfBoldSpanAndLinkLabelDoesNotSnapCaretBackwards() throws {
        let initial = "Hello **hi** and [Plan](plan.md)\n## Next"
        let controller = BlockNoteEditorController()
        let parent = BlockNoteEditor(
            path: "note.md",
            body: initial,
            autoFocus: false,
            focusTitleTrigger: 0,
            assetRevisionTick: 0,
            pendingInsertToken: 0,
            pendingInsertText: nil,
            liveMarkers: [],
            liveHighlights: [],
            localCollaboratorColor: .systemRed,
            linkIcons: [:],
            imageProvider: { _ in nil },
            onEdit: { _ in },
            onCreateOrOpenSubNote: { _ in },
            onOpenLinkedTarget: { _, _ in },
            onOpenTag: { _ in },
            onTapImage: { _, _ in },
            onInsertPhoto: {},
            onFocusChange: { _ in },
            onSelectionChange: { _ in }
        )
        controller.configure(from: parent)
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 600, height: 600)
        controller.view.layoutIfNeeded()

        let textView = try XCTUnwrap(controller.view.subviews.first(where: { $0 is UITextView }) as? UITextView)

        // End of bold label ("Hello **hi|**")
        let endOfBold = "Hello **hi".utf16.count
        textView.selectedRange = NSRange(location: endOfBold, length: 0)
        textView.insertText("s")
        textView.insertText("t")
        XCTAssertEqual(textView.text, "Hello **hist** and [Plan](plan.md)\n## Next")
        XCTAssertEqual(textView.selectedRange, NSRange(location: endOfBold + 2, length: 0))

        // End of link label ("Hello **hist** and [Plan|](plan.md)")
        let endOfLinkLabel = "Hello **hist** and [Plan".utf16.count
        textView.selectedRange = NSRange(location: endOfLinkLabel, length: 0)
        textView.insertText(" ")
        textView.insertText("2")
        XCTAssertEqual(textView.text, "Hello **hist** and [Plan 2](plan.md)\n## Next")
        XCTAssertEqual(textView.selectedRange, NSRange(location: endOfLinkLabel + 2, length: 0))

        // End of line right before heading ("## Next")
        let endOfFirstLine = "Hello **hist** and [Plan 2](plan.md)".utf16.count
        textView.selectedRange = NSRange(location: endOfFirstLine, length: 0)
        textView.insertText("!")
        XCTAssertEqual(textView.text, "Hello **hist** and [Plan 2](plan.md)!\n## Next")
        XCTAssertEqual(textView.selectedRange, NSRange(location: endOfFirstLine + 1, length: 0))

        // Selection navigation still normalizes out of hidden syntax when text is unchanged.
        let insideHeadingPrefix = "Hello **hist** and [Plan 2](plan.md)!\n#".utf16.count
        textView.selectedRange = NSRange(location: insideHeadingPrefix, length: 0)
        XCTAssertEqual(textView.selectedRange, NSRange(location: "Hello **hist** and [Plan 2](plan.md)!\n## ".utf16.count, length: 0))
    }

    func testZeroLengthInsertionInsideHiddenChecklistPrefixRedirectsToContentStart() throws {
        let text = "- [ ] If building is impractical"
        let beforeTrailingSpace = "- [ ]".utf16.count
        let edit = try XCTUnwrap(
            NoteMarkdown(text).editForChange(
                in: NSRange(location: beforeTrailingSpace, length: 0),
                replacementText: "to",
                currentSelection: NSRange(location: beforeTrailingSpace, length: 0)
            )
        )
        XCTAssertEqual(applying(edit, to: text), "- [ ] toIf building is impractical")
        XCTAssertEqual(edit.selection, NSRange(location: "- [ ] to".utf16.count, length: 0))
    }

    @MainActor
    func testCaretRectMatchesFontLineHeightAcrossTitleHeadingBlankAndBodyLines() throws {
        let controller = BlockNoteEditorController()
        let content = "# Household\n\n## Projects\ntesting\n"
        let parent = BlockNoteEditor(
            path: "README.md",
            body: content,
            autoFocus: false,
            focusTitleTrigger: 0,
            assetRevisionTick: 0,
            pendingInsertToken: 0,
            pendingInsertText: nil,
            liveMarkers: [],
            liveHighlights: [],
            localCollaboratorColor: .systemRed,
            linkIcons: [:],
            imageProvider: { _ in nil },
            onEdit: { _ in },
            onCreateOrOpenSubNote: { _ in },
            onOpenLinkedTarget: { _, _ in },
            onOpenTag: { _ in },
            onTapImage: { _, _ in },
            onInsertPhoto: {},
            onFocusChange: { _ in },
            onSelectionChange: { _ in }
        )
        controller.configure(from: parent)
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 600, height: 600)
        controller.view.layoutIfNeeded()

        let textView = try XCTUnwrap(controller.view.subviews.first(where: { $0 is UITextView }) as? UITextView)
        let bodyFont = UIFont.preferredFont(forTextStyle: .body, compatibleWith: textView.traitCollection)
        let titleBase = UIFont.preferredFont(forTextStyle: .title1, compatibleWith: textView.traitCollection)
        let titleFont = UIFont(descriptor: titleBase.fontDescriptor.withSymbolicTraits(.traitBold) ?? titleBase.fontDescriptor, size: titleBase.pointSize)
        let headingBase = UIFont.preferredFont(forTextStyle: .title2, compatibleWith: textView.traitCollection)
        let headingFont = UIFont(descriptor: headingBase.fontDescriptor.withSymbolicTraits(.traitBold) ?? headingBase.fontDescriptor, size: headingBase.pointSize)

        let titleOffset = "# Househo".utf16.count
        let blankOffset = "# Household\n".utf16.count
        let headingOffset = "# Household\n\n## Projects".utf16.count
        let bodyOffset = "# Household\n\n## Projects\ntesting".utf16.count

        let titlePos = try XCTUnwrap(textView.position(from: textView.beginningOfDocument, offset: titleOffset))
        let blankPos = try XCTUnwrap(textView.position(from: textView.beginningOfDocument, offset: blankOffset))
        let headingPos = try XCTUnwrap(textView.position(from: textView.beginningOfDocument, offset: headingOffset))
        let bodyPos = try XCTUnwrap(textView.position(from: textView.beginningOfDocument, offset: bodyOffset))

        let titleCaret = textView.caretRect(for: titlePos)
        let blankCaret = textView.caretRect(for: blankPos)
        let headingCaret = textView.caretRect(for: headingPos)
        let bodyCaret = textView.caretRect(for: bodyPos)

        XCTAssertEqual(titleCaret.height, ceil(titleFont.lineHeight), accuracy: 1.0)
        XCTAssertEqual(titleCaret.minY, textView.textContainerInset.top, accuracy: 2.0)
        XCTAssertEqual(blankCaret.height, ceil(bodyFont.lineHeight), accuracy: 1.0)
        XCTAssertEqual(headingCaret.height, ceil(headingFont.lineHeight), accuracy: 1.0)
        XCTAssertLessThanOrEqual(blankCaret.maxY, headingCaret.minY + 0.5)
        XCTAssertEqual(bodyCaret.height, ceil(bodyFont.lineHeight), accuracy: 1.0)
    }

    @MainActor
    func testPageIconAlignsVerticallyWithHeadingAfterLeadingBlankLine() throws {
        func makeEditor(body: String) throws -> (UITextView, UIButton) {
            let controller = BlockNoteEditorController()
            let parent = BlockNoteEditor(
                path: "README.md",
                body: body,
                autoFocus: false,
                focusTitleTrigger: 0,
                assetRevisionTick: 0,
                pendingInsertToken: 0,
                pendingInsertText: nil,
                liveMarkers: [],
                liveHighlights: [],
                localCollaboratorColor: .systemRed,
                linkIcons: [:],
                pageIcon: "🗂️",
                imageProvider: { _ in nil },
                onEdit: { _ in },
                onCreateOrOpenSubNote: { _ in },
                onOpenLinkedTarget: { _, _ in },
                onOpenTag: { _ in },
                onTapImage: { _, _ in },
                onInsertPhoto: {},
                onFocusChange: { _ in },
                onSelectionChange: { _ in }
            )
            controller.configure(from: parent)
            controller.loadViewIfNeeded()
            controller.view.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
            controller.view.layoutIfNeeded()
            let textView = try XCTUnwrap(controller.view.subviews.first(where: { $0 is UITextView }) as? UITextView)
            let iconButton = try XCTUnwrap(
                textView.subviews.first(where: { $0.accessibilityIdentifier == "note-icon-property" }) as? UIButton
            )
            return (textView, iconButton)
        }

        let (textView, iconButton) = try makeEditor(body: "\n# Questions\n\n- Inbox")
        let titleStart = "\n# ".utf16.count
        let titlePos = try XCTUnwrap(textView.position(from: textView.beginningOfDocument, offset: titleStart))
        let titleCaret = textView.caretRect(for: titlePos)
        XCTAssertEqual(iconButton.frame.midY, titleCaret.midY, accuracy: 2.0)

        let (eofTextView, eofIconButton) = try makeEditor(body: "\n# ")
        let eofCaret = eofTextView.caretRect(for: eofTextView.endOfDocument)
        XCTAssertEqual(eofIconButton.frame.midY, eofCaret.midY, accuracy: 2.0)
    }

    func testStandaloneWikiListLinkPreservesAliasAndTarget() throws {
        let source = "- [[rooms/kitchen.md|Kitchen]]\n- `[[literal|Literal]]`"
        let markdown = NoteMarkdown(source)
        XCTAssertEqual(markdown.linkSpans.count, 1)
        let link = try XCTUnwrap(markdown.linkSpans.first)
        XCTAssertEqual(link.target, "rooms/kitchen.md")
        XCTAssertEqual(markdown.source.substring(with: link.labelRange), "Kitchen")
        XCTAssertEqual(markdown.source.substring(with: link.fullRange), "[[rooms/kitchen.md|Kitchen]]")
    }

    func testHashtagColorNormalizationAndOpensidianSlotParity() {
        XCTAssertEqual(HashtagColor.paletteSize, 18)
        XCTAssertEqual(HashtagColor.normalize("#hashtag1"), "hashtag1")
        XCTAssertEqual(HashtagColor.normalize("  #HASHTAG1  "), "hashtag1")
        XCTAssertEqual(HashtagColor.normalize(""), "")
        XCTAssertEqual(HashtagColor.normalize("#"), "")
        XCTAssertEqual(HashtagColor.slot(for: ""), 0)
        XCTAssertEqual(HashtagColor.slot(for: "#"), 0)

        XCTAssertEqual(HashtagColor.slot(for: "#hashtag1"), HashtagColor.slot(for: "hashtag1"))
        XCTAssertEqual(HashtagColor.slot(for: "#hashtag1"), HashtagColor.slot(for: "HASHTAG1"))

        // Adjacent / near-collision tags from Opensidian's colored-hashtags.test.cjs.
        XCTAssertNotEqual(HashtagColor.slot(for: "#hashtag1"), HashtagColor.slot(for: "#hashtag2"))
        XCTAssertNotEqual(HashtagColor.slot(for: "#test12"), HashtagColor.slot(for: "#tet123"))

        // Exact hash & slot parity with plugins-opensidian/colored-hashtags/main.js.
        XCTAssertEqual(HashtagColor.hash("hashtag1"), 4_044_245_620)
        XCTAssertEqual(HashtagColor.hash("hashtag2"), 1_723_602_704)
        XCTAssertEqual(HashtagColor.slot(for: "#hashtag1"), 4)
        XCTAssertEqual(HashtagColor.slot(for: "#hashtag2"), 14)
        XCTAssertEqual(HashtagColor.slot(for: "#test12"), 0)
        XCTAssertEqual(HashtagColor.slot(for: "#tet123"), 3)
        XCTAssertEqual(HashtagColor.slot(for: "work"), 2)
        XCTAssertEqual(HashtagColor.slot(for: "idea"), 5)
        XCTAssertEqual(HashtagColor.slot(for: "todo"), 9)
        XCTAssertEqual(HashtagColor.slot(for: "groceries"), 9)
        XCTAssertEqual(HashtagColor.slot(for: "urgent"), 6)
        XCTAssertEqual(HashtagColor.slot(for: "project/a"), 12)
        XCTAssertEqual(HashtagColor.slot(for: "project/b"), 11)
    }

    func testHashtagColorPaletteMeetsWCAGAAContrast() {
        func relativeLuminance(_ color: UIColor) -> Double {
            var r: CGFloat = 0
            var g: CGFloat = 0
            var b: CGFloat = 0
            var a: CGFloat = 0
            XCTAssertTrue(color.getRed(&r, green: &g, blue: &b, alpha: &a))
            func linearize(_ v: CGFloat) -> Double {
                let c = Double(v)
                return c <= 0.03928 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
        }

        func contrastRatio(_ c1: UIColor, _ c2: UIColor) -> Double {
            let l1 = relativeLuminance(c1)
            let l2 = relativeLuminance(c2)
            return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
        }

        let lightTraits = UITraitCollection(userInterfaceStyle: .light)
        let darkTraits = UITraitCollection(userInterfaceStyle: .dark)
        let white = UIColor(red: 1, green: 1, blue: 1, alpha: 1)
        let black = UIColor(red: 0, green: 0, blue: 0, alpha: 1)
        let darkElevated = UIColor(red: 0x1C / 255.0, green: 0x1C / 255.0, blue: 0x1E / 255.0, alpha: 1)

        for slot in 0..<HashtagColor.paletteSize {
            let dynamicFg = HashtagColor.foreground(forSlot: slot)
            let lightFg = dynamicFg.resolvedColor(with: lightTraits)
            let darkFg = dynamicFg.resolvedColor(with: darkTraits)
            let solidBg = HashtagColor.solidUIColor(forSlot: slot)

            XCTAssertGreaterThanOrEqual(
                contrastRatio(lightFg, white), 4.5,
                "Light fg contrast failed for slot \(slot)"
            )
            XCTAssertGreaterThanOrEqual(
                contrastRatio(darkFg, black), 4.5,
                "Dark fg on black contrast failed for slot \(slot)"
            )
            XCTAssertGreaterThanOrEqual(
                contrastRatio(darkFg, darkElevated), 4.5,
                "Dark fg on #1C1C1E contrast failed for slot \(slot)"
            )
            XCTAssertGreaterThanOrEqual(
                contrastRatio(white, solidBg), 4.5,
                "White text on solid chip contrast failed for slot \(slot)"
            )
        }
    }

    func testHashtagColorAttributedListStylesEachTagIndependently() throws {
        let attributed = HashtagColor.attributedList(["groceries", "urgent"])
        XCTAssertEqual(String(attributed.characters), "#groceries #urgent")

        let runs = Array(attributed.runs)
        XCTAssertEqual(runs.count, 3)

        let firstText = String(attributed[runs[0].range].characters)
        let separatorText = String(attributed[runs[1].range].characters)
        let secondText = String(attributed[runs[2].range].characters)
        XCTAssertEqual(firstText, "#groceries")
        XCTAssertEqual(separatorText, " ")
        XCTAssertEqual(secondText, "#urgent")

        let firstColor = try XCTUnwrap(runs[0].foregroundColor)
        XCTAssertNil(runs[1].foregroundColor)
        let secondColor = try XCTUnwrap(runs[2].foregroundColor)
        XCTAssertEqual(firstColor, HashtagColor.color(for: "groceries"))
        XCTAssertEqual(secondColor, HashtagColor.color(for: "urgent"))
        XCTAssertNotEqual(firstColor, secondColor)
    }

    // MARK: - Smart URL Paste

    func testSmartURLPasteWrapsSelectionAndHandlesEdgeCases() throws {
        // Basic selection wrap
        let text = "Say hello world"
        let helloRange = (text as NSString).range(of: "hello")
        let decision = SmartURLPaste.decidePaste(
            in: NoteMarkdown(text),
            selection: helloRange,
            pastedText: "https://example.com"
        )
        guard case .wrapSelection(let edit) = decision else {
            return XCTFail("Expected .wrapSelection, got \(decision)")
        }
        XCTAssertEqual(applying(edit, to: text), "Say [hello](https://example.com) world")
        XCTAssertEqual(edit.selection, NSRange(location: "Say [hello](https://example.com)".utf16.count, length: 0))

        // Preserves leading and trailing whitespace outside brackets; caret sits right after `)`
        let spaced = "Say  hello  world"
        let spacedRange = (spaced as NSString).range(of: "  hello  ")
        let spacedDecision = SmartURLPaste.decidePaste(
            in: NoteMarkdown(spaced),
            selection: spacedRange,
            pastedText: "  https://example.com/docs  \n"
        )
        guard case .wrapSelection(let spacedEdit) = spacedDecision else {
            return XCTFail("Expected .wrapSelection, got \(spacedDecision)")
        }
        XCTAssertEqual(applying(spacedEdit, to: spaced), "Say  [hello](https://example.com/docs)  world")
        XCTAssertEqual(spacedEdit.selection, NSRange(location: "Say  [hello](https://example.com/docs)".utf16.count, length: 0))

        // Escapes `[` and `]` in label
        let bracketed = "Check [draft] notes"
        let bracketRange = (bracketed as NSString).range(of: "[draft]")
        let bracketDecision = SmartURLPaste.decidePaste(
            in: NoteMarkdown(bracketed),
            selection: bracketRange,
            pastedText: "https://example.com"
        )
        guard case .wrapSelection(let bracketEdit) = bracketDecision else {
            return XCTFail("Expected .wrapSelection, got \(bracketDecision)")
        }
        XCTAssertEqual(applying(bracketEdit, to: bracketed), #"Check [\[draft\]](https://example.com) notes"#)

        // Keeps balanced parentheses readable, encodes unbalanced parens and angle brackets
        XCTAssertEqual(
            SmartURLPaste.formatMarkdownLink(
                label: "Swift",
                url: "https://en.wikipedia.org/wiki/Swift_(programming_language)"
            ),
            "[Swift](https://en.wikipedia.org/wiki/Swift_(programming_language))"
        )
        XCTAssertEqual(
            SmartURLPaste.formatMarkdownLink(
                label: "Weird",
                url: "https://example.com/foo)bar(baz<1>"
            ),
            "[Weird](https://example.com/foo%29bar%28baz%3C1%3E)"
        )
    }

    func testSmartURLPasteFallbacksPassThrough() {
        let plain = "Hello world"
        let helloRange = (plain as NSString).range(of: "Hello")

        // Non-URL pasted text
        XCTAssertEqual(
            SmartURLPaste.decidePaste(in: NoteMarkdown(plain), selection: helloRange, pastedText: "not a url"),
            .passthrough
        )
        XCTAssertEqual(
            SmartURLPaste.decidePaste(in: NoteMarkdown(plain), selection: helloRange, pastedText: "mailto:hi@example.com"),
            .passthrough
        )
        XCTAssertEqual(
            SmartURLPaste.decidePaste(in: NoteMarkdown(plain), selection: helloRange, pastedText: "https://example.com/a b"),
            .passthrough
        )
        XCTAssertEqual(
            SmartURLPaste.decidePaste(in: NoteMarkdown(plain), selection: helloRange, pastedText: "https://example.com\nhttps://other.com"),
            .passthrough
        )

        // Multiline selection
        let multiline = "Line one\nLine two"
        XCTAssertEqual(
            SmartURLPaste.decidePaste(
                in: NoteMarkdown(multiline),
                selection: NSRange(location: 0, length: multiline.utf16.count),
                pastedText: "https://example.com"
            ),
            .passthrough
        )

        // Selected text is already an HTTP/HTTPS URL
        let existingURL = "Visit https://old.example.com now"
        let existingRange = (existingURL as NSString).range(of: "https://old.example.com")
        XCTAssertEqual(
            SmartURLPaste.decidePaste(in: NoteMarkdown(existingURL), selection: existingRange, pastedText: "https://new.example.com"),
            .passthrough
        )

        // Inside inline code
        let inlineCode = "Run `echo hi` now"
        let insideInline = (inlineCode as NSString).range(of: "echo")
        XCTAssertEqual(
            SmartURLPaste.decidePaste(in: NoteMarkdown(inlineCode), selection: insideInline, pastedText: "https://example.com"),
            .passthrough
        )
        XCTAssertEqual(
            SmartURLPaste.decidePaste(
                in: NoteMarkdown(inlineCode),
                selection: NSRange(location: insideInline.location, length: 0),
                pastedText: "https://example.com"
            ),
            .passthrough
        )

        // Inside fenced code block
        let fenced = "```swift\nlet x = 1\n```"
        let insideFence = (fenced as NSString).range(of: "let")
        XCTAssertEqual(
            SmartURLPaste.decidePaste(in: NoteMarkdown(fenced), selection: insideFence, pastedText: "https://example.com"),
            .passthrough
        )
        XCTAssertEqual(
            SmartURLPaste.decidePaste(
                in: NoteMarkdown(fenced),
                selection: NSRange(location: insideFence.location, length: 0),
                pastedText: "https://example.com"
            ),
            .passthrough
        )

        // Inside existing Markdown link `[label](|)` and `[label](https://a.com)`
        let emptyLink = "See [label]() here"
        let caretInEmptyDest = "See [label](".utf16.count
        XCTAssertEqual(
            SmartURLPaste.decidePaste(
                in: NoteMarkdown(emptyLink),
                selection: NSRange(location: caretInEmptyDest, length: 0),
                pastedText: "https://example.com"
            ),
            .passthrough
        )

        let fullLink = "See [label](https://old.com) here"
        let insideLabel = (fullLink as NSString).range(of: "label")
        XCTAssertEqual(
            SmartURLPaste.decidePaste(in: NoteMarkdown(fullLink), selection: insideLabel, pastedText: "https://example.com"),
            .passthrough
        )
    }

    func testSmartURLPasteBareURLInsert() throws {
        let text = "Check "
        let caret = NSRange(location: text.utf16.count, length: 0)
        let decision = SmartURLPaste.decidePaste(
            in: NoteMarkdown(text),
            selection: caret,
            pastedText: "  https://example.com/guide  "
        )
        guard case .insertBareURL(let edit, let urlRange, let url) = decision else {
            return XCTFail("Expected .insertBareURL, got \(decision)")
        }
        XCTAssertEqual(url.absoluteString, "https://example.com/guide")
        XCTAssertEqual(applying(edit, to: text), "Check https://example.com/guide")
        XCTAssertEqual(urlRange, NSRange(location: "Check ".utf16.count, length: "https://example.com/guide".utf16.count))
        XCTAssertEqual(edit.selection, NSRange(location: "Check https://example.com/guide".utf16.count, length: 0))
    }

    func testSmartURLPastePublicFetchableURLGuard() throws {
        XCTAssertTrue(SmartURLPaste.isPublicFetchableURL(try XCTUnwrap(URL(string: "https://example.com/page"))))
        XCTAssertTrue(SmartURLPaste.isPublicFetchableURL(try XCTUnwrap(URL(string: "http://1.1.1.1"))))

        let blocked = [
            "http://localhost",
            "http://localhost:8080/api",
            "http://sub.localhost/test",
            "http://127.0.0.1",
            "http://127.0.0.1:3000",
            "http://10.0.0.1",
            "http://192.168.1.5",
            "http://172.16.0.1",
            "http://172.31.255.254",
            "http://169.254.1.1",
            "http://100.64.0.1",
            "http://[::1]/",
            "http://[fe80::1]/",
            "http://[fc00::1]/",
            "http://[fd12:3456::1]/",
            "http://myhost.local/notes",
            "http://2130706433",
            "ftp://example.com",
        ]
        for raw in blocked {
            let url = try XCTUnwrap(URL(string: raw), "Invalid test URL: \(raw)")
            XCTAssertFalse(SmartURLPaste.isPublicFetchableURL(url), "Should block \(raw)")
        }
    }

    func testSmartURLPasteExtractsHTMLTitlesAndDecodesEntities() {
        let standard = """
        <html><head>
        <title>
          Swift &amp;   Apple&#39;s   Guide
        </title>
        </head></html>
        """
        XCTAssertEqual(SmartURLPaste.extractHTMLTitle(from: standard), "Swift & Apple's Guide")

        let ogFallback = """
        <html><head>
        <title>   </title>
        <meta property="og:title" content="OpenGraph &quot;Title&quot; &#x27;Test&#x27;&nbsp;Here">
        </head></html>
        """
        XCTAssertEqual(SmartURLPaste.extractHTMLTitle(from: ogFallback), #"OpenGraph "Title" 'Test' Here"#)

        let twitterFallback = """
        <html><head>
        <meta content="Twitter Card &lt;Title&gt;" name="twitter:title" />
        </head></html>
        """
        XCTAssertEqual(SmartURLPaste.extractHTMLTitle(from: twitterFallback), "Twitter Card <Title>")

        XCTAssertNil(SmartURLPaste.extractHTMLTitle(from: "<html><body>No title here</body></html>"))
    }

    func testSmartURLPasteUpgradesBareURLAndPreservesCaret() throws {
        let url = "https://example.com/guide"
        let pastedLine = "Read \(url)\n"
        let preferredRange = NSRange(location: "Read ".utf16.count, length: url.utf16.count)

        // User kept typing on a second line after the pasted URL: caret shifts by delta and stays at end.
        let afterTyping = pastedLine + "Notes about this"
        let caretAtEnd = NSRange(location: afterTyping.utf16.count, length: 0)
        let upgrade = try XCTUnwrap(
            SmartURLPaste.upgradeBareURLEdit(
                in: afterTyping,
                originalURL: url,
                preferredRange: preferredRange,
                title: "Example Guide",
                currentSelection: caretAtEnd
            )
        )
        let upgraded = applying(upgrade, to: afterTyping)
        XCTAssertEqual(upgraded, "Read [Example Guide](\(url))\nNotes about this")
        XCTAssertEqual(upgrade.selection, NSRange(location: upgraded.utf16.count, length: 0))

        // User moved caret before the URL and typed a prefix: fallback search finds shifted URL and keeps caret unchanged.
        let prefixed = "Prefix\nRead \(url)\nDone"
        let caretAtPrefix = NSRange(location: 3, length: 0)
        let shiftedUpgrade = try XCTUnwrap(
            SmartURLPaste.upgradeBareURLEdit(
                in: prefixed,
                originalURL: url,
                preferredRange: preferredRange,
                title: "Example Guide",
                currentSelection: caretAtPrefix
            )
        )
        XCTAssertEqual(applying(shiftedUpgrade, to: prefixed), "Prefix\nRead [Example Guide](\(url))\nDone")
        XCTAssertEqual(shiftedUpgrade.selection, caretAtPrefix)

        // Returns nil if the bare URL was edited, deleted, or already linked.
        XCTAssertNil(
            SmartURLPaste.upgradeBareURLEdit(
                in: "Read \(url)/extra",
                originalURL: url,
                preferredRange: preferredRange,
                title: "Example Guide",
                currentSelection: NSRange(location: 0, length: 0)
            )
        )
        XCTAssertNil(
            SmartURLPaste.upgradeBareURLEdit(
                in: "Read something else",
                originalURL: url,
                preferredRange: preferredRange,
                title: "Example Guide",
                currentSelection: NSRange(location: 0, length: 0)
            )
        )
        XCTAssertNil(
            SmartURLPaste.upgradeBareURLEdit(
                in: "Read [Already](\(url))",
                originalURL: url,
                preferredRange: NSRange(location: "Read [Already](".utf16.count, length: url.utf16.count),
                title: "Example Guide",
                currentSelection: NSRange(location: 0, length: 0)
            )
        )
    }

    func testLeadingTitleRangeRequiresExplicitH1Heading() {
        let plainDoc = NoteMarkdown("Last night I had my call with Stephen.\n\nNot sure how productive it was.")
        XCTAssertNil(plainDoc.leadingTitleRange)
        XCTAssertNil(plainDoc.leadingTitleAnchorLocation)

        let h2Doc = NoteMarkdown("## Section\nBody")
        XCTAssertNil(h2Doc.leadingTitleRange)

        let h1Doc = NoteMarkdown("# Real Title\nBody")
        XCTAssertEqual(h1Doc.leadingTitleRange, NSRange(location: 0, length: "# Real Title\n".utf16.count))
        XCTAssertEqual(h1Doc.leadingTitleAnchorLocation, "# ".utf16.count)
    }

    func testAutoTitleEditForEmptyDocumentPrefixesPlainTypingOnly() throws {
        let edit = try XCTUnwrap(
            NoteMarkdown.autoTitleEditForEmptyDocument(replacing: NSRange(location: 0, length: 0), with: "W")
        )
        XCTAssertEqual(edit.replacement, "# W")
        XCTAssertEqual(edit.selection, NSRange(location: 3, length: 0))

        XCTAssertNil(NoteMarkdown.autoTitleEditForEmptyDocument(replacing: NSRange(location: 0, length: 0), with: "#"))
        XCTAssertNil(NoteMarkdown.autoTitleEditForEmptyDocument(replacing: NSRange(location: 0, length: 0), with: "-"))
        XCTAssertNil(NoteMarkdown.autoTitleEditForEmptyDocument(replacing: NSRange(location: 0, length: 0), with: "\n"))
        XCTAssertNil(NoteMarkdown.autoTitleEditForEmptyDocument(replacing: NSRange(location: 0, length: 0), with: " "))
        XCTAssertNil(NoteMarkdown.autoTitleEditForEmptyDocument(replacing: NSRange(location: 0, length: 0), with: "Line 1\nLine 2"))
    }

    func testCycleHeadingEditCyclesLevelsStripsListsAndPreservesCursor() throws {
        // Plain -> H1 -> H2 -> H3 -> plain, preserving offset inside content
        let plain = "Intro\nShopping list"
        let cursorInPlain = "Intro\nShop".utf16.count
        let toH1 = try XCTUnwrap(NoteMarkdown(plain).cycleHeadingEdit(at: NSRange(location: cursorInPlain, length: 0)))
        let h1 = applying(toH1, to: plain)
        XCTAssertEqual(h1, "Intro\n# Shopping list")
        XCTAssertEqual(toH1.selection, NSRange(location: "Intro\n# Shop".utf16.count, length: 0))
        XCTAssertEqual(NoteMarkdown(h1).activeFormats(at: toH1.selection).headingLevel, 1)

        let toH2 = try XCTUnwrap(NoteMarkdown(h1).cycleHeadingEdit(at: toH1.selection))
        let h2 = applying(toH2, to: h1)
        XCTAssertEqual(h2, "Intro\n## Shopping list")
        XCTAssertEqual(toH2.selection, NSRange(location: "Intro\n## Shop".utf16.count, length: 0))
        XCTAssertEqual(NoteMarkdown(h2).activeFormats(at: toH2.selection).headingLevel, 2)

        let toH3 = try XCTUnwrap(NoteMarkdown(h2).cycleHeadingEdit(at: toH2.selection))
        let h3 = applying(toH3, to: h2)
        XCTAssertEqual(h3, "Intro\n### Shopping list")
        XCTAssertEqual(toH3.selection, NSRange(location: "Intro\n### Shop".utf16.count, length: 0))
        XCTAssertEqual(NoteMarkdown(h3).activeFormats(at: toH3.selection).headingLevel, 3)

        let toPlain = try XCTUnwrap(NoteMarkdown(h3).cycleHeadingEdit(at: toH3.selection))
        let backToPlain = applying(toPlain, to: h3)
        XCTAssertEqual(backToPlain, plain)
        XCTAssertEqual(toPlain.selection, NSRange(location: cursorInPlain, length: 0))
        XCTAssertNil(NoteMarkdown(backToPlain).activeFormats(at: toPlain.selection).headingLevel)

        // List item strips list prefix and becomes H1
        let checklist = "  - [ ] Buy milk"
        let caretInMilk = "  - [ ] Buy ".utf16.count
        let listToH1 = try XCTUnwrap(NoteMarkdown(checklist).cycleHeadingEdit(at: NSRange(location: caretInMilk, length: 0)))
        let listHeading = applying(listToH1, to: checklist)
        XCTAssertEqual(listHeading, "# Buy milk")
        XCTAssertEqual(listToH1.selection, NSRange(location: "# Buy ".utf16.count, length: 0))

        // Empty line cycles to `# `
        let emptyEdit = try XCTUnwrap(NoteMarkdown("").cycleHeadingEdit(at: NSRange(location: 0, length: 0)))
        XCTAssertEqual(applying(emptyEdit, to: ""), "# ")
        XCTAssertEqual(emptyEdit.selection, NSRange(location: 2, length: 0))

        // Selection inside fenced code block does nothing
        let fenced = "```\ncode\n```"
        XCTAssertNil(NoteMarkdown(fenced).cycleHeadingEdit(at: NSRange(location: 4, length: 0)))
    }

    func testAppendItemsToLastListHandlesBulletsChecklistsEmptyReuseAndTrailingText() {
        // Appends to last bullet list while preserving trailing content
        let withTrailing = "# Plan\n- First\n- Second\n\nTrailing notes"
        let res1 = NoteMarkdown.appendItems(["Third"], toLastListIn: withTrailing)
        XCTAssertEqual(res1.markdown, "# Plan\n- First\n- Second\n- Third\n\nTrailing notes")
        XCTAssertEqual(res1.selection, NSRange(location: "# Plan\n- First\n- Second\n- Third".utf16.count, length: 0))

        // Chooses last list when both bullet and checklist exist
        let mixed = "- Bullet\n\n- [ ] Task one\n- [x] Task done"
        let res2 = NoteMarkdown.appendItems(["Task two"], toLastListIn: mixed)
        XCTAssertEqual(res2.markdown, "- Bullet\n\n- [ ] Task one\n- [x] Task done\n- [ ] Task two")
        XCTAssertEqual(res2.selection, NSRange(location: res2.markdown.utf16.count, length: 0))

        // Ignores ordered lists when searching for last bullet/checklist
        let orderedOnly = "# Steps\n1. Step one"
        let res3 = NoteMarkdown.appendItems(["Added"], toLastListIn: orderedOnly)
        XCTAssertEqual(res3.markdown, "# Steps\n1. Step one\n\n- Added")

        // Creates list with clean newline spacing when none exists
        XCTAssertEqual(NoteMarkdown.appendItems([""], toLastListIn: "").markdown, "- ")
        XCTAssertEqual(NoteMarkdown.appendItems([""], toLastListIn: "# Title").markdown, "# Title\n\n- ")
        XCTAssertEqual(NoteMarkdown.appendItems([""], toLastListIn: "# Title\n").markdown, "# Title\n\n- ")
        XCTAssertEqual(NoteMarkdown.appendItems([""], toLastListIn: "# Title\n\n").markdown, "# Title\n\n- ")
        XCTAssertEqual(
            NoteMarkdown.appendItems(["Task"], toLastListIn: "# Title", defaultKind: .checklist(false)).markdown,
            "# Title\n\n- [ ] Task"
        )

        // Reuses trailing empty unchecked/bullet item when appending `[""]`
        let trailingBlankBullet = "# Notes\n- One\n- "
        let reusedBullet = NoteMarkdown.appendItems([""], toLastListIn: trailingBlankBullet)
        XCTAssertEqual(reusedBullet.markdown, trailingBlankBullet)
        XCTAssertEqual(reusedBullet.selection, NSRange(location: trailingBlankBullet.utf16.count, length: 0))

        let trailingBlankCheck = "# Tasks\n- [ ] "
        let reusedCheck = NoteMarkdown.appendItems([""], toLastListIn: trailingBlankCheck)
        XCTAssertEqual(reusedCheck.markdown, trailingBlankCheck)
        XCTAssertEqual(reusedCheck.selection, NSRange(location: trailingBlankCheck.utf16.count, length: 0))

        // Does not reuse indented or checked empty items
        let indentedBlank = "- Parent\n  - "
        let notReusedIndent = NoteMarkdown.appendItems([""], toLastListIn: indentedBlank)
        XCTAssertEqual(notReusedIndent.markdown, "- Parent\n  - \n- ")

        let checkedBlank = "- [x] "
        let notReusedChecked = NoteMarkdown.appendItems([""], toLastListIn: checkedBlank)
        XCTAssertEqual(notReusedChecked.markdown, "- [x] \n- [ ] ")
    }

    func testSynthesizedDirectoryBodyUsesRelativeLinksAndCleanTitles() {
        let entries = [
            WorkspaceEntrySummary(
                path: "path1/child.md",
                title: "Child [Draft]",
                preview: nil,
                updatedAt: .now,
                dueDateString: nil,
                dueDate: nil,
                tags: [],
                isContact: false,
                phone: nil,
                email: nil,
                role: nil,
                directoryLabel: "path1",
                icon: nil,
                isPinned: false
            ),
            WorkspaceEntrySummary(
                path: "path1/subdir/README.md",
                title: "Sub Folder",
                preview: nil,
                updatedAt: .now,
                dueDateString: nil,
                dueDate: nil,
                tags: [],
                isContact: false,
                phone: nil,
                email: nil,
                role: nil,
                directoryLabel: "path1/subdir",
                icon: nil,
                isPinned: false
            ),
        ]
        let body = NoteMarkdown.synthesizedDirectoryBody(forDocumentPath: "path1/README.md", descendants: entries)
        XCTAssertEqual(body, "# Path1\n\n- [Child (Draft)](child.md)\n- [Sub Folder](subdir/README.md)")
        XCTAssertEqual(
            MarkdownBlocks.extractLinkedWorkspacePaths(from: body, sourcePath: "path1/README.md"),
            Set(["path1/child.md", "path1/subdir/README.md"])
        )
    }

    @MainActor
    func testInteractionModesControlTextEditingChecklistsAndFormattingBar() throws {
        let body = "# Plan\n- [ ] Task one"
        func makeEditor(mode: EditorInteractionMode, pendingSelectionToken: Int = 0, pendingSelectionRange: NSRange? = nil) -> BlockNoteEditor {
            BlockNoteEditor(
                path: "plan.md",
                body: body,
                interactionMode: mode,
                autoFocus: false,
                focusTitleTrigger: 0,
                assetRevisionTick: 0,
                pendingInsertToken: 0,
                pendingInsertText: nil,
                pendingSelectionToken: pendingSelectionToken,
                pendingSelectionRange: pendingSelectionRange,
                liveMarkers: [],
                liveHighlights: [],
                localCollaboratorColor: .systemRed,
                linkIcons: [:],
                imageProvider: { _ in nil },
                onEdit: { _ in },
                onCreateOrOpenSubNote: { _ in },
                onOpenLinkedTarget: { _, _ in },
                onOpenTag: { _ in },
                onTapImage: { _, _ in },
                onInsertPhoto: {},
                onFocusChange: { _ in },
                onSelectionChange: { _ in }
            )
        }

        let controller = BlockNoteEditorController()
        controller.configure(from: makeEditor(mode: .reading))
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        controller.view.layoutIfNeeded()

        let textView = try XCTUnwrap(controller.view.subviews.first(where: { $0 is UITextView }) as? UITextView)
        XCTAssertFalse(textView.isEditable)
        XCTAssertTrue(textView.isSelectable)
        #if !targetEnvironment(macCatalyst)
        XCTAssertNil(textView.inputAccessoryView)
        #endif
        let readingCheckbox = try XCTUnwrap(findButton(identifier: "Checklist item", in: controller.view))
        XCTAssertTrue(readingCheckbox.isUserInteractionEnabled)

        controller.configure(from: makeEditor(mode: .locked))
        controller.view.layoutIfNeeded()
        XCTAssertFalse(textView.isEditable)
        let lockedCheckbox = try XCTUnwrap(findButton(identifier: "Checklist item", in: controller.view))
        XCTAssertFalse(lockedCheckbox.isUserInteractionEnabled)

        let targetLoc = body.utf16.count
        controller.configure(from: makeEditor(
            mode: .editing,
            pendingSelectionToken: 1,
            pendingSelectionRange: NSRange(location: targetLoc, length: 0)
        ))
        controller.view.layoutIfNeeded()
        XCTAssertTrue(textView.isEditable)
        XCTAssertEqual(textView.selectedRange, NSRange(location: targetLoc, length: 0))
        #if targetEnvironment(macCatalyst)
        XCTAssertNil(textView.inputAccessoryView)
        let desktopBar = try XCTUnwrap(controller.view.subviews.first(where: { $0 is MarkdownFormattingBar }) as? MarkdownFormattingBar)
        XCTAssertFalse(desktopBar.isHidden)
        #else
        XCTAssertTrue(textView.inputAccessoryView is MarkdownKeyboard)
        #endif
    }

    @MainActor
    func testFormattingBarHeadingButtonReflectsAndCyclesLevels() throws {
        let bar = MarkdownFormattingBar(showsDismissButton: false)
        let headingButton = try XCTUnwrap(findButton(identifier: "format-heading", in: bar))
        XCTAssertEqual(headingButton.accessibilityLabel, "Heading")
        XCTAssertEqual(headingButton.accessibilityValue, "None")
        XCTAssertEqual(headingButton.configuration?.attributedTitle.map { String($0.characters) }, "H")
        XCTAssertFalse(headingButton.isSelected)

        for level in 1...3 {
            bar.updateActiveFormats(NoteMarkdown.ActiveFormats(
                headingLevel: level,
                isBold: false,
                isBullet: false,
                isChecklist: false,
                isOrdered: false
            ))
            XCTAssertEqual(headingButton.configuration?.attributedTitle.map { String($0.characters) }, "H\(level)")
            XCTAssertEqual(headingButton.accessibilityValue, "Heading \(level)")
            XCTAssertTrue(headingButton.isSelected)
        }

        bar.updateActiveFormats(NoteMarkdown.ActiveFormats(
            headingLevel: nil,
            isBold: false,
            isBullet: false,
            isChecklist: false,
            isOrdered: false
        ))
        XCTAssertEqual(headingButton.configuration?.attributedTitle.map { String($0.characters) }, "H")
        XCTAssertEqual(headingButton.accessibilityValue, "None")
        XCTAssertFalse(headingButton.isSelected)
    }

    @MainActor
    func testEditorControllerCyclesHeadingViaFormattingBar() throws {
        var editedBody = "Intro\nSection"
        let controller = BlockNoteEditorController()
        let parent = BlockNoteEditor(
            path: "note.md",
            body: editedBody,
            interactionMode: .editing,
            autoFocus: false,
            focusTitleTrigger: 0,
            assetRevisionTick: 0,
            pendingInsertToken: 0,
            pendingInsertText: nil,
            liveMarkers: [],
            liveHighlights: [],
            localCollaboratorColor: .systemRed,
            linkIcons: [:],
            imageProvider: { _ in nil },
            onEdit: { editedBody = $0 },
            onCreateOrOpenSubNote: { _ in },
            onOpenLinkedTarget: { _, _ in },
            onOpenTag: { _ in },
            onTapImage: { _, _ in },
            onInsertPhoto: {},
            onFocusChange: { _ in },
            onSelectionChange: { _ in }
        )
        controller.configure(from: parent)
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 600, height: 600)
        controller.view.layoutIfNeeded()

        let textView = try XCTUnwrap(controller.view.subviews.first(where: { $0 is UITextView }) as? UITextView)
        textView.selectedRange = NSRange(location: "Intro\nSec".utf16.count, length: 0)

        let bar: MarkdownFormattingBar
        #if targetEnvironment(macCatalyst)
        bar = try XCTUnwrap(controller.view.subviews.first(where: { $0 is MarkdownFormattingBar }) as? MarkdownFormattingBar)
        #else
        let keyboard = try XCTUnwrap(textView.inputAccessoryView as? MarkdownKeyboard)
        bar = keyboard.formattingBar
        #endif
        let headingButton = try XCTUnwrap(findButton(identifier: "format-heading", in: bar))

        headingButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(editedBody, "Intro\n# Section")
        XCTAssertEqual(headingButton.configuration?.attributedTitle.map { String($0.characters) }, "H1")

        headingButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(editedBody, "Intro\n## Section")
        XCTAssertEqual(headingButton.configuration?.attributedTitle.map { String($0.characters) }, "H2")

        headingButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(editedBody, "Intro\n### Section")
        XCTAssertEqual(headingButton.configuration?.attributedTitle.map { String($0.characters) }, "H3")

        headingButton.sendActions(for: .touchUpInside)
        XCTAssertEqual(editedBody, "Intro\nSection")
        XCTAssertEqual(headingButton.configuration?.attributedTitle.map { String($0.characters) }, "H")
    }

    private func findButton(identifier: String, in root: UIView) -> UIButton? {
        if let button = root as? UIButton, button.accessibilityIdentifier == identifier {
            return button
        }
        for child in root.subviews {
            if let found = findButton(identifier: identifier, in: child) {
                return found
            }
        }
        return nil
    }

    private func applying(_ edit: MarkdownEdit, to text: String) -> String {
        (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
    }
}
