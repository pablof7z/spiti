# Feature Specification: Unified Home Tab, Embedded Markdown Widgets, and Filtered Todos Links

**Feature Branch**: `master` (tracked as `015-unified-home-and-embedded-widgets`)

**Created**: 2026-12-07

**Status**: Draft

**Input**: Assessment handoff (`.specify/assessments/unify-home-notes-tabs/decision.md`) — unify the separate Home and Notes tabs into a single **Home** destination rooted at `/README.md` (2 top-level destinations: **Home** and **Contacts**), replace the dedicated Home feed with Obsidian/Opensidian-style embedded Markdown widget blocks for pinned and recently modified entries, and make the Todos view reachable from any page via special inline Markdown links such as `[[todo:|Open TODO view]]` and `[[todo:path=^/projects/project1,status=blocked|Blocked TODO items]]`.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Unified Home Destination for Notes and Navigation (Priority: P1)

As a household member opening Spiti+ on iPhone, iPad, or Mac, I want a single **Home** destination rooted at the workspace's `/README.md` page — alongside **Contacts** — instead of separate **Home** and **Notes** tabs, so I have one obvious starting point for household notes, search, and settings, and opening any linked or widget-listed note keeps me in the same navigation stack with predictable Back behavior.

**Why this priority**: Unifying the two overlapping root destinations is the foundation of the entire navigation simplification and eliminates cross-tab disorientation on every launch.

**Independent Test**: Launch Spiti+ on iPhone and iPad/Mac; verify only **Home** and **Contacts** appear as top-level destinations (with the folder hierarchy directly beneath them on iPad/Mac), verify **Home** opens `/README.md`, verify Settings (leading on iPhone) and Search, Note Actions, and New Note (trailing on iPhone) are directly accessible without crowding, open a nested note from **Home**, press Back, and confirm it returns directly to **Home** without switching tabs.

**Acceptance Scenarios**:

1. **Given** a household member opens Spiti+ on a compact phone screen, **When** the workspace loads, **Then** the bottom tab bar shows exactly two tabs — **Home** (selected by default, displaying `/README.md`) and **Contacts** — with no separate **Notes** tab.
2. **Given** a household member opens Spiti+ on a tablet or desktop screen, **When** the workspace loads, **Then** the sidebar top section shows exactly two destinations — **Home** (displaying `/README.md`) and **Contacts** — directly above the expandable workspace note tree.
3. **Given** a household member is viewing the **Home** root page on a compact phone screen, **When** they look at the top navigation bar, **Then** **Settings** is available on the leading side and **Search**, **Note Actions**, and **New Note** are available on the trailing side with comfortable touch spacing and no overlap.
4. **Given** a household member taps any note from **Home** (whether from a standard link, a folder card, or an embedded widget), **When** that note opens and they tap Back, **Then** they stay inside **Home** and return directly to `/README.md` rather than jumping across tabs.
5. **Given** the workspace has a sharing issue or unavailable local notes folder, **When** the member views **Home**, **Then** the status warning banner remains clearly visible at the top of **Home** with a direct path to Settings.
6. **Given** a user navigates with keyboard shortcuts on tablet or desktop, **When** they press `⌘1` or `⌘2`, **Then** `⌘1` navigates to **Home** (`/README.md`) and `⌘2` navigates to **Contacts**.

---

### User Story 2 - Embedded Markdown Widgets for Pinned and Recently Modified Entries (Priority: P1)

As a household member editing `/README.md` or any other note, I want to embed live interactive widgets using simple, readable fenced Markdown blocks (such as ```` ```pinned ```` and ```` ```recent ````) — just like Obsidian and Opensidian — so I can surface pinned notes and recently modified notes wherever I want inside a page, tap any item to open it directly, and still edit or move the underlying plain Markdown cleanly.

**Why this priority**: Embedded widgets replace the retired Home dashboard feed while giving household members full control over layout and making activity lists reusable on any project or folder page.

