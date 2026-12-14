# Idea Intake: Markdown Code Block Editor with Live Syntax Highlighting

- **Slug**: markdown-code-block-editor
- **Created**: 2026-12-14
- **Source**: pasted text + 2 screenshots from Spiti+ on Mac (`Created by: Pablo (Mac)`)
- **Type**: improvement

## Idea (as captured)

> "I want to be able to type markdown blocks in the editor properly, rigth now on the editor if I add ```` ``` ```` it looks very shitty; doesn't feel like a proper codeblock editor, it looks like its just putting a background in a bunch of lines.
>
> ideally with syntax markdown as I type, like obsidian does; this is what I see with ```` ```json ```` for example"

Attached screenshots (captured in Spiti+ Mac editor):
1. A fenced block containing ```` ``` ````, a blank line, `testing`, and closing ```` ``` ````: the opening fence and body lines have a full-width flat gray background bar, while the closing ```` ``` ```` has only a 3-character-wide gray box, with visible horizontal gaps between lines.
2. A fenced block with ```` ```json ````, `{`, and closing ```` ``` ````: separate disconnected full-width gray bars on the first two lines, a tiny gray box behind the closing fence, gaps between every line, and no syntax highlighting.

## Restated

Improve fenced Markdown code blocks in the Spiti+ note editor so they render as a cohesive code-block container with live syntax highlighting as the user types (similar to Obsidian), rather than disconnected per-line background highlights.

## Origin & Context

- **Raised by**: Pablo
- **Trigger**: Typing fenced code blocks (e.g. ```` ``` ```` and ```` ```json ````) directly in the Spiti+ note editor on Mac Catalyst and observing broken per-line background rectangles with gaps and no syntax highlighting.

## First-Glance Unknowns

- [NEEDS CLARIFICATION: Should syntax highlighting also apply to read mode (`MarkdownCodeBlockCard`), or edit mode only?]
- [NEEDS CLARIFICATION: Which languages must have syntax highlighting on day one (e.g. JSON, Swift, Shell/Bash, YAML, Python, JS/TS, Markdown, SQL, Rust), and is a lightweight native highlighter preferred over adding a heavy third-party dependency like Tree-sitter or JS-based Highlightr?]
- [NEEDS CLARIFICATION: When the cursor leaves a fenced code block in edit mode, should the opening/closing ```` ```lang ```` fences collapse/hide like Obsidian Live Preview (showing a language badge and copy button), or remain visible in a dimmed style?]
- [NEEDS CLARIFICATION: Which code-typing ergonomics matter most (disabling smart quotes/autocorrect inside code blocks, auto-indent on Return, Tab indentation, auto-closing fences)?]
