# Implementation Plan: Omnibar-First Hotkeys & Unified Editor Settings

**Branch**: `feat/remove-hotkeys-settings` | **Date**: 2026-12-22 | **Spec**: [spec.md](spec.md)

## Summary

Remove `Settings > Hotkeys` (`HotkeysSettingsView.swift`) and its dead category-grouping helpers in `KeymapStore`, unify `Appearance` + `Editor` + Mac `Navigation Modifiers` into a single `Settings > Editor` screen (`EditorSettingsView`), add `CanonicalLogicalPath.isEqualOrDescendant(of:)` at the path boundary, emit typed `WorkspaceStore.WorkspaceChangeEvent` lifecycle events dispatched by `WorkspacePool` to `KeymapStore`'s domain-only APIs, register `Reset All Hotkeys` in `CommandRegistry.builtIns` and `WorkspaceViews`, and expose Rename/Delete for Saved Launcher Commands (`LauncherPreset`) directly in `LauncherView`.

## Technical Context

**Language/Version**: Swift 6 / SwiftUI (iOS 26 & Mac Catalyst)
**Primary Dependencies**: SwiftUI, UIKit, NotesPeer
**Storage**: `UserDefaults` (`KeymapStore`, `EditorPreferencesStore`), workspace CRDT notes (`WorkspaceStore`)
**Testing**: XCTest via `tools/xcode-verify` (`SpitiTests/KeymapStoreTests.swift`, `SpitiTests/LauncherTests.swift`), `python3 apps/ios/scripts/check-ios-guardrails.py`
**Target Platform**: iOS, iPadOS, Mac Catalyst
**Project Type**: Native Apple app (`apps/ios/Spiti`)

## Constitution Check

- **I. Household Control**: Destructive `Reset All Hotkeys` requires explicit confirmation via native `.alert`; no silent destructive actions.
- **II. Privacy by Default**: Local keymap/editor preferences only; no external network transmission or logging of note content.
- **III. Clear App Ownership**:
  - `CanonicalLogicalPath` owns logical-path containment (`isEqualOrDescendant(of:)`), keeping `CanonicalLogicalPath` opaque to `KeymapStore`.
  - `WorkspaceStore` remains storage-only (zero `KeymapStore` references), translates storage paths to `CanonicalLogicalPath` at its `LogicalPathCatalog` boundary, and emits a single `.pathsMoved(storage:logical:)`, `.logicalPathsRemoved([CanonicalLogicalPath])`, and `.layoutDeleted(WorkspaceLayoutID)`.
  - `KeymapStore` remains storage-agnostic (zero `WorkspaceStore` references), exposing only domain methods (`prunePathOverrides(for:)`, `rekeyPathOverrides(mapping:)`, `pruneOverride(for:)`).
  - `WorkspacePool` is the single orchestration boundary that observes `WorkspaceStore.WorkspaceChangeEvent` and dispatches to `KeymapStore.shared`.
  - `CommandRegistry.builtIns` remains the single authoritative registry for built-in commands (including `CommandID.resetAllHotkeys`).
  - `EditorSettingsView` owns all editor/appearance/navigation-modifier Settings controls; `LauncherView` owns omnibar preset actions.
  - Zero legacy shims, zero duplicate pruning paths, and dead `HotkeysSettingsView`-only helpers are deleted in the same wave.
- **IV. Reliable and Reversible Changes**: Automatic path pruning only runs on explicit delete/archive/layout-delete events (never on group switch), and moves atomically re-key overrides (including folders without an index/README note).
- **V. Verification on Real Workflows**: Verified via unit tests (`KeymapStoreTests`, `LauncherTests`), native UI hierarchy assertions, static guardrails, and live deployment verification.

## Project Structure

### Documentation (this feature)

```text
specs/060-omnibar-first-hotkeys/
├── spec.md
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── checklists/requirements.md
└── tasks.md
```

### Source Code Changes

- **Delete**: `apps/ios/Spiti/HotkeysSettingsView.swift` (and regenerate `apps/ios/Spiti.xcodeproj` via `xcodegen generate --spec apps/ios/project.yml`).
- **Modify**: `apps/ios/Spiti/CanonicalLogicalPath.swift`
  - Add `func isEqualOrDescendant(of ancestor: CanonicalLogicalPath) -> Bool` (using `ancestors.contains(ancestor)`) so callers never inspect `rawValue` or `/` delimiters.
- **Modify**: `apps/ios/Spiti/SettingsView.swift`
  - Remove `SettingsDestination.hotkeys` and `SettingsDestination.appearance`.
  - Show `SettingsDestination.editor` on all platforms (`settings-editor-row`) in both `splitBody` and `compactBody`.
  - Unify `AppearanceSettingsView` + `EditorSettingsView` + Mac `Navigation Modifiers` into `EditorSettingsView` using native `SwiftUI.List` (`.insetGrouped`, backed by `UICollectionView`), native `NavigationLink` font pickers, native `Picker` (`.pickerStyle(.menu)` for Mac Toolbar and Navigation Modifiers), and native `Button("Reset Navigation Modifiers")`. Omit explanatory footer paragraphs per `DESIGN.md`.
