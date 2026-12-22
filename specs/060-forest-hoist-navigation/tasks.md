# Tasks: Forest & Hoisted Sidebar Navigation

**Input**: Design documents from `/specs/060-forest-hoist-navigation/`
**Prerequisites**: `plan.md`, `spec.md`, `research.md`, `data-model.md`, `contracts/start-page-and-sidebar.md`, `quickstart.md`

## Phase 1: Foundational — Rust Forest Path & `start_page` Boundary

**Purpose**: Retire `/README.md` as a synthetic super-root and establish `crates/notes-peer/src/start_page.rs` as the single owning boundary for `RootSettings.start_page`, shared note-room prioritization, and internal `README.md -> /home` migration.

- [X] T001 Create `crates/notes-peer/src/start_page.rs` implementing `RootSettings.start_page` (`data-model.md` `RootSettings.start_page`) read/write/validation (`DEFAULT_START_PAGE = "/home"`), `resolve_start_page_storage_path`, shared `prioritize_note_rooms` helper, new-group `/home` + `start_page` seeding, and internal idempotent `migrate_root_readme_if_needed` (moving `README.md` -> `home.md` or non-colliding `home-N.md` preserving Loro UUID/history, rewriting relative links, skipping local-directory checkouts), and export it in `crates/notes-peer/src/lib.rs`
- [X] T002 Retire root `README.md -> "/"` mapping in `crates/notes-peer/src/logical_path.rs` (`compute_info`, `storage_path_for_create`, `suggest_hint_for_missing`) and delete `WorkspacePath::is_readme()` in `crates/notes-peer/src/workspace_path.rs` (replacing with crate-internal `is_subfolder_readme()` and aligning `cli_display_path` and `companion_dir`)
- [X] T003 Wire `crates/notes-peer/src/workspace.rs`, `crates/notes-peer/src/group_mobile.rs`, and `crates/notes-peer/src/ffi.rs` to use `start_page.rs` for shared room prioritization, new-group seeding on `create_group`, automatic internal migration on `open`/`open_with_folder`/post-sync, and expose `start_page()`, `set_start_page()`, and `resolved_start_page_path()` on `LocalNotes`
- [X] T004 [P] Update `crates/spiti-host/src/tree_edit.rs` and `crates/spiti-host/src/outline.rs` so `"/"` is treated strictly as the forest namespace (not a creatable/editable note), top-level notes can be moved freely, and literal `"README.md"` branching in `outline.rs` is replaced by `PathResolver`
- [X] T005 Update Rust unit/integration tests (`crates/notes-peer/tests/logical_path.rs`, `crates/notes-peer/tests/settings.rs`, `crates/notes-peer/src/start_page.rs` unit tests, `crates/notes-peer/src/group_mobile.rs`, `apps/backend/tests/`) and verify with `tools/bazelw test //...` and `tools/bazelw build --config=fmt-check //...`

**Checkpoint**: Rust forest model, `start_page`, and internal `README.md -> /home` migration pass all Bazel tests and format checks.

---

## Phase 2: User Story 1 — Forest Model & Designated Start Page on iOS/Mac (Priority: P1)

**Goal**: Eliminate `/README.md` and `.home` dual paths in Swift so all top-level pages (including `/home` and custom `start_page`) are uniform peer `.note(path:)` targets backed by `LocalNotes` FFI.

**Independent Test**: `WorkspaceStoreTests` verifies `startPageLogicalPath`, `resolvedStartPageStoragePath` (configured, default `/home`, and missing-page fallback), and `setStartPage(_:)`.

- [X] T006 Regenerate Swift UniFFI bindings (`apps/ios/scripts/build-notes-peer.sh` or UniFFI bindgen as needed for `LocalNotes.startPage`, `setStartPage`, `resolvedStartPagePath`) so `NotesPeer` Swift module exposes the new FFI methods
- [X] T007 [US1] Retire `WorkspacePath.rootStoragePath`, `WorkspacePath.isReadme(_:)`, and synthetic root-document `WorkspacePath.isRoot` checks in `apps/ios/Spiti/WorkspacePath.swift`, delegating subfolder-readme checks solely to `LogicalPathCatalog`
- [X] T008 [US1] Add `startPageLogicalPath`, `resolvedStartPageStoragePath`, and `setStartPage(_:)` to `apps/ios/Spiti/WorkspaceStore.swift` (reading/writing solely through `LocalNotes` FFI, removing `WorkspacePath.isRoot` archive/delete/pin exemptions)
- [X] T009 [P] [US1] Remove `.home` from `WorkspaceSidebarSelection` and remove all `WorkspacePath.isRoot(path) ? .home : .note(path:)` dual-path branches across `apps/ios/Spiti/WorkspaceSplitView.swift`, `apps/ios/Spiti/WorkspaceSidebarDrawerView.swift`, `apps/ios/Spiti/WorkspaceViews.swift`, `apps/ios/Spiti/WorkspaceNavigator.swift`, `apps/ios/Spiti/WorkspaceLayoutModels.swift`, `apps/ios/Spiti/WorkspaceLayoutController.swift`, `apps/ios/Spiti/WorkspaceScope.swift`, `apps/ios/Spiti/WorkspaceIndex.swift`, `apps/ios/Spiti/SegmentedNoteEditor.swift`, `apps/ios/Spiti/PathShell.swift`, `apps/ios/Spiti/KanbanCardView.swift`, and `apps/ios/Spiti/SpitiReviewFixtures.swift`
- [X] T010 [P] [US1] Add/update `start_page` resolution, fallback, and migration tests in `apps/ios/SpitiTests/WorkspaceStoreTests.swift`

**Checkpoint**: App compiles with zero `.home` / `README.md` dual paths and opens groups on their resolved `start_page`.

---

