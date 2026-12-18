# Quickstart Validation Guide: Command Registry & Open Keymap

## Prerequisites
- Worktree: `.worktrees/056-command-registry-open-keymap`
- Regenerate Xcode project after adding/renaming Swift files:
  ```sh
  xcodegen generate --spec apps/ios/project.yml
  ```

## 1. Static Guardrails
```sh
python3 apps/ios/scripts/check-ios-guardrails.py
```
**Expected:** `Spiti iOS guardrails passed.` (zero legacy-compat shims, zero raw `.md` stripping, `project.pbxproj` in sync).

## 2. Unit & Model Tests (Isolated DerivedData)
```sh
tools/xcode-verify test \
  -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:SpitiTests/KeymapStoreTests \
  -only-testing:SpitiTests/LauncherTests \
  -only-testing:SpitiTests/PathQuickActionsTests
```
**Expected:** All tests pass covering:
- `CanonicalLogicalPath` normalization & single-value `Codable` round-trip.
- `KeymapStore` unified overrides, `LauncherPreset` atomic deletion, `LauncherReservedKeys` conflict detection, and `activeBinding(for:isLauncherOpen:)` suppression of both reserved keys and active `.launcher` bindings.
- `LauncherPresentationState` re-entrancy (`selectionToken` one-shot behavior) and `LauncherCommandPrompt` submission with typed `input`.

## 3. Mac Catalyst Build & Live End-to-End Verification
Build and run on Mac Catalyst (`platform=macOS,variant=Mac Catalyst`) and exercise:
1. **In-place hotkey recording:** Open Launcher (`⌘P`), highlight a note (`Projects > Spiti+`), press `⌘⇧K`, press `Esc` → capture cancels, Launcher stays open and search field stays focused. Press `⌘⇧K` again, press `⌘⌥1` → badge updates inline; dismiss Launcher, press `⌘⌥1` while editing prose → note opens immediately.
2. **Conflict replacement:** Highlight another item in Launcher, press `⌘⇧K`, press `⌘⌥1` → inline conflict bar offers `Replace` / `Cancel`; choose `Replace` → shortcut moves cleanly.
3. **Meta-command creation & re-entrancy:** Open Launcher (`⌘P`), press `⌘4` (`Paths`), enter `Projects > Spiti+` scope, type `hello`, run `"Save Current Launcher View as Command…"`, name it `"Spiti Hello"`. Highlight `"Spiti Hello"`, press `⌘⇧K`, bind `⌘⌥2`. Dismiss Launcher, press `⌘⌥2` → Launcher opens on Tab 4 (`Paths`), scoped to `Projects > Spiti+`, with `"hello"` and cursor at end. While Launcher is open on Tab 2 (`Recent`), press `⌘⌥2` → mutates in-place to Tab 4 / `Projects > Spiti+` / `"hello"`.
4. **Settings inspection & stale cleanup:** Open Settings (`⌘,`) → Hotkeys → verify **Custom Shortcuts** and **Saved Launcher Commands** list the bindings with live titles; delete a bound note and verify stale badge in Settings + toast on hotkey press.
