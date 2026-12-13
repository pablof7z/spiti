# Phase 0 Research: Saved Search Views Replacing Fixed Navigation

**Feature**: `034-saved-search-views` | **Date**: 2026-12-13

## Design Decisions

### 1. Synced Household Storage for "Pin for Everybody" Views
- **Decision**: Store household-shared saved views in the root `SETTINGS_ROOM` node (`path: ""`, projected to `.settings.json`) under keys `"saved_views"` (JSON array of `SavedView` objects) and `"saved_views_seeded"` (boolean).
- **Rationale**: `SETTINGS_ROOM` (`NotesWorkspace.pathSettings()` / `setPathSettings(path:settingsJson:)`) already syncs arbitrary JSON objects across all household peers via Loro CRDT, supports offline writes + `nudgeSync()`, and preserves unknown keys in `SettingsNode.raw: [String: SettingsJSONValue]` (`LayeredSettings.swift`). Reusing it requires zero Rust/FFI or XCFramework changes and keeps household config human-readable in `.settings.json`.
- **Alternatives considered**:
  - Adding a new `saved_views` field to `PeopleFile` / `.household.json` in `crates/notes-peer`: requires Rust changes, UniFFI regeneration, and XCFramework rebuilds for all targets while duplicating what `SETTINGS_ROOM` already solves.
  - Storing views as Markdown files in `/views/*.md`: pollutes the household notes tree and search results unless special-cased everywhere.

### 2. Local Storage for "Pin for Me" Personal Views
- **Decision**: Store personal saved views atomically in `<rootDirectory>/personal-views.json` right beside `<rootDirectory>/seen-versions.json` via a dedicated `PersonalViewsStore` class.
- **Rationale**: Mirrors `SeenChangeStore` (Spec 028): per-group, per-device, atomic write, zero risk of leaking personal views to other household members, and works offline identically to group views.
- **Alternatives considered**:
  - `UserDefaults`: harder to scope cleanly per household group directory and harder to test with disposable temp directories.

### 3. Recursive Filter Predicate Engine
- **Decision**: Introduce a dedicated pure-Swift `SavedViewModels.swift` + `SavedViewEvaluator.swift` defining a recursive `FilterNode` AST (`indirect enum FilterNode: Codable, Equatable, Hashable` with `.group(FilterGroup)` and `.rule(FilterRule)`), where `FilterGroup` has `match: .all | .any` and `children: [FilterNode]`.
- **Rationale**: Keeps the data model clean, future-proof, and unit-testable in isolation. Tier 1 (casual search) and Tier 2 (faceted pickers) project directly into and out of `FilterNode` when simple, while Tier 3 (Advanced Rules) edits the `FilterNode` tree directly. Existing `TodosModel`, `CalendarModel`, and `WorkspaceIndex` remain the single source of truth for item extraction; `SavedViewEvaluator` evaluates `FilterNode` against `WorkspaceIndex` + `WorkspaceStore` + `HouseholdRoster` + `SeenChangeStore`.
- **Alternatives considered**:
  - Extending flat `WorkspaceFilterState` with ad-hoc OR booleans: cannot represent arbitrary nested `All`/`Any` groups cleanly and would create scattered conditionals.

### 4. Unifying Navigation Across iPhone, iPad, and Mac
- **Decision**: Remove `compactTabView` (`TabView` with 5 tabs) and `WorkspaceTab` from `WorkspaceViews.swift`. Compact iPhone uses a single root `NavigationStack` with `WorkspaceSidebarDrawerOverlay`, a leading `sidebar.left` button, and a trailing `magnifyingglass` Search button in the top toolbar. Rename top-level `.home` display label from `"Notes"` to `"Home"` across `WorkspaceSidebarOutlineView.swift` and `SpitiCommands.swift`. Remove hardcoded `.calendar`, `.todos`, `.contacts` cases from `WorkspaceSidebarSelection`, replacing them with `.savedView(id: String)`.
- **Rationale**: Eliminates dual iPhone navigation chrome, reduces `WorkspaceRootView` state (no 5 parallel `NavigationPath`s), and ensures built-in `Todos`, `Calendar`, and `Contacts` are true editable `SavedView` instances in the sidebar `Views` section.
- **Alternatives considered**:
  - Keeping `.todos`/`.calendar`/`.contacts` as legacy enum cases alongside `.savedView`: creates two parallel code paths and violates Redesign From First Principles.

### 5. Todo Layouts (`nested`, `grouped`, `list`)
- **Decision**: Add `TodoViewLayout: String, Codable, CaseIterable` (`nested`, `grouped`, `list`) to `SavedView`. In `TodosView`:
  - `.nested` renders the existing `WorkspaceTodoOutline` with `row.depth` indentation.
  - `.grouped` renders the same `WorkspaceTodoOutline` with visual indentation flattened to `0`.
  - `.list` renders each `WorkspaceTodoOutline.Section` as a single navigation row showing page title, open item count, and chevron (`>`), pushing the source page on tap.
- **Rationale**: Reuses 100% of `WorkspaceTodoOutline` sectioning, filtering, and counting without duplicating todo parsing.

### 6. Simple `created_at` Stamping on New Notes
- **Decision**: When `WorkspaceStore.createNote(...)` creates a new note, stamp `created_at: YYYY-MM-DDTHH:MM:SSZ` in YAML frontmatter (via `NoteDocument`), parse both `YYYY-MM-DD` and ISO-8601 date-times in `NoteDocument.createdAt`, expose `createdAt: Date?` on `WorkspaceEntrySummary`, `WorkspaceTodoPageGroup`, and `WorkspaceCalendarItem`, and include `"created_at"` in `WorkspaceStore.defaultAutoHidePropertyKeys` so it stays out of collapsed note summaries.
- **Rationale**: Satisfies KISS — zero sync migration or backfill required, full day+time sort precision for new notes, and clean parsing for any manually backfilled `created_at: YYYY-MM-DD` frontmatter.
