# Phase 1 UI, Navigation & Link Contract: Workspace Calendar View

**Feature**: `016-calendar-view`  
**Date**: 2026-12-08  
**Spec**: [spec.md](spec.md)

## 1. Sidebar & Navigation Contract

### Regular Width (Mac Catalyst & iPad Sidebar)

`WorkspaceSidebarOutlineView` top section (above `Pinned` and `Notes`):

| Order | Row | SF Symbol | Accessibility ID | Keyboard Shortcut |
| --- | --- | --- | --- | --- |
| 1 | **Home** | `house` (or root emoji icon) | `sidebar-home` | `⌘1` |
| 2 | **Calendar** | `calendar` | `sidebar-calendar` | `⌘2` |
| 3 | **Todos** | `checklist` | `sidebar-todos` | `⌘3` |
| 4 | **Contacts** | `person.crop.circle` | `sidebar-contacts` | `⌘4` |
| 5 | **Search** | `magnifyingglass` | `sidebar-search` | `⌘5` (plus `⌘K`, `⇧⌘F`) |

- Selecting **Calendar** displays `CalendarView(launch: .unfiltered)` in `WorkspaceSplitView`'s detail `NavigationStack`, equipped with `DetailHistoryToolbarModifier` (`⌘[` / `⌘]`) and `.navigationDestination(for: WorkspaceDestination.self)`.
- Selecting **Todos** displays `TodosView(launch: .unfiltered)` in `WorkspaceSplitView`'s detail `NavigationStack`, equipped with `DetailHistoryToolbarModifier` and `.navigationDestination(for: WorkspaceDestination.self)`.
- Clicking any item in **Calendar** or **Todos** pushes `.file(path:autoFocus:false)` onto `detailNavPath` so navigating Back returns to **Calendar** / **Todos** with active filters, view mode (`Week`/`Month`), and focused period preserved.
- Clicking a `[[calendar:...]]` or `[[todo:...]]` inline link inside any note pushes `.calendar(launch)` / `.todos(launch)` onto `detailNavPath` so Back returns to the originating note.

### Compact Width (iPhone)

- Bottom `TabView` remains unchanged: **Home**, **Contacts**, and trailing `Search` (`Tab(role: .search)`).
- **Empty Search quick shortcuts** (`WorkspaceSearchView`, shown when `!hasActiveFilter`):
  1. **Calendar** (`calendar` icon, item count, `accessibilityIdentifier("search-quick-calendar")`)
  2. **Todos** (`checklist` icon, open count, `accessibilityIdentifier("search-quick-todos")`)
- **Inline note links**: `[[calendar:<query>|<label>]]` pushes `.calendar(launch)` onto the active tab's `NavigationStack`.
- **`[...]` → Insert menu**: adds **Calendar Link** (`[[calendar:|Open Calendar]]`) next to **Todos Link**.
- **Starter `/README.md`** (new workspaces only; existing `/README.md` untouched): includes `[[calendar:|Calendar]]` alongside `[[todo:|Todos]]`.

---

## 2. Calendar Screen Contract (`CalendarView`)

### Top Chrome & Shared Filter Controls

- **Navigation Title**: `launch.resolvedTitle` (default `"Calendar"`), `.large` on iPhone / standard on Mac.
- **Search Bar**: `.searchable(text: $filter.searchQuery, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search calendar or #tags")`.
- **Trailing Toolbar**:
  1. **Today** button (`"Today"`, `accessibilityIdentifier("calendar-today-button")`) — jumps `focusedDate` and `selectedDate` to `Date()`.
  2. **Filter** button (`WorkspaceFilterButton`, `accessibilityIdentifier("calendar-filter-button")`) — opens the shared `WorkspaceFilterSheet` (identical sections to `TodosView`: **Tags**, **Due**, **Person**, **Scope** + **Choose Specific Page**).
- **Active Filter Bar**: `WorkspaceActiveFilterChips` (`accessibilityIDPrefix: "calendar"`), rendered **only** when `filter.hasFacetFilters` is `true`, identical in styling and interaction to `TodosView`.
- **Calendar Header Controls**:
  - Segmented `Picker("Calendar View", selection: $viewMode)` with `Week` (`calendar-mode-week`) and `Month` (`calendar-mode-month`).
  - Period navigation bar:
    - Previous button (`chevron.left`, ≥ 44×44pt, `"Previous week"` / `"Previous month"`, `calendar-prev-period`)
    - Period label (`"Dec 7 – 13, 2026"` for Week; `"December 2026"` for Month, `calendar-period-title`)
    - Next button (`chevron.right`, ≥ 44×44pt, `"Next week"` / `"Next month"`, `calendar-next-period`)

### Visual Semantics by Item Kind

Color is **never** the sole indicator:

| Kind | SF Symbol / Prefix | Subtitle / Time Cue | Contrast Style |
| --- | --- | --- | --- |
| `.date` (Whole Day) | Emoji icon or `calendar` | `"All day"` | `Color.spitiAccent` subtle fill + primary label text |
| `.due` (Upcoming / Today) | Emoji icon or `flag.fill` | `"Due"` / `"Due today"` | `HighContrastTint.todayText` / `HighContrastTint.linkText` + flag cue |
| `.due` (Overdue) | `exclamationmark.circle.fill` | `"Due · Overdue"` | `HighContrastTint.overdueText` + warning symbol |
| `.dateRange` (All-Day) | Emoji icon or `calendar` | `"Dec 20 – Dec 24"` | Multi-day spanned accent bar (`Color.spitiAccent`) |
| `.dateRange` (Timed) | Emoji icon or `clock` | `"09:30 – 11:00"` (locale-formatted) | Timed block with leading accent rail + explicit time range |

### Adaptive View Layouts

#### Month View
- **Regular width & non-accessibility type size**:
  - 7-column weekday header ordered by `Calendar.current.firstWeekday`.
  - 5–6 week rows covering the active month (out-of-month dates rendered at secondary opacity).
  - Each day cell displays the day number (accent circle for today), up to 3 interactive event pills (`calendar-event-<id>`), and a `"+N more"` overflow button opening a popover/sheet listing all events for that day.
- **Compact width OR Accessibility Dynamic Type size**:
  - 7-column compact month grid with ≥ 44pt day tap targets (`calendar-day-YYYY-MM-DD`), day number, today/selected circular highlight, and up to 3 semantic dot indicators beneath the number.
  - Below the grid: scrollable **Selected Day Agenda** header (formatted full date + item count) and full-width native list rows for every item on the selected day (or `"No items on [Date]"` + optional `"Jump to [Nearest Date]"` button when empty).

#### Week View
- **Regular width & non-accessibility type size**:
  - 7-column weekday + date header (`Mon 7` … `Sun 13`, today highlighted).
  - Pinned **All-Day & Due** section displaying whole-day `date`, `due`, and date-only `date-range` items aligned across their day columns (spanning multi-day ranges across columns cleanly).
  - Scrollable 24-hour timeline grid (`00:00`–`24:00`, auto-scrolled to 08:00 or earliest timed event of the week; current-time accent hairline on today) rendering timed `date-range` blocks with overlap column positioning.
- **Compact width OR Accessibility Dynamic Type size**:
  - Top: 7-day interactive week strip (`calendar-day-YYYY-MM-DD`, ≥ 44pt targets, today/selected ring, semantic dots).
  - Body: scrollable week view grouped by day in chronological order (highlighting the selected day; scrolling directly to any day tapped in the strip), listing all-day/due items first followed by timed items with explicit locale-formatted time ranges (`09:30 – 11:00`).

### Empty & Status States

- **Sync / Folder Status Banner**: Same banner as `TodosView` when `store.folderUnavailable || sync.status == .approvalRequired` (`calendar-sync-status`).
- **Workspace Empty (`snapshot.totalItemCount == 0`)**: `ContentUnavailableView("No Scheduled Items", systemImage: "calendar", description: "Notes with a date, due, or date-range property will appear here.")` with `"Open Home"` button (`calendar-empty-open-home`).
- **Filter Empty (`filteredItems.isEmpty && filter.hasAnyFilter`)**: `ContentUnavailableView("No Matching Items", systemImage: "line.3.horizontal.decrease.circle", description: "Try clearing a filter or changing your search.")` with `"Reset Filters"` button (`calendar-reset-filters-button`).
- **Visible Period Empty (filtered items exist in another period)**: Keeps calendar grid visible and displays an inline status strip `"No items this week/month"` with a `"Jump to [Date]"` button (`calendar-jump-nearest-button`).

---

## 3. Inline Markdown Link Grammar (`CalendarLinkParser`)

Mirrors `TodoLinkParser` identically:
- Syntax: `[[calendar:<query>|<label>]]` or `[[calendar:<query>]]` (excluded inside code spans, fenced code blocks, and Outline Mode).
- Internal URL scheme: `spiti-calendar-link://open?query=...&label=...`.
- Supported query parameters (comma- or ampersand-separated):
  - All shared `WorkspaceFilterQueryParser` keys: `path`, `tag`/`hashtag`, `due`, `person`/`assignee`/`assigned`, `scope`, `folder`, `page`, `q`/`query`/`search`, plus arbitrary YAML frontmatter `<key>=<value>`.
  - Calendar-specific parameter: `view=week|month`.
- Default snippet for `[...]` → **Insert** → **Calendar Link**: `[[calendar:|Open Calendar]]`.

---

## 4. Inline Properties Contract (`NotePropertiesView`)

- `date`:
  - Recognized built-in property with native `DatePicker("Date", displayedComponents: .date)`.
  - Writes clean unquoted `date: YYYY-MM-DD`; clearable via property delete action.
  - Promoted automatically when typed as `date: YYYY-MM-DD` immediately below `# Title`.
- `date-range`:
  - Recognized built-in property with native Start `DatePicker`, End `DatePicker`, and `"Include time"` `Toggle` (switching pickers between `.date` and `[.date, .hourAndMinute]`), enforcing `end >= start`.
  - Writes clean unquoted `date-range: YYYY-MM-DD to YYYY-MM-DD` or `date-range: YYYY-MM-DD HH:MM to YYYY-MM-DD HH:MM`; clearable via property delete action.
  - Offered as preexisting quick keys (`date`, `date-range`) alongside `due` when adding a new property via `+`.
