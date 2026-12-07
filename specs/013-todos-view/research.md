# Phase 0 Research: Workspace Todos View

**Feature**: `013-todos-view` | **Date**: 2026-12-07

## Research Decisions

### 1. Navigation Placement (Home `Views` Section — No New Tab)

- **Decision**: Expose **Todos** as a native `NavigationLink` row inside a new **Views** section on the **Home** tab (`HomeTabView`), using SF Symbol `checklist` and a trailing open-todo count badge. Keep the bottom tab bar (`Home`, `Notes`, `Contacts`), iPad/Mac sidebar top section (`Home`, `Notes`, `Contacts`), and `Go` menu shortcuts (`⌘1`–`⌘3`) unchanged.
- **Rationale**:
  - Preserves Spiti+'s clean 3-tab structure (**Home**, **Notes**, **Contacts**) while establishing a natural **Views** section on **Home** that can host future cross-page views without crowding the tab bar or sidebar.
  - Because `HomeTabView` is shared across iPhone, iPad, and Mac Catalyst (inside `NavigationStack`), placing **Todos** there gives every form factor the exact same entry point and push/back navigation for free.
  - Using `checklist` avoids colliding with `checkmark.circle`, which `WorkspaceSidebarIconKind.checklist` already uses for individual checklist-heavy notes in the sidebar tree.
- **Alternatives considered**:
  - *4th top-level tab + sidebar item*: Rejected per owner feedback — keep top-level tabs minimal and group cross-page views under a **Views** section in **Home**.
  - *Filter inside Search sheet*: Rejected — Todos is an ongoing operational view, not an ephemeral search modal; it needs direct checkbox completion and dedicated sorting/filtering.

### 2. Source-Page Navigation & Filter State Preservation

- **Decision**: Push `TodosView` onto `HomeTabView`'s existing `NavigationStack`, and push source pages from `TodosView` onto that same stack via `WorkspaceDestinationRouter` (`Home` → `Todos` → `Page`).
- **Rationale**:
  - When a household member filters Todos (e.g. `#errands`, sorted by `Most Recent`), taps a todo to inspect context on its page, and taps `< Todos`, they return directly to their filtered Todos list—and tapping `< Home` returns to Home.
  - Reusing `WorkspaceDestinationRouter` automatically provides full block editor, properties sheet, collaborator presence, save-failure retry banner, and hierarchy navigation with zero duplicated editor wiring and zero changes to `WorkspaceSplitView` or `WorkspaceSidebarOutlineView`.
- **Alternatives considered**:
  - *Calling `onOpenEntry(path)` to switch tabs/sidebar selection*: Rejected for Todos row taps because switching tabs loses the Back return path to the filtered Todos list.

### 3. Recency Semantics Without Polluting Markdown

- **Decision**: Define **Recency** (`Most Recent` / `Oldest First`) using each source page's existing `updatedAt: Date` (`updated_at_ms` synced via Loro in `crates/notes-peer`, or file mtime in Mac `NotesFolder`), sorting page groups while keeping todos inside each page in natural Markdown document order.
- **Rationale**:
  - Constitution Principle III mandates that Markdown files remain clean, readable, and editable by household members. Injecting synthetic per-line timestamps (e.g. `<!-- 2026-12-07 -->`) would pollute plain-text notes and break readability.
  - Page `updatedAt` already exists, is already synced peer-to-peer over Iroh (`PeerNote.updatedAtMs`), and is already surfaced in `WorkspaceEntrySummary.updatedAt`.
  - Preserving document order inside each page keeps parent checkboxes and indented sub-tasks together instead of scrambling hierarchies.
- **Alternatives considered**:
  - *Appending hidden timestamps to every checkbox line*: Rejected — violates Constitution Principle III and degrades human readability in plain-text editors.
  - *Flat ungrouped list sorted by page recency*: Rejected — user explicitly asked for items **"Grouped by page which they belong to"**.

### 4. Checkbox Extraction Parity & Safe Direct Toggling

