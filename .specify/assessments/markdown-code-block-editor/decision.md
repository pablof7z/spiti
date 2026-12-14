# Decision: Markdown Code Block Editor with Live Syntax Highlighting

- **Slug**: markdown-code-block-editor
- **Decided**: 2026-12-14
- **Verdict**: go
- **Artifacts reviewed**: intake.md | research.md | problem.md | concept.md

## Scorecard

| Criterion | Rating | Justification |
|-----------|--------|---------------|
| Problem validity | strong | Direct user report and screenshots show broken per-line gray bars, inter-line gaps, a jagged closing fence, and monochrome text when typing fenced code blocks. |
| Evidence strength | strong | Root cause confirmed directly in `MarkdownProseParser.swift` (per-run `.backgroundColor` over prose spacing), `SegmentedProseTextView.swift`, `MarkdownReadView.swift`, and Spec 029 history. |
| Value vs. inaction | strong | Eliminates a glaring editor visual defect and adds live syntax highlighting to both edit and read modes for a small effort. |
| Feasibility / appetite | strong | Option A fits a `small` (2–4 day) appetite by extending the existing custom `NSLayoutManager` background renderer and live-preview projection with a lightweight native Swift highlighter. |
| Strategic fit | strong | Preserves lossless plain-text Markdown (Constitution Principle III), keeps single-codec-boundary discipline, and uses native UIKit/SwiftUI without heavy third-party dependencies. |
| Risk posture | strong | Keeps code blocks inline to avoid Spec 029's block-splitting hazards, scopes highlighting to code blocks to protect typing latency, and avoids external build/linking risk. |

## Verdict & Rationale

**Go.** The problem is concrete and high-visibility, the root cause is isolated and well understood, and Option A delivers an Obsidian-like code block experience (unified rounded container, live syntax highlighting as you type, code-friendly typing behavior, and matching syntax colors in read mode) within a small, low-risk appetite.

## If go — Handoff to `$speckit-specify`

- **Problem**: Typing fenced Markdown code blocks in Spiti+ renders disconnected per-line gray background bars with inter-line gaps, a stubby closing-fence box, no syntax highlighting, and prose typing behavior (autocorrect/smart quotes), while read mode also renders code blocks in monochrome.
- **Chosen approach**: Option A — Inline Unified Code Container + Built-in Swift Syntax Highlighter (shared with read mode's `MarkdownCodeBlockCard`).
- **In scope / out of scope**:
  - *In scope*: Continuous rounded, padded code-block container drawn behind the full fenced block (including unclosed fences while typing); tight code line spacing; clean muted/Obsidian-style fence handling; live zero-dependency Swift syntax highlighting for common languages (JSON, YAML, Swift, Bash/Shell, Python, JS/TS, Rust, SQL, HTML/XML, CSS, Markdown, C/Go + generic fallback) adapting to Light/Dark mode; shared syntax highlighting in read mode; code-friendly input ergonomics (no smart quotes/autocorrect inside code blocks, indentation preservation on Return); lossless Markdown round-trip.
  - *Out of scope*: Dedicated `SegmentedBlock.codeBlock` card splitting, horizontal scrolling inside edit mode (read mode keeps horizontal scroll), line numbers, code folding, LSP/autocomplete, Tree-sitter/JS engines, and Android editor work.
- **Success metrics**: Continuous gap-free rounded code container in Light and Dark mode; live syntax highlighting on keystroke in edit mode matching read mode; 100% byte-for-byte lossless Markdown round-trip; sub-frame (<16 ms, target <2 ms/block) highlighting with no prose typing regression.
- **Carried-forward open questions**:
  - Should fence lines (```` ```json ```` / ```` ``` ````) collapse/hide when the cursor leaves the code block (like Obsidian Live Preview) or remain subtly dimmed throughout edit mode?
  - Confirm Option A (seamless inline container, wrapped lines while editing) vs. Option B (dedicated card with horizontal scrolling while editing).
