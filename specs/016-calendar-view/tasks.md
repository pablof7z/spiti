---
description: "Task list for Spec 016: Workspace Calendar View"
---

# Tasks: Workspace Calendar View

**Input**: Design documents from `/specs/016-calendar-view/`  
**Prerequisites**: [plan.md](plan.md), [spec.md](spec.md), [research.md](research.md), [data-model.md](data-model.md), [contracts/calendar-ui-contract.md](contracts/calendar-ui-contract.md), [quickstart.md](quickstart.md)

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies on incomplete tasks)
- **[Story]**: Maps task to user story (`[US1]`, `[US2]`, `[US3]`, `[US4]`)

---

## Phase 1: Setup

**Purpose**: Confirm baseline build/test environment and workspace readiness before edits.

- [X] T001 Verify Xcode project and available simulator target for `apps/ios/Spiti.xcodeproj` and confirm `specs/016-calendar-view/checklists/requirements.md` passes.

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Frontmatter date parsing and shared filter layer required by all Calendar and Todos stories.

- [X] T002 Implement `WorkspaceDateRange` parsing/formatting (`WorkspaceDateRange.start`, `WorkspaceDateRange.end`, `WorkspaceDateRange.hasTime`, `WorkspaceDateRange.rawValue` per `data-model.md`) and `NoteDocument` `date` / `date-range` properties (`NoteDocument.calendarDateString`, `NoteDocument.calendarDate`, `NoteDocument.canEditCalendarDate`, `NoteDocument.dateRangeString`, `NoteDocument.dateRange`, `NoteDocument.canEditDateRange`, `BuiltInField` reservations, `hasUnsupportedProperties` exemptions, and leading inline promotion) in `apps/ios/Spiti/NoteDocument.swift`.
- [X] T003 [P] Extract shared filter types (`WorkspaceDueFilter`, `WorkspacePersonFilter`, `WorkspaceScopeFilter`, `WorkspacePathPatternFilter`, `WorkspacePropertyFilter`, `WorkspaceFilterState`, `WorkspaceFilterFacets`, `WorkspaceFilterPageOption`, `WorkspacePageFilterMetadata`, `WorkspaceFilterMatcher`, `WorkspaceFilterQueryParser` per `data-model.md`, preserving `Todo*` compatibility typealiases) into `apps/ios/Spiti/WorkspaceFilterModel.swift`.
- [X] T004 [P] Extract shared filter SwiftUI controls (`WorkspaceFilterButton`, `WorkspaceActiveFilterChips`, `WorkspaceFilterSheet`, `WorkspaceFilterHelpers` per `contracts/calendar-ui-contract.md`) into `apps/ios/Spiti/WorkspaceFilterUI.swift`.
- [X] T005 Refactor `apps/ios/Spiti/TodosModel.swift`, `apps/ios/Spiti/TodoLinkModel.swift`, and `apps/ios/Spiti/TodosView.swift` to delegate filtering, link query parsing, active chips, and filter sheet UI to `WorkspaceFilterModel.swift` and `WorkspaceFilterUI.swift` without changing Todos behavior.
- [X] T006 Update `apps/ios/Spiti/WorkspaceIndex.swift` to build shared `WorkspacePageFilterMetadata` once per page and expose `WorkspaceIndex.calendar` (`WorkspaceCalendarSnapshot` per `data-model.md`) alongside `WorkspaceIndex.todos`.

**Checkpoint**: `NoteDocument`, shared `WorkspaceFilter*`, refactored `Todos*`, and `WorkspaceIndex` compile cleanly and keep existing Todos behavior intact.

---

## Phase 3: User Story 1 & User Story 3 — Calendar Model, Adaptive Week/Month Views, and Shared Filters (Priority: P1) 🎯 MVP

**Goal**: Extract all `date`, `due`, and `date-range` workspace items into `WorkspaceCalendarSnapshot`, render adaptive Week and Month calendar views, support shared Todos filters + `.searchable` + active removable chips + empty states, and open/return cleanly to source Markdown pages.

**Independent Test**: Seed a workspace with `date`, `due` (upcoming & overdue), multi-day all-day `date-range`, timed `date-range`, and `/crm/` contact dated items; verify Week & Month rendering, `<` / `>` / Today navigation, all shared filters (search, multi-select tags, due, person, scope, path/property), and source-page drill-down + Back state preservation.

