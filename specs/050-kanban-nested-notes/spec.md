# Feature Specification: Kanban Nested Child Notes

**Feature Branch**: `050-kanban-nested-notes`

**Created**: 2026-12-16

**Status**: Draft

**Input**: User description: "Add a Kanban board configuration option to control how matching child notes appear on the board: Separate (default), Grouped under parent (attach direct matching children as compact rows at the bottom of their parent card, hiding depth 2+, moving together without modifying children's status, capping at 5 rows with a Show N more toggle, and showing a per-column configurable property value on each attached child row), or Hidden (omit matching descendants). Replace explanatory prose in the board settings with an Apple-style text-free wireframe illustration comparing the three modes."

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Choose how nested child notes appear on a Kanban board (Priority: P1)

A household member organizes features as parent notes with child task notes nested underneath them (for example `/path1/feature1` with `/path1/feature1/task1`, `/path1/feature1/task1/subitem1`, and `/path1/feature1/task2`). Today every note that matches the board's filter appears as an independent card across columns. The member opens Kanban board settings, sees an Apple-style visual picker with three text-free miniature board illustrations (`Separate`, `Grouped`, `Hidden`), and switches between them so the board either shows every note separately, hides nested children, or attaches direct matching children to their parent card.

**Why this priority**: Controlling board clutter from nested work items is the core problem this feature solves.

**Independent Test**: Open a Kanban board matching a parent note and nested child notes, switch the board between `Separate`, `Hidden`, and `Grouped`, and verify the visible cards and column counts match each mode and persist across reopen.

**Acceptance Scenarios**:

1. **Given** a board matching `feature1` (status `column1`), `feature1/task1` (status `column1`), `feature1/task1/subitem1` (status `column3`), `feature1/task2` (status `column2`), and `feature1/task3` (no status), **When** the board is set to `Separate` (default), **Then** `feature1`, `task1`, `subitem1`, and `task2` each appear as standalone cards in their respective columns and `task3` does not appear.
2. **Given** the same notes, **When** the board is set to `Hidden`, **Then** only `feature1` appears in `column1` (column count `1`) and `task1`, `subitem1`, `task2`, and `task3` do not appear anywhere on the board.
3. **Given** the same notes, **When** the board is set to `Grouped`, **Then** `feature1` appears in `column1` (column count `1`) with `task1` and `task2` attached as compact rows at the bottom of `feature1`'s card, `subitem1` (depth 2) is hidden, and `task3` (no status) does not appear.
4. **Given** the user opens Kanban board settings, **When** viewing the nested notes option, **Then** three selectable schematic tiles visually depict the difference between `Separate`, `Grouped`, and `Hidden` without relying on explanatory paragraph text.

---

### User Story 2 - Move a grouped parent card without mutating children, and open any child directly (Priority: P1)

When working in `Grouped` mode, the member drags `feature1` (or uses its Move menu) from `column1` to `column3`. The entire grouped card—parent and attached children—moves to `column3`, updating only `feature1`'s properties while leaving `task1` and `task2`'s own properties untouched. Tapping `feature1` opens `feature1`; tapping `task1` opens `task1`.

**Why this priority**: Moving a feature across stages without corrupting individual task statuses is essential to using Spiti+ as a hierarchical work tracker.

**Independent Test**: In `Grouped` mode, move `feature1` to `column3`, verify `feature1`'s status changed to `column3`, verify `task1` and `task2` still have `column1` and `column2` in their notes, verify both children still appear under `feature1` in `column3`, and tap a child row to confirm it opens that child note.

**Acceptance Scenarios**:

1. **Given** `feature1` in `column1` with attached children `task1` (`status: column1`) and `task2` (`status: column2`), **When** the user moves `feature1` to `column3`, **Then** `feature1` moves to `column3` with `task1` and `task2` still attached underneath it, `feature1`'s frontmatter updates to `column3`, and `task1` and `task2`'s frontmatter remain unchanged.
2. **Given** a grouped card in any column, **When** the user taps a child row, **Then** that child note opens directly.
3. **Given** a grouped parent card with more than 5 direct matching children, **When** the board renders, **Then** the card shows the first 5 child rows and a compact `Show N more` control that expands the remaining children inline on tap.

---

### User Story 3 - Show a per-column configurable property value on attached child rows (Priority: P2)

Because attached child tasks can be in different states from their parent feature (for example `task1` in `column1` and `task2` in `column2` under a parent in `column1`), the member configures each column's settings to pick which frontmatter property value (such as `status`, `phase`, or `assigned_to`) is displayed on attached child rows inside that column.

**Why this priority**: Lets each workflow stage surface the exact child signal that matters in that column (such as `status` in Planning, `phase` in In Progress, or `assigned_to` in Review).

**Independent Test**: Configure `column1` to display `status` on child rows and `column3` to display `phase` on child rows; verify `task1` and `task2` show their `status` values while `feature1` is in `column1` and switch to showing their `phase` values once `feature1` moves to `column3`.

**Acceptance Scenarios**:

