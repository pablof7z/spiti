# Feature Specification: Markdown Outliner & Workflowy-Style Child Expansion

**Feature Branch**: `master`

**Created**: 2026-12-06

**Status**: Draft

**Input**: Assessment handoff ([decision.md](../../.specify/assessments/markdown-outliner-navigation/decision.md)) — replace the native list-cell and swipe-action experiment in Spiti+ with normal borderless Markdown lists, retain drag-and-drop list reordering and explicit linked-note creation, add Workflowy-style recursive inline expansion and live editing across linked child Markdown files with per-device expansion persistence, and replace the separate "Also in this folder" section by automatically adding unlinked directory files as bullet links in `README.md`.

This supersedes the native list-row presentation, swipe-action drill-in, and separate unlinked-files appendix in [Spec 006](../006-markdown-workspace-and-block-editor/spec.md). It preserves real Markdown files on disk, relative link conventions, offline editing, collaborative sync, formatting/mentions, and note properties from Specs 002, 005, 006, 007, and 008.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Edit normal borderless Markdown documents without list-row or swipe chrome (Priority: P1)

A household member opens a note containing headings, paragraphs, nested bullets, numbered items, and checklists on iPhone, iPad, or Mac. The note looks and behaves like a clean, continuous Markdown document—with no list-row dividers, no native list-cell padding or selection boxes on prose, and no swipe actions. Plain indented bullets stay ordinary nested Markdown inside the current note file.

**Why this priority**: The primary writing surface must feel natural and uncluttered for everyday notes before layering deeper outline workflows on top.

**Independent Test**: Open a mixed Markdown note containing a title, paragraph, 2-level nested bullets, and a checklist on iPhone and Mac; type prose, continue lists with Return, indent and outdent plain bullets, toggle checkboxes with a tap, and confirm there are no list-row separators or swipe actions and that the saved `.md` file contains clean, standard Markdown.

**Acceptance Scenarios**:

1. **Given** a note containing headings, prose, bullets, and checklists, **When** a member views and edits it, **Then** all items render as a clean, continuous Markdown document without row separator lines, list-cell boxes, or swipe gestures.
2. **Given** a member types nested bullets (`* parent` followed by indented `* child`), **When** the note saves, **Then** both lines remain ordinary nested Markdown inside the same `.md` file without creating extra files.
3. **Given** an unlinked checklist item (`- [ ] Shampoo`), **When** the member taps its checkbox, **Then** completion toggles immediately with clear visual feedback and saves `- [x] Shampoo` to the file.
4. **Given** a note with bold formatting, `@mentions`, frontmatter properties, or active collaborators, **When** edited in the updated document surface, **Then** formatting, mentions, Properties access, and collaborator awareness remain intact without corrupting unknown Markdown syntax.
5. **Given** a nested bullet or checklist item indented with spaces or tabs, **When** a member views or edits it, **Then** its marker sits beside the first line with space before the label, and wrapped lines align with the start of the label. An empty item still shows its marker beside the caret.

---

### User Story 2 - Explicitly create and open linked child notes without swipe actions (Priority: P1)

While writing a bullet or checklist item (for example `* project1` or `- [ ] Flight ticket`), a household member decides that item deserves its own dedicated Markdown note. Using a clear non-swipe action (from the editor toolbar or item menu), they promote the item into a linked child note. If they zoom into the newly created note and enter content, the child `.md` file is saved and the parent bullet becomes a standard relative Markdown link (`* [project1](project1.md)`). Tapping the link later opens that child note directly on the navigation stack with normal back navigation.

**Why this priority**: Removing swipe actions must leave an equally fast, discoverable, touch- and pointer-friendly way to turn any list item into a linked sub-note and navigate into it.

**Independent Test**: Create an unlinked bullet `* project1`, trigger the "Create linked note" action, back out without typing and confirm no empty file or link is created; trigger it again, enter content, return to the parent, verify `project1.md` exists and the bullet now links to it, and verify tapping the link opens `project1.md` while an edit action lets the user rename the label without navigating.

**Acceptance Scenarios**:

1. **Given** an unlinked bullet or checklist item, **When** the member invokes the "Create linked note" action (from the formatting bar or item menu), **Then** they can write into the new child note (either zoomed in or expanded inline) and once content is entered, the child `.md` file is saved at its companion path and the parent item becomes a standard relative Markdown link.
2. **Given** a member opens a newly created child note and navigates back without entering any content, **When** they return to the parent note, **Then** no empty `.md` file is left on disk and the parent item remains a plain unlinked list item.
3. **Given** a linked bullet item (`* [project1](project1.md)`), **When** the member taps the link, **Then** the app opens `project1.md` on the navigation stack with back navigation returning to the parent; **When** the member uses the item's rename/edit action, **Then** they can edit the link's display text without navigating away.
4. **Given** a linked checklist item (`- [ ] [Flight ticket](flight-ticket.md)`), **When** the member taps the checkbox, **Then** completion toggles without navigating; **When** they tap the link label, **Then** `flight-ticket.md` opens.

---

### User Story 3 - Expand and edit linked child notes inline (Workflowy-style) with per-device state (Priority: P1)

A household member has a parent note (`path1.md`) containing a linked bullet (`* [child](child.md)`) whose note links to `* [grandchild](child/grandchild.md)`. Instead of pushing into `child.md` and then into `grandchild.md` and backing out repeatedly, the member taps a subtle expand toggle beside `child` (and again beside `grandchild`) to view and edit the entire nested hierarchy inline inside `path1.md`. Adding `* another level` inside the expanded `grandchild` branch saves directly to `child/grandchild.md`, while `path1.md` stays clean with only `* [child](child.md)`. Reopening `path1.md` on that device restores the expanded branches automatically without altering the shared Markdown files or changing another household member's open view.

**Why this priority**: Inline multi-level viewing and editing across linked files is the core workflow upgrade that eliminates constant back-and-forth navigation.

**Independent Test**: Start with `README.md` linking to `child.md` which links to `child/grandchild.md`. Expand `child`, expand `grandchild`, add a new item `* another level` inside the expanded `grandchild` branch, and verify: (a) `child/grandchild.md` on disk contains `* another level`, (b) `README.md` still contains only `* [child](child.md)` and no app-specific frontmatter, (c) closing and reopening the app on the same device keeps both branches expanded, and (d) another synced device receives the content edit while keeping its own independent collapse/expand state.

**Acceptance Scenarios**:

1. **Given** a list item linked to another workspace Markdown file, **When** the member toggles its inline expand control, **Then** the linked file's content appears indented directly below the parent item without leaving the current screen; toggling it again collapses the inline view without changing any file.
2. **Given** an expanded child branch that itself contains a linked grandchild item, **When** the member expands the grandchild item, **Then** the grandchild's content appears recursively at the next indentation level so 3 or more levels are visible and editable in one continuous view.
3. **Given** an expanded child or grandchild branch, **When** the member edits an existing line, toggles a checkbox, or presses Return to add a new bullet inside that branch, **Then** the edit saves directly to the owning child `.md` file while leaving ancestor files untouched.
4. **Given** a member expands a branch on Device A and closes and reopens the app, **When** they revisit the parent note on Device A, **Then** the same branch reopens expanded; meanwhile, the shared `.md` files remain free of expansion metadata and Device B keeps its own independent expand/collapse state.
5. **Given** a linked item points to a target `.md` file that does not exist yet or is empty, **When** the member expands it inline and types content, **Then** the target file is created cleanly on first edit (and discarded with no empty file if collapsed or left empty).

---

### User Story 4 - Reorder list items via drag-and-drop (Priority: P1)

A household member organizes a checklist or outline by dragging a list item up or down to a new position within the note—on iPhone via touch drag and on Mac via pointer drag. If the dragged item has nested inline children in the same file, the whole subtree moves together cleanly, and linked items preserve their links and expanded state.

**Why this priority**: Drag-and-drop list reordering is an explicit requirement that must survive removing native list rows.

