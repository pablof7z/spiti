# Tasks: Calendar Drag-to-Create Events with Workspace Tree Path Picker

**Input**: Design documents from `/specs/035-calendar-event-creation/`
**Prerequisites**: `plan.md`, `spec.md`, `research.md`, `data-model.md`, `contracts/calendar-event-creation.md`

## Phase 1: Core Domain & Tests

- [X] T001 Update `apps/ios/Spiti/NoteDocument.swift` so `settingDateRange(_:calendar:)` forwards `calendar` to `formattedYAML(calendar:)`.
- [X] T002 Create `apps/ios/Spiti/CalendarEventCreationModel.swift` with `CalendarEventCreationKind`, `CalendarEventDragSelection`, `CalendarEventDragMath` (15-min snap, upward drag, midnight clamp `startMinute <= 1425`, frame hit-testing), `CalendarEventDraft` (safe `setAllDay` handling `24:00` midnight end and multi-day timed preservation, `NoteDocument` YAML frontmatter serialization), `CalendarDestinationOption` (unique lowercased IDs, deduplicated `WorkspaceSidebarTree`), and `CalendarDestinationPickerModel` (multi-token & space-normalized `QuickOpenFuzzyMatcher` search, `WorkspacePath.normalize`-validated new-path normalization with case-insensitive parent matching).
- [X] T003 Create `apps/ios/SpitiTests/CalendarEventCreationTests.swift` covering drag snapping/normalization/midnight-clamping, frame hit-testing, `CalendarEventDraft` serialization & `WorkspaceCalendarExtractor` round-trips (`date`, all-day `date-range`, timed `date-range`, `due`, notes body, `setAllDay` edge cases), and `CalendarDestinationPickerModel` tree order, deduplication, multi-token fuzzy ranking (`"tr ath"` -> `"trips/athens"`), and `WorkspacePath`-validated new-path creation.

## Phase 2: Event Creation UI (Apple Calendar-Style Popover & Fuzzy Tree Selector)

- [X] T004 Create `apps/ios/Spiti/CalendarEventCreationView.swift` implementing the compact Apple Calendar-style creation card (`Event`/`Due` segmented control, autofocused title, collapsible/inline Date & Time controls with `All-day` toggle, workspace tree destination row with expandable fuzzy-searchable tree picker & live relative path preview, optional notes field, inline save-error feedback, and `Cancel`/`Save` actions).

## Phase 3: CalendarView & SavedViewDetailView Integration

- [X] T005 Update `apps/ios/Spiti/CalendarView.swift` and `apps/ios/Spiti/SavedViewDetailView.swift` to add:
  - Regular Week timed column vertical drag-to-select (direct `DragGesture` on Mac Catalyst, `LongPressGesture`+`DragGesture` on touch so `ScrollView` never conflicts; `.contentShape(Rectangle())` on `ZStack`; live ghost block with time range label)
  - Always-visible compact Regular Week All-day band (fixing the 6pt gutter alignment mismatch to `timeGutterWidth - 6`) with horizontal multi-day drag-to-select and live highlight
  - Regular Month grid drag-to-select using measured `onGeometryChange` cell frames (`.simultaneousGesture`, direct on Mac Catalyst, long-press-then-drag on touch) with live multi-day highlight while preserving single-click Day Inspector
  - Compact Month grid long-press-then-drag using measured cell frames so `List` scroll and drawer edge-swipe are preserved
  - Toolbar `+` (`calendar-new-event-button`) in `SavedViewDetailView` (when `draftViewAs == .calendar`) AND in `CalendarView`'s standalone toolbar + `"New Event"` in empty state, plus `.onChange(of: initialCalendarLayout)` sync in `CalendarView`
  - Persistent `.popover` (regular width, layout-positioned anchor — not `.offset`) and `.sheet` (compact width) presentation wired to `WorkspaceStore.createNote(inDirectory:title:body:)` with save-verification and inline error handling, guarding `store.folderUnavailable`.
- [X] T006 Update `apps/ios/DESIGN.md` Calendar row to document drag-to-create and the fuzzy workspace tree destination selector.

## Phase 4: Project Sync, Verification & Interrogation

- [X] T007 Run `xcodegen generate --spec apps/ios/project.yml` and `python3 apps/ios/scripts/check-ios-guardrails.py`.
- [X] T008 Run `SpitiTests` (including `CalendarEventCreationTests` and `CalendarTests`) and verify all tests pass.
- [X] T009 Run adversarial `interrogate` on the implementation, resolve any verified findings, re-run tests + guardrails.
- [X] T010 Commit, merge to `master`, push, and run `$deploy` across available targets.
