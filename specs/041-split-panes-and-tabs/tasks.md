---

description: "Actionable, dependency-ordered task list for Split Panes and Workspace Tabs"
---

# Tasks: Split Panes and Workspace Tabs

**Input**: Design documents from `/specs/041-split-panes-and-tabs/`

**Prerequisites**: [plan.md](plan.md), [spec.md](spec.md), [research.md](research.md), [data-model.md](data-model.md), [contracts/workspace-layout-and-ui.md](contracts/workspace-layout-and-ui.md), [quickstart.md](quickstart.md)

**Tests**: Included per `plan.md` (unit tests for split-tree/persistence/live-sync invariants and mandatory positive `UIHostingController` runtime UIKit hierarchy tests for every new native UI surface).

**Organization**: Tasks are grouped by user story (P1 → P2 → P3) so each story is an independently testable increment.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies on incomplete tasks)
- **[Story]**: Maps to user stories in `spec.md` (`US1`–`US5`)

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Verify baseline project generation and guardrails before adding new Mac Catalyst workspace layout files.

- [X] T001 Verify clean baseline by running `python3 apps/ios/scripts/check-ios-guardrails.py` and confirming `apps/ios/project.yml` builds cleanly for Mac Catalyst.

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Core data structures, local persistence store, and `@MainActor` layout controller required by all user stories.

**⚠️ CRITICAL**: Complete Phase 2 before starting User Story phases.

- [X] T002 [P] Create core layout models (`SplitAxis`, `SplitDirection`, `PersistedPaneSelection`, `WorkspacePaneState`, `SplitNode`, `WorkspaceTab`, `WorkspaceLayoutSnapshot`) in `apps/ios/Spiti/WorkspaceLayoutModels.swift`, enforcing all canonical field types and invariants from `data-model.md` (`WorkspacePaneState.id`, `WorkspacePaneState.selection`, `WorkspacePaneState.detailNavPath`, `WorkspacePaneState.agentNavPath`, `WorkspacePaneState.history`, `WorkspacePaneState.historyIndex`, `WorkspacePaneState.pendingAutoFocusPath`, `SplitNode.split` `ratio` clamping `[0.15, 0.85]`, `WorkspaceTab.id`, `WorkspaceTab.root`, `WorkspaceTab.activePaneID`, `WorkspaceLayoutSnapshot.version`, `WorkspaceLayoutSnapshot.activeTabID`, `WorkspaceLayoutSnapshot.tabs`).
- [X] T003 [P] Implement atomic local per-group layout persistence in `apps/ios/Spiti/WorkspaceLayoutStore.swift` (reading/writing `<rootDirectory>/workspace-layout.json` with `.atomic` + `.completeFileProtection` and corrupt/unknown-version fallback, matching `PersonalViewsStore` and `contracts/workspace-layout-and-ui.md`).
- [X] T004 Implement `WorkspaceLayoutController` (`@MainActor`) in `apps/ios/Spiti/WorkspaceLayoutController.swift` managing `tabs`, `activeTabID`, `isSingleTabSinglePane`, recursive split/close/ratio mutations, active-pane tracking, per-pane navigation history, flush-handle registry, and move/delete/Agent-disable reconciliation per `data-model.md`.
- [X] T005 Regenerate `apps/ios/Spiti.xcodeproj/project.pbxproj` via `xcodegen generate --spec apps/ios/project.yml` after adding foundational Swift files and verify `python3 apps/ios/scripts/check-ios-guardrails.py` passes.

**Checkpoint**: Foundation compiles on Mac Catalyst and iOS; core tree, tab, and store types are ready.

---

## Phase 3: User Story 1 - Split Panes Horizontally and Vertically (Priority: P1) 🎯 MVP

**Goal**: Enable Mac users to split panes vertically (`⌘D`) and horizontally (`⇧⌘D`), nest splits recursively, drag dividers with minimum readable dimensions (`280pt × 200pt`), close panes (`⌘W`), and keep 1-tab × 1-pane mode visually identical to today.

**Independent Test**: Split vertically (`⌘D`), split the right pane horizontally (`⇧⌘D`), drag both dividers to resize, close panes (`⌘W`) back to single pane, and verify zero extra chrome in single-pane mode.

### Implementation for User Story 1

