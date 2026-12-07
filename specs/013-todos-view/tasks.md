# Tasks: Workspace Todos View

**Input**: Design documents from `/specs/013-todos-view/`  
**Prerequisites**: `plan.md`, `spec.md`, `research.md`, `data-model.md`, `contracts/todos-ui-contract.md`, `quickstart.md`

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: User story label (`[US1]`, `[US2]`, `[US3]`)

---

## Phase 1: Foundational Models & Index Integration

**Purpose**: Pure-Swift todo data model, extraction engine, cached index snapshot, and safe store toggle/undo helper.

- [X] T001 Create `TodosModel.swift` in `apps/ios/Spiti/TodosModel.swift` implementing `WorkspaceTodoItem` (`id`, `pagePath`, `lineLocation`, `occurrenceIndex`, `indentLevel`, `rawLineText`, `displayText`, `itemTags`, `effectiveTags`, `mentionedMemberIDs`, `effectiveMemberIDs`, `mentionedFallbackNames`), `WorkspaceTodoPageGroup`, `WorkspaceTodoSnapshot`, `TodoDueFilter`, `TodoPersonFilter`, `TodoScopeFilter`, `TodoFilterState`, `TodoSortOption`, `CompletedTodoUndo`, and `WorkspaceTodoExtractor` per `data-model.md`
- [X] T002 Update `apps/ios/Spiti/WorkspaceIndex.swift` to make `TypoQuery` internal, capture `assignedTo` on `WorkspaceEntrySummary` if helpful, and build + cache `WorkspaceTodoSnapshot` (`todos`) inside `WorkspaceIndex.build`
- [X] T003 Update `apps/ios/Spiti/WorkspaceStore.swift` to add `setTodoChecked(pagePath:lineLocation:expectedRawLine:checked:)` with safe line relocation fallback, `MarkdownBlocks.toggleAndSortChecklist`, `NoteDocument.replacingBody`, and `CompletedTodoUndo` payload return per `data-model.md`

**Checkpoint**: Todo extraction, filtering, sorting, and safe checkbox toggle/undo compile and are unit-testable.

---

## Phase 2: User Story 1, 2 & 3 — Todos View & Home `Views` Entry Point (Priority: P1)

**Goal**: Surface **Todos** under a new **Views** section on **Home** with page-grouped unchecked checkboxes, direct toggle + Undo, source-page push navigation, combinable filters (search, Due, Tag, Person, Scope), and persistent sorting (Most Recent, Oldest First, Due Date, Page Name, Most Todos).

- [X] T004 [US1] [US2] [US3] Create `apps/ios/Spiti/TodosView.swift` implementing `TodosView` per `contracts/todos-ui-contract.md`: `.searchable`, toolbar **Filter** menu (Due, Person, Tag, Scope, Reset Filters) and **Sort** menu (`TodoSortOption` persisted in `UserDefaults`), wrapping `TagFlowLayout` quick-filter chips & active-filter pills, `.insetGrouped` page sections with tappable page headers, 44×44pt checkbox buttons with haptic + Undo toast banner, inline save-failure retry banner, and empty / no-match states
- [X] T005 [US1] Update `apps/ios/Spiti/HomeView.swift` to bind a `NavigationStack(path:)` supporting `.todos` and `.destination(WorkspaceDestination)`, add the **Views** section with the **Todos** row (`home-view-todos`, `checklist` icon, live open-todo count), and wire `WorkspaceDestinationRouter` so `Home → Todos → Page` preserves filter and sort state on Back

**Checkpoint**: Feature compiles and runs end-to-end across iPhone, iPad, and Mac Catalyst.

---

## Phase 3: Tests, Project Regeneration & Documentation

- [X] T006 [P] Create unit test suite in `apps/ios/SpitiTests/TodosTests.swift` verifying extraction edge cases (fenced code blocks, `[x]`/`[X]`, blank checkboxes, nested sub-tasks, duplicate lines, inline mentions/links/tags), all 5 `TodoSortOption` modes, all combinable `TodoFilterState` facets, and `WorkspaceStore.setTodoChecked` toggle + offset-relocation + Undo
- [X] T007 [P] Update `apps/ios/SpitiUIReviewTests/BlockWorkspaceWorkflowTests.swift` with `testTodosViewGroupingFiltersSortingAndToggle` verifying `Home → Views → Todos`, grouping, sort switching, tag & search filtering + Reset Filters, checkbox toggle + Undo, page navigation + Back preservation, and `performAccessibilityAudit()`
- [X] T008 [P] Update `apps/ios/DESIGN.md` to document the Home **Views** section and **Todos** view pattern
- [X] T009 Regenerate `apps/ios/Spiti.xcodeproj` via `xcodegen generate --spec apps/ios/project.yml`

---

## Phase 4: Verification & UI Review

- [X] T010 Run `SpitiTests/TodosTests` and full `SpitiTests` on iOS simulator and confirm 100% pass
- [X] T011 Run `SpitiUIReview` `testTodosViewGroupingFiltersSortingAndToggle` on compact iPhone simulator in Light/Standard and Dark/Accessibility-XXXL, export and inspect screenshots, and verify zero `performAccessibilityAudit()` failures
- [X] T012 Verify Mac Catalyst Debug build succeeds cleanly (`platform=macOS,variant=Mac Catalyst`)
