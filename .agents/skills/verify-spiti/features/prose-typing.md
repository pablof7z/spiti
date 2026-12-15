# Prose typing

Fast-burst prose typing lets a household member write smoothly in long Markdown notes on Mac Catalyst and iPhone without frame drops, losing characters, or corrupting inline links, hashtags, or bold/italic formatting when edits are persisted.

## Sub-features

- `prose-fast-path-parity` keeps plain-ASCII fast-path keystrokes byte-for-byte identical in text, links, hashtags, and attributes to a full Markdown restyle.
- `prose-burst-latency` sustains fast-burst typing on an 8,400+ character rich note well inside the frame budget (`<5 ms` commit P50, `<16.7 ms` 60fps / `<8.4 ms` 120Hz; unit probe asserts `<0.5 ms` median per keystroke).
- `prose-syntax-transition` hands off cleanly from the plain-ASCII fast path to full styling when a Markdown syntax character (`*`, `[`, `#`, `` ` ``, etc.) is typed.
- `prose-undo-redo` preserves native undo/redo groups across fast-path and full-style edits.
- `prose-persist-coalescing` coalesces rapid prose edits into debounced saves and flushes pending edits before leaving Edit mode.
- `prose-no-nsfontmanager` confirms zero `NSFontManager` calls exist in `apps/ios/Spiti/` (avoiding Catalyst font-panel overhead on keystrokes).

## How to get to it (user POV)

- Open any unlocked note on iPhone, iPad, or Mac Catalyst, tap `[...]` (`note-actions`) → `Edit` (`note-edit-toggle`), or double-tap the document body to enter `.editing`, then type continuously inside a prose paragraph.
- Create a brand-new note from the toolbar (starts directly in `.editing`) and type a multi-sentence paragraph.
- Tap `Done` immediately after a fast typing burst to verify the final characters are flushed to disk before returning to `.reading`.

## Driving it with verify-spiti.sh

Preconditions:

- `.agents/skills/verify-spiti/scripts/verify-spiti.sh doctor` passes with exit code `0`.
- `build/notes-peer/NotesPeer/Package.swift` is present.
- Live container `~/Library/Containers/app.pfer.spiti/` is untouched.

- **Run iOS Simulator prose-typing suite.** Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive prose-typing --platform ios --config Debug`. All 7 targeted `MarkdownNativeEditorTests` and `SegmentedEditorTests` cases pass (`tests_failed: 0`), guardrails exit `0`, and `nsfontmanager_hits` is `0`.
- **Verify Release typing latency probe.** Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive prose-typing --platform ios --config Release` (or `--platform mac --config Release` on Mac Catalyst). `summary.json` records `PERF_BENCHMARK_NATIVE_FAST_PATH_8400` with `median` well below `5.0 ms` (and passing the `<0.5 ms` assertion) and well inside the `<16.7 ms` (60fps) / `<8.4 ms` (120Hz) frame budgets.
- **Verify persist flush on Done.** Confirm `testSessionCoalescesRapidProseEditsAndFlushesDeterministically` and `testFlushPendingPersistPreservesFastDebouncedEditsBeforeLeavingEditMode` appear in `passed_cases` in `summary.json`, proving debounced bursts are persisted without dropping trailing keystrokes.
- **Inspect proof artifacts.** Read `/tmp/verify-spiti-evidence/<timestamp>-prose-typing/summary.json` and `nsfontmanager-check.log`, then run `.agents/skills/verify-spiti/scripts/verify-spiti.sh cleanup` and verify the evidence directory still exists.

## Gotchas

- Always check `configuration` in `summary.json`: Debug builds include `-Onone` unoptimized code that inflates per-keystroke latency compared to Release (`-O`). Report Release numbers when evaluating `<5 ms` / 120Hz budgets. Because `SpitiTests` uses `@testable import Spiti` and `#if DEBUG` test hooks (`setReviewRoster`, `SPITI_UI_REVIEW_ID`) while SwiftPM dependencies like `Yams` require their own compilation conditions, `verify-spiti.sh drive ... --config Release` runs `-configuration Debug` with `SWIFT_OPTIMIZATION_LEVEL=-O` so perf probes execute with full `-O` optimization.
- `SPITI_UI_REVIEW_ID` must be a valid UUID when launching the interactive `Spiti` app in Debug mode; an invalid string silently falls back to `Application Support/Spiti`.
- Typing Markdown delimiters (`#`, `*`, `[`, `` ` ``, `@`) intentionally bails out of the plain-ASCII fast path into full styling; do not mistake those transitions for fast-path failures.