**Independent Test**: Add a ```` ```pinned ```` block and a ```` ```recent ```` block to `/README.md` in a workspace containing pinned notes, recently edited nested notes, and `/crm/` contacts. Verify both render live inline when reading (with contacts excluded from `recent` by default and items tappable to open on the current navigation stack), verify switching a widget into edit mode reveals the clean raw fenced Markdown so options like `limit` or `path` can be edited, and verify leaving edit mode re-renders the updated live list.

**Acceptance Scenarios**:

1. **Given** a note contains a fenced ```` ```pinned ```` block and one or more workspace entries are marked pinned, **When** the member views the note with the cursor outside that block, **Then** the block renders inline as an interactive list of all pinned entries (showing emoji/icon, title, concise preview, and folder context), and tapping any row opens that entry directly.
2. **Given** a note contains a fenced ```` ```recent ```` block, **When** the member views the note with the cursor outside that block, **Then** the block renders inline as an interactive list of the most recently modified workspace notes sorted newest-first (excluding `/crm/` contacts by default, showing title, concise preview, folder context, and relative time), and tapping any row opens that note directly.
3. **Given** a note contains a widget block with optional key-value configuration lines (such as `limit: 5`, `path: ^/projects`, `excludePinned: true`, or `includeContacts: true`), **When** rendered, **Then** the widget applies those filters and limits live and updates automatically whenever workspace notes are edited, pinned, unpinned, or synced.
4. **Given** a member wants to modify, move, or remove an embedded widget, **When** they activate editing on the widget (for example via its edit/source affordance or by moving the cursor into it), **Then** the raw fenced Markdown block becomes editable as ordinary plain text, and moving focus away restores the live rendered widget.
5. **Given** a member is editing a note and does not remember widget syntax, **When** they open the note or editor insert menu, **Then** they can insert a **Pinned**, **Recent**, or **Todos Link** snippet at the cursor with one tap.
6. **Given** `/README.md` already contains a ```` ```recent ```` widget block, **When** the member views `/README.md`, **Then** automatic root directory file cards are suppressed so top-level files are not duplicated beneath the same page; on subfolder index pages or `/README.md` without a `recent` widget, directory file cards continue to display normally.
7. **Given** a note containing widget blocks is opened in Obsidian, Opensidian, or any plain-text editor, **When** inspected, **Then** the file contains only clean, standard fenced Markdown code blocks with zero hidden or proprietary markup.

---

### User Story 3 - Special Inline Links to Unfiltered and Pre-Filtered Todos Views (Priority: P1)

As a household member writing in `/README.md` or inside a project note like `/projects/project1.md`, I want to write special inline Markdown links — such as `[[todo:|Open TODO view]]` for all open tasks or `[[todo:path=^/projects/project1,status=blocked|Blocked TODO items]]` for a focused subset — so **Todos** stays one tap away from Home or any relevant note without occupying a permanent bottom tab.

**Why this priority**: Retiring the dedicated Home tab removes the old `Views → Todos` row; special filterable links preserve full Todos reachability while unlocking context-specific task rollups inside every project page.

**Independent Test**: Add `[[todo:|Open TODO view]]` to `/README.md` and `[[todo:path=^/projects/project1,status=blocked|Blocked TODO items]]` to `/projects/project1.md` in a workspace with checkboxes across multiple folders and pages with `status: blocked` frontmatter. Verify both render inline as clean clickable links showing only their labels, tap the unfiltered link to confirm all open todos appear, tap the filtered link to confirm only matching `/projects/project1` blocked todos appear with visible removable filter chips, open a source page and navigate back to confirm filters remain intact, and navigate back once more to return to the originating page.

**Acceptance Scenarios**:

1. **Given** a note contains `[[todo:|Open TODO view]]` (or `[[todo:]]`), **When** the member views the note outside edit focus on that link, **Then** it renders cleanly as a clickable link displaying `Open TODO view` (or `Todos` when no label is given) with a clear task-list visual cue and without showing raw bracket syntax.
2. **Given** a member taps `[[todo:|Open TODO view]]`, **When** the destination opens, **Then** the existing **Todos** view pushes onto the current navigation stack with no filters applied, displaying all open checkboxes across the workspace.
3. **Given** a note contains a parameterized link such as `[[todo:path=^/projects/project1,status=blocked|Blocked TODO items]]`, **When** the member taps it, **Then** the **Todos** view opens titled `Blocked TODO items` with the matching filters pre-applied (only open checkboxes on pages whose workspace path matches `^/projects/project1` and whose frontmatter `status` equals `blocked`), and displays those active filters clearly so the user can inspect, clear individual filters, or reset all filters in one tap.
4. **Given** a parameterized `[[todo:...]]` link includes standard Todos filters (`path`, `tag`, `due`, `person`, `scope`, `q`, `sort`) or any custom YAML frontmatter property filter (`<key>=<value>`), **When** opened, **Then** all specified filters combine with AND semantics and any matching sort override applies cleanly.
5. **Given** a member is inside a pre-filtered Todos view opened from a note, **When** they tap a todo to open its source page and tap Back, **Then** they return to the Todos view with the link's filters preserved, and tapping Back again returns to the note containing the `[[todo:...]]` link.
6. **Given** a member moves the text cursor onto a `[[todo:...]]` link to edit it, **When** editing, **Then** the raw `[[todo:...|Label]]` syntax is editable as normal plain text without corruption.

---

### User Story 4 - Starter Home Page and Non-Destructive Upgrade Experience (Priority: P2)

As a household member creating a brand-new workspace or upgrading an existing one, I want new workspaces to start with a helpful `/README.md` that already showcases pinned notes, recent notes, and a Todos link, while existing workspaces keep their `/README.md` completely untouched and still provide an effortless way to reach Todos or add widgets.

**Why this priority**: New users should experience the unified Home immediately without needing to learn syntax, while existing households must never have their hand-written `/README.md` overwritten.

**Independent Test**: (a) Create a fresh workspace and confirm `/README.md` opens in **Home** with a starter Todos link and embedded Pinned and Recent widgets; (b) open an existing workspace whose `/README.md` has custom prose and no widget blocks or `[[todo:...]]` links, confirm `/README.md` is never modified automatically, confirm existing directory file cards still appear below `/README.md`, and confirm Todos remains reachable via Search shortcuts and insertable via the insert menu.

**Acceptance Scenarios**:

1. **Given** a household creates a brand-new workspace, **When** **Home** opens for the first time, **Then** the default `/README.md` contains readable Markdown including a `[[todo:|Todos]]` link and starter ```` ```pinned ```` and ```` ```recent ```` widget blocks.
2. **Given** a household upgrades an existing workspace that already has content in `/README.md`, **When** they launch the updated app, **Then** their `/README.md` is preserved verbatim without automatic edits.
3. **Given** an existing workspace has no `[[todo:...]]` link in `/README.md` yet, **When** the member opens **Search** (before typing a query), **Then** a quick **Todos** shortcut with live open count is available so Todos is never orphaned for upgraded workspaces.

---

### Edge Cases

- **Empty widget results**: A ```` ```pinned ```` block with zero pinned notes, or a scoped ```` ```recent ```` block with zero matching notes, MUST render a compact, clear empty state (e.g., "No pinned notes yet") with its edit affordance still reachable — never an invisible gap or blank box.
- **Invalid or unknown widget options**: Unknown `key: value` lines or malformed regex patterns in a widget block (e.g., `path: [unclosed`) MUST NOT crash or hang the editor; invalid lines are ignored safely or fall back to plain prefix matching with a subtle inline hint when editing.
- **Unclosed fenced widget block**: While a user is mid-typing ```` ```recent ```` before typing the closing ```` ``` ````, it MUST remain normal plain text until properly closed so typing is never interrupted.
- **Widget blocks inside Outline Mode or plain code blocks**: Regular code blocks (e.g., ```` ```swift ````, ```` ```json ````, or untyped ```` ``` ````) MUST continue rendering as ordinary code blocks; inside Outline Mode (Spec 014), widget fenced blocks remain literal fenced Markdown text and are never split into descendant files.
- **Self-reference prevention in `recent`**: A ```` ```recent ```` widget rendered inside `/README.md` (or any page) MUST exclude the currently open page itself by default so editing the page does not redundantly list itself at the top of its own recent widget.
- **Multiple widgets on one page**: A single note containing two or more widget blocks (for example ```` ```pinned ```` above ```` ```recent ````, or two folder-scoped ```` ```recent ```` blocks) MUST render and update each block independently without layout overlap or wrong tap targets.
- **Malformed or unknown `[[todo:...]]` parameters**:
  - `[[todo:]]` and `[[todo:|Todos]]` both open the unfiltered Todos view cleanly.
  - Whitespace around keys/values (e.g., `path = ^/projects/project1, status = blocked`) is trimmed tolerantly.
  - Invalid regex in `path=` falls back safely to case-insensitive path prefix matching instead of crashing.
  - A `[[todo:...]]` link inside an inline code span (`` `[[todo:|example]]` ``) or fenced code block MUST remain literal code text and NOT become clickable.
