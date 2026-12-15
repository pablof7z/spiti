# Contracts: Fizzy-Style Kanban View (`042-kanban-view`)

## 1. Saved View Persistence Schema (`.settings.json` & `personal-views.json`)

When a `SavedView` uses `"viewAs": "kanban"`, it persists an optional `"kanbanConfig"` object inside the view entry (forward-compatible with existing clients that ignore unknown keys):

```json
{
  "id": "view-spiti-dev",
  "title": "Spiti Dev",
  "viewAs": "kanban",
  "kanbanConfig": {
    "showMaybeColumn": true,
    "columns": [
      {
        "id": "col-pablo",
        "title": "Pablo",
        "color": "blue",
        "startsFolded": false,
        "rules": [
          { "id": "r1", "key": "assigned_to", "target": { "kind": "currentUser" } }
        ]
      },
      {
        "id": "col-research",
        "title": "Research",
        "color": "orange",
        "startsFolded": false,
        "rules": [
          { "id": "r2", "key": "assigned_to", "target": { "kind": "empty" } },
          { "id": "r3", "key": "status", "target": { "kind": "value", "value": "research" } }
        ]
      },
      {
        "id": "col-done",
        "title": "Done",
        "color": "green",
        "startsFolded": true,
        "rules": [
          { "id": "r4", "key": "status", "target": { "kind": "value", "value": "done" } }
        ]
      }
    ]
  }
}
```

- Missing `kanbanConfig` on a `"viewAs": "kanban"` view defaults to `KanbanBoardConfig.fizzyDefaults`.
- Household-shared views sync per-view inside root `.settings.json`; personal views persist in `personal-views.json`.

## 2. Frontmatter Mutation Contract (`WorkspaceStore.applyKanbanMove`)

- **Input**: `(path: String, targetColumn: KanbanColumn, currentMemberDisplayName: String?)`
- **Preconditions**:
  - Target note must exist and `NoteDocument(text).isLocked == false`.
  - Target column must have `rules.isEmpty == false`.
- **Mutation semantics**:
  - Applies **only** the keys listed in `targetColumn.rules`:
    - `.value(v)` → sets frontmatter property `key` to `v` (case-insensitive key reuse if already present).
    - `.empty` → removes frontmatter property `key` (case-insensitive match, including `Assigned to` / `assigned_to` normalization when the rule targets an assignee key).
    - `.currentUser` → sets frontmatter property `key` to `currentMemberDisplayName` (fails cleanly if current member is unresolved).
  - Unmentioned frontmatter keys and the entire Markdown body remain byte-for-byte unchanged.
- **Outcome**:
  - `.moved`
  - `.movedButMatchedEarlierColumn(actualColumnTitle: String)`
  - `.blockedLocked(lockedBy: String?)`
  - `.missingCurrentUser`
  - `.failed(String)`

## 3. UI Interaction Contract

| Surface | Regular Width (Mac / iPad) | Compact Width (iPhone) |
| --- | --- | --- |
| View switcher | Existing native `.toolbar` `Menu` → `View as` → `Kanban` | Existing native `.toolbar` `Menu` → `View as` → `Kanban` |
| Kanban menu options | `Columns…` (opens native `.sheet`), `Show "Maybe?" Column` (native `Toggle`), `Sort` | Same native `.toolbar` `Menu` |
| Board layout | Horizontal `ScrollView` with Fizzy-style folded vertical strips (`Button`) and expanded `SwiftUI.List` columns | Full-width `SwiftUI.List` (`.insetGrouped`) with native collapsible `Section(isExpanded:)` per column |
| Move card | Drag card (`.draggable`) onto any expanded column or folded strip (`.dropDestination`), OR context menu / VoiceOver "Move to…" | Context menu / trailing menu / VoiceOver "Move to…" (omitting read-only `Maybe?`) |
| Open note | Tap card → opens note editor; Back returns to board | Tap card → opens note editor; Back returns to board |
| Locked note / overlap | Native `.alert` on locked move or when first-match-wins keeps card in an earlier column | Same |
