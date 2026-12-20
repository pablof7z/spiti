# Feature Specification — Inline Notes Views

**Feature branch** `057-inline-notes-view` · **Updated** 2026-12-20 · **Status** Ready for implementation planning

A household member can put a live, ordered list of matching notes anywhere in a note. Each inline Notes View defines its own filter, sort, and display options in the note’s `spiti-view` fence. The editor stops adding the automatic **Unlinked Pages** section to authored notes.

## User scenarios

### US1 — Insert and edit a local View

A member can run **Insert Inline View…** from the note’s overflow or the Command Palette with the caret between two paragraphs. The same form opens with Notes selected and lets them set a filter, sort, layout, and visible properties. **Insert** places one View at the original caret. Cancel or an invalidated destination leaves the document intact, and Undo removes the insertion as one edit. An unsaved regular note supports the same flow.

The inserted block’s own **⋯ → Edit View…** opens the same form prefilled. Saving updates that block in place. Multiple blocks can use independent settings. The member can also write the fenced definition directly in Markdown.

### US2 — Use paths relative to the containing note

In `/projects/spiti/overview`, filtering under `./work` matches `/projects/spiti/work` and descendants such as `/projects/spiti/work/next`. Siblings such as `/projects/spiti/workshop` stay outside that scope. Moving the host note to `/projects/other/overview` makes that block use `/projects/other/work`. The results, count preview, and open **Full View** reflect the current scope. An invalid relative path shows a recoverable error and preserves the block.

### US3 — Choose what each row shows

In List layout, a member can select note properties for display. With Status, Updated, and Unread selected, a result shows its status pill above its timestamp on the right, with the sidebar-style unread indicator on the left when the current viewer has unread changes. The selected values on the right follow the configured order. Missing values are omitted. Turning an option off hides it, and marking a note read clears the indicator while the block is open. The selection is retained when the member switches between List and Cards.

### US4 — Remove the automatic list

Opening a note with immediate children that it does not link to displays neither the **Unlinked Pages** section nor its automatically generated rows, including in an archived-only or collapsed fixture. A child can be opened through the sidebar, an authored link, or a matching inline View. No one has to insert a View to remove the footer.

## Functional requirements

- **FR-001**: Expose one insert flow through both commands for an editable regular note. Apply the edit to the originating editor at the captured caret, even when two panes have the same note open. Cancel, stale destination, and read-only state leave the note intact.
- **FR-002**: Store each new inline Notes View’s filter, sort, and rendering options locally in its fence. The same block form handles insert and edit. Unrelated edits preserve untouched fences.
- **FR-003**: Resolve explicitly relative path filters in the host’s containing logical directory. Retain relative operands when saving. Preserve the existing absolute and bare path behavior, match boundaries, depth, and negation.
- **FR-004**: Use the same live matching, sort, archive policy, and count in the inline block, its preview, and Full View. Apply the existing inline display limit after evaluation, with **Show N more** and **Show less**. Full View may visibly retain rows marked outside the filter under its existing policy.
- **FR-005**: Render clickable results using the existing Notes List and Cards layouts. Expose a multi-select **Show Properties** section for List rows, using supported workspace properties and read-only indicators. Allow explicitly selecting zero properties. Missing values occupy no metadata slot.
- **FR-006**: Place selected property values in a vertical trailing stack and reuse the sidebar’s leading unread indicator. Show the status pill and archive state as distinct signals.
- **FR-007**: Remove **Unlinked Pages** from authored note editors, including rows and footer-only controls. Preserve authored link lists, normal directory browsing, and independent plugin contributions.
- **FR-008**: Update results when the active query’s inputs change, including local and synced note changes, moves, and scope changes. An open Full View follows its originating block while that block is available. If the origin disappears without a replacement in the editor, close the projection.
- **FR-009**: Retain raw Markdown on recovery. Keep existing inline Todo and Kanban column behavior, and present existing unsupported inline layouts through their Full View fallback. Existing reference-bearing fences continue to resolve through the current View rules.
- **FR-010**: A read-only host still shows results and permits navigation, expansion, and Full View. Hide host block edit actions. Preserve normal local save failure feedback and retry. Support compact width, Dynamic Type, VoiceOver, keyboard navigation, and light and dark appearances.

## Scope and outcomes

The user-facing plan covers iPhone, iPad, and Mac Catalyst. Android inline rendering is tracked separately in its existing parity entry. Definitions travel in the existing note body. Values, current-viewer unread state, and result rows are read locally and stay out of the fence. Existing workspace permissions govern both host edits and actions on result notes.

- Both commands insert one locally defined block at the invoking caret and support one-step Undo.
- A moved host and its Full View show the same correctly scoped and ordered matches. Valid zero results and invalid paths have distinct states.
- All selected, available metadata is shown in the configured order. Marking a note read clears its badge without reopening the host.
- A note with unlinked children shows only authored content and explicit View results in the affected editor area. Ordinary directory navigation still opens the children.
