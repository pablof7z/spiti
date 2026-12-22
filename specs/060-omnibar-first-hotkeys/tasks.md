# Tasks: Omnibar-First Hotkeys & Unified Editor Settings

## Phase 1: Path Primitive, Keymap Lifecycle & Domain Events

- [X] T001 Add `isEqualOrDescendant(of:)` and `replacingAncestor(_:with:)` to `CanonicalLogicalPath` in `apps/ios/Spiti/CanonicalLogicalPath.swift` and `CommandID.resetAllHotkeys` in `apps/ios/Spiti/CommandTarget.swift`
- [X] T002 Register `CommandID.resetAllHotkeys` in `CommandRegistry.builtIns`, delete dead `HotkeysSettingsView`-only helpers (`HotkeyCategory`, `BuiltInCommandDefinition.category`, `isNumberedTab`, `availableCategories`, `builtIns(in:)`, `primaryBuiltIns(in:)`, `numberedTabBuiltIns`, `hasCustomizedNumberedTabs()`), and add `prunePathOverrides(for:)` and `rekeyPathOverrides(mapping:)` in `apps/ios/Spiti/KeymapStore.swift`
- [X] T003 Update `WorkspaceStore.WorkspaceChangeEvent` (`.pathsMoved(storage:logical:)`, `.logicalPathsRemoved`, `.layoutDeleted`) and emit them at `softDelete`, `deleteLinkedNote`, `deleteViewNote`, `updateNoteProperties` (when `.setArchived(true)` persists), `moveNode` (including moved folder logical path), and `deleteLayout` in `apps/ios/Spiti/WorkspaceStore.swift`
- [X] T004 Update `.pathsMoved` observers in `AppleCalendarMirror.swift` and `WorkspaceViews.swift`, wire `WorkspacePool.swift` observer to dispatch to `KeymapStore.shared` with cross-workspace protection, and remove the duplicate `pruneOverride` call in `WorkspaceViews.performDeleteLayout`

## Phase 2: Settings Unification & Hotkeys Removal

- [X] T005 Delete `apps/ios/Spiti/HotkeysSettingsView.swift` and update comments in `apps/ios/Spiti/HotkeyCapture.swift`
- [X] T006 Merge `AppearanceSettingsView`, `EditorSettingsView`, and Mac `Navigation Modifiers` into unified `EditorSettingsView` and remove `.appearance` and `.hotkeys` destinations in `apps/ios/Spiti/SettingsView.swift`
- [X] T007 Regenerate `apps/ios/Spiti.xcodeproj` via `xcodegen generate --spec apps/ios/project.yml`

## Phase 3: Omnibar Reset & Preset Actions

- [X] T008 Register `CommandID.resetAllHotkeys` in `WorkspaceViews.swift` with native confirmation alert calling `KeymapStore.shared.resetAll()`
- [X] T009 Add `Rename Command…` (native `.alert` with `TextField`) and `Delete Command` context menu actions for `.launcherPreset` items in `apps/ios/Spiti/LauncherView.swift` and key `CommandsVersion` on `presets`

## Phase 4: Tests, Docs & Verification

- [X] T010 Update `apps/ios/SpitiTests/KeymapStoreTests.swift` (replace `HotkeysSettingsView` test with unified `EditorSettingsView` hierarchy test; add unit tests for `CanonicalLogicalPath.isEqualOrDescendant(of:)`, `prunePathOverrides`, `rekeyPathOverrides`, and `CommandID.resetAllHotkeys`)
- [X] T011 Update `apps/ios/DESIGN.md` and `.agents/skills/verify-spiti/features/command-palette.md` (and `SKILL.md` / `README.md` references to `settings-appearance-row`)
- [X] T012 Run `python3 apps/ios/scripts/check-ios-guardrails.py` and targeted `tools/xcode-verify` unit tests (`KeymapStoreTests`, `LauncherTests`)
