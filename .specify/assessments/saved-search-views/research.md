# Idea Research: Saved Search Views Replacing Fixed Navigation

- **Slug**: saved-search-views
- **Created**: 2026-12-13
- **Evidence confidence (overall)**: high

## Users & Demand

- Spiti+ serves non-technical household members managing shared notes, checklists, dates, and contacts on iPhone, iPad, and Mac — [source: `apps/ios/DESIGN.md`, `specs/002-collaborative-ios-notes/spec.md`] (confidence: high)
- The owner wants to eliminate fixed navigation chrome (iPhone bottom tab bar and hardcoded `Todos`, `Calendar`, `Contacts` sidebar rows) and replace them with user-definable saved searches pinned under a `Views` sidebar section above `Pinned`, while keeping casual lookups (such as searching `#marina`) simple — [source: `intake.md`] (confidence: high)
- Non-technical household members primarily perform simple lookups (recent notes, open todos, upcoming dates, contacts, single-tag filters); only power users construct multi-clause boolean queries with `OR` groups and relative date arithmetic — [source: ASSUMPTION] (confidence: medium)

## Prior Art

- **Existing Spiti+ navigation (Specs 020 & 026)**: Compact iPhone currently renders a 5-tab `TabView` (`Notes`, `Todos`, `Calendar`, `Contacts`, and `Tab(role: .search)` for `Search`) with live `.badge(count)` indicators, plus a left slide-over drawer (`WorkspaceSidebarDrawerView`) embedding `WorkspaceSidebarOutlineView` (`Pinned` + `Notes` tree). Mac/iPad sidebar lists `Notes`, `Agent`, `Calendar`, `Todos`, `Contacts`, `Search` above `Pinned` and `Notes` — [source: `apps/ios/DESIGN.md`, `apps/ios/Spiti/WorkspaceViews.swift`, `apps/ios/Spiti/WorkspaceSplitView.swift`, `specs/020-iphone-tabbar-calendar-todos/spec.md`, `specs/026-iphone-sidebar-drawer/spec.md`] (confidence: high)
- **Existing Spiti+ shared filter engine**: `Todos` and `Calendar` already share `WorkspaceFilterState` and `WorkspaceFilterMatcher`, supporting `searchQuery`, `due` (`all`, `overdue`, `dueThisWeek`, `hasDueDate`), `selectedTags` (OR across tags), `person` (`all`, `member(UUID)`, `unassigned`), `scope` (`all`, `notesOnly`, `contactsOnly`, `folder`, `page`), `pathPattern` (prefix/regex), and `propertyFilters` (AND of `key=value`). Meanwhile `WorkspaceSearchView` only supports free-text + `selectedTags` — [source: `apps/ios/Spiti/WorkspaceFilterModel.swift`, `apps/ios/Spiti/SearchView.swift`] (confidence: high)
- **Existing Spiti+ unseen-change tracking (Spec 028)**: `SeenChangeStore` persists per-device, per-note seen watermarks in `seen-versions.json` and exposes `store.unseenPaths: Set<String>` and `store.hasUnseenContacts`, already driving sidebar dots/rings — [source: `apps/ios/Spiti/SeenChangeStore.swift`, `apps/ios/Spiti/WorkspaceSplitView.swift`] (confidence: high)
- **Apple Reminders Smart Lists & Apple Notes Smart Folders**: Native iOS/macOS baseline for non-technical users. Both use a visual filter sheet with an `All` / `Any` match toggle, multi-select tags/people/dates, and sidebar pinning with live item counts. Neither exposes raw query syntax or arbitrary nested parentheses — [source: Apple iOS/macOS platform conventions / ASSUMPTION] (confidence: high)
- **Obsidian Dataview vs Obsidian Bases / Notion Views**: Text-based query languages (Dataview) proved powerful for developers but intimidating for casual users, leading Obsidian to build visual `Bases` (structured filter builder + view layout switcher). Notion's progressive filter UX starts with 1-click pill filters and hides "Add filter group" (`AND`/`OR` nesting) behind an advanced menu — [source: industry prior art / ASSUMPTION] (confidence: medium)

## Market & Context

- **Dual navigation redundancy on iPhone**: Spec 020 added the 5-tab bar before Spec 026 added the iPhone slide-over sidebar drawer. Now iPhone has both a bottom tab bar and a slide-over drawer, whereas Mac/iPad uses only the sidebar — [source: `specs/020-iphone-tabbar-calendar-todos/spec.md`, `specs/026-iphone-sidebar-drawer/spec.md`, `apps/ios/DESIGN.md`] (confidence: high)
- **Cost of doing nothing**: Search remains disconnected from `WorkspaceFilterModel` (cannot filter by type, assignee, due date, or path, and cannot be saved); adding any new household view (e.g. "My Move Tasks", "Unassigned Errands", "Kids Schedule") requires either hardcoded tabs or manual re-filtering every time — [source: `apps/ios/Spiti/SearchView.swift`, `apps/ios/Spiti/WorkspaceFilterModel.swift`] (confidence: high)

## Data & Constraints