- [X] T006 [US1] Implement recursive `WorkspaceSplitTreeView` and `SplitDividerHandleView` (`UIViewRepresentable` hosting a `UIView` with `UIPanGestureRecognizer` and `UIPointerInteraction` resize cursors, paired with native `SwiftUI.Divider()` and minimum `280pt × 200pt` clamping) in `apps/ios/Spiti/WorkspaceSplitTreeView.swift`.
- [X] T007 [US1] Wrap each leaf pane in `WorkspaceSplitTreeView` inside its own `SwiftUI.NavigationStack` (producing real `UINavigationBar` + native `.toolbar` with title/context, Edit/Done, `[...]` `Menu`, and Close Pane `Button`) and subtle `1.5pt` `Color.accentColor` focus border in `apps/ios/Spiti/WorkspaceSplitTreeView.swift`.
- [X] T008 [US1] Integrate `WorkspaceSplitTreeView` into `WorkspaceSplitView` in `apps/ios/Spiti/WorkspaceSplitView.swift` under `#if targetEnvironment(macCatalyst)`, preserving the exact existing single-`NavigationStack` fast path when `controller.isSingleTabSinglePane` is `true` so single-pane Mac, iPad, and iPhone layouts remain unchanged.
- [X] T009 [US1] Wire `Split Vertically` (`⌘D`), `Split Horizontally` (`⇧⌘D`), and `Close Pane` (`⌘W` when `paneCount > 1`) into `WorkspaceCommandActions` and `SpitiCommands` in `apps/ios/Spiti/SpitiCommands.swift` and `apps/ios/Spiti/WorkspaceViews.swift`.

### Tests for User Story 1

- [X] T010 [P] [US1] Add unit tests in `apps/ios/SpitiTests/WorkspaceLayoutTests.swift` covering vertical/horizontal splits, recursive 3+ pane nesting, divider ratio clamping (`[0.15, 0.85]` and `280pt × 200pt` minimum size rejection), and pane close sibling collapse.
- [X] T011 [P] [US1] Add positive `UIHostingController` runtime UIKit hierarchy tests in `apps/ios/SpitiTests/WorkspaceSplitHierarchyTests.swift` asserting: (a) 1-tab × 1-pane mounts with 0 tab-strip `UICollectionView`s and 1 detail `UINavigationBar`; (b) 2-pane and 3-pane mounts contain `>= 2` / `>= 3` live `UINavigationBar` instances; (c) divider handle `UIView` carries both `UIPanGestureRecognizer` and `UIPointerInteraction`.

**Checkpoint**: User Story 1 (MVP) delivers recursive H+V split panes with native dividers, per-pane native `UINavigationBar`s, and zero single-pane regression.

---

## Phase 4: User Story 2 - Navigate and Open Any Workspace Item in the Focused Pane (Priority: P1)

**Goal**: Provide unmistakable active-pane focus, spatial focus switching (`⌥⌘Arrow` and click-to-focus), full item-type support (Home, notes, Saved Views, Search, Agent, drafts) in any pane, per-pane Back/Forward history (`⌘[`/`⌘]`), sidebar highlight sync, and "Open in Split Right / Below / New Tab" context menus.

**Independent Test**: Focus Pane 1 and open Todos, move focus to Pane 2 with `⌥⌘Right` and open a note via sidebar or `⌘O`, step Back (`⌘[`) in Pane 2 without affecting Pane 1, and open a sidebar note via context menu "Open in Split Below".

### Implementation for User Story 2

- [X] T012 [US2] Implement live leaf-frame reporting (`PreferenceKey`) and spatial `focusPane(in: SplitDirection, rects:)` plus click-to-focus in `apps/ios/Spiti/WorkspaceLayoutController.swift` and `apps/ios/Spiti/WorkspaceSplitTreeView.swift`.
- [X] T013 [US2] Route sidebar selection, Quick Open (`⌘O`), New Note (`⌘N`), `⌘1`–`⌘3`, and per-pane Back/Forward (`⌘[`/`⌘]`) to the active pane in `apps/ios/Spiti/WorkspaceViews.swift` and `apps/ios/Spiti/WorkspaceSplitView.swift`, syncing the sidebar highlight whenever `activePaneID` changes.
- [X] T014 [US2] Add `Focus Pane Left / Right / Up / Down` (`⌥⌘Left` / `Right` / `Up` / `Down`) commands to `apps/ios/Spiti/SpitiCommands.swift` and wire them in `apps/ios/Spiti/WorkspaceViews.swift`.
- [X] T015 [P] [US2] Add Mac Catalyst native `UIContextMenuConfiguration` `UIAction` items (`Open in Split Right`, `Open in Split Below`, `Open in New Tab`) for notes, folders, pinned items, and Saved Views in `apps/ios/Spiti/WorkspaceSidebarOutlineView.swift` and wire callbacks through `apps/ios/Spiti/WorkspaceSplitView.swift`.
- [X] T016 [P] [US2] Add Mac Catalyst native SwiftUI `.contextMenu` actions (`Open in Split Right`, `Open in Split Below`, `Open in New Tab`) on in-note links in `apps/ios/Spiti/WorkspaceViews.swift`.

### Tests for User Story 2

