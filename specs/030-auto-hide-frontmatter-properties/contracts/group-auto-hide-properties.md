# Contract: Group Auto-Hide Properties API

## Rust (`crates/notes-peer`)

### `group` module
- `pub const DEFAULT_AUTO_HIDE_PROPERTIES: &[&str] = &["short-description", "description"];`
- `pub fn default_auto_hide_properties() -> Vec<String>`
- `pub fn set_auto_hide_properties(store: &mut CheckpointStore, actor: EndpointId, keys: &[String]) -> Result<Vec<String>>`
  - Requires `store.contains(PEOPLE_ROOM)` and `roster.peers.contains_key(&actor)`.
  - Normalizes and validates keys via `label()`.
  - Persists to `GROUP / "auto_hide_properties"` and saves `PEOPLE_ROOM`.

### `GroupMobile`
- `pub fn set_auto_hide_properties(&self, store: &mut CheckpointStore, keys: &[String]) -> Result<Vec<String>>`

### UniFFI (`LocalNotes`)
- `pub fn auto_hide_properties(&self) -> Result<Vec<String>, WorkspaceError>`
  - Returns stored `people.auto_hide_properties` when in a group, or `default_auto_hide_properties()` when unlinked.
- `pub fn set_auto_hide_properties(&self, keys: Vec<String>) -> Result<(), WorkspaceError>`
  - Returns `WorkspaceError::ApprovalRequired` if unlinked or caller endpoint is not in `PEOPLE_ROOM.peers`.
  - Returns `WorkspaceError::Save` on invalid key or storage error.

## iOS / SwiftUI

### `NotePropertiesView`
- `static func summaryItems(for document: NoteDocument, roster: HouseholdRoster?, autoHiddenKeys: [String] = WorkspaceStore.defaultAutoHidePropertyKeys) -> [String]`

### `Settings` Navigation
- `Settings > Groups > [Active Group] > Properties` (`accessibilityIdentifier("group-properties-row")`)
- `GroupPropertiesSettingsView`:
  - Navigation title: `"Properties"`
  - Section header: `"Auto-hide"`
  - Existing key rows: key text + `-` remove button (`accessibilityIdentifier("auto-hide-remove-<key>")`) + `.onDelete`
  - Add row: `TextField("Property name", ...)` (`accessibilityIdentifier("auto-hide-add-field")`) + `+` add button (`accessibilityIdentifier("auto-hide-add-button")`)