- **Decision**: Extract todos using `MarkdownBlocks.parse(NoteDocument(source).body)` (filtering for `.checklist(checked: false, indentLevel:)` with non-empty trimmed display text) and toggle via `MarkdownBlocks.toggleAndSortChecklist(in:atLineLocation:)` with a safe re-location fallback if a remote edit shifted offsets.
- **Rationale**:
  - `MarkdownBlocks.parse` already handles fenced code blocks (` ``` ` / `~~~`), all list markers (`-`, `*`, `+`), checked states (`[x]` / `[X]`), nested indentation, and link parsing. Reusing it guarantees 100% parity between the editor and the Todos view with zero parser drift.
  - `MarkdownBlocks.toggleAndSortChecklist` preserves Spiti+'s smart checklist auto-sort behavior (moving checked items and their nested children cleanly to the bottom of their checklist run) while `NoteDocument.replacingBody(with:)` preserves YAML frontmatter byte-for-byte.
  - Including an **Undo** toast banner for ~4 seconds after checking an item satisfies Nielsen #3 (User Control and Freedom) and #5 (Error Prevention), because completing an item immediately removes it from an "unmarked checkboxes" view.
- **Alternatives considered**:
  - *Regex scan over raw file string*: Rejected — would falsely capture checkboxes inside YAML frontmatter or fenced code blocks.
  - *Confirmation dialog before checking off*: Rejected — adds friction to the most common action; instant completion + non-blocking Undo toast is far better UX (Nielsen #3: "Undo beats 'Are you sure?' dialogs").

### 5. Useful, Grounded Filters & Progressive Disclosure (UX Heuristics + iOS HIG)

- **Decision**: Support combinable (AND) filters grounded strictly in existing Spiti+ Markdown metadata:
  1. **Search** (`.searchable` with Spiti+'s typo-tolerant `TypoQuery` matching across todo text, page title, folder path, tags, and mentions)
  2. **Due** (`All`, `Overdue`, `Due This Week`, `Has Due Date` — from page frontmatter `due: YYYY-MM-DD`)
  3. **Tag** (`#hashtag` — matching tags on the todo line itself OR inherited from its parent page; only tags present on open todos are offered)
  4. **Person** (`Mine`, specific member, `Unassigned` — matching inline `[@Name](household-member:uuid)` mentions on the todo line OR page frontmatter `Assigned to`; hidden when workspace has no roster/assignments/mentions)
  5. **Scope** (`All Pages`, `Notes`, `Contacts`, specific top-level folder, or specific page)
- **Presentation**:
  - Toolbar trailing controls: **Filter** `Menu` (`line.3.horizontal.decrease.circle` / `.fill` when active) and **Sort** `Menu` (`arrow.up.arrow.down`).
  - Compact quick-filter chip bar inside the first list section (using `TagFlowLayout` so chips wrap cleanly at AXXXL accessibility sizes, matching `ContactsView` and `SearchView`) exposing high-frequency 1-tap toggles (`Due Soon`, `Mine` when applicable, and top `#tags` on open todos), plus removable active-filter pills whenever a toolbar filter is active.
  - Empty filtered state shows active filter summary + single-tap **Reset Filters** CTA.
- **UX Heuristic & HIG Check**:
  - *Krug #1 (Don't Make Me Think)*: Plain labels ("Due This Week", "Most Recent", "Oldest First", "Reset Filters").
  - *Nielsen #1 (Visibility of System Status)*: Filled filter icon + active filter pills + live open count (e.g. `"4 of 18 open"` when filtered) + relative modified timestamps on page headers.
  - *Nielsen #6 (Recognition over Recall)*: Shows only tags/folders/people that actually have open todos instead of empty lists.
  - *Nielsen #8 (Minimalism)*: Keeps deep facets (Folder, Page, Overdue, Unassigned) in the native toolbar `Menu` rather than cluttering the list with 4 stacked filter rows.
  - *iOS HIG*: Native `.insetGrouped` `List`, `.searchable`, `Menu`, 44×44pt checkbox buttons, semantic system colors + `HighContrastTint`, Dynamic Type scaling via `TagFlowLayout` and `.fixedSize(horizontal: false, vertical: true)`.

### 6. Sort Persistence & Scope in UI Tests

- **Decision**: Persist `TodoSortOption` in `UserDefaults` (`"todos-sort-order"`, using the app's existing `preferences` / `@AppStorage` with test isolation via `SPITI_UI_REVIEW_ID`), while keeping filter selections in `@State` (ephemeral across cold relaunches, preserved across in-tab navigation).
- **Rationale**:
  - Users have a stable preference for how they scan todos (e.g. Most Recent vs Due Date), so sort order should stick.
  - Persisting restrictive filters across cold restarts often confuses users ("Where did all my todos go?"), violating Nielsen #5; ephemeral filters with clear active indicators prevent hidden-filter traps.
- **Alternatives considered**:
  - *Persisting filters in UserDefaults*: Rejected — high risk of users forgetting a filter is active on a later day and thinking tasks vanished.
  - *Not persisting sort order*: Rejected — forcing a user who prefers "Due Date" or "Oldest First" to re-pick it every launch creates unnecessary friction.
