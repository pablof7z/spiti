# Contract — Inline Notes View

## Markdown authored in the note

A local block in `/projects/spiti/overview` can display Notes under `/projects/spiti/work`, most recently updated first:

````markdown
```spiti-view
{
  "viewAs": "notes",
  "where": ["path", "under", "./work"],
  "sort": "-updatedAt",
  "notesLayout": "list",
  "rowProperties": ["status", "updated_at", "unread"]
}
```
````

The example shows the existing filter and sort syntax with the proposed `rowProperties` field. The path operand stays `./work` in the note. Absolute paths and existing bare operands retain their meaning. Relative paths bind to the containing logical directory. The path and its descendants match at component boundaries, subject to the existing filter operators and optional depth. A bad relative operand or unavailable host produces a recoverable error with the raw fence preserved.

Selected available properties stack on the trailing side of Notes List rows in configured order. Unread uses the selected leading badge. A missing field or disabled indicator contributes no selected metadata. Omitting `rowProperties` uses normal row defaults. An explicit `[]` removes the selected metadata stack and unread indicator. Existing archive state remains distinct. The data model defines field identity and custom key syntax.

## Authoring and navigation

| Action | Contract |
| --- | --- |
| **Insert Inline View…** | Available from the editable note’s overflow and Command Palette. Both open the same form for the original editor. **Insert** creates one fenced block at the invoking caret. Cancel or an invalidated destination creates no edit. Undo removes one insertion. |
| **Edit View…** | Available from the block’s own options menu on an editable host. Prefill the same form with the local definition. Save updates only that block as one edit. |
| Filter, sort, and layout | Form edits the authored query. Preview uses the current host scope. Notes List and Cards use the same ordered matches and count. |
| **Show Properties** | Independent selections control List row properties. Selection order determines the trailing stack. The setting is retained through a layout change. |
| **Full View** | Opens the same live definition with its current host scope, without the inline display slice. Full View may show retained rows explicitly marked as outside the filter. Result taps use normal workspace navigation. |
| Read-only host | Show results, expansion, Full View, and permitted result actions. Host editing actions are hidden. |
| **Unlinked Pages** | The automatic footer and its generated rows are absent from authored notes. Existing children remain reachable through ordinary navigation and explicit matching blocks. |