- **Special characters and paths in `path=`**: Paths with or without a leading `/` (e.g., `^/projects/project1` or `projects/project1`) MUST match workspace paths consistently (normalizing leading `/` against workspace-relative paths like `projects/project1.md` and `projects/project1/sub.md`).
- **Live collaboration around widgets**: When a remote collaborator edits text above or below an embedded widget block, the widget MUST stay aligned with its Markdown range and remote collaborator cursors MUST remain legible and accurately positioned.
- **Offline and local folder mode**: All embedded widgets and `[[todo:...]]` links MUST operate 100% locally and offline in both synced household workspaces and Mac local folder mode, with zero network dependency.
- **Accessibility & Dynamic Type**: Leading **Settings** and trailing **Search** / **Note Actions** / **New Note** on compact screens, rendered widget rows, widget edit buttons, and `[[todo:...]]` links MUST meet minimum 44×44pt touch targets, preserve WCAG AA contrast in Light and Dark appearances, reflow cleanly at Accessibility-XXXL text sizes without clipping, and expose clear VoiceOver labels and reading order.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: Top-level navigation MUST unify the former **Home** and **Notes** destinations into a single **Home** destination rooted at `/README.md`, displaying exactly two top-level destinations (**Home** and **Contacts**) in the compact bottom tab bar and in the tablet/desktop sidebar top section above the workspace note tree.
- **FR-002**: On compact screens, the **Home** root screen (`/README.md`) MUST place **Settings** in the leading navigation bar position and **Search**, **Note Actions**, and **New Note** in the trailing position; tablet and desktop layouts MUST keep **Search** and **Settings** in the sidebar toolbar.
- **FR-003**: Keyboard navigation shortcuts MUST map `⌘1` to **Home** (`/README.md`) and `⌘2` to **Contacts**, removing the redundant separate Notes shortcut while retaining `⌘N` (New Note), `⌘K`/`⇧⌘F` (Search), `⌘,` (Settings), and `⌘[`/`⌘]` (Back/Forward).
- **FR-004**: Opening any note from **Home** (via links, folder cards, or embedded widgets) MUST push within **Home**'s navigation stack (or select the note in the split detail view on tablet/desktop) with zero cross-tab switches, so Back returns cleanly to **Home**.
- **FR-005**: The document surface MUST recognize Obsidian/Opensidian-style fenced Markdown widget blocks for at least `pinned` and `recent` (and optionally `due` for upcoming due-dated entries), supporting optional `key: value` lines inside the fence:
  - `limit`: positive integer cap on displayed entries (default: unlimited for `pinned`, `10` for `recent`, `10` for `due`).
  - `path`: path prefix or regular expression filter matching normalized workspace paths (with leading `/` normalized).
  - `excludePinned`: boolean (`true`/`false`) to omit pinned entries from `recent` (default `true` when a `pinned` widget also appears on the same page, `false` otherwise).
  - `includeContacts`: boolean (`true`/`false`) to include `/crm/` contact entries in `recent` (default `false`; `pinned` includes pinned contacts by default).
  - `days`: positive integer horizon for `due` widgets (default `7`, including overdue entries).
