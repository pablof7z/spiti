---

description: "Executable task list for Archive Items (Recursive Soft-Hide)"
---

# Tasks: Archive Items (Recursive Soft-Hide)

**Input**: Design documents from `/specs/046-archive-items/`

**Prerequisites**: `plan.md`, `spec.md`, `research.md`, `data-model.md`, `contracts/archive-query-contract.md`, `quickstart.md`

**Tests**: Included per `plan.md` (unit tests, CLI search evaluator tests, and `UIHostingController` positive runtime UIKit hierarchy tests required by `native-ui-audit`).

**Organization**: Tasks are grouped by user story (`US1`–`US4`) to enable independent implementation and testing of each increment.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies on incomplete tasks)
- **[Story]**: User story label (`[US1]`, `[US2]`, `[US3]`, `[US4]`) — used only in user story phases
- Every task includes exact repository-relative file path(s)

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Ensure test scaffolding and Xcode project wiring are ready for new test files.

- [X] T001 Create test file scaffold `apps/ios/SpitiTests/ArchiveItemsTests.swift` and regenerate `apps/ios/Spiti.xcodeproj/project.pbxproj` via `xcodegen generate --spec apps/ios/project.yml`
- [X] T002 [P] Verify baseline guardrails pass by running `python3 apps/ios/scripts/check-ios-guardrails.py`

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Core frontmatter parsing, recursive companion-directory archive inheritance, and store/sync mutations that all user stories depend on.

**⚠️ CRITICAL**: No user story work can begin until this phase is complete.

- [X] T003 Implement `NoteDocument.isArchived`, `NoteDocument.settingArchived(_:)`, and built-in `"archived"` key registration (per `data-model.md`: `NoteDocument.archived`) in `apps/ios/Spiti/NoteDocument.swift`
- [X] T004 Implement `WorkspaceEntrySummary.isDirectlyArchived`, `WorkspaceEntrySummary.archivedAncestorPath`, `WorkspaceEntrySummary.isArchived`, and `WorkspaceEntrySummary.displayTitle` plus O(N) companion-directory recursive inheritance and outermost-ancestor resolution in `WorkspaceIndex.assemble(_:)` (per `data-model.md`: `WorkspaceEntrySummary.isDirectlyArchived`, `WorkspaceEntrySummary.archivedAncestorPath`, `WorkspaceEntrySummary.isArchived`, `WorkspaceEntrySummary.displayTitle`) in `apps/ios/Spiti/WorkspaceIndex.swift`
- [X] T005 Implement `isDirectlyArchived(path:)`, `isArchived(path:)`, `archivedAncestorPath(for:)`, and `setArchived(_:path:)` with root `README.md` rejection guard (per `data-model.md`: `NoteDocument.archived`) in `apps/ios/Spiti/WorkspaceStore.swift`
- [X] T006 [P] Implement `setArchived(_:path:)` mirroring `setPinned(_:path:)` in `apps/ios/Spiti/WorkspaceSyncCoordinator.swift`
- [X] T007 [P] Add `ArchiveFilterMode` enum and optional `SavedView.archived` property with backwards-compatible JSON encoding/decoding, validation error on unknown values, and `extendsPath` inheritance (per `data-model.md`: `ArchiveFilterMode`, `SavedView.archived`; `contracts/archive-query-contract.md`) in `apps/ios/Spiti/SavedViewModels.swift`

**Checkpoint**: Foundation ready — recursive frontmatter archive state, store/sync mutations, and `ArchiveFilterMode` query model are in place.

---

## Phase 3: User Story 1 - Archive and Unarchive an Item Recursively (Priority: P1) 🎯 MVP

**Goal**: Allow household members to archive and unarchive any non-root unlocked note from note-level actions (note menu and properties), propagating recursively to all nested descendants without touching child files.

**Independent Test**: Archive a parent note with nested child notes, verify `archived: true` is written only to the parent while descendants resolve as inherited-archived, confirm root `README.md` cannot be archived, and unarchive to restore active state.

### Implementation for User Story 1

