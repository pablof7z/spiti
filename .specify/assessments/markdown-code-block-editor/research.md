# Idea Research: Markdown Code Block Editor with Live Syntax Highlighting

- **Slug**: markdown-code-block-editor
- **Created**: 2026-12-14
- **Evidence confidence (overall)**: high

## Users & Demand

- Direct user pain observed in Spiti+ on Mac Catalyst: typing ```` ``` ```` or ```` ```json ```` produces disconnected per-line gray bars, visible gaps between lines, a stubby 3-character gray box on the closing fence, and zero syntax highlighting — [source: intake screenshots & user report] (confidence: high)
- Spiti+ is actively used on iPhone, iPad, and Mac Catalyst (`apps/ios/project.yml` targets iOS 26.0+ and Mac Catalyst 14.5+) for technical household notes, agent specs, JSON/YAML snippets, and Markdown documents — [source: `apps/ios/project.yml`, `apps/ios/DESIGN.md`] (confidence: high)
- Obsidian Live Preview is Pablo's explicit mental model for how fenced code blocks should feel while typing: a single continuous shaded container with live syntax highlighting as you type — [source: intake user report] (confidence: high)

## Prior Art

- **Current edit-mode implementation (`apps/ios/Spiti/MarkdownProseParser.swift:1097-1105`)**: `CodeBlock` AST nodes from `swift-markdown` only receive `.font: monoFont` and `.backgroundColor: UIColor.secondarySystemFill.withAlphaComponent(0.6)`. Because `NSAttributedString.Key.backgroundColor` is painted per glyph run on top of prose paragraph spacing, lines ending in `\n` paint to the right margin, the closing fence (with no trailing `\n`) paints only 3 characters wide, and inter-line gaps appear between every line — [source: `apps/ios/Spiti/MarkdownProseParser.swift`] (confidence: high)
- **Existing custom layout manager (`apps/ios/Spiti/SegmentedProseTextView.swift:30-63`)**: `SegmentedProseTextView` already uses TextKit 1 (`NSTextStorage` + `SegmentedPillLayoutManager: NSLayoutManager`) with `drawBackground(forGlyphRange:at:)` to draw custom rounded pill backgrounds behind `#tags` and links. This proves block-level rounded container backgrounds can be drawn cleanly inside the existing `UITextView` without breaking text selection, copy/paste, or undo — [source: `apps/ios/Spiti/SegmentedProseTextView.swift`] (confidence: high)
- **Existing live-preview delimiter hiding (`apps/ios/Spiti/MarkdownProseParser.swift` + `SegmentedProseTextView.swift`)**: Commit `a811b0a` ("show formatted Markdown while editing notes") already introduced `MarkdownEditingProjection` to conceal Markdown delimiters (`**`, `*`, `#`, `[label](url)`) while the cursor is outside the span and reveal them when the cursor enters, keeping underlying Markdown 100% lossless — [source: `git log`, `apps/ios/Spiti/MarkdownProseParser.swift`] (confidence: high)
- **Spec 029 (`specs/029-native-markdown-rendering/`)**: Spec 029 delivered `MarkdownCodeBlockCard` for read mode (`apps/ios/Spiti/MarkdownReadView.swift:1098-1154`) — a rounded surface with language label, Copy button, and horizontal scrolling, but still plain monochrome text (no syntax highlighting). For edit mode, `specs/029-native-markdown-rendering/plan.md` deliberately kept code blocks inline inside `SegmentedProseTextView` instead of splitting them into separate `SegmentedBlock` cases to avoid fragile block-kind transitions while typing ```` ``` ```` — [source: `specs/029-native-markdown-rendering/plan.md`, `apps/ios/Spiti/MarkdownReadView.swift`] (confidence: high)
- **Obsidian Live Preview (external precedent)**: Uses CodeMirror 6 to render fenced code blocks as a continuous container with per-language syntax tokens, muted/auto-hiding fence lines when the cursor leaves, and code-aware typing (no smart quotes, auto-indent) — [source: ASSUMPTION / well-known product behavior] (confidence: high)

## Market & Context

- **Cost of doing nothing**: Every fenced code block typed in Spiti+ looks visibly broken in edit mode (jagged per-line gray bars) and lacks syntax color in both edit and read modes, pushing technical notes (JSON configs, shell commands, YAML, Swift/Rust snippets) back to external editors like Obsidian — [source: intake user report + codebase inspection] (confidence: high)
- **Alternatives users cope with today**: Switching to Read mode (`Done`) to see the clean `MarkdownCodeBlockCard` (still without syntax highlighting), or editing code-heavy notes in Obsidian/external editors against the synced local Markdown folder on Mac — [source: `apps/ios/DESIGN.md`, `apps/ios/Spiti/MarkdownReadView.swift`] (confidence: medium)

## Data & Constraints

- **Platform & dependencies**: `apps/ios/project.yml` targets iOS 26.0+ and Mac Catalyst (`MACOSX_DEPLOYMENT_TARGET: 14.5`) with only three SPM dependencies (`Yams`, `swift-markdown`, `NotesPeer`). Android does not yet have a shipped editor in `apps/android/` — [source: `apps/ios/project.yml`, repo scan] (confidence: high)
- **Architectural guardrails (`AGENTS.md`)**:
  - Markdown parsing stays behind `SegmentedDocumentCodec` / `MarkdownProseParser` (single codec boundary).
  - Editor state stays in `SegmentedEditorSession`.
  - Markdown files MUST remain lossless, plain-text, and readable/editable by household members (Constitution Principle III).
  - No `#available(iOS ...)` fallbacks; no custom `.ultraThinMaterial`/`.thinMaterial` fake chrome; native UIKit/SwiftUI only — [source: `AGENTS.md`, `.specify/memory/constitution.md`] (confidence: high)
