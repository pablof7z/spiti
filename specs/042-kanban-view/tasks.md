---

description: "Task list for Fizzy-Style Kanban View (042-kanban-view)"
---

# Tasks: Fizzy-Style Kanban View

**Input**: Design documents from `/specs/042-kanban-view/`
**Prerequisites**: `plan.md`, `spec.md`, `research.md`, `data-model.md`, `contracts/kanban-view-contract.md`, `quickstart.md`

**Organization**: Tasks are grouped by user story to enable independent implementation and testing of each story.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (`US1`, `US2`, `US3`, `US4`)
- Include exact file paths in descriptions

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Ensure clean branch/worktree baseline and verify existing iOS guardrails before editing.

- [X] T001 Fetch `origin/master` and create an isolated worktree on branch `042-kanban-view` containing `specs/042-kanban-view/` and `.specify/assessments/kanban-view/`
- [X] T002 Run `python3 apps/ios/scripts/check-ios-guardrails.py` to confirm clean baseline in `apps/ios/`

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Core Kanban data models, persistence compatibility, and evaluation engine that all user stories depend on.

**⚠️ CRITICAL**: No user story UI work can begin until this phase is complete.

- [X] T003 Extend `SavedViewPresentation` with `SavedViewPresentation.kanban` (`data-model.md`), extend `SavedView` with optional `SavedView.kanbanConfig` (`data-model.md`), and define `KanbanBoardConfig` (`KanbanBoardConfig.columns`, `KanbanBoardConfig.showMaybeColumn`, `KanbanBoardConfig.fizzyDefaults`), `KanbanColumn` (`KanbanColumn.id`, `KanbanColumn.title`, `KanbanColumn.color`, `KanbanColumn.startsFolded`, `KanbanColumn.rules`), `KanbanColumnColor`, `KanbanPropertyRule` (`KanbanPropertyRule.id`, `KanbanPropertyRule.key`, `KanbanPropertyRule.target`), and `KanbanRuleTarget` (`KanbanRuleTarget.value`, `KanbanRuleTarget.empty`, `KanbanRuleTarget.currentUser`) per `data-model.md` and `contracts/kanban-view-contract.md` in `apps/ios/Spiti/SavedViewModels.swift`
- [X] T004 Implement `KanbanColumnBucket`, `KanbanBoardResult`, and `SavedViewEvaluator.evaluateKanban` (board filter + inline search → sorted notes → left-to-right first-match-wins across `KanbanBoardConfig.columns` with case-insensitive key matching, `assigned_to`/`Assigned to` normalization, `KanbanRuleTarget.empty`, `KanbanRuleTarget.currentUser`, optional `Maybe?` catch-all via `KanbanBoardConfig.showMaybeColumn`, and accurate `matchingCount`/`hasUnread`) in `apps/ios/Spiti/SavedViewEvaluator.swift`
- [X] T005 Update `SavedViewStickyRetention` and any exhaustive `SavedViewPresentation` switches (such as `SavedViewEvaluator.swift`, `RecentSearchesStore.swift`) to handle `.kanban` cleanly in `apps/ios/Spiti/SavedViewEvaluator.swift`

**Checkpoint**: Foundation ready — Kanban models serialize cleanly and evaluate boards deterministically.

---

## Phase 3: User Story 1 - View Matching Notes as a Fizzy-Style Kanban Board (Priority: P1) 🎯 MVP

**Goal**: Render matching Markdown notes as a Fizzy-style Kanban board selectable from **View as: Kanban**, with folded vertical column strips on Mac/iPad and a full-width collapsible native `List` on iPhone.

**Independent Test**: Switch any Saved View to **View as: Kanban**; verify Fizzy defaults (`Not Now` folded, `Maybe?` expanded, `Done` folded) render on Mac/iPad (folded vertical strips expand/fold on tap) and compact iPhone (full-width native `List` with collapsible `Section(isExpanded:)`), cards display note metadata sorted by the view's Sort setting, and tapping a card opens its note with Back returning cleanly.

### Implementation for User Story 1

