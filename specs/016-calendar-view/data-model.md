# Phase 1 Data Model: Workspace Calendar View

**Feature**: `016-calendar-view`  
**Date**: 2026-12-08  
**Spec**: [spec.md](spec.md)

## 1. Frontmatter Date Types (`NoteDocument.swift`)

### `WorkspaceDateRange`

Represents a parsed YAML `date-range` frontmatter value with optional clock times.

| Field | Type | Description |
| --- | --- | --- |
| `start` | `Date` | Start instant in `Calendar.current` (`startOfDay` when `hasTime == false`; exact `YYYY-MM-DD HH:MM(:SS)` when `hasTime == true`). |
| `end` | `Date` | End instant in `Calendar.current` (`startOfDay` of inclusive end date when `hasTime == false`; exact end instant when `hasTime == true`). |
| `hasTime` | `Bool` | `true` when either endpoint specifies an explicit clock time; `false` for date-only multi-day spans. |
| `rawValue` | `String` | Original trimmed YAML scalar for lossless diagnostics / property matching. |

**Validation & Parsing Rules**:
- Accepted separators (case-insensitive): ` to `, `..`, `/` (or ` / `), ` - `, ` – `, or inline YAML flow array `[start, end]`.
- Accepted endpoint formats:
  - Date only: `YYYY-MM-DD` (validated via Gregorian round-trip, year `1900...2200`).
  - Date + time: `YYYY-MM-DD HH:MM`, `YYYY-MM-DDTHH:MM`, optional `:SS` seconds (`00:00`–`23:59`, plus `24:00` mapped to next-day `00:00`).
  - Same-day end-time shorthand: when `start` has date+time and `end` is `HH:MM` (or `HH:MM:SS`), `end` inherits `start`'s calendar date.
- Mixed precision (one endpoint date-only, the other with time): treat as timed (`hasTime = true`), defaulting missing start time to `00:00` and missing end time to `23:59` (end of that calendar day).
- Order invariant: `end >= start`. If `end < start` or either endpoint is invalid, parsing returns `nil` (safely ignored; file left untouched).
- Canonical formatting (`formattedYAML(calendar:)`):
  - `hasTime == false`: `YYYY-MM-DD to YYYY-MM-DD` (if same day, still `YYYY-MM-DD to YYYY-MM-DD` or editable to `date`).
  - `hasTime == true`: `YYYY-MM-DD HH:MM to YYYY-MM-DD HH:MM`.

### `NoteDocument` Additions

| Member | Type | Semantics |
| --- | --- | --- |
| `calendarDateString` | `String?` | Valid `YYYY-MM-DD` extracted from `date:` frontmatter (quoted or unquoted; if a timestamp suffix exists, extracts the valid `YYYY-MM-DD` prefix). |
| `calendarDate` | `Date?` | Local `startOfDay` `Date` for `calendarDateString`. |
| `canEditCalendarDate` | `Bool` | `true` when frontmatter is editable and any existing `date:` row is valid/scalar. |
| `dateRangeString` | `String?` | Raw trimmed value of `date-range:` when it parses into a valid `WorkspaceDateRange`. |
| `dateRange` | `WorkspaceDateRange?` | Parsed range from `date-range:`. |
| `canEditDateRange` | `Bool` | `true` when frontmatter is editable and any existing `date-range:` row is valid/scalar. |
| `settingCalendarDate(_:)` | `throws -> String` | Writes/removes unquoted `date: YYYY-MM-DD` via `changingRawScalarProperty`. |
| `settingDateRange(_:)` | `throws -> String` | Writes/removes unquoted `date-range: <canonical>` via `changingRawScalarProperty`. |

`BuiltInField.isReserved(_:)` includes `"date"` and `"date-range"`, and `hasUnsupportedProperties` exempts valid `"date"` and `"date-range"` rows so unquoted dates never emit false preservation warnings.

---

## 2. Shared Workspace Filter Model (`WorkspaceFilterModel.swift`)

Extracted from `TodosModel.swift` and `TodoLinkModel.swift` and shared verbatim by both `TodosView` and `CalendarView`. Existing names (`TodoFilterState`, `TodoDueFilter`, `TodoPersonFilter`, `TodoScopeFilter`, `TodoPathPatternFilter`, `TodoPropertyFilter`, `WorkspaceTodoPageOption`) remain as `typealias`es for zero-churn backwards compatibility.

### Core Filter Types

