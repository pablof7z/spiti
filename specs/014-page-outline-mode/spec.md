# Feature Specification: Page Outline Mode (Bulk Descendant Creation)

**Feature Branch**: `master` (tracked as `014-page-outline-mode`)

**Created**: 2026-12-07

**Status**: Draft

**Input**: User description: "add an outline mode to the [...] in a page where it shows the bullet point list in a way where it creates all decendendat pages at once.

for example if I open /path1/README.md and I write

```markdown
# Path 1

This is a list of things

* item 1
* item 2
  * child 1
    Some content on child 1

    * child 1.1
    * child 1.2

    Some more content that goes on child 1
  * child 2
* item 3

This is the last line of /path1/README.md
```

And when I close the outline mode it would create the file `/path1/item-2.md` and `/path1/item-2/child-1.md` with the appropriate content"

**Confirmed Decisions (2026-12-07)**:
- Reuse Spiti+'s existing `WorkspacePath.slugify` / `proposeChildPath` slug rules (`"item 2"` → `path1/item-2.md`, `"child 1"` → `path1/item-2/child-1.md`).
- Non-destructive editing: clearing indented content under an existing linked page empties its body (keeping heading and frontmatter) rather than deleting the file from disk.
- No modal sheet/cover: replace the page's existing editor view in-place with the outline editor.
- No live impact count status bar and no blue bullet tinting for items that will turn into pages.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Outline and materialize nested descendant pages in one pass (Priority: P1)

A household member opens any non-contact page (for example `/path1/README.md` or a leaf note like `trips/greece.md`), opens the top-right `[...]` (**Note Actions**) menu, and selects **Outline Mode**. The page's editor swaps in-place to the distraction-free outline editor. They write or edit headings, prose, and nested bullet/checklist/ordered lists — including indented multi-paragraph prose and nested sub-lists under any bullet. When they close Outline Mode (**Done**), Spiti+ creates a dedicated descendant `.md` file for every list item that has indented content or nested children beneath it, rewrites those parent items into standard relative Markdown links, keeps leaf list items inline in their owning page, preserves all surrounding root prose, and switches back in-place to the normal page editor.

**Why this priority**: Rapidly sketching a multi-level project, trip, or household plan in one outline and turning the whole hierarchy into real linked Markdown files on exit is the core purpose of the feature.

**Independent Test**: Open `path1/README.md`, tap `[...]` → **Outline Mode**, enter the canonical multi-level outline (`item 1`, `item 2` with `child 1` containing prose + `child 1.1`/`child 1.2` + trailing prose and `child 2`, `item 3`, and trailing root line), tap **Done**, and verify:
- `path1/README.md` contains `# Path 1`, intro prose, `* item 1`, `* [item 2](item-2.md)`, `* item 3`, and the trailing line.
- `path1/item-2.md` is created containing `# item 2`, `* [child 1](item-2/child-1.md)`, and `* child 2`.
- `path1/item-2/child-1.md` is created containing `# child 1`, `Some content on child 1`, `* child 1.1`, `* child 1.2`, and `Some more content that goes on child 1`.
- No files are created for leaf items (`item 1`, `child 2`, `child 1.1`, `child 1.2`, `item 3`).

**Acceptance Scenarios**:

1. **Given** a saved page `path1/README.md`, **When** a member taps `[...]` → **Outline Mode**, writes nested bullets with indented prose and sub-bullets under `item 2` and `child 1`, and taps **Done**, **Then** `path1/item-2.md` and `path1/item-2/child-1.md` are created at their Option A companion paths with de-indented body content and `# <title>` headings, while `path1/README.md` replaces the indented subtrees with `* [item 2](item-2.md)` and keeps `item 1`, `item 3`, and surrounding prose intact.
2. **Given** a leaf page `trips/greece.md` (not a `README.md`), **When** a member outlines `* Athens` with indented `* Acropolis` and closes Outline Mode, **Then** `trips/greece/athens.md` is created under the leaf's companion directory and `trips/greece.md` links to `[Athens](greece/athens.md)`.
3. **Given** a page that already contains plain nested bullets written in normal editing mode, **When** the member enters **Outline Mode** and taps **Done**, **Then** those existing nested subtrees materialize cleanly into linked descendant pages on close.
4. **Given** bullets using `- `, `* `, `+ `, checklists (`- [ ] `, `- [x] `), or ordered items (`1. `), **When** materialized in Outline Mode, **Then** each promoted item preserves its exact list prefix (e.g., `- [ ] [Book flights](book-flights.md)`).

