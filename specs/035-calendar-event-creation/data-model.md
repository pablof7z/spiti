# Data Model: Calendar Drag-to-Create Events

## Core Types (`apps/ios/Spiti/CalendarEventCreationModel.swift`)

### `CalendarEventCreationKind`
- `case event` — label `"Event"`
- `case due` — label `"Due"`

### `CalendarEventDragSelection`
- `case timed(day: Date, anchorMinute: Int, currentMinute: Int)`
  - Normalized `startMinute = min(anchorMinute, currentMinute)`, `endMinute = max(anchorMinute, currentMinute)` with minimum span of 15 minutes, clamped to `[0, 1440]`.
- `case days(anchorDay: Date, currentDay: Date)`
  - Normalized `startDay = min(anchorDay, currentDay)`, `endDay = max(anchorDay, currentDay)`.

### `CalendarEventDraft`
| Field | Type | Validation / Invariants |
| --- | --- | --- |
| `id` | `UUID` | Unique per popover/sheet session |
| `kind` | `CalendarEventCreationKind` | `.event` or `.due` |
| `title` | `String` | Trimmed non-empty required for `canSave` |
| `startDate` | `Date` | Start instant (midnight when `isAllDay` or `.due`) |
| `endDate` | `Date` | Always `>= startDate` (and `>= startDate + 15m` when timed `.event`) |
| `isAllDay` | `Bool` | Forced `true` when `kind == .due` |
| `destinationDirectory` | `String` | Normalized relative directory (`""` = Home root, no leading/trailing `/`, no `..`) |
| `notes` | `String` | Optional Markdown body appended below `# <Title>` |

#### State Transitions
- `setStartDate(_:calendar:)`: preserves existing duration if `newStart > endDate` (or clamps `endDate` to `newStart + 15m` when timed).
- `setEndDate(_:calendar:)`: clamps to `max(newEnd, startDate)` (or `startDate + 15m` when timed).
- `setAllDay(_:calendar:)`: switching all-day → timed initializes `09:00 – 10:00` on `startDate` if both endpoints were midnight; switching timed → all-day snaps both endpoints to `startOfDay`.
- `buildMarkdown(calendar:)`: produces `# <title>` (+ optional body) wrapped with `NoteDocument` YAML frontmatter (`date`, `date-range`, or `due`).

### `CalendarDestinationOption`
| Field | Type | Notes |
| --- | --- | --- |
| `id` | `String` | `"new:<dir>"` for new paths, otherwise `directory` |
| `directory` | `String` | Target directory passed to `WorkspaceStore.createNote(inDirectory:)` |
| `title` | `String` | Display label (`"Home"` for `""`, or node title) |
| `breadcrumb` | `String?` | Parent path context (e.g. `"trips"` for `"trips/athens"`) |
| `depth` | `Int` | Tree indentation level (`0` for Home, `1+` for sidebar nodes) |
| `icon` | `String?` | Page emoji if present |
| `isDirectory` | `Bool` | Folder vs leaf note container |
| `isNewPath` | `Bool` | `true` for synthetic `"Create in <dir>/"` search option |

### `CalendarEventDragMath` (Pure Functions)
- `snappedMinute(forY:hourHeight:stepMinutes:)`
- `normalizedTimedRange(day:anchorMinute:currentMinute:minimumMinutes:calendar:)`
- `monthDay(at:gridWidth:rowHeight:days:dividerWidth:)`
- `weekDay(atX:gridWidth:days:dividerWidth:)`
