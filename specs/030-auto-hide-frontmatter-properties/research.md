# Research: Group Auto-Hidden Frontmatter Properties

## Decision 1: Storage location inside `PEOPLE_ROOM` (`.household.json`)
- **Decision**: Store `auto_hide_properties` as a JSON-serialized `Vec<String>` under the existing `GROUP` Loro map at key `"auto_hide_properties"`, and project it in `PeopleFile` as `"auto_hide_properties"`.
- **Rationale**: `People::load` already reads `GROUP / IDENTITY` from the `GROUP` map and ignores unknown keys in that map, making this 100% backward-compatible with older peers. `PeopleFile` uses `#[serde(default = "default_auto_hide_properties")]` so pre-existing `.household.json` files on `notes-kind2` deserialize seamlessly with `["short-description", "description"]` without triggering `"folder already has a different .household.json"`.
- **Alternatives considered**: Creating a separate Loro room for group settings (rejected: adds sync negotiation overhead and fragments `.household.json` ownership).

## Decision 2: Default vs. explicitly empty list
- **Decision**: Distinguish `None` (key absent in Loro map -> returns `["short-description", "description"]`) from `Some(vec![])` (explicitly saved empty list -> returns `[]`). Initialize `["short-description", "description"]` in `group::create`.
- **Rationale**: Existing groups immediately hide `short-description` and `description` without migration, while a household that removes both defaults keeps `[]` across reloads and syncs.
- **Alternatives considered**: Treating `[]` as "use defaults" (rejected: makes it impossible for a user to show `short-description` and `description` by removing them).

## Decision 3: Filtering scope in the Note Editor
- **Decision**: Filter keys only inside `NotePropertiesView.summaryItems(for:roster:autoHiddenKeys:)` using case-insensitive trimmed matching. Keep `Locked by` always visible when locked, and keep `InlinePropertiesPanel` completely unfiltered.
- **Rationale**: Matches Pablo's request ("not shown by default on the preview; they do become visible when the properties editor is open") and preserves Spec 027's lock indicator. When all properties on a note are hidden, `summaryText.isEmpty` naturally hides `InlinePropertiesSummaryBar` with zero extra chrome; focusing the title in edit mode still opens `InlinePropertiesPanel`.
- **Alternatives considered**: Hiding keys in `NoteDocument.customProperties` (rejected: would also hide them from the open Properties editor and workspace index).

## Decision 4: Native Settings UX (`Settings > Groups > [Group] > Properties > Auto-hide`)
- **Decision**: Add a `Properties` `NavigationLink` inside `GroupSettingsView` (right below `Members`) pushing `GroupPropertiesSettingsView` with an `Auto-hide` section. Each existing key has a trailing `-` (`minus.circle.fill`) remove button plus swipe-to-delete (`.onDelete`); the bottom row provides an inline `Property name` text field with a trailing `+` (`plus.circle.fill`) button and Return-key submission. Include an optional `"In This Workspace"` quick-add section when workspace notes contain property keys not yet hidden.
- **Rationale**: Works natively with both touch (iOS) and pointer/keyboard (Mac Catalyst) without relying on swipe-only deletion or custom chrome, and keeps `GroupSettingsView` uncluttered.
- **Alternatives considered**: Inlining the list directly inside `GroupSettingsView` (rejected: Pablo specifically requested `Settings > Groups > Properties > Auto-hide [+/-]`).
