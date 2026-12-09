# Tasks: iPhone Bottom Tab Bar — Calendar & Todos Parity

**Input**: Design documents from `/specs/020-iphone-tabbar-calendar-todos/`
**Prerequisites**: plan.md (required), spec.md (required), research.md, data-model.md, contracts/tabbar-navigation-contract.md, quickstart.md

## Phase 1: Setup & Baseline Verification

- [X] T001 Verify repository `.gitignore` covers Swift/Xcode/build artifacts and inspect current `WorkspaceRootView` in `apps/ios/Spiti/WorkspaceViews.swift`

## Phase 2: User Story 1 — Direct Bottom-Tab Access to Calendar & Todos (Priority: P1)

- [X] T002 [US1] Add unit tests for `WorkspaceTab` ordering, titles, SF Symbols, and bidirectional compact↔sidebar selection mapping in `apps/ios/SpitiTests/WorkspaceSidebarTreeTests.swift`
- [X] T003 [US1] Expand `WorkspaceTab` (`CaseIterable`, `title`, `systemImage`, `tab(for:)`, `defaultSidebarSelection`) and add `calendarNavPath` / `todosNavPath`, `compactCalendarTab` / `compactTodosTab`, and 5-tab `compactTabView` (iOS 18+ `Tab(role: .search)` and iOS 17 `.tabItem` fallback) in `apps/ios/Spiti/WorkspaceViews.swift`
- [X] T004 [US1] Route `showCalendar` (`⌘2`) and `showTodos` (`⌘3`) directly to `.calendar`/`.todos` tabs, remove unused `openCalendar`/`openTodos` helpers, and update `activeNewNoteDirectory`, `syncCompactState(from:)`, and `syncSidebarStateFromCompact()` for 1:1 Calendar/Todos mapping in `apps/ios/Spiti/WorkspaceViews.swift`

## Phase 3: User Story 2 — Documentation, UI Review & Verification (Priority: P1)

- [X] T005 [P] [US2] Update Home, Calendar, and Todos surface patterns in `apps/ios/DESIGN.md` to document the 5-tab compact iPhone layout (`Home`, `Calendar`, `Todos`, `Contacts` + trailing `Search`)
- [X] T006 [US2] Update tab-bar assertions (`5` tabs: `Home`, `Calendar`, `Todos`, `Contacts`, `Search`) and add compact Calendar/Todos tab navigation, drill-down, Back, and independent-stack checks in `apps/ios/SpitiUIReviewTests/BlockWorkspaceWorkflowTests.swift`
- [X] T007 Run `SpitiTests` unit tests on simulator and confirm all pass
- [X] T008 Run `SpitiUIReview` on compact iPhone simulator in Light/Standard and Dark/Accessibility-XXXL, inspect rendered screenshots, and confirm zero `performAccessibilityAudit()` issues
- [X] T009 Run Mac Catalyst Debug build to confirm zero regressions on desktop/regular-width navigation
- [X] T010 Commit Spec 020 implementation & artifacts cleanly (preserving unrelated concurrent changes) and update Opensidian plan status to `#status/done`