**Independent Test**: Open a note with at least four list items including one parent bullet with two nested sub-bullets and one linked bullet; drag the parent bullet (with its sub-bullets) below another item and verify both the rendered order and the saved Markdown file reflect the moved subtree intact with zero lost or duplicated lines.

**Acceptance Scenarios**:

1. **Given** a note containing multiple list items (bullets, checklists, or numbered items), **When** the member drags an item to a new position within the same note on iPhone or Mac, **Then** the item moves smoothly to the dropped position and the underlying Markdown file updates immediately to match.
2. **Given** a bullet item with nested inline sub-bullets in the same file, **When** the member drags the parent bullet to a new position, **Then** the parent and all of its nested sub-bullets move together as one contiguous block with their relative indentation preserved.
3. **Given** a linked list item (whether collapsed or expanded), **When** the member drags it to a new position among its siblings in the same file, **Then** its Markdown link remains intact and its expanded state stays attached to it.
4. **Given** a user using assistive technologies or preferring non-drag interaction, **When** they want to reorder an item, **Then** accessible move-up and move-down actions provide equivalent reordering without requiring drag gestures.

---

### User Story 5 - Automatically list unlinked folder files in `README.md` (Priority: P2)

A household member drops a loose note (`3.md`) or creates a new subfolder containing notes inside a directory (either externally in Obsidian, via another synced device, or via New Note). Instead of showing a separate "Also in this folder" UI section at the bottom of the screen, Spiti+ automatically appends a standard relative Markdown bullet link (`- [Loose note](3.md)`) to that directory's `README.md`. If `README.md` already has a bullet list, the new link is appended to it; if `README.md` has no bullet list (or does not exist yet), a bullet list is appended (creating `README.md` when needed).

**Why this priority**: Making `README.md` the sole folder index eliminates synthetic app-only UI chrome and ensures external editors like Obsidian see the exact same folder navigation links.

**Independent Test**: Place an unlinked file `3.md` in a folder alongside `README.md`; open the folder in the app and verify there is no "Also in this folder" section and that `README.md` now contains a bullet link to `3.md` on disk. Repeat with two offline devices opening the same folder after syncing `3.md`, reconnect them, and confirm `3.md` appears at most once in `README.md`.

**Acceptance Scenarios**:

1. **Given** a folder containing `README.md` with an existing bullet list and an unlinked sibling file `3.md`, **When** the folder is reconciled/opened, **Then** no separate "Also in this folder" section appears and a standard relative bullet link to `3.md` is appended to the bullet list in `README.md`.
2. **Given** a folder with unlinked `.md` files and either no `README.md` yet or a `README.md` with no bullet list, **When** the folder is reconciled/opened, **Then** a bullet list containing relative links to the unlinked files is appended (creating `README.md` if absent).
3. **Given** a folder contains a subdirectory with notes (e.g., `trips/README.md` or `trips/rome.md`) and no companion leaf note `trips.md` already linked, **When** reconciled, **Then** a relative bullet link to `trips/README.md` is added to the parent `README.md`.
4. **Given** two devices both see the same newly added unlinked file `3.md` while offline and both update `README.md`, **When** they reconnect and merge, **Then** reconciliation deduplicates any duplicate link lines so `3.md` appears once in `README.md`.
5. **Given** a file is already linked anywhere in `README.md` (standard Markdown link or bare `[file.md]` link), **When** the folder is reconciled, **Then** it is not added a second time.

---

### Edge Cases