- [X] T006 [P] [US1] Create `KanbanCardView.swift` rendering a native `SwiftUI.Button` row inside `SwiftUI.List` (note icon, title, short preview, due badge, assignee indicator, colored tags, lock badge) with native `.contextMenu` and explicit `SwiftUI.Menu` ("Move to…") in `apps/ios/Spiti/KanbanCardView.swift`
- [X] T007 [P] [US1] Create `KanbanBoardView.swift` containing adaptive `KanbanWideBoardView` (`ScrollView(.horizontal)` + per-column `SwiftUI.List` `.plain` + header fold `SwiftUI.Button` + Fizzy-style folded vertical strip `SwiftUI.Button`), `KanbanCompactBoardView` (`SwiftUI.List` `.insetGrouped` + native collapsible `SwiftUI.Section(isExpanded:)`), and `SwiftUI.ContentUnavailableView` empty-board / zero-columns states with native `SwiftUI.Button` actions in `apps/ios/Spiti/KanbanBoardView.swift`
- [X] T008 [US1] Wire `viewAs == .kanban` into `SavedViewDetailView.swift` (draft `kanbanConfig` state, rendering `KanbanBoardView`, opening notes on card tap, and persisting `kanbanConfig` on Save) in `apps/ios/Spiti/SavedViewDetailView.swift`
- [X] T009 [US1] Wire `.kanban` into `SavedViewDisplayMenu` (`View as` submenu) and `SearchView.swift` preview/save flow in `apps/ios/Spiti/SavedViewFilterEditor.swift` and `apps/ios/Spiti/SearchView.swift`

**Checkpoint**: User Story 1 is functional and independently testable as a read-only Fizzy-style Kanban view across iPhone, iPad, and Mac.

---

## Phase 4: User Story 2 - Move Cards Across Columns with Predictable Frontmatter Write-Back (Priority: P1)

**Goal**: Enable drag-and-drop (Mac/iPad) and one-tap "Move to…" (iPhone/iPad/Mac) card moves that write only the target column's explicit `key: value` / `empty` / `currentUser` rules to YAML frontmatter while respecting note locks and detecting first-match-wins overlaps.

**Independent Test**: Move a card from `assigned_to: me` to `assigned_to: empty, status: research` and back; verify only target column keys change, `empty` keys are removed, note body and unmentioned keys stay intact, locked notes are refused with a native `.alert`, `Maybe?` is never a drop/move target, and earlier-column overlaps show a native `.alert`.

### Implementation for User Story 2

- [X] T010 [US2] Implement `KanbanMoveOutcome` and `WorkspaceStore.applyKanbanMove(path:to:view:currentMemberID:currentMemberDisplayName:)` reusing `NoteDocument` property mutation APIs, enforcing `!doc.isLocked`, applying only `KanbanColumn.rules` (`data-model.md`: `KanbanPropertyRule.key`, `KanbanRuleTarget.value`, `KanbanRuleTarget.empty`, `KanbanRuleTarget.currentUser`), normalizing `assigned_to`/`Assigned to`, and re-evaluating placement to detect earlier-column overlap in `apps/ios/Spiti/WorkspaceStore.swift`
- [X] T011 [US2] Connect `.draggable(entry.path)` on cards and `.dropDestination(for: String.self)` on explicit expanded columns and folded vertical strips (excluding `Maybe?` catch-all) plus "Move to…" actions and native `.alert` feedback for locked notes and first-match-wins overlap in `apps/ios/Spiti/KanbanBoardView.swift`, `apps/ios/Spiti/KanbanCardView.swift`, and `apps/ios/Spiti/SavedViewDetailView.swift`

**Checkpoint**: User Stories 1 and 2 work together end-to-end for interactive Kanban triage with plain-Markdown persistence.

---

## Phase 5: User Story 3 - Configure Columns, Matching Rules, Colors, and the `Maybe?` Toggle (Priority: P1)

**Goal**: Provide a native sheet editor to add, rename, recolor, reorder, fold, edit rules for, and delete columns, plus a view-level **Show "Maybe?" column** toggle that syncs cleanly for shared views.

**Independent Test**: Open **Columns…** from the Kanban menu, add a multi-rule column (`assigned_to: empty`, `status: research`), pick a color, reorder it above another column, validate that zero-rule columns are rejected, toggle **Show "Maybe?" column** off/on, and save the view.

### Implementation for User Story 3

- [X] T012 [US3] Create `KanbanColumnsEditorSheet.swift` using native `.sheet` + `NavigationStack` + `.toolbar` (`ToolbarItem`, `Button`, `EditButton`) + `SwiftUI.Form` / `SwiftUI.List` (`.insetGrouped`) with `.onMove`, `.onDelete`, `Toggle` (`KanbanBoardConfig.showMaybeColumn`, `KanbanColumn.startsFolded`), color `Picker` (`KanbanColumn.color`), and `NavigationLink` to `KanbanColumnRuleEditorView` validating `KanbanColumn.title` non-empty and `KanbanColumn.rules` non-empty (`data-model.md`) with `Picker` for `KanbanRuleTarget` (`.value`, `.empty`, `.currentUser`) in `apps/ios/Spiti/KanbanColumnsEditorSheet.swift`
- [X] T013 [US3] Add **Columns…** (`Button`) and **Show "Maybe?" Column** (`Toggle`) controls to the Kanban options section of `SavedViewDisplayMenu` and present `KanbanColumnsEditorSheet` via `.sheet` from `SavedViewDetailView.swift` in `apps/ios/Spiti/SavedViewFilterEditor.swift` and `apps/ios/Spiti/SavedViewDetailView.swift`

