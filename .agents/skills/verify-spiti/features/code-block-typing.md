# Code-block typing

Fenced code-block editing (Spec 043) lets a user type, indent, and auto-close fenced code blocks with live syntax highlighting inside long notes while keeping read-only code cards native and responsive.

## Sub-features

- `code-live-highlighting-parity` keeps plain typing inside an active fenced code block byte-for-byte identical in text, foreground colors, fonts, and `.codeBlockSurface` attributes to a fresh highlight pass, including undo/redo.
- `code-60-line-latency` sustains fast typing inside a 60-line fenced block embedded in an 8,500+ character note (timing probe prints `PERF_BENCHMARK_CODE_BLOCK_FAST_PATH_8500` and asserts `<4.0 ms` median per keystroke).
- `code-highlighter-cache` verifies `CodeSyntaxHighlighter` tokenizes JSON, YAML, Bash, SQL, Diff, Rust, Swift, emoji/CJK UTF-16 ranges safely and hits its cache for blocks up to 4,096 UTF-16 units.
- `code-edit-engine` verifies auto-closing backtick/tilde fences, smart Return indentation, Tab/Shift-Tab indent/outdent, and soft-indent Backspace without stealing another block's closing fence.
- `code-read-card-hierarchy` verifies both the editable code block surface and read-only `SegmentedProseTextView(readOnlyMarkdown:)` cards mount real UIKit views and map collapsed-fence carets cleanly.

## How to get to it (user POV)

- Open a note and type three backticks (```` ``` ````) or tildes (`~~~`) plus a language identifier (e.g. ```` ```swift ````) to auto-close a fenced code block.
- Tap or move the caret inside an existing fenced code block to expand its fences and type code, press Return/Tab/Shift-Tab, or undo/redo.
- Move the caret outside the code block (or tap `Done` to dismiss focus) to verify fences collapse cleanly while keeping syntax highlighting intact.

## Driving it with verify-spiti.sh

Preconditions:

- `.agents/skills/verify-spiti/scripts/verify-spiti.sh doctor` passes with exit code `0`.
- `build/notes-peer/NotesPeer/Package.swift` is present.

- **Run code-block verification suite.** Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive code-block-typing --platform ios --config Debug`. All targeted `MarkdownNativeEditorTests`, `CodeSyntaxHighlighterTests`, `CodeBlockEditEngineTests`, and `SegmentedEditorTests` cases pass (`tests_failed: 0`).
- **Verify 60-line block latency probe.** Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive code-block-typing --platform ios --config Release` (or `--platform mac --config Release`). `summary.json` records `PERF_BENCHMARK_CODE_BLOCK_FAST_PATH_8500` with `median < 4.0 ms`.
- **Verify cache and UTF-16 safety.** Confirm `testCacheHitsForBlocksUpTo4096UTF16Units` and `testEmojiAndCJKUTF16RangeSafety` appear in `passed_cases` in `summary.json`.
- **Verify read-mode card and edit hierarchy.** Confirm `testNativeUIKitHierarchyForCodeBlockEditorAndReadCard` and `testCollapsedCodeBlockEndCaretMapsInsideBodyAndCrossBoundaryEditsStayClean` pass.
- **Inspect proof artifacts and clean up.** Read `/tmp/verify-spiti-evidence/<timestamp>-code-block-typing/summary.json`, run `.agents/skills/verify-spiti/scripts/verify-spiti.sh cleanup`, and verify the evidence directory remains on disk.

## Gotchas

- Inside a code block, special characters (`` ` ``, `~`, `\t`, `\n`, `\r`, or deletes that could affect a closing fence) intentionally bail out of the plain-typing fast path so fence auto-close and smart indentation run; only plain characters use the fast path.
- Fences collapse when the caret is outside the code block and expand when the caret enters it; any UI automation must re-query character ranges after moving focus into a code block.
- `CodeSyntaxHighlighter` uses an exact-string cache key for blocks `<= 4,096` UTF-16 units and a hashed cache key with range-bounds verification for blocks `> 4,096` UTF-16 units (`CodeSyntaxHighlighter.swift:128–137`).
