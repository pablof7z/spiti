# Data Model: Layered Appearance Settings

**Feature**: `031-layered-appearance-settings`  
**Date**: 2026-12-13

## Core Value Types

### `FontSetting`

Represents the configured font choice at any layer.

| Case | Wire / JSON Value | Display Label | Behavior |
| --- | --- | --- | --- |
| `.default` | `"default"` | `System Default` | At app level: unset (allows shared `/` to apply). At path level: explicit override to OS default font. |
| `.serif` | `"serif"` | `Serif` | System serif font design (`UIFontDescriptor.SystemDesign.serif`). |
| `.mono` | `"mono"` | `Monospace` | System monospaced font design (`UIFontDescriptor.SystemDesign.monospaced`). |
| `.custom(String)` | `"<Family Name>"` (e.g. `"PT Mono"`) | `<Family Name>` | Installed font family resolved via `UIFontDescriptor` + `UIFontMetrics`, with safe fallback if missing on device. |

**Validation rules**:
- Non-empty after trimming whitespace; max 128 UTF-8 bytes; no control characters.
- Case-insensitive parsing for reserved preset tokens `"default"`, `"serif"`, `"mono"`.

---

### `SettingsNode` (Extensible per-scope JSON object)

Generic container for all cascading workspace settings stored at a single path (`"/"`, `"/engineering"`, etc.) or at app level. Group-wide defaults simply live at `"/"`.

```json
{
  "appearance": {
    "font": "mono"
  },
  "auto_hide_properties": ["short-description", "description"]
}
```

| Field | Type | Required | Notes |
| --- | --- | --- | --- |
| `appearance` | `AppearanceNode?` | No | Omitted when all appearance keys are nil/pruned. |
| `appearance.font` | `FontSetting?` | No | Omitted when unset or pruned. |
| `auto_hide_properties` | `[String]?` | No | Optional per-path override of auto-hidden frontmatter property keys (e.g., `"/"` defaults to `["short-description", "description"]`; `"/engineering"` can set `[]`). Falls back to legacy top-level `People.auto_hide_properties` when absent at `"/"`. |
| `children` | `[String: SettingsNode]?` | No | Optional map keyed by child page stem (e.g., `"athens"` inside `/trips/.settings.json`) whose settings apply to both `<dir>/<stem>.md` and `<dir>/<stem>/*` (e.g., `/trips/athens.md` and `/trips/athens/partenon.md`) without creating an empty `<dir>/<stem>/` directory on disk. |
| `members` *(reserved)* | `[String]?` | No | Reserved for future path-scoped ACL/visibility work; not enforced in `031`, preserved verbatim as an unknown key if present. |
| *(unknown keys)* | `[String: JSONValue]` | No | Preserved verbatim on read/modify/write for forward compatibility. |

**Pruning invariant**:
- If `appearance` has no remaining keys, remove `"appearance"` from the node.
- If a `SettingsNode` has no remaining keys (neither known nor unknown), remove the path key from its parent map.

---

### `NormalizedSettingsPath`

Canonical scope path key for resolution and personal overrides:

| Input Note / Folder Path | Stored Shared File & Slot | Resolution Ancestor Chain (shallowest → deepest) |
| --- | --- | --- |
| `README.md` or `""` or `"/"` | `/.settings.json` (root) | `["/"]` |
| `trips/README.md` or `"trips"` | `/trips/.settings.json` (root) | `["/", "/trips"]` |
| `trips/athens.md` | `/trips/.settings.json` → `children["athens"]` | `["/", "/trips", "/trips/athens"]` |
| `trips/athens/partenon.md` | `/trips/athens/.settings.json` → `children["partenon"]` | `["/", "/trips", "/trips/athens", "/trips/athens/partenon"]` |

At any depth `/a/b`, shared resolution checks both `/a/.settings.json` → `children["b"]` and `/a/b/.settings.json` (root), with `/a/b/.settings.json` taking precedence if both exist. Personal overrides use the same canonical scope path (`"/trips/athens"`).

**Validation rules**:
- Must start with `"/"`.
- No trailing `"/"` except for root `"/"`.
- No empty segments (`"//"`), `"."`, `".."`, control characters, or NUL bytes.
- Max 1024 UTF-8 bytes, NFC normalized.

