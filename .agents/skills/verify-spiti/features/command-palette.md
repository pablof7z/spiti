# Command palette

Command Palette (`⌘P` on Mac Catalyst and iPadOS, plus `Command Palette…` in the `…` menu on iOS) lets users fuzzy-search and execute contextual active-note commands (copy relative path, copy full mirror path, copy wikilink, copy `spiti://` link, copy Markdown, pin/unpin, lock/unlock, page settings, delete note), workspace navigation, saved views, group switching, and Mac pane/tab commands with live hotkey badges and recent-command ordering.

## Sub-features

- `palette-hotkey`: `⌘P` (`HotkeyAction.commandPalette`, global scope) registered in `HotkeysStore`, `SpitiCommands`, and `MacWorkspaceCommandRouter` with zero global conflicts.
- `palette-filtering`: Fuzzy matching across title, category, subtitle, and keywords via `CommandPaletteFilter` (`QuickOpenFuzzyMatcher`), plus MRU recent-command ordering on empty query (`CommandPaletteHistoryStore`).
- `palette-paths`: Pure formatting of relative path, full mirror file path, `[[wikilink]]`, and `spiti://note?...` deep links (`CommandPalettePathFormatter`), plus native capsule confirmation toast (`command-palette-toast`).
- `palette-context`: Active-note commands appear only when a note is active; Mac layout commands appear only on Mac Catalyst.

## How to get to it (user POV)

- Press `⌘P` from anywhere in a Spiti+ workspace window (or choose **Go → Command Palette…** in the Mac menu bar).
- On iPhone or iPad without a hardware keyboard, open the `…` note actions menu and tap **Command Palette…**.
- Type to fuzzy-filter, move selection with `↑`/`↓` or `⌃P`/`⌃N`, press `Return` to run, or press `Esc` to dismiss.

## Driving it with verify-spiti.sh

Preconditions: `.agents/skills/verify-spiti/scripts/verify-spiti.sh doctor` exits `0`.

- Run Command Palette, Hotkeys, and Quick Open verification on Mac Catalyst: `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive command-palette --platform mac --config Debug` → `summary.json` reports `guardrails_exit_code: 0`, `xcodebuild_exit_code: 0`, and all `CommandPaletteTests`, `HotkeysTests`, and `QuickOpenTests` passing.
- Clean up scratch derived data: `.agents/skills/verify-spiti/scripts/verify-spiti.sh cleanup`.

## Gotchas

- `⌘P` is bound to `.quickOpenTogglePin` inside `QuickOpenView` (`HotkeyScope.quickOpen`), so global `⌘P` must remain in `HotkeyScope.global` and not collide with other global defaults.
- Commands that open another modal sheet (e.g. `Quick Open…`, `Page Settings`, `Settings`) must execute after the Command Palette sheet dismisses so SwiftUI does not drop the second presentation.
