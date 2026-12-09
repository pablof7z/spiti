# Phase 1 Data Model: iPhone Bottom Tab Bar — Calendar & Todos Parity

**Feature**: `020-iphone-tabbar-calendar-todos` | **Date**: 2026-12-09 | **Spec**: [spec.md](spec.md)

All changes live purely in in-memory SwiftUI navigation state inside `apps/ios/Spiti/WorkspaceViews.swift` — zero persistence, zero Markdown format changes, and zero Rust/sync schema changes.

## Entities & Types

### 1. `WorkspaceTab`

Conforms to `Hashable, CaseIterable`. Ordered identically to Mac/iPad sidebar's `.top` section:

| Order | Case | `title` | `systemImage` | iOS 18+ `TabRole` |
| --- | --- | --- | --- | --- |
| 1 | `.home` | `"Home"` | `"house"` | default |
| 2 | `.calendar` | `"Calendar"` | `"calendar"` | default |
| 3 | `.todos` | `"Todos"` | `"checklist"` | default |
| 4 | `.contacts` | `"Contacts"` | `"person.crop.circle"` | default |
| 5 | `.search` | `"Search"` | `"magnifyingglass"` | `.search` |

### 2. Pure Compact ↔ Sidebar Mapping Helpers on `WorkspaceTab`

- `static func tab(for sidebarSelection: WorkspaceSidebarSelection) -> WorkspaceTab`:
  - `.home`, `.note`, `.newDraft` → `.home`
  - `.calendar` → `.calendar`
  - `.todos` → `.todos`
  - `.contacts` → `.contacts`
  - `.search` → `.search`
- `var defaultSidebarSelection: WorkspaceSidebarSelection`:
  - `.home` → `.home`
  - `.calendar` → `.calendar`
  - `.todos` → `.todos`
  - `.contacts` → `.contacts`
  - `.search` → `.search`

### 3. `WorkspaceRootView` Navigation State

| State Property | Type | Owns |
| --- | --- | --- |
| `selectedTab` | `WorkspaceTab` (default `.home`) | Active bottom tab on compact width |
| `homeNavPath` | `[WorkspaceDestination]` | Notes/links pushed from Home (`/README.md`) |
| `calendarNavPath` | `[WorkspaceDestination]` (**NEW**) | Source pages/links pushed from Calendar tab |
| `todosNavPath` | `[WorkspaceDestination]` (**NEW**) | Source pages/links pushed from Todos tab |
| `contactsNavPath` | `[WorkspaceDestination]` | Contact details/links pushed from Contacts tab |
| `searchNavPath` | `[WorkspaceDestination]` | Results/views pushed from Search tab |

## State Transitions

### A. Compact Tab & Keyboard Shortcut Navigation

| Trigger | Resulting State |
| --- | --- |
| Tap `Home` tab / `⌘1` (`showHome`) | `selectedTab = .home` (`⌘1` also clears `homeNavPath = []`) |
| Tap `Calendar` tab / `⌘2` (`showCalendar`) | `selectedTab = .calendar` (`⌘2` also clears `calendarNavPath = []`) |
| Tap `Todos` tab / `⌘3` (`showTodos`) | `selectedTab = .todos` (`⌘3` also clears `todosNavPath = []`) |
| Tap `Contacts` tab / `⌘4` (`showContacts`) | `selectedTab = .contacts` |
| Tap `Search` tab / `⌘5`, `⌘K`, `⇧⌘F` (`showSearch`) | `searchNavPath = []`, `selectedTab = .search` (focuses field when requested) |
| Tap calendar event inside `Calendar` tab | `calendarNavPath.append(.file(path: path, autoFocus: false))`; Back returns to Calendar |
| Tap todo inside `Todos` tab | `todosNavPath.append(.file(path: path, autoFocus: false))`; Back returns to Todos |
| Tap `Open Home` in empty Calendar or Todos | `homeNavPath = []`, `selectedTab = .home` |
| Tap inline `[[calendar:...]]` / `[[todo:...]]` in any note | Pushes onto that tab's current `NavigationStack` via `WorkspaceDestinationRouter`; Back returns to originating note |
| `⌘N` (`newNote`) on compact width | Resolves `activeNewNoteDirectory` from the active tab's top pushed `.file` / `.newDraft` (across `homeNavPath`, `calendarNavPath`, `todosNavPath`), else `""`; switches to `Home` and pushes `.newDraft(directory:)` |

### B. Compact ↔ Regular Size-Class Sync (iPad Split Screen / Rotation)

| Direction | Mapping |
| --- | --- |
| Sidebar → Compact (`syncCompactState`) | `.home` → `.home` (`homeNavPath = []`); `.calendar` → `.calendar` (`calendarNavPath = []`); `.todos` → `.todos` (`todosNavPath = []`); `.contacts` → `.contacts`; `.search` → `.search`; `.note(path)` → `.home` + trail; `.newDraft(dir)` → `.home` + `[.newDraft(dir)]` |
| Compact → Sidebar (`syncSidebarStateFromCompact`) | `.calendar` → `sidebarSelection = .calendar`, `splitDetailNavPath = calendarNavPath`; `.todos` → `sidebarSelection = .todos`, `splitDetailNavPath = todosNavPath`; `.contacts` → `.contacts`; `.search` → `.search`, `splitDetailNavPath = searchNavPath`; `.home` → resolves from `homeNavPath.last` (unchanged) |
