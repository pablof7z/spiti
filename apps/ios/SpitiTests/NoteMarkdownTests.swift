import Foundation
@testable import SpitiPlatform
@testable import SpitiMarkdown
@testable import SpitiDesignSystem
import SwiftUI
import UIKit
import XCTest
@testable import Spiti
@testable import SpitiCore

final class NoteMarkdownTests: XCTestCase {
    func testDoesNotParseListItemsInsideLiteralCode() {
        let text = "```md\n- [x] literal\n```\n`**literal**` and **bold**"
        let markdown = NoteMarkdown(text)
        XCTAssertTrue(markdown.listItems.isEmpty)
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

    func testRemovedViewLinksStayPlainText() {
        for token in ["[[todo:|Open Todos]]", "[[calendar:view=week|Open Calendar]]"] {
            let text = "- " + token
            let markdown = NoteMarkdown(text)
            XCTAssertTrue(markdown.linkSpans.isEmpty)
            XCTAssertNil(MarkdownBlocks.parseItemLink(token).target)
        }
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

    func testSmartURLPasteCustomSchemeURIs() {
        let base = "See "
        let caret = NSRange(location: base.utf16.count, length: 0)
        for uri in [
            "tts29://1e5c2840b9203a43126d2d9e14659d8da2dbad3a4f30ccf839df282e52c220ca",
            "spiti://personal/test/dry-run-reconcile/2026-12-22-0628-to-1028",
            "custom-plugin://item/42",
        ] {
            let decision = SmartURLPaste.decidePaste(
                in: NoteMarkdown(base),
                selection: caret,
                pastedText: "  \(uri)  "
            )
            guard case .insertLink(let edit) = decision else {
                return XCTFail("Expected .insertLink for \(uri), got \(decision)")
            }
            XCTAssertEqual(applying(edit, to: base), "See [[\(uri)]]")
        }

        let selected = "Listen here"
        let selRange = NSRange(location: 0, length: selected.utf16.count)
        let wrapDecision = SmartURLPaste.decidePaste(
            in: NoteMarkdown(selected),
            selection: selRange,
            pastedText: "tts29://abc-123"
        )
        guard case .wrapSelection(let wrapEdit) = wrapDecision else {
            return XCTFail("Expected .wrapSelection for custom URI, got \(wrapDecision)")
        }
        XCTAssertEqual(applying(wrapEdit, to: selected), "[Listen here](tts29://abc-123)")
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
                tags: [],
                documentKind: .note,
                directoryLabel: "path1",
                icon: nil,
                isPinned: false
            ),
            WorkspaceEntrySummary(
                path: "path1/subdir.md",
                title: "Sub Folder",
                preview: nil,
                updatedAt: .now,
                tags: [],
                documentKind: .note,
                directoryLabel: "path1/subdir",
                icon: nil,
                isPinned: false
            ),
        ]
        let body = NoteMarkdown.synthesizedDirectoryBody(forDocumentPath: "path1.md", descendants: entries)
        XCTAssertEqual(body, "# Path1\n\n- [Child (Draft)](path1/child.md)\n- [Sub Folder](path1/subdir.md)")
        XCTAssertEqual(
            MarkdownBlocks.extractLinkedWorkspacePaths(from: body, sourcePath: "path1.md"),
            Set(["path1/child.md", "path1/subdir.md"])
        )
    }

    private func applying(_ edit: MarkdownEdit, to text: String) -> String {
        (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
    }
}
