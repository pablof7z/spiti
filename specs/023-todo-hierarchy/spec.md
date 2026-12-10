# Todo hierarchy and linked-note previews

A household member opens Todos from its tab, sidebar, or an inline Todo link to review and organize the work in shared Markdown notes.

- **FR-001** Show an edge-to-edge list with a source file separator header for each tree. Show inline children and tasks from a linked checkbox's child note beneath that checkbox. Keep a completed ancestor visible when needed to explain an open descendant.
- **FR-002** Show the count of completed tasks for the current search and filter scope. Count actual tasks once, regardless of nesting or repeated links.
- **FR-003** Drag to reorder Markdown siblings within the same list. Moving a row carries its inline branch. Keep order after reopening the source note. Offer equivalent menu and accessibility actions.
- **FR-004** Swiping a task exposes Remove. Remove the checkbox and its inline branch in the source note, with Undo. Linked files remain accessible. Locked notes and stale actions must preserve the source. Save failures must surface recovery.
- **FR-005** Show the linked note's short Markdown body excerpt below a linked checkbox in both Todos and the regular note editor. Use the same excerpt on both surfaces and update it when its source changes.

## Acceptance

1. A page contains a checkbox linked to a note containing “Thing 1.2”. Todos shows that child below its parent checkbox and only the parent file has a separator header. Completing the parent leaves the open child's ancestry visible and increments the completed count.
2. Drag a task past a sibling, then open its note. The Markdown order matches and the moved item keeps its indented content. A move across a hierarchy boundary leaves both sources intact.
3. Remove a row by swipe and Undo. Its source branch returns. A separate linked record survives removal. A concurrent change makes a stale Undo fail safely. The operation works with data already stored offline.
4. A linked checkbox shows meaningful text from the linked note under its label on both surfaces. A missing or blank linked file adds no excerpt.
