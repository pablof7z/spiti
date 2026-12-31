---
name: verify-spiti
description: "Verify Spiti+ (iOS 26 & Mac Catalyst) end-to-end by running iOS guardrails, isolated simulator/Mac Catalyst test suites, Release typing/perf probes, and capturing durable evidence. Use when verifying prose typing latency, fenced code-block syntax highlighting, sidebar tree & View switching, or Mac split panes & tabs."
---

# Verify Spiti+

Spiti+ is a native iOS 26 and Mac Catalyst collaborative household notes app (`apps/ios/Spiti.xcodeproj`, generated from `apps/ios/project.yml`, backed by the Rust `NotesPeer` XCFramework at `build/notes-peer/NotesPeer`). This skill drives Spiti+ through its real UIKit/SwiftUI view hierarchy and test harnesses in isolated storage so verification never touches the user's live household container (`~/Library/Containers/app.pfer.spiti/`).

Read [`features/README.md`](./features/README.md) first, then follow the matching feature file as the verification recipe.

Route routine iOS simulator tests to M1 with `~/.agents/skills/m1-simulator-tests/SKILL.md`. For local M3 review, use that skill’s “M3 interactive review” section and hold its single lease through shutdown and evidence capture. `tools/verify` and `tools/test` resolve the canonical shared iPhone or iPad simulator automatically per host (`--ios` / `--ipad`; no simulator UUID flag). Local M3 XCTest disables parallel worker clones. Use M1 for cases that need another device or a clean simulator.

## Launch

Spiti+ does not run a long-lived dev server; verification builds the app and test bundle against a dedicated derived data path (`/tmp/verify-spiti-dd`) and launches each run in isolated storage.

1. **Ensure `NotesPeer` is built** (required by `apps/ios/project.yml` at `build/notes-peer/NotesPeer`):
   ```sh
   test -f build/notes-peer/NotesPeer/Package.swift || apps/ios/scripts/build-notes-peer.sh
   ```
   In a clean worktree on the same host, you may symlink `build/notes-peer` from the primary checkout before running `doctor` (remove the untracked symlink before committing).
2. **Isolate app state for live UI launches (DEBUG only):**
   Spiti+ isolates both `UserDefaults` (`SpitiUIReview.<UUID>`) and its local storage directory (`NSTemporaryDirectory()/SpitiUIReview/<UUID>/`) when `SPITI_UI_REVIEW_ID` is set to a valid UUID in a `Debug` build on iOS Simulator or Mac Catalyst (`apps/ios/Spiti/SpitiApp.swift`).
   - Always pass a fresh UUID: `SPITI_UI_REVIEW_ID="$(uuidgen)"`. If the value is not a valid UUID, Spiti+ falls back to `Application Support/Spiti`.
   - Select a synthetic seed scenario with `SPITI_UI_REVIEW_SCENARIO` (e.g. `sample-workspace`, `unified-home-showcase`, `wysiwyg-markdown`, `gfm-showcase`, `sidebar-showcase`, `checklist-quick-add`, `checklist-inline-links`).
3. **Never touch the live household container:**
   Never read-write or point an app run at `~/Library/Containers/app.pfer.spiti/`. When benchmarking against a large real workspace database, take a read-only SQLite backup into `/tmp/verify-spiti-scratch-*` first:
   ```sh
   .agents/skills/verify-spiti/scripts/verify-spiti.sh snapshot-db /path/to/workspace.sqlite
   ```
