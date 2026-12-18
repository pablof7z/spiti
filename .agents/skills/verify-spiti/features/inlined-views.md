# Inlined Todo Views

Notes can embed live, interactive Todo Views directly inside Markdown pages via `` ```spiti-view `` fenced blocks (`SegmentedInlineViewSection`). Embedded views evaluate through `WorkspaceStore.evaluateView(_:)` and render non-scrolling `.nested`, `.grouped`, and `.list` layouts reusing `TodoSectionHeaderRow` and `ChecklistItemRow`, with bounded item slicing (`limit`, default 10), live checkbox toggling, inline expansion (`Show N more` / `Show less`), **Full View** navigation, and a structured `InlineViewBlockEditorSheet`.

## Sub-features

- `inline-view-parse-resolve`: `` ```spiti-view `` blocks parse through `MarkdownBlockRendererRegistry` / `InlineViewBlockParser` and `SegmentedDocumentCodec` (supporting 1-level `extends`, inline `where` queries, `todoLayout`, `sort`, and `limit`; malformed JSON stays editable as prose).
- `inline-todo-live-toggle`: Checking off a todo inside an embedded view updates the source note via `store.editTodoBranch` and keeps the checked item visible in-session with strikethrough even when the view excludes `status != done`.
- `inline-todo-bounded-expand`: Embedded views cap visible items to `limit` and expand/collapse inline via `Show N more` / `Show less`.
- `inline-todo-open-full-view`: **Full View** navigates directly to the base View note when extending without overrides, or presents `InlineViewSheet` (`ViewResultsView`) for standalone or overridden inline queries.
- `inline-todo-editor-edit`: `InlineViewBlockEditorSheet` lets users edit (`•••` → `Edit View…`) an existing inline view block without hand-writing JSON.
- `inline-todo-links`: Checklist rows in notes (`SegmentedChecklistSection`), Todo views (`TodosView`), and embedded Todo views (`SegmentedInlineViewSection`) render inline Markdown links, wikilinks, and bare URLs via `ChecklistRowTextView` / `MarkdownInlineTextView` with soft wrapping and clickable navigation routed through `WorkspaceNavigator.openWorkspaceLink` against each todo's `item.pagePath`, while resolved child-note todos stay plain text with `info.circle` details.

## How to get to it (user POV)

- Open any note containing a `` ```spiti-view `` fenced block (for example `README.md` in the `inlined-views-showcase` scenario), or type a `` ```spiti-view `` fenced JSON block directly in a note.
- Tap checkboxes directly inside the embedded card to complete/reopen todos, tap **Show N more** to expand beyond `limit`, tap **Full View ↗** to open the full View, or tap `•••` on the card to switch layouts or open **Edit View…**.

## Driving it with verify-spiti.sh

Preconditions: Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh doctor` and confirm exit `0`.

- **Parser, resolver, codec round-trip, slicing, and session mutations (unit suite):** Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive inlined-views --platform ios --config Debug` (or `--platform mac --config Debug`). Observe all `InlineViewBlockTests` cases pass (`tests_failed: 0`).
- **End-to-end iOS Simulator UI flow (Light, Dark, Accessibility XXXL, and iPad):** Run `tools/xcode-verify test -project apps/ios/Spiti.xcodeproj -scheme SpitiUIReview -configuration Debug -destination "platform=iOS Simulator,id=<SIM_ID>" -only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testInlinedTodoViewsShowcase`. Observe embedded `.nested` and `.list` Todo views render, `Show 2 more` expands to `Show less`, live checkbox toggling updates the open count while retaining the checked row (`Reopen ...`), and **Full View** navigates to the full `Todos` View.
- **Checklist inline Markdown links (iOS Simulator UI flow):** Run `tools/xcode-verify test -project apps/ios/Spiti.xcodeproj -scheme SpitiUIReview -configuration Debug -destination "platform=iOS Simulator,id=<SIM_ID>" -only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testChecklistInlineLinksRenderWrapAndNavigate`. Observe `checklist-inline-links` hides raw `](...)` syntax, wraps long inline links across lines, dims/strikes completed links, and navigates to the linked note on tap.

## Gotchas

- Never place a SwiftUI `List` inside `SegmentedInlineViewSection` — it lives inside `SegmentedNoteEditor`'s `ScrollView` and would collapse.
- Key `SegmentedInlineViewSection` reactivity on `store.todosRevisionTick` and `store.viewsDefinitionRevisionTick` (not raw `store.revisionTick`) so typing prose in the host note never re-evaluates the embedded Todo view.
- Always union `sessionCompletedIDs` into `allowedItemIDs` before calling `store.index.todoOutline(...)` so a newly checked todo stays visible with strikethrough instead of disappearing immediately when the view filters `status != done`.