**Checkpoint**: Users can fully customize Kanban boards and sync configurations across household devices.

---

## Phase 6: User Story 4 - Search, Filter, Sort, and Sidebar Counters on Kanban Views (Priority: P2)

**Goal**: Ensure inline search, board filters, `Sort:` ordering, sidebar matching-item counters, and unread indicators work consistently for Kanban views.

**Independent Test**: Pin a Kanban view with matching-item count and unread indicator enabled; type in inline search, change Sort field/direction, and verify column counts, card ordering, sidebar count, and unread dot stay accurate.

### Implementation for User Story 4

- [X] T014 [US4] Verify and wire inline search (`.searchable`), active filter pills, `Sort:` ordering inside every bucket, and sidebar `SavedViewEvaluator.sidebarSummary` matching count / unread indicator for `.kanban` views in `apps/ios/Spiti/SavedViewDetailView.swift` and `apps/ios/Spiti/SavedViewEvaluator.swift`

**Checkpoint**: All 4 user stories are complete and consistent with existing Saved Views behavior.

---

## Phase 7: Polish, Tests & Cross-Cutting Verification

**Purpose**: Regenerate Xcode project, add comprehensive unit + runtime UIKit hierarchy tests, run guardrails, and verify on simulators.

- [X] T015 Regenerate `apps/ios/Spiti.xcodeproj/project.pbxproj` via `xcodegen generate --spec apps/ios/project.yml` so new Swift files are included in the `Spiti` and `SpitiTests` targets
- [X] T016 [P] Create `apps/ios/SpitiTests/KanbanTests.swift` covering Fizzy defaults, first-match-wins multi-rule matching, `showMaybeColumn` toggle, `applyKanbanMove` (value/empty/currentUser write-back, body preservation, locked-note refusal, earlier-column overlap detection), `SavedView` Codable round-trip, and all 5 positive runtime `UIHostingController` UIKit hierarchy tests (`testSavedViewKanbanToolbarMountsNativeMenu`, `testCompactBoardMountsRealUICollectionViewAndCells`, `testWideBoardMountsRealScrollViewAndColumnCollectionViews`, `testColumnsEditorMountsRealNavigationAndCollectionView`, `testEmptyBoardStatesMountRealContentUnavailableActions`)
- [X] T017 [P] Extend `apps/ios/SpitiTests/SavedViewsTests.swift` with `.kanban` presentation round-trip and backward-compatible decoding assertions
- [X] T018 Run `python3 apps/ios/scripts/check-ios-guardrails.py` and execute `xcodebuild test` for `SpitiTests/KanbanTests` and `SpitiTests/SavedViewsTests` per `specs/042-kanban-view/quickstart.md`
- [X] T019 Perform live simulator verification (iPhone compact + iPad regular, Light/Dark + Accessibility text size) with synthetic notes and confirm zero clipped controls or layout issues

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: T001 → T002
- **Foundational (Phase 2)**: T003 → T004 → T005 (blocks all user story phases)
- **User Story 1 (Phase 3 — MVP)**: T006 and T007 in parallel → T008 → T009
- **User Story 2 (Phase 4)**: T010 → T011 (builds on Phase 2 + US1 views)
- **User Story 3 (Phase 5)**: T012 → T013 (builds on Phase 2 + US1 detail/menu)
- **User Story 4 (Phase 6)**: T014 (builds on Phase 2 + US1)
- **Polish & Verification (Phase 7)**: T015 → T016 & T017 in parallel → T018 → T019

### Parallel Opportunities

- Phase 3: T006 (`KanbanCardView.swift`) and T007 (`KanbanBoardView.swift`) can be written in parallel.
- Phase 5 + Phase 4: T010 (`WorkspaceStore.swift`) and T012 (`KanbanColumnsEditorSheet.swift`) touch different files and can be written in parallel.
- Phase 7: T016 (`KanbanTests.swift`) and T017 (`SavedViewsTests.swift`) can be written in parallel after T015.

---

## Implementation Strategy

- **MVP First**: Complete Phases 1–3 for a working Fizzy-style read-only Kanban view (`View as: Kanban`), then immediately layer Phase 4 (interactive card moves with frontmatter write-back), Phase 5 (column & rule editor), Phase 6 (search/filter/sort/sidebar parity), and Phase 7 (tests, guardrails, simulator review).
