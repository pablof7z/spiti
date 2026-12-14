# Problem Definition: Markdown Code Block Editor with Live Syntax Highlighting

- **Slug**: markdown-code-block-editor
- **Created**: 2026-12-14
- **Inputs used**: intake.md | research.md

## Problem Statement

When a Spiti+ user types or edits a fenced Markdown code block (such as ```` ``` ```` or ```` ```json ````), the editor renders disconnected per-line gray background bars with visible inter-line gaps, a stubby closing-fence box, and plain monochrome text with no syntax highlighting or code-typing ergonomics. This makes writing and reviewing structured snippets (JSON, YAML, shell commands, code) feel broken compared to modern Markdown editors like Obsidian, and leaves read mode without syntax color as well.

## Affected Users & Stakeholders

- **Users**: Technical household members (primarily Pablo on Mac Catalyst, iPad, and iPhone) who write or paste JSON, YAML, shell commands, and code snippets inside Spiti+ notes.
- **Stakeholders**: Pablo (product owner and primary Mac/iOS user); household members reading shared notes containing structured snippets.

## Goals

- Fenced code blocks look and feel like a single cohesive code-block container while typing, with no per-line gaps or jagged closing-fence highlights.
- Live syntax highlighting colors code as the user types based on the fence language tag (starting with common formats like JSON, YAML, Shell, Swift, Python, JS/TS, Rust, SQL, HTML/CSS, Markdown), adapting cleanly to Light and Dark mode.
- Read mode and edit mode present consistent, legible syntax-highlighted code blocks.
- Typing inside a code block feels natural for code (no prose autocorrect/smart-quotes mangling syntax, predictable indentation, lossless plain-text Markdown storage).
- Typing latency remains fast with no regression to prose editing, cursor movement, selection, or undo.

## Non-Goals

- Full IDE features (line numbers, code folding, LSP/autocomplete, linting, or code execution).
- Supporting 100+ obscure programming languages on day one.
- Breaking plain-text Markdown round-trip compatibility or introducing proprietary file syntax.
- Android editor implementation (no Android editor exists yet).

## Success Metrics

- **Visual container fidelity (qualitative)**: Typing ```` ```json ```` + multi-line JSON + ```` ``` ```` renders inside one continuous, evenly padded, rounded code surface in both Light and Dark mode, with zero gaps between lines and no stubby closing-fence box (baseline: disconnected per-line gray bars).
- **Live syntax highlighting (qualitative)**: Language-tagged fenced blocks highlight tokens live on keystroke in edit mode and match in read mode across common languages (baseline: monochrome text in both modes).
- **Lossless Markdown round-trip (measurable)**: 100% of existing and new code-block unit tests preserve exact fence markers, language info strings, indentation, and special characters (`#tag`, `[[wikilink]]`, `*emphasis*`) byte-for-byte (baseline: lossless plain text, no syntax coloring).
- **Typing performance (measurable)**: Zero measurable typing lag on notes with multiple code blocks; syntax highlighting stays scoped to code blocks and completes within a single frame (<16 ms, target <2 ms per block) (baseline: fast prose typing after commits `07af650`/`fec135c`).

## Cost of Inaction

Code blocks remain visually broken in edit mode and monochrome in read mode, eroding trust in Spiti+'s Markdown editor and pushing technical notes back to external editors like Obsidian.

## Open Questions

- [NEEDS CLARIFICATION: Should fence lines (```` ```json ```` and ```` ``` ````) stay visible in a subtle dimmed style while editing, or collapse/hide like Obsidian Live Preview whenever the cursor is outside the code block?]
- [NEEDS CLARIFICATION: Is a curated built-in set of ~12–15 common languages sufficient, or is broad 50+ language coverage required?]
- [NEEDS CLARIFICATION: Should edit mode also offer horizontal scrolling for long code lines, or is wrapped text inside a unified padded block acceptable while read mode scrolls horizontally?]
