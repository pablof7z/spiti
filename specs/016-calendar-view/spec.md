# Feature Specification: Workspace Calendar View

**Feature Branch**: `master` (tracked as `016-calendar-view`)  
**Created**: 2026-12-08  
**Status**: Draft  
**Input**: User description: `let's add a calendar view, on the mac we link it under Home. it shows a calendar with the exact same filters (ideally the same code) as todo. TODO view we'll also link from here, under Calendar. In Calendar view we'll show a calendar in different views: Week, Month. we'll grab any item that has either a frontmatter of date (for the whole day), due (when the item is due), or date-range (start/end time with optional times).`

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Browse Scheduled Items in Week and Month Views (Priority: P1)

As a household member, I want a dedicated **Calendar** view in Spiti+ that gathers every workspace note and contact carrying a frontmatter `date` (whole day), `due` (due date), or `date-range` (start/end dates with optional times), and displays them in switchable **Week** and **Month** views, so I can see upcoming household plans, appointments, trips, and deadlines at a glance and open any item's Markdown page with one tap.

**Why this priority**: Viewing all dated household notes on a calendar—across whole-day events, due dates, and multi-day or timed ranges—is the core user value of the feature.

**Independent Test**: Seed a workspace with notes containing `date: YYYY-MM-DD`, `due: YYYY-MM-DD`, an all-day multi-day `date-range`, and a timed `date-range` (plus a `/crm/` contact with a `due:` date and an undated note). Open **Calendar**, switch between **Week** and **Month** views, navigate forward/backward and back to **Today**, verify every dated item appears on the right day(s) and time(s) while undated notes are excluded, and tap an item to open its source note and return with Calendar state preserved.

**Acceptance Scenarios**:

1. **Given** workspace notes and contacts with valid `date`, `due`, or `date-range` frontmatter properties (and undated notes), **When** the user opens **Calendar**, **Then** every item with a valid `date`, `due`, or `date-range` appears on the calendar while undated pages do not.
2. **Given** a note with `date: 2026-12-15`, **When** viewed in **Week** or **Month** view, **Then** it appears as a whole-day item on December 15.
3. **Given** a note with `due: 2026-12-12`, **When** viewed in **Week** or **Month** view, **Then** it appears on December 12 with a clear visual **Due** distinction (and an overdue indicator when before today) that does not rely on color alone.
4. **Given** a note with a date-only `date-range` (such as `2026-12-20 to 2026-12-24`), **When** viewed in **Week** or **Month** view, **Then** it spans every calendar day from start through end inclusively as a whole-day range.
5. **Given** a note with a timed `date-range` (such as `2026-12-15 09:30 to 11:00` or `2026-12-15 14:00 to 2026-12-17 16:00`), **When** viewed in **Week** view, **Then** it displays its start and end times in chronological/time-blocked position (and shows its start time cue in **Month** view).
6. **Given** a user switches between **Week** and **Month** views, steps to previous/next periods, or taps **Today**, **Then** the calendar updates immediately, preserves the focused date context across view switches, and remembers the chosen view mode (**Week** or **Month**) across launches.
7. **Given** any calendar item displayed in **Week** or **Month** view, **When** the user taps or clicks it, **Then** its source Markdown page opens in the editor, and navigating Back returns to **Calendar** at the same view mode, visible period, and active filters.

---

### User Story 2 - Sidebar Entry Points on Mac/iPad and Reachability on iPhone (Priority: P1)

As a household member using Spiti+ on Mac (or iPad sidebar), I want **Calendar** linked directly under **Home** in the sidebar, and **Todos** linked directly under **Calendar**, so both daily planning views are always one click away without hunting inside notes; and on iPhone, I want **Calendar** reachable without crowding the compact bottom tab bar.

**Why this priority**: Direct top-level sidebar links for Calendar and Todos on Mac/iPad were explicitly requested and make daily review effortless while keeping compact iPhone navigation clean.