4. **Ready signal:** `doctor` exits `0` (`Doctor passed: environment is ready to drive Spiti+.`), and for interactive simulator UI runs `tools/xcode-verify test` or a Debug app exported by `tools/xcode-verify` launches the app into the seeded workspace (root `Home` or the scenario's target note).
5. **Teardown:** Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh cleanup` after every run (pass or fail).

## Doctor

Run the read-only health check before driving any feature or whenever a run behaves unexpectedly:

```sh
.agents/skills/verify-spiti/scripts/verify-spiti.sh doctor
```

`doctor` verifies:
- `apps/ios/Spiti.xcodeproj` exists and is in sync with `apps/ios/project.yml` and `.swift` files.
- `build/notes-peer/NotesPeer/Package.swift` is present.
- `xcodebuild` is installed and reports its version.
- At least one iOS 26 Simulator is available via `xcrun simctl` (and prints the Mac Catalyst host OS/arch).
- `DERIVED_DATA_PATH` and `EVIDENCE_ROOT` do not point inside `~/Library/Containers/app.pfer.spiti/`.
- `python3 apps/ios/scripts/check-ios-guardrails.py` passes all architectural, UX, and performance rules.
- **Zero-backwards-compatibility check:** fails if the current branch or working tree introduces any new `legacy` / `backward-compat` / `compat-shim` code, and prints any existing `legacy` references across `apps/ios/Spiti`, `apps/android`, `crates`, and `apps/backend` as `[WARN / IMMEDIATE CLEANUP]`.

## Zero Backwards Compatibility (Immediate Legacy Cleanup)

Spiti+ is a brand-new codebase and **NEVER** keeps backwards-compatibility shims, legacy decode paths, old-format fallbacks, or deprecated compatibility wrappers.

- **Hard failure on new legacy code:** `verify-spiti.sh doctor` and the XCTest drives fail (`exit 1`) if the branch or working tree adds any line matching `legacy`, `backward(s)-compat`, or `compat-shim` in source code. Run `doctor` before using the standalone Mac runners.
- **Immediate cleanup on sight:** Whenever verification, implementation, or review encounters existing `legacy` / backwards-compatibility code (e.g., `LegacyKeys`, `LegacyNode`, old JSON/persisted-state shims, fallback decoders, or compatibility wrappers) in touched or adjacent files, **do not defer it as a "low" follow-up** — migrate callers and delete it immediately in the same wave, then re-verify.

## Drive

Drive any mapped feature through `tools/verify` (defaults to BOTH Mac Catalyst and canonical iOS Simulator; pass `--mac`, `--ios`, or `--ipad` to narrow). Mac app runs (`prose-typing`, `pinned-sidebar`) use the checkout and host where you start the command and take `--mac`:

```sh
sira run --task "<task>" --action "verify <feature>" --claim spiti.xcode -- tools/verify <feature> [--mac|--ios|--ipad] [--release] [--snapshot-db=<path>]
```

Mapped `<feature>` names (see [`features/README.md`](./features/README.md)):
- `prose-typing` — Mac app keystroke-to-frame latency and hitches. Defaults to Mac and sends macOS key events through the typing benchmark.
- `prose-typing-components` — XCTest checks for editor styling, undo, persistence, and native editor operation timings on iOS or Mac.
- `pinned-sidebar` — Mac app clicks through the pinned project, linked note, sidebar descendants, and Settings. Defaults to Mac and requires an idle desktop.
- `code-block-typing` — Spec 043 fenced code-block live syntax highlighting, 60-line block timing probe, `CodeSyntaxHighlighter` cache hit behavior, `CodeBlockEditEngine` auto-close/indent, and native UIKit editor/read-card hierarchy.
- `tree-and-view-switching` — sidebar tree hierarchy (`.top`, `.pinned`, `.notes`), file-backed Views (`Todos`, `Calendar`, `Contacts`, `Kanban`), and large-workspace snapshot isolation.
- `inlined-views` — `` ```spiti-view `` fenced blocks embedding live bounded Notes and Todo Views inside notes, live checkbox toggling, **Full View** navigation, and `InlineViewBlockEditorSheet`.
- `pad-annotations` — silent highlights, comments on the same anchor, and the margin or compact popover.
- `pad-review-ui` — inline question, mixed staging, pre-dispatch recovery, and saved decision.
- `split-panes` — Mac Catalyst recursive split panes & tabs, detached windows, sibling `UINavigationBar` structural identity, native `SplitDividerUIView` pan/pointer handles, and scoped `todosRevisionTick` / `linkMetadataTick` isolation.
- `command-palette` — `⌘P` Command Palette (`FloatingPaletteOverlay` with `Esc` dismissal on Mac/iPad; `.sheet` on compact iPhone), contextual commands, fuzzy matching, MRU recency, and clipboard path/link formatting.
- `omnibar-e2e` — black-box `SpitiUIReview` (`XCUIApplication`) Omnibar workflows on Mac Catalyst or iOS Simulator with screenshot captures.
- `composite-commands` exercises creating, finding, and running saved commands and saving a new pipe from Omnibar on iPhone. The Mac drive checks the native hierarchy, typed argument binding, pane rollback, Pinned Commands, and hooks.
- `archive-items` — Spec 058 active-only discovery, exact archived opens, inherited archive state, and restore actions.
- `hidden-paths` — per-path `Settings → Advanced → Hide Path`, recursive exclusion with pinned-view preservation, and `Show Hidden Paths` toggles (`⇧⌘.`, Quick Open, Command Palette, Search, Group Settings).
- `deep-links` — `spiti://` deep-link routing and `spiti open` CLI window/tab targeting without spawning duplicate Mac Catalyst instances.
- `android-iphone-parity` — M1-only Android component suites, shared fixtures on iPhone, and live bidirectional peer exchange and pairing. Pass the UUID of a disposable iPhone simulator with `--simulator-id`.

To measure typing lag in the visible Mac app, run this from the revision you want to measure on an idle Mac with Accessibility access:
```sh
sira run --task "<task>" --action "verify prose-typing" --claim spiti.xcode -- tools/verify prose-typing --mac
```
The synthetic workspace runs in an optimized Debug build. Read `report.json` in the evidence directory. Timings from `prose-typing-components` measure editor operations.

For **end-to-end Mac Catalyst typing macrobenchmarks** (real `Spiti+.app` shell, 200+ seeded notes, open-loop `CGEvent` keystrokes, keystroke-to-presented-frame **INP**, `CADisplayLink` **Hitch Time Ratio**, and concurrent `sample` stack attribution):
```sh
tools/verify-harness/spiti-mac-harness typing --scenario typing-perf-large --host auto --label <run-label>
```
- **Host selection:** Use the unified harness with `--host auto` when the M1 checkout is already on the revision to measure. It prefers a ready M1 and can fall back to the local Mac. For a specific checkout, run `drive prose-typing` on the intended Mac. Local runs show a floating countdown HUD with **Snooze 5m** and **Cancel**.
- **One-time setup per Mac.** Install with `tools/verify-harness/spiti-mac-harness --install-driver "<Apple Development identity>"` in the desktop user's account. On hosts that manage Swift builds, run the install command through `sira`. In System Settings → Privacy & Security, enable `~/Applications/Spiti UI Driver.app` in Accessibility and Input Monitoring. Run `tools/verify-harness/spiti-mac-harness --preflight` from the agent session. It checks the signed app's permissions and desktop state without sending input. Use the same signing identity when reinstalling the driver after a source change.
- **Paired A/B comparison:** `tools/verify-harness/spiti-mac-harness --compare <before/report.json> <after/report.json>` prints the before/after delta table.

For iPhone and iPad workflow tests, use the `SpitiUIReview` XCUITest scheme. It launches the simulator app and sends gestures and text input to its visible controls. See `apps/ios/DESIGN.md` for screenshots and accessibility audits.
```sh
sira run --task "<task>" --action "ui review" --claim spiti.xcode -- tools/test SpitiUIReviewTests/BlockWorkspaceWorkflowTests/<testName> --ios --ui-review
```
Prefer stable accessibility identifiers (`note-edit-toggle`, `note-actions`, `settings-devices-row`, `settings-editor-row`) and accessible button/cell labels over screen coordinates.

## Evidence

Drive results go to a timestamped directory that survives `cleanup`. The real Mac app runs write `report.json`. Typing includes the app's timing data, and sidebar navigation includes screenshots. XCTest runs write the following files and retain the result bundle:

```text
/tmp/verify-spiti-evidence/<YYYYMMDDTHHMMSSZ>-<feature>/
├── summary.json             # git_rev, platform, config, exit codes, legacy_compat_* counts, passed/failed cases, PERF_BENCHMARK_* lines
├── xcodebuild.log           # complete xcodebuild stdout/stderr including XCTest timings and prints
├── guardrails.log           # output of python3 apps/ios/scripts/check-ios-guardrails.py
├── legacy-compat-check.log  # zero-backwards-compat diff gate + existing legacy cleanup inventory
└── nsfontmanager-check.log  # static scan confirming no NSFontManager calls in apps/ios/Spiti
```

Proof standards:
- Exercise the real UIKit/SwiftUI view hierarchy (`UITextView`, `WorkspaceSplitTreeView`, `WorkspaceTabStripView`, `SegmentedNoteEditor`, `WorkspaceSidebarOutlineView`) rather than calling internal setters alone.
- Record the action, the resulting observable state (rendered text/attributes, view hierarchy, persisted Markdown), and any `PERF_BENCHMARK_*` metrics.
- For UI review runs, export screenshots from `.xcresult` via `xcrun xcresulttool export attachments --path <xcresult> --output-path /tmp/verify-spiti-evidence/<run>/attachments` and inspect them in light and dark appearance.
- For automated AI visual assertions on `.xcresult` attachments or standalone screenshots/videos, run `python3 tools/visual_assert.py --spec <assertions.json> --xcresult <tests-*.xcresult>` (or `python3 tools/visual_assert.py <image.png> -a "..."`; supports `--before`/`--after` comparisons, auto-detects `GEMINI_API_KEY` / `ANTHROPIC_API_KEY` / `OPENAI_API_KEY` / `OPENROUTER_API_KEY`, and falls back to `codex exec`).
- For Mac Catalyst XCTest visual snapshots, write PNGs inside `FileManager.default.temporaryDirectory` (the app sandbox container) and print the resolved path; writes to workspace paths or `~/.gemini/` fail with `EPERM`.
- When visually verifying inline editor blocks or expanded viewers, render them inside a realistic note-column width (~580–640pt) and their real presentation container (`.fullScreenCover` / `.sheet`), not only as an unconstrained standalone canvas.
- Use only synthetic data or isolated read-only SQLite snapshots in captured evidence.

## Cleanup

Tear down scratch build artifacts and temporary snapshot directories without deleting proof evidence:

```sh
.agents/skills/verify-spiti/scripts/verify-spiti.sh cleanup
```

Rules:
- Removes `/tmp/verify-spiti-dd` (dedicated derived data) and `/tmp/verify-spiti-scratch-*` (temporary SQLite snapshots/scratch dirs).
- Never kills processes by name (`killall`/`pkill`).
- Never deletes `/tmp/verify-spiti-evidence/`. Confirm the evidence directory still exists after cleanup before reporting completion.

## Helpers

- [`.agents/skills/verify-spiti/scripts/verify-spiti.sh`](./scripts/verify-spiti.sh) — executable driver with four subcommands:
  - `verify-spiti.sh doctor` — read-only environment & guardrails check.
  - `verify-spiti.sh drive <feature> [--platform ios|mac] [--config Debug|Release] [--simulator-id <UUID>] [--evidence-dir <path>]` — dispatches to the feature's runner. Mac prose typing and pinned sidebar runs save a JSON report. XCTest runs save a result bundle, summary, and logs. The default evidence path is `/tmp/verify-spiti-evidence/<timestamp>-<feature>/`.
  - `verify-spiti.sh snapshot-db <source-sqlite> [dest-dir]` — creates a read-only `sqlite3 -readonly ... .backup` copy in `/tmp/verify-spiti-scratch-*` and refuses to write inside `~/Library/Containers/app.pfer.spiti/`.
  - `verify-spiti.sh cleanup` — deletes any legacy `/tmp/verify-spiti-dd` and `/tmp/verify-spiti-scratch-*`, leaving `/tmp/verify-spiti-evidence/` and active `tools/xcode-verify` runs intact.
  - Set `VERIFY_SPITI_EVIDENCE_ROOT` to change the evidence root (default `/tmp/verify-spiti-evidence`).
