# Feature Specification: Archive Items (Recursive Soft-Hide)

**Feature Branch**: `046-archive-items`

**Created**: 2026-12-15

**Status**: Draft

**Input**: User description: "Archive items non-destructively via `archived: true` in frontmatter, applied recursively to everything under an item's path, skipped by default from listings, search, and filters unless explicitly included, with an Archive swipe action alongside Remove on link list rows, hand-written links left intact in Markdown source, `(Archived)` shown on archived item titles, and ancestor archive always winning over descendants."

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Archive and Unarchive an Item Recursively (Priority: P1)

A household member finishes or pauses a project or note and wants to retire it—along with every note, checklist, task, date, and contact nested beneath it—without deleting its content or moving files on disk. They archive the item (or set `archived: true` in its frontmatter), and the item plus its entire path subtree becomes archived across the shared household workspace. Later, if they need the project active again, they unarchive it and everything under that path returns to its original place with zero broken links.

**Why this priority**: This is the core data and lifecycle model for non-destructive archiving; every other story depends on consistent recursive archive state stored in plain Markdown.

**Independent Test**: Can be fully tested by archiving a parent item that has nested child notes, tasks, and dates, verifying the parent's frontmatter records `archived: true` while child files remain untouched, confirming all descendants are treated as archived, and then unarchiving the parent to verify full restoration.

**Acceptance Scenarios**:

1. **Given** an active note `projects/gym/README.md` with nested child notes (`projects/gym/budget.md`, `projects/gym/equipment/list.md`), **When** a user archives `projects/gym/README.md`, **Then** `archived: true` is saved in `projects/gym/README.md`'s frontmatter, the child files are not modified, and both the parent and all descendants under `projects/gym/` are treated as archived.
2. **Given** an active standalone note `projects/gym.md` with a companion folder `projects/gym/notes.md`, **When** a user archives `projects/gym.md`, **Then** `archived: true` is saved in `projects/gym.md`'s frontmatter and both `projects/gym.md` and `projects/gym/notes.md` are treated as archived.
3. **Given** an archived item `projects/gym/README.md`, **When** a user unarchives it, **Then** `archived: true` is removed from its frontmatter and both the parent and its descendants return to active status.
4. **Given** a household member edits a note's plain Markdown file outside the app to add `archived: true` in YAML frontmatter, **When** the workspace syncs or refreshes, **Then** the app recognizes the item and its nested path subtree as archived.

---

### User Story 2 - Swipe to Archive from Link Lists (Priority: P1)

While browsing a hub note such as `Projects` that contains a hand-written list of links to projects, a household member swipes left on a finished project row (such as `Temporary Training & Gym Space`). Alongside the existing destructive `Remove` action, they see an `Archive` action. Tapping `Archive` retires the linked project and everything under its path without deleting any files and without deleting the hand-written link line from `Projects`. The archived row disappears from the default read view of `Projects`, and reappears automatically if the project is later unarchived.

**Why this priority**: This is the direct workflow trigger for the feature—retiring items from curated link lists as easily as removing them, without data loss.

**Independent Test**: Can be fully tested by swiping left on a linked project row inside a read-view link list, tapping `Archive`, verifying the target note gets `archived: true`, the parent note's Markdown source still contains the original link line, and the row disappears from the parent's read view until unarchived.

**Acceptance Scenarios**:

1. **Given** a note containing a bullet list of links to workspace items, **When** the user swipes left on a workspace link row in read view, **Then** both `Archive` and `Remove` actions are presented.
2. **Given** the user taps `Archive` on a link row pointing to `projects/gym/README.md`, **When** the action completes, **Then** `projects/gym/README.md` is marked `archived: true`, the parent note's Markdown link line is left intact in source, and the row is no longer shown in the default read-view link list.
3. **Given** the user switches the parent note to edit mode after archiving a linked item, **When** viewing the Markdown source, **Then** the original hand-written link line is still present and editable.
4. **Given** a link row points to an external web URL or to the workspace root note, **When** the user swipes left on that row, **Then** `Archive` is not offered.

---

### User Story 3 - Skip Archived Items Across Listings, Search, and Filters by Default (Priority: P1)

Once an item (or its ancestor) is archived, it stops creating noise across everyday workspace views. Archived items and their nested descendants are automatically omitted from the sidebar tree, Search, Saved Views (Notes, Todos, Calendar, Contacts, and Kanban), Quick Open, link autocomplete, Pinned/Recent/Due-soon lists, Contacts, tag counts, automatic companion-folder listings, unread indicators, and CLI search—unless a filter explicitly requests archived items.

