# Quickstart & Validation Guide: Full Markdown Rendering

**Feature**: `029-native-markdown-rendering` | **Date**: 2026-12-12

## Prerequisites

- Xcode with iOS 26 SDK and `xcodegen` installed.
- Working tree synced with `origin/master` (or active feature branch).

## Build & Guardrail Verification

1. Regenerate the Xcode project after updating `apps/ios/project.yml` or adding Swift files:
   ```bash
   xcodegen generate --spec apps/ios/project.yml
   ```
2. Run repository iOS guardrails:
   ```bash
   python3 apps/ios/scripts/check-ios-guardrails.py
   ```
   Expected: exit code `0` with no violations.

## Unit Test Validation

Run the Spiti unit test suite (`SpitiTests`) covering:
- **Step 1 tests (`MarkdownReadParserTests`)**:
  - GFM tables (alignments, inline bold/code/links in cells, empty cells, wide tables).
  - Fenced code blocks (` ``` ` and `~~~`, language info string, unclosed fence fallback, `[[wikilink]]` and `#tag` ignored inside code).
  - H1–H6 headings, nested blockquotes, horizontal rules, nested ordered/unordered lists.
  - Nested inline styles (`***bold italic***`, `_italic_`, `__bold__`, `~~strike~~`, link inside bold, inline code containing `*stars*`).
  - Spiti+ extensions: `[[wikilink]]`, `[[target|alias]]`, `[label](url)`, `#hashtag` via `WorkspaceHashtags.spans(in:)`.
- **Step 2 tests (`SegmentedEditorTests`)**:
  - Round-trip byte-for-byte preservation of untouched GFM tables, fenced code blocks, widgets, and frontmatter when editing prose or checklists.
  - Editing a raw `.table` or `.codeBlock` block updates only its source range in the saved Markdown.
  - AST-backed `SegmentedProseTextView` preserves nested inline formatting, headings, bullets, wikilink pills, and collaborator offset mapping.

## Simulator UI Review (Required per `apps/ios/DESIGN.md`)

1. Launch the app on an iPhone simulator (Light + Dark mode, default + Accessibility Dynamic Type) with a synthetic golden GFM note containing:
   - H1–H6, paragraph with nested emphasis/code/wikilink/`#tag`, blockquote, horizontal rule, wide 5-column GFM table, Swift fenced code block, interactive checklist, standalone image, and embedded widget.
2. Verify in **read mode**:
   - All GFM blocks render cleanly with no raw syntax leakage.
   - Wide table scrolls horizontally inside its own container without widening the page.
   - Code block copy button copies raw code without fences.
   - Tapping a checklist row toggles it in place; tapping a wikilink or `#tag` navigates normally.
3. Verify in **edit mode** (Step 2):
   - Tapping Edit keeps prose styled while showing tables and fenced code blocks as clean raw monospace blocks.
   - Editing prose and tapping Done preserves the table and code block verbatim and returns cleanly to rich read mode.