- **Circular links across expanded files**: If `a.md` links to `b.md` and `b.md` links back to `a.md` (directly or through a deeper chain), inline expansion MUST detect the cycle along the active ancestor path and stop expanding rather than looping infinitely, displaying a clear non-blocking indicator (e.g., "Already shown above") while still allowing direct navigation.
- **Same child linked twice in one parent**: Expanding one occurrence of a linked file does not break editing; edits made in one expanded instance reflect immediately in any other open instance of the same file.
- **External or peer edit while a child branch is expanded**: If another device or Obsidian modifies an expanded child `.md` file, the inline expanded branch updates cleanly in place without collapsing the tree or clobbering unrelated active typing.
- **Local save failure inside an expanded child file**: If saving an edit to an expanded child `.md` file fails (disk full or external file conflict), the editor MUST surface the existing high-contrast save-failure/conflict recovery banner, preserve the unsaved child draft, and retry cleanly on user action.
- **Path traversal and external links**: External web URLs (`https://...`) open in the system browser and are never expandable as workspace sub-trees; links attempting to escape the workspace root (`../../...`) are rejected safely.
- **Deleted or moved child file**: If a linked child `.md` file is deleted externally while marked expanded on this device, the broken link stays readable, gracefully collapses/shows empty state without crashing, and cleans up stale local expansion state if collapsed.
- **Dragging across file boundaries (explicit boundary)**: In this version, drag-and-drop reorders items within the owning file's list (including within an expanded child file's own list), preventing accidental cross-file link corruption if dragged outside the owning file's bounds.
- **Companion directories of leaf notes vs. folder `README.md`**: Unlinked files inside a leaf note's companion directory (e.g., `project1/budget.md` for `project1.md`) follow the same auto-linking rule for `project1.md` or remain discoverable when opening `project1.md` so no note becomes orphaned after removing *Also in this folder*.
- **Accessibility & Dynamic Type**: All new controls (inline expand/collapse toggle, create/open linked note action, edit label, and move-up/move-down reordering) MUST be reachable via VoiceOver and keyboard without swipe or drag gestures, and pass automated accessibility audits in Light/Standard and Dark/Accessibility-XXXL across iPhone and iPad.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The note editor MUST render headings, paragraphs, bullets, ordered lists, checklists, and code blocks as a clean, borderless Markdown document with zero native list-row separators, list-cell backgrounds, or swipe actions.
- **FR-002**: Plain indented list items MUST remain ordinary nested Markdown lines inside the current `.md` file; indenting a bullet MUST NOT automatically create new `.md` files.
- **FR-003**: Users MUST be able to promote any unlinked bullet or checklist item into a linked child note via a non-swipe control reachable on both touch (iPhone/iPad) and pointer (Mac) (such as the editor toolbar and item context menu), using lazy file creation so no empty file or link is persisted unless content is entered.
- **FR-004**: Tapping a linked item's link label MUST open/zoom into the target note on the navigation stack with standard back navigation; linked checklist items MUST allow toggling completion independently of opening the link; and linked items MUST offer a clear action to edit their display label without navigating.
- **FR-005**: Every list item linked to a workspace Markdown note MUST offer an inline expand/collapse toggle that renders the target note's content indented directly beneath that item without leaving the current screen.
- **FR-006**: Inline expansion MUST work recursively across arbitrarily deep linked hierarchies (`parent → child → grandchild → ...`), with ancestor-chain cycle detection preventing infinite expansion on cyclic links.
- **FR-007**: Edits, checkbox toggles, and new lines entered inside an expanded child branch MUST save directly to the owning child `.md` file while keeping ancestor `.md` files clean (holding only the standard relative Markdown link).
- **FR-008**: Expansion state (which linked child branches are expanded within a given parent note) MUST persist locally per device across app restarts without writing expansion metadata into shared `.md` frontmatter or altering other devices' views.
- **FR-009**: Users MUST be able to reorder list items via drag-and-drop within the owning file on both touch (iPhone/iPad) and pointer (Mac), moving a parent item together with its nested inline children intact and updating the underlying Markdown file cleanly.
- **FR-010**: Equivalent accessible reorder actions (move up / move down), expand/collapse actions, promote-to-linked-note actions, and edit-label actions MUST be exposed to assistive technologies.
- **FR-011**: The separate "Also in this folder" UI section MUST be removed. Whenever a directory contains `.md` files (or note-bearing subdirectories not shadowed by a companion leaf `.md` file) that are not linked in that directory's `README.md` (or companion document), the app MUST automatically append standard relative Markdown bullet links to that document's bullet list (or append a new bullet list, creating `README.md` when absent).
- **FR-012**: Automatic `README.md` link appending MUST be idempotent and MUST deduplicate duplicate link bullets targeting the same resolved path if multiple offline devices independently appended the same file before syncing.
- **FR-013**: All Markdown files created or updated by inline expansion, linked-note promotion, drag-and-drop reordering, and `README.md` auto-linking MUST remain valid, human-readable CommonMark compatible with external editors (such as Obsidian) and peer-to-peer collaborative sync, preserving existing frontmatter properties, `@mentions`, bold/italic/code formatting, and save-failure/conflict recovery.

