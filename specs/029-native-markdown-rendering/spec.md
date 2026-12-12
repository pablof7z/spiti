# Feature Specification: Full Markdown Rendering and Parser-Backed Editing

**Feature Branch**: `feat/unified-markdown-sync`

**Created**: 2026-12-12

**Status**: Draft

**Input**: User description: "Fix Spiti+'s Markdown properly in two steps: (1) render full Markdown in read mode (tables, fenced code blocks, blockquotes, horizontal rules, H1-H6, nested inline styles) alongside native interactive checklists, images, and widgets; (2) replace the brittle regex-based prose parser in edit mode with a real Markdown parser while keeping tables and fenced code blocks lossless."

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Rich Read Mode for Full GFM Notes (Priority: P1)

When a household member opens any note in Spiti+ (which defaults to read mode), standard GitHub Flavored Markdown renders cleanly and legibly—including tables, fenced code blocks, multi-level headings (H1–H6), blockquotes with visual accent bars, horizontal rules, nested inline emphasis, strikethrough, inline code, links, wikilinks, and hashtags—while keeping native interactive checklists, standalone images, and embedded widgets working seamlessly inline.

**Why this priority**: Most note opens are for reading and checking off tasks. Today, notes written by household members, agents, or external Markdown editors show raw pipe tables, raw code fences, raw `####` headings, and broken nested emphasis. Fixing read mode first delivers immediate daily value with zero risk to document saving or sync.

**Independent Test**: Open a synthetic test note containing GFM tables, fenced code blocks (with and without language tags), H1–H6 headings, blockquotes, horizontal rules, nested `***bold italic***`, `_underscore italic_`, `__bold__`, inline code, strikethrough, wikilinks, external links, hashtags, interactive checklists, standalone images, and an embedded widget in read mode; verify every element renders cleanly, links/tags remain tappable, code blocks offer one-tap copy, and checklists remain interactive.

**Acceptance Scenarios**:

1. **Given** a note in read mode containing a GFM pipe table with alignment and inline formatting in cells, **When** the user views the note, **Then** the table renders as a structured grid with header styling, readable cell padding, and horizontal scrolling when wider than the viewport.
2. **Given** a note in read mode containing a fenced code block (` ``` ` or `~~~`, with or without a language label), **When** the user views the note, **Then** it renders as a distinct monospace block with subtle surface styling, horizontal scrolling for long lines, optional language label, and a one-tap copy action—without showing raw fence delimiters.
3. **Given** a note in read mode containing H1–H6 headings, blockquotes, horizontal rules, and nested inline formatting (such as bold inside italic, links inside bold, `_italic_`, `__bold__`), **When** the user views the note, **Then** all block and inline structures render with clear visual hierarchy and no raw Markdown punctuation left behind.
4. **Given** a note in read mode mixing Markdown prose, native checklists, standalone images, embedded widgets, wikilinks, and `#hashtags`, **When** the user taps a checkbox, wikilink, external link, or `#hashtag`, **Then** each interactive element behaves identically to today without switching the note into edit mode.

---

### User Story 2 - Parser-Backed Edit Mode with Lossless Complex Blocks (Priority: P2)

When a household member enters edit mode on a note, prose editing uses a real Markdown parser instead of ad-hoc regular expressions, accurately handling headings, lists, blockquotes, nested inline styles, and wikilinks, while tables and fenced code blocks edit as lossless raw Markdown blocks so saving never corrupts or strips formatting.

**Why this priority**: Replacing the fragile regex parser removes an entire class of silent formatting corruption and syntax edge cases while preserving the fast, familiar prose + native checklist editing experience.

**Independent Test**: Enter edit mode on a note containing rich prose, nested emphasis, blockquotes, a GFM table, a fenced code block, and a checklist; edit a prose sentence and a table cell, save, and verify the underlying Markdown preserves the exact table structure, fenced code block, untouched formatting, and round-trips cleanly back to read mode.

**Acceptance Scenarios**:

1. **Given** a note containing a GFM table and a fenced code block, **When** the user taps Edit, edits unrelated prose, and exits edit mode, **Then** the table and fenced code block are preserved byte-for-byte in the saved Markdown.
2. **Given** a note in edit mode containing a GFM table or fenced code block, **When** the user edits that block, **Then** the user can edit the raw Markdown source cleanly in a monospace editor without losing alignment, pipes, indentation, or fence markers, and returning to read mode renders the updated table or code block immediately.
3. **Given** a note in edit mode containing nested inline formatting (`***bold italic***`, `_italic_`, `__bold__`, inline code containing `*stars*` or `[[brackets]]`, H4–H6, or multi-line blockquotes), **When** the user views and edits surrounding prose, **Then** code spans are never misparsed as formatting or links, and existing Markdown syntax is preserved accurately on save.
4. **Given** a note in edit mode with an active collaborator, **When** the local or remote user edits prose, **Then** live collaborator cursor/selection indicators and range-preserving saves continue to work accurately.

---

### Edge Cases

- **Unclosed or malformed fences and tables**: An unclosed code fence or half-typed pipe table renders gracefully as text without crashing or swallowing subsequent checklist/widget blocks.
- **Special characters inside code**: Wikilink syntax (`[[note]]`), hashtags (`#tag`), or asterisks (`*a*`) inside inline code or fenced code blocks MUST NOT be rendered as links, tags, or emphasis.
- **Wide tables on iPhone**: Tables with many columns or long cells scroll horizontally inside the table container without breaking the outer page width or causing horizontal page scroll.
- **Embedded widget fences (` ```spiti-widget `)**: Widget fences continue to be recognized as interactive widget blocks and MUST NOT be downgraded into ordinary code blocks.
- **Dynamic Type and Dark Mode**: All rendered Markdown blocks (tables, code blocks, blockquotes, headings, rules) adapt cleanly to Light/Dark appearance and Dynamic Type sizes.
- **Locked notes**: Locked notes render identically to read mode, with checklists remaining non-editable per existing lock rules.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: In read mode (and locked mode), Spiti+ MUST render full GitHub Flavored Markdown prose blocks—including H1–H6 headings, paragraphs, ordered and unordered lists (with nesting), blockquotes, horizontal rules, GFM tables, fenced and indented code blocks, and nested inline formatting (`**bold**`, `__bold__`, `*italic*`, `_italic_`, `***bold italic***`, `` `code` ``, `~~strikethrough~~`, links, and autolinks).
- **FR-002**: Read mode MUST preserve Spiti+ domain extensions inside prose: `[[wikilinks]]` and `[label](target)` rendered as tappable link pills (with resolved titles/icons), `#hashtags` styled with deterministic colors and tappable to filter, and linked-note previews on standalone bullet links.
- **FR-003**: Read mode MUST keep native interactive checklists, standalone images, embedded widgets, and frontmatter properties interleaved in their exact document order.
- **FR-004**: Rendered fenced code blocks in read mode MUST display in a distinct monospace container with horizontal scrolling for long lines, optional language indicator when specified, and a one-tap copy button.
- **FR-005**: Rendered GFM tables in read mode MUST display header emphasis, column alignment, readable cell spacing, inline formatting within cells, and horizontal scrolling when wider than the container.
- **FR-006**: Prose parsing in both read mode and edit mode MUST be backed by a real CommonMark/GFM parser rather than ad-hoc regular expressions for Markdown structure and inline formatting.
- **FR-007**: In edit mode, GFM tables and fenced code blocks MUST remain lossless on round-trip and be editable as raw monospace Markdown without corrupting pipes, alignment rows, indentation, or fence markers.
- **FR-008**: In edit mode, regular prose MUST retain familiar native editing affordances (headings, bold, bullets, wikilink pills, `@page`/`@member`/`#tag` autocomplete, smart URL paste, checklist conversion, and collaborator cursor overlays) while preserving Markdown structures that are not directly modified.
- **FR-009**: Untouched blocks (including tables, code blocks, widgets, and frontmatter) MUST remain byte-for-byte unchanged when editing other parts of a note, keeping Markdown files clean and readable for household members, Git/peer sync, and external tools.
- **FR-010**: Existing Spiti+ guardrails MUST continue to pass, including iOS 26 native styling, single codec boundary, single hashtag parser (`WorkspaceHashtags.spans(in:)`), and Xcode project synchronization.

### Key Entities

- **Segmented Document**: The top-level sequence of interleaved document segments derived from a note's Markdown body—comprising prose, native checklists, standalone images, embedded widgets, and (for lossless edit/render separation) structured complex blocks such as tables and fenced code blocks.
- **Parsed Markdown Prose**: A structured syntax tree produced by a standards-compliant CommonMark/GFM parser from a prose segment, enriched with Spiti+ inline extensions (`[[wikilinks]]` and `#hashtags`) only in non-code text nodes.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: 100% of standard GFM constructs in a comprehensive golden test note (tables, fenced code blocks, H1–H6, blockquotes, horizontal rules, nested emphasis, underscore emphasis, strikethrough, inline code, autolinks, nested lists) render without raw Markdown syntax leakage in read mode.
- **SC-002**: 100% of round-trip edit tests on notes containing tables, fenced code blocks, nested emphasis, and mixed checklists/widgets preserve untouched blocks byte-for-byte on save.
- **SC-003**: Zero ad-hoc Markdown regex parsers remain in the prose editor (`inlineTokenRegex` and prefix-scraping hacks are removed).
- **SC-004**: Opening and scrolling a long note with multiple tables, code blocks, and checklists remains smooth on iOS and Mac Catalyst with no layout overflow across Light/Dark mode and Dynamic Type sizes.
- **SC-005**: All existing unit tests, iOS guardrails, and UI review workflows continue to pass without regression.

## Assumptions

- Spiti+ continues to default notes to read mode (`EditorInteractionMode.reading`) with checklists interactive in read mode and full document editing behind explicit edit mode (`EditorInteractionMode.editing`).
- Inline images inside paragraphs remain rare; standalone image lines continue to render as native image blocks, while inline images in read mode fall back cleanly to alt text or inline image rendering.
- Raw HTML blocks in Markdown notes are rendered safely as plain/escaped text (no WebView or arbitrary HTML execution).
- Delivery happens in two independently verifiable phases: Phase 1 ships full read-mode rendering; Phase 2 replaces the edit-mode regex parser and adds lossless raw block editing for tables and fenced code blocks.
