# Tasks: Live Multi-Root Workspace Layouts

**Input**: Design documents from `/Users/pablofernandez/Work/household/specs/058-workspace-layouts/`
**Prerequisites**: `plan.md` (required), `spec.md` (required), `research.md`, `data-model.md`, `contracts/layouts-contract.md`, `quickstart.md`

**Organization**: Tasks are grouped by user story to enable independent implementation and testing of each story. All constrained entity fields cite `data-model.md` explicitly (`Entity.field`).

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (`[US1]`, `[US2]`, `[US3]`, `[US4]`)
- Exact repository file paths are included in every task description.

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Prepare target source membership and test targets before foundational work.

- [X] T001 Register new Swift source files (`LayoutEditorSheet.swift`, `OutOfScopeBannerView.swift`) and test files (`WorkspaceLayoutTests.swift`, `LayoutNativeUIHierarchyTests.swift`) in `apps/ios/project.yml` and regenerate the Xcode project with `xcodegen generate --spec apps/ios/project.yml`

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Single-owner Rust CRDT `layouts_by_person` schema, Android caller migration, core Swift layout models, and multi-layout local persistence.

**⚠️ CRITICAL**: No user story work can begin until this phase is complete.

- [X] T002 Add `WorkspaceLayoutRecord` and `LocalNotes::{person_layouts, upsert_person_layout, delete_person_layout, set_layout_note_pinned}` as a mergeable `LoroMap` object under `layouts_by_person[personKey]` in `crates/notes-peer/src/ffi.rs` enforcing `WorkspaceLayoutDefinition.id`, `WorkspaceLayoutDefinition.order`, `WorkspaceLayoutDefinition.name`, `WorkspaceLayoutDefinition.icon`, `WorkspaceLayoutDefinition.rootPaths` (via `SettingsPath::from_scope_path`), and `WorkspaceLayoutDefinition.pinnedPaths` (via `WorkspacePath::parse_normalized`) per `data-model.md`, upgrading prior `pinned_by_person[personKey]` pins into `default`, and removing `LocalNotes::set_note_pinned`
- [X] T003 Reconcile `layouts_by_person` (`root_paths` directory scopes and `.md` `pinned_paths`) in `SETTINGS_ROOM` inside `move_note_tree` and `delete_notes_with_assets` in `crates/notes-peer/src/workspace_ops.rs`
- [X] T004 [P] Add Rust CRDT merge, directory-scope normalization, `pinned_by_person` upgrade, and move/delete reconciliation tests in `crates/notes-peer/tests/settings.rs` and verify with `tools/bazelw test //crates/notes-peer/...`
- [X] T005 Regenerate Swift UniFFI bindings via `apps/ios/scripts/build-notes-peer.sh` and Kotlin bindings on M1 via `apps/android/scripts/build-notes-peer.sh`
- [X] T006 [P] Migrate Android's three `setNotePinned` call sites and default pin reads to `LocalNotes.personLayouts()` / `setLayoutNotePinned("default", ...)` in `apps/android/app/src/main/kotlin/io/f7z/spiti/state/WorkspaceStore.kt` and remove raw `pinned_by_person` JSON parsing from `apps/android/core-domain/src/main/kotlin/io/f7z/spiti/domain/views/LayeredSettings.kt`
- [X] T007 [P] Remove raw `pinnedPathsByPerson` JSON parsing/writing from `apps/ios/Spiti/LayeredSettings.swift` so Rust `LocalNotes` is the single owner of per-person layouts and pins
- [X] T008 [P] Implement `WorkspaceLayoutID` (`WorkspaceLayoutID.rawValue` per `data-model.md`), `WorkspaceLayoutDefinition` (`WorkspaceLayoutDefinition.id`, `WorkspaceLayoutDefinition.order`, `WorkspaceLayoutDefinition.name`, `WorkspaceLayoutDefinition.icon`, `WorkspaceLayoutDefinition.rootPaths`, `WorkspaceLayoutDefinition.pinnedPaths` per `data-model.md`), `WorkspaceLayoutScope` (`WorkspaceLayoutScope.layoutID`, `WorkspaceLayoutScope.rootPaths` per `data-model.md`), `ActiveLayoutRegistry` (`ActiveLayoutRegistry.lastActiveLayoutID` per `data-model.md`), and v2 `WorkspaceLayoutSnapshot` (`WorkspaceLayoutSnapshot.version`, `WorkspaceLayoutSnapshot.activeTabID`, `WorkspaceLayoutSnapshot.tabs`, `WorkspaceLayoutSnapshot.expandedNodeIDs` per `data-model.md` with custom `Decodable` accepting versions `1...2`) in `apps/ios/Spiti/WorkspaceLayoutModels.swift`
- [X] T009 Generalize `WorkspaceLayoutStore` to `<rootDirectory>/workspace-layouts/<layoutID>.json` and `<rootDirectory>/workspace-layouts/active.json` (using `ActiveLayoutRegistry.lastActiveLayoutID` and `WorkspaceLayoutSnapshot.version` per `data-model.md`), atomically moving any existing `workspace-layout.json` to `default.json` on first load, and adding all-snapshot `remapMovedPaths` / `handleDeletedNotes` in `apps/ios/Spiti/WorkspaceLayoutStore.swift`
- [X] T010 Update `WorkspaceStore` to load and publish group-level `[WorkspaceLayoutDefinition]` from `LocalNotes.personLayouts()` and expose parameterized `pinnedPaths(for:)`, `pinnedEntries(for:)`, `isPinned(path:in:)`, `setPinned(_:path:in:)`, `upsertLayout(_:)`, and `deleteLayout(id:)` (with zero `activeLayoutID` state on `WorkspaceStore`) in `apps/ios/Spiti/WorkspaceStore.swift`

