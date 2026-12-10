# Phase 0 Research & UX/HIG Audit: iPhone Bottom Tab Bar — Calendar & Todos Parity

**Feature**: `020-iphone-tabbar-calendar-todos` | **Date**: 2026-12-09 | **Spec**: [spec.md](spec.md)

## Current Implementation & Recent-Changes Reconnaissance

Inspected current `apps/ios/Spiti/` sources (`HEAD` commit `d4cc208` + concurrent working tree) and `apps/ios/DESIGN.md`:

- **Mac / iPad sidebar (`WorkspaceSidebarOutlineView.swift`, `WorkspaceSplitView.swift`)**:
  - Top section `.top` renders 5 destinations in exact order: `Home` (`house`), `Calendar` (`calendar`), `Todos` (`checklist`), `Contacts` (`person.crop.circle`), `Search` (`magnifyingglass`).
- **Compact iPhone (`WorkspaceViews.swift:23-383`)**:
  - `WorkspaceTab` currently has 3 cases: `.home`, `.contacts`, `.search`.
  - `compactTabView` uses `TabView(selection: $selectedTab)` with iOS 18+ `Tab(...)` + `Tab(value: .search, role: .search)` and an iOS 17 `.tabItem` fallback.
  - `Calendar` and `Todos` currently have no dedicated tabs or navigation stacks on compact iPhone; `syncCompactState(from:)` and `showCalendar`/`showTodos` work around this by pushing `.calendar(.unfiltered)` / `.todos(.unfiltered)` onto `homeNavPath`.
- **Recent commits verified for compatibility**:
  - `3151ef6` (*Hide locked-note presence and move hierarchy tree to Back long-press*): Deliberately removed the center nav-bar title dropdown on `WorkspaceDocumentScreen` and moved `HierarchyTreePopover` to long-pressing `<` (`BackHierarchyButton`). Placing `Calendar` and `Todos` in the bottom `TabView` honors `3151ef6` completely with zero editor-chrome clutter.
  - `a7e6941` (*Publish workspace sync status only on change*, `specs/021-stable-sync-menu/`): Stabilized sync status publishing and took spec number `021` (leaving `020` clean).
  - `d4cc208` (*Add user avatar and unify profile name/avatar across all groups*) & `f0595d5` (*Hide New note + toolbar button on locked notes*): No conflicts with `WorkspaceTab` or `compactTabView`.
  - Uncommitted edits in `WorkspaceSidebarTree.swift`, `TodosView.swift`, `WorkspaceViews.swift`, `DESIGN.md`: Touch `WorkspaceDocumentScreen` properties/icon wiring, `TodosView` Mac row density, and `WorkspaceSidebarTree` — completely orthogonal to `WorkspaceRootView`'s `WorkspaceTab` and `compactTabView`.

## Key Design Decisions

### Decision 1: 5-Tab Bottom Bar Matching Mac Sidebar Order (`Home`, `Calendar`, `Todos`, `Contacts` + `Tab(role: .search)`)

- **Decision**: Expand `WorkspaceTab` to `[.home, .calendar, .todos, .contacts, .search]` and render all 5 in `compactTabView` (4 tabs in the main bottom bar + separated trailing `Search` via `Tab(role: .search)` on iOS 18+; 5 standard `.tabItem` tabs on iOS 17).
- **Rationale**:
  - Exact 1:1 parity with Mac/iPad sidebar's 5 top-level destinations (`Home → Calendar → Todos → Contacts → Search`).
  - Within Apple HIG's recommended 3–5 primary bottom tabs on iPhone, matching first-party iOS 26 Liquid Glass apps (4 primary tabs + separated trailing `Search` orb).
  - Keeps `WorkspaceDocumentScreen`'s top navigation bar clean and title-free (preserving commit `3151ef6`).
  - 1-tap access to Calendar and Todos from anywhere in the app with independent state retention per tab.
- **Alternatives considered**:
  - *Keep 3 tabs and put Calendar/Todos in a top dropdown or `<` long-press*: Rejected — conflicts with `3151ef6`'s removal of the title bar dropdown and leaves Calendar/Todos either hidden behind a long-press or unreachable from Home.

### Decision 2: Independent `NavigationStack` Per Tab (`calendarNavPath` & `todosNavPath`)

