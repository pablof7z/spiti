# Feature Specification: iPhone Bottom Tab Bar — Calendar & Todos Parity

**Feature Branch**: `master` (tracked as `020-iphone-tabbar-calendar-todos`)  
**Created**: 2026-12-09  
**Status**: Planned  
**Input**: User description via `/speckit-plan`: match the Mac sidebar's top-level destinations on the iPhone bottom tab bar so **Calendar** and **Todos** sit right alongside **Home**, **Contacts**, and **Search**.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Direct Bottom-Tab Access to Calendar and Todos on iPhone (Priority: P1)

As a household member using Spiti+ on iPhone, I want the bottom tab bar to include **Calendar** and **Todos** in the same order as the Mac sidebar (**Home**, **Calendar**, **Todos**, **Contacts**, plus separated trailing **Search**), so my daily planning views are always one tap away without digging into Search or adding inline links.

**Why this priority**: On Mac and iPad, **Home**, **Calendar**, **Todos**, **Contacts**, and **Search** are the exact 5 top-level destinations in the sidebar. Promoting **Calendar** and **Todos** into the compact iPhone `TabView` brings 1:1 cross-platform parity while keeping the clean, title-free note editor chrome established in commit `3151ef6`.

**Independent Test**: Launch Spiti+ on compact iPhone. Verify the bottom tab bar renders 5 native tabs in order: **Home**, **Calendar**, **Todos**, **Contacts**, and separated trailing **Search**. Tap **Calendar** and confirm `CalendarView` loads with its Week/Month views, Today button, and Filter menu; tap a dated item to open its source note and tap Back to return to **Calendar** with state preserved. Tap **Todos** and confirm `TodosView` loads with its Filter and Sort menus; tap a todo to open its source note and tap Back to return to **Todos** with state preserved. Switch back to **Home** and verify Home's navigation stack stayed intact.

**Acceptance Scenarios**:

1. **Given** Spiti+ is open on compact iPhone, **When** viewing the bottom tab bar, **Then** it displays 5 tabs in exact Mac sidebar order: **Home** (`house`), **Calendar** (`calendar`), **Todos** (`checklist`), **Contacts** (`person.crop.circle`), and separated trailing **Search** (`Tab(role: .search)` on iOS 18+, `magnifyingglass` `.tabItem` on iOS 17).
2. **Given** the user taps the **Calendar** tab, **When** Calendar opens, **Then** it displays the unfiltered **Calendar** view in its own `NavigationStack`; tapping any event pushes its source page onto the Calendar stack, and tapping Back returns to Calendar with view mode, focused date, and filters preserved.
3. **Given** the user taps the **Todos** tab, **When** Todos opens, **Then** it displays the unfiltered **Todos** view in its own `NavigationStack`; tapping any todo pushes its source page onto the Todos stack, and tapping Back returns to Todos with sort order and filters preserved.
4. **Given** the user switches between **Home**, **Calendar**, **Todos**, **Contacts**, and **Search**, **When** returning to a previously visited tab, **Then** each tab remembers its own navigation stack, scroll position, and active filters independently.
5. **Given** the user presses hardware-keyboard shortcuts `⌘1`–`⌘5` on compact width (e.g. iPhone with keyboard or iPad Slide Over), **When** triggered, **Then** `⌘1` selects **Home** (popping to root), `⌘2` selects **Calendar** (popping to root), `⌘3` selects **Todos** (popping to root), `⌘4` selects **Contacts**, and `⌘5` / `⌘K` / `⇧⌘F` opens **Search**.
6. **Given** an iPad window resizes between compact `TabView` and regular `NavigationSplitView`, **When** the horizontal size class changes, **Then** `.calendar` and `.todos` map 1:1 between `WorkspaceTab` and `WorkspaceSidebarSelection` without losing the active screen or pushed source page.

---

### User Story 2 - Preserve Inline Links, Editor Chrome, and Mac/iPad Sidebar (Priority: P1)

As a household member using Spiti+ across iPhone, iPad, and Mac, I want inline `[[calendar:...]]` / `[[todo:...]]` links, the clean note editor chrome (`<` long-press hierarchy popover), empty Search shortcuts, and the Mac/iPad sidebar to continue working without regression.

**Acceptance Scenarios**:

1. **Given** a note contains a pre-filtered inline link (`[[calendar:...]]` or `[[todo:...]]`), **When** tapped on iPhone, **Then** it still pushes the pre-filtered view onto the current tab's navigation stack so Back returns directly to the note containing that link.
2. **Given** a note is open on iPhone (from Home, Calendar, Todos, Contacts, or Search), **When** viewing its navigation bar, **Then** it preserves the clean title-free editor chrome and `<` long-press `BackHierarchyButton` introduced in commit `3151ef6` (with zero center title dropdown re-introduced).
3. **Given** the user opens **Calendar** or **Todos** when no items exist yet, **When** they tap **Open Home**, **Then** Spiti+ switches to the **Home** tab at `/README.md`.
4. **Given** Spiti+ runs on Mac Catalyst or iPad regular width, **When** viewing the sidebar and detail pane, **Then** behavior is 100% unchanged.