- [X] T007 [US1] [US3] Create `apps/ios/Spiti/CalendarModel.swift` implementing `WorkspaceCalendarItemKind`, `WorkspaceCalendarItem` (`id`, `pagePath`, `kind`, `startDate`, `endDate`, `isAllDay`, `dueDate`, `effectiveTags`, `effectiveMemberIDs`, `frontmatterProperties` per `data-model.md`), `WorkspaceCalendarSnapshot` (`items`, `facets`, `filtered`, `items(in:to:)`, `dayBuckets`, `nearestItemDate`, `overlapLayout`), `CalendarViewMode`, `CalendarViewLaunch`, and `CalendarLinkParser` (`[[calendar:...]]` per `contracts/calendar-ui-contract.md`).
- [X] T008 [US1] [US3] Create `apps/ios/Spiti/CalendarView.swift` implementing adaptive Week and Month calendar layouts (regular-width 7-column Month with inline pills + `"+N more"` overflow and 7-column Week with pinned All-Day/Due band + 24-hour timed overlap grid; compact & AXXXL Month dot grid + Selected Day Agenda and 7-day Week strip + chronological day sections), persisted `CalendarViewMode`, `<` / `>` / Today navigation, `.searchable`, shared `WorkspaceFilterButton` / `WorkspaceActiveFilterChips` / `WorkspaceFilterSheet`, non-color-only `date`/`due`/`overdue`/`date-range` cues, and empty/sync states per `contracts/calendar-ui-contract.md`.
- [X] T009 [P] [US3] Wire `[[calendar:...]]` inline link parsing, styling, and tap routing alongside `[[todo:...]]` in `apps/ios/Spiti/MarkdownEditorControls.swift` and `apps/ios/Spiti/NoteMarkdown.swift`.

**Checkpoint**: Calendar domain engine, adaptive Week/Month UI, shared filters, and `[[calendar:...]]` link rendering are complete.

---

## Phase 4: User Story 2 — Mac/iPad Sidebar Links, Keyboard Shortcuts, and iPhone Reachability (Priority: P1)

**Goal**: Place **Calendar** under **Home** and **Todos** under **Calendar** in the Mac/iPad sidebar (`Home → Calendar → Todos → Contacts → Search` with `⌘1`–`⌘5`), keep iPhone's 3-tab bottom bar uncluttered, and wire empty Search shortcuts, Insert menu, and starter README link.

**Independent Test**: Verify Mac/iPad sidebar displays Home, Calendar, Todos, Contacts, Search in order with working selection, Back/Forward history (`⌘[` / `⌘]`), and `⌘1`–`⌘5` shortcuts; verify compact iPhone keeps 3 tabs and reaches Calendar via empty Search and `[[calendar:...]]` links.

- [X] T010 [US2] Update `apps/ios/Spiti/WorkspaceSidebarOutlineView.swift` to add `.calendar` (`calendar`, `sidebar-calendar`) and `.todos` (`checklist`, `sidebar-todos`) rows in `.top` section ordered `Home → Calendar → Todos → Contacts → Search`.
- [X] T011 [US2] Update `apps/ios/Spiti/WorkspaceSplitView.swift` to add `.calendar` and `.todos` cases to `WorkspaceSidebarSelection` (per `data-model.md`) and render `CalendarView` / `TodosView` in the detail `NavigationStack` with `DetailHistoryToolbarModifier` and in-stack page drill-down.
- [X] T012 [US2] Update `apps/ios/Spiti/SpitiCommands.swift` and `apps/ios/Spiti/WorkspaceViews.swift` to add `.calendar(CalendarViewLaunch)` to `WorkspaceDestination` / `WorkspaceDestinationRouter`, wire `⌘1` Home / `⌘2` Calendar / `⌘3` Todos / `⌘4` Contacts / `⌘5` Search, add `Insert → Calendar Link`, and include `[[calendar:|Calendar]]` in fresh starter `/README.md` without modifying existing workspaces.
- [X] T013 [P] [US2] Update `apps/ios/Spiti/SearchView.swift` to add a quick **Calendar** shortcut (`search-quick-calendar`) above **Todos** in empty Search state (and wire `onOpenCalendar` in `WorkspaceViews.swift` and `WorkspaceSplitView.swift`).

**Checkpoint**: Mac/iPad sidebar navigation, keyboard shortcuts, and compact iPhone Calendar reachability all work end-to-end.

---

## Phase 5: User Story 4 — Native Inline Editing of `date` and `date-range` Properties (Priority: P2)

**Goal**: Allow users to view, add, edit, and clear `date` and `date-range` (with optional time toggle) cleanly in the in-document Properties panel.

