# Data Model: Full Markdown Rendering and Parser-Backed Editing

**Feature**: `029-native-markdown-rendering` | **Date**: 2026-12-12

## 1. Document Segmentation (`SegmentedDocumentCodec`)

In Step 1, `SegmentedBlock` remains unchanged (`.prose`, `.checklist`, `.widget`, `.image`) and `.prose` renders via `MarkdownReadView` when in `.reading` / `.locked` mode.

In Step 2, `SegmentedBlock` extends to isolate complex lossless blocks so edit mode never routes tables or fenced code blocks through `UITextView` WYSIWYG attribute scraping:

```text
SegmentedBlock
├── .prose(id: UUID, text: String)
├── .checklist(id: UUID, items: [SegmentedChecklistItem])
├── .widget(id: UUID, block: EmbeddedWidgetBlock, rawFence: String)
├── .image(id: UUID, alt: String, target: String)
├── .codeBlock(id: UUID, language: String?, code: String, rawMarkdown: String)   // Step 2
└── .table(id: UUID, rawMarkdown: String)                                        // Step 2
```

### Validation & Round-Trip Rules
- **Widget precedence**: Fences matching `EmbeddedWidgetParser` (` ```spiti-widget `) MUST always parse as `.widget`, never `.codeBlock`.
- **Byte-for-byte preservation**: When `old[index] == new[index]` in `SegmentedDocumentCodec.applyingChanges(from:to:in:)`, the original source substring is kept untouched.
- **ID reconciliation**: `reconcileIDs(from:into:)` matches `.codeBlock` and `.table` by exact `rawMarkdown` first, then positional fallback within the same block kind, preserving SwiftUI identity and focus during live updates.
- **Range tracking**: Every block in `SegmentedDocument.blocks` has a matching UTF-16 `NSRange` in `SegmentedDocument.blockRanges` covering its exact source span in the note body.

## 2. Read-Mode AST Projection (`MarkdownReadModel`)

Read mode parses each `.prose` (and in Step 2, `.table` / `.codeBlock`) Markdown fragment via `Markdown.Document(parsing:)` into lightweight SwiftUI-renderable block nodes:

- **Block nodes**:
  - `heading(level: Int, inlines: [MarkdownReadInline])` (levels 1–6)
  - `paragraph(inlines: [MarkdownReadInline])`
  - `blockquote(children: [MarkdownReadBlock])` (supports nested quotes and multi-paragraph quotes)
  - `unorderedList(items: [MarkdownReadListItem])` (supports nested sub-lists and standalone bullet link previews)
  - `orderedList(startIndex: Int, items: [MarkdownReadListItem])`
  - `table(alignments: [ColumnAlignment], header: [[MarkdownReadInline]], rows: [[[MarkdownReadInline]]])`
  - `codeBlock(language: String?, code: String)`
  - `thematicBreak`
  - `rawHTMLFallback(text: String)` (rendered safely as plain/monospace text)

- **Inline nodes** (`MarkdownReadInline`):
  - `text(String, traits: InlineTraits)` where `InlineTraits` is an `OptionSet`: `.bold`, `.italic`, `.strikethrough`
  - `inlineCode(String)` (never scanned for wikilinks or hashtags)
  - `link(target: String, label: [MarkdownReadInline], usesWikilink: Bool, explicitAlias: String?)`
  - `hashtag(tag: String, traits: InlineTraits)` (derived exclusively via `WorkspaceHashtags.spans(in:)`)
  - `softBreak` / `lineBreak`

## 3. Edit-Mode Prose Model (`SegmentedProseLine`, Step 2)

Replaces the flat regex-populated `SegmentedInlineSegment` enum in `SegmentedProseTextView.swift`:

- **Line kinds** (`SegmentedProseLineKind`):
  - `heading(level: Int)` (1–6; toolbar exposes H1–H3 + Body, H4–H6 preserved cleanly)
  - `bullet(indent: String)`
  - `ordered(indent: String, marker: String)`
  - `blockquote(depth: Int)`
  - `thematicBreak`
  - `body`
- **Composable inline runs**:
  - `text(String, traits: InlineTraits)` (supports combined bold + italic + strikethrough)
  - `code(String)`
  - `link(target: String, fallbackLabel: String, explicitAlias: String?, usesWikilink: Bool)`
- **Source preservation**:
  - `sourcePrefix: String?` preserves original list markers (`*` vs `-` vs `+`), ordered numbers, and indentation.
  - `ProseOffsetMap` continues mapping UTF-16 display positions to Markdown source offsets for `LiveCollaboratorMarker`, `AuthoredRange`, and `SmartURLPaste`.
