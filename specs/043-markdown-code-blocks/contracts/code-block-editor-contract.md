# Contract: Markdown Code Block Editor & Syntax Highlighter

**Feature**: `043-markdown-code-blocks`
**Date**: 2026-12-14

## 1. Visual Rendering Contract

| Mode | Container | Fences | Syntax Highlighting | Scrolling |
|------|-----------|--------|---------------------|-----------|
| **Edit mode (cursor inside block)** | One continuous rounded surface (`cornerRadius: 10`, subtle adaptive surface fill, `0.5pt` hairline separator border, `12pt` horizontal inner inset, uniform `8pt` vertical inner padding at offset 0, mid-document, and EOF, tight code line spacing, outer spacing from adjacent prose, and `extraLineFragmentRect` union for trailing-newline cursor lines). Zero inter-line gaps. | Opening and closing fence lines visible in `UIColor.tertiaryLabel` monospace inside the same container. | Live token coloring on every keystroke, adaptive Light/Dark semantic palette. | Wraps inline within the document canvas (no nested scroll view). |
| **Edit mode (cursor outside closed, non-empty top-level block)** | Same continuous rounded surface. | Opening and closing fence lines collapsed via `MarkdownEditingProjection`; subtle top-right monospace language badge drawn inside the container when a language tag is present, with line-1 `tailIndent` reserving horizontal clearance so text never collides with the badge. | Same live token coloring. | Wraps inline within the document canvas. |
| **Edit mode (unclosed, empty, or container-nested block)** | Same continuous rounded surface (4-space indented code keeps clean monospace + subtle surface without fence collapsing). | Fences stay visible in `UIColor.tertiaryLabel` so the block remains tappable and editable. | Live token coloring for body lines (container prefixes like `> ` stripped for tokenization and mapped back to source offsets). | Wraps inline within the document canvas. |
| **Read mode (`MarkdownCodeBlockCard`)** | Existing rounded card with normalized language header (first info-string token), hairline border, and one-tap Copy button. | Hidden (existing behavior). | Exact same `CodeSyntaxHighlighter` and Light/Dark semantic palette as edit mode. | Horizontal `ScrollView` (existing behavior). |

## 2. Editing Behavior Contract (`CodeBlockEditEngine` & `MarkdownEditingProjection`)

1. **Auto-close opening fence**:
   - Input: `hello world\n```json` + Return -> `hello world\n```json\n\n```` with cursor at line 3 column 0.
   - Input: `~~~yaml` + Return -> `~~~yaml\n\n~~~` with cursor at line 2 column 0.
   - Block-structure-aware guard: Typing ```` ```json ```` above an existing ```` ```swift ... ``` ```` block still auto-closes the new `json` block rather than stealing the `swift` block's closing fence; only a closing fence that actually closes *this* block suppresses auto-close.
2. **Indentation on Return**:
   - Default indent unit: `"  "` (2 spaces), switching to `"\t"` if the current line or block uses leading tabs.
   - After `{`, `[`, `(`, or trailing `:`: `"\n" + currentIndent + indentUnit`.
   - Between `{|}`, `[|]`, `(|)`: `"\n" + currentIndent + indentUnit + "\n" + currentIndent`, cursor on the middle line.
   - Otherwise: `"\n" + currentIndent`.
3. **Closing delimiter outdent**:
   - Typing `}`, `]`, or `)` on a whitespace-only indented line removes one indent unit before inserting the closing delimiter.
4. **Tab / Shift-Tab & Soft-Indent Backspace**:
   - Inside a code block (when autocomplete popover is not visible), Tab indents the cursor or all selected lines; Shift-Tab outdents the current line or all selected lines. Focus never leaves the editor.
   - `MarkdownInputTextView.deleteBackward()` intercepts soft-indent Backspace before `super.deleteBackward()`, and `finishNativeEdit()` routes `insertText`/IME insertions (`\n`, closing delimiters) through `CodeBlockEditEngine`.
5. **Collapsed-fence projection invariants**:
   - Tapping or arrowing to the end of the last visible line of a collapsed block maps inside `bodyRange` (never past the closing fence) and reveals the fences.
   - Selecting across a collapsed opening or closing fence and deleting/replacing removes the crossed hidden fence cleanly without stranding raw fence text mid-line.
   - Backspacing a newline immediately before or after a collapsed block never fuses prose onto a fence line.
6. **Input trait suppression & prose isolation**:
   - Inside a fenced code block: `smartQuotesType = .no`, `smartDashesType = .no`, `autocorrectionType = .no`, `autocapitalizationType = .none`, `spellCheckingType = .no`; restored to default prose traits outside code blocks.
   - `applyVisibleEdit` skips `headingPrefix`/`needsHeadingSpace` (preserving `#!/bin/bash`, `#include`, `#[derive]`) and `typingBold` inside code blocks.
   - `updateTypingAttributes()` preserves monospace attributes inside code blocks so IME `setMarkedText` never flashes proportional semibold.
   - `updateAutocomplete(for:)` dismisses/suppresses `@mention`, `#tag`, and `[[wikilink]]` triggers inside code blocks.
   - `SegmentedDocumentCodec.parse` keeps unclosed fences intact inside a single `.prose` segment so `- [ ]` and `![alt](img.png)` inside unclosed fences are never split into `.checklist`/`.image` blocks.

## 3. Syntax Highlighter Contract (`CodeSyntaxHighlighter`)

- Pure synchronous API: `CodeSyntaxHighlighter.tokens(in code: String, language: String?) -> [CodeSyntaxToken]` and `CodeSyntaxHighlighter.attributedString(for code: String, language: String?, font: UIFont, baseColor: UIColor) -> NSAttributedString`.
- Supported languages & aliases (case-insensitive, first whitespace-delimited info-string token):
  - `json`, `jsonc`
  - `yaml`, `yml`
  - `swift`
  - `bash`, `sh`, `zsh`, `shell`
  - `python`, `py`
  - `javascript`, `js`, `jsx`, `typescript`, `ts`, `tsx`
  - `rust`, `rs`
  - `sql`
  - `html`, `xml`, `svg`
  - `css`, `scss`
  - `markdown`, `md`
  - `c`, `cpp`, `c++`, `h`, `go`, `golang`, `java`, `kotlin`, `kt`
  - `toml`, `ini`
  - `diff`, `patch`
- Unknown or `nil` language returns empty token list (renders cleanly in base monospace color).
- All returned token `NSRange`s MUST be valid, non-overlapping UTF-16 ranges within `0 ..< (code as NSString).length`.
