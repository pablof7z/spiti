# Inlined Todo Views

Notes can embed live, interactive Todo Saved Views directly inside Markdown pages via `` ```spiti-view `` fenced blocks (`SegmentedInlineViewSection`). Embedded views evaluate through `WorkspaceStore.evaluateSavedView(_:)` and render non-scrolling `.nested`, `.grouped`, and `.list` layouts reusing `TodoSectionHeaderRow` and `ChecklistItemRow`, with bounded item slicing (`limit`, default 10), live checkbox toggling, inline expansion (`Show N more` / `Show less`), **Full View** navigation, and a structured `InlineViewBlockEditorSheet`.

## Sub-features

- `inline-view-parse-resolve`: `` ```spiti-view `` blocks parse through `MarkdownBlockRendererRegistry` / `InlineViewBlockParser` and `SegmentedDocumentCodec` (supporting 1-level `extends`, inline `where` queries, `todoLayout`, `sort`, and `limit`; malformed JSON stays editable as prose).
- `inline-todo-live-toggle`: Checking off a todo inside an embedded view updates the source note via `store.editTodoBranch` and keeps the checked item visible in-session with strikethrough even when the view excludes `status != done`.
- `inline-todo-bounded-expand`: Embedded views cap visible items to `limit` and expand/collapse inline via `Show N more` / `Show less`.
- `inline-todo-open-full-view`: **Full View** navigates directly to the base Saved View note when extending without overrides, or presents `InlineSavedViewSheet` (`SavedViewResultsView`) for standalone or overridden inline queries.
- `inline-todo-editor-insert`: `InlineViewBlockEditorSheet` lets users insert (`...` → `Insert Todo View…`) or edit (`•••` → `Edit View…`) an inline view without hand-writing JSON.

## How to get to it (user POV)

- Open any unlocked note containing a `` ```spiti-view `` fenced block (for example `README.md` in the `inlined-views-showcase` scenario), or tap `...` → **Insert Todo View…** to insert one into any note.
- Tap checkboxes directly inside the embedded card to complete/reopen todos, tap **Show N more** to expand beyond `limit`, tap **Full View ↗** to open the full Saved View, or tap `•••` on the card to switch layouts or open **Edit View…**.

## Driving it with verify-spiti.sh

Preconditions: Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh doctor` and confirm exit `0`.

- **Parser, resolver, codec round-trip, slicing, and session mutations (unit suite):** Run `xcodebuild test -project apps/ios/Spiti.xcodeproj -scheme Spiti -configuration Debug -derivedDataPath /tmp/verify-spiti-dd -destination "platform=macOS,variant=Mac Catalyst" -only-testing:SpitiTests/InlineViewBlockTests`. Observe all `InlineViewBlockTests` cases pass.
- **End-to-end iOS Simulator UI flow (Light, Dark, Accessibility XXXL, and iPad):** Run `xcodebuild test -project apps/ios/Spiti.xcodeproj -scheme SpitiUIReview -configuration Debug -derivedDataPath /tmp/verify-spiti-dd -destination "platform=iOS Simulator,id=<SIM_ID>" -only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testInlinedTodoViewsShowcase`. Observe embedded `.nested` and `.list` Todo views render, `Show 2 more` expands to `Show less`, live checkbox toggling updates the open count while retaining the checked row (`Reopen ...`), and **Full View** navigates to the full `Todos` Saved View.

## Gotchas

- Never place a SwiftUI `List` inside `SegmentedInlineViewSection` — it lives inside `SegmentedNoteEditor`'s `ScrollView` and would collapse.
- Key `SegmentedInlineViewSection` reactivity on `store.todosRevisionTick` and `store.pinnedViewSummariesTick` (not raw `store.revisionTick`) so typing prose in the host note never re-evaluates the embedded Todo view.
- Always union `sessionCompletedIDs` into `allowedItemIDs` before calling `store.index.todoOutline(...)` so a newly checked todo stays visible with strikethrough instead of disappearing immediately when the view filters `status != done`.
