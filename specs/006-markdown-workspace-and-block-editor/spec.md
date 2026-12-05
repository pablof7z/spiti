# Feature Specification: Markdown Filesystem Workspace, Live Sync, and Drill-In Block Editor

**Feature Branch**: `master`

**Created**: 2026-12-06

**Status**: Draft

**Input**: User direction — store household notes as real Markdown files on disk synced collaboratively with conflict-free merging so external editors share the exact same source of truth; open any folder as its `README.md` followed by unlinked sibling files so nothing is ever orphaned; and edit documents in a block-based native editor where any bullet or checklist item can be swiped or tapped to create and navigate into a linked sub-note with native push-stack history and effortless checkbox toggling.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Real Markdown files as the shared source of truth (Priority: P1)

A household member edits a note in Household Notes on their phone, while another member—or the same person on a laptop using another Markdown editor—opens and edits the exact same Markdown file directly on disk. Changes in either place appear cleanly in the other without losing work, breaking formatting, or leaving files trapped inside an opaque database.

**Why this priority**: Real Markdown files on disk are the foundational source of truth that unlocks external editor interoperability, human-readable backups, and standard relative links between notes.

**Independent Test**: Edit a note on iPhone, verify the corresponding `.md` file updates immediately on disk with clean Markdown; edit that `.md` file in an external text editor (including toggling a checkbox or adding a line), and verify the change appears automatically in the running iPhone app—even when two devices also edit offline and reconnect.

**Acceptance Scenarios**:

1. **Given** a household workspace directory containing Markdown files, **When** a member edits a note in the app, **Then** the corresponding `.md` file on disk updates automatically with clean, human-readable Markdown matching the edit.
2. **Given** an external editor modifies a `.md` file on disk (for example marking `- [ ] Shampoo` as `- [x] Shampoo` or adding a new bullet), **When** the file is saved on disk, **Then** the updated content propagates automatically to connected household devices without overwriting unrelated local edits.
3. **Given** two household members edit the same note while one or both are offline, **When** connectivity returns, **Then** both sets of edits merge automatically without data loss or manual conflict-resolution screens.
4. **Given** an external editor creates a brand-new `.md` file in the workspace folder, **When** the workspace syncs, **Then** the new file becomes discoverable and editable in the app automatically.

---

### User Story 2 - Every folder opens as `README.md` plus unlinked sibling files (Priority: P1)

A household member opens the app and immediately lands on the workspace's root `README.md` (their living household home page). Any files in that folder that are not already linked inside `README.md` appear cleanly right below the end of the document, so notes created externally or loosely never become invisible orphans. Navigating into any linked folder behaves the exact same way.

**Why this priority**: Combining a living `README.md` canvas with an automatic unlinked-files appendix eliminates the clutter of a separate file browser while guaranteeing zero orphaned notes.

**Independent Test**: Place `README.md` (linking to `item1.md` and `item2.md`) alongside an unlinked `3.md` in a folder; open that folder in the app and verify `README.md` renders first as an editable document, `item1.md` and `item2.md` are not duplicated below it, and `3.md` appears automatically below the last line of `README.md`.

**Acceptance Scenarios**:

1. **Given** the workspace root contains `README.md` linking to `item1.md` and `item2.md`, plus an unlinked file `3.md`, **When** the user opens the app, **Then** the screen displays `README.md` in full followed immediately after its last line by an unlinked-files list containing `3.md` (and omitting `item1.md` and `item2.md`).
2. **Given** a user adds a link to `3.md` inside `README.md`, **When** the edit saves, **Then** `3.md` disappears from the unlinked appendix below because it is now linked inside the document.
3. **Given** a directory has no `README.md` yet but contains loose `.md` files, **When** a user navigates to that directory, **Then** they see an empty editable document area above the list of loose files, and `README.md` is created on disk only once they write into it.
4. **Given** a user searches across the workspace from the top-level screen, **When** they type a query, **Then** results find matching notes across all folders (including nested sub-notes) by title and readable body text.

---

### User Story 3 - Swipe or tap any bullet or checklist item to drill into a sub-note (Priority: P1)