- [X] T008 [P] [US1] Add `NotePropertiesView.Change.setArchived(Bool)` and a native SwiftUI `Toggle` for `Archived` (omitted on root `README.md` and hidden from ordinary active summary lines) in `apps/ios/Spiti/NotePropertiesView.swift`
- [X] T009 [US1] Add `Archive` / `Unarchive` / `Open Archived Parent` actions to the native SwiftUI `Menu` (`note-actions`) for non-root, unlocked saved notes in `apps/ios/Spiti/WorkspaceViews.swift`
- [X] T010 [P] [US1] Add unit tests for `NoteDocument.isArchived`/`settingArchived(_:)`, root `README.md` guard, `<dir>/README.md` and `<path>.md` recursive inheritance, sibling prefix safety (`gym.md` vs `gym-2.md`), ancestor-wins-over-`archived: false`, outermost archived ancestor selection, and `UIHostingController` runtime hierarchy tests asserting the `UISwitch` in `NotePropertiesView` and `UIButton` (`note-actions`) in `apps/ios/SpitiTests/ArchiveItemsTests.swift`

**Checkpoint**: User Story 1 is independently functional and testable.

---

## Phase 4: User Story 2 - Swipe to Archive from Link Lists (Priority: P1)

**Goal**: Provide a trailing `Archive` swipe action alongside `Remove` on workspace link rows in read-view Markdown link lists (such as `Projects`), hiding archived link rows in default read view while keeping hand-written links intact in Markdown source.

**Independent Test**: Swipe left on a workspace link row in read view, verify both `Archive` and `Remove` actions appear (and `Archive` is omitted for external URLs and root `README.md`), tap `Archive`, confirm target gets `archived: true`, row disappears from read view, and parent Markdown source retains the original link line.

### Implementation for User Story 2

