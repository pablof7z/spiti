# Feature Specification: Calendar Drag-to-Create Events with Workspace Tree Path Picker

**Feature Branch**: `035-calendar-event-creation`
**Created**: 2026-12-14
**Status**: Draft
**Input**: Drag to select dates and/or times from the Calendar view to create an event note, using an Apple Calendar-style creation popover where the calendar selector picks a destination path in the workspace tree with fuzzy search.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Drag-to-Select Time Range in Week View (Priority: P1)

A household member viewing the Calendar in Week mode wants to block off a timed event (e.g., 2:00 PM – 3:30 PM on Wednesday) directly on the hourly grid without manually creating a note and typing YAML frontmatter.

**Why this priority**: Direct manipulation on the weekly schedule is the primary drag-to-create flow in Apple Calendar and the core request.

**Independent Test**: Drag vertically in a Week day column from 14:00 to 15:30, enter a title, keep or pick a tree path, and tap Save. Verify the Markdown note is created at the chosen path with `date-range: YYYY-MM-DD 14:00 to YYYY-MM-DD 15:30` and immediately renders in the Week timed grid.

**Acceptance Scenarios**:

1. **Given** the user is in regular-width Calendar Week view, **When** they press and drag vertically inside a day column, **Then** a live translucent selection block follows the pointer snapped to 15-minute increments (minimum 15 minutes) showing the live start–end time label.
2. **Given** the user drags upward (end before start), **When** they release, **Then** the selection normalizes so `start < end` and opens the event creation popover pre-filled with that timed range.
3. **Given** the user fills in a title and taps Save, **When** persistence completes, **Then** a new Markdown note is created in the selected tree directory with `date-range: YYYY-MM-DD HH:MM to YYYY-MM-DD HH:MM` frontmatter, and the event appears immediately in the Calendar grid.

---

### User Story 2 - Drag-to-Select Date or Multi-Day Range in Month View & Week All-Day Band (Priority: P1)

A household member viewing the Calendar in Month mode (or the Week All-day band) wants to drag across one or more days (e.g., Dec 14 – Dec 16) to create an all-day or multi-day event note.

**Why this priority**: Multi-day trips, visits, and single-day all-day events are just as common as timed events in a household calendar.

**Independent Test**: Drag across Dec 14 to Dec 16 in the Month grid, enter a title, choose a destination in the tree, and tap Save. Verify a single-day selection writes `date: YYYY-MM-DD` and a multi-day selection writes `date-range: YYYY-MM-DD to YYYY-MM-DD`.

**Acceptance Scenarios**:

1. **Given** the user is in regular-width Month view, **When** they drag from one day cell across multiple cells (forward or backward, including across week rows), **Then** all spanned day cells highlight live until release, and releasing opens the event creation popover pre-filled with that inclusive all-day date range.
2. **Given** a single-day all-day event is saved (Kind = Event, All-day = true, start day == end day), **When** serialized to Markdown, **Then** the note declares `date: YYYY-MM-DD`.
3. **Given** a multi-day all-day event is saved (Kind = Event, All-day = true, start day < end day), **When** serialized to Markdown, **Then** the note declares `date-range: YYYY-MM-DD to YYYY-MM-DD`.
4. **Given** the user clicks a day cell without dragging in Month view, **Then** existing behavior is preserved (selects the day and opens the Day Inspector without opening event creation).

---

### User Story 3 - Apple Calendar-Style Creation Popover & Fuzzy Workspace Tree Selector (Priority: P1)

When creating an event from the Calendar, the user sees a compact popover (regular width) or sheet (compact iPhone) modeled on Apple Calendar's new-event popover, with the calendar dropdown replaced by a fuzzy-searchable workspace tree destination selector.

**Why this priority**: Every Spiti+ event is a real Markdown note in the workspace tree; choosing where it lives at creation time keeps the household vault organized without extra moves.

**Independent Test**: Open the event creation popover, tap the destination tree selector, type a fuzzy query (e.g., `tr ath` to match `trips/athens`), select the matched node, and save. Verify the file is created under `trips/athens/<slug>.md`.

**Acceptance Scenarios**:

1. **Given** the event creation popover opens from a Calendar scoped to `trips/README.md`, **Then** the destination selector defaults to `trips` (`activeScope.companionDirectory`).
2. **Given** the user opens the destination selector with an empty search query, **Then** it displays `Home` (`/`) and the existing workspace tree with hierarchy indentation and page/folder icons.
3. **Given** the user types a fuzzy search query (e.g., `trath` or `athens`), **Then** the list filters and ranks matching tree nodes by title and path using `QuickOpenFuzzyMatcher`, showing parent path context.
4. **Given** the user types a new path not yet in the tree (e.g., `trips/rome`), **Then** an option to create in that new folder path (`trips/rome/`) appears and creates the note there on save.
5. **Given** the user switches the top segmented control from `Event` to `Due`, **Then** the date picker switches to a single due date and saves `due: YYYY-MM-DD` frontmatter.
6. **Given** the user enters optional body notes in `"Add Notes"`, **Then** the saved Markdown file contains `# <Title>` followed by the notes body.

---

### User Story 4 - Compact iPhone, Empty Calendar, and Accessibility Parity (Priority: P2)

A household member on iPhone, using VoiceOver/Dynamic Type, or starting from an empty Calendar with zero scheduled items must still be able to create events without needing pointer drag.

