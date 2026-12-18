# Data Model: Command Registry, Open Keymap & Parameterized Launcher Meta-Commands

## Entities

### 1. `CanonicalLogicalPath`
- **Fields:** `rawValue: String`
- **Invariants:** Trimmed, leading `/`, lowercased; never strips `.md` (delegates normalization to `WorkspacePath` / `LayeredSettingsResolver`). Custom single-value `Codable` routes `init(from:)` through `init(_:)`. Display casing and storage paths are resolved via `LogicalPathCatalog`.
- **Replaces:** Raw `String` paths in `LauncherItemKey` and `QuickOpenPathFormatting.normalizedFilterPath(_:)`.

### 2. `CommandID` (Open Namespace Constants)
- **Representation:** `enum CommandID` containing typed `static let` string constants for all built-in global, menu, contextual active-note, and launcher commands (e.g., `"workspace.new-note"`, `"window.new"`, `"location.focus"`, `"calendar.today"`, `"launcher.open"`, `"launcher.toggle-pin"`, `"launcher.record-hotkey"`, `"launcher.save-preset"`).
- **Plugin IDs:** `"plugin.<pluginID>.<commandID>"` constructed deterministically by `SpitiPluginHost`.

### 3. `CommandTarget`
```swift
enum CommandTarget: Codable, Hashable, Sendable {
    case command(id: String)
    case path(CanonicalLogicalPath)
    case scopedCommand(commandID: String, scopePath: CanonicalLogicalPath)
    case quickAction(definedAtScopePath: CanonicalLogicalPath, actionID: String, anchorScopePath: CanonicalLogicalPath)
    case launcherPreset(id: UUID)
}
```
- **Relationships:** Key type for `KeymapStore.overrides`, `LauncherPinStore`, `LauncherHistoryStore`, `LauncherCommandDescriptor.target`, and `LauncherCommandPrompt.target`.

### 4. `LauncherPresetSpec` & `LauncherPreset`
- **`LauncherPresetSpec` (Persistent, `Codable`):**
  - `tab: LauncherTab` (default `.recent`)
  - `scopePath: CanonicalLogicalPath?` (default `nil`)
  - `query: String` (default `""`)
- **`LauncherPreset` (Persistent, `Codable`, `Identifiable`):**
  - `id: UUID`
  - `title: String` (non-empty trimmed)
  - `spec: LauncherPresetSpec`
- **Lifecycle:** Atomically owned by `KeymapStore`. Deleting a preset removes both the `LauncherPreset` and any `overrides[.launcherPreset(id:)]` entry in one transaction.

### 5. `LauncherPresentationState` & `LauncherCommandPrompt` (Ephemeral Runtime)
- **`LauncherQuerySelection`:** `.end` | `.selectAll`
- **`LauncherCommandPrompt`:** `target: CommandTarget`, `title: String`, `verb: String`
- **`LauncherPresentationState`:**
  - `spec: LauncherPresetSpec`
  - `querySelection: LauncherQuerySelection` (default `.end`)
  - `selectionToken: UUID` (one-shot trigger; regenerated on preset/prompt launch so typing never re-selects)
  - `commandPrompt: LauncherCommandPrompt?` (when non-nil, Return dispatches `prompt.target` with `input: spec.query` instead of `"Create note"`)

### 6. `KeymapStore` Persistence (`spiti.keymap.v2`)
- **Fields persisted in `UserDefaults`:**
  - `overrides: [CommandTarget: KeymapOverride]` where `KeymapOverride` stores `.custom(binding: HotkeyBinding, lastKnownTitle: String?)` or `.unbound`.
  - `presets: [LauncherPreset]`
- **Built-in registry metadata (`BuiltInCommandDefinition`):**
  - `id: String`, `title: String`, `subtitle: String?`, `category: HotkeyCategory`, `scope: KeymapScope` (`.global` | `.launcher`), `host: ShortcutHost` (`.menuBar` | `.viewLocal` | `.launcher` | `.dynamicShortcutsMenu`), `isMacOnly: Bool`, `defaultBinding(isMac: Bool) -> HotkeyBinding?`.
- **Conflict resolution:** Single `conflictingTarget(for: HotkeyBinding, in: KeymapScope, excluding: CommandTarget) -> CommandTarget?` checking built-in defaults (post-override), custom bindings, and `LauncherReservedKeys(isMac:)` in `.launcher` scope.

### 7. `CommandMenuCapabilities` & `CommandDispatchResult`
- **`CommandMenuCapabilities: Equatable`:** `canGoBack`, `canGoForward`, `hasNewTab`, `hasNewBrowserTab`, `hasSplitVertically`, `hasSplitHorizontally`, `hasClosePaneOrTab`, `hasFocusPane`, `hasPreviousTab`, `hasNextTab`, `hasSelectTabAtIndex`, `hasToggleSidebar`, `hasToggleProperties`, `hasToggleHiddenPaths`, `isShowingHiddenPaths`, `isLauncherOpen`, `hasFocusLocationBar`, `hasNewContact`, `hasNewView`. Published on `WorkspaceCommandRouter` only when changed.
- **`CommandDispatchResult`:** `.executed` | `.unavailable(reason: String)` | `.staleTarget(label: String)`.
