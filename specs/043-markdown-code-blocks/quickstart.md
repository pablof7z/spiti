# Quickstart Validation Guide: Markdown Code Block Editor

**Feature**: `043-markdown-code-blocks`
**Date**: 2026-12-14

## Prerequisites

- Xcode with iOS 26.0+ Simulator and Mac Catalyst SDK installed.
- `xcodegen` installed (if new Swift files are added to `apps/ios/Spiti/`).

## 1. Guardrails & Unit Tests

Run iOS guardrails and the full `SpitiTests` suite (including new `CodeSyntaxHighlighterTests`, `CodeBlockEditEngineTests`, and `SegmentedEditorTests` code-block projection/round-trip cases):

```sh
python3 apps/ios/scripts/check-ios-guardrails.py
xcodebuild test \
  -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro'
```

Expected:
- `check-ios-guardrails.py` passes with 0 violations.
- All unit tests pass, proving:
  - Auto-closing fences (` ``` `, ` ```json `, `~~~yaml`, no duplicate close when already closed).
  - Return indentation preservation, opener indent increase, `{|}` split, closing-brace outdent, Tab/Shift-Tab single & multi-line, soft-indent Backspace.
  - Syntax token ranges for JSON, YAML, Swift, Bash, Python, JS/TS, Rust, SQL, HTML, CSS, Markdown, Diff, plus Emoji/CJK UTF-16 safety and unknown-language fallback.
  - Obsidian-style fence collapsing when cursor is outside vs. reveal when cursor enters, and 100% lossless Markdown round-trip.

## 2. Mac Catalyst Build Check

```sh
xcodebuild build \
  -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -destination 'platform=macOS,variant=Mac Catalyst'
```

Expected: Clean build with zero errors.

## 3. Live Visual & Interactive Verification (iOS Simulator + Mac Catalyst)

Using a synthetic test note in Spiti+ (in both Light and Dark mode, plus Accessibility Dynamic Type):

1. Create a new note (opens in edit mode).
2. Type `hello world`, press Return, type ```` ```json ````, press Return:
   - Verify closing ```` ``` ```` is auto-inserted on the line below with cursor in between.
   - Verify the entire block renders inside one continuous rounded surface with zero inter-line gaps and no stubby closing-fence box.
3. Type `{`, Return, `"here": {`, Return, `"ok": true`, Return, `}`, Return, `}`:
   - Verify automatic indentation, straight quotes (no curly quotes), and live JSON syntax coloring (keys, strings, booleans, punctuation).
4. Move the cursor back up to `hello world`:
   - Verify the raw ```` ```json ```` and ```` ``` ```` fence lines collapse cleanly and a subtle `json` badge appears in the top-right corner of the rounded container.
5. Tap/click back inside the code block:
   - Verify the fence lines reveal in a dimmed style without layout jumps.
6. Tap `Done` (Read mode):
   - Verify `MarkdownCodeBlockCard` displays the exact same JSON syntax highlighting, language header, horizontal scroll, and Copy button.
7. Capture before/after screenshots in Light and Dark mode and verify contrast and alignment.
