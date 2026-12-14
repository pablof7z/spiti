# Concept: Markdown Code Block Editor with Live Syntax Highlighting

- **Slug**: markdown-code-block-editor
- **Created**: 2026-12-14
- **Recommended option**: Option A — Inline Unified Code Container + Built-in Swift Syntax Highlighter

## Options

### Option A — Inline Unified Code Container + Built-in Swift Syntax Highlighter
- **Sketch**: Keep fenced code blocks inline inside the existing prose editor so cursor movement, cross-block text selection, and undo stay completely seamless. Replace the raw per-line `.backgroundColor` attribute with a single continuous, rounded, padded surface drawn behind the entire code block, paired with tight code line spacing, muted fence delimiters (with optional language badge / collapse when cursor is outside), code-friendly input (no smart quotes/autocorrect, auto-indent on Return), and a lightweight zero-dependency native Swift syntax highlighter covering common languages (JSON, YAML, Swift, Bash/Shell, Python, JS/TS, Rust, SQL, HTML/XML, CSS, Markdown, C/Go). Share the same highlighter with read mode's `MarkdownCodeBlockCard` so reading and editing look cohesive.
- **Appetite**: small (2–4 days)
- **Trade-offs**: Wins fast zero-dependency delivery, sub-millisecond typing latency, Light/Dark semantic colors, and zero cursor/selection/undo fragmentation across prose and code. Sacrifices horizontal scrolling inside edit mode (long lines wrap inside the padded code container, while read mode still scrolls horizontally) and covers ~12–15 common languages rather than 100+ niche languages.
- **Rabbit holes**: Over-engineering full language parsers (keep tokenizers lexical and simple); complex cursor-hiding edge cases on unclosed fences (ensure unclosed fences still render cleanly as a block until closed); fighting `UITextView` smart-quote/autocorrect toggles when cursor moves in and out of code blocks.

### Option B — Dedicated Embedded Code-Block Card in Edit Mode
- **Sketch**: Promote fenced code blocks to a dedicated interactive card segment in the segmented document editor (mirroring read mode's `MarkdownCodeBlockCard`), complete with a header bar showing an editable language tag and Copy button, horizontal scrolling, and its own syntax-highlighted code text view.
- **Appetite**: medium (1–2 weeks)
- **Trade-offs**: Wins exact visual parity with read mode, true horizontal scrolling while editing, and an always-clean card header with Copy and language controls. Sacrifices cross-block text selection and unified undo between prose and code, and re-introduces fragile block-splitting transitions when typing, editing, or deleting ```` ``` ```` fences (which Spec 029 deliberately avoided).
- **Rabbit holes**: Cursor handoff when typing ```` ``` ```` mid-paragraph or backspacing a fence back into prose; unclosed fences swallowing checklists/images; dual focus management between prose `UITextView` and code-card `UITextView` on iOS and Mac Catalyst.

### Option C — Inline Unified Container + External Multi-Language Engine (Tree-sitter / HighlightSwift)
- **Sketch**: Use the same seamless inline container drawing and code-typing ergonomics as Option A, but delegate syntax tokenization to an external multi-language engine (such as Tree-sitter grammars or `HighlightSwift`) for broad 50+ language coverage and full grammar accuracy.
- **Appetite**: medium (1–2 weeks)
- **Trade-offs**: Wins near-IDE syntax accuracy across dozens of languages without maintaining hand-written lexers. Sacrifices zero-dependency simplicity, adds binary size and SPM/C-grammar build complexity across iOS and Mac Catalyst, and risks higher per-keystroke overhead or async highlight flicker while typing.
- **Rabbit holes**: Grammar bundle bloat, Mac Catalyst vs. iOS build/linking quirks with C/Tree-sitter targets, and keeping async highlighting synchronized with fast typing and undo without flashing.

## Recommendation

**Option A — Inline Unified Code Container + Built-in Swift Syntax Highlighter.**

It directly solves every pain point Pablo reported (broken per-line gray bars, jagged closing fence, missing live syntax highlighting as you type ```` ```json ````) in a `small` appetite without introducing third-party build weight or fragile block-splitting transitions. Because `SegmentedProseTextView` already has a custom `NSLayoutManager` (`SegmentedPillLayoutManager`) for rounded background drawing and `MarkdownEditingProjection` for live-preview delimiter styling, Option A fits the existing architecture natively and automatically upgrades read mode (`MarkdownCodeBlockCard`) with the exact same syntax highlighting. If broader language coverage is ever needed later, the highlighter sits behind a clean internal interface and can be swapped without touching the container or editor UX.

## Out of Scope (for the recommended option)

- Line numbers, code folding, diagnostics, or IDE autocomplete inside code blocks.
- Horizontal scrolling inside edit-mode code blocks (read mode retains horizontal scrolling).
- External Tree-sitter or JavaScript-based highlighting engines in the initial pass.
- Dedicated `SegmentedBlock.codeBlock` card splitting.
- Android editor implementation.

## Assumptions to Validate

- A curated set of ~12–15 common languages (JSON, YAML, Swift, Bash/Shell, Python, JS/TS, Rust, SQL, HTML/XML, CSS, Markdown, C/Go, plus a clean generic fallback for unknown tags) covers 95%+ of Spiti+ notes.
- Wrapping long lines inside the inline edit container (while keeping horizontal scroll in read mode) feels good on Mac Catalyst, iPad, and iPhone.
- Disabling smart quotes/dashes and autocorrect dynamically when the caret enters a code block works reliably on both iOS and Mac Catalyst without dismissing the keyboard or flickering selection.