- **`WorkspaceDueFilter`**: `.all`, `.overdue`, `.dueThisWeek`, `.hasDueDate`
- **`WorkspacePersonFilter`**: `.all`, `.member(UUID)`, `.unassigned`
- **`WorkspaceScopeFilter`**: `.all`, `.notesOnly`, `.contactsOnly`, `.folder(String)`, `.page(String)`
- **`WorkspacePathPatternFilter`**: Regex matcher with safe case-insensitive prefix fallback, normalized against leading `/`.
- **`WorkspacePropertyFilter`**: Case-insensitive YAML frontmatter `key=value` filter.
- **`WorkspaceFilterState`**:
  - `searchQuery: String`
  - `due: WorkspaceDueFilter`
  - `selectedTags: Set<String>`
  - `person: WorkspacePersonFilter`
  - `scope: WorkspaceScopeFilter`
  - `pathPattern: WorkspacePathPatternFilter?`
  - `propertyFilters: [WorkspacePropertyFilter]`
  - Computed helpers: `sortedSelectedTags`, `trimmedQuery`, `activeFacetCount`, `hasFacetFilters`, `hasAnyFilter`, `reset()`
- **`WorkspaceFilterFacets`**:
  - `tags: [WorkspaceTagSummary]` (sorted by count desc, tag asc)
  - `folders: [String]` (non-CRM top-level folders, case-insensitive sorted)
  - `pages: [WorkspaceFilterPageOption]` (`path`, `title`, `count`)
  - `mentionedMemberIDs: Set<UUID>`
  - `fallbackNamesByMemberID: [UUID: String]`

### Shared Page Filter Metadata (`WorkspacePageFilterMetadata`)

Computed once per page inside `WorkspaceIndex.build` and reused by both `WorkspaceTodoExtractor` and `WorkspaceCalendarExtractor`:
- `pageTags: [String]` (inline `#hashtags` outside code blocks)
- `assignedToMemberID: UUID?` & `assignedToFallbackName: String?`
- `bodyMentionedMemberIDs: Set<UUID>` & `fallbackNames: [UUID: String]`
- `effectiveMemberIDs: Set<UUID>` (union of `Assigned to` and body `@mentions`)
- `topLevelFolder: String?`
- `frontmatterProperties: [String: String]` (custom properties + `"due"`, `"date"`, `"date-range"`, `"pinned"`, `"icon"`)

### Shared Filter Algebra (`WorkspaceFilterMatcher`)

All active facets combine with **AND**; multiple `selectedTags` combine with **OR** (non-disjoint with effective tags), matching `TodosModel` verbatim:
1. `Scope` matches page (`isContact`, `topLevelFolder`, `pagePath`).
2. `Due` matches page's `dueDate` relative to `startOfToday` and `weekCutoff = startOfToday + 7 days`.
3. `PathPattern` (if present) matches `pagePath`.
4. `PropertyFilters` (if non-empty) all match `frontmatterProperties[prop.normalizedKey]` case-insensitively.
5. `Tags` (if non-empty) intersect `effectiveTags`.
6. `Person` matches `effectiveMemberIDs` (`.all`, `.member(id)`, or `.unassigned`).
7. `SearchQuery` (if non-empty) matches `#tag` prefix, case-insensitive substring, or `TypoQuery` across title, path, folder, tags, people, and item-specific text.

### Shared Link Query Parser (`WorkspaceFilterQueryParser`)

Parses comma/ampersand-separated `key=value` parameters shared by:
- `[[todo:<query>|<label>]]` (`TodoLinkParser`, scheme `spiti-todo-link`) — consumes `sort=`
- `[[calendar:<query>|<label>]]` (`CalendarLinkParser`, scheme `spiti-calendar-link`) — consumes `view=week|month`

---

## 3. Calendar Domain Model (`CalendarModel.swift`)

### `WorkspaceCalendarItemKind`

```swift
enum WorkspaceCalendarItemKind: String, Equatable, Hashable, CaseIterable {
    case date       // Frontmatter `date:` — whole day
    case due        // Frontmatter `due:` — deadline on that day
    case dateRange  // Frontmatter `date-range:` — inclusive multi-day or timed interval
}
```

### `WorkspaceCalendarItem`

| Field | Type | Description |
| --- | --- | --- |
| `id` | `String` | Stable deterministic ID: `"\(pagePath)#\(kind.rawValue)"` |
| `pagePath` | `String` | Workspace path of the source `.md` file |
| `title` | `String` | Page display title |
| `icon` | `String?` | Optional emoji icon from frontmatter |
| `isContact` | `Bool` | Whether the page lives under `/crm/` |
| `directoryLabel` | `String?` | Parent folder label for context |
| `topLevelFolder` | `String?` | Top-level folder for Scope filtering |
| `updatedAt` | `Date` | Last modified timestamp |
| `dueDate` | `Date?` | Page's `due:` date (used identically by `WorkspaceDueFilter`) |
| `kind` | `WorkspaceCalendarItemKind` | `.date`, `.due`, or `.dateRange` |
| `startDate` | `Date` | Inclusive start instant (`startOfDay` for all-day items) |
| `endDate` | `Date` | Inclusive end instant (`startOfDay` of end day for all-day items; exact end instant for timed ranges) |
| `isAllDay` | `Bool` | `true` for `.date`, `.due`, and date-only `.dateRange`; `false` for timed `.dateRange` |
| `effectiveTags` | `Set<String>` | Page `#hashtags` |
| `effectiveMemberIDs` | `Set<UUID>` | Union of page `Assigned to` and body `@mentions` |
| `mentionedFallbackNames` | `[String]` | Fallback names for search & filter chips |
| `frontmatterProperties` | `[String: String]` | Normalized YAML frontmatter map for property filters |