---

### User Story 2 - View, edit, and extend existing linked descendants in Outline Mode (Priority: P1)

A household member re-opens **Outline Mode** on a page that already links to descendant `.md` files (such as `path1/README.md` after Story 1). Outline Mode hydrates the existing linked descendant pages recursively as a clean, uniform indented outline — omitting redundant top `# Title` headings that repeat the parent bullet label and hiding link chrome — so the member can read the full tree in one view, edit text inside existing descendants, add new indented sub-pages, or rename labels, and commit all creates and updates together on **Done** while preserving every existing file's YAML frontmatter properties.

**Why this priority**: Outline Mode must work smoothly on repeat visits, not only on blank pages; otherwise reopening Outline Mode on an already-outlined page would show collapsed links instead of the tree.

**Independent Test**: Start with `path1/README.md` linking to `path1/item-2.md` (with `icon: 🏠` frontmatter) linking to `path1/item-2/child-1.md`. Enter **Outline Mode** on `path1/README.md`, confirm `child 1` and its prose appear indented under `item 2` without repeating `# item 2` or `# child 1`, add a new indented child under `child 2` and edit a line in `child 1`, tap **Done**, and verify `path1/item-2.md` preserves its frontmatter, `path1/item-2/child-1.md` has the edited line, and `path1/item-2/child-2.md` is created.

**Acceptance Scenarios**:

1. **Given** a page with linked descendant workspace pages (`README.md` → `item-2.md` → `item-2/child-1.md`), **When** the member enters **Outline Mode**, **Then** all reachable descendant workspace pages are recursively projected inline at their corresponding indentation depth without duplicating matching leading `# Title` headings, without showing raw YAML frontmatter, and without special blue page-bullet tinting.
2. **Given** a hydrated outline where an existing descendant page has frontmatter (`Created by`, `due`, `icon`, `pinned`, custom properties), **When** the member edits its indented content in Outline Mode and taps **Done**, **Then** the descendant file updates in place with its frontmatter preserved intact.
3. **Given** a member enters Outline Mode on a page with existing linked descendants and taps **Done** without making changes (and with no unlinked nested items to materialize), **Then** zero files are rewritten and timestamps remain unchanged.
4. **Given** a member renames a hydrated linked bullet's display label (e.g. `item 2` → `Kitchen`), **When** they tap **Done**, **Then** the link stays pointed at `item-2.md` (preserving existing workspace references), the parent bullet updates to `[Kitchen](item-2.md)`, and `item-2.md`'s matching top heading updates to `# Kitchen`.

---

### User Story 3 - Clean in-place authoring with indent ergonomics and safe exit (Priority: P1)

While writing in Outline Mode on iPhone, iPad, or Mac, the member edits directly inside the page view with zero modal chrome, zero live page-count status bars, and zero special bullet color noise — using effortless indentation controls for both bullets and indented prose paragraphs and clear toolbar actions to commit (**Done**) or abandon edits (**Cancel**).

**Why this priority**: Indenting both bullets and continuation prose is the primary writing interaction on mobile touchscreens where there is no physical Tab key, while keeping the surface quiet and focused matches Spiti+'s borderless writing philosophy.

**Independent Test**: Enter Outline Mode on an iPhone simulator, verify no modal sheet appears and no status count bar or blue bullet tinting is shown, type `* Project`, press Return, tap the keyboard bar **Indent** button to nest `* Tasks`, press Return, toggle bullets off and tap **Indent** to write indented prose under `Tasks`, tap **Cancel** → **Discard Changes**, and verify zero files were created; repeat and tap **Done** to confirm both pages are created and the normal page view returns in-place.

**Acceptance Scenarios**:

1. **Given** Outline Mode is active on iPhone or iPad, **When** the keyboard is open, **Then** the formatting bar provides **Outdent** (`decrease.indent`) and **Indent** (`increase.indent`) controls (≥ 44×44pt) alongside Bold, Bullet, and Checklist that work on both list items and continuation prose lines; hardware keyboards and Mac Catalyst also support `Tab`, `Shift+Tab`, `⌘]`, and `⌘[`.
2. **Given** the cursor is on an indented continuation prose line (e.g., `    Some content on child 1`), **When** the user presses Return, **Then** the new line preserves that indentation level so multi-paragraph content stays inside the same child page; pressing Return on a whitespace-only indented line steps indentation out cleanly.
3. **Given** Outline Mode is active, **When** viewing the screen, **Then** it replaces the normal editor in-place inside `WorkspaceDocumentScreen` with leading **Cancel** and trailing **Done** toolbar actions, zero live impact count banners, and uniform neutral bullet styling.
4. **Given** the user taps **Cancel** with unsaved edits, **When** prompted, **Then** they can choose **Discard Changes** (exiting Outline Mode in-place with zero files created or modified) or **Keep Editing**; if no edits were made, **Cancel** exits immediately.