**Independent Test**: Open Spiti+ on Mac Catalyst (and iPad regular width) and verify the sidebar top section lists **Home**, **Calendar**, **Todos**, **Contacts**, **Search** in that exact order (above **Pinned** and **Notes**), with working selection highlighting, history Back/Forward, and keyboard shortcuts. On compact iPhone, verify the bottom tab bar remains **Home**, **Contacts**, and **Search**, and verify **Calendar** is reachable via inline `[[calendar:...]]` links and a quick **Calendar** shortcut in empty **Search**.

**Acceptance Scenarios**:

1. **Given** Spiti+ is open in sidebar navigation (Mac Catalyst or iPad regular width), **When** the user views the sidebar top section, **Then** **Calendar** appears directly below **Home**, and **Todos** appears directly below **Calendar**, followed by **Contacts** and **Search**.
2. **Given** the user selects **Calendar** or **Todos** in the sidebar, **When** the detail pane updates, **Then** the selected view opens directly in the detail pane, participates in sidebar Back/Forward history (`⌘[` / `⌘]`), and supports drilling into any source page and navigating back.
3. **Given** the user uses keyboard shortcuts in the **Go** menu, **When** they press `⌘1`–`⌘5`, **Then** `⌘1` opens **Home**, `⌘2` opens **Calendar**, `⌘3` opens **Todos**, `⌘4` opens **Contacts**, and `⌘5` (alongside `⌘K` / `⇧⌘F`) opens **Search**.
4. **Given** Spiti+ is open on a compact iPhone screen, **When** the user taps an inline `[[calendar:...]]` link (or the quick **Calendar** shortcut in empty **Search**), **Then** **Calendar** pushes onto the current navigation stack with any link filters pre-applied, while the bottom tab bar stays focused on **Home**, **Contacts**, and **Search**.

---

### User Story 3 - Filter Calendar with the Exact Same Filters as Todos (Priority: P1)

As a household member reviewing a busy family calendar, I want the **Calendar** view to offer the exact same search and filter experience as **Todos**—keyword search, multi-select `#tags`, **Due** status, **Person** (`Assigned to` / `@mention`), **Scope** (All Pages, Notes Only, Contacts Only, Folder, Specific Page), and link-driven path/property filters—behaving identically to **Todos** so I never have to learn two different filter models.

**Why this priority**: Reusing the exact same filter state, matching semantics, filter sheet, and removable filter pills across **Todos** and **Calendar** keeps behavior completely predictable and eliminates duplicated filter logic.

**Independent Test**: Seed dated notes across multiple folders, `/crm/` contacts, `#tags`, `Assigned to` / `@mention` people, `due:` dates, and custom frontmatter properties. Apply each filter individually and in combination in **Calendar** (including via a pre-filtered `[[calendar:...]]` link), verify only matching calendar items remain visible, verify removable active filter pills and **Reset Filters** work identically to **Todos**, and verify **Todos** filtering remains 100% unchanged.

**Acceptance Scenarios**:

1. **Given** dated items across multiple notes and contacts, **When** the user searches in **Calendar**'s native search bar (including minor typos or `#tag` prefixes), **Then** only calendar items whose title, path, folder, tags, or people match remain visible.
2. **Given** the user taps the toolbar **Filter** button in **Calendar**, **When** the filter sheet opens, **Then** it presents the exact same sections and controls as **Todos**—multi-select **Tags** checkboxes (only tags present on calendar items), **Due** (`Any Due Date`, `Overdue`, `Due This Week`, `Has Due Date`), **Person** (`Anyone`, `Mine`, household members, `Unassigned`, hidden when no roster/assignments exist), and **Scope** (`All Pages`, `Notes Only`, `Contacts Only`, folders, and specific pages).
3. **Given** one or more filters are active in **Calendar**, **When** viewing the calendar, **Then** the toolbar **Filter** icon fills with accent tint, compact removable active filter pills and a **Clear** button appear above the calendar, and removing any pill updates the calendar immediately.
4. **Given** active filters match zero calendar items anywhere in the workspace, **When** the calendar updates, **Then** an empty-filter state explains that no calendar items match and provides a single-tap **Reset Filters** button.
5. **Given** a note contains an inline `[[calendar:<query>|<label>]]` link (using the same filter parameters as `[[todo:...]]`, plus optional `view=week|month`), **When** tapped, **Then** **Calendar** opens titled with the link label and pre-populated with those active filters and view mode.