---

## Persistence Entities

### 1. Shared Group Path Settings (`notes-peer` / `SETTINGS_ROOM` + per-directory `.settings.json`)

Each configured directory has its own Loro CRDT room (`settings/<uuid>`) tracked by `SETTINGS_ROOM` (`"settings"`), mirroring `CATALOG_ROOM` + `note/<uuid>` and `ASSETS_ROOM` + `asset/<uuid>`:

- **`SettingsPath`**: Validated relative file path inside the workspace:
  - Scope `"/"` ↔ `".settings.json"`
  - Scope `"/path1"` ↔ `"path1/.settings.json"`
  - Scope `"/path1/path2"` ↔ `"path1/path2/.settings.json"`
  - All directory segments before `.settings.json` MUST satisfy `validate_portable_path` (non-empty, non-dot, NFC, no control/reserved characters).
- **`SettingsCatalog` (`SETTINGS_ROOM`)**:
  - `paths`: `LoroMap` mapping `Uuid` → `SettingsPath`
  - `tombstones`: `LoroMap` mapping `Uuid` → `true`
- **Per-path room (`settings/<uuid>`)**:
  - Stores settings keys directly as a **nested `LoroMap`** (`settings` root map → `"appearance"` sub-map → `"font"`, plus top-level keys such as `"auto_hide_properties"` and reserved `"members"`) so disjoint keys merge conflict-free across offline peers.
  - On concurrent offline creation (two active UUIDs for the same `comparison_key()`), keys from the losing UUID's `LoroMap` are merged into the winning (`min(uuid)`) room before tombstoning the losing entry.
- **Disk projection (`folder.rs` / `notes-kind2`)**:
  - Preserves on-disk directory casing (e.g., `Trips/.settings.json`) while matching paths via case-folded NFC `comparison_key()`, avoiding APFS tombstone churn.
  - Projects each live `settings/<uuid>` room to `<workspace_root>/<SettingsPath>` and reconciles external `.settings.json` edits (including via `FolderWatcher` in `NotesFolder.swift`) back into its `LoroMap`.
- **Deletion / Pruning**:
  - Updating a path with `None` or an empty JSON object (`{}`) tombstones the `SettingsCatalog` entry for that path and deletes its `.settings.json` file on disk.

### 2. Local Personal Settings (`LocalSettingsStore` / `local-settings.json`)

Stored locally in `storageDirectory/local-settings.json`:

```json
{
  "schemaVersion": 1,
  "app": {
    "appearance": {
      "font": "PT Mono"
    }
  },
  "groupPaths": {
    "550E8400-E29B-41D4-A716-446655440000": {
      "/path1/path2": {
        "appearance": {
          "font": "serif"
        }
      }
    }
  }
}
```

| Field | Type | Notes |
| --- | --- | --- |
| `schemaVersion` | `Int` | Currently `1`. |
| `app` | `SettingsNode` | App-level personal settings (`font = .default` is omitted). |
| `groupPaths` | `[String: [String: SettingsNode]]` | Outer key: `groupID.uuidString` (or `"local"` for unlinked Mac folder). Inner key: `NormalizedSettingsPath`. |

---

## Resolution Output

### `ResolvedFont`

Returned by the resolution engine for UI rendering and provenance display.

| Field | Type | Description |
| --- | --- | --- |
| `value` | `FontSetting` | Effective font to render. |
| `source` | `FontSettingSource` | Where `value` came from: `.systemDefault`, `.sharedPath(String)`, `.appPersonal`, `.personalPath(String)`. |
| `inheritedForPersonal` | `FontSetting` | What this path would resolve to if the personal override at *this exact path* were removed (used for personal auto-pruning and UI hints). |
| `inheritedForShared` | `FontSetting` | What this path would resolve to in the *shared-only* cascade if the shared override at *this exact path* were removed (used for shared auto-pruning and UI hints). |
| `explicitPersonal` | `FontSetting?` | Explicit personal override stored at this exact path, if any. |
| `explicitShared` | `FontSetting?` | Explicit shared setting stored at this exact path, if any. |
