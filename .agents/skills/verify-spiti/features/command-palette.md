# Command palette

The unified Launcher (`⌘P` on Mac Catalyst and iPadOS, plus the sidebar launcher button) lets users fuzzy-search and open notes/folders, run path-scoped Pinned Commands, active-note commands, workspace navigation, Views, plugin commands, and saved launcher meta-commands — and assign or clear a custom hotkey on any highlighted bindable item inline (`⌘⇧K` by default).

## Sub-features

- `command-registry-and-keymap`: `CommandTarget` handles commands, paths, launcher presets, and saved command pipelines. `KeymapStore` persists shortcuts and `WorkspaceCommandRouter` dispatches asynchronously to app and scene command owners.
- `path-pinned-commands`: In a local workspace, Path Settings picks command IDs and writes an ordered list to the NotesPeer pin cell at the path. Pages inherit the nearest list first, deduplicated by command ID. The toolbar, sidebar row menu, and Omnibar consume that order. The editor uses the revision it read when writing or removing a list. A directory value can shadow its parent-held cell, and removing the value reveals the parent cell. Linked workspaces can display their preactivation pins while command-family sync is pending.
- `inline-hotkey-recording`: Highlight any bindable item in `LauncherView` and press `⌘⇧K` (or right-click → `Assign Hotkey…`) to mount the inline `HotkeyCaptureView` (`Esc` cancels without dismissing and restores `UITextField` focus, `⌫` clears, conflicts prompt `Replace` / `Cancel`).
- `launcher-meta-commands`: Run `"Save Current Launcher View as Command…"` to save `{tab, scopePath, query}` as a `LauncherPreset` (cursor at `.end`), re-runnable or bindable to a hotkey to open or mutate an already-open Launcher in-place, with inline `Rename Command…` and `Delete Command` context-menu actions.
- `composable-parameterized-commands`: Plugins declare ordered `PluginCommandParameter` slots (`.entity`, `.path`, `.text`) plus async `completeLauncherArgument` and `dynamicParameters` on `SpitiUIPlugin`. Selecting a parameterized command (e.g. `Mosaico: Send {action} to {agent}`) enters inline pill composition (`LauncherPipelineComposition`) with `Tab`/`Enter` completion, `Backspace` rollback, inline trailing `.text` prompts (e.g. `{ask:...}`), and first-class partial application (`⌥P` pin / `⇧⌘K` hotkey freezes bound arguments while resolving active note path & selection dynamically at invocation time).
- `omnibar-hotkey-lifecycle`: Deleting, archiving, or moving notes/folders/views/layouts automatically releases or re-keys path/layout shortcuts in `KeymapStore`; `"Reset All Hotkeys"` is available as a confirmed omnibar command, and Mac Navigation Modifiers live in **Settings → Editor**.
- **URL actions**. Paste an absolute URL to see its available destinations and Copy Link. Return sends HTTP(S) addresses to the built-in browser, claimed links to their plugin panes, and other supported URLs to the system. On Mac, two TTS29 tabs can stay pinned to different items.

- **Inline Piping & Saved Commands**. Pipe the typed output of one command into another inline inside `⌘P` with `|` (or the `+ |` header button) and save the chain with **Save as Command**. Rename or delete saved commands directly from the `⌘P` row context menu. Use `spiti run --list --json` to discover command IDs and typed `output_fields`, and `spiti run <id> key=value key:=json --json` for structured output.

## How to get to it (user POV)

- Press `⌘P` from anywhere in a Spiti+ workspace window (or choose **Go → Launcher…** in the Mac menu bar).
- On iPhone or iPad without a hardware keyboard, open the sidebar drawer (or sidebar footer on iPad/Mac) and tap the launcher button.
- Type to fuzzy-filter, move selection with `↑`/`↓` or `⌃P`/`⌃N`, press `Return` to run, `⌘⇧K` to record a hotkey for the highlighted item, `⌥P` to pin/unpin, or `Esc` to dismiss.
- Open **Settings → Editor** (`⌘,`) to configure typography, Mac Editor Toolbar placement, and Navigation Modifiers; run `"Reset All Hotkeys"` from the Launcher to restore default shortcuts.

