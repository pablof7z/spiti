# Interface Contracts: Archive Items (Recursive Soft-Hide)

**Feature**: `046-archive-items`  
**Date**: 2026-12-15

## 1. Saved View & CLI Search Query JSON Contract

Applies to both in-app Saved View notes (`type: view`) and `spiti --group <GROUP> search --view <FILE|->`:

### Request Schema Addition

```json
{
  "viewAs": "notes | todos | calendar | contacts | kanban",
  "archived": "exclude | include | only",
  "sort": "recent",
  "where": { "all": [...] }
}
```

- `"archived"` is **optional** and defaults to `"exclude"` when omitted.
- Allowed values:
  - `"exclude"` — omit all directly and inherited archived items (default).
  - `"include"` — evaluate both active and archived items.
  - `"only"` — evaluate only directly or inherited archived items.
- Unknown values for `"archived"` MUST fail canonical query validation with a clear error (`Unknown archived mode '<value>'. Use exclude, include, or only.`).
- **Implicit opt-in for explicit property rule**: If `"archived"` is omitted (`.exclude`) AND `"where"` explicitly references `property:archived` (e.g. `["property:archived", "=", "true"]`), the evaluator treats effective archive visibility as `.include` so explicit property queries still match archived notes.

### CLI Search Response Contract (`spiti-search-engine`)

- `Entry` JSON object adds `"isArchived": true | false` (and `title` reflects `displayTitle` when archived, or carries `isArchived` alongside `title` — `title` uses `displayTitle` so CLI consumers see `(Archived)` consistently, plus `isArchived: Bool` for structured scripts).
- `TodoPage` and `CalendarMatch` items from archived notes are excluded when `archived == .exclude`, included when `.include`, and exclusively returned when `.only`.

## 2. Markdown Frontmatter Contract

```yaml
---
archived: true
---
```

- Plain YAML scalar boolean in note frontmatter.
- Removing `archived: true` (or setting `archived: false`) restores active status if no ancestor is archived.
- Root `README.md` ignores `archived: true`.

## 3. UI Interaction Contracts (`apps/ios/Spiti/`)

| Surface | Trigger / Control | Behavior |
| --- | --- | --- |
| Read-View Link List (`MarkdownReadView` / `NativeMarkdownLinkListView`) | Trailing swipe (`UISwipeActionsConfiguration`) on a workspace link row | Presents `Remove` (destructive, edits parent bullet) and `Archive` (`UIContextualAction`, `archivebox`, marks target note `archived: true` without touching parent Markdown). `Archive` is omitted for external URLs, root `README.md`, and locked targets. Archived targets are hidden in default read view. |
| Note Actions Menu (`WorkspaceViews` `note-actions` `Menu`) | Tap `...` → `Archive` / `Unarchive` | Toggles `archived: true` on non-root, unlocked saved notes. For ancestor-archived notes that are not directly archived, shows `Open Archived Parent` instead of `Archive`. |
| Archived Note View (`WorkspaceViews`) | Viewing any effectively archived note | Title displays `<Title> (Archived)`. Shows compact native status row with `Unarchive` button (if directly archived) or `Open <Ancestor>` button (if inherited-archived). |
| Search & Saved View Filter (`SearchView` / `SavedViewFilterEditor`) | Native `Picker` for `Archived` (`Exclude` / `Include` / `Only`) inside Filter editor | Updates query live; non-default selection activates Search results, appears in `englishSummary` and removable filter pills, and persists when saving a Saved View. |
| Note Properties (`NotePropertiesView`) | Native `Toggle` for `Archived` when present/editing | Reads/writes `archived: true` via `NotePropertiesView.Change.setArchived(Bool)` (disabled/omitted on root `README.md`). |
| Tabs, Lists, Cards, Kanban, Todos, Calendar, Contacts | Displaying any archived item | Always renders `displayTitle` (`<Title> (Archived)`). |
