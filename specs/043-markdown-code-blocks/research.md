# Technical Research: Markdown Code Block Editor with Live Syntax Highlighting

**Feature**: `043-markdown-code-blocks`
**Date**: 2026-12-14

## 1. Unified Code Block Surface in `UITextView`

- **Decision**: Extend the existing `SegmentedPillLayoutManager: NSLayoutManager` in `apps/ios/Spiti/SegmentedProseTextView.swift` to draw one continuous rounded surface behind each fenced code block (plus a non-overlapping top-right monospace language badge when fences are collapsed), replacing the current per-glyph-run `.backgroundColor` attribute in `MarkdownProseParser.swift`.
- **Rationale & TextKit 1 Edge-Case Design**:
  - `SegmentedProseTextView` uses TextKit 1 (`NSTextStorage` + `SegmentedPillLayoutManager: NSLayoutManager`) with `drawBackground(forGlyphRange:at:)`.
  - **Edge-boundary vertical padding**: TextKit 1 ignores `paragraphSpacingBefore` at offset 0 and `paragraphSpacing` at EOF without a trailing `\n`, and leaks `paragraphSpacingBefore` into `extraLineFragmentRect`. Therefore:
    - Code body lines use a uniform paragraph style (`lineSpacing = 2`, `paragraphSpacing = 0`, `paragraphSpacingBefore = 0`, `firstLineHeadIndent = 12`, `headIndent = 12`, `tailIndent = -12`).
    - Outer breathing room is provided by `MarkdownInputTextView.textContainerInset` (`top >= 10`, `bottom >= 10`) for document boundaries, plus `paragraphSpacingBefore = 12` on the first code line when preceded by prose and `paragraphSpacing = 12` on the last code line when followed by prose (excluded from the drawn surface rect, which wraps the used/line glyph span inset vertically by `dy = -6`..`-8` cleanly into that headroom).
    - When a code block ends with a trailing `\n` at the end of `textStorage` (e.g., an unclosed fence right after pressing Return), `drawBackground` explicitly unions `extraLineFragmentRect` into the block's surface rect so the active empty cursor line sits inside the same continuous surface.
  - **Non-overlapping language badge**: When `showsBadge == true` (collapsed fences with a non-empty language tag), line 1 of the collapsed block sets `tailIndent = -(12 + ceil(badgeWidth) + 10)` so long line-1 code wraps before the top-right badge with zero glyph collision.
  - **`NSObject` attribute equality & display invalidation**: `CodeBlockSurfaceInfo` subclasses `NSObject` with value-based `isEqual(_:)` and `hash` so `SegmentedProseTextView.Coordinator.attributesEqual` does not treat identical values as unequal `_SwiftValue` boxes on every keystroke, and `patchTextStorage` includes `.codeBlockSurface` changes in its `invalidateDisplay(forCharacterRange:)` pass.
- **Alternatives considered**:
  - *Splitting `.codeBlock` into a dedicated SwiftUI `SegmentedBlock` card*: Rejected by Pablo ("a second scrolling area sounds hacky to me") and previously avoided in Spec 029.
  - *Relying solely on `paragraphSpacingBefore`/`paragraphSpacing` for inner padding*: Fails at offset 0 and EOF and leaks into `extraLineFragmentRect`.

## 2. Obsidian-Style Fence Collapsing via `MarkdownEditingProjection`

- **Decision**: Extend `MarkdownEditingProjection` (`apps/ios/Spiti/MarkdownEditingProjection.swift`) with explicit collapsed code-fence support rather than reusing raw inline `Delimiters`.
- **Rationale & Projection Invariants**:
  - `openingFenceRange` and `closingFenceRange` are strictly disjoint (excluding shared newlines even on empty `"```json\n```"`).
  - **End-of-body caret bias**: In `sourceOffset(forDisplayOffset:)`, when a collapsed caret sits at the display boundary of a collapsed closing fence, it maps to `NSMaxRange(bodyRange)` (inside the code block) instead of skipping past the closing fence into surrounding prose. Thus tapping or arrowing to the end of the last code line immediately reveals the fences and inserts into the code body.
  - **Cross-boundary selection & adjacent newline safety**: In `MarkdownEditingProjection.edit(in:replacement:)`, any non-empty selection crossing a collapsed opening or closing fence includes the crossed hidden fence range cleanly (never stranding `"```json\n"` or `"\n```"` mid-line onto surviving prose). Backspacing a newline immediately adjacent to a collapsed fence reveals/guards the boundary instead of fusing prose onto the fence line.
  - **Non-collapsing guardrails**: Never collapse fences on unclosed blocks, empty-body blocks, or container-prefixed (blockquoted / list-nested) fences.
  - Tracking `activeCodeBlockIndex: Int?` in `SegmentedProseTextView.Coordinator` ensures `textViewDidChangeSelection` only re-styles when the caret crosses a code-block boundary.