- **Decision**: Add `@State private var calendarNavPath: [WorkspaceDestination] = []` and `@State private var todosNavPath: [WorkspaceDestination] = []` in `WorkspaceRootView`, each hosting a dedicated `NavigationStack` wrapping `CalendarView` / `TodosView` and `WorkspaceDestinationRouter`.
- **Rationale**:
  - Preserves Apple HIG's rule that each tab maintains its own navigation stack and state independently (switching `Home → Calendar → source note → Todos → Home` keeps every tab right where you left it).
  - Eliminates the awkward `homeNavPath = [.calendar(.unfiltered)]` workaround in `syncCompactState(from:)` and `syncSidebarStateFromCompact()`, enabling clean 1:1 mapping across iPad split-screen size-class transitions.
  - Pre-filtered inline links (`[[calendar:...]]` / `[[todo:...]]`) inside any note continue pushing onto that note's current `NavigationStack` via `WorkspaceDestinationRouter` so Back returns straight to the originating note.
- **Alternatives considered**:
  - *Sharing `homeNavPath` across Home/Calendar/Todos*: Rejected — switching tabs would wipe or collide with the user's open note stack on Home.

### Decision 3: Keep Empty `Search` Quick Shortcuts Intact (Superseded)

The later Search change removes both shortcuts on all layouts. The decision below records the original tab bar design.

- **Decision**: Keep `onOpenCalendar` and `onOpenTodos` in `compactSearchTab`'s `WorkspaceSearchView` (identical to Mac's `WorkspaceSplitView` lines 243–248).
- **Rationale**:
  - Mac already has both sidebar items (`Calendar`, `Todos`) AND empty Search quick rows (which display live scheduled/open item counts).
  - Keeps compact iPhone Search identical to Mac Search and preserves existing UI tests (`search-quick-calendar`, `search-quick-todos`) without breakage.
- **Alternatives considered**:
  - *Removing Search quick rows on iPhone*: Rejected — diverges from Mac Search unnecessarily and removes quick count visibility in empty Search.

### Decision 4: Pure `WorkspaceTab` Metadata & Mapping Helpers for Unit Testability

- **Decision**: Add `CaseIterable`, `title`, `systemImage`, and pure static/init mapping helpers between `WorkspaceTab` and `WorkspaceSidebarSelection` (placed cleanly alongside `WorkspaceTab` in `WorkspaceViews.swift`, accessible via `@testable import Spiti`).
- **Rationale**: Lets `SpitiTests` deterministically verify exact Mac-to-iPhone ordering (`Home`, `Calendar`, `Todos`, `Contacts`, `Search`), labels/SF Symbols, and bidirectional compact↔sidebar state sync without needing XCUITest.

## UX Heuristics & iOS HIG Pre-Implementation Audit

### UX Heuristics Evaluation (`ux-heuristics`)
- **Score: 10/10 (planned)** — Zero severity-3+ issues, zero failed diagnostic rows:
  - *Don't Make Me Think*: All 5 top-level destinations are permanently visible with self-evident single-word labels and familiar SF Symbols (`house`, `calendar`, `checklist`, `person.crop.circle`, `magnifyingglass`).
  - *Trunk Test*: Active tab is always highlighted in the persistent bottom bar ("you are here"), and `Calendar` / `Todos` show clear large navigation titles at tab root.
  - *Consistency & Standards*: Exact same 5 destinations, exact same order, exact same labels and icons as Mac and iPad sidebar.
  - *User Control & Freedom*: Independent tab stacks mean switching to Calendar or Todos never clobbers an open note in Home; Back from a drilled-in source note returns directly to Calendar/Todos with filters preserved.
  - *Recognition Rather Than Recall*: Eliminates needing to remember that Calendar and Todos were tucked inside empty Search.

### iOS HIG Evaluation (`ios-hig-design`)
- **Score: 10/10 (planned)**:
  - *Native Tab Bar*: Uses SwiftUI `TabView` + `Tab(role: .search)` (iOS 18+) / `.tabItem` (iOS 17), staying within Apple HIG's 3–5 primary destination limit.
  - *Safe Areas & Floating Chrome*: `CalendarView` (`List`) and `TodosView` (`List` + bottom `Undo` `.safeAreaInset`) naturally respect tab-bar safe areas and float cleanly with Liquid Glass on iOS 26.
  - *Typography, Dark Mode & Accessibility*: System tab bar adapts automatically to Light/Dark, Dynamic Type, Increase Contrast, VoiceOver tab traits, and Large Content Viewer on long-press at accessibility sizes.
  - *iOS 17.5+ Availability*: Guarded cleanly with `if #available(iOS 18.0, *)` + full 5-tab `.tabItem` fallback for iOS 17.