**Why this priority**: Ensures iOS HIG compliance, full iPhone usability, and no dead-end empty state.

**Independent Test**: On an empty Calendar or compact iPhone, tap `+` (or `"New Event"` in the empty state), fill title/date/destination, and save. Verify the sheet dismisses and the event appears.

**Acceptance Scenarios**:

1. **Given** the Calendar has 0 scheduled items, **Then** the empty state includes a `"New Event"` action alongside `"Open Notes"`, and the toolbar provides a `+` button.
2. **Given** the user is on compact iPhone, **When** they tap `+` or drag across Month day cells, **Then** the event creation UI opens as a native `.sheet` with the same title, date/time, fuzzy tree selector, and notes fields.
3. **Given** `store.folderUnavailable` is true, **Then** drag-to-create and `+` creation are disabled so no silent failed writes occur.

### Edge Cases

- Dragging above 00:00 or below 24:00 in Week view clamps cleanly to `[0, 1440]` minutes; an end minute of `1440` represents midnight of the next day or clamps to `23:45` / `23:59` so `WorkspaceDateRange` formats validly without rolling onto a wrong day. (Specifically: `24:00` clamps to `23:45` or next day `00:00`; let's ensure `CalendarModel.timedSegment` handles `00:00` next day cleanly — verified in `CalendarModel.swift:80-99` where `endDate` at `nextDayStart` gives `endMinute = 1440` and `isMultiDay` subtracts 1 second so it stays single-day!).
- Dragging a very tiny distance (< 8 pt) in Month or Week view does not trigger creation, preserving normal tap-to-inspect and scroll gestures.
- Saving an event whose title collides with an existing filename in the chosen directory appends `-2`, `-3`, etc. via `WorkspaceStore.createNote(inDirectory:title:body:)` without overwriting existing notes.
- Cancelling (`Cancel`, `Esc`, or tapping outside the popover) discards the draft without creating any file.
- Creating an event while active filters would hide it still creates the file cleanly; the newly created note is persisted and accessible.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: Regular-width Week view MUST support pointer drag-to-select vertically inside any day column to select a timed start–end range snapped to 15-minute increments, with live visual preview.
- **FR-002**: Regular-width Month view and Week All-day band MUST support drag-to-select across one or more days (forward or backward) with live range highlighting.
- **FR-003**: Compact Month view MUST support drag-to-select across day cells, and both regular and compact toolbars MUST expose a `+` (`New Event`) button.
- **FR-004**: Releasing a drag selection or tapping `+` MUST open an Apple Calendar-style creation popover (regular width) or sheet (compact width) with `Event` / `Due` segmented mode, autofocused Title field, editable Date/Time controls (`All-day` toggle, Start/End pickers), fuzzy-searchable Workspace Tree destination selector, optional Notes field, and `Cancel` / `Save` actions.
- **FR-005**: The Workspace Tree destination selector MUST default to `activeScope.companionDirectory`, render `Home` plus the indented `WorkspaceSidebarTree` when the search query is empty, filter/rank nodes with `QuickOpenFuzzyMatcher` when searching, and allow typing a new folder path.
- **FR-006**: Saving MUST write a valid Markdown note via `WorkspaceStore.createNote(inDirectory:title:body:)` with `NoteDocument` YAML frontmatter: `date: YYYY-MM-DD` (single all-day Event), `date-range: YYYY-MM-DD to YYYY-MM-DD` (multi-day all-day Event), `date-range: YYYY-MM-DD HH:MM to YYYY-MM-DD HH:MM` (timed Event), or `due: YYYY-MM-DD` (Due).
- **FR-007**: All UI MUST obey Spiti+ iOS guardrails (iOS 26.0+ direct APIs, no `#available(iOS ...)`, no `.ultraThinMaterial`/`.thinMaterial` custom chrome, synced `project.pbxproj`).

### Key Entities

- **`CalendarEventDraft`**: Value type representing an in-progress event creation (`kind`, `title`, `startDate`, `endDate`, `isAllDay`, `destinationDirectory`, `notes`), date-range normalization, live summary formatting, and Markdown serialization via `NoteDocument`.
- **`CalendarEventDragSelection`**: Discriminated enum for active drag gestures (`.timed(day:anchorMinute:currentMinute:)` or `.days(anchorDay:currentDay:)`) with pure geometry-to-selection math (`CalendarEventDragMath`).
- **`CalendarDestinationOption` & `CalendarDestinationPickerModel`**: Flattened tree representation of `WorkspaceSidebarTree` + `Home` root, with fuzzy search ranking via `QuickOpenFuzzyMatcher` and new-path creation resolution.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Dragging a time slot in Week view or date span in Month view opens the creation popover pre-filled with the exact snapped range and saves a note that round-trips through `WorkspaceCalendarExtractor` into the exact same calendar slot.
- **SC-002**: Fuzzy search in the destination tree selector ranks exact/prefix/subsequence matches deterministically and creates notes inside the chosen directory (including newly typed nested paths).
- **SC-003**: Unit tests (`CalendarEventCreationTests`) cover drag math (15-min snap, upward drag, midnight clamp, multi-day forward/backward), draft Markdown serialization (`date`, all-day `date-range`, timed `date-range`, `due`, notes body), and fuzzy tree destination ranking.
- **SC-004**: `python3 apps/ios/scripts/check-ios-guardrails.py` passes and `SpitiTests` builds and passes cleanly.