## Phase 3: User Story 2 — Flat Top-Level Sidebar at Rest (Priority: P1)

**Goal**: Keep `Pinned` + `Notes` sections and render strictly depth-1 top-level pages in `Notes` when unhoisted (no subtrees, no disclosure triangles, unread descendant badges preserved).

**Independent Test**: `LayoutNativeUIHierarchyTests.testUnhoistedSidebarRendersFlatDepthOneNotesWithoutDisclosureCarets` verifies `UICollectionView` + `UICollectionViewListCell` render only depth-1 rows with zero disclosure carets.

- [X] T011 [US2] Update `apps/ios/Spiti/WorkspaceSidebarOutlineView.swift` to remove the synthetic `.home` row (preserving `.search` untouched per sibling scope fence), append only depth-1 top-level nodes in `applyNotesSectionSnapshot()` when unhoisted in default forest mode, suppress disclosure carets on flat top-level cells, and pass `expandedNodeIDs: []` for flat-mode unseen descendant indicators
- [X] T012 [P] [US2] Add `testUnhoistedSidebarRendersFlatDepthOneNotesWithoutDisclosureCarets` in `apps/ios/SpitiTests/LayoutNativeUIHierarchyTests.swift`

**Checkpoint**: Unhoisted sidebar renders a clean flat depth-1 forest list under `Notes` with `Pinned` above.

---

## Phase 4: User Story 3 — Auto-Hoisted Subtree with Group Breadcrumb Header (Priority: P1)

**Goal**: Entering any top-level container (or jumping to any descendant via Search/wikilink/Pinned) auto-hoists `Notes` to `<Group Name> > <Container>` with `Pinned` visible above, rendering the container's children at depth 0 as an expandable tree; tapping `<Group Name>` de-hoists back to the flat forest and tapping `<Container>` opens the container page.

**Independent Test**: `WorkspaceSidebarTreeTests` covers all hoist/de-hoist/re-hoist/edge-case transitions, and `LayoutNativeUIHierarchyTests.testHoistedSidebarRendersNativeBreadcrumbHeaderAndChildTree` verifies the live UIKit supplementary `UICollectionViewListCell` + `UIButton` breadcrumb header and depth-0 expandable child tree.

- [X] T013 [US3] Replace `longestPrefixPinnedContainer` with `topLevelHoistContainer(forNotePath:in:)` in `apps/ios/Spiti/WorkspaceSidebarTree.swift`, update `HoistContext` (`data-model.md` `HoistContext.rootNode`, `HoistContext.groupTitle`, `HoistContext.children`, `HoistContext.childDirectory`) and `WorkspaceSidebarHoistState` (`data-model.md` `WorkspaceSidebarHoistState.hoistRootPath`, `WorkspaceSidebarHoistState.suppressedAutoHoistRootLower`) for universal top-level container auto-hoist, leaf de-hoist, manual `<Group Name>` breadcrumb de-hoist suppression, and move/delete reconciliation
- [X] T014 [US3] Update `SidebarBreadcrumbHeaderContentView` and `WorkspaceSidebarOutlineView` in `apps/ios/Spiti/WorkspaceSidebarOutlineView.swift` to accept `groupTitle: String` and render native `UIButton` (`sidebar-hoist-breadcrumb-root`, `<Group Name>`) + `UIImageView` (`chevron.right`) + native `UIButton` (`sidebar-hoist-root-<notePath>`, icon + `<Container Title>`) inside the `.notes` `UICollectionViewListCell` header, and wire `groupTitle` from `apps/ios/Spiti/WorkspaceSplitView.swift` and `apps/ios/Spiti/WorkspaceSidebarDrawerView.swift`
- [X] T015 [P] [US3] Update `apps/ios/SpitiTests/WorkspaceSidebarTreeTests.swift` for forest auto-hoist, cross-container re-hoist, leaf de-hoist, manual `<Group Name>` de-hoist suppression, rename/move, and last-child deletion
- [X] T016 [P] [US3] Add `testHoistedSidebarRendersNativeBreadcrumbHeaderAndChildTree` in `apps/ios/SpitiTests/LayoutNativeUIHierarchyTests.swift` verifying real `UICollectionView`, `UICollectionViewListCell`, native `UIButton` breadcrumb taps, and depth-0 expandable child rows

**Checkpoint**: All three user stories work end-to-end across Rust, CLI, and iOS/Mac Catalyst.

---

## Phase 5: Polish, Guardrails, Audits & Verification

- [X] T017 Update `apps/ios/scripts/check-ios-guardrails.py` if any guardrail description/regex references retired `rootStoragePath`, and run `python3 apps/ios/scripts/check-ios-guardrails.py` (plus `python3 apps/android/scripts/check-android-guardrails.py` if touched)
- [X] T018 Run full verification: `tools/bazelw test //...`, `tools/bazelw build --config=fmt-check //...`, and targeted `tools/xcode-verify test` suites (`WorkspaceSidebarTreeTests`, `LayoutNativeUIHierarchyTests`, `WorkspaceStoreTests`, and any other affected `SpitiTests`)
- [X] T019 Run mandatory `after_implement` independent zero-context audits (`speckit-architecture-audit-review` and `speckit-native-ui-audit-review`), fix any findings, re-verify, and commit on `feat/forest-hoist-navigation`

## Dependencies & Execution Order

- **Phase 1 (Foundational Rust)** blocks Phase 2 (Swift FFI & forest model).
- **Phase 2 (US1)** blocks Phase 3 (US2) and Phase 4 (US3).
- **Phase 3 (US2)** and **Phase 4 (US3)** touch `WorkspaceSidebarOutlineView.swift` sequentially, while their test files can be updated in parallel.
- **Phase 5 (Verification & Audits)** runs after all implementation tasks complete.
