# Prose typing

Fast-burst prose typing lets a household member write smoothly in long Markdown notes on Mac Catalyst and iPhone without frame drops, losing characters, or corrupting inline links, hashtags, or bold/italic formatting when edits are persisted.

## Sub-features

- `prose-fast-path-parity` keeps plain-ASCII fast-path keystrokes byte-for-byte identical in text, links, hashtags, and attributes to a full Markdown restyle.
- `prose-burst-latency` sustains fast-burst typing on an 8,400+ character rich note (and huge single-renderer notes) well inside the frame budget (`<5 ms` commit P50, `<16.7 ms` 60fps / `<8.4 ms` 120Hz; unit probe asserts `<0.5 ms` median per keystroke), including plain newline fast-path inserts/deletes.
- `prose-writing-tools-short-circuit` short-circuits `target(forAction: #selector(UIResponder.showWritingTools(_:)))` on `MarkdownInputTextView` and `MacPlainTitleInputView` when `writingToolsBehavior == .none`, eliminating UIKitCore's O(depth²) responder-chain walk on Mac Catalyst keystrokes.
- `prose-e2e-mac-macrobenchmark` drives the full Mac Catalyst `Spiti+.app` shell (`tools/perf/spiti-typing-bench`) with open-loop `CGEvent` keystrokes on a 200+ note workspace (`typing-perf-large`), measuring real keystroke-to-presented-frame **INP**, `CADisplayLink` **Hitch Time Ratio**, and concurrent `sample` stacks while preferring M1 (`--host auto`) or using an external floating countdown/ETA/Snooze/F1/human-yielding HUD locally.
- `prose-syntax-transition` hands off cleanly from the plain-ASCII fast path to full styling when a Markdown syntax character (`*`, `[`, `#`, `` ` ``, etc.) is typed.
- `prose-undo-redo` preserves native undo/redo groups across fast-path and full-style edits.
- `prose-persist-coalescing` coalesces rapid prose edits into debounced saves and flushes pending edits before leaving Edit mode.
- `prose-no-nsfontmanager` confirms zero `NSFontManager` calls exist in `apps/ios/Spiti/` (avoiding Catalyst font-panel overhead on keystrokes).

An agent replacing a word with `spiti edit --replace red green` selects the word in the open note for one second before the editor reveals the replacement. Editing the selected word during the pause gives the agent a conflict with the current Markdown. Editing elsewhere preserves both changes. The typing cursor and completed text retain the same actor color.

## How to get to it (user POV)

- Open any note on iPhone, iPad, or Mac Catalyst (notes open directly editable in always-live `SegmentedNoteEditor`) and tap or click directly inside a prose paragraph to type continuously.
- Create a brand-new note from the toolbar and type a multi-sentence paragraph.
- Tap `Done` immediately after a fast typing burst to verify trailing debounced edits are flushed to disk and editor focus is dismissed cleanly.

## Driving it with verify-spiti.sh

Preconditions:

- `.agents/skills/verify-spiti/scripts/verify-spiti.sh doctor` passes with exit code `0`.
- `build/notes-peer/NotesPeer/Package.swift` is present.
- Live container `~/Library/Containers/app.pfer.spiti/` is untouched.

- **Run iOS Simulator prose-typing suite.** Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive prose-typing --platform ios --config Debug`. All targeted `MarkdownNativeEditorTests` and `SegmentedEditorTests` cases pass (`tests_failed: 0`), guardrails exit `0`, and `nsfontmanager_hits` is `0`.
- **Verify Release typing latency probes.** Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive prose-typing --platform ios --config Release` (or `--platform mac --config Release` on Mac Catalyst, which also runs `testMacCatalystDisablesSystemAutocorrectAndInlinePredictions` asserting the `showWritingTools(_:)` short-circuit). `summary.json` records `PERF_BENCHMARK_NATIVE_FAST_PATH_8400`, `PERF_BENCHMARK_NEWLINE_FAST_PATH_8400`, and `PERF_BENCHMARK_HUGE_NOTE_SINGLE_RENDERER` well inside frame budgets.
- **Verify end-to-end Mac Catalyst INP & Hitch Time Ratio.** Run `tools/perf/spiti-typing-bench --host auto --label verify-prose` (prefers `M1-laptop.local`; falls back locally with the external non-activating floating HUD supporting HID idle gating, `F1`/`⌃⌥P` pause/resume, and `Snooze 5m`). Confirm `integrity_ok: true` (`total_chars_observed >= chars_sent`), low INP/Hitch Time Ratio, and near-zero `WritingTools` / `FolderWatcher` samples in `report.json`.
- **Verify persist flush on Done.** Confirm `testSessionCoalescesRapidProseEditsAndFlushesDeterministically` and `testFlushPendingPersistPreservesFastDebouncedEditsBeforeLeavingEditMode` appear in `passed_cases` in `summary.json`, proving debounced bursts are persisted without dropping trailing keystrokes.
- **Inspect proof artifacts.** Read `/tmp/verify-spiti-evidence/<timestamp>-prose-typing/summary.json` and `nsfontmanager-check.log`, then run `.agents/skills/verify-spiti/scripts/verify-spiti.sh cleanup` and verify the evidence directory still exists.

## Verify concurrent CLI and editor changes

On an idle Mac with Accessibility access for the input driver, build the CLI and the loopback fixture for the same revision as the Debug Catalyst app.

```sh
tools/bazelw build //apps/backend:spiti //tools/verify:concurrent_editor_fixture
tools/verify/spiti-concurrent-editor-harness --spiti-bin "$PWD/bazel-bin/apps/backend/spiti"
```

The harness opens a synthetic group through a disposable app and CLI daemon. It records before, during, and after screenshots, the on-screen selection and text, timestamped CLI receipts and readbacks, and both peers' final Markdown. Check the same-paragraph and separate-paragraph typing bursts, then confirm that select-all and Delete remove the visible body and preserve an insertion made after the selection. The heading is a separate editor field.

To use a prebuilt Debug Catalyst app, pass `--app` and `--app-revision`. To use a prebuilt fixture, pass `--fixture-bin`. Evidence is written under `/tmp/spiti-concurrent-evidence` unless `--out` is set.

## Gotchas

- Always check `configuration` in `summary.json`: Debug builds include `-Onone` unoptimized code that inflates per-keystroke latency compared to Release (`-O`). Report Release numbers when evaluating `<5 ms` / 120Hz budgets. Because `SpitiTests` uses `@testable import Spiti` and `#if DEBUG` test hooks (`setReviewRoster`, `SPITI_UI_REVIEW_ID`) while SwiftPM dependencies like `Yams` require their own compilation conditions, `verify-spiti.sh drive ... --config Release` runs `-configuration Debug` with `SWIFT_OPTIMIZATION_LEVEL=-O` so perf probes execute with full `-O` optimization.
- `SPITI_UI_REVIEW_ID` must be a valid UUID when launching the interactive `Spiti` app in Debug mode; an invalid string silently falls back to `Application Support/Spiti`.
- Typing Markdown delimiters (`#`, `*`, `[`, `` ` ``, `@`) intentionally bails out of the plain-ASCII fast path into full styling; do not mistake those transitions for fast-path failures.
