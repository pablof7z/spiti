# Research: Calendar Drag-to-Create Events & Workspace Tree Path Picker

## Decision 1: Event Frontmatter Serialization
- **Decision**: Serialize new calendar notes through `NoteDocument` using:
  - `date: YYYY-MM-DD` for single-day all-day `Event`
  - `date-range: YYYY-MM-DD to YYYY-MM-DD` for multi-day all-day `Event`
  - `date-range: YYYY-MM-DD HH:MM to YYYY-MM-DD HH:MM` for timed `Event`
  - `due: YYYY-MM-DD` for `Due` items
- **Rationale**: `WorkspaceCalendarExtractor.extractItems` (`CalendarModel.swift:410-482`) already parses these exact three frontmatter properties (`document.calendarDate`, `document.dateRange`, `document.dueDate`). `WorkspaceStore.createNote(inDirectory:title:body:)` preserves existing YAML frontmatter while stamping `created_at` and `Created by`.
- **Alternatives considered**: Always writing `date-range` even for single-day all-day events (rejected: `date: YYYY-MM-DD` is cleaner, matches `NotePropertiesView`, and satisfies existing calendar conventions).

## Decision 2: Destination Tree Model & Fuzzy Search
- **Decision**: Build `CalendarDestinationPickerModel` on top of `store.sidebarTree` (`WorkspaceSidebarNode`) + `Home` (`directory: ""`), and reuse `QuickOpenFuzzyMatcher.match(query:candidate:)` for fuzzy search ranking.
- **Rationale**: `WorkspaceSidebarTree` already excludes contacts and root `README.md`, computes `childDirectory` for both folder nodes and leaf notes (since any note in Spiti+ can host child notes), and carries page emoji icons. Reusing `QuickOpenFuzzyMatcher` guarantees identical fuzzy search behavior to `⌘O` Quick Open without duplicating matching logic.
- **Alternatives considered**: Scanning raw filesystem directories only (rejected: misses leaf notes that can become parent containers and loses sidebar hierarchy/titles/icons).

## Decision 3: Drag-to-Select Gesture Architecture
- **Decision**:
  - Pure geometry math in `CalendarEventDragMath` (15-minute snapping, upward/backward normalization, midnight clamping to `1440`, grid cell hit-testing).
  - Regular Week timed columns: per-column vertical drag (`minimumDistance: 8`) inside `regularWeekTimedColumn` so event `Button` taps remain untouched while empty space drags smoothly.
  - Regular Week All-day strip: always visible (compact 28pt minimum height) with container-level horizontal drag across the 7 columns.
  - Regular Month grid: container-level drag across the 7×N grid (`colWidth`, `rowHeight` + 1pt dividers) supporting forward/backward multi-row day ranges; taps < 8pt continue opening the Day Inspector.
  - Compact iPhone: Month day-grid drag + toolbar `+` button opening a native `.sheet`.
- **Rationale**: Keeps drag math 100% unit-testable without SwiftUI view hierarchy dependencies and preserves every existing tap/scroll interaction.
- **Alternatives considered**: Using SwiftUI `.draggable`/`.dropDestination` (rejected: system DnD is for transferring payloads between views/apps, not rubber-band range selection on a calendar grid).

## Decision 4: Native Presentation & Guardrails
- **Decision**: Present `CalendarEventCreationView` in a native `.popover` on regular width (Mac Catalyst / iPad) and `.sheet` on compact iPhone, using system colors and grouped form rows—zero `.ultraThinMaterial`/`.thinMaterial` custom chrome and zero `#available(iOS ...)` guards.
- **Rationale**: Matches Apple Calendar's floating popover ergonomics on Mac/iPad and native sheet ergonomics on iPhone while complying strictly with `apps/ios/scripts/check-ios-guardrails.py` and `apps/ios/DESIGN.md`.