- **Modify**: `apps/ios/Spiti/CommandTarget.swift`
  - Add `CommandID.resetAllHotkeys = "settings.reset-all-hotkeys"`.
- **Modify**: `apps/ios/Spiti/KeymapStore.swift`
  - Register `CommandID.resetAllHotkeys` in `CommandRegistry.builtIns` (`.global`, `.dynamicShortcutsMenu`, default `nil`, `isMacOnly: false`).
  - Delete dead `HotkeysSettingsView`-only grouping code: `HotkeyCategory`, `BuiltInCommandDefinition.category`, `BuiltInCommandDefinition.isNumberedTab`, `availableCategories`, `builtIns(in:)`, `primaryBuiltIns(in:)`, `numberedTabBuiltIns`, and `hasCustomizedNumberedTabs()`.
  - Add domain-only lifecycle APIs strictly on opaque `CanonicalLogicalPath` (zero `WorkspaceStore` dependency):
    - `prunePathOverrides(for paths: [CanonicalLogicalPath])` using `CanonicalLogicalPath.isEqualOrDescendant(of:)` (ignoring `.root`).
    - `rekeyPathOverrides(mapping: [CanonicalLogicalPath: CanonicalLogicalPath])` re-keying `.path`, `.scopedCommand`, `.quickAction`, `.template` overrides and updating matching `LauncherPreset.spec.scopePath` values.
- **Modify**: `apps/ios/Spiti/WorkspaceStore.swift`
  - Update `WorkspaceChangeEvent`:
    - Replace `.pathsMoved([String: String])` with `.pathsMoved(storage: [String: String], logical: [CanonicalLogicalPath: CanonicalLogicalPath])`.
    - Add `.logicalPathsRemoved([CanonicalLogicalPath])`.
    - Add `.layoutDeleted(WorkspaceLayoutID)`.
  - Emit these events at the authoritative mutation boundaries using `pathCatalog.canonicalLogicalPath(forStorage:)` captured pre-mutation:
    - `softDelete(_ rawPaths:)` → `.logicalPathsRemoved`
    - `deleteViewNote(at rawPath:)` → `.logicalPathsRemoved`
    - `updateNoteProperties(atStoragePath:mutations:nudgeSync:)` when `.setArchived(true)` is persisted → `.logicalPathsRemoved`
    - `moveNode(_:toDirectory:)` → `.pathsMoved(storage:logical:)`, translating `pathMapping` via pre-move `preMoveCatalog` → post-reload `pathCatalog`, and when `node.isDirectory` is true, also mapping the moved folder's own logical path (`sourceDir` → destination directory) so folders without a `README.md` are re-keyed too.
    - `deleteLayout(id:)` → `.layoutDeleted(id)`
- **Modify**: `apps/ios/Spiti/AppleCalendarMirror.swift` & `apps/ios/Spiti/WorkspaceViews.swift`
  - Update the two existing `.pathsMoved` observers to match `.pathsMoved(storage: let pathMapping, logical: _)`.
- **Modify**: `apps/ios/Spiti/WorkspacePool.swift`
  - Attach a single `store.addChangeObserver` closure on each created `WorkspaceStore` that switches on `WorkspaceStore.WorkspaceChangeEvent` and dispatches directly to `KeymapStore.shared.prunePathOverrides(for:)`, `KeymapStore.shared.rekeyPathOverrides(mapping:)`, and `KeymapStore.shared.pruneOverride(for: .command(id: CommandID.switchLayout(id: id)))`.
- **Modify**: `apps/ios/Spiti/WorkspaceViews.swift`
  - Remove the duplicate `KeymapStore.shared.pruneOverride(for: .command(id: CommandID.switchLayout(id: layoutID)))` call in `performDeleteLayout(id:)`.
  - Register `CommandID.resetAllHotkeys` in global commands (`"Reset All Hotkeys"`) and handle dispatch by presenting a native SwiftUI `.alert("Reset All Hotkeys?", ...)` that calls `KeymapStore.shared.resetAll()` on confirmation.
- **Modify**: `apps/ios/Spiti/LauncherView.swift`
  - Add `"Rename Command…"` and destructive `"Delete Command"` items to `LauncherRowView`'s native `.contextMenu` when `item.target` is `.launcherPreset(let id)`.
  - Present a native `.alert("Rename Launcher Command", ...)` with `TextField` + Save/Cancel to rename the preset via `keymap.savePreset(...)`.
- **Modify**: `apps/ios/Spiti/HotkeyCapture.swift`
  - Update doc comments that referenced `HotkeysSettingsView`.
- **Modify**: `apps/ios/SpitiTests/KeymapStoreTests.swift`
  - Replace `HotkeysSettingsView` hierarchy test with `EditorSettingsView` native `List` hierarchy test (verifying unified `EditorSettingsView` renders inside a native `UICollectionView`).
  - Add unit tests for `CanonicalLogicalPath.isEqualOrDescendant(of:)`, `prunePathOverrides`, `rekeyPathOverrides`, and `CommandRegistry` entry for `CommandID.resetAllHotkeys`.
- **Modify**: `apps/ios/DESIGN.md` & `.agents/skills/verify-spiti/features/command-palette.md` (and `SKILL.md` / `README.md` references to `settings-appearance-row`).
