---
description: "Actionable, dependency-ordered task list for Spec 034 Saved Search Views Replacing Fixed Navigation"
---

# Tasks: Saved Search Views Replacing Fixed Navigation

**Input**: Design documents from `/specs/034-saved-search-views/`
**Prerequisites**: `plan.md`, `spec.md`, `research.md`, `data-model.md`, `contracts/saved-views-contract.md`, `quickstart.md`

## Phase 1: Foundational Models, Storage & `created_at`

**Purpose**: Core pure-Swift models, recursive predicate evaluator, synced + personal storage, and `created_at` metadata.

- [ ] T001 [P] Create `SavedViewModels.swift` defining `SavedView` (`data-model.md`: `SavedView.id`, `SavedView.title`, `SavedView.scope`, `SavedView.isPinned`, `SavedView.filter`, `SavedView.sort`, `SavedView.viewAs`, `SavedView.todoLayout`, `SavedView.calendarLayout`, `SavedView.showMatchingCount`, `SavedView.showUnreadIndicator`, `SavedView.order`), `FilterGroup`, `FilterNode`, `FilterRule`, `FilterDateValue`, and pre-seeded defaults (`default-todos`, `default-calendar`, `default-contacts`) in `apps/ios/Spiti/SavedViewModels.swift`
- [ ] T002 [P] Create `PersonalViewsStore.swift` for atomic per-group local persistence (`personal-views.json`) in `apps/ios/Spiti/PersonalViewsStore.swift`
- [ ] T003 [P] Add `savedViews` (map keyed by `id`) and `savedViewsSeeded` accessors on `SettingsNode` (preserving `appearance` and `children` at root `"/"`) in `apps/ios/Spiti/LayeredSettings.swift`
- [ ] T004 [P] Add `createdAt` parsing (handling unquoted ISO dates and ISO-8601 date-times via `extractRawValue` fallback), `settingCreatedAt`, and collapsed-summary auto-hiding for `created_at` in `apps/ios/Spiti/NoteDocument.swift` and `apps/ios/Spiti/WorkspaceIndex.swift`
- [ ] T005 Create `SavedViewEvaluator.swift` implementing recursive `All`/`Any` predicate evaluation, dynamic `current_user`/`unassigned`, prefix `path`, list `inList`/`notInList`, relative `TODAY +/- N days`, sorting, and `SavedViewEvaluation` (`matchingCount`, `hasUnread`) in `apps/ios/Spiti/SavedViewEvaluator.swift` (depends on T001, T004)
- [ ] T006 Wire household & personal saved view loading, seeding (`saved_views_seeded`), CRUD, live `SavedViewEvaluation` computation, and `created_at` stamping on newly created notes in `apps/ios/Spiti/WorkspaceStore.swift` and `apps/ios/Spiti/WorkspaceSyncCoordinator.swift` (depends on T002, T003, T004, T005)

## Phase 2: User Story 4 — View Layouts & Unified View Detail Renderer (P1/P2)

- [ ] T007 [US4] Add `TodoViewLayout` (`.nested`, `.grouped`, `.list`) support and pre-filtered item injection to `apps/ios/Spiti/TodosView.swift`
- [ ] T008 [US4] Extract stack-free contacts list view (avoiding nested `NavigationStack`) in `apps/ios/Spiti/ContactsView.swift` and allow pre-filtered calendar items in `apps/ios/Spiti/CalendarView.swift`
- [ ] T009 [US4] Create `SavedViewDetailView.swift` rendering any `SavedView` across `Notes`, `Todos` (`nested`/`grouped`/`list`), `Calendar`, and `Contacts`, with toolbar Edit View / Sort / Layout / Delete actions in `apps/ios/Spiti/SavedViewDetailView.swift` (depends on T005, T007, T008)

## Phase 3: User Stories 2, 3, 5 — Progressive 3-Tier Search, Save View & Advanced Rules (P1/P2)

- [ ] T010 [US2] [US3] [US5] Upgrade `apps/ios/Spiti/SearchView.swift` with Tier 1 (plain search + type pills + recent `#tag` chips, zero operators), Tier 2 (native Filter sheet with Status, Assigned multi-select OR, Path prefix, Date/Due/Created presets, Include/Exclude tags, Sort, View As, Todo/Calendar layout), Tier 3 (collapsed Advanced Rules disclosure with recursive `All`/`Any` group builder and `TODAY +/- N days`), and Save View sheet ("Pin for everybody" and/or "Pin for me", item count toggle, unread indicator toggle)

## Phase 4: User Story 1 — Unified Navigation & Sidebar `Views` Section (P1)

- [ ] T011 [US1] Update `WorkspaceSidebarOutlineView.swift` to rename top `Notes` to `Home`, remove hardcoded `Calendar`/`Todos`/`Contacts` top items, add the `Views` section above `Pinned` with optional trailing matching count + unread indicator and context menus (Edit, Rename, Unpin, Delete), and show `Home`, `Agent`, `Views`, `Pinned`, `Notes` in both `.fullSidebar` and `.compactDrawer` modes in `apps/ios/Spiti/WorkspaceSidebarOutlineView.swift`
- [ ] T012 [US1] Update `WorkspaceSidebarDrawerView.swift`, `WorkspaceSplitView.swift`, `WorkspaceViews.swift`, and `SpitiCommands.swift` to remove `compactTabView` and `WorkspaceTab`, replace `.calendar`/`.todos`/`.contacts` with `.savedView(id:)`, add 1-tap trailing Search button to compact iPhone top bar, keep `Agent` in sidebar/drawer, and rename `⌘1` to `Home`

## Phase 5: Tests, Guardrails, Interrogation & Verification

- [ ] T013 [P] Add comprehensive unit tests in `apps/ios/SpitiTests/SavedViewsTests.swift` covering recursive `All`/`Any` evaluation, dynamic `current_user`, path prefix, list include/exclude, `TODAY +/- N days`, `created_at` stamping & missing fallback, household `.settings.json` map CRDT round-trip (preserving `appearance`), `PersonalViewsStore`, pre-seeded defaults, counts & unread indicators, and todo layouts
- [ ] T014 Update existing unit/UI tests affected by unified navigation (`apps/ios/SpitiTests/WorkspaceSidebarTreeTests.swift`, `apps/ios/SpitiTests/UnseenIndicatorsIntegrationTests.swift`, `apps/ios/SpitiUIReviewTests/`) and `apps/ios/DESIGN.md`
- [ ] T015 Regenerate `apps/ios/Spiti.xcodeproj` via `xcodegen generate --spec apps/ios/project.yml`, run `python3 apps/ios/scripts/check-ios-guardrails.py`, run `SpitiTests` on Mac Catalyst, run adversarial code interrogation, fix all verified findings, and verify on compact iPhone simulator + deploy