---

### User Story 4 - Edit `date` and `date-range` Cleanly in Frontmatter Properties (Priority: P2)

As a household member adding dates to a note, I want `date` and `date-range` frontmatter properties to be cleanly readable and editable alongside `due` in the in-document Properties panel (and preserved as clean human-readable YAML), so I can schedule items directly in Spiti+ without touching raw YAML syntax.

**Why this priority**: While users can always write YAML frontmatter manually in Markdown, native inline property recognition ensures unquoted `date:` and `date-range:` values never trigger "preserved/unsupported frontmatter" warnings and can be set or adjusted with native date/time pickers.

**Independent Test**: Open a note, toggle `[...]` → **Properties**, add `date` and confirm clean YAML `date: YYYY-MM-DD` is written and appears in **Calendar**; add `date-range` (both date-only and with optional times), confirm clean human-readable YAML is written without unsupported-property warnings and appears accurately in **Calendar**.

**Acceptance Scenarios**:

1. **Given** a note has unquoted or quoted `date:` or `date-range:` YAML frontmatter, **When** the user opens **Properties**, **Then** Spiti+ displays them cleanly with native controls and does NOT display an "Other frontmatter properties are preserved" warning for them.
2. **Given** the user adds or edits a `date` property in **Properties**, **When** saved, **Then** it writes clean `date: YYYY-MM-DD` frontmatter and immediately updates the **Calendar** view.
3. **Given** the user adds or edits a `date-range` property in **Properties** (with an optional "Include time" toggle), **When** saved, **Then** it writes clean human-readable `date-range` frontmatter (`YYYY-MM-DD to YYYY-MM-DD` or `YYYY-MM-DD HH:MM to YYYY-MM-DD HH:MM`) and immediately updates the **Calendar** view.

---

### Edge Cases