## 3. CommonMark Fence Alignment & `swift-markdown` AST Handling

- **Decision**: Centralize fenced-block scanning in `SegmentedDocumentCodec` using strict CommonMark rules (`0...3` leading spaces, matching backtick/tilde character and minimum length) and distinguish fenced vs. indented `CodeBlock` nodes in `MarkdownProseParser`.
- **Rationale**:
  - `SegmentedDocumentCodec.fencedCodeRanges` previously matched 4-space indented ```` ``` ```` as fenced and `SegmentedDocumentCodec.parse` split unclosed fences containing `- [ ]` or `![alt](img.png)` into `.checklist`/`.image` segments. Fixing both at the codec boundary makes unclosed fences safe and matches `swift-markdown` 100%.
  - `swift-markdown`'s `CodeBlock` AST node has no `isFenced` flag and emits `CodeBlock` for 4-space indented code too; `MarkdownProseParser` explicitly separates fenced blocks (unified container + syntax highlighting) from indented code blocks (monospace + subtle surface, no fence collapsing).
  - Inside blockquotes (`> `) or list items (`  `), per-line container prefixes are stripped before tokenization and mapped back to exact UTF-16 source ranges.
  - Language info strings are normalized consistently in both edit mode and `MarkdownProseParser.parseReadBlocks` by extracting the trimmed first whitespace-delimited token (e.g., `"swift title=\"Demo\""` -> `"swift"`).

## 4. Syntax Highlighting Engine

- **Decision**: Implement a pure-Swift, single-pass, stateful lexical tokenizer (`CodeSyntaxHighlighter`) driven by declarative `LanguageDefinition` tables, cached per `(normalizedLanguage, codeHash)`, and shared verbatim between edit mode (`MarkdownProseStyler`) and read mode (`MarkdownCodeBlockCard`).
- **Rationale**:
  - Synchronous O(N) scanning (<0.3 ms per 100-line block), exact UTF-16 `NSRange`s safe with Emoji/CJK, zero async flicker, zero external SPM/C/JS dependencies, adaptive Apple semantic `UIColor`s for Light/Dark/High Contrast, and immune to regex-in-string/comment bugs.
- **Alternatives considered**:
  - `HighlightSwift` (`async` `JSContext` + HTML parsing mismatches synchronous `UITextView` editing).
  - `SwiftTreeSitter` (12+ external C grammar packages disproportionate to household app scope).

## 5. Code-Editor Typing Ergonomics (`CodeBlockEditEngine`) & Prose Isolation

- **Decision**: Build a pure, UIKit-independent `CodeBlockEditEngine` state machine returning atomic `MarkdownEdit?`s, wired into all three `UITextView` input paths (`shouldChangeTextIn`, `MarkdownInputTextView.deleteBackward()`, and `finishNativeEdit()` for `insertText`/IME commits), and explicitly isolate prose editing behaviors inside code blocks.
- **Key Safeguards**:
  - **Block-structure-aware auto-close guard**: Re-parse fenced blocks from the start of the segment so typing ```` ```json ```` above an existing ```` ```swift ... ``` ```` block never steals the lower block's closing fence.
  - **EOF-inclusive unclosed-fence membership**: Caret at `offset == NSMaxRange` of an unclosed block is recognized as inside the block.
  - **Prose isolation in `SegmentedProseTextView`**: Inside fenced code blocks, `applyVisibleEdit` skips `headingPrefix`/`needsHeadingSpace` (preserving `#!/bin/bash`, `#include`, `#[derive]`) and `typingBold`; `updateTypingAttributes()` preserves monospace attributes for IME `setMarkedText`; `updateAutocomplete(for:)` dismisses/suppresses `@mention`/`#tag`/`[[wikilink]]` triggers; and `UITextInputTraits` (`smartQuotesType`, `smartDashesType`, `autocorrectionType`, `autocapitalizationType`, `spellCheckingType`) toggle cleanly on block entry/exit.
