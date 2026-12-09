# UI & Navigation Contract: iPhone Bottom Tab Bar (Calendar & Todos Parity)

**Feature**: `020-iphone-tabbar-calendar-todos` | **Date**: 2026-12-09 | **Spec**: [spec.md](spec.md)

## 1. Cross-Platform Top-Level Navigation Matrix

| Slot | Mac / iPad Sidebar (`.top`) | Compact iPhone `TabView` (iOS 18+) | Compact iPhone `TabView` (iOS 17) | Shortcut |
| --- | --- | --- | --- | --- |
| 1 | `Home` (`house` / `rootIcon`) | `Tab("Home", systemImage: "house")` | `.tabItem { Label("Home", systemImage: "house") }` | `⌘1` |
| 2 | `Calendar` (`calendar`) | `Tab("Calendar", systemImage: "calendar")` | `.tabItem { Label("Calendar", systemImage: "calendar") }` | `⌘2` |
| 3 | `Todos` (`checklist`) | `Tab("Todos", systemImage: "checklist")` | `.tabItem { Label("Todos", systemImage: "checklist") }` | `⌘3` |
| 4 | `Contacts` (`person.crop.circle`) | `Tab("Contacts", systemImage: "person.crop.circle")` | `.tabItem { Label("Contacts", systemImage: "person.crop.circle") }` | `⌘4` |
| 5 | `Search` (`magnifyingglass`) | `Tab(value: .search, role: .search)` | `.tabItem { Label("Search", systemImage: "magnifyingglass") }` | `⌘5`, `⌘K`, `⇧⌘F` |

## 2. Tab Root Chrome & Preserved Patterns

- **Home tab (`compactHomeTab`)**: Unchanged — `/README.md` root with leading `Settings` (`gearshape`), empty nav title (preserving commit `3151ef6`), trailing `[...]` and `[+]`, and `BackHierarchyButton` (`<` long-press) on pushed notes.
- **Calendar tab (`compactCalendarTab`)**:
  - Own `NavigationStack(path: $calendarNavPath)`.
  - Root: `CalendarView(store:sync:launch: .unfiltered, onOpenPage: { calendarNavPath.append(.file(path: $0, autoFocus: false)) }, onJumpToHome: { homeNavPath = []; selectedTab = .home })`.
  - Uses existing compact `CalendarView` chrome: `.large` navigation title (`"Calendar"`), `.searchable(placement: .automatic)`, trailing `Today` + `Filter` buttons, and single `.insetGrouped` `List` floating cleanly over the Liquid Glass tab bar.
  - `.navigationDestination(for: WorkspaceDestination.self)` wired to `WorkspaceDestinationRouter` with `calendarNavPath` handlers.
- **Todos tab (`compactTodosTab`)**:
  - Own `NavigationStack(path: $todosNavPath)`.
  - Root: `TodosView(store:sync:launch: .unfiltered, onOpenPage: { todosNavPath.append(.file(path: $0, autoFocus: false)) }, onJumpToNotes: { homeNavPath = []; selectedTab = .home })`.
  - Uses existing compact `TodosView` chrome: `.large` navigation title (`"Todos"`), `.searchable(placement: .automatic)`, trailing `Filter` + `Sort` menus, `.insetGrouped` `List`, and bottom `Undo` `.safeAreaInset` sitting above the tab bar.
  - `.navigationDestination(for: WorkspaceDestination.self)` wired to `WorkspaceDestinationRouter` with `todosNavPath` handlers.
- **Contacts tab (`compactContactsTab`)**: Unchanged.
- **Search tab (`compactSearchTab`)**: Unchanged (retains quick `Calendar` and `Todos` shortcut rows in empty Search with live counts, matching Mac `WorkspaceSplitView`).

## 3. Accessibility Contract

- All 5 tab bar buttons use native SwiftUI `Tab` / `.tabItem` labels (`"Home"`, `"Calendar"`, `"Todos"`, `"Contacts"`, `"Search"`), inheriting system VoiceOver traits (`.isSelected`, tab position `"N of 5"`), system 44pt+ hit targets, Light/Dark adaptive tint, and iOS Large Content Viewer support at Accessibility Dynamic Type sizes.
- Pushed notes from Calendar and Todos retain `BackHierarchyButton` (`nav-back-button`) and its `"Show page hierarchy"` VoiceOver custom action.

## 4. `apps/ios/DESIGN.md` Update Contract

Update the **Home**, **Calendar**, and **Todos** rows in `apps/ios/DESIGN.md` to record:
- Compact iPhone bottom tab bar matches Mac/iPad sidebar's 5 top-level destinations in order: `Home`, `Calendar`, `Todos`, `Contacts` in the main bottom bar + separated trailing `Search` via `Tab(role: .search)` (iOS 17 fallback: 5 `.tabItem` tabs).
- **Calendar** and **Todos** are reached directly via their dedicated bottom tabs on compact iPhone (as well as inline `[[calendar:...]]` / `[[todo:...]]` links and empty Search quick shortcuts).