- **Performance sensitivity**: Recent commits (`07af650`, `fec135c`) specifically optimized `MarkdownProseParser` and `SegmentedProseTextView` typing latency and `textStorage` patching. Any syntax highlighter MUST run synchronously/incrementally on just the visible/edited code block in sub-millisecond time without blocking keystrokes — [source: `git log`, `apps/ios/Spiti/SegmentedProseTextView.swift`] (confidence: high)
- **Syntax highlighting dependency trade-offs**:
  - A pure-Swift lightweight tokenizer/lexer (covering common languages: JSON, YAML, Swift, Python, JS/TS, Bash/Shell, Rust, SQL, HTML/XML, CSS, Markdown, Go, C-family) has zero external dependencies, instant startup, tiny binary footprint, native `UIColor` light/dark semantic colors, and sub-millisecond per-block performance — [source: ASSUMPTION / Swift engineering baseline] (confidence: high)
  - Tree-sitter (`SwiftTreeSitter`) or JS-based `Highlightr` (`highlight.js` via `JavaScriptCore`) offer broader language coverage (50–180+ languages) but add substantial binary size, grammar bundling/build complexity, or `JSContext` overhead on every keystroke — [source: ASSUMPTION / Swift ecosystem baseline] (confidence: medium)

## Evidence Against the Idea

- **Household-wide demand vs. technical-user demand**: Spiti+ is a household notes app; non-technical household members rarely write fenced code blocks, so heavy investment (e.g., full IDE features like line numbers, code folding, LSP, or 100+ Tree-sitter grammars) would add maintenance burden disproportionate to household usage — [source: `.specify/memory/constitution.md`, ASSUMPTION] (confidence: high)
- **Risk of re-introducing block-splitting bugs**: Splitting fenced code blocks into a separate SwiftUI `SegmentedBlock.codeBlock` view (replacing inline `UITextView` editing) risks recreating cursor-jump, cross-block selection, undo-stack fragmentation, and unclosed-fence transition bugs that Spec 029 explicitly chose to avoid — [source: `specs/029-native-markdown-rendering/plan.md`] (confidence: high)
- **Risk of typing lag**: Naive full-document regex or JS-bridge highlighting on every keystroke could regress the typing-performance work just landed in `07af650` and `fec135c` — [source: `git log`] (confidence: high)

## Gaps & Open Questions

- [NEEDS CLARIFICATION: Should read mode (`MarkdownCodeBlockCard`) share the same syntax highlighter so read and edit modes look consistent?]
- [NEEDS CLARIFICATION: Which option for edit-mode architecture is preferred — inline custom-drawn container inside `SegmentedProseTextView` (seamless cursor/selection/undo) vs. dedicated `SegmentedBlock.codeBlock` card?]
- [NEEDS CLARIFICATION: Should raw fence lines (```` ```json ```` / ```` ``` ````) dim inside the container while typing and collapse/hide when the cursor leaves, or stay visible dimmed throughout edit mode?]

## Sources

- `apps/ios/Spiti/MarkdownProseParser.swift` (local repo)
- `apps/ios/Spiti/SegmentedProseTextView.swift` (local repo)
- `apps/ios/Spiti/SegmentedDocumentCodec.swift` (local repo)
- `apps/ios/Spiti/MarkdownReadView.swift` (local repo)
- `apps/ios/project.yml` (local repo)
- `specs/029-native-markdown-rendering/spec.md` & `plan.md` (local repo)
- `.specify/memory/constitution.md` (local repo)
- `AGENTS.md` (local repo)