- **Multiple date properties on the same page**: A note carrying both `due: 2026-12-10` and `date-range: 2026-12-20 to 2026-12-24` (or both `date` and `due`) MUST emit a distinct calendar item for each valid property, each opening that page on tap.
- **Multi-day `date-range` crossing week or month boundaries**: A range such as `2026-12-29 to 2027-01-03` MUST render in every visible week and month it overlaps, clipped cleanly to the visible period while reporting the full range in its detail/accessibility description.
- **Multi-day timed `date-range`**: A range such as `2026-12-15 14:00 to 2026-12-17 16:00` MUST render cleanly across all three days (partial start day 14:00–24:00, full middle day, partial end day 00:00–16:00).
- **Flexible human-typed `date-range` formats**: The parser MUST tolerate common plain-Markdown YAML range styles (quoted or unquoted): `YYYY-MM-DD to YYYY-MM-DD`, `YYYY-MM-DD..YYYY-MM-DD`, `YYYY-MM-DD / YYYY-MM-DD`, `YYYY-MM-DD - YYYY-MM-DD`, `YYYY-MM-DD HH:MM - HH:MM` (same-day shorthand), `YYYY-MM-DD HH:MM to YYYY-MM-DD HH:MM`, ISO 8601 `YYYY-MM-DDTHH:MM/YYYY-MM-DDTHH:MM`, and inline YAML array `[start, end]`.
- **Malformed, incomplete, or inverted dates**: Invalid calendar dates (`2026-02-30`), non-date text (`date: soon`), or inverted ranges (`end < start`) MUST be ignored safely by the calendar index without crashing or modifying the user's Markdown file.
- **No items in the currently visible week/month (when items exist elsewhere)**: The calendar grid stays visible and shows a clear status hint with a one-tap jump to the nearest matching item so the user knows filters/items are working.
- **Crowded day in Month view**: When a day has more items than fit cleanly in a Month cell, a `"+N more"` control reveals all items for that day without truncating or dropping access to any item.
- **Daylight Saving Time (DST) & locale first-day-of-week**: All day/week/month boundaries MUST use `Calendar.current` calendar arithmetic and respect the user's locale `firstWeekday` and 12h/24h time format.
- **Offline, local folder mode, and live peer sync**: **Calendar** MUST operate 100% locally and offline in both Iroh-synced workspaces and Mac local folder mode, updating live whenever notes are edited or synced from peers.
- **Accessibility & Dynamic Type**: All interactive controls (day cells, event rows/pills, period chevrons, Today, Filter, view switcher) MUST meet 44×44pt minimum touch targets, maintain WCAG AA contrast in Light and Dark modes, never convey `Due` / `Overdue` / `Today` state by color alone, reflow cleanly at Accessibility-XXXL (falling back to compact day-indicator grid + full-width agenda rows on Month/Week), and pass `performAccessibilityAudit()`.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: In sidebar navigation (Mac Catalyst and iPad regular width), the sidebar top section MUST list **Home**, **Calendar**, **Todos**, **Contacts**, and **Search** in that order above **Pinned** and **Notes**, with `⌘1`–`⌘5` keyboard shortcuts in the **Go** menu (preserving `⌘K` and `⇧⌘F` for Search and `⌘[` / `⌘]` for history).
- **FR-002**: On compact screens (iPhone), top-level bottom tab navigation MUST remain **Home**, **Contacts**, and **Search**, while **Calendar** MUST be reachable via inline `[[calendar:...]]` links (plus a **Calendar Link** item in the note **Insert** menu and starter `/README.md` for new workspaces) and a quick **Calendar** shortcut alongside **Todos** in empty **Search**. Existing workspaces' `/README.md` MUST NEVER be modified automatically.
- **FR-003**: The workspace index MUST extract calendar items from every workspace `.md` file (notes, nested pages, and `/crm/` contacts) whose YAML frontmatter contains any valid `date` (whole-day), `due` (due date), or `date-range` (start/end with optional times). Pages with multiple valid date fields MUST emit one calendar item per valid field.
- **FR-004**: `date` MUST always be treated as a whole-day event on that calendar date; `due` MUST be displayed on its due date with an explicit non-color-only due/overdue indicator; `date-range` MUST support both date-only inclusive multi-day spans and timed start/end spans (including same-day time shorthand and multi-day timed ranges).
- **FR-005**: **Calendar** MUST provide a segmented **Week** / **Month** view switcher, previous/next period navigation, and a **Today** jump control, persisting the chosen view mode (**Week** or **Month**) across launches (isolated during automated UI review runs).
- **FR-006**: **Week** view MUST display all-day/due/date-only range items clearly alongside timed `date-range` items (using a 7-column All-Day strip + hourly time grid on regular width at standard type sizes, and a 7-day week strip + readable chronological day sections on compact width and accessibility type sizes).
- **FR-007**: **Month** view MUST display a locale-aware 7-column calendar grid covering the active month (showing inline interactive event pills with `"+N more"` overflow on regular width at standard type sizes, and day indicator markers paired with a Selected Day Agenda list on compact width and accessibility type sizes).
- **FR-008**: **Calendar** and **Todos** MUST share the same filter state, filter matching logic, filter sheet UI, active removable filter pills, and link-query parameter parser—supporting typo-tolerant keyword search, multi-select `#tags`, **Due** status, **Person** (`Assigned to` / `@mention`), **Scope** (`All Pages`, `Notes Only`, `Contacts Only`, folder, or specific page), path-pattern filters, and frontmatter property filters.
- **FR-009**: Tapping or clicking any calendar item MUST open its source Markdown page on the navigation stack so navigating Back returns to **Calendar** with view mode, visible period, selected day, and active filters intact.
- **FR-010**: Frontmatter property parsing and the in-document **Properties** panel MUST recognize `date` and `date-range` (quoted or unquoted) as clean, human-readable YAML without triggering unsupported-property warnings, allowing users to view, add, edit, and clear them natively.
- **FR-011**: All Markdown files MUST remain clean, human-readable plain text with zero proprietary metadata injected, functioning 100% offline across synced workspaces and Mac local folders.
- **FR-012**: The **Calendar** view and updated sidebar MUST comply with Apple HIG and pass `performAccessibilityAudit()` in Light/Standard and Dark/Accessibility-XXXL on compact iPhone simulator, and build cleanly for Mac Catalyst.

### Key Entities

