# Feature Specification: Workspace Todos View

**Feature Branch**: `master` (tracked as `013-todos-view`)  
**Created**: 2026-12-07  
**Status**: Draft  
**Input**: User description: `add a "Todos" view that shows all items across all pages that have an unmarked checkbox. Grouped by page which they belong to. With filters to make it useful.` + `and sorting for example ability to sort by recency`

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Browse and Complete Unchecked Todos Grouped by Page (Priority: P1)

As a household member, I want a dedicated **Todos** view in Spiti+ that gathers every unmarked checkbox across all workspace pages (notes, nested pages, and contacts), grouped under the page each item belongs to, so I can see all open household tasks in one place, check items off directly, or jump straight into any source page.

**Why this priority**: Gathering scattered checkboxes across Markdown pages into one actionable list is the core purpose of the feature.

**Independent Test**: Seed a workspace with multiple pages containing both unchecked (`- [ ]`) and checked (`- [x]`) checkboxes, code-block checkboxes, and a contact page with an open checkbox. Open the **Todos** view, verify only non-empty unchecked items appear grouped under their respective pages, toggle one complete (and undo it), and tap another to open its source page and navigate back.

**Acceptance Scenarios**:

1. **Given** a workspace with unchecked checkboxes across root `README.md`, nested notes, and `/crm/` contact pages, **When** the user opens **Home**, taps **Todos** in the **Views** section, **Then** all non-empty unmarked checkboxes (`- [ ]`, `* [ ]`, `+ [ ]`) appear grouped in sections by their source page, while marked checkboxes (`[x]` / `[X]`) and checkboxes inside fenced code blocks are excluded.
2. **Given** a page group in **Todos**, **When** the user scans the section header, **Then** they see the page title (with its emoji icon if set), open-item count, folder/contact context when relevant, due badge if the page has a `due:` date, and relative modification time.
3. **Given** an unchecked item displayed in **Todos**, **When** the user taps its checkbox button, **Then** the item is marked `[x]` in its source Markdown file (preserving auto-sort behavior and syncing through normal workspace storage), disappears from the unchecked list, and displays a temporary **Undo** banner that reverts the checkbox back to `[ ]` if tapped.
4. **Given** an unchecked item or page section header in **Todos**, **When** the user taps the item text or page header, **Then** the source page opens in the editor, and navigating back returns to **Todos** with active filters and sort order preserved.
5. **Given** a workspace with zero unchecked checkboxes, **When** the user opens **Todos**, **Then** a clean empty state ("All Caught Up") is shown with a direct action to open **Notes**.

---

### User Story 2 - Filter Todos by Search, Due Status, Tag, Person, and Scope (Priority: P1)

As a household member reviewing a busy list of todos across many pages, I want practical filters grounded in my existing Markdown notes—keyword search, due status, `#tags`, household person (`Assigned to` or inline `@mention`), and page/folder scope—so I can quickly narrow down to what needs attention right now.

**Why this priority**: A workspace-wide checkbox rollup becomes noisy without fast, self-evident filtering across the metadata household members already put in notes.

**Independent Test**: In a multi-page workspace containing tagged notes, due-dated pages, assigned/mentioned household members, and nested folders/contacts, apply each filter individually and in combination, verify only matching items and non-empty page groups remain, and verify **Reset Filters** restores the full list.

**Acceptance Scenarios**:

