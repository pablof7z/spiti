# Data Model: Live Multi-Root Workspace Layouts

**Feature**: `058-workspace-layouts`  
**Date**: 2026-12-21

## 1. `WorkspaceLayoutID` (Value Type)

Stable opaque identifier for a workspace layout.

- `rawValue: String` — `"default"` for the implicit Default layout, or lowercase UUID string for user-created layouts.
- `static let `default` = WorkspaceLayoutID(rawValue: "default")`
- `var isDefault: Bool` — `rawValue == "default"`
- **Validation**: Non-empty, lowercase ASCII `[a-z0-9-]`, max 64 chars, no `/` or `.` (safe for JSON object keys and `<id>.json` filenames).

## 2. `WorkspaceLayoutDefinition` (Synced CRDT, per person, per group)

Stored in root `.settings.json` under `layouts_by_person[personKey]` as a **JSON object keyed by `id`** (mergeable `LoroMap` per layout, never an LWW array):

```json
{
  "layouts_by_person": {
    "PERSON-UUID": {
      "default": {
        "order": 0,
        "name": "Default",
        "root_paths": [],
        "pinned_paths": ["projects/spiti/README.md"]
      },
      "a3f1-...": {
        "order": 1,
        "name": "Mosaico",
        "icon": "🧩",
        "root_paths": ["/projects/mosaico", "/projects/fava"],
        "pinned_paths": ["projects/mosaico/README.md"]
      }
    }
  }
}
```

| Field | Type | Constraints |
| --- | --- | --- |
| `id` | `WorkspaceLayoutID` | Object key inside `layouts_by_person[personKey]`; `"default"` always exists and cannot be deleted |
| `order` | `UInt32` | Deterministic display order (`0` for `default`) |
| `name` | `String` | Trimmed non-empty display name (1–64 chars); `"Default"` for `default` |
| `icon` | `String?` | Optional emoji or SF Symbol token; `nil` inherits group icon for `default` |
| `rootPaths` | `[String]` | Ordered directory scopes normalized via `SettingsPath::from_scope_path`; always `[]` for `default` (= full `/`); rejects `"/"` on custom roots; deduplicated case-insensitively |
| `pinnedPaths` | `[String]` | Ordered canonical Markdown paths normalized via `WorkspacePath::parse_normalized`; deduplicated case-insensitively |

### State Transitions (Synced, owned by Rust `LocalNotes`)
- **Implicit Default**: Synthesized on read if absent (importing any prior `pinned_by_person[personKey]` pins).
- **Upsert (`upsert_person_layout`)**: Validates ID, normalizes `root_paths` (directory scopes) and `pinned_paths` (note paths), mutates `layouts_by_person[personKey][id]` inside `update_path_settings`, and removes `pinned_by_person[personKey]` on first upgrade.
- **Pin Delta (`set_layout_note_pinned`)**: Mutates only `layouts_by_person[personKey][layout_id].pinned_paths` on the live `LoroMap`.
- **Reconcile (Rust `workspace_ops`)**: `move_note_tree` remaps directory `root_paths` and `.md` `pinned_paths` across all people's `layouts_by_person` entries in `SETTINGS_ROOM`; `delete_notes_with_assets` prunes deleted `.md` paths and emptied directory roots.
- **Delete (`delete_person_layout`)**: Rejects `"default"`; removes `layout_id` key from `layouts_by_person[personKey]`.

## 3. `WorkspaceLayoutSnapshot` (Local, per device, per group, per layout)

Stored atomically at `<rootDirectory>/workspace-layouts/<layoutID>.json` (never synced via `notes-peer`).

| Field | Type | Notes |
| --- | --- | --- |
| `version` | `Int` | `2` (`WorkspaceLayoutStore.load()` accepts `1...2`; custom `Decodable` defaults `expandedNodeIDs` to `[]` for v1 files) |
| `activeTabID` | `UUID` | Active tab in this layout |
| `tabs` | `[PersistedWorkspaceTab]` | Existing recursive `PersistedSplitNode` trees (notes, views, web, plugin/terminal panes) |
| `expandedNodeIDs` | `[String]` | Persisted sidebar disclosure state owned by `WorkspaceLayoutController` |

## 4. `ActiveLayoutRegistry` (Local, per device, per group)

Stored atomically at `<rootDirectory>/workspace-layouts/active.json` (never synced).

| Field | Type | Notes |
| --- | --- | --- |
| `lastActiveLayoutID` | `WorkspaceLayoutID` | Restored on app relaunch for the primary main window of this group |

## 5. `WorkspaceLayoutScope` (Derived Pure Value Type)

Single shared boundary for multi-root containment, out-of-scope checks, and search boosting.

- `layoutID: WorkspaceLayoutID`
- `rootPaths: [String]` (canonical directory scopes)
- `var isFullVault: Bool` (`rootPaths.isEmpty`)
- `func contains(path: String, in catalog: LogicalPathCatalog) -> Bool`
- `func suggestedRootToAdd(forOutOfScopePath path: String, in catalog: LogicalPathCatalog) -> String`
