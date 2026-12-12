# Implementation Plan: Full Markdown Rendering and Parser-Backed Editing

**Branch**: `feat/unified-markdown-sync` | **Date**: 2026-12-12 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/029-native-markdown-rendering/spec.md`, updated with all 14 verified findings from `/interrogate`.

## Summary

Replace Spiti+'s ad-hoc regex Markdown parser with Apple's official `swiftlang/swift-markdown` (`cmark-gfm`) parser in two independently verifiable steps:
1. **Step 1 — Full Read-Mode GFM Rendering**: Add `swiftlang/swift-markdown` to `apps/ios/project.yml` and render prose segments in `.reading` / `.locked` mode via a native SwiftUI AST renderer (`MarkdownReadView`) supporting GFM tables (including `colspan`/`rowspan` and wikilinks inside cells), copyable fenced code blocks, H1–H6, blockquotes with accent bars, horizontal rules, nested lists, nested inline formatting, and bare-URL autolinks—while keeping native interactive checklists, images, real embedded widgets (`pinned`, `recent`, `due`), wikilink pills, `#hashtags`, and live collaborator presence/highlights intact.
2. **Step 2 — In-Place Styled Markdown Edit Mode (Zero Re-Serialization)**: Replace `parseProseMarkdown`, `inlineTokenRegex`, and attribute-scraping re-serialization in `SegmentedProseTextView` with **in-place `swift-markdown` syntax styling** (Bear / iA Writer style: `swift-markdown` with `.disableSmartOpts` styles the real Markdown text buffer using exact UTF-8-byte-to-UTF-16 `SourceRange` offsets—large headings with muted `#`, bold/italic/strikethrough with muted delimiters, monospace code blocks/tables, tinted links/wikilinks/tags). Because the `UITextView` holds the real Markdown string directly, editing is 100% lossless (preserving `_italic_`, `__bold__`, backslash escapes, reference links, nested code blocks, and tables byte-for-byte), `ProseOffsetMap` becomes an exact 1:1 identity map, and no fragile `.table`/`.codeBlock` block-kind transitions are needed.

## Technical Context

**Language/Version**: Swift 5 (Xcode / SwiftPM), iOS 26.0+ & Mac Catalyst 14.5+

**Primary Dependencies**: SwiftUI, UIKit, `Yams` (6.2.2), `NotesPeer` (local), and **`swiftlang/swift-markdown`** (`0.7.3`+ / latest compatible wrapping `cmark-gfm`)

**Storage**: Local workspace Markdown files synced via `NotesPeer` (file-backed Markdown remains the source of truth)

**Testing**: XCTest (`SpitiTests`), UI review tests (`SpitiUIReviewTests`), and `apps/ios/scripts/check-ios-guardrails.py`

**Target Platform**: iOS 26.0+ (iPhone, iPad) and Mac Catalyst (macOS 14.5+)

**Project Type**: Native iOS / Mac Catalyst mobile & desktop app (`apps/ios/Spiti`)