- [X] T011 [US2] Skip resolved archived targets in `MarkdownReadView.extractLinkListItem` / `partitionUnorderedList` (preserving Markdown source) and add trailing `Archive` `UIContextualAction` (`archivebox`, `performsFirstActionWithFullSwipe = false`) alongside `Remove` in `NativeMarkdownLinkListView.swipeActions(at:edge:)` for archivable non-root unlocked workspace targets in `apps/ios/Spiti/MarkdownReadView.swift`
- [X] T012 [US2] Wire `onArchiveLink` from `MarkdownReadView` to `sync.setArchived(true, path:)` (never mutating the parent note's Markdown source) in `apps/ios/Spiti/WorkspaceViews.swift`
- [X] T013 [P] [US2] Add unit tests for read-view link-list hiding while preserving source Markdown plus a `UIHostingController` runtime UIKit hierarchy test mounting `MarkdownLinkListContainer` to assert `UICollectionView`, `UICollectionViewListCell`, and both `"Remove"` and `"Archive"` `UIContextualAction`s (and `"Archive"` omitted for external URLs and root `README.md`) in `apps/ios/SpitiTests/ArchiveItemsTests.swift`

**Checkpoint**: User Stories 1 and 2 are independently functional and testable.

---

## Phase 5: User Story 3 - Skip Archived Items Across Listings, Search, and Filters by Default (Priority: P1)

**Goal**: Exclude directly and inherited archived items by default across every everyday Spiti+ listing, search, filter, sidebar, Quick Open, autocomplete, and CLI search surface.

**Independent Test**: Archive a project subtree containing pinned notes, recent notes, due-soon notes, open todos, calendar events, contacts, hashtags, unread edits, and directory cards; verify 100% disappear from Sidebar, Search, Saved Views (all 5 presentations), Quick Open, link autocomplete, directory cards, tag counts, and `spiti search`.

### Implementation for User Story 3

- [X] T014 [P] [US3] Exclude effectively archived entries by default in `WorkspaceIndex` derived collections (`allTags`, `contactTags`, `pinnedItems`, `recentItems`, `dueSoonItems`, `contacts`, `directoryCards`, `tags(in:)`, `contactTags(in:)`, and `search(...)`) while preserving archived `todoGroups` and `calendarItems` for explicit filter evaluation in `apps/ios/Spiti/WorkspaceIndex.swift`
- [X] T015 [P] [US3] Add `isDirectlyArchived` to `SidebarSignature` (per `data-model.md`: `WorkspaceSidebarTree.SidebarSignature.isDirectlyArchived`), skip archived entries in `WorkspaceSidebarTree.build(from:textForPath:)`, omit empty archived folders, and exclude archived paths from `unseenKindByNodeID` in `apps/ios/Spiti/WorkspaceSidebarTree.swift`
- [X] T016 [P] [US3] Filter out archived entries from Quick Open candidates in `apps/ios/Spiti/QuickOpenView.swift`
- [X] T017 [P] [US3] Filter out archived entries from link autocomplete suggestions in `apps/ios/Spiti/SegmentedAutocompletePopover.swift`
- [X] T018 [US3] Enforce `SavedView.archived` (per `data-model.md`: `ArchiveFilterMode`, `SavedView.archived`) across `evaluateNotes`, `evaluateTodos`, `evaluateCalendar`, `evaluateContacts`, and `evaluateKanban`—defaulting to `.exclude`, with automatic `.include` opt-in when `FilterGroup` explicitly references `property:archived`—in `apps/ios/Spiti/SavedViewEvaluator.swift`
- [X] T019 [P] [US3] Add unit tests verifying default exclusion across `WorkspaceIndex` collections, `WorkspaceSidebarTree` (including cache invalidation and unread dots), `QuickOpen`, autocomplete, and all 5 `SavedViewEvaluator` presentations in `apps/ios/SpitiTests/ArchiveItemsTests.swift`

**Checkpoint**: All active workspace views and CLI search exclude archived items cleanly by default.

---

## Phase 6: User Story 4 - Explicitly Find, Identify, and Unarchive Archived Items (Priority: P2)

**Goal**: Let users explicitly include or isolate archived items in Search, Saved Views, and CLI search, clearly label every displayed archived item title with `(Archived)`, and provide one-tap `Unarchive` (or navigation to the archived ancestor) when viewing an archived note.

**Independent Test**: Set `Archived` filter to `Include` and `Only` in Search, Saved Views, and CLI search; confirm archived items appear with `(Archived)` on their title across all views/tabs; open both a directly archived note (`Unarchive` button) and an ancestor-archived child note (`Open <Ancestor>` button) and restore active state.

### Implementation for User Story 4

- [X] T020 [P] [US4] Add native SwiftUI `Section` + `Picker` for `ArchiveFilterMode` (`Exclude` / `Include` / `Only`) to `FilterBuilderPopover` plus `englishSummary` and removable pill formatting in `apps/ios/Spiti/SavedViewFilterEditor.swift`
- [X] T021 [US4] Wire `ArchiveFilterMode` state into `WorkspaceSearchView` (`hasActiveSearch`, `previewView`, Save View persistence) and render `entry.displayTitle` in Search result rows in `apps/ios/Spiti/SearchView.swift`
- [X] T022 [P] [US4] Wire `ArchiveFilterMode` editing/display and `displayTitle` into Saved View detail and note rows in `apps/ios/Spiti/SavedViewDetailView.swift`
- [X] T023 [US4] Display `<Title> (Archived)` on archived note headers and add a compact native SwiftUI status row (`HStack` + `Label` + `.buttonStyle(.bordered)` `Button` with `Color(.secondarySystemGroupedBackground)`) offering `Unarchive` (directly archived) or `Open <Ancestor>` (inherited-archived) in `apps/ios/Spiti/WorkspaceViews.swift`
- [X] T024 [P] [US4] Render `(Archived)` on archived item titles across open tabs, Kanban cards, Todos page headers, Calendar items, and Contacts rows in `apps/ios/Spiti/WorkspaceTabStripView.swift`, `apps/ios/Spiti/KanbanCardView.swift`, `apps/ios/Spiti/TodosView.swift`, `apps/ios/Spiti/CalendarView.swift`, and `apps/ios/Spiti/ContactsView.swift`
- [X] T025 [P] [US4] Emit `isArchived` and `displayTitle` in CLI search JSON output (per `contracts/archive-query-contract.md`) in `apps/backend/search-engine/main.swift`
- [X] T026 [P] [US4] Add Swift package evaluator tests for `exclude` / `include` / `only` archive modes and `property:archived` opt-in in `apps/backend/search-engine/Tests/SavedQueryTests/` and end-to-end CLI tests in `apps/backend/tests/search_cli.py`
- [X] T027 [P] [US4] Add `UIHostingController` positive runtime UIKit hierarchy tests for `FilterBuilderPopover` (`UICollectionView`/`UITableView` + `UISegmentedControl`/`UIButton` backing `Archived` `Picker`), archived note status bar (`UIButton` for `Unarchive` and `Open <Ancestor>`), and Search/Saved View row `" (Archived)"` title rendering in `apps/ios/SpitiTests/ArchiveItemsTests.swift`

**Checkpoint**: All 4 user stories are independently functional and tested end-to-end across iOS, Mac Catalyst, and CLI search.

---

## Phase 7: Polish & Cross-Cutting Concerns

**Purpose**: End-to-end verification, guardrails, search-engine rebuild, and simulator UI review.

- [X] T028 Rebuild `spiti-search-engine` via `apps/backend/scripts/build-search-engine.sh` and run `swift test --package-path apps/backend/search-engine` and `python3 apps/backend/tests/search_cli.py`
- [X] T029 Run `python3 apps/ios/scripts/check-ios-guardrails.py` and full unit test suite (`ArchiveItemsTests`, `SavedViewEvaluatorTests`, `WorkspaceIndexTests`, `MarkdownReadParserTests`) on iOS 26 Simulator per `specs/046-archive-items/quickstart.md`
- [X] T030 Run synthetic-data iOS 26 Simulator UI walkthrough (light/dark mode + Accessibility Dynamic Type) verifying `Projects` swipe-to-archive, read-vs-edit link preservation, Search archive filter, `(Archived)` titles, and unarchive restoration per `specs/046-archive-items/quickstart.md`

---

## Dependencies & Execution Order

### Phase Dependencies

- **Phase 1 (Setup)**: No dependencies — start immediately.
- **Phase 2 (Foundational)**: Depends on Phase 1 — BLOCKS all user stories (`US1`–`US4`).
- **Phase 3 (`US1`)**, **Phase 4 (`US2`)**, **Phase 5 (`US3`)**: All depend only on Phase 2 and can proceed in parallel or sequentially (`US1` → `US2` → `US3`).
- **Phase 6 (`US4`)**: Depends on Phase 2 and `T018` (`SavedViewEvaluator` archive mode) from Phase 5.
- **Phase 7 (Polish)**: Depends on all desired user stories being complete.

### Parallel Opportunities

- **Phase 2**: `T006` (`WorkspaceSyncCoordinator.swift`) and `T007` (`SavedViewModels.swift`) can run in parallel once `T003`–`T005` are underway.
- **Phase 3 (`US1`)**: `T008` (`NotePropertiesView.swift`) and `T009` (`WorkspaceViews.swift`) touch different files and can run in parallel.
- **Phase 5 (`US3`)**: `T014` (`WorkspaceIndex.swift`), `T015` (`WorkspaceSidebarTree.swift`), `T016` (`QuickOpenView.swift`), and `T017` (`SegmentedAutocompletePopover.swift`) touch independent files and can run in parallel.
- **Phase 6 (`US4`)**: `T020` (`SavedViewFilterEditor.swift`), `T022` (`SavedViewDetailView.swift`), `T024` (display-title views), and `T025`/`T026` (`spiti-search-engine` CLI) can run in parallel.

### Parallel Example: User Story 3

```bash
# Run independent default-exclusion surface updates in parallel:
Task: "T014 [P] [US3] Exclude archived entries in WorkspaceIndex derived collections in apps/ios/Spiti/WorkspaceIndex.swift"
Task: "T015 [P] [US3] Update SidebarSignature and filter archived entries in apps/ios/Spiti/WorkspaceSidebarTree.swift"
Task: "T016 [P] [US3] Filter archived entries in apps/ios/Spiti/QuickOpenView.swift"
Task: "T017 [P] [US3] Filter archived entries in apps/ios/Spiti/SegmentedAutocompletePopover.swift"
```

---

## Implementation Strategy

### MVP First (User Stories 1–3, all P1)

1. Complete Phase 1 (Setup) + Phase 2 (Foundational).
2. Complete Phase 3 (`US1`: recursive frontmatter archive + note actions) → validate independently.
3. Complete Phase 4 (`US2`: `Projects` link-list swipe-to-archive + read-view hiding) → validate independently.
4. Complete Phase 5 (`US3`: default exclusion across all listings, search, filters, sidebar, Quick Open, CLI search) → validate independently.
5. Complete Phase 6 (`US4`: explicit `Include` / `Only` archive filter, `(Archived)` titles, and unarchive / ancestor navigation) → validate independently.
6. Complete Phase 7 (Polish, guardrails, CLI search rebuild, and simulator walkthrough).