---

### User Story 4 - Offline atomic commit, conflict protection, and save-failure recovery (Priority: P2)

A household member uses Outline Mode while offline or while using a Mac local folder shared with Obsidian. Closing Outline Mode commits all created and updated files atomically in one batch, stamps `Created by` on newly created files when a household roster member is active, refuses to silently overwrite files modified externally while Outline Mode was open, and keeps the Outline Mode editor active for retry if any local save fails.

**Why this priority**: Bulk multi-file creation must uphold Spiti+'s offline reliability, sync consistency, and non-destructive error recovery guarantees.

**Independent Test**: (a) Enter Outline Mode offline, create a 2-level hierarchy, tap **Done**, verify all files appear locally with pending sync state and sync cleanly on reconnect; (b) inject a save failure via `WorkspaceStore.beforeSave`, tap **Done**, confirm Outline Mode remains active with the full draft intact and a high-contrast retry banner, clear the failure, tap **Retry**, and verify all files save cleanly.

**Acceptance Scenarios**:

1. **Given** a synced household workspace (online or offline), **When** Outline Mode commits created and updated pages, **Then** all file writes apply in a single atomic `applyWorkspaceChanges` batch so peers never observe half-written dangling links.
2. **Given** a local save failure during commit, **When** the write fails, **Then** Outline Mode remains active in-place, displays a high-contrast error banner explaining the issue with a **Retry** action, and retains 100% of the user's outline text.
3. **Given** a source page or hydrated descendant page was modified externally (remote sync or Obsidian on Mac local folder) while Outline Mode was active, **When** the user taps **Done**, **Then** Spiti+ detects the snapshot mismatch before writing and surfaces a conflict confirmation rather than silently clobbering the external change.
4. **Given** a household roster with an active current member, **When** Outline Mode creates new descendant `.md` files, **Then** each newly created file includes `Created by` frontmatter matching Spiti+'s standard note creation behavior.

---

### Edge Cases