---

### Edge Cases

- **iPhone SE (375pt) & Accessibility Dynamic Type (AXXXL)**: 4 primary tabs (`Home`, `Calendar`, `Todos`, `Contacts`) + separated `Search` (`Tab(role: .search)`) fit within Apple's 5-tab HIG maximum and automatically support iOS's Large Content Viewer on tab long-press without overlapping or clipping.
- **Undo banner above tab bar**: Completing a checkbox in the **Todos** tab displays the bottom `Undo` banner inside `.safeAreaInset(edge: .bottom)` cleanly above the tab bar without obscuring tab controls.
- **Search bar inside Calendar & Todos tabs**: `.searchable(placement: .automatic)` inside `CalendarView` and `TodosView` sits cleanly below the large navigation bar inside each tab's `NavigationStack` without interfering with the bottom `Search` tab.
- **Empty Search quick rows**: Empty **Search** retains its quick `Calendar` and `Todos` shortcut rows (showing live scheduled/open counts, matching Mac `WorkspaceSplitView` and preserving existing Search flows).
- **Hierarchy jumps from a note opened inside Calendar or Todos tab**: Long-pressing `<` (`BackHierarchyButton`) on a nested note pushed from Calendar or Todos and choosing a parent/sibling note routes cleanly via `handleJumpToHierarchy` (`openEntry`), just like from Home or Search.
- **New note shortcut (`⌘N`) while viewing a note pushed on Calendar or Todos tab**: `activeNewNoteDirectory` resolves the companion directory of the currently visible note across Home, Calendar, and Todos stacks (or `""` at tab root).

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: `WorkspaceTab` MUST define 5 top-level destinations in exact Mac sidebar order: `.home`, `.calendar`, `.todos`, `.contacts`, and `.search`.
- **FR-002**: On compact screens (`!usesSidebarNavigation`), `compactTabView` MUST render all 5 tabs using native SwiftUI `Tab(...)` with `Tab(role: .search)` on iOS 18+ and `.tabItem` on iOS 17:
  - `Home` (`house`)
  - `Calendar` (`calendar`)
  - `Todos` (`checklist`)
  - `Contacts` (`person.crop.circle`)
  - `Search` (`magnifyingglass`, `role: .search` on iOS 18+)
- **FR-003**: `WorkspaceRootView` MUST maintain dedicated `@State` navigation paths `calendarNavPath` and `todosNavPath` alongside `homeNavPath`, `contactsNavPath`, and `searchNavPath`, wrapping `CalendarView` and `TodosView` in independent `NavigationStack`s with `WorkspaceDestinationRouter`.
- **FR-004**: `WorkspaceCommandActions` (`showCalendar` / `⌘2`, `showTodos` / `⌘3`) MUST switch directly to `.calendar` / `.todos` tabs (clearing that tab's pushed path) on compact width, matching `showHome` and `showContacts`, and dead `openCalendar(_:)` / `openTodos(_:)` push helpers MUST be removed.
- **FR-005**: `syncCompactState(from:)` and `syncSidebarStateFromCompact()` MUST map `.calendar` ↔ `.calendar` and `.todos` ↔ `.todos` 1:1 (preserving pushed `splitDetailNavPath` ↔ `calendarNavPath` / `todosNavPath` across size-class transitions).
- **FR-006**: `WorkspaceDocumentScreen`'s title-free navigation bar and `BackHierarchyButton` (`<` long-press hierarchy popover) MUST remain untouched.
- **FR-007**: `apps/ios/DESIGN.md` MUST be updated to document the 5-tab compact iPhone layout (`Home`, `Calendar`, `Todos`, `Contacts` + trailing `Search` via `Tab(role: .search)`), superseding Spec 015/016's 3-tab constraint.
- **FR-008**: All 5 tabs and their Calendar/Todos root + drill-down flows MUST pass `performAccessibilityAudit()` in Light/Standard and Dark/Accessibility-XXXL on compact iPhone simulator, and build cleanly for Mac Catalyst.

## Success Criteria *(mandatory)*

- **SC-001**: On compact iPhone, the bottom tab bar shows `Home`, `Calendar`, `Todos`, `Contacts`, and `Search` in exact Mac sidebar order (5 tabs total), and tapping `Calendar` or `Todos` opens each view in 1 tap.
- **SC-002**: Unit tests verify `WorkspaceTab` ordering, labels, SF Symbols, and 1:1 compact↔sidebar selection mapping for all 5 destinations.
- **SC-003**: Compact iPhone simulator UI review tests pass in Light/Standard and Dark/Accessibility-XXXL with zero `performAccessibilityAudit()` failures, exercising 5-tab presence/order, Calendar tab drill-down + Back, Todos tab drill-down + Back, and Home stack preservation; Mac Catalyst builds cleanly.
