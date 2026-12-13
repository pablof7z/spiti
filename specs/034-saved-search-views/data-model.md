# Data Model: Saved Search Views Replacing Fixed Navigation

**Feature**: `034-saved-search-views` | **Date**: 2026-12-13

## Core Entities

### 1. `SavedView`
Represents a named, reusable filtered view of the workspace.

| Field | Type | Required | Notes |
| --- | --- | --- | --- |
| `id` | `String` | Yes | Stable identifier (UUID string for user-created views; `"default-todos"`, `"default-calendar"`, `"default-contacts"` for pre-seeded defaults). |
| `title` | `String` | Yes | Non-empty display name shown in sidebar `Views` and view header. |
| `icon` | `String?` | No | Optional SF Symbol name (defaults based on `viewAs`: `checklist`, `calendar`, `person.crop.circle`, `doc.text.magnifyingglass`). |
| `scope` | `SavedViewScope` | Yes | `.household` ("Pin for everybody", stored in `.settings.json`) or `.personal` ("Pin for me", stored in `personal-views.json`). |
| `isPinned` | `Bool` | Yes | Whether the view appears in the sidebar `Views` section (default `true`). |
| `filter` | `FilterGroup` | Yes | Root recursive predicate group (`match: .all | .any`, `children: [FilterNode]`). |
| `sort` | `SavedViewSort` | Yes | `{ field: SortField, direction: SortDirection }`. |
| `viewAs` | `SavedViewPresentation` | Yes | `.notes`, `.todos`, `.calendar`, `.contacts`. |
| `todoLayout` | `TodoViewLayout` | No | `.nested` (default), `.grouped`, `.list` (used when `viewAs == .todos`). |
| `calendarLayout` | `CalendarViewLayout` | No | `.month` (default), `.week`, `.agenda` (used when `viewAs == .calendar`). |
| `showMatchingCount` | `Bool` | Yes | Shows live matching item count trailing in sidebar row. |
| `showUnreadIndicator` | `Bool` | Yes | Shows unread indicator in sidebar row when any matching note is in `SeenChangeStore.unseenPaths`. |
| `order` | `Int` | Yes | Sort order within its scope in the sidebar `Views` section. |

### 2. `FilterNode` & `FilterGroup`
Recursive boolean predicate tree.

- `FilterGroup`:
  - `id: String`
  - `match: FilterMatchMode` (`.all` = AND, `.any` = OR)
  - `children: [FilterNode]`
- `FilterNode`:
  - `.group(FilterGroup)`
  - `.rule(FilterRule)`

### 3. `FilterRule`
A single leaf condition.

| Field | Type | Notes |
| --- | --- | --- |
| `id` | `String` | Stable row ID for SwiftUI editing. |
| `field` | `FilterField` | `.type`, `.status`, `.assigned`, `.path`, `.tags`, `.due`, `.date`, `.dateRange`, `.createdAt`, `.updatedAt`, `.text`, `.property(String)` |
| `op` | `FilterOperator` | `.equals`, `.notEquals`, `.inList`, `.notInList`, `.startsWith`, `.contains`, `.lessThan`, `.lessThanOrEqual`, `.greaterThan`, `.greaterThanOrEqual`, `.exists`, `.isEmpty` |
| `value` | `FilterValue` | `.string(String)`, `.stringList([String])`, `.date(FilterDateValue)`, `.none` |

#### `FilterDateValue`
- `.absolute(String)` — ISO date `YYYY-MM-DD`
- `.relativeDays(Int)` — `TODAY + offsetDays` (e.g., `-7` for `TODAY - 7 days`, `7` for `TODAY + 7 days`, `0` for `TODAY`)
- `.preset(DateFilterPreset)` — `.overdue`, `.today`, `.next7Days`, `.past7Days`, `.hasDate`

#### Special Dynamic Values
- `assigned`: `"current_user"` resolves dynamically to `roster.currentMember?.id`; `"unassigned"` matches empty effective assignees; UUID string matches a specific household member.
- `path`: always prefix-matched (`startsWith`), where `/path1` matches `path1.md`, `path1/README.md`, and `path1/...`.
- `inList` / `notInList`: `key in ["a", "b"]` is `(key == "a" OR key == "b")`; `key not in ["c", "d"]` is `(key != "c" AND key != "d")`.

### 4. `SavedViewEvaluation`
Computed live per view from `WorkspaceIndex` + `SeenChangeStore` + current member ID + `Date`:
- `matchingNotePaths: Set<String>` (lowercased normalized paths of matching notes, used for `hasUnread = !matchingNotePaths.isDisjoint(with: unseenPaths)`)
- `matchingCount: Int` (for `.todos`: count of matching todo items; for `.calendar`: count of matching calendar items; for `.notes`/`.contacts`: count of matching entries)
- `hasUnread: Bool`

## Validation Rules
- `SavedView.title` trimmed must be non-empty.
- Empty `FilterGroup.children` evaluates to `true` (matches all items of the view's type).
- Missing `created_at` on older notes evaluates to `false` for date range comparisons (`<`, `<=`, `>`, `>=`, `=`), `true` for `.isEmpty`, and sorts after notes with valid `created_at`.
- Pre-seeded defaults (`default-todos`, `default-calendar`, `default-contacts`) are injected into household views only when `saved_views_seeded` is not `true`, preventing deleted defaults from reappearing.

## State Transitions
- **Create & Pin**: Search state (`FilterGroup` + sort + presentation + layout) -> `SaveViewSheet` -> saves to household `.settings.json` (if "Pin for everybody") and/or `personal-views.json` (if "Pin for me").
- **Edit View**: Opening a saved view -> Edit View -> updates the owning store (`.household` or `.personal`) -> reloads `WorkspaceStore` -> triggers `nudgeSync()` if `.household`.
- **Delete View**: Removes from owning store; if `.household`, sets `saved_views_seeded = true` so deleted defaults stay deleted.
- **Unseen Clearing**: Opening a matching note marks it seen via `SeenChangeStore.markSeen` -> recomputes `SavedViewEvaluation.hasUnread` -> sidebar unread dot clears automatically.