- **Leaf bullets stay inline**: A bullet with no indented lines beneath it (e.g., `* item 1`, `* child 2`, `* child 1.1`, `* child 1.2`, `* item 3`) MUST NEVER produce a separate `.md` file; it stays a plain bullet in its owning file.
- **Blank lines inside a child's body**: Blank lines separating paragraphs or sub-lists inside an indented child block belong to that child as long as the next non-blank line is still indented deeper than the child's bullet. Trailing blank lines before a less-indented sibling belong to the outer scope, not the child.
- **Variable indentation widths (2 spaces, 4 spaces, tabs)**: De-indenting a child's body strips the minimum leading column width of its non-blank child lines (converting tabs to 2 columns, matching `MarkdownBlocks`), so 2-space, 4-space, and tab-indented outlines all parse cleanly without stray leading whitespace.
- **Fenced code blocks inside indented children**: Lines inside fenced code blocks (` ``` ` / `~~~`) are never parsed as child bullets even if they start with `* `, and relative indentation inside the code block is preserved when de-indented.
- **Duplicate sibling bullet titles**: If two newly materialized sibling bullets share the same slug (e.g., two `* Notes` bullets with children), path allocation tracks already-reserved paths in memory during the pass and assigns unique paths (`notes.md`, `notes-2.md`) via `WorkspacePath.proposeChildPath`.
- **Cyclic or repeated links during hydration**: If `a.md` links to `b.md` and `b.md` links back to `a.md`, or if the same descendant file is linked twice in one tree, hydration tracks visited canonical paths: only the first reachable occurrence expands inline, while cyclic/duplicate occurrences remain collapsed link lines so hydration terminates and commit cannot produce conflicting writes to the same file.
- **External URLs and `/crm/` links**: List items linking to `https://...`, `mailto:...`, or `/crm/...` contacts are never hydrated as inline descendants and never converted into new workspace files even if indented lines follow them (indented lines under an external link remain ordinary indented Markdown in the parent file).
- **Empty or whitespace-only bullet labels**: A bullet with an empty label (e.g., `* ` with indented lines under it) is not promoted to an empty-titled file; its indented lines stay inline in the parent file.
- **Existing linked page with no body or cleared body**: An existing linked bullet (`* [foo](foo.md)`) whose hydrated body was empty stays linked and leaves `foo.md` untouched on commit. If a hydrated descendant had content and the user clears all of its indented lines in Outline Mode, `foo.md` is updated to keep only its heading/frontmatter — Outline Mode NEVER silently deletes existing `.md` files.
- **Moving/re-parenting a hydrated linked bullet**: If a hydrated linked bullet (`* [child](item-2/child-1.md)`) is moved under a different parent in Outline Mode, its existing target path remains valid and its relative Markdown link is recomputed relative to its new parent via `WorkspacePath.relativeLink(from:to:)` without moving or breaking the file.
- **Navigating away while Outline Mode is active (iPad/Mac sidebar or tab switch)**: If `WorkspaceDocumentScreen` disappears while Outline Mode is active and edits were made, it commits clean (non-conflicting) changes automatically so user edits are not silently lost.
- **Existing page is a `/crm/` contact or unsaved draft**: **Outline Mode** is hidden on `/crm/` contact pages and on unsaved drafts until a path exists.
- **Deep nesting & large outlines**: Hydration caps recursion depth safely (max depth 12) and handles 100+ outline lines smoothly without lag.
- **Accessibility & Dynamic Type**: The `[...]` menu entry, in-place Outline Mode toolbar (`Cancel`, `Done`), and keyboard Indent/Outdent controls MUST support VoiceOver labels/hints, ≥ 44×44pt hit targets, Light/Dark contrast, and Accessibility-XXXL Dynamic Type without truncation or overlap.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: `WorkspaceDocumentScreen`'s top-right `[...]` (**Note Actions**) menu MUST include an **Outline Mode** action (`list.bullet.indent`) for non-contact saved pages.
- **FR-002**: Entering **Outline Mode** MUST replace the page's editor view in-place inside `WorkspaceDocumentScreen` (no modal sheet or full-screen cover), switching the navigation bar to display the page title with an `Outline Mode` subtitle, leading **Cancel**, and trailing **Done** (hiding the normal Back, `[...]`, `[+]`, and collaborator presence controls while active).
- **FR-003**: On entry, Outline Mode MUST recursively hydrate the active page and its existing linked workspace descendant `.md` pages into a single indented Markdown outline buffer, stripping each hydrated descendant's redundant leading `# Title` heading while preserving YAML frontmatter out-of-band and guarding against link cycles and duplicate path expansions.
- **FR-004**: While editing in Outline Mode, the in-place outline editor MUST reuse Spiti+'s borderless Markdown text engine (`BlockNoteEditor` / `MarkdownTextView`), render all bullets and hydrated link labels in uniform neutral styling (zero blue bullet tinting and zero live impact count banners), disable single-tap link navigation and the `[>]` sub-note caret, hide `DirectoryCardsFooterView`, visually indent continuation prose lines beneath bullets, and provide touch **Indent** / **Outdent** keyboard bar buttons plus hardware `Tab` / `Shift+Tab` / `⌘]` / `⌘[` shortcuts for both list items and prose lines.
- **FR-005**: Pressing Return on an indented continuation prose line in Outline Mode MUST preserve its current leading indentation; pressing Return on an indentation-only line MUST step indentation out.
- **FR-006**: Closing Outline Mode via **Done** MUST recursively parse the outline buffer into a file plan where:
  - Any list item (bullet `*`/`-`/`+`, checklist `- [ ]`/`- [x]`, or ordered `1.`) with indented child lines (sub-lists or continuation prose) and a non-empty, non-external label becomes a descendant Markdown page (reusing its existing resolved workspace link path if already linked, or proposing a new Option A companion path via `WorkspacePath.proposeChildPath` if unlinked).
  - The parent list item is rewritten to preserve its list marker and link cleanly via `WorkspacePath.relativeLink(from:to:)`.
  - Newly created descendant files begin with `# <label>` followed by their de-indented body (and `Created by` frontmatter when a household roster member is active).
  - Updated existing descendant files preserve their original YAML frontmatter and restore/update their top heading.
  - Leaf list items (no indented content beneath them) remain plain list items inside their owning file with zero extra files created.
  - Non-list content at any level (headings, intro prose, trailing prose, blank lines) stays verbatim in its owning file.
- **FR-007**: Committing the file plan MUST execute atomically through `WorkspaceStore` (a single `applyWorkspaceChanges` batch on synced workspaces; coordinated writes on Mac local folder mode) and skip writing any file whose content did not change, then return in-place to the normal page editor.
- **FR-008**: Before committing, Outline Mode MUST verify that neither the root page nor any hydrated descendant page changed externally since the session opened; if an external change is detected, it MUST surface a conflict prompt rather than silently overwriting external edits.
- **FR-009**: If committing fails locally, Outline Mode MUST stay active in-place with the user's outline text intact and show a high-contrast error banner with **Retry**.
- **FR-010**: Tapping **Cancel** with unsaved edits MUST confirm before discarding (`Discard Changes` / `Keep Editing`); tapping **Cancel** without edits MUST exit Outline Mode immediately with zero workspace writes.
- **FR-011**: All Markdown files created or updated by Outline Mode MUST remain clean, human-readable CommonMark compatible with Obsidian, Git, and peer-to-peer sync with zero proprietary outline metadata embedded in Markdown files.

### Key Entities *(include if feature involves data)*

- **OutlineSessionSnapshot**: Immutable capture taken when entering Outline Mode, holding `rootPath`, the initial hydrated Markdown outline buffer, a map of `hydratedPages` (original path, original raw source, stripped heading text if any, whether it originally had body lines), and `originalSources` for external-conflict detection.
- **OutlineLine / OutlineListItemMeta**: Pure line-level parse structures tracking leading indentation columns, fenced code block state, list marker prefix, display label, and optional existing link target.
- **OutlineCommitPlan**: Deterministic commit output containing `writes: [String: String]` (only files that are new or changed), `createdPaths: [String]`, `updatedPaths: [String]`, and `rootChanged: Bool`.
- **OutlineCommitResult / OutlineConflict**: Structured representation of commit completion, no-op, external-modification conflict, or save failure without losing the user's outline buffer.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Entering Pablo's canonical `/path1/README.md` example in Outline Mode and tapping **Done** produces the exact expected root file (`path1/README.md`) and exactly two new descendant files (`path1/item-2.md` and `path1/item-2/child-1.md`) with exact de-indented contents and zero extra files for leaf bullets (`item 1`, `child 2`, `child 1.1`, `child 1.2`, `item 3`).
- **SC-002**: Re-opening Outline Mode on `path1/README.md` after SC-001 hydrates the exact multi-level outline cleanly in-place with zero modal chrome, zero status count bar, zero blue bullet tinting, zero duplicate `# Title` headings, zero frontmatter leakage, and zero file writes if closed unchanged.
- **SC-003**: Commit planning (`planCommit`) executes in `< 10ms` for outlines up to 500 lines / 50 descendant pages, and typing runs with zero per-keystroke tree-diffing overhead.
- **SC-004**: Committing a multi-page outline on a synced workspace writes all created and updated files in a single atomic `applyWorkspaceChanges` batch, surviving app restart and syncing cleanly offline-to-online with zero duplicate or orphaned files.
- **SC-005**: Injected save failures and simulated external modifications preserve 100% of the user's outline text in-place and succeed cleanly after retry/resolution.
- **SC-006**: Outline Mode UI passes automated `performAccessibilityAudit()` with 0 unexempted failures in Light/Standard and Dark/Accessibility-XXXL on compact iPhone simulator, and builds cleanly on Mac Catalyst.

## Assumptions

- **Option A companion path convention (confirmed)**: Outline Mode reuses `WorkspacePath.proposeChildPath(for:from:existingPaths:)` and `WorkspacePath.slugify(_:)`, matching Spiti+'s existing New Note (`+`) and Create Sub-note (`[>]`) behavior (`"item 2"` → `path1/item-2.md`, `"child 1"` → `path1/item-2/child-1.md`).
- **Non-destructive by design (confirmed)**: Removing a bullet or clearing content under a hydrated linked page in Outline Mode never deletes `.md` files from disk; explicit file deletion remains in `[...]` → **Delete**.
- **Zero Rust / backend changes**: `NotesPeer.applyWorkspaceChanges(writes:deletes:)` already supports atomic multi-file writes and sync broadcasts, so the entire feature lives cleanly in `apps/ios/`.
- **Contacts excluded**: `/crm/` contact pages are flat single-file records without child pages, so **Outline Mode** is omitted from their `[...]` menu (consistent with hiding `[+]` New Note on contacts).