### Key Entities *(include if feature involves data)*

- **Outline Node**: A rendered line or block in the active document view—belonging to a specific owning workspace `.md` file and character range—representing a heading, paragraph, code block, or list item (optionally linked to another workspace file) at a computed visual depth.
- **Inline Branch Projection**: The live recursive expansion of a linked workspace `.md` file rendered beneath its parent outline node, routing edits and saves directly to the child file while respecting ancestor cycle guards.
- **Device Expansion State**: A per-device local map recording which `(parent path, expanded child path)` branches are currently expanded on that device so deep views persist across launches without touching shared Markdown files.
- **Folder Index Reconciliation**: A deterministic pass over a directory's `README.md` (or leaf companion directory) that detects unlinked sibling files/subdirectories, appends standard relative Markdown bullet links, and removes duplicate link entries produced by concurrent offline appends.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Opening and editing notes with mixed prose, nested bullets, and checklists displays zero list-row separators, zero swipe actions, and zero "Also in this folder" appendix across iPhone, iPad, and Mac.
- **SC-002**: Viewing and adding an item inside a 3-level linked hierarchy (`parent → child → grandchild`) requires 0 screen navigations when expanded inline, persists the edit solely in the grandchild `.md` file, and leaves ancestor `.md` files with zero extraneous frontmatter or duplicated child text.
- **SC-003**: Closing and reopening the app on a device restores 100% of previously expanded branches on that device while leaving a second synced device's expansion state unaffected.
- **SC-004**: Drag-and-drop reordering of single items and nested subtrees succeeds on both touch (iPhone) and pointer (Mac) with 100% preservation of child items, indentation, checkboxes, and Markdown links in the saved `.md` file.
- **SC-005**: Dropping an unlinked `.md` file into a directory results in a working Markdown bullet link inside `README.md` with 0 orphaned files and 0 duplicate links after two offline devices independently reconcile and reconnect.
- **SC-006**: All modified screens pass automated accessibility audits with 0 unexempted failures in both Light/Standard and Dark/Accessibility-XXXL modes, and every outline action (expand/collapse, promote to link, open link, rename label, reorder) is completable via VoiceOver without swipe or drag gestures.

## Assumptions

- **Option A companion path convention preserved**: Drilling from `README.md` places children as sibling `<slug>.md` files; drilling from a leaf note `child.md` places children under `child/<grandchild>.md` without moving or symlinking `child.md` (preserving existing Obsidian and Git relative-link stability from Spec 006).
- **Child title handling when expanded inline**: When a linked child file (`grandchild.md`) starts with a heading matching its parent link label (e.g., `# grandchild`), the inline expanded projection may omit repeating the redundant top heading line (or render only the child's body/sub-items) so the Workflowy tree reads cleanly without duplicating the parent bullet's text; zooming directly into `grandchild.md` shows the full file including its heading.
- **Non-swipe promote affordance**: Promoting an unlinked bullet to a linked note will be offered via both the keyboard formatting bar (when typing on a list item) and a clear item menu/action (reachable by long-press or subtle hover/inline menu on Mac and iPhone), keeping everyday reading visually uncluttered.
- **Deleting an auto-linked bullet from `README.md`**: Because `README.md` is the live index of all files in its folder, removing a bullet link from `README.md` without deleting or moving the target `.md` file will cause the link to be re-added on subsequent reconciliation (explicitly accepted by the project owner).
- **Existing sync & storage unchanged**: Existing peer-to-peer collaborative sync, local folder mode, invites, household roster, and global workspace search remain unchanged and continue operating over the same `.md` files.