**Checkpoint**: Foundation ready — Rust CRDT schema, Android default-pin callers, Swift models, multi-layout local persistence, and group-level `WorkspaceStore` APIs are in place.

---

## Phase 3: User Story 1 - Live Named Layouts with Zero-Chrome Default (Priority: P1) 🎯 MVP

**Goal**: Enable creating, duplicating from Default, switching, auto-persisting, restoring on restart, and deleting live named layouts with zero extra chrome when only `Default` exists, safe pane detach on switch, and clean pane/session reap on delete.

**Independent Test**: Create `"Mosaico"`, open tabs/splits/web or plugin panes, switch to `"Default"`, confirm Default's tabs are intact and Mosaico's panes did not fire `onPanesClosed`, switch back to `"Mosaico"` and relaunch to confirm restoration, then delete `"Mosaico"` and confirm `onPanesClosed` fires with its leaf pane IDs.

### Tests for User Story 1

- [X] T011 [P] [US1] Add unit tests for `WorkspaceLayoutStore` v1→v2 decoding, atomic `workspace-layout.json` upgrade, all-snapshot move/delete reconciliation, `WorkspaceLayoutController.switchLayout(to:)` (no `onPanesClosed`), `deleteLayout(id:)` (reaps active and inactive on-disk leaf IDs), and multi-window isolation in `apps/ios/SpitiTests/WorkspaceLayoutTests.swift`

### Implementation for User Story 1

