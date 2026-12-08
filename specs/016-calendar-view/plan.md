# Implementation Plan: Workspace Calendar View

**Branch**: `master` (tracked as `016-calendar-view`) | **Date**: 2026-12-08 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/016-calendar-view/spec.md`

## Summary

Add a native **Calendar** view to Spiti+ displaying every workspace note and contact carrying a YAML frontmatter `date` (whole day), `due` (due date), or `date-range` (start/end dates with optional times) across switchable **Week** and **Month** views. Extract the existing Todos filtering model, matching engine, filter sheet, active removable filter pills, and link-query parser into a single shared `WorkspaceFilter` layer (`WorkspaceFilterModel.swift` + `WorkspaceFilterUI.swift`) used verbatim by both **Todos** and **Calendar**. Link **Calendar** directly under **Home** and **Todos** directly under **Calendar** in the Mac/iPad sidebar (`Home → Calendar → Todos → Contacts → Search` with `⌘1`–`⌘5`), while keeping compact iPhone's 3-tab bottom bar uncluttered and reaching **Calendar** via empty **Search** and `[[calendar:...]]` inline links. Recognize `date` and `date-range` natively in `NoteDocument` and `NotePropertiesView` so clean human-readable YAML frontmatter parses and edits without warnings or sync-layer changes.

## Technical Context

**Language/Version**: Swift 5.0 (iOS 17.5+ / Mac Catalyst 14.5+)  
**Primary Dependencies**: SwiftUI, UIKit — Apple system frameworks only; reuses Spiti+'s `NoteDocument`, `WorkspaceIndex`, `WorkspaceStore`, `WorkspaceDestinationRouter`, `TagFlowLayout`, `ActiveFilterChip`, `TagCheckboxRow`, `HighContrastTint`, and `TypoQuery` with zero new third-party or Rust dependencies  
**Storage**: Existing plain-text Markdown files via `WorkspaceStore` (Loro/SQLite via `NotesPeer` in synced mode, or `NotesFolder` in Mac local folder mode); `CalendarViewMode` (`week`/`month`) persisted in `UserDefaults` (isolated by `SPITI_UI_REVIEW_ID` during UI review runs)  
**Testing**: `SpitiTests` (XCTest unit tests in `CalendarTests.swift`, `NoteDocumentTests.swift`, `TodosTests.swift`, `TodoLinkTests.swift` using disposable temp workspaces) and `SpitiUIReviewTests` (XCUITest simulator visual + `performAccessibilityAudit()` runs in Light/Standard and Dark/Accessibility-XXXL on compact iPhone + Mac Catalyst build check)  
**Target Platform**: iOS 17.5+ (iPhone compact `TabView`, iPad regular `NavigationSplitView`) and Mac Catalyst 14.5+  
**Project Type**: Native iOS / Mac Catalyst app (`apps/ios/`)  
**Performance Goals**: Single-pass calendar + todo extraction inside `WorkspaceIndex.build` cached per `WorkspaceStore.revisionTick`; < 50ms synchronous indexing and < 5ms in-memory filtering/bucket computation across 100+ workspace pages  
**Constraints**: Clean human-readable YAML frontmatter (`date:`, `due:`, `date-range:`) with zero proprietary syntax; 100% offline-capable; zero duplicated filter logic between Todos and Calendar; ≥ 44×44pt touch targets; WCAG AA contrast and non-color-only state cues in Light/Dark; full Dynamic Type (up to AXXXL) and VoiceOver support; preserve concurrent `master` work  
**Scale/Scope**: 4 new app Swift files (`WorkspaceFilterModel.swift`, `WorkspaceFilterUI.swift`, `CalendarModel.swift`, `CalendarView.swift`), 1 new unit test file (`CalendarTests.swift`), and targeted updates to `NoteDocument.swift`, `NotePropertiesView.swift`, `WorkspaceIndex.swift`, `TodosModel.swift`, `TodosView.swift`, `TodoLinkModel.swift`, `MarkdownEditorControls.swift`, `NoteMarkdown.swift`, `WorkspaceSidebarOutlineView.swift`, `WorkspaceSplitView.swift`, `WorkspaceViews.swift`, `SearchView.swift`, `SpitiCommands.swift`, `apps/ios/DESIGN.md`, and `BlockWorkspaceWorkflowTests.swift` (zero changes to `crates/notes-peer` or `apps/backend`)

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: Passes — All calendar navigation, filtering, and frontmatter date edits are strictly user-initiated actions inside the app; no autonomous background writes or external automation triggers are introduced.
- **II. Privacy by Default**: Passes — Operates strictly on local workspace Markdown files already authorized on the device; sends zero data to external services beyond existing household peer sync and logs no note contents or event titles.
- **III. Clear App Ownership**: Passes — Reuses Spiti+'s plain-text Markdown files and readable YAML frontmatter (`date:`, `due:`, `date-range:`) with zero proprietary binary metadata and zero Rust/backend modifications. Extracts shared filter code (`WorkspaceFilterModel` / `WorkspaceFilterUI`) only because two views (**Todos** and **Calendar**) now have a demonstrated need.
- **IV. Reliable and Reversible Changes**: Passes — Calendar browsing is read-only; frontmatter date edits in `NotePropertiesView` validate dates/ranges before writing via `NoteDocument`'s lossless frontmatter editor, preserving untouched YAML rows and existing note bodies, and malformed hand-edited frontmatter dates are safely ignored without modifying files.
- **V. Verification on Real Workflows**: Passes — Verified through deterministic `SpitiTests` unit tests on disposable synthetic workspaces, real compact iPhone simulator `SpitiUIReviewTests` with `performAccessibilityAudit()` in Light/Standard and Dark/Accessibility-XXXL, and Mac Catalyst build & sidebar verification.

*Post-design re-check*: All five principles remain fully satisfied after Phase 1 design ([data-model.md](data-model.md), [contracts/calendar-ui-contract.md](contracts/calendar-ui-contract.md), [quickstart.md](quickstart.md)).

## Project Structure

### Documentation (this feature)

```text
specs/016-calendar-view/
├── spec.md                              # Feature specification
├── checklists/
│   └── requirements.md                  # Spec quality checklist
├── plan.md                              # This file ($speckit-plan output)
├── research.md                          # Phase 0 technical, UX heuristic & HIG decisions
├── data-model.md                        # Phase 1 entities, date-range parser, shared filter algebra
├── quickstart.md                        # Phase 1 end-to-end validation guide
├── contracts/
│   └── calendar-ui-contract.md          # Phase 1 sidebar, Week/Month UI, link & properties contract
└── tasks.md                             # Phase 2 output ($speckit-tasks — not created here)
```

### Source Code (repository root)

```text
apps/ios/
├── DESIGN.md                                # UPDATE: Document Mac/iPad sidebar order (Home -> Calendar -> Todos -> Contacts -> Search), Calendar Week/Month views, shared filters, and date/date-range frontmatter properties
├── project.yml                              # No target change needed (Spiti/ & SpitiTests/ auto-discover Swift files); regenerate Spiti.xcodeproj with xcodegen
├── Spiti/
│   ├── WorkspaceFilterModel.swift           # NEW: Shared WorkspaceFilterState, WorkspaceFilterFacets, WorkspaceFilterMatcher, WorkspacePageFilterMetadata, WorkspaceFilterQueryParser (with Todo* typealiases)
│   ├── WorkspaceFilterUI.swift              # NEW: Shared WorkspaceFilterButton, WorkspaceActiveFilterChips, WorkspaceFilterSheet, and WorkspaceFilterHelpers used by both TodosView and CalendarView
│   ├── CalendarModel.swift                  # NEW: WorkspaceCalendarItem, WorkspaceCalendarItemKind, WorkspaceCalendarSnapshot, CalendarViewMode, CalendarViewLaunch, CalendarLinkParser, week/month grid & timed overlap layout helpers
│   ├── CalendarView.swift                   # NEW: Adaptive CalendarView (segmented Week/Month, period nav, Today, shared .searchable + Filter sheet + active chips, regular 7-col Month & All-Day+Hourly Week, compact/AXXXL Month+Agenda & Week strip+day sections, empty states)
│   ├── NoteDocument.swift                   # UPDATE: Add WorkspaceDateRange parser/formatter, calendarDate/dateRange getters & setters, BuiltInField reservation & hasUnsupportedProperties exemptions, leading inline property promotion for date/date-range
│   ├── NotePropertiesView.swift             # UPDATE: Add native DatePicker row for `date` and start/end DatePicker + Include Time toggle for `date-range`, plus quick-add suggestions
│   ├── WorkspaceIndex.swift                 # UPDATE: Extract shared WorkspacePageFilterMetadata once per note; build cached WorkspaceCalendarSnapshot alongside WorkspaceTodoSnapshot
│   ├── TodosModel.swift                     # UPDATE: Delegate filter matching, facets, and page metadata to WorkspaceFilterModel while preserving all Todo* public types and behavior
│   ├── TodosView.swift                      # UPDATE: Swap private filter button, active chips, and TodosFilterSheet to shared WorkspaceFilterUI components
│   ├── TodoLinkModel.swift                  # UPDATE: Delegate shared query parameter parsing to WorkspaceFilterQueryParser
│   ├── MarkdownEditorControls.swift         # UPDATE: Recognize, style, and open `[[calendar:...]]` links alongside `[[todo:...]]` links
│   ├── NoteMarkdown.swift                   # UPDATE: Exclude `[[calendar:...]]` ranges from hashtag/plain link collisions just like `[[todo:...]]`
│   ├── WorkspaceSidebarOutlineView.swift    # UPDATE: Add `.calendar` and `.todos` rows in `.top` section ordered Home -> Calendar -> Todos -> Contacts -> Search
│   ├── WorkspaceSplitView.swift             # UPDATE: Add `.calendar` and `.todos` to WorkspaceSidebarSelection and render CalendarView / TodosView in detail NavigationStack with history + drill-down
│   ├── WorkspaceViews.swift                 # UPDATE: Add `.calendar(CalendarViewLaunch)` to WorkspaceDestination & WorkspaceDestinationRouter; wire `⌘2` Calendar / `⌘3` Todos / `⌘4` Contacts / `⌘5` Search, compact Search shortcut, Insert -> Calendar Link, and starter README link
│   ├── SearchView.swift                     # UPDATE: Add quick Calendar shortcut above Todos in empty Search state
│   └── SpitiCommands.swift                  # UPDATE: Add Go -> Calendar (`⌘2`), Go -> Todos (`⌘3`), shift Contacts (`⌘4`) and Search (`⌘5`) while keeping `⌘K` / `⇧⌘F`
├── SpitiTests/
│   ├── CalendarTests.swift                  # NEW: Unit tests for date/due/date-range parsing, multi-day & timed spans, DST/month boundaries, overlap layout, shared WorkspaceFilter parity across Calendar & Todos, and CalendarLinkParser
│   └── NoteDocumentTests.swift              # UPDATE: Add frontmatter round-trip tests for quoted/unquoted `date` and `date-range`
└── SpitiUIReviewTests/
    └── BlockWorkspaceWorkflowTests.swift    # UPDATE: Add testCalendarViewWeekMonthAndSharedFilters covering Calendar Week/Month switch, date/due/date-range items, shared filter sheet + active chips + reset, source-page push + Back, and performAccessibilityAudit()
```

**Structure Decision**: Keep all implementation inside `apps/ios/` with zero Rust (`crates/notes-peer`) or backend modifications. Extracting `WorkspaceFilterModel.swift` and `WorkspaceFilterUI.swift` satisfies Pablo's "exact same filters (ideally the same code) as todo" requirement directly at both the model and SwiftUI layers while keeping `TodosModel.swift` and `TodosView.swift` simpler than before. Isolating calendar indexing, date math, and overlap layout in pure-Swift `CalendarModel.swift` makes every calendar edge case deterministically unit-testable without UI rendering, and caching `WorkspaceCalendarSnapshot` inside `WorkspaceIndex.build` guarantees sub-50ms live updates across edits and peer sync.

## Complexity Tracking

No constitution violations; no extra complexity justifications required.
