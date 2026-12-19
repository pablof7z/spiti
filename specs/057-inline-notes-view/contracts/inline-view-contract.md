# Contract: Inline Notes View Block & Editor Integration

## 1. Markdown Fenced Block Contract (`spiti-view`)

Inline Notes Views use the existing canonical `spiti-view` JSON block schema (`ViewDocument.BlockPayload`).

### Standalone Inline Notes View Example

````markdown
```spiti-view
{
  "limit": 6,
  "notesLayout": "list",
  "sort": "-updatedAt",
  "title": "Active Kitchen Notes",
  "viewAs": "notes",
  "where": {
    "all": [
      ["path", "under", "projects/kitchen"],
      ["property:status", "is", "in-progress"]
    ]
  }
}
```
````

### Extending an Existing Notes View Example

````markdown
```spiti-view
{
  "extends": "views/active-work",
  "limit": 5,
  "where": ["path", "under", "projects/spiti"]
}
```
````

### Resolution Rules

1. If `extends` is set, resolve 1-level base View via `ViewDocument.resolveBase(...)` (canonical or relative path from `hostPath`). Reject missing bases (`.unresolvedBase`) and 2-level chains (`.chainedExtensionNotAllowed`).
2. Merge base + inline overrides via `ViewDocument.merge(...)`; `where` filters conjoin under `all`.
3. If `extends` is omitted, default `viewAs` to `.notes` unless `todoLayout != nil` (which defaults to `.todos`), and default `notesLayout` to `.list`.
4. Unsupported `viewAs` values (`.calendar`, `.kanban`) render the non-destructive fallback card (`inline-view-unsupported-state`) with copy: `"Inline preview currently supports Notes and Todo views. Open full view to browse <presentation>."`.

## 2. Command & Menu Contract

| Surface | Identifier / Label | Availability | Behavior |
| --- | --- | --- | --- |
| `CommandID.insertInlineView` | `"view.insert-inline"` | An editable regular note in the active editor | Opens `InlineViewBlockEditorSheet(mode: .insert)` and inserts formatted `spiti-view` fence at the current cursor position with undo support |
| Command Palette (`KeymapStore`) | Title: `"Insert Inline View"` | Same as above | Dispatches `CommandID.insertInlineView` to the originating document editor |
| Note `...` Overflow Menu (`PathOverflowMenu`) | Label: `"Insert Inline View…"`, ID: `"note-insert-inline-view"` | Same as above | Opens `InlineViewBlockEditorSheet(mode: .insert)` |
| Inline Block `...` Menu (`SegmentedInlineViewSection`) | `"Edit View…"`, `"Layout"` (`List`/`Cards` for `.notes`; `Nested`/`Grouped`/`List` for `.todos`), `"Remove View"` | `allowsEditing == true` | Updates or removes the inline block in place with Undo |

Both insert entry points present the document editor’s sheet and use its existing caret insertion and Undo. Full View is a separate header action and remains available to read-only hosts for resolved queries. Cancel or an invalidated insertion destination leaves the document intact.

## 3. UI & Accessibility Identifiers Contract

| Element | Accessibility Identifier |
| --- | --- |
| Inline view card container | `segmented-inline-view` |
| Header `Full View` button | `inline-view-open-full-button` |
| Header `...` options menu | `inline-view-menu-button` |
| Notes list container (`SegmentedLinkListSection`) | `inline-view-notes-list` (rows prefixed via `rowAccessibilityIDPrefix: "inline-view-note-row-"`) |
| Notes card grid (`NotesCardGridView`) | `inline-view-notes-cards` |
| Inline empty notes state | `inline-view-empty-state` |
| Expand/collapse overflow button (`Show N more` / `Show less`) | `inline-view-expand-button` |
| Unsupported presentation fallback | `inline-view-unsupported-state` |
| Overflow menu Insert Inline View button | `note-insert-inline-view` |
| Editor sheet Save/Insert button | `inline-view-editor-save-button` |