While viewing a note containing bullets and checklists (for example `* project1` or `- [ ] Flight ticket`), a household member wants to jot down details inside an item. They swipe left on `* project1` to push straight into a fresh sub-note editor. If they write content and tap `<` to go back, `* project1` is automatically promoted to a standard Markdown link (`* [project1](project1.md)`), so tapping it later opens that sub-note directly via native push navigation. If they back out without writing anything, no empty file or link is left behind.

**Why this priority**: Turning any list item into a zero-friction portal to a full sub-note is the core workflow upgrade driving the block-based editor redesign.

**Independent Test**: Swipe left on an unlinked bullet `* project1`, verify a fresh editor pushes onto the navigation stack; back out without typing and verify no file or link was created; swipe left again, type content, tap `<`, verify `project1.md` exists on disk, `* project1` is now a linked item with a visual navigation indicator, and tapping it pushes directly into `project1.md`.

**Acceptance Scenarios**:

1. **Given** an unlinked bullet item `* project1` in `/README.md`, **When** the user swipes left on the item and chooses to open its note, **Then** a new note editor pushes onto the navigation stack with `<` returning to `/README.md`.
2. **Given** the user opened a fresh sub-note from `* project1` and navigates back without entering any content, **When** they return to `/README.md`, **Then** no empty file is created on disk and `* project1` remains a plain unlinked bullet item.
3. **Given** the user writes content in the sub-note opened from `* project1`, **When** they return to `/README.md`, **Then** `project1.md` is saved on disk, the bullet is updated in Markdown to `* [project1](project1.md)`, the row displays a subtle navigation affordance, and tapping the row subsequently pushes directly into `project1.md`.
4. **Given** a user is inside `project1.md` and drills into an unlinked item `* budget`, **When** they write content in it, **Then** the child note is saved at `project1/budget.md` and linked as `[budget](project1/budget.md)` without breaking existing links to `project1.md`, and any unlinked files inside `project1/` appear below `project1.md`.
5. **Given** a bullet item is already linked to a sub-note, **When** the user wants to rename the bullet's display text without navigating, **Then** a secondary swipe or edit action lets them edit the label inline while preserving the link target.

---

### User Story 4 - Effortless native block editing and checkbox ergonomics (Priority: P2)

A household member manages a shopping list or checklist alongside prose paragraphs and headings in the same note. Unlinked checkboxes can be checked off with a single tap or a quick swipe right, linked checkboxes let the user toggle completion independently of opening the sub-note, and typing flows smoothly across paragraphs, headings, bullets, and checklists with Return continuation, atomic Backspace, keyboard formatting controls, and live collaborator awareness.

**Why this priority**: A block-based editor only feels great if everyday writing and checking off items are at least as fast and fluid as Apple Notes.

**Independent Test**: Open a mixed document (title, paragraph, bullets, unlinked checkboxes, linked checkboxes); tap an unlinked checkbox row to toggle completion, swipe right on a checkbox to toggle completion, tap the checkbox circle on a linked checkbox to toggle without navigating, tap the text of a linked checkbox to open its sub-note, press Return to create the next list block, press Backspace on an empty list block to remove it and focus the block above, and verify live peer indicators remain visible.

**Acceptance Scenarios**:

1. **Given** an unlinked checklist item `- [ ] Shampoo`, **When** the user taps the checkbox circle, taps the row while not actively editing text, or swipes right on the row, **Then** the item toggles between incomplete and completed (with subtle haptic confirmation, dimmed/strikethrough styling, and `- [x] Shampoo` saved to disk).
2. **Given** a linked checklist item `- [ ] [Flight ticket](flight-ticket.md)`, **When** the user taps the checkbox circle or swipes right, **Then** completion toggles without leaving the current note; **When** the user taps the item's label/row body, **Then** the app navigates to `flight-ticket.md`.
3. **Given** the user is typing inside a bullet or checklist block, **When** they press Return on a non-empty item, **Then** a new block of the same type (unchecked for checklists) is inserted immediately below and receives focus; **When** they press Return or Backspace on an empty list block, **Then** it converts to a normal paragraph or deletes cleanly and moves focus upward.
4. **Given** a note has existing Markdown properties (frontmatter), `@mentions`, **bold** text, headings, or active household collaborators, **When** edited in the block-based editor, **Then** formatting, mentions, Properties access, keyboard dismissal, and live collaborator presence continue working cleanly without corrupting unknown Markdown syntax.