- **WorkspaceDateRange**: A parsed frontmatter `date-range` value capturing start date/time, end date/time, and whether explicit times are present (`hasTime`), supporting inclusive whole-day spans and timed intervals.
- **WorkspaceCalendarItem**: A single scheduled entry derived from a workspace page's `date`, `due`, or `date-range` frontmatter property, carrying stable ID (`path#kind`), page summary metadata (`pagePath`, `title`, `icon`, `isContact`, `directoryLabel`, `topLevelFolder`, `updatedAt`, `dueDate`), kind (`date`, `due`, `dateRange`), start/end dates, all-day flag, and shared filter attributes (`effectiveTags`, `effectiveMemberIDs`, `fallbackNames`, `frontmatterProperties`).
- **WorkspaceCalendarSnapshot**: Cached collection of all `WorkspaceCalendarItem`s built once per workspace index revision alongside shared `WorkspaceFilterFacets` (tags, folders, pages, people) for instant in-memory filtering.
- **CalendarViewMode**: Persisted display mode (`week`, `month`).
- **WorkspaceFilterState & WorkspaceFilterFacets**: Unified filter state, facet options, and matching engine shared identically by **Todos** and **Calendar** (with `TodoFilterState` preserved as a compatibility alias).
- **CalendarViewLaunch**: Launch parameters for opening **Calendar** (optional custom title, initial `WorkspaceFilterState`, optional initial `CalendarViewMode`, optional pending person query) from the sidebar, empty Search, or `[[calendar:...]]` links.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: In a 100-page workspace, indexing and filtering calendar items completes synchronously in under 50ms with live updates upon note edit or remote sync.
- **SC-002**: 100% of unit-tested frontmatter formats (`date`, `due`, date-only `date-range`, timed same-day and multi-day `date-range`, quoted/unquoted values, multiple date fields on one page, malformed/inverted dates, DST/month-boundary spans) and shared filter combinations produce deterministic results across both **Calendar** and **Todos**.
- **SC-003**: **Calendar** and **Todos** share a single filter state, predicate matcher, filter sheet, active-chip bar, and query parser with zero duplicated filter implementations, and all existing `TodosTests` and `TodoLinkTests` continue passing without regression.
- **SC-004**: Mac/iPad sidebar renders **Home → Calendar → Todos → Contacts → Search** in order with working selection, keyboard shortcuts, and source-page drill-down/Back; iPhone preserves its 3-tab bar and reaches **Calendar** via empty **Search** and `[[calendar:...]]` links.
- **SC-005**: Simulator UI review tests pass with zero failures and zero `performAccessibilityAudit()` issues in Light/Standard and Dark/Accessibility-XXXL on iPhone, and Mac Catalyst builds cleanly.

## Assumptions

- **Shared sidebar across Mac and iPad**: Because Spiti+ uses the same `WorkspaceSplitView` / `WorkspaceSidebarOutlineView` for Mac Catalyst and iPad regular width, placing **Calendar** and **Todos** under **Home** in that sidebar delivers consistent desktop/tablet ergonomics while keeping compact iPhone's bottom tab bar uncluttered.
- **Canonical `date-range` format on write, tolerant on read**: When Spiti+ writes `date-range` via **Properties**, it emits clean unquoted `YYYY-MM-DD to YYYY-MM-DD` (all-day) or `YYYY-MM-DD HH:MM to YYYY-MM-DD HH:MM` (timed), while the parser accepts `to`, `..`, `/`, ` - `, `–`, same-day time shorthand (`YYYY-MM-DD HH:MM - HH:MM`), ISO `T` separators, quoted strings, and inline YAML arrays `[start, end]`.
- **All-day `date` semantics**: Per user request (`date` for the whole day), a `date:` frontmatter property always renders as an all-day item even if a hand-edited file includes a timestamp suffix.
- **Calendar `Due` filter parity**: Using the exact same filter model as **Todos** means selecting **Overdue**, **Due This Week**, or **Has Due Date** in **Calendar** filters by each item's page `due:` date identically to **Todos**.
- **Zero Rust/backend changes**: All frontmatter dates live in plain Markdown files that already sync via `NotesPeer` / `NotesFolder`, so no sync protocol or backend schema changes are required.