- [X] T012 [P] [US1] Add optional `notifyPanesClosed(_ paneIDs: [UUID])` fan-out on `apps/ios/Spiti/Plugins/SpitiPluginHost.swift` so plugin panes (such as Mac terminal panes) receive reap notifications only on close/delete
- [X] T013 [US1] Upgrade `WorkspaceLayoutController` to own per-window `activeLayoutID` and `expandedNodeIDs` (`WorkspaceLayoutSnapshot.expandedNodeIDs` per `data-model.md`), add `switchLayout(to:)` (flush editors, persist outgoing snapshot, load incoming snapshot without invoking `onPanesClosed`), and add `deleteLayout(id:)` (collect active or on-disk leaf pane IDs, delete snapshot file, invoke `onPanesClosed`, fall back to `.default`) in `apps/ios/Spiti/WorkspaceLayoutController.swift`
- [X] T014 [US1] Track per-window `activeLayoutByWindow` and `windowSceneID` in `WorkspacePool.registerWindow(_:location:windowSceneID:)` and implement `focusWindow(_:)` via `UIApplication.shared.requestSceneSessionActivation(...)` when another main window on the same group already owns the target layout in `apps/ios/Spiti/WorkspacePool.swift`
- [X] T015 [US1] Build native `LayoutEditorSheet` (`SwiftUI.NavigationStack` + `SwiftUI.Form` `.formStyle(.grouped)`, `TextField` for `WorkspaceLayoutDefinition.name`, `TextField` + `Picker` for `WorkspaceLayoutDefinition.icon`, `Section` + `ForEach` `.onMove`/`.onDelete` for `WorkspaceLayoutDefinition.rootPaths` per `data-model.md`, `.toolbar` Cancel/Save, and `.confirmationDialog` for Delete) in `apps/ios/Spiti/LayoutEditorSheet.swift`
- [X] T016 [US1] Wire per-window `WorkspaceLayoutController` multi-layout initialization, `onPanesClosed` → `WorkspaceWebViewPool.evict(paneIDs:)` + `store.pluginHost.notifyPanesClosed(_:)`, and `active.json` restore-on-relaunch in `apps/ios/Spiti/WorkspaceViews.swift` and `apps/ios/Spiti/SpitiApp.swift`
- [X] T017 [US1] Sync `WorkspaceSplitView` `sidebarSelection` and `expandedNodeIDs` binding with `WorkspaceLayoutController.switchLayout(to:)` without echoing `navigateActivePane` or triggering passive auto-hoist, and present `LayoutEditorSheet` via `.sheet` in `apps/ios/Spiti/WorkspaceSplitView.swift`
- [X] T018 [P] [US1] Add positive runtime UIKit hierarchy test `testLayoutEditorSheetMountsNativeGroupedFormAndTextFields` (asserting live `UICollectionView` and `UITextField` in `UIHostingController`) in `apps/ios/SpitiTests/LayoutNativeUIHierarchyTests.swift`

**Checkpoint**: User Story 1 (MVP) is complete and independently testable — live Mac layouts create, switch, auto-persist, restore on restart, detach safely, and delete cleanly with zero chrome in single-layout mode.

---

## Phase 4: User Story 2 - Unified Switcher Dropdown & First-Class Layout Commands (Priority: P1)

