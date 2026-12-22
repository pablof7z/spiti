# Research: Omnibar-First Hotkeys & Unified Editor Settings

## Decision 1: Delete `HotkeysSettingsView` and unify `Appearance` + `Editor` + `Navigation Modifiers` into `Settings > Editor`
- **Rationale**: Hotkey assignment already lives inline in `LauncherView` (`⌘⇧K` or context menu). `EditorSettingsView` currently contains a single Mac-only toolbar picker while `AppearanceSettingsView` holds typography and path overrides. Merging them into one `EditorSettingsView` eliminates two redundant top-level Settings rows while keeping Mac `Navigation Modifiers` (click/Return disposition modifiers, which are not omnibar commands) in a natural home.
- **Alternatives considered**: Keeping `Appearance` and `Editor` separate on Mac; rejected because `Editor` would remain a 2-section stub and Pablo explicitly requested merging Appearance, Editor, and Navigation Modifiers into `Settings > Editor`.

## Decision 2: Lifecycle-driven keybinding pruning and re-keying in `WorkspaceStore` → `KeymapStore`
- **Rationale**: `KeymapStore` is app-global across workspaces/groups. Pruning bindings based on "not present in currently loaded workspace" would destroy bindings for other groups on group switch. Calling `KeymapStore.prunePathOverrides(for:)` and `KeymapStore.rekeyPathOverrides(mapping:)` directly from `WorkspaceStore`'s delete, archive, move, and layout-delete mutations guarantees immediate release/update without false positives across groups.
- **Alternatives considered**: Passive pruning during catalog refresh; rejected because it cannot distinguish deleted items from items in inactive groups.

## Decision 3: Omnibar-native recovery (`Reset All Hotkeys`) and preset management
- **Rationale**: Exposing `Reset All Hotkeys` as a global command with a native confirmation alert and adding `Rename Command…` / `Delete Command` to `LauncherRowView`'s context menu for `.launcherPreset` items eliminates the last two features that previously required `HotkeysSettingsView`.
- **Alternatives considered**: Keeping a hidden Settings sheet for presets; rejected as unnecessary duplication.