## Driving it with verify-spiti.sh

Preconditions: `.agents/skills/verify-spiti/scripts/verify-spiti.sh doctor` exits `0`.

- Run Launcher & Keymap verification on Mac Catalyst: `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive command-palette --platform mac --config Debug` → `summary.json` reports `guardrails_exit_code: 0`, `xcodebuild_exit_code: 0`, and passing `LauncherTests`, `CommandPipelineTests`, and `KeymapStoreTests`. The drive also covers absolute URL routing without a source note, plugin and system dispatch, and bare-host browser address handling.
- Run `tools/verify omnibar-e2e --mac` for the live Mac flow. The unlinked fixture saves Focus Layout with its Layout input open, pins it beside Copy Absolute Path in Projects, and reorders the two commands in Path Settings. After relaunch, a descendant shows the new order and invoking Focus Layout opens the layout picker. Selecting Focus scopes the current sidebar to Projects. The drive exports app-rendered workspace and Path Settings images and indexes them in `screenshots.json`.
- On a disposable iPhone simulator, run `BlockWorkspaceWorkflowTests/testCompactOmnibarShowsURLActionsAndOpensBuiltInBrowser` through the `SpitiUIReview` scheme. The test captures malformed and declined URLs, the available web actions, and the built-in browser.
- **Layer 1 — Omnibar primitive baselines (`Debug-O`, `-O`):**
  ```sh
  .agents/skills/verify-spiti/scripts/verify-spiti.sh drive command-palette --platform mac --config Release
  ```
  Prints `PERF_BENCHMARK_LAUNCHER_MATCHER` and `PERF_BENCHMARK_LAUNCHER_RANKER` lines across 1,000-item and 5,000-item nested-path synthetic corpora. To also benchmark against a read-only SQLite snapshot of a real workspace, first run `.agents/skills/verify-spiti/scripts/verify-spiti.sh snapshot-db <source.sqlite>` and pass `SPITI_LAUNCHER_BENCH_SNAPSHOT_DB=/tmp/.../workspace.sqlite`.
- **Layer 2 — Real-app Mac Catalyst omnibar macrobenchmark (open-loop `CGEvent` + `OSSignposter` + `CADisplayLink`):**
  - Synthetic corpus (`Debug-O`, auto-routes to M1 when available or runs locally with HUD):
    ```sh
    tools/verify-harness/spiti-mac-harness omnibar --scenario typing-perf-large --notes 1000 --host auto --label omnibar-synthetic
    ```
  - Real workspace snapshot (**true `Release`**, local host only, read-only SQLite `.backup` into `/tmp`, verified source-unchanged):
    ```sh
    tools/verify-harness/spiti-mac-harness omnibar --config Release --snapshot-dir "$HOME/Library/Containers/app.pfer.spiti/Data/Library/Application Support/Spiti" --label omnibar-real
    ```
  - Compare two runs (enforces matching mode and reports overall + per-phase INP P95 deltas):
    ```sh
    tools/verify-harness/spiti-mac-harness --compare <before/report.json> <after/report.json>
    ```
- Clean up scratch derived data: `.agents/skills/verify-spiti/scripts/verify-spiti.sh cleanup`.

## Gotchas

- `LauncherReservedKeys(isMac:)` is the single declarative source of keys reserved inside the Launcher (`Return`, `Esc`, `Tab`, arrows, `⌃N`/`⌃P`, etc.) so `KeyCommandTextField`, `KeymapStore.conflict`, and `KeymapStore.activeBinding` stay aligned.
- While `KeymapStore.shared.isRecording` is `true`, `FloatingPaletteOverlay` suspends `.cancelAction` and `.onKeyPress(.escape)` so `Esc` cancels recording cleanly instead of dismissing the Launcher.
- On compact iPhone, Launcher presents as a `.sheet` and defers modal commands until the sheet finishes dismissing so SwiftUI does not drop the second presentation.

The piping and saved-command checks mount native lists, pickers, menus, and headers in SpitiTests. The managed UI flow verifies Settings omits the removed Composite/Saved Commands row, pipes commands inline in `⌘P`, saves and invokes the saved command, and verifies the opened note body.