1. **Given** open todos across multiple pages, **When** the user enters a keyword in the native search bar (including minor typos matching Spiti+'s search behavior), **Then** only todos whose text, page title, folder path, tags, or mentions match remain visible, grouped under their pages.
2. **Given** open todos on pages with and without YAML `due:` dates, **When** the user selects a due filter (**Overdue**, **Due This Week**, or **Has Due Date**), **Then** only todos belonging to pages matching that due criteria are shown.
3. **Given** open todos with inline `#hashtags` or on pages containing `#hashtags`, **When** the user selects a tag filter (via quick chip or the Filter menu), **Then** only todos matching that tag (either on the item line or inherited from its page) are shown, and only tags present on open todos are offered.
4. **Given** a linked household roster with pages using `Assigned to` or todo lines containing inline `[@Name](household-member:...)` mentions, **When** the user filters by **Mine** (current member), a specific household member, or **Unassigned**, **Then** only matching todos are shown. When no roster or assignments exist, person filter controls stay hidden.
5. **Given** open todos across root notes, subfolders (e.g. `projects/`), and `/crm/` contacts, **When** the user filters by scope (Notes only, Contacts only, a specific folder, or a specific page), **Then** only todos from pages in that scope are shown.
6. **Given** active filters that match zero todos, **When** the list updates, **Then** an explicit empty-filter state explains that no todos match the active filters and provides a single-tap **Reset Filters** button.

---

### User Story 3 - Sort Grouped Todos (Including Recency) (Priority: P1)

As a household member, I want to sort the **Todos** view—for example by recency so recently updated pages rise to the top, or by oldest first, due date, page name, or open-item count—so I can review tasks in the order that fits my current workflow.

**Why this priority**: Users explicitly requested sorting with recency as the primary example; without sorting, active pages get buried behind old or alphabetically earlier pages.

**Independent Test**: Seed pages with distinct `updatedAt` timestamps, `due:` dates, titles, and open checkbox counts. Switch between **Most Recent**, **Oldest First**, **Due Date**, **Page Name**, and **Most Todos**, verify deterministic section ordering while items within each page stay in document order, and verify the selected sort order persists across view reloads.

**Acceptance Scenarios**:

1. **Given** multiple pages with unchecked checkboxes modified at different times, **When** **Most Recent** (the default sort) is active, **Then** page groups are ordered from most recently updated page to oldest, with tie-breaking by page title A–Z.
2. **Given** the user opens the toolbar **Sort** menu and chooses **Oldest First**, **Then** page groups reorder from least recently updated page to most recently updated, helping surface neglected tasks.
3. **Given** the user chooses **Due Date**, **Then** pages with `due:` dates appear first (earliest/most overdue first), followed by pages without a due date (ordered by recency then title).
4. **Given** the user chooses **Page Name** or **Most Todos**, **Then** page groups reorder alphabetically (A–Z) or by descending count of matching open todos (tie-breaking by recency then title).
5. **Given** any sort mode, **When** viewing items inside a page section, **Then** the items remain in their Markdown document order so parent checkboxes and nested sub-tasks stay coherent.

---

### Edge Cases

- **Fenced code blocks**: `- [ ] example` inside triple-backtick or tilde code fences MUST NOT appear as a todo.
- **Empty checkboxes**: `- [ ]` or `- [ ]   ` with no non-whitespace label text MUST NOT appear as a blank todo row.
- **Nested sub-tasks**: Indented checkboxes (`  - [ ] sub-item`) MUST be included with visual indentation (capped cleanly on narrow screens and accessibility text sizes) and remain attached below their parent in document order.
- **Duplicate checkbox text on the same page**: Two identical lines (`- [ ] Call back`) on the same page MUST have distinct stable identities and toggling one MUST only toggle that exact occurrence.
- **Concurrent remote sync while Todos is open**: If an Iroh peer edits a page before the user taps a checkbox, toggling MUST safely re-locate the intended checkbox line (or no-op gracefully if already checked/deleted) rather than corrupting an unrelated line.
- **Local save failure**: If writing the toggled checkbox fails (e.g. disk full or folder conflict), the error MUST be surfaced with a retry path and the local draft preserved.
- **Inline Markdown syntax in todo text**: Inline `[@Name](household-member:uuid)` mentions, `[Link](target.md)` links, `**bold**`, `*italic*`, and `` `code` `` MUST render cleanly as readable text without raw Markdown syntax leakage.
- **Unlinked / Mac local folder mode**: Todos MUST work identically in both Iroh-synced SQLite storage and Mac local folder mode, 100% offline.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: The app MUST expose **Todos** as a navigation row inside a new **Views** section on the **Home** tab (no new bottom tab or sidebar root item), showing its icon and live open-todo count and pushing the **Todos** view inside Home's navigation stack across iPhone, iPad, and Mac Catalyst.
- **FR-002**: The workspace index MUST extract every non-empty unmarked Markdown checkbox item (`- [ ]`, `* [ ]`, `+ [ ]`, outside fenced code blocks) across all workspace `.md` files using `MarkdownBlocks.parse(NoteDocument(source).body)`.
- **FR-003**: Todos MUST be grouped by their source page (`path`), displaying page title, icon (frontmatter emoji or semantic fallback), open matching count, folder/contact context, due badge (when present), and relative modified timestamp.
- **FR-004**: Users MUST be able to toggle any todo checkbox directly from the **Todos** view, updating the source Markdown file via `MarkdownBlocks.toggleAndSortChecklist` (preserving frontmatter via `NoteDocument.replacingBody`), and reverse an accidental completion via a transient **Undo** action.
- **FR-005**: Tapping a todo's text or its page header MUST open the source Markdown page inside the Todos navigation stack so tapping Back returns to **Todos** with filter and sort state intact.
- **FR-006**: The **Todos** view MUST provide native `.searchable` text filtering and combinable (AND) filters for: **Due** (`All`, `Overdue`, `Due This Week`, `Has Due Date`), **Tag** (item-level or page-level `#hashtag`), **Person** (`Mine`, specific household member via page `Assigned to` or item `@mention`, `Unassigned` — shown only when relevant data/roster exists), and **Scope** (`All Pages`, `Notes`, `Contacts`, specific top-level folder, or specific page).
- **FR-007**: Active filters MUST be visibly indicated (filled filter control, active filter pills with one-tap removal, matching/total count, and a one-tap **Reset Filters** action when no items match).
- **FR-008**: The **Todos** view MUST provide a **Sort** control supporting at minimum: **Most Recent** (default, by page `updatedAt` descending), **Oldest First** (by page `updatedAt` ascending), **Due Date** (earliest page `due:` first, undated pages last), **Page Name** (A–Z), and **Most Todos** (matching item count descending). Items inside each page MUST preserve document line order.
- **FR-009**: The selected sort order MUST persist across launches in app preferences (isolated in UI review test runs); active filters stay preserved across navigation within the session and default to unfiltered on cold launch.
- **FR-010**: All Markdown files MUST remain clean, human-readable plain text with zero proprietary metadata injected into checkbox lines.
- **FR-011**: The **Todos** view MUST comply with Apple HIG and pass `performAccessibilityAudit()` in Light/Standard and Dark/Accessibility-XXXL on compact iPhone simulator, and compile cleanly for Mac Catalyst.

### Key Entities

- **WorkspaceTodoItem**: A single non-empty unmarked checkbox extracted from a workspace Markdown page (page path, line location, occurrence index, indent level, raw/display text, item-level tags, item-level mentioned member IDs, effective tags = item ∪ page tags, effective assignee/mention IDs = item mentions ∪ page `Assigned to`, inherited page metadata).
- **WorkspaceTodoPageGroup**: A page containing one or more matching `WorkspaceTodoItem`s, carrying page summary metadata (`path`, `title`, `icon`, `updatedAt`, `dueDate`, `directoryLabel`, `isContact`, `tags`, `assignedToID`) and its ordered list of matching items.
- **TodoFilterState**: Combinable query/filter state (`searchQuery`, `dueFilter`, `selectedTag`, `personFilter`, `scopeFilter`) with active-count and reset helpers.
- **TodoSortOption**: Enumerated page-group ordering mode (`mostRecent`, `oldestFirst`, `dueDate`, `pageName`, `mostTodos`).
- **CompletedTodoUndoState**: Transient state capturing the last todo checked off from the Todos view (`pagePath`, `rawLineText`, `displayText`, `lineLocation`) to allow single-tap reversal.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Opening **Todos** in a 100-page workspace renders all grouped unchecked checkboxes synchronously with < 50ms indexing/filtering latency on device/simulator.
- **SC-002**: 100% of unit-tested Markdown edge cases (unchecked vs checked `[x]`/`[X]`, fenced code blocks, blank checkboxes, nested sub-tasks, duplicate lines, inline mentions/tags/links, undo toggle, all 5 sort modes, and all combinable filters) pass deterministically.
- **SC-003**: Checking off a todo from **Todos** updates the underlying `.md` file immediately, removes it from the view, and tapping **Undo** restores the exact unchecked line in the source `.md` file.
- **SC-004**: Simulator UI review tests pass with zero failures and zero `performAccessibilityAudit()` issues in both Light/Standard and Dark/Accessibility-XXXL on iPhone, and the app compiles cleanly for Mac Catalyst.

## Assumptions

- Recency sorting uses each page's synced `updatedAt` timestamp (`updated_at_ms` in Loro metadata for synced workspaces; file modification date for Mac local folders), because Spiti+ stores clean Markdown without per-line timestamps.
- Page-level `due: YYYY-MM-DD`, `Assigned to`, and `#hashtags` inherit down to todos on that page, while item-level `#hashtags` and inline `@mentions` on a checkbox line also match Tag and Person filters directly.
- **Todos** lives under a **Views** section in the **Home** tab rather than adding a 4th tab or sidebar destination, keeping Spiti+'s top-level navigation focused (**Home**, **Notes**, **Contacts**) and leaving room for future saved/smart views under **Views**.
