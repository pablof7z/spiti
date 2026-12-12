# Tasks: Full Markdown Rendering and Parser-Backed Editing (Spec 029)

**Input**: `specs/029-native-markdown-rendering/plan.md`

## Phase 1: Project Setup & Codec Hardening
- [ ] T001 Add `swiftlang/swift-markdown` SPM package to `apps/ios/project.yml` and regenerate `apps/ios/Spiti.xcodeproj` via `xcodegen generate --spec apps/ios/project.yml`.
- [ ] T002 Harden `apps/ios/Spiti/SegmentedDocumentCodec.swift`: skip GFM table lines in `leadNoteRange`, prevent unclosed fences from swallowing subsequent checklists/widgets, and avoid stealing 4-space indented code lines as titles/checklists/images.

## Phase 2: Step 1 — `swift-markdown` Parser & Rich Read Mode
- [ ] T003 Create `apps/ios/Spiti/MarkdownProseParser.swift` with `UTF8ToUTF16SourceMapper`, code-aware `[[wikilink]]` masking, `Document(parsing:options: [.disableSmartOpts])`, whole-text `WorkspaceHashtags.spans(in:)` filtering, `NSDataDetector` bare autolinks, and `Table.Cell` `colspan`/`rowspan` support.
- [ ] T004 Create `apps/ios/Spiti/MarkdownReadView.swift` rendering GFM tables (horizontal scroll, alignment, spans, inline cells), copyable monospace code cards with language badge, H1–H6, blockquotes with accent bars, horizontal rules, nested lists, tappable wikilink pills, tappable `#hashtags`, and live collaborator presence/highlights.
- [ ] T005 Wire `MarkdownReadView` into `apps/ios/Spiti/SegmentedNoteEditor.swift` for `!allowsDocumentEditing` (`.reading` and `.locked`), keeping `SegmentedChecklistSection`, images, real widgets (`pinned`/`recent`/`due`), and live collaboration intact.

## Phase 3: Step 2 — In-Place Styled Markdown Edit Mode
- [ ] T006 Add `MarkdownProseStyler` (in `MarkdownProseParser.swift`) using `swift-markdown` (`.disableSmartOpts`) + `UTF8ToUTF16SourceMapper` to produce lossless `NSAttributedString` styling ranges over raw Markdown source.
- [ ] T007 Refactor `apps/ios/Spiti/SegmentedProseTextView.swift` to edit the real Markdown buffer in-place with `MarkdownProseStyler`, deleting `inlineTokenRegex`, `parseProseMarkdown`, `extractLinesFromTextView`, and Myers-diff `ProseOffsetMap` while preserving toolbar actions, autocomplete, `SmartURLPaste`, bullet/checklist shortcuts, and exact 1:1 `liveMarkers`/`liveHighlights`.

## Phase 4: Verification & UI Review
- [ ] T008 Add `apps/ios/SpitiTests/MarkdownReadParserTests.swift` covering GFM rendering and all `/interrogate` edge cases; update `apps/ios/SpitiTests/SegmentedEditorTests.swift` for lossless in-place editing.
- [ ] T009 Run `xcodegen generate --spec apps/ios/project.yml`, `python3 apps/ios/scripts/check-ios-guardrails.py`, and `SpitiTests`.
- [ ] T010 Verify rendered read mode and styled edit mode on an iOS simulator (Light/Dark + Dynamic Type) and report observed results.