**Derived Helpers**:
- `spansDay(_ day: Date, calendar: Calendar) -> Bool`:
  - All-day: `startOfDay(startDate) <= dayStart && dayStart <= startOfDay(endDate)`.
  - Timed: `startDate < nextDayStart && endDate > dayStart` (or `endDate == startDate && startOfDay(startDate) == dayStart` for zero-duration timestamps).
- `isMultiDay(calendar: Calendar) -> Bool`: `!calendar.isDate(startDate, inSameDayAs: endDate)` (for timed events ending exactly at `00:00` on the next day, exclude the empty midnight day).
- `timedSegment(on day: Date, calendar: Calendar) -> (startMinute: Int, endMinute: Int)?`:
  - Returns clamped `[0...1440]` minute bounds for timed items on `day` (used by Week view hourly timeline and compact chronological day list).
- `isOverdue(relativeTo now: Date, calendar: Calendar) -> Bool`:
  - `kind == .due && calendar.startOfDay(for: startDate) < calendar.startOfDay(for: now)`.

### `WorkspaceCalendarSnapshot`

Built once per `WorkspaceIndex.build` (cached on `WorkspaceStore.revisionTick`):

| Field | Type | Description |
| --- | --- | --- |
| `items` | `[WorkspaceCalendarItem]` | All valid calendar items across workspace, deterministically sorted (`startDate` asc, all-day before timed, `kind` priority, `title` A–Z, `pagePath` A–Z) |
| `facets` | `WorkspaceFilterFacets` | Tags, folders, pages, and people present across calendar items (drives `WorkspaceFilterSheet`) |
| `totalItemCount` | `Int` | `items.count` |

**Query Methods**:
- `filtered(by filter: WorkspaceFilterState, now: Date, calendar: Calendar) -> [WorkspaceCalendarItem]` — delegates 100% of predicate checks to `WorkspaceFilterMatcher`.
- `items(in rangeStart: Date, to rangeEndExclusive: Date, from filtered: [WorkspaceCalendarItem], calendar: Calendar) -> [WorkspaceCalendarItem]` — returns all items overlapping the visible week or month.
- `dayBuckets(for days: [Date], from filtered: [WorkspaceCalendarItem], calendar: Calendar) -> [Date: [WorkspaceCalendarItem]]` — maps each visible day's `startOfDay` to its ordered items (all-day/due/multi-day first, then timed by start minute).
- `nearestItemDate(to referenceDate: Date, in filtered: [WorkspaceCalendarItem], calendar: Calendar) -> Date?` — finds the closest upcoming (else most recent past) matching item when the visible week/month is empty.
- `overlapLayout(for timedItems: [WorkspaceCalendarItem], on day: Date, calendar: Calendar) -> [CalendarTimedBlockLayout]` — assigns deterministic column index and column count so overlapping timed blocks sit side-by-side cleanly in regular-width Week view.

### `CalendarViewMode` & `CalendarViewLaunch`

- **`CalendarViewMode`**: `.week`, `.month`; persisted under `UserDefaults` key `"calendar-view-mode"` (isolated via `SPITI_UI_REVIEW_ID` during UI review tests).
- **`CalendarViewLaunch`**:
  - `title: String?` (`resolvedTitle` defaults to `"Calendar"`)
  - `initialFilter: WorkspaceFilterState`
  - `initialViewMode: CalendarViewMode?`
  - `pendingPersonQuery: String?`
  - `static let unfiltered`

---

## 4. Navigation & State Additions

- **`WorkspaceSidebarSelection`** (`WorkspaceSplitView.swift`):
  - `.home`
  - `.calendar` *(NEW)*
  - `.todos` *(NEW)*
  - `.contacts`
  - `.search`
  - `.note(path: String)`
  - `.newDraft(directory: String)`
- **`WorkspaceDestination`** (`WorkspaceViews.swift`):
  - `.file(path:autoFocus:pendingSubNote:)`
  - `.newDraft(directory:)`
  - `.todos(TodoViewLaunch)`
  - `.calendar(CalendarViewLaunch)` *(NEW — used for `[[calendar:...]]` links and compact iPhone Search/Home navigation)*
- **`WorkspaceIndex`** (`WorkspaceIndex.swift`):
  - Adds `let calendar: WorkspaceCalendarSnapshot` computed in the same single pass as `entries` and `todos`.