- **FR-006**: When the editing cursor is outside a recognized widget fenced block, the document surface MUST render the block inline as an interactive live widget showing matching entries (icon/emoji, title, concise preview, folder context, relative time or due badge as applicable), excluding the hosting page itself from `recent` results by default, and opening any tapped entry directly on the current navigation stack.
- **FR-007**: Users MUST be able to switch any rendered embedded widget into plain-text Markdown editing mode (via an accessible edit control or cursor navigation) to inspect, edit, reorder, or delete the raw fenced block, and return to live rendered mode once editing moves away.
- **FR-008**: Embedded widgets MUST refresh automatically whenever workspace content, pinning state, due dates, or sync updates change, with zero manual reload required.
- **FR-009**: When `/README.md` contains an embedded `recent` widget block, the app MUST suppress the automatic root directory file cards footer on `/README.md` to prevent duplicate file listings; directory file cards MUST remain active on nested directory pages and on `/README.md` when no `recent` widget is present.
- **FR-010**: The document parser and editor MUST recognize inline special Todos links of the form `[[todo:<query>|<label>]]` and `[[todo:<query>]]` (outside fenced code blocks and inline code spans), rendering only the display label (defaulting to `Todos` when omitted) with a clear interactive link appearance when not being edited, and revealing raw Markdown text when the cursor edits the link.
- **FR-011**: Tapping a `[[todo:...]]` link MUST push the **Todos** view onto the current navigation stack pre-populated with any parsed query filters (combinable via `,` or `&`) and titled with the link's custom label when provided:
  - `path=<prefix-or-regex>` — filters todos to pages whose normalized workspace path matches the regex or path prefix (supporting leading `/` such as `^/projects/project1`).
  - `tag=<tag>` — filters by inline or page-level `#hashtag`.
  - `due=<overdue|week|any>` — filters by due status.
  - `person=<me|mine|unassigned|name>` — filters by household member assignment or mention.
  - `scope=<notes|contacts>` — filters to notes only or contacts only.
  - `q=<text>` — pre-fills text search.
  - `sort=<recent|oldest|due|name|count>` — sets the initial sort order for that opened Todos session.
  - `<property>=<value>` (any other key, e.g., `status=blocked`) — filters todos to pages whose YAML frontmatter property `<property>` matches `<value>` (case-insensitive).