**Why this priority**: Hiding archived items consistently across every active surface is the primary user value; any leaking surface (such as overdue tasks or calendar dates from an archived project) undermines trust in archiving.

**Independent Test**: Can be fully tested by creating a project subtree containing a pinned note, an open todo, a dated event, a contact, a tagged note, and a Kanban-eligible status, archiving the project root, and verifying all of them disappear from every default listing, search, filter, and CLI search.

**Acceptance Scenarios**:

1. **Given** an archived project subtree containing notes, open todos, dated calendar items, contacts, pinned notes, and hashtags, **When** a user views the Sidebar, Search, Saved Views (Notes, Todos, Calendar, Contacts, Kanban), Quick Open, link autocomplete, or Pinned/Recent/Due-soon lists without an archive filter, **Then** none of the archived items or their descendants appear and archived items do not contribute to tag counts or unread dots.
2. **Given** an archived note inside a parent folder, **When** a user views the parent note's automatic folder listing (unlinked child cards), **Then** the archived child is omitted.
3. **Given** an archived item matching a text query, **When** a user or automation runs CLI search without an explicit archive filter, **Then** the archived item is excluded from the results.

---

### User Story 4 - Explicitly Find, Identify, and Unarchive Archived Items (Priority: P2)

When a household member needs to look up past decisions, reference an old project, or restore something they archived, they open Search or a Saved View and explicitly choose to include archived items (or show only archived items). Archived items appear with `(Archived)` clearly appended to their title. Opening an archived item keeps it readable and provides an easy way to unarchive it—or, if it is archived through an ancestor, tells the user which ancestor is archived so they can unarchive from there.

**Why this priority**: Non-destructive archiving is only useful if users can reliably recover and inspect archived records on demand.

**Independent Test**: Can be fully tested by enabling "Include archived" or "Only archived" in Search and in a Saved View (and in CLI search), verifying archived items appear with `(Archived)` in their displayed title, opening both a directly archived note and an ancestor-archived child note, and unarchiving the directly archived note.

**Acceptance Scenarios**:

1. **Given** both active and archived items match a search query, **When** the user sets the archive filter to "Include archived", **Then** both active and archived matching items appear, and archived items show `(Archived)` on their title.
2. **Given** both active and archived items exist, **When** the user sets the archive filter to "Only archived" (in Search, a Saved View, or CLI search), **Then** only directly or recursively archived items matching the remaining rules are returned.
3. **Given** a user opens a directly archived note (via Search, a direct link, or an already-open tab), **When** viewing the note, **Then** its displayed title includes `(Archived)` and the user can unarchive it directly from the note's actions.
4. **Given** a user opens a child note whose ancestor is archived (while the child itself does not have `archived: true`), **When** viewing the child note, **Then** its displayed title includes `(Archived)` and the UI indicates it is archived via its ancestor with a direct way to open that ancestor to unarchive it.

---

### Edge Cases

