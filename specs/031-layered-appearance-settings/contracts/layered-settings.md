# Contracts: Layered Appearance Settings

**Feature**: `031-layered-appearance-settings`  
**Date**: 2026-12-13

## 1. Rust / UniFFI Contract (`crates/notes-peer`)

### FFI Methods on `LocalNotes` (`crates/notes-peer/src/ffi.rs`)

```rust
#[uniffi::export]
impl LocalNotes {
    /// Returns all shared path settings in the group as a map of
    /// normalized scope path ("/", "/path1", ...) -> JSON object string
    /// (loaded from SETTINGS_ROOM and each live `settings/<uuid>` room).
    /// Returns an empty map when no path settings exist.
    pub fn path_settings(&self) -> Result<HashMap<String, String>, WorkspaceError>;

    /// Sets or removes the shared `.settings.json` object for a single normalized scope path.
    /// Passing `None` or an empty JSON object (`"{}"`) tombstones the path's settings entry
    /// in `SETTINGS_ROOM` (and removes its `.settings.json` on disk).
    /// Rejects invalid paths or non-object JSON.
    pub fn set_path_settings(
        &self,
        path: String,
        settings_json: Option<String>,
    ) -> Result<(), WorkspaceError>;
}
```

### Per-Directory `.settings.json` Projection Contract (`notes-kind2` / `folder.rs`)

Each configured directory projects its own standalone `.settings.json` file:

`/.settings.json`:
```json
{
  "appearance": {
    "font": "mono"
  },
  "auto_hide_properties": ["short-description", "description"]
}
```

`/trips/.settings.json`:
```json
{
  "appearance": {
    "font": "default"
  },
  "children": {
    "athens": {
      "appearance": {
        "font": "serif"
      }
    }
  }
}
```
*(Here `children["athens"]` inside `/trips/.settings.json` applies to both `/trips/athens.md` and `/trips/athens/partenon.md` without creating an empty `/trips/athens/` folder on disk.)*

`/engineering/.settings.json`:
```json
{
  "auto_hide_properties": []
}
```

- Each `.settings.json` file MUST be a JSON object; empty objects are pruned (deleting the file and tombstoning the room).
- Unknown/reserved keys (such as future path-scoped `members` for ACLs inside `/pablos-path/.settings.json`) MUST be preserved verbatim across updates.
- `.settings.json` files are managed exclusively by `SETTINGS_ROOM` and MUST NOT appear in `CATALOG_ROOM` (notes) or `ASSETS_ROOM` (assets).

---

## 2. Swift Resolution & Mutation Contract (`LayeredSettings.swift`)

### Resolution API

```swift
enum SettingsWriteScope: String, CaseIterable, Identifiable {
    case everyoneInGroup   // writes to PEOPLE_ROOM.path_settings via WorkspaceSyncCoordinator
    case onlyForMe         // writes to LocalSettingsStore.groupPaths
}

struct LayeredSettingsResolver {
    static func normalizePath(_ raw: String) -> String
    static func scopePath(forNotePath notePath: String) -> String
    static func ancestors(of normalizedPath: String) -> [String]

    static func resolveFont(
        groupKey: String,
        path: String,
        local: LocalSettingsDocument,
        shared: [String: SettingsNode]
    ) -> ResolvedFont
}
```

### Auto-Pruning Mutation API

```swift
extension LayeredSettingsResolver {
    /// Updates app-level font. Setting `.default` removes `appearance.font` from `local.app`.
    static func setAppFont(_ font: FontSetting, in local: inout LocalSettingsDocument)

    /// Updates personal font for `(groupKey, path)`.
    /// If `font == resolved.inheritedForPersonal`, removes `appearance.font` at `(groupKey, path)`
    /// and prunes empty parent containers instead of writing a redundant key.
    static func setPersonalPathFont(
        _ font: FontSetting,
        groupKey: String,
        path: String,
        local: inout LocalSettingsDocument,
        shared: [String: SettingsNode]
    )

    /// Computes the next `SettingsNode?` to persist for shared `path` in `PEOPLE_ROOM`.
    /// Preserves unknown keys in the existing node.
    /// If `font == resolved.inheritedForShared`, removes `appearance.font` from the node
    /// and returns `nil` when the resulting node is empty (signaling key deletion).
    static func updatedSharedNodeForFont(
        _ font: FontSetting,
        path: String,
        shared: [String: SettingsNode]
    ) -> SettingsNode?
}
```

---

## 3. UI Entry Points & Accessibility Contract

| Surface | Entry Point | Identifier | Behavior |
| --- | --- | --- | --- |
| Settings | `SettingsView` → `Appearance` row | `settings-appearance-row` | Navigates to `AppearanceSettingsView` (app-level font + active overrides overview). |
| App Font Picker | `AppearanceSettingsView` | `appearance-font-picker` | Lists `System Default`, `Serif`, `Monospace`, and installed device fonts (searchable, with live preview). |
| Active Group Root | `SettingsView` → `Groups` → `[Active Group]` → `Appearance` | `group-appearance-row` | Opens `PathAppearanceSheet` targeted at `"/"` (defaulting to `Everyone in Group`). |
| Sidebar Item | Context menu on any note/folder → `Appearance…` | `sidebar-appearance-action` | Opens `PathAppearanceSheet` targeted at `scopePath(forNotePath:)` with `Everyone in Group` / `Only for Me` scope picker. |
| Note Toolbar | `[...]` menu → `Appearance…` | `note-appearance-action` | Opens `PathAppearanceSheet` targeted at the active note's `scopePath(forNotePath:)`. |
| Path Sheet Scope | `PathAppearanceSheet` segmented `Picker` | `path-appearance-scope-picker` | Switches between `Everyone in Group` (disabled when not in a synced group) and `Only for Me`; updates inherited-value hint and current selection immediately. |
