# Contracts: Saved Search Views & Unified Navigation

**Feature**: `034-saved-search-views` | **Date**: 2026-12-13

## 1. Synced Household Storage Contract (`.settings.json` in `SETTINGS_ROOM`)

Root `.settings.json` (read key `"/"` in `WorkspaceStore.sharedPathSettings`, written via `setPathSettings(path: "/", ...)`) preserves existing keys (`appearance`, `children`) and adds `"saved_views"` as a JSON object keyed by view `id` (so Loro's `sync_loro_map` CRDT-merges concurrent offline edits per view rather than LWW-overwriting an array):

```json
{
  "saved_views_seeded": true,
  "saved_views": {
    "default-todos": {
      "id": "default-todos",
      "title": "Todos",
      "icon": "checklist",
      "scope": "household",
      "isPinned": true,
      "filter": {
        "id": "root",
        "match": "all",
        "children": [
          { "rule": { "id": "r1", "field": "type", "op": "equals", "value": { "string": "todo" } } },
          { "rule": { "id": "r2", "field": "status", "op": "notEquals", "value": { "string": "done" } } }
        ]
      },
      "sort": { "field": "updatedAt", "direction": "descending" },
      "viewAs": "todos",
      "todoLayout": "nested",
      "showMatchingCount": true,
      "showUnreadIndicator": false,
      "order": 0
    }
  }
}
```

## 2. Local Personal Views Storage Contract (`<rootDirectory>/personal-views.json`)

```json
{
  "version": 1,
  "views": [
    {
      "id": "...",
      "title": "My Move Tasks",
      "scope": "personal",
      "isPinned": true,
      "filter": { ... },
      "sort": { "field": "due", "direction": "descending" },
      "viewAs": "todos",
      "todoLayout": "nested",
      "showMatchingCount": true,
      "showUnreadIndicator": true,
      "order": 0
    }
  ]
}
```

## 3. Navigation & Sidebar UI Contract

- **Compact iPhone**:
  - Zero bottom tab bar (`TabView` removed).
  - Single root `NavigationStack` starting at `Home` (`/README.md`).
  - Top bar leading: `sidebar.left` button opening `WorkspaceSidebarDrawerOverlay`.
  - Top bar trailing: `magnifyingglass` button (`accessibilityIdentifier("open-search-button")`) pushing/presenting Search in 1 tap.
  - Sidebar drawer sections in order:
    1. Workspace header (tapping navigates to `Home`)
    2. Top items: `Home`, `Agent`
    3. `Views` (pinned household + personal saved views, each with optional trailing count badge and unread dot)
    4. `Pinned` (pinned notes)
    5. `Notes` (indented page tree)
    6. Bottom profile/Settings footer
- **iPad & Mac Catalyst**:
  - `NavigationSplitView` sidebar sections in order:
    1. Top items: `Home` (`⌘1`), `Agent` (`⌘2`), `Search` (`⌘K` / `⇧⌘F`)
    2. `Views` (pinned household + personal saved views, with context menu: Edit View, Rename, Pin/Unpin, Delete)
    3. `Pinned`
    4. `Notes`
  - No hardcoded `Calendar`, `Todos`, or `Contacts` top-level items.

## 4. Progressive Search UI Contract

- **Tier 1 (Default)**: Search field + horizontal quick type pills (`All`, `Notes`, `Todos`, `Calendar`, `Contacts`) + recent `#tag` chips + recent items. Zero operators visible.
- **Tier 2 (Filter Sheet / Bar)**: Native structured pickers (`Status`, `Assigned` multi-select with `Me` and `Unassigned`, `Path` prefix picker, `Dates` presets, `Tags` include/exclude, `Sort`, `View As`, layout picker for Todos/Calendar) + `Save View` action.
- **Tier 3 (Advanced Rules Disclosure)**: Collapsed by default inside the Filter sheet. Expanding reveals recursive `All` / `Any` condition groups, `Add Rule`, `Add Group`, field/operator/value pickers, and relative date offsets (`TODAY +/- N days`).