- [X] T017 [P] [US2] Add unit tests in `apps/ios/SpitiTests/WorkspaceLayoutTests.swift` verifying spatial focus navigation across 2-pane and 3-pane L-shaped layouts, independent per-pane Back/Forward history, sidebar selection sync on focus change, and context-menu/command dispatch routing.

**Checkpoint**: User Stories 1 and 2 work together smoothly for multi-item desktop workflows.

---

## Phase 5: User Story 3 - Live-Synced Editing Across Panes (Priority: P2)

**Goal**: Ensure editing in one pane keeps sibling views and duplicate same-note panes live-synced without losing keystrokes or jumping cursors, while scoping collaborator presence to the focused pane only.

**Independent Test**: Open the same note in two side-by-side panes, edit prose and toggle a checklist item in the focused pane, confirm live reflection in the second pane without cursor jump in the focused pane, and verify lock/unlock updates both panes immediately.

### Implementation for User Story 3

- [X] T018 [US3] Register each pane's `EditorFlushHandle` with `WorkspaceLayoutController` in `apps/ios/Spiti/WorkspaceViews.swift` so focus switches (`focusPane`), pane closes, tab switches, and group switches immediately flush pending debounced edits before another pane can mutate the same note.
- [X] T019 [US3] Verify and harden `SegmentedNoteEditor`'s `bodyText` live-reload boundary in `apps/ios/Spiti/SegmentedNoteEditor.swift` so same-note edits from another pane refresh via `loadFromBody` (preserving block IDs and scroll position) while the active editing pane preserves its cursor and selection.
- [X] T020 [US3] Scope `WorkspaceStore` / `WorkspaceSyncCoordinator` active-note visibility and collaborator presence reporting to the **focused pane only** in `apps/ios/Spiti/WorkspaceViews.swift` (ensuring unfocused panes still render live updates without broadcasting competing presence).

### Tests for User Story 3

- [X] T021 [P] [US3] Add same-note multi-pane live-sync, flush-on-focus-change, lock-state propagation, and active-pane-only presence unit tests in `apps/ios/SpitiTests/WorkspaceLayoutTests.swift`.

**Checkpoint**: Simultaneous editing across panes (including same note in two panes) is reliable and non-destructive.

---

## Phase 6: User Story 4 - Workspace Tabs with Independent Pane Layouts (Priority: P2)

**Goal**: Add Mac workspace tabs (`⌘T`, `⇧⌘[`/`⇧⌘]`, `⌘W` close pane → close tab → close window) where each tab maintains its own split-pane tree, hidden completely when only 1 tab is open.

**Independent Test**: Press `⌘T`, split tab 2 into two panes, switch between tab 1 and tab 2 via `⇧⌘[` / `⇧⌘]` and clicking the tab strip, verify independent layouts are preserved, and close panes/tabs with `⌘W` until the tab strip disappears.

### Implementation for User Story 4

- [X] T022 [US4] Implement `WorkspaceTabStripView` (`UIViewRepresentable` hosting a horizontal `UICollectionView` with `UICollectionViewCompositionalLayout`, `UICollectionViewCell` using `UIListContentConfiguration` + `UIBackgroundConfiguration`, native `UIButton` (`UIButton.Configuration.plain()`) close button, and `UIContextMenuConfiguration` with `Close Tab` / `Close Other Tabs`) plus trailing native SwiftUI `Button` (`plus`, `.buttonStyle(.borderless)`) in `apps/ios/Spiti/WorkspaceSplitTreeView.swift`.
- [X] T023 [US4] Mount `WorkspaceTabStripView` inside `.safeAreaBar(edge: .top)` in `apps/ios/Spiti/WorkspaceSplitView.swift` (only when `controller.tabs.count > 1` on Mac Catalyst), keeping the tab strip completely hidden for single-tab workspaces.
- [X] T024 [US4] Add `New Tab` (`⌘T`), `Previous Tab` (`⇧⌘[`), `Next Tab` (`⇧⌘]`), and updated `Close Pane / Close Tab` (`⌘W` deferring to window close at 1 tab × 1 pane) commands in `apps/ios/Spiti/SpitiCommands.swift` and `apps/ios/Spiti/WorkspaceViews.swift`.

### Tests for User Story 4

- [X] T025 [P] [US4] Add tab creation, independent per-tab pane tree switching, cycling, `⌘W` pane-then-tab-then-window semantics, and `Close Other Tabs` unit tests in `apps/ios/SpitiTests/WorkspaceLayoutTests.swift`.
- [X] T026 [P] [US4] Add positive `UIHostingController` runtime UIKit hierarchy test in `apps/ios/SpitiTests/WorkspaceSplitHierarchyTests.swift` mounting a 2-tab `WorkspaceTabStripView` and asserting a live `UICollectionView` exists with `numberOfItems(inSection: 0) == 2` and native `UIButton` close controls.