**Goal**: Surface layouts in the existing sidebar header switcher (native `SwiftUI.Menu`, rendering the active custom layout's name directly like `Mosaico ▾`), and register every layout as a first-class Command keyed by stable `WorkspaceLayoutID` so custom hotkeys can be bound in Settings → Hotkeys and survive renames.

**Independent Test**: Create `"Mosaico"`, confirm the sidebar header shows `Mosaico ▾` directly and the native menu lists Layouts alongside Groups, assign a custom hotkey to `Layout: Switch to Mosaico` in Settings → Hotkeys, rename `"Mosaico"` to `"Fabric"`, confirm `Shortcuts` menu updates and the hotkey switches to `"Fabric"`.

### Tests for User Story 2

- [X] T019 [P] [US2] Add `KeymapStore` tests covering dynamic `CommandID.switchLayout(id:)` registration, `updateTitle(_:for:)` across layout renames, and `pruneOverride(for:)` on layout deletion in `apps/ios/SpitiTests/WorkspaceLayoutTests.swift`
- [X] T020 [P] [US2] Add positive runtime UIKit hierarchy test `testSwitcherMountsNativeMenuButtonAndDirectLayoutTitle` (asserting live `UIButton` with `showsMenuAsPrimaryAction == true` / non-nil `UIMenu` rendering `"Mosaico"` directly) in `apps/ios/SpitiTests/LayoutNativeUIHierarchyTests.swift`

### Implementation for User Story 2

- [X] T021 [P] [US2] Add `CommandID.layoutNew`, `CommandID.layoutEditCurrent`, `CommandID.layoutDeleteCurrent`, `CommandID.switchLayout(id:)`, and `CommandID.layoutID(forSwitchCommand:)` (using `WorkspaceLayoutID.rawValue` per `data-model.md`) in `apps/ios/Spiti/CommandTarget.swift`
- [X] T022 [US2] Register static layout commands and add `pruneOverride(for:)` + `updateTitle(_:for:)` (and live title resolution for `CommandMenu("Shortcuts")`) in `apps/ios/Spiti/KeymapStore.swift` and `apps/ios/Spiti/SpitiCommands.swift`
- [X] T023 [US2] Add a dynamic `Section("Layouts")` enumerating all active-group layout switch commands (both bound and unbound) in `apps/ios/Spiti/HotkeysSettingsView.swift`
- [X] T024 [US2] Expose static and dynamic per-layout commands in `LauncherModel` and route execution to `switchLayout(to:)`, `LayoutEditorSheet`, and delete confirmation in `apps/ios/Spiti/LauncherModel.swift` and `apps/ios/Spiti/WorkspaceViews.swift`
- [X] T025 [US2] Replace the hand-rolled `WindowDropdownAnchor` / `SidebarGroupSwitcherDropdownCard` mimic in `SidebarGroupSwitcherView` with real native `SwiftUI.Menu` (`SwiftUI.Section("Layouts")` hidden when `layouts.count <= 1`, `SwiftUI.Section("Groups")`, and direct active custom layout icon + title in the header label) in `apps/ios/Spiti/SidebarGroupSwitcherView.swift`

**Checkpoint**: User Story 2 is complete and independently testable — native menu switcher, direct active layout header, Command Palette, and rename-resilient Hotkeys Settings all work end-to-end.

---

## Phase 5: User Story 3 - Multi-Root Sidebar Trees, Scoped Pins & Cross-Device Scope Sync (Priority: P2)

**Goal**: Project ordered multi-root subtrees in the sidebar (disabling passive single-folder auto-hoist inside custom layouts), scope pin mutations to the active layout, provide folder context-menu root editing and an all-roots-deleted empty state, and bring synced layout switching to iPhone and iPad drawers.

**Independent Test**: Configure `["/projects/mosaico", "/projects/fava"]` as roots on `"Mosaico"`, pin a note inside `"Mosaico"`, verify Default's `/` tree and pins are untouched, verify `"Mosaico"` renders both roots as top-level expandable rows, verify deleting all roots shows `UIContentUnavailableConfiguration`, and verify `"Mosaico"` scopes the iPhone drawer and iPad sidebar after sync.

### Tests for User Story 3

- [X] T026 [P] [US3] Add unit tests for `WorkspaceLayoutScope.contains(path:in:)`, `suggestedRootToAdd(forOutOfScopePath:in:)`, `WorkspaceSidebarTree.project(tree:rootPaths:hoistState:)`, and layout-scoped pin isolation in `apps/ios/SpitiTests/WorkspaceLayoutTests.swift`
- [X] T027 [P] [US3] Add positive runtime UIKit hierarchy tests `testMultiRootSidebarMountsNativeCollectionViewListCells` (asserting live `UICollectionView` + `UICollectionViewListCell` with 2 projected root rows) and `testAllRootsDeletedShowsNativeContentUnavailableConfiguration` (asserting live `contentUnavailableConfiguration != nil` / `UIContentUnavailableView`) in `apps/ios/SpitiTests/LayoutNativeUIHierarchyTests.swift`

### Implementation for User Story 3

- [X] T028 [US3] Implement `WorkspaceSidebarTree.project(tree:rootPaths:hoistState:)` (returning ordered root subtrees when `WorkspaceLayoutScope.rootPaths` per `data-model.md` is non-empty, or applying `WorkspaceSidebarHoistState` for `Default`) in `apps/ios/Spiti/WorkspaceSidebarTree.swift`
- [X] T029 [US3] Update `WorkspaceSidebarOutlineView` to render projected multi-root top-level rows with top-level leaf collapse disabled, enforce `directoriesOnly: true` in `mode == .pathMultiPicker` for the root folder picker, add `"Add to Layout"` `UIMenu` + `"Open in New Layout…"` folder context actions, and configure `UICollectionView.contentUnavailableConfiguration` when all configured roots of a custom layout are missing in `apps/ios/Spiti/WorkspaceSidebarOutlineView.swift`
- [X] T030 [US3] Connect `LayoutEditorSheet`'s `Add Root…` action to `WorkspaceSidebarOutlineView(mode: .pathMultiPicker, directoriesOnly: true)` in `.sheet` in `apps/ios/Spiti/LayoutEditorSheet.swift`
- [X] T031 [US3] Update all `pinnedEntries`, `isPinned`, and `setPinned` call sites (`WorkspaceSplitView.swift`, `WorkspaceSidebarDrawerView.swift`, `WorkspaceViews.swift`, `PathAppearanceSheet.swift`) to pass the window's `activeLayoutID` explicitly
- [X] T032 [US3] Wire synced layout switching, direct active layout title, multi-root tree projection, and scoped pins into iPad `.navigationTitle` + `.toolbarTitleMenu` in `apps/ios/Spiti/WorkspaceSplitView.swift` and iPhone compact drawer in `apps/ios/Spiti/WorkspaceSidebarDrawerView.swift`

**Checkpoint**: User Story 3 is complete and independently testable — multi-root sidebars, scoped pins, empty-roots recovery, and Mac/iPad/iPhone synced layout scopes all work cleanly.

---

## Phase 6: User Story 4 - Out-of-Scope Link Navigation & Layout-Boosted Search (Priority: P2)

**Goal**: Keep the active multi-root sidebar anchored when following links outside the layout's roots, show a quiet per-pane banner (`Add as Root` / `Switch to Default`), and boost in-root matches with a native scope toggle in both `⌘P` (`LauncherView`) and `⌘K` (`SearchView`).

**Independent Test**: Inside `"Mosaico"` (`["/projects/mosaico", "/projects/fava"]`), open `/projects/spiti/README` in one pane of a split view; confirm only that pane displays `OutOfScopeBannerView` below the tab strip while the sidebar stays on Mosaico + Fava, test both banner actions, and verify `⌘P` and `⌘K` boost in-root results and toggle `In Mosaico` / `All Personal`.

### Tests for User Story 4

- [X] T033 [P] [US4] Add unit tests for `LauncherModel` (`⌘P`) and `SearchView` (`⌘K`) `WorkspaceLayoutScope` in-root ranking boost and strict scope filtering in `apps/ios/SpitiTests/WorkspaceLayoutTests.swift`
- [X] T034 [P] [US4] Add positive runtime UIKit hierarchy tests `testOutOfScopeBannerMountsNativeButtons` (asserting live `UIButton` controls in `UIHostingController`) and `testSearchScopeToggleMountsNativeSegmentedOrMenuControl` (asserting live `UISegmentedControl` or `UIButton` with `UIMenu`) in `apps/ios/SpitiTests/LayoutNativeUIHierarchyTests.swift`

### Implementation for User Story 4

- [X] T035 [P] [US4] Create native `OutOfScopeBannerView` (standard `.bordered` / `.borderless` `SwiftUI.Button` controls for `Add <folder> as Root` and `Switch to Default` + `Divider()` on `Color(.secondarySystemBackground)`) in `apps/ios/Spiti/OutOfScopeBannerView.swift`
- [X] T036 [US4] Mount `OutOfScopeBannerView` per pane via `.safeAreaInset(edge: .top)` inside each leaf and single-pane detail container in `apps/ios/Spiti/WorkspaceSplitView.swift` when `!activeLayoutScope.isFullVault` and that pane's note path is outside `activeLayoutScope`
- [X] T037 [US4] Add `WorkspaceLayoutScope` in-root search boost and native `SwiftUI.Picker` (`.pickerStyle(.segmented)` or `Menu` + `Picker`) scope toggle (`In <Layout>` / `All <Group>`) to `apps/ios/Spiti/LauncherModel.swift` and `apps/ios/Spiti/LauncherView.swift` (`⌘P`)
- [X] T038 [US4] Add `WorkspaceLayoutScope` in-root search boost and matching native `SwiftUI.Picker` scope toggle to `apps/ios/Spiti/SearchView.swift` (`⌘K`)

**Checkpoint**: User Story 4 is complete and independently testable — cross-project link navigation and search work smoothly without breaking layout focus.

---

## Phase 7: Polish & Cross-Cutting Verification

**Purpose**: Static guardrails, full Rust/iOS/Android test verification, and live disposable-workspace review.

- [X] T039 Run host Rust verification (`tools/bazelw test //...` and `tools/bazelw build --config=fmt-check //...`)
- [X] T040 [P] Run iOS and Android static guardrails (`python3 apps/ios/scripts/check-ios-guardrails.py` including Rule 19 `no-new-legacy-compat`, and `python3 apps/android/scripts/check-android-guardrails.py`)
- [X] T041 Run targeted and regression Xcode test suites via `tools/xcode-verify` (`WorkspaceLayoutTests`, `LayoutNativeUIHierarchyTests`, `KeymapStoreTests`, `WorkspaceStoreTests`)
- [ ] T042 Run Android JVM tests on M1 to verify migrated `WorkspaceStore.kt` default-pin calls and rebuilt Kotlin bindings
- [X] T043 Update `apps/ios/DESIGN.md` with the finalized Workspace Layouts pattern and verify disposable-workspace Mac Catalyst + iPhone Simulator flows per `specs/058-workspace-layouts/quickstart.md`

---

## Dependencies & Execution Order

### Phase Dependencies

- **Phase 1 (Setup)**: No dependencies — start immediately.
- **Phase 2 (Foundational)**: Depends on Phase 1 — **BLOCKS all user stories** (`US1`, `US2`, `US3`, `US4`).
- **Phase 3 (`US1` - P1 MVP)**: Depends on Phase 2.
- **Phase 4 (`US2` - P1)**: Depends on Phase 2 and `US1` controller/sheet (`T013`, `T015`).
- **Phase 5 (`US3` - P2)**: Depends on Phase 2 and `US1` per-window `activeLayoutID` (`T013`, `T017`). Can run in parallel with `US2` once `T013` lands.
- **Phase 6 (`US4` - P2)**: Depends on Phase 2 (`WorkspaceLayoutScope`) and `US3` (`T028`, `T031`).
- **Phase 7 (Polish)**: Depends on all desired stories being complete.

### Parallel Opportunities

- **Foundational (Phase 2)**: `T004`, `T006`, `T007`, and `T008` can run in parallel once `T002`/`T005` define the UniFFI contract.
- **User Story 1 (Phase 3)**: `T011`, `T012`, and `T018` can run in parallel with core controller/window wiring.
- **User Story 2 (Phase 4)**: `T019`, `T020`, `T021`, and `T025` can run in parallel.
- **User Story 3 (Phase 5)**: `T026` and `T027` can run in parallel with `T028`–`T032`.
- **User Story 4 (Phase 6)**: `T033`, `T034`, and `T035` can run in parallel, and `T037` (`LauncherView`) + `T038` (`SearchView`) touch separate files.

---

## Implementation Strategy

### MVP First (Slice 1 = Phase 1 + Phase 2 + US1 + US2)
1. Complete Phase 1 (Setup) and Phase 2 (Foundational Rust CRDT + Android pin migration + Swift models/store).
2. Complete Phase 3 (`US1`: live Mac layouts, zero-chrome Default, `switchLayout` detach, `deleteLayout` reap, `LayoutEditorSheet`).
3. Complete Phase 4 (`US2`: native `SwiftUI.Menu` switcher with direct active layout header + first-class bindable Layout Commands in `KeymapStore` & `HotkeysSettingsView`).
4. Validate Slice 1 with Rust tests, Swift unit + runtime hierarchy tests, and guardrails.

### Incremental Delivery (Slice 2 = US3 + US4 + Polish)
5. Complete Phase 5 (`US3`: multi-root sidebar projection, scoped pins, `UIContentUnavailableConfiguration`, iPhone drawer + iPad `.toolbarTitleMenu` parity).
6. Complete Phase 6 (`US4`: per-pane `OutOfScopeBannerView`, `⌘P` and `⌘K` in-root search boost + native scope toggle).
7. Complete Phase 7 (full Rust, Xcode, Android M1 JVM, guardrail, and disposable-workspace simulator verification).