1. **Given** `column1` is configured to display the `status` property on child rows, **When** `feature1` is in `column1` with `task1` (`status: column1`) and `task2` (`status: column2`), **Then** `task1`'s row displays `column1` and `task2`'s row displays `column2`.
2. **Given** a column is configured to display `assigned_to`, **When** an attached child is assigned to a household member, **Then** the child row displays the member's human-readable name rather than a raw member identifier.
3. **Given** a column is configured with a property that a particular child does not have (or the column has no child property configured), **When** the card renders, **Then** that child row shows its title cleanly with no empty badge.

---

### Edge Cases

- **Workspace root `README.md`**: Even if root `README.md` matches the board's filter, it must never act as a parent container that swallows the rest of the board.
- **Both `foo.md` and `foo/README.md` match**: `foo/README.md` deterministically owns the `foo/` subtree so no cycle or ambiguity occurs.
- **Intermediate folder has no matching note**: For `projects/spiti/features/import/README.md` where `projects/spiti/README.md` has no `status`, `import` has no matching ancestor and appears as a top-level card; its own matching children attach to `import`.
- **Parent matches view filter but lands in no column (no fallback column)**: An invisible parent that does not appear on the board must not swallow visible children; folding operates only over notes that land in a board column.
- **Board search narrows to a child**: When live search matches `task2` but not `feature1`, `feature1` is excluded by the search, so `task2` promotes to a standalone card in `column2` for that search.
- **Legacy saved views**: Existing Kanban views without `childNotes` or `childPropertyKey` continue to behave identically (`Separate` mode, no child property shown).
- **Unread indicators**: A Saved View's unread indicator still detects unread changes on attached child notes in `Grouped` mode.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: Kanban board configuration MUST support a single nested-notes display mode with three values: `Separate` (default), `Grouped`, and `Hidden`.
- **FR-002**: In `Separate` mode, every matching note that lands in a board column MUST appear as its own card (preserving existing behavior).
- **FR-003**: In `Hidden` mode, any matching note that has a matching ancestor landing on the board MUST be omitted so only top-level matching cards appear.
- **FR-004**: In `Grouped` mode, direct matching children (depth 1 in the matched hierarchy) MUST attach to the bottom of their nearest matching ancestor card, and depth 2 or deeper descendants MUST be hidden.
- **FR-005**: Parent-child matching MUST recognize both `foo.md` and `foo/README.md` as owning descendants under `foo/`, while excluding workspace root `README.md` from acting as a container.
- **FR-006**: Hierarchy folding MUST operate only on notes that match the board's active filters (including live search) and land in a visible column (or fallback column). Notes that do not match the board filter MUST NOT be pulled onto cards.
- **FR-007**: Column card counts MUST count top-level cards in each column, not attached child rows.
- **FR-008**: Moving a grouped card to another column (via drag-and-drop or the Move menu) MUST update only the parent note's properties and MUST NOT modify any attached child note.
- **FR-009**: Tapping an attached child row MUST open that child note directly.
- **FR-010**: Attached child rows on a grouped card MUST display up to 5 children by default and provide an inline `Show N more` toggle when more than 5 children are attached.
- **FR-011**: Each Kanban column (including fallback columns) MUST support an optional `childPropertyKey` setting specifying which frontmatter property value to display on attached child rows inside that column.
- **FR-012**: When `childPropertyKey` targets an assignee property (`assigned_to`), the displayed value MUST resolve household member identifiers to human-readable member names.
- **FR-013**: Kanban board settings MUST present the three nested-notes modes using a visual, text-free wireframe illustration per option (Apple Settings style) rather than explanatory footer prose, with full accessibility labels.
- **FR-014**: Both `childNotes` and per-column `childPropertyKey` MUST persist in Saved View configuration (personal and shared views) and round-trip cleanly without breaking older views.

### Key Entities

- **Kanban Board Configuration**: Holds the board's ordered columns and its `childNotes` mode (`separate`, `grouped`, or `hidden`).
- **Kanban Column**: Holds column identity, title, color, fold default, fallback flag, matching rules, and optional `childPropertyKey`.
- **Kanban Card Item**: Represents one top-level card in a column bucket, pairing the parent note summary with its ordered direct attached child items (empty outside `grouped` mode).
- **Kanban Child Card Item**: Represents one compact attached row under a parent card, pairing the child note summary with the formatted value of the parent column's configured `childPropertyKey` (if present).

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Switching a board with hierarchical notes between `Separate`, `Grouped`, and `Hidden` updates the visible card hierarchy and column counts accurately with zero data loss and persists across app relaunch.
- **SC-002**: Moving a grouped parent card across columns mutates 1 note (the parent) and leaves 100% of attached child notes unmodified.
- **SC-003**: Users can distinguish all three nested-notes modes in board settings from the miniature wireframe illustrations in both light and dark appearances without reading explanatory paragraphs.
- **SC-004**: All automated unit, UI hierarchy, and guardrail checks pass on both compact (iPhone) and regular-width (Mac/iPad) Kanban layouts.

## Assumptions

- Both iPhone compact Kanban sections and Mac/iPad wide Kanban columns render grouped cards and per-column child property values identically.
- Attached child rows preserve the board's configured sort order (`view.sort`).
- Attached child rows are tap-to-open and are not independently draggable inside a parent card.