- **FR-012**: Any path-pattern or frontmatter-property filters applied by a `[[todo:...]]` link MUST appear as clear, removable active filter chips inside the **Todos** view alongside existing filters, and MUST reset cleanly via **Reset Filters**.
- **FR-013**: The editor or note actions MUST offer an easy **Insert** action for inserting a `pinned` widget, `recent` widget, or `[[todo:|Todos]]` link snippet at the cursor without requiring users to memorize syntax.
- **FR-014**: Newly created workspaces MUST initialize `/README.md` with clean starter Markdown containing a `[[todo:|Todos]]` link and starter ```` ```pinned ```` and ```` ```recent ```` widget blocks; existing workspaces MUST NEVER have their `/README.md` automatically altered on upgrade, and **Search** (when empty) MUST include a quick **Todos** entry with live open count so upgraded workspaces keep immediate access to Todos.
- **FR-015**: All Markdown files using embedded widget blocks or `[[todo:...]]` links MUST remain plain, human-readable text with zero proprietary binary or hidden metadata, functioning identically offline, across peer-to-peer sync, and in local folder mode.
- **FR-016**: All updated screens, toolbars, embedded widgets, and special links MUST comply with Apple HIG and pass automated accessibility audits with zero unresolved issues in Light/Standard and Dark/Accessibility-XXXL on compact phone screens, and work cleanly on tablet and desktop layouts.

