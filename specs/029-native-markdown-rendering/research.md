# Research: Full Markdown Rendering and Parser-Backed Editing

**Feature**: `029-native-markdown-rendering` | **Date**: 2026-12-12

## 1. Markdown Parser Choice

- **Decision**: Add Apple's official [`swiftlang/swift-markdown`](https://github.com/swiftlang/swift-markdown) SPM package (wrapping `cmark-gfm`) to `apps/ios/project.yml` and regenerate `Spiti.xcodeproj` via `xcodegen`.
- **Rationale**:
  - Full CommonMark + GitHub Flavored Markdown support out of the box: tables (with column alignments), fenced & indented code blocks (with language info strings), H1–H6, blockquotes, horizontal rules, nested lists, strikethrough, autolinks, and arbitrary nested inline emphasis (`***bold italic***`, `_italic_`, `__bold__`, links inside bold, etc.).
  - Exposes a typed Swift AST (`Markdown.Document`, `MarkupVisitor`, `MarkupWalker`) with exact `SourceRange` (line/column) positions on every node.
  - Pure Swift + C (`cmark-gfm`), zero WebKit/HTML overhead, works identically on iOS 26 and Mac Catalyst.
- **Alternatives considered**:
  - *Foundation `AttributedString(markdown:)`*: Uses `cmark` internally, but collapses block structure into `PresentationIntent` runs without clean table/code-block layout primitives and offers poor control for Spiti+'s wikilink pills and custom copyable code cards.
  - *Third-party `MarkdownUI`*: Pulls in a large opinionated rendering dependency that fights Spiti+'s native segmented canvas, wikilink pill attachments, hashtag coloring, and iOS 26 HIG design system.
  - *Extending the existing regex in `SegmentedProseTextView`*: Rejected. Regexes cannot parse recursive/nested CommonMark grammar, escape rules, code spans vs. emphasis, or GFM tables without compounding fragility.

## 2. Read Mode vs. Edit Mode Architecture

- **Decision**: Two-step delivery using the existing `EditorInteractionMode` (`locked` / `reading` / `editing`) already in `SegmentedNoteEditor`:
  - **Step 1 (Read Mode)**: When `!interactionMode.allowsDocumentEditing` (both `.reading` and `.locked`), render prose segments through a dedicated native SwiftUI `MarkdownReadView` driven by `swift-markdown`'s AST—rendering GFM tables, monospace code cards (with language badge + copy button), quote bars, horizontal rules, H1–H6, nested lists, nested inline styles, tappable wikilink pills, and tappable `#hashtags`. Native checklists, standalone images, embedded widgets, and frontmatter remain unchanged in `SegmentedNoteEditor`.
  - **Step 2 (Edit Mode)**: Replace `parseProseMarkdown` and `inlineTokenRegex` in `SegmentedProseTextView` with a `swift-markdown` AST walker (`MarkdownProseParser`), and promote GFM tables and fenced code blocks to dedicated raw-editable blocks (or raw monospace blocks within the segmented canvas) so editing them is 100% lossless and untouched blocks remain byte-for-byte identical.
- **Rationale**:
  - Pages already default to read mode (`ae0777b`), so Step 1 ships immediate, high-impact visual polish with zero risk to document persistence, CRDT/peer sync, or live collaboration cursors.
  - Separating complex blocks (tables, fenced code blocks) from WYSIWYG prose editing avoids building a brittle WYSIWYG table editor inside `UITextView` and matches how embedded widgets already work ("Edit Source").
- **Alternatives considered**:
  - *Full WYSIWYG table + code editor inside `UITextView`*: High engineering cost, fragile cursor/selection mapping, high risk of corrupting Markdown syntax on save.
  - *Raw plain-text Markdown editor for the entire page in edit mode*: Regresses the existing styled prose editing experience (headings, bold, bullets, inline link pills, `@page`/`@member`/`#tag` autocomplete) that household members already use.

## 3. Domain Extensions (`[[wikilinks]]` and `#hashtags`) with `swift-markdown`

- **Decision**: Parse Markdown with `swift-markdown` first, then run wikilink scanning and `WorkspaceHashtags.spans(in:)` **only on leaf `Markdown.Text` nodes** (never inside `InlineCode`, `CodeBlock`, `Link` destinations, or `InlineHTML`).
- **Rationale**:
  - Guarantees `[[note]]`, `#tag`, and `*stars*` inside `` `inline code` `` or ` ``` ` fences are never misparsed as links, tags, or emphasis.
  - Preserves the repository guardrail (`single-hashtag-parser` in `check-ios-guardrails.py`) by routing all hashtag detection exclusively through `WorkspaceHashtags.spans(in:)`.

## 4. Lossless Round-Trip & Codec Boundary

- **Decision**: Keep all document-level segmentation and range projection behind `SegmentedDocumentCodec` (preserving the `single-codec-boundary` guardrail). Use `swift-markdown` inside `SegmentedDocumentCodec` / a dedicated `MarkdownASTParser` helper to identify top-level GFM tables and fenced code blocks (excluding `spiti-widget` fences, which remain `.widget` blocks) with exact UTF-16 `NSRange` spans for `applyingChanges(from:to:in:)`.
- **Rationale**:
  - `SegmentedDocumentCodec.applyingChanges(from:to:in:)` already replaces only modified block ranges and preserves untouched blocks verbatim. Giving `.table` and `.codeBlock` their own block cases (or raw source spans) makes untouched tables and code blocks automatically byte-for-byte preserved.
- **Alternatives considered**:
  - *Re-serializing the entire `swift-markdown` AST back to Markdown on every save*: Rejected because `cmark-gfm` formatting normalizes list markers, table padding, and link styles, causing noisy diffs in synced Markdown files.

## 5. Nested Inline Formatting in Edit Mode

- **Decision**: Replace the mutually exclusive `SegmentedInlineSegment` enum cases (`.bold`, `.italic`, `.code`, `.strikethrough`) with composable inline traits (`OptionSet` for `bold`, `italic`, `strikethrough`, plus mutually exclusive `code` and `link`), populated directly from `swift-markdown`'s inline AST (`Strong`, `Emphasis`, `Strikethrough`, `InlineCode`, `Link`, and wikilink splits on `Text`).
- **Rationale**:
  - Supports `***bold italic***`, `~~**bold strike**~~`, and formatted link labels cleanly instead of dropping one style when styles nest.
  - Eliminates `inlineTokenRegex` completely.