---

### Edge Cases

- **Filename collisions on lazy sub-note creation**: If two items in the same parent document normalize to the same slug (for example `budget` when `budget.md` already exists and is unrelated), the new sub-note chooses a unique non-colliding filename (e.g., `budget-2.md`) instead of overwriting the existing file.
- **Broken or missing relative link target**: If a Markdown link points to a `.md` file that was deleted externally on disk, tapping it opens an empty editor for that target path (allowing the user to recreate it cleanly or navigate back without crashing).
- **External links (`https://...`) vs. workspace links**: Web URLs inside list items open in the system browser (or stay standard external links) rather than creating local `.md` files.
- **Path traversal safety**: Links pointing outside the configured workspace root (e.g., `../../etc/passwd`) are rejected and never read or written.
- **External editor rewrites file while app is open**: Atomic disk writes and change detection prevent partial-file reads, echo loops (re-importing the app's own disk write), or silent clobbering of active mobile edits.
- **Existing SQLite staging notes migration**: Existing notes from prior staging builds can be exported cleanly as `.md` files into the workspace root on first startup (or seeded cleanly) so prior pilot data is not stranded.
- **Accessibility & Dynamic Type**: Swipe actions also expose VoiceOver custom actions so every drill-in, toggle, and rename action is 100% reachable without swipe gestures, and all blocks scale cleanly through Accessibility XXXL in Light and Dark Mode.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The workspace MUST store every note as a real, UTF-8 plain-text `.md` file inside a configured filesystem directory, readable and editable directly by external editors.
- **FR-002**: Changes made in the iOS app MUST be written atomically to the corresponding `.md` file on disk, and changes made to `.md` files on disk by external editors MUST be detected, merged via conflict-free collaborative sync, and reflected automatically on connected devices.
- **FR-003**: Offline and concurrent edits to the same Markdown file across multiple devices MUST merge automatically upon reconnection without manual conflict-review blocking or data loss, while preserving existing household device authorization and privacy boundaries.
- **FR-004**: Opening any workspace directory (starting with the root directory `/` as the app's home screen) MUST render that directory's `README.md` as an editable document, followed immediately after its last line by a list of all sibling `.md` files (and subdirectories containing notes) in that directory that are not already linked from `README.md`.
- **FR-005**: The document editor MUST present Markdown content as structured interactive blocks (headings, paragraphs, bullet items, checklist items, and preserved raw/code blocks) while maintaining lossless plain-text Markdown serialization on save.
- **FR-006**: Every bullet and checklist item MUST support a trailing swipe action to open or lazily create a linked child note pushed onto the native navigation stack, with standard `<` back navigation returning to the parent note.
- **FR-007**: Lazily opened child notes MUST NOT create a file on disk or modify the parent item unless the user enters content; once content is saved, the child file MUST be created at a clean slug path (sibling `<slug>.md` from a `README.md`, or `<parent-slug>/<child-slug>.md` when drilling from a leaf note `<parent-slug>.md`, with collision avoidance) and the parent item MUST automatically promote to a standard relative Markdown link `[Item label](relative/path.md)`.
- **FR-008**: Tapping a linked bullet item MUST navigate directly to the linked note; unlinked bullet items MUST edit inline on tap, and linked items MUST provide a clear way (via swipe or edit action) to edit their label without triggering navigation.
- **FR-009**: Unlinked checklist items MUST allow toggling completion via tapping the checkbox control, tapping the item row when not actively editing text, or a leading swipe action; linked checklist items MUST toggle completion via the checkbox control or leading swipe while navigating to the linked note when tapping the row/label.
- **FR-010**: Typing inside list blocks MUST support Return continuation (creating a new block of the same list kind, always unchecked for checklists), Return/Backspace exit on empty list blocks, Backspace-at-start merging/outdenting, keyboard-bar formatting controls with active states, rightmost keyboard dismissal, `@mentions`, and Properties access.
- **FR-011**: Standard relative Markdown links (`[Label](path.md)`, `[Label](folder/README.md)`) MUST resolve safely within the workspace root (rejecting traversal outside the root) and hide link syntax cleanly in the rendered block while showing a subtle visual navigation cue (`>`).
- **FR-012**: Global workspace search MUST allow finding notes across all directories by title and readable body text, and opening a search result MUST push onto the navigation stack.
- **FR-013**: All swipe-triggered actions (drill into sub-note, toggle checklist completion, edit linked item label) MUST be exposed as accessible actions for assistive technologies, and every modified view MUST pass automated accessibility audits in Light/Standard and Dark/Accessibility-XXXL modes.

### Key Entities *(include if feature involves data)*

- **Workspace File**: A real `.md` file identified by its normalized workspace-relative POSIX path (e.g., `README.md`, `project1.md`, `project1/budget.md`), paired with a collaborative CRDT state in a hidden sidecar directory outside the visible Markdown tree.
- **Document Block**: An interactive editing unit parsed from a note's Markdown body—heading, paragraph, bullet item (optionally linked), checklist item (checked/unchecked, optionally linked), or preserved verbatim block—mapped to its exact character range in the underlying Markdown text.
- **Directory View**: The presentation of any workspace path consisting of its primary document (`README.md` for a directory, or `<name>.md` for a leaf note) plus an automatically computed appendix of unlinked child/sibling `.md` files and subdirectories in the matching folder.
- **Pending Sub-Note Draft**: An ephemeral navigation destination created when swiping into an unlinked list item, holding parent path, item anchor, proposed relative path, and initial label until either promoted on first edit or discarded cleanly on empty back navigation.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Editing a `.md` file in an external editor on disk reflects in the running iOS app within 2 seconds on an active connection, and editing in the iOS app updates the `.md` file on disk within 2 seconds, with 0 corrupted or duplicated files.
- **SC-002**: Concurrent offline edits from two devices to the same note merge automatically with 100% of non-conflicting changes preserved and 0 manual conflict-resolution interruptions.
- **SC-003**: Drilling into an unlinked bullet or checklist item, typing content, and navigating back creates the target `.md` file, promotes the parent item to a valid standard Markdown link, and opens the sub-note on a single tap afterward; backing out without typing leaves 0 empty files and 0 stray links.
- **SC-004**: Any `.md` file added to a folder outside the app and not referenced in `README.md` appears automatically below `README.md` in the app (0 orphaned files), and disappears from that appendix as soon as it is linked inside `README.md`.
- **SC-005**: Unlinked checklist items can be toggled in 1 tap or 1 swipe, linked checklist items toggle independently of navigation, and automated UI + accessibility audits pass with 0 unexempted failures across Light/Standard and Dark/Accessibility-XXXL on compact phone and tablet simulators.

## Assumptions

- **No symlinks for leaf → folder growth**: To avoid broken relative links (where links inside `project1.md` resolve differently than inside `project1/README.md`) and sync/Obsidian/Git duplication bugs, drilling into a child item of `project1.md` places children under `project1/<child>.md` without moving or symlinking `project1.md`, while any directory that already contains `README.md` (including workspace root `/`) renders `README.md` + unlinked siblings seamlessly. *(Marked as a reviewable decision in Pablo's inbox summary if he prefers auto-move to `project1/README.md` instead.)*
- **Household auth & privacy unchanged**: Existing device invite/credential approval, Keychain token storage, and household roster management remain in place; only note persistence and sync transport transition from SQLite revision rows to filesystem `.md` files + CRDT state.
- **Single workspace root per household**: The backend serves one configured workspace directory path (with staging using an isolated staging folder per Constitution Data & Environment Boundaries).
- **Standard Markdown links**: Promoted items write standard relative CommonMark links (`[Label](relative/path.md)`); bare `[file.md]` links authored externally are also recognized as readable links when resolving unlinked siblings.
- **Unified spec, two execution milestones**: Planned and built under this single spec in two consecutive verified slices—(1) Filesystem `.md` + CRDT sync foundation, then (2) Block-based iOS editor, drill-in sub-notes, and `README.md` + unlinked-files views.
