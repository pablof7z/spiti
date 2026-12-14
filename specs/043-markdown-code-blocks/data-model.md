# Data Model: Markdown Code Block Editor with Live Syntax Highlighting

**Feature**: `043-markdown-code-blocks`
**Date**: 2026-12-14

No persistent storage format changes are introduced. All notes remain standard plain-text GitHub Flavored Markdown files on disk (Constitution Principle III). The entities below are purely in-memory editor and rendering models.

## 1. `FencedCodeBlockDescriptor`

Represents a parsed fenced code block within a prose segment's source Markdown (UTF-16 `NSRange`s), following CommonMark rules (`0...3` leading spaces for top-level fences).

| Field | Type | Description |
|-------|------|-------------|
| `fullRange` | `NSRange` | Entire block from start of opening fence line through end of closing fence line (or EOF if unclosed). |
| `openingFenceRange` | `NSRange` | UTF-16 range of the opening fence line **excluding** its trailing `\n` (disjoint from `bodyRange` and `closingFenceRange`). |
| `openingLineEndRange` | `NSRange` | UTF-16 range of the opening fence line **including** its trailing `\n` when a body follows (used for line collapse). |
| `bodyRange` | `NSRange` | UTF-16 range of the code body lines between opening and closing fences (`length == 0` for an empty block like `"```json\n```"`). |
| `closingFenceRange` | `NSRange?` | UTF-16 range of the closing fence line **excluding** its leading `\n`, or `nil` if unclosed. |
| `closingCollapseRange` | `NSRange?` | UTF-16 range of the preceding `\n` + closing fence line when `bodyRange.length > 0`, or `nil` if unclosed/empty. |
| `fenceCharacter` | `Character` | `` ` `` or `~`. |
| `fenceLength` | `Int` | Number of delimiter characters (`>= 3`). |
| `leadingIndent` | `String` | Leading spaces (0–3) before the opening fence. |
| `containerPrefix` | `String?` | Per-line prefix (`"> "`, list indent) when nested inside a blockquote or list; `nil` for top-level blocks. |
| `language` | `String?` | Trimmed first whitespace-delimited info-string token (e.g., `"swift"` from `"swift title=\"Demo\""`), or `nil` if omitted. |
| `isClosed` | `Bool` | `true` when `closingFenceRange != nil`. |

**Validation / Invariants**:
- `openingFenceRange`, `bodyRange`, and `closingFenceRange` (when present) are strictly disjoint, ordered, and contained within `fullRange` (even when `bodyRange.length == 0`).
- Collapsing fences is permitted **only** when `isClosed == true`, `bodyRange.length > 0`, and `containerPrefix == nil`.
- Caret membership: a caret at `offset` is inside the block when `offset >= fullRange.location && offset < NSMaxRange(fullRange)`, OR when `!isClosed && offset == NSMaxRange(fullRange)` (EOF of an unclosed block).

## 2. `CodeSyntaxToken` & `CodeTokenKind`

Represents one highlighted token inside a code block's body (UTF-16 range relative to the code body string).

| `CodeTokenKind` Case | Examples | Semantic Light/Dark Color |
|----------------------|----------|---------------------------|
| `.keyword` | `func`, `let`, `if`, `return`, `SELECT`, `def`, `export` | `.systemPink` |
| `.string` | `"hello"`, `'abc'`, `` `tmpl` `` | `.systemGreen` |
| `.propertyKey` | `"here"` before `:` in JSON; `key:` in YAML/TOML | `.systemBlue` |
| `.number` | `42`, `3.14`, `0xFF`, `1e-5` | `.systemOrange` |
| `.constant` | `true`, `false`, `null`, `nil`, `None`, `NaN` | `.systemPurple` |
| `.type` | `String`, `Int`, `UUID`, capitalized type identifiers | `.systemTeal` |
| `.comment` | `// ...`, `/* ... */`, `# ...`, `-- ...` | `.secondaryLabel` |
| `.tag` | `<div`, `</div>` in HTML/XML; `# Heading` in Markdown | `.systemBlue` |
| `.attribute` | `class=`, `@State`, `#[derive]` | `.systemOrange` |
| `.punctuation` | `{`, `}`, `[`, `]`, `:`, `,` | `.secondaryLabel` |
| `.diffAdded` | `+added line` in `diff` | `.systemGreen` |
| `.diffRemoved` | `-removed line` in `diff` | `.systemRed` |

## 3. `CodeBlockSurfaceInfo` (`final class: NSObject`)

Attached via custom `NSAttributedString.Key.codeBlockSurface` on the visible display range of each fenced code block in `SegmentedProseTextView`. Inherits `NSObject` with value-based `isEqual(_:)` and `hash` so `SegmentedProseTextView.Coordinator.attributesEqual` accurately skips unchanged blocks during `patchTextStorage`.

| Field | Type | Description |
|-------|------|-------------|
| `blockID` | `Int` | Stable index of the fenced block in the current projection pass (groups adjacent lines into one surface even if two code blocks are back-to-back). |
| `language` | `String?` | Normalized language label to render as a subtle top-right badge when `showsBadge == true`. |
| `showsBadge` | `Bool` | `true` when fences are collapsed and `language` is non-empty. |
| `hasLeadingProse` | `Bool` | `true` when preceded by non-code content (adds outer top separation). |
| `hasTrailingProse` | `Bool` | `true` when followed by non-code content (adds outer bottom separation). |

## 4. `CodeBlockEditEngine` State Transitions

Pure transformations `(source: String, selection: NSRange) -> MarkdownEdit?`:

| Trigger | Precondition | Resulting `MarkdownEdit` |
|---------|--------------|--------------------------|
| `returnKey` | Cursor at end of valid opening fence line (`0...3` spaces + ```` ``` ````/`~~~` + optional info string) outside an existing closed block, and full-segment fence parse confirms no matching closing fence belongs to this block | Inserts `"\n\(indent)\n\(indent)\(fence)"`, cursor placed on middle line after `indent`. |
| `returnKey` | Cursor inside fenced code body between matched pair (`{|} `, `[|]`, `(|)`) | Inserts `"\n\(lineIndent)\(unit)\n\(lineIndent)"`, cursor placed after `"\n\(lineIndent)\(unit)"`. |
| `returnKey` | Cursor inside fenced code body after line ending with `{`, `[`, `(`, or trailing `:` | Inserts `"\n\(lineIndent)\(unit)"`, cursor placed at end of inserted text. |
| `returnKey` | Cursor inside fenced code body on any other line | Inserts `"\n\(lineIndent)"`, cursor placed at end of inserted text. |
| `closingDelimiter(char)` | `char` in `"}])"`, cursor inside fenced code body, prefix before cursor on current line is whitespace-only with length >= indent unit | Replaces trailing indent unit + `char`, outdenting the closing delimiter by one level. |
| `tab` | Cursor or selection inside fenced code body | Inserts `unit` at cursor (collapsed) or prepends `unit` to each selected line (multi-line). |
| `shiftTab` | Cursor or selection inside fenced code body | Removes up to one leading indent unit (`\t` or up to 2 spaces) from current line or each selected line. |
| `backspace` | Collapsed cursor inside fenced code body, prefix before cursor on current line is spaces-only with length >= 2 (intercepted in `deleteBackward()` before `super`) | Removes 1 indent step (2 spaces, or `count % 2 == 1 ? 1 : 2` to snap to tab stop). |