**Independent Test**: Open a note's Properties panel, add/edit/clear `date` and `date-range` (both date-only and timed), verify clean YAML round-trip with no unsupported-property warnings and immediate reflection in Calendar.

- [X] T014 [US4] Update `apps/ios/Spiti/NotePropertiesView.swift` to add `.setCalendarDate(String?)` and `.setDateRange(WorkspaceDateRange?)` changes, native `DatePicker` row for `date`, Start/End `DatePicker` + `"Include time"` `Toggle` row for `date-range`, and quick-add suggestions for `date` and `date-range` alongside `due`.

**Checkpoint**: Inline Properties supports native editing of `date`, `due`, and `date-range` with lossless YAML output.

---

## Phase 6: Polish, Tests, UI Review & Documentation

**Purpose**: Regenerate Xcode project, add comprehensive unit and simulator UI review tests, verify Mac Catalyst build and iPhone Light/Standard + Dark/AXXXL accessibility audits, and update documentation.

- [X] T015 Regenerate `apps/ios/Spiti.xcodeproj` from `apps/ios/project.yml` via `xcodegen generate --spec apps/ios/project.yml`.
- [X] T016 [P] Create `apps/ios/SpitiTests/CalendarTests.swift` and update `apps/ios/SpitiTests/NoteDocumentTests.swift` covering `date`/`due`/`date-range` parsing & round-trip, multi-day & timed spans, DST/month boundaries, overlap layout, `CalendarLinkParser`, and shared `WorkspaceFilterMatcher` parity across Calendar and Todos.
- [X] T017 Run `SpitiTests` unit suite (`CalendarTests`, `TodosTests`, `TodoLinkTests`, `NoteDocumentTests`) and confirm 100% pass.
- [X] T018 Build `Spiti` for Mac Catalyst (`platform=macOS,variant=Mac Catalyst`) and fix any compilation/Catalyst issues.
- [X] T019 Add `testCalendarViewWeekMonthAndSharedFilters` to `apps/ios/SpitiUIReviewTests/BlockWorkspaceWorkflowTests.swift` (and synthetic review data in `apps/ios/Spiti/SpitiApp.swift` if needed) exercising Calendar Week/Month switch, `date`/`due`/`date-range` items, shared filters + active chips + reset, source-page drill-down + Back, and `performAccessibilityAudit()`.
- [X] T020 Run `SpitiUIReview` on compact iPhone simulator in Light/Standard and Dark/Accessibility-XXXL, export and visually inspect actual screenshots, verify zero accessibility audit issues, and restore simulator defaults.
- [X] T021 Update `apps/ios/DESIGN.md` with the updated Mac/iPad sidebar order (`Home → Calendar → Todos → Contacts → Search`), Calendar Week/Month patterns, shared filters, and `date`/`date-range` frontmatter properties.
- [X] T022 Mark all completed tasks in `specs/016-calendar-view/tasks.md` and commit the finished feature cleanly.

---

## Dependencies & Execution Order

- **Phase 1 (Setup)** → **Phase 2 (Foundational)**: T002, T003, T004 can run in parallel; T005 depends on T003+T004; T006 depends on T002+T003+T005.
- **Phase 3 (US1 + US3 MVP)**: T007 depends on T002+T003+T006; T008 depends on T004+T007; T009 depends on T007 (parallel with T008).
- **Phase 4 (US2)**: T010, T011, T012, T013 depend on T007+T008 (T013 can run in parallel with T010).
- **Phase 5 (US4)**: T014 depends on T002 (can run in parallel with Phase 3/4).
- **Phase 6 (Polish & Verification)**: T015 after all new Swift files exist; T016–T022 sequential verification and final polish.

## Implementation Strategy

Deliver end-to-end across all 4 user stories in one clean vertical slice:
1. Build foundational frontmatter parsing (`NoteDocument`) + shared filter extraction (`WorkspaceFilterModel` / `WorkspaceFilterUI`) and immediately verify `Todos` compiles cleanly on top of the shared layer.
2. Build `CalendarModel` + adaptive `CalendarView` + `[[calendar:...]]` links.
3. Wire Mac/iPad sidebar (`Home → Calendar → Todos → Contacts → Search`), `⌘1`–`⌘5` commands, iPhone Search shortcut, and inline `date`/`date-range` Properties editing.
4. Verify with `SpitiTests`, Mac Catalyst build, and iPhone `SpitiUIReview` (Light/Standard + Dark/AXXXL) with screenshot inspection before committing.