**Checkpoint**: Full iTerm2-style tabs + nested H/V split panes work seamlessly on Mac Catalyst.

---

## Phase 7: User Story 5 - Persist Tabs and Pane Layouts Per Household Group (Priority: P3)

**Goal**: Persist each household group's tabs, split trees, divider proportions, and active tab/pane locally across app launches and group switches, with resilient recovery for moved, renamed, or deleted items.

**Independent Test**: Arrange 2 tabs and a 3-pane split layout in Group A, relaunch (and switch to Group B and back), verify exact restoration; rename/delete an open note in a background tab and verify automatic remap or clean fallback to Home.

### Implementation for User Story 5

- [X] T027 [US5] Wire `WorkspaceLayoutStore` into `WorkspaceLayoutController` in `apps/ios/Spiti/WorkspaceLayoutController.swift` and `apps/ios/Spiti/WorkspaceViews.swift` to load per-group `<rootDirectory>/workspace-layout.json` on startup/group switch, save structural changes immediately, debounce divider-drag saves (`250ms`), and flush before group switch or scene backgrounding.
- [X] T028 [US5] Implement `sanitizeAgainstStore(_:agentEnabled:)` on restore and wire live `remapMovedPaths`, `handleDeletedNotes`, `handleDeletedSavedView`, and `handleAgentDisabled` across all tabs in `apps/ios/Spiti/WorkspaceSplitView.swift` and `apps/ios/Spiti/WorkspaceViews.swift`.

### Tests for User Story 5

- [X] T029 [P] [US5] Add persistence round-trip, per-group isolation, corrupt/unknown-version JSON recovery, deleted-item restore fallback, and live move/rename/delete/Agent-disable reconciliation tests in `apps/ios/SpitiTests/WorkspaceLayoutTests.swift`.

**Checkpoint**: All 5 user stories are complete, persistent, and resilient.

---

## Phase 8: Polish & Cross-Cutting Concerns

**Purpose**: Documentation, project file sync, guardrails, and full verification.

- [X] T030 [P] Document the Mac Catalyst split-pane and workspace-tab pattern (including single-pane zero-chrome rule and keyboard shortcuts) in `apps/ios/DESIGN.md`.
- [X] T031 Run `xcodegen generate --spec apps/ios/project.yml` and `python3 apps/ios/scripts/check-ios-guardrails.py` to verify all project files and guardrails pass cleanly.
- [X] T032 Run `xcodebuild test -project apps/ios/Spiti.xcodeproj -scheme Spiti -destination 'platform=macOS,variant=Mac Catalyst'` (full `SpitiTests` including `WorkspaceLayoutTests` and `WorkspaceSplitHierarchyTests`) and execute the interactive Mac validation scenarios in `specs/041-split-panes-and-tabs/quickstart.md`.

---

## Dependencies & Execution Order

### Phase Dependencies

- **Phase 1 (Setup)**: Starts immediately.
- **Phase 2 (Foundational)**: Depends on Phase 1; blocks all user story phases.
- **Phase 3 (US1, P1)** and **Phase 4 (US2, P1)**: Depend on Phase 2; US2 builds on US1's `WorkspaceSplitTreeView` and `WorkspaceSplitView` integration.
- **Phase 5 (US3, P2)** and **Phase 6 (US4, P2)**: Depend on US1/US2; can proceed in parallel with each other if desired (US3 touches editor/presence flush hooks; US4 touches tab strip + tab commands).
- **Phase 7 (US5, P3)**: Depends on US4 (persists both tabs and split trees).
- **Phase 8 (Polish)**: Depends on all desired user stories.

### Parallel Opportunities

- Phase 2: `T002` (`WorkspaceLayoutModels.swift`) and `T003` (`WorkspaceLayoutStore.swift`) can run in parallel.
- Phase 3: `T010` (`WorkspaceLayoutTests.swift`) and `T011` (`WorkspaceSplitHierarchyTests.swift`) can run in parallel.
- Phase 4: `T015` (`WorkspaceSidebarOutlineView.swift`) and `T016` (`WorkspaceViews.swift` link menus) can run in parallel.
- Phase 6: `T025` (`WorkspaceLayoutTests.swift`) and `T026` (`WorkspaceSplitHierarchyTests.swift`) can run in parallel.

---

## Implementation Strategy

### MVP First (User Stories 1 & 2)

1. Complete Phase 1 + Phase 2 (models, store, controller, xcodegen).
2. Complete Phase 3 (US1: recursive H+V splits, draggable dividers, native per-pane `UINavigationBar`s, zero single-pane regression).
3. Complete Phase 4 (US2: active focus, `⌥⌘Arrow`, all workspace item types, sidebar/link context menus).
4. Validate MVP on Mac Catalyst before layering US3 (live same-note sync), US4 (tabs), and US5 (persistence).
