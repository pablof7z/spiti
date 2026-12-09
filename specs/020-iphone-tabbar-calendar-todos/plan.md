# Implementation Plan: iPhone Bottom Tab Bar — Calendar & Todos Parity

**Branch**: `master` (tracked as `020-iphone-tabbar-calendar-todos`) | **Date**: 2026-12-09 | **Spec**: [spec.md](spec.md)

**Input**: User request via `/speckit-plan`: match the Mac sidebar's top-level destinations on the iPhone bottom tab bar by adding **Calendar** and **Todos** (captured in [spec.md](spec.md)).

## Summary

Bring exact 1:1 top-level navigation parity between the Mac/iPad sidebar and compact iPhone by expanding `WorkspaceTab` and `compactTabView` from 3 tabs to 5 tabs in Mac sidebar order: **Home**, **Calendar**, **Todos**, **Contacts**, and separated trailing **Search** (`Tab(role: .search)` on iOS 18+, `.tabItem` fallback on iOS 17). Give **Calendar** and **Todos** dedicated `NavigationStack`s (`calendarNavPath` and `todosNavPath`) so each tab preserves its own filters, view state, and drilled-in source note stack independently, update compact keyboard shortcuts (`⌘2`/`⌘3`) and compact↔sidebar size-class sync to map 1:1 cleanly, and keep commit `3151ef6`'s title-free note editor chrome and `<` long-press hierarchy popover completely intact.

## Technical Context

**Language/Version**: Swift 5.0 (iOS 17.5+ / Mac Catalyst 14.5+)  
**Primary Dependencies**: SwiftUI, UIKit — Apple system frameworks only; reuses existing `CalendarView`, `TodosView`, `WorkspaceDestinationRouter`, and `TabView` (`Tab(role: .search)` on iOS 18+) with zero new files or third-party dependencies  
**Storage**: N/A (in-memory SwiftUI tab & navigation path state only; zero Markdown, SQLite, or sync changes)  
**Testing**: `SpitiTests` (`WorkspaceSidebarTreeTests`) for pure-Swift `WorkspaceTab` ordering/metadata and compact↔sidebar selection mapping, plus `SpitiUIReviewTests` (`BlockWorkspaceWorkflowTests`) on compact iPhone simulator in Light/Standard and Dark/Accessibility-XXXL with `performAccessibilityAudit()`, plus Mac Catalyst build verification  
**Target Platform**: iOS 17.5+ (compact iPhone `TabView` updated; iPad regular `NavigationSplitView` and Mac Catalyst 14.5+ explicitly preserved unchanged)  
**Project Type**: Native iOS / Mac Catalyst app (`apps/ios/`)  
**Performance Goals**: Zero runtime overhead (lazy SwiftUI tab views; native `TabView` switching)  
**Constraints**: Exact Mac sidebar order/labels/SF Symbols (`Home`, `Calendar`, `Todos`, `Contacts`, `Search`); preserve commit `3151ef6`'s title-free editor nav bar and `<` long-press `BackHierarchyButton`; preserve concurrent working-tree edits; iOS 17.5+ compatibility; ≥ 44×44pt targets, Light/Dark contrast, Dynamic Type (AXXXL) + Large Content Viewer, and zero `performAccessibilityAudit()` issues  
**Scale/Scope**: 0 new source files; 1 app Swift file (`apps/ios/Spiti/WorkspaceViews.swift`), 2 test files (`WorkspaceSidebarTreeTests.swift`, `BlockWorkspaceWorkflowTests.swift`), and `apps/ios/DESIGN.md`

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: Passes — Purely user-initiated local tab navigation; introduces no automation triggers, permissions, or background writes.
- **II. Privacy by Default**: Passes — No new data access, external calls, or diagnostic logging.
- **III. Clear App Ownership**: Passes — Simplest native SwiftUI `TabView` wiring inside `WorkspaceRootView` reusing existing `CalendarView` and `TodosView` with zero duplicated view code and zero Markdown/sync changes.
- **IV. Reliable and Reversible Changes**: Passes — Navigation-only change with independent per-tab stacks; editing, draft commits, and sync behavior remain untouched.
- **V. Verification on Real Workflows**: Passes — Verified via unit tests on `WorkspaceTab` mapping, compact iPhone simulator `SpitiUIReviewTests` exercising all 5 tabs and Calendar/Todos drill-down + Back in Light/Standard and Dark/AXXXL with `performAccessibilityAudit()`, and Mac Catalyst build check.

*Post-design re-check*: All five principles remain fully satisfied after Phase 1 design ([data-model.md](data-model.md), [contracts/tabbar-navigation-contract.md](contracts/tabbar-navigation-contract.md), [quickstart.md](quickstart.md)).

## Project Structure

### Documentation (this feature)

```text
specs/020-iphone-tabbar-calendar-todos/
├── spec.md                                 # Feature specification
├── plan.md                                 # This file ($speckit-plan output)
├── research.md                             # Phase 0 reconnaissance, recent-commit reconciliation, UX/HIG audit
├── data-model.md                           # Phase 1 WorkspaceTab enum, state properties, and transitions
├── quickstart.md                           # Phase 1 runnable validation scenarios (unit, UI review, Catalyst)
├── contracts/
│   └── tabbar-navigation-contract.md       # Phase 1 cross-platform tab matrix, chrome & accessibility contract
└── tasks.md                                # Phase 2 output ($speckit-tasks — not created by $speckit-plan)
```

### Source Code (repository root)

```text
apps/ios/
├── DESIGN.md                               # UPDATE: Document 5-tab compact iPhone bottom bar (Home, Calendar, Todos, Contacts + trailing Search) matching Mac/iPad sidebar order
├── Spiti/
│   └── WorkspaceViews.swift                # UPDATE: Expand WorkspaceTab (.home, .calendar, .todos, .contacts, .search) with metadata & sidebar mapping helpers; add calendarNavPath & todosNavPath; add compactCalendarTab & compactTodosTab in compactTabView (iOS 18+ Tab & iOS 17 .tabItem); route showCalendar/showTodos directly to tabs and remove unused openCalendar/openTodos helpers; update activeNewNoteDirectory, syncCompactState, and syncSidebarStateFromCompact for 1:1 Calendar/Todos mapping
├── SpitiTests/
│   └── WorkspaceSidebarTreeTests.swift     # UPDATE: Add unit tests verifying WorkspaceTab ordering, labels, SF Symbols, and bidirectional compact<->sidebar mapping
└── SpitiUIReviewTests/
    └── BlockWorkspaceWorkflowTests.swift   # UPDATE: Update tab-bar count assertion from 3 to 5 (Home, Calendar, Todos, Contacts, Search) and add compact tab navigation checks for Calendar tab and Todos tab drill-down + Back + performAccessibilityAudit()
```

**Structure Decision**: Keep the entire implementation inside `apps/ios/Spiti/WorkspaceViews.swift` with zero new files and no `project.yml` / `xcodegen` changes. `CalendarView` and `TodosView` already support compact iPhone large-title + `.searchable` + `.insetGrouped` layouts and `onOpenPage` / `onJumpToHome` callbacks, so wrapping them directly in dedicated `NavigationStack` tabs inside `WorkspaceRootView` delivers exact Mac parity with minimal surface area and zero conflict with commit `3151ef6` or concurrent working-tree edits.

## Complexity Tracking

No constitution violations; no extra complexity justifications required.