**Constraints**:
- Always parse with `Markdown.Document(parsing: source, options: [.disableSmartOpts])` so `CMARK_OPT_SMART` never mutates wikilink targets (`[[Trader Joe's.md]]`) or ASCII punctuation.
- Mask `[[target|alias]]` wikilinks (outside code spans/blocks) before `cmark-gfm` parsing so `|` never splits GFM table cells or drops trailing columns.
- Convert `swift-markdown` `SourceLocation` (1-based line + UTF-8 byte column) to UTF-16 `NSRange` via a dedicated `UTF8ToUTF16SourceMapper` so emoji/accented notes never slice mid-character.
- Run `WorkspaceHashtags.spans(in:)` on the whole prose string (filtering against AST code/link/wikilink ranges) rather than on individual leaf `Text` slices so `#tag` detection matches `WorkspaceIndex` identically.
- Detect bare GFM URLs/emails in non-code/non-link text via `NSDataDetector` (since `swift-markdown` omits `cmark-gfm`'s `autolink` extension).
- Preserve real widget fences (`pinned`, `recent`, `due` in `EmbeddedWidgetParser`), guard `SegmentedDocumentCodec.leadNoteRange` against leading GFM tables, and avoid swallowing checklists/widgets on unclosed fences or shredding indented code blocks.
- Keep live collaborator cursors and highlights (`liveMarkers`, `liveHighlights`) visible in `.reading` mode as well as `.editing` mode.

## Constitution Check

- **I. Household Control**: PASS (no agent automation added; read-only/lock modes respected).
- **II. Privacy by Default**: PASS (`swift-markdown` and `NSDataDetector` run 100% locally on-device).
- **III. Clear App Ownership**: PASS (Markdown files stay standard, lossless, and readable; segmentation stays behind `SegmentedDocumentCodec`).
- **IV. Reliable and Reversible Changes**: PASS (Step 1 does not touch the save path; Step 2 edits the real Markdown buffer directly with zero lossy AST re-serialization).
- **V. Verification on Real Workflows**: PASS (unit tests for all 14 `/interrogate` edge cases, `check-ios-guardrails.py`, `SpitiTests`, and simulator UI review in Light/Dark + Dynamic Type).

## Project Structure

```text
apps/ios/
├── project.yml                               # Add swiftlang/swift-markdown SPM package
├── Spiti.xcodeproj/project.pbxproj           # Regenerated via xcodegen
├── scripts/check-ios-guardrails.py           # Existing guardrails
├── Spiti/
│   ├── MarkdownProseParser.swift             # NEW: swift-markdown AST walker, wikilink masking, UTF-8->UTF-16 mapper, whole-block hashtags, NSDataDetector autolinks
│   ├── MarkdownReadView.swift                # NEW: Native SwiftUI GFM read renderer (tables w/ spans, copyable code cards, H1-H6, quote bars, rules, pills, live presence banner/highlights)
│   ├── SegmentedDocumentCodec.swift          # Fix leadNoteRange for GFM tables, handle unclosed fences & indented code safely
│   ├── SegmentedNoteEditor.swift             # Route !allowsDocumentEditing prose to MarkdownReadView (preserving liveMarkers/liveHighlights)
│   └── SegmentedProseTextView.swift          # Step 2: Replace regex + attribute-scraping with in-place swift-markdown syntax styling on real Markdown source
└── SpitiTests/
    ├── MarkdownReadParserTests.swift         # NEW: Comprehensive GFM + all 14 interrogate edge-case tests
    └── SegmentedEditorTests.swift            # Updated & expanded lossless edit + Setext/table/fence/nested-style tests
```

## Two-Step Delivery Sequence

### Step 1: Full Read-Mode GFM Rendering
1. Add `swiftlang/swift-markdown` to `apps/ios/project.yml` and regenerate `Spiti.xcodeproj` via `xcodegen`.
2. Fix `SegmentedDocumentCodec.swift`:
   - Skip GFM table lines (`| ... |`) in `leadNoteRange` so quick-note edits cannot overwrite a leading table header.
   - Ensure unclosed fences only swallow lines if a matching closing fence exists (so a half-typed fence never swallows subsequent checklists or `pinned`/`recent`/`due` widgets).
   - Avoid stealing 4-space indented code lines (`    # comment`, `    - [ ] code`, `    ![a](b)`) as titles, checklists, or images when preceded by a blank line / indented code context.
3. Build `MarkdownProseParser.swift`:
   - `UTF8ToUTF16SourceMapper` for exact `SourceRange` → `NSRange` conversion on emoji/Unicode text.
   - Code-aware wikilink masking before `Document(parsing:options: [.disableSmartOpts])` so `[[target|alias]]` works inside GFM table cells without splitting columns.
   - Whole-text `WorkspaceHashtags.spans(in:)` filtered against AST code/link/wikilink ranges.
   - `NSDataDetector` bare-URL/email autolink pass on non-code/non-link text.
   - `Table.Cell` `colspan`/`rowspan` support in `MarkdownReadBlock.table`.
4. Build `MarkdownReadView.swift` and wire it in `SegmentedNoteEditor.swift` for `!allowsDocumentEditing`, preserving `liveMarkers`/`liveHighlights` visibility (fallback to live-presence overlay or inline collaborator indicator when active markers/highlights are present in `.reading` mode).

### Step 2: In-Place Styled Markdown Edit Mode
1. Replace `parseProseMarkdown`, `inlineTokenRegex`, `extractLinesFromTextView`, and `ProseOffsetMap` Myers diff in `SegmentedProseTextView.swift` with `MarkdownProseStyler` powered by `swift-markdown` (`options: [.disableSmartOpts]`) + `UTF8ToUTF16SourceMapper`.
2. Style the real Markdown source in-place in `UITextView`:
   - H1–H6 sized/weighted with muted `#` prefixes.
   - Bold, italic, bold+italic, strikethrough with muted syntax delimiters (`**`, `*`, `_`, `__`, `~~`).
   - Inline code & fenced code blocks in monospace with subtle surface tint.
   - GFM tables in monospace so pipes and columns stay readable and 100% lossless.
   - Blockquotes indented + italic/secondary; horizontal rules muted; wikilinks and Markdown links tinted and tappable; `#hashtags` colored via `WorkspaceHashtags.spans(in:)`.
   - Keep toolbar actions (Headings, Bold, Bullet, Checklist, Create Page, Insert Photo), Return continuation for bullets, live `[] ` → checklist spawn, `@page`/`@member`/`#tag` autocomplete, `SmartURLPaste`, and exact 1:1 `liveMarkers`/`liveHighlights` mapping.
3. Verify `SegmentedEditorTests`, `MarkdownReadParserTests`, `check-ios-guardrails.py`, and simulator UI review across Light/Dark mode and Dynamic Type.

## Complexity Tracking

No constitution violations; switching Step 2 to in-place styled Markdown editing *reduces* complexity by deleting attribute-scraping re-serialization, Myers-diff `ProseOffsetMap`, and extra `.table`/`.codeBlock` block-kind transition state.