### Key Entities

- **EmbeddedWidgetBlock**: A fenced Markdown block inside a note specifying a widget type (`pinned`, `recent`, `due`), optional `key: value` configuration (`limit`, `path`, `excludePinned`, `includeContacts`, `days`), and its source text span in the note.
- **TodoViewLink**: A special inline Markdown link (`[[todo:<query>|<label>]]`) carrying a display label, parsed initial filter criteria (standard Todos filters plus optional path-pattern and frontmatter-property filters), optional initial sort order, and its source text span in the note.
- **TodoPropertyFilter**: A key-value frontmatter constraint (e.g., `status = blocked`) evaluated case-insensitively against each source page's YAML frontmatter properties during Todos filtering.
- **TodoPathPatternFilter**: A normalized workspace-path filter (regular expression with safe prefix fallback) matching pages under a target path or subtree (such as `^/projects/project1`).

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: 100% of note taps from **Home** (via embedded widgets, links, or cards) open within **Home**'s navigation flow with zero cross-tab switches, and tapping Back returns to **Home** on the first tap.
- **SC-002**: Top-level navigation is reduced to exactly 2 destinations (**Home** and **Contacts**) across phone, tablet, and desktop layouts, eliminating the duplicate Home/Notes entry points.
- **SC-003**: Embedded `pinned`, `recent`, and `due` Markdown widgets render live results within 50ms of page open or workspace edit in a 100-page workspace, and round-trip cleanly as readable plain Markdown with zero syntax corruption across edits and sync.
- **SC-004**: 100% of tested `[[todo:...]]` link variants — unfiltered (`[[todo:|Open TODO view]]`), path regex/prefix (`path=^/projects/project1`), frontmatter property (`status=blocked`), tag/due/person/scope/search/sort combinations, malformed/invalid regex fallback, and code-block exclusion — resolve deterministically and preserve active filters across page drill-down and Back navigation.
- **SC-005**: All modified navigation bars, embedded widgets, and special links pass automated accessibility verification with zero unresolved failures in both Light/Standard and Dark/Accessibility-XXXL on compact phone screens and build/run cleanly on desktop.

## Assumptions

- **Obsidian/Opensidian fenced-block convention**: Using standard triple-backtick fenced blocks (` ```pinned `, ` ```recent `, ` ```due `) with simple `key: value` config lines matches familiar Obsidian/Opensidian widget patterns, degrades cleanly as readable Markdown in external editors, and avoids inventing HTML or opaque markup.
- **Wikilink-style `[[todo:...]]` syntax**: Following Pablo's explicit examples (`[[todo:|Open TODO view]]` and `[[todo:path=^/projects/project1,status=blocked|Blocked TODO items]]`), Spiti+ adopts `[[todo:<params>|<label>]]` for special Todos view links; regular note links continue using standard Markdown `[label](path.md)` syntax unchanged.
- **Frontmatter property matching for `status=blocked`**: Because Spiti+ already supports arbitrary YAML frontmatter properties on notes (such as `status: blocked`), non-reserved `key=value` pairs inside `[[todo:...]]` match page YAML frontmatter properties case-insensitively.
- **Due This Week continuity**: Retiring the dedicated Home tab removes the hard-coded Due This Week section, while both `[[todo:due=week|Due This Week]]` links and the optional ```` ```due ```` widget block keep upcoming due-date visibility immediately available to any household that wants it.
- **Root directory cards deduplication**: Suppressing automatic root directory cards on `/README.md` only when a ```` ```recent ```` widget is present avoids duplicate listings while keeping existing workspaces (whose `/README.md` has no widget blocks yet) working smoothly out of the box.
- **Zero sync-layer changes**: Synced modification timestamps, frontmatter `pinned: true`, `due: YYYY-MM-DD`, custom frontmatter properties, and plain Markdown bodies already sync across peers, so this feature requires no storage format or sync protocol changes.