- **No `created_at` metadata on notes**: `WorkspaceEntrySummary` and `NoteDocument` track `updatedAt`, `due`, `date`, and `date-range`, not `created_at`. `createdAt` currently exists only on `AgentModels.swift`. Supporting `created_at` requires adding a creation timestamp to note metadata or deriving it from sync history — [source: `apps/ios/Spiti/WorkspaceIndex.swift`, `apps/ios/Spiti/NoteDocument.swift`, `apps/ios/Spiti/AgentModels.swift`] (confidence: high)
- **Todos are checkboxes inside notes, not `type: todo` files**: `TodosModel.swift` extracts Markdown checkboxes (`[ ]` / `[x]`) from any note, with per-item tags, mentions, indent levels, and linked child notes (`WorkspaceTodoItem` inside `WorkspaceTodoPageGroup`). Frontmatter `type` today only distinguishes `type: contact` vs regular notes; there is no `status` frontmatter field — [source: `apps/ios/Spiti/TodosModel.swift`, `apps/ios/Spiti/NoteDocument.swift`, `apps/ios/Spiti/WorkspaceIndex.swift`] (confidence: high)
- **Synced household config already exists**: `.household.json` (backed by `PEOPLE_ROOM` CRDT in `crates/notes-peer/src/group.rs`) already syncs group-wide settings (`auto_hide_properties`), while `seen-versions.json` and `TodoSortOption` stay local per device — [source: `crates/notes-peer/src/group.rs`, `apps/ios/Spiti/SeenChangeStore.swift`, `apps/ios/Spiti/TodosModel.swift`] (confidence: high)
- **Platform & guardrail constraints**: Spiti+ targets iOS 26.0+ directly (no `#available` fallbacks), requires native `UIToolbar`/`.toolbar`/`Menu` (no custom `.ultraThinMaterial` chrome), and enforces `check-ios-guardrails.py` plus accessibility audits in Light/Dark and AXXXL — [source: `AGENTS.md`, `apps/ios/DESIGN.md`] (confidence: high)
- **Constitution alignment**: Principle III ("Clear App Ownership") requires using the simplest design that delivers the household workflow and keeping Markdown files readable and editable by household members — [source: `.specify/memory/constitution.md`] (confidence: high)

## Evidence Against the Idea

- **Arbitrary boolean ASTs (`AND`/`OR`/parentheses) are high-complexity, low-payoff for households**: Building a visual editor and query engine for arbitrary nested boolean trees, negated tag sets (`tags!=["3", "4"]`), and relative date expressions (`TODAY - "7 days"`) is substantially more complex than flat faceted filters (with multi-value OR per facet) or 1-level `All`/`Any` groups, and risks overwhelming non-technical users — [source: `intake.md`, `apps/ios/Spiti/WorkspaceFilterModel.swift`, ASSUMPTION] (confidence: high)
- **Removing the iPhone bottom tab bar increases tap distance for daily views**: Today `Todos`, `Calendar`, `Contacts`, and `Search` are 1 tap from the bottom thumb zone (Spec 020). Moving them into the sidebar drawer adds a swipe/tap step unless Search stays directly reachable in the top toolbar — [source: `specs/020-iphone-tabbar-calendar-todos/spec.md`, `apps/ios/DESIGN.md`] (confidence: high)
- **Data-model friction between note-level and item-level filtering**: A single note can contain open and done checkboxes with different tags/assignees; treating todos as `type="todo" and status!="done"` does not match the Markdown checkbox model without clear semantics for item-level vs note-level matching — [source: `apps/ios/Spiti/TodosModel.swift`] (confidence: high)
- **Three todo presentation modes (`nested`, `grouped`, `list`) + calendar creation semantics multiply UI surface**: `TodosView` already has a complex hierarchy renderer (Spec 023) and `CalendarView` already has Week/Month + inspector (Spec 016). Multiplying layout variants per saved view increases test and maintenance burden across iPhone, iPad, and Mac — [source: `apps/ios/DESIGN.md`, `apps/ios/Spiti/TodosModel.swift`, `apps/ios/Spiti/CalendarModel.swift`] (confidence: medium)
- **Recent churn**: Specs 020 (5-tab bar) and 026 (iPhone sidebar drawer) were just built. Removing the tab bar immediately discards Spec 020's tab-stack management, though it simplifies navigation into one cross-platform sidebar model — [source: `specs/020-iphone-tabbar-calendar-todos/spec.md`, `specs/026-iphone-sidebar-drawer/spec.md`] (confidence: high)

## Gaps & Open Questions

- [NEEDS CLARIFICATION: Should saved Views be personal per-member/per-device, shared household-wide in `.household.json` (or Markdown), or support both (e.g. shared household views + personal views)?]
- [NEEDS CLARIFICATION: On compact iPhone without a bottom tab bar, should Search live as a prominent top-bar button (1 tap from anywhere) or inside the sidebar drawer, and where does Agent live?]
- [NEEDS CLARIFICATION: How important is `created_at` filtering vs `updated_at` / `due` / `date`, given notes do not currently store `created_at`?]
- [NEEDS CLARIFICATION: Is 1-level visual grouping (AND across facets, OR within multi-select values, plus optional `Any`/`All` or 1-level `OR` group) enough, or is arbitrary nested boolean logic a hard requirement?]
- [NEEDS CLARIFICATION: Should default starter views (`Todos`, `Calendar`, `Contacts`) be pre-populated so existing users keep their workflows on upgrade?]

## Sources

- Local repository: `apps/ios/DESIGN.md`, `apps/ios/Spiti/WorkspaceFilterModel.swift`, `apps/ios/Spiti/SearchView.swift`, `apps/ios/Spiti/WorkspaceViews.swift`, `apps/ios/Spiti/WorkspaceSplitView.swift`, `apps/ios/Spiti/WorkspaceSidebarOutlineView.swift`, `apps/ios/Spiti/TodosModel.swift`, `apps/ios/Spiti/CalendarModel.swift`, `apps/ios/Spiti/NoteDocument.swift`, `apps/ios/Spiti/WorkspaceIndex.swift`, `apps/ios/Spiti/SeenChangeStore.swift`, `crates/notes-peer/src/group.rs` (local codebase, verified)
- Local specs & constitution: `.specify/memory/constitution.md`, `specs/020-iphone-tabbar-calendar-todos/spec.md`, `specs/026-iphone-sidebar-drawer/spec.md` (local codebase, verified)