- **Workspace root protection**: Attempting to archive the workspace root (`README.md`) is disallowed in UI actions; if `archived: true` is manually written to root `README.md` in raw Markdown, the system ignores it so the entire workspace cannot vanish.
- **Ancestor always wins**: If an ancestor note has `archived: true` and a descendant note has `archived: false` (or no `archived` property), the descendant is still treated as archived.
- **Multi-level nesting**: Archiving `a/README.md` recursively archives `a/b/README.md`, `a/b/c.md`, and `a/b/c/d.md` at arbitrary depth.
- **Sibling prefix safety**: Archiving `projects/gym.md` archives `projects/gym/*`, but MUST NOT archive similarly named siblings such as `projects/gym-2.md` or `projects/gym-equipment/README.md`.
- **Frontmatter boolean formatting**: `archived: true` (case-insensitive YAML boolean `true`) counts as archived; `archived: false`, empty, or absent counts as not directly archived.
- **Already-open tabs and split panes**: If a user archives a note that is currently open in a tab or pane, the open view stays readable rather than crashing or losing unsaved edits, and updates to show `(Archived)` on its title.
- **Folder without an index note**: If a folder has no index note and a user archives individual child notes inside it, only those child notes (and their own companion subtrees) are archived; empty folders whose visible children are all archived are omitted from the sidebar tree.
- **Sync and shared household control**: Because archive state is stored as plain YAML frontmatter (`archived: true`), archiving syncs across household devices and members, remains human-readable and reversible, and leaves no hidden database-only state.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The system MUST represent direct archive state as a boolean `archived: true` property in a note's YAML frontmatter, preserving plain-Markdown readability and editability across household members and external editors.
- **FR-002**: Archive state MUST be recursive along an item's path subtree: archiving either a folder index note (`<dir>/README.md`) or a standalone note with a companion directory (`<path>.md` owning `<path>/*`) MUST treat the note and all descendants under `<dir>/` or `<path>/` as effectively archived without modifying descendant files.
- **FR-003**: Ancestor archive state MUST always take precedence over descendants; a descendant inside an archived path subtree MUST remain effectively archived even if the descendant sets `archived: false`.
- **FR-004**: Sibling paths sharing only a string prefix (e.g., `projects/gym.md` vs. `projects/gym-2.md`) MUST NOT inherit each other's archive state.
- **FR-005**: The workspace root note (`README.md`) MUST NOT be archivable; UI actions MUST omit or disable archiving for root `README.md`, and any manual `archived: true` on root `README.md` MUST be ignored.
- **FR-006**: By default (when no explicit archive filter is active), effectively archived items MUST be excluded from all everyday workspace listings, search, and filter surfaces: Sidebar tree (and its unread indicators), Search, Saved Views (Notes, Todos, Calendar, Contacts, Kanban), Quick Open, link autocomplete, Pinned items, Recent items, Due-soon items, Contacts, tag counts, automatic companion-folder listings, and CLI search.
- **FR-007**: In read-view Markdown link lists (such as `Projects`), links whose resolved workspace target is effectively archived MUST be hidden by default while leaving the underlying Markdown link line untouched in the parent note's source.
- **FR-008**: Trailing swipe actions on workspace link rows in read-view Markdown link lists MUST include an `Archive` action alongside `Remove` (for archivable workspace targets). Tapping `Archive` MUST set `archived: true` on the linked target note without deleting the target file or editing the parent note's Markdown source.
- **FR-009**: Users MUST be able to archive and unarchive directly archived notes from note-level actions (note menu and properties) without manually editing raw YAML.
- **FR-010**: Search, Saved Views, and CLI search MUST support an explicit archive filter with three modes: exclude archived (default), include archived, and only archived.
- **FR-011**: Wherever an effectively archived item's title is displayed in the app (including note headers, Search/Saved View results when archived items are included, and open tabs/panes), the displayed title MUST indicate `(Archived)`.
- **FR-012**: Opening an archived item directly MUST keep its content readable. If directly archived, the user MUST be able to unarchive it in place; if archived only via an ancestor, the view MUST indicate the archived ancestor so the user can open and unarchive that ancestor.
- **FR-013**: Unarchiving a directly archived item MUST remove `archived: true` from its frontmatter and immediately restore the item and its non-archived descendants across all listings, search, filters, and read-view link lists.
- **FR-014**: Permissions and data boundaries MUST match existing household note editing: only authorized household members who can edit a note may archive or unarchive it, no external services are involved, and all changes remain reversible in synced Markdown.

### Key Entities

- **Archived State (Direct vs. Inherited)**: Whether a workspace item is active, directly archived (`archived: true` in its own frontmatter), or inherited-archived (an ancestor along its path subtree is directly archived, identifying the nearest archived ancestor).
- **Archive Filter Mode**: Explicit query-level selection governing archived visibility—`exclude` (default), `include` (active and archived together), or `only` (archived items only).

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Archiving a parent item with nested notes, tasks, calendar dates, and contacts removes 100% of the parent and its descendants from all default listings, search, filters, and CLI search immediately, without modifying any child file.
- **SC-002**: Unarchiving that parent item restores 100% of the parent and its descendants to their original listings, link lists, search results, and views with zero broken links or lost content.
- **SC-003**: A user can archive a project row from a link list in a single swipe-and-tap gesture (matching the effort of `Remove`), while leaving the parent note's Markdown source unchanged.
- **SC-004**: Users can locate any archived item on demand via Search, Saved Views, or CLI search by selecting "Include archived" or "Only archived", with 100% of displayed archived items clearly labeled `(Archived)` on their title.
- **SC-005**: Workspace browsing, search, and sidebar refresh performance remain responsive with no noticeable lag when toggling archive state on folders containing dozens of nested items.

## Assumptions

- `spiti list` in the CLI remains a raw file-path listing in v1; archive filtering in the CLI applies to `spiti search`, which shares the same query semantics as the app.
- Archiving is a shared household workspace state stored in synced Markdown frontmatter rather than a per-device or per-user private mute.
- No separate inline "Show archived" toggle is added to the Sidebar or individual read-view link lists in v1; Search and Saved Views (with the archive filter) serve as the discovery path for archived items, keeping the UI simple (KISS).
- Existing hidden-property display rules continue to work cleanly with `archived` (e.g., `archived` is surfaced cleanly in properties and `(Archived)` in the title without cluttering ordinary active notes).
