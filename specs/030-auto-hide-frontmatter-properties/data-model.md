# Data Model: Group Auto-Hidden Frontmatter Properties

## `PEOPLE_ROOM` (`.household.json`) Loro Document

| Map | Key | Value Format | Default When Absent |
| --- | --- | --- | --- |
| `"group"` | `"identity"` | JSON `Group { id, name }` | Required |
| `"group"` | `"auto_hide_properties"` | JSON `Vec<String>` | `["short-description", "description"]` |
| `"people"` | `<person-uuid>` | JSON `GroupPerson` | Empty map |
| `"peers"` | `<endpoint-id>` | JSON `GroupPeer` | Empty map |
| `"avatars"` | `<person-uuid>` | Binary JPEG bytes | Empty map |

## `PeopleFile` JSON Schema (`.household.json` on `notes-kind2`)

```json
{
  "people": [],
  "peers": [],
  "auto_hide_properties": [
    "short-description",
    "description"
  ]
}
```

- `auto_hide_properties` deserializes with `#[serde(default = "default_auto_hide_properties")]`.
- Validation rules (enforced in `group::normalize_property_keys` and `People::from_file`):
  - Each key is trimmed of leading/trailing whitespace.
  - Each key must satisfy `group::label` (non-empty, ≤ 120 UTF-8 bytes, no control characters, no U+2028/U+2029).
  - Case-insensitive duplicates are collapsed while preserving first-seen order and trimmed casing.

## iOS State Flow

1. `WorkspaceStore` exposes:
   - `static let defaultAutoHidePropertyKeys = ["short-description", "description"]`
   - `@Published private(set) var autoHidePropertyKeys: [String] = WorkspaceStore.defaultAutoHidePropertyKeys`
   - Updated on every `WorkspaceStore.reload()` from `notes.autoHideProperties()`.
2. `WorkspaceSyncCoordinator.setAutoHideProperties(_ keys: [String]) throws`:
   - Calls `store.notes.setAutoHideProperties(keys: keys)`, reloads `store`, and nudges sync (`store.notes.nudgeSync()`).
3. `NotePropertiesView.summaryItems(for:roster:autoHiddenKeys:)`:
   - Computes `hiddenSet = Set(autoHiddenKeys.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })`.
   - Filters `created by`, `assigned to`, `customProperties`, `date`, `due`, and `date-range` against `hiddenSet`.
   - Always includes `Locked by` when `document.isLocked`.
