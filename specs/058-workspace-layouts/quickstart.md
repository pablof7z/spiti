# Quickstart Validation: Live Multi-Root Workspace Layouts

**Feature**: `058-workspace-layouts`  
**Date**: 2026-12-21

## Prerequisites

- Host Rust built and tested via `tools/bazelw test //...` and `tools/bazelw build --config=fmt-check //...`.
- Android Kotlin bindings rebuilt on M1 via `apps/android/scripts/build-notes-peer.sh` and Android guardrails clean (`python3 apps/android/scripts/check-android-guardrails.py`).
- iOS static guardrails clean: `python3 apps/ios/scripts/check-ios-guardrails.py` (including Rule 19 `no-new-legacy-compat`).
- Xcode project regenerated via `xcodegen generate --spec apps/ios/project.yml`.

## Validation Scenarios

### 1. Rust `.settings.json` CRDT & Move/Delete Reconciliation (`tools/bazelw test //crates/notes-peer/...`)
- Verify `LocalNotes::person_layouts`, `upsert_person_layout`, `delete_person_layout`, and `set_layout_note_pinned`:
  - `root_paths` accepts directory scopes (`"/projects/mosaico"`, `"/projects/fava"`) via `SettingsPath::from_scope_path` and rejects `"/"` on custom roots.
  - Concurrent Loro edits on two peers (pinning in `Default` on peer A while upserting `Mosaico` on peer B) merge cleanly without LWW clobber.
  - Existing `pinned_by_person[personKey]` upgrades cleanly into `default.pinned_paths` while preserving other household members' entries.
  - `workspace_ops::move_note_tree` and `delete_notes_with_assets` remap directory `root_paths` and `.md` `pinned_paths` across all layouts in `SETTINGS_ROOM`.

### 2. Swift Unit & Runtime UIKit Hierarchy Tests (`tools/xcode-verify`)
- `WorkspaceLayoutStoreTests`:
  - Existing `workspace-layout.json` migrates atomically to `workspace-layouts/default.json` and removes the old file.
  - `load()` reads both v1 (defaulting `expandedNodeIDs` to `[]`) and v2 snapshots cleanly.
  - `remapMovedPaths` and `handleDeletedNotes` reconcile **all** persisted `<id>.json` layout files on disk, not only the active in-memory layout.
- `WorkspaceLayoutControllerTests`:
  - Per-window `activeLayoutID` and `expandedNodeIDs` persist/restore independently across two controllers sharing one `WorkspaceStore`.
  - `switchLayout(to:)` flushes active panes, persists outgoing snapshot + `expandedNodeIDs`, restores incoming snapshot, and does **not** invoke `onPanesClosed`.
  - `deleteLayout(id:)` invokes `onPanesClosed` with all leaf pane IDs (both active and inactive on disk) and deletes its snapshot file.
- `WorkspaceLayoutScopeTests`:
  - Multi-root containment, `WorkspaceSidebarTree.project(tree:rootPaths:hoistState:)`, `LauncherModel` (`⌘P`) and `WorkspaceSearchView` (`⌘K`) in-root boosting.
- `KeymapStoreTests`:
  - Unbound `CommandID.switchLayout(id:)` appears in `HotkeysSettingsView`'s dynamic Layouts section; bound shortcut survives layout rename (`updateTitle`) and is pruned on delete (`pruneOverride`).
- `LayoutNativeUIHierarchyTests` (positive runtime UIKit hierarchy assertions in `UIHostingController`):
  - `testSwitcherMountsNativeMenuButtonAndDirectLayoutTitle`: asserts live `UIButton` with `showsMenuAsPrimaryAction == true` / non-nil `UIMenu` renders `"Mosaico"` directly.
  - `testLayoutEditorSheetMountsNativeGroupedFormAndTextFields`: asserts live `UICollectionView` (grouped `Form`) and `UITextField` (name + icon) exist.
  - `testMultiRootSidebarMountsNativeCollectionViewListCells`: asserts live `UICollectionView` + `UICollectionViewListCell` render 2 projected top-level root rows.
  - `testAllRootsDeletedShowsNativeContentUnavailableConfiguration`: asserts live `UICollectionView.contentUnavailableConfiguration != nil` (or `UIContentUnavailableView`) when all custom roots are missing.
  - `testOutOfScopeBannerMountsNativeButtons`: asserts live `UIButton` controls for `Add as Root` and `Switch to Default`.
  - `testSearchScopeToggleMountsNativeSegmentedOrMenuControl`: asserts live `UISegmentedControl` (or `UIButton` with `UIMenu`) inside `LauncherView` and `WorkspaceSearchView`.

### 3. End-to-End Mac & iPhone Verification (Disposable Workspace)
1. Launch Mac Catalyst Spiti+ on a disposable group with only `Default`: confirm zero layout chrome in header or menu.
2. Create `"Mosaico"` via `⌘P` → `Layout: New Layout…`, add `/projects/mosaico` and `/projects/fava` as roots, pin a note, split a pane, and open a web/plugin pane.
3. Confirm header shows `Mosaico ▾` directly, sidebar shows both roots and scoped pins, and `Default` pins are untouched.
4. Bind a custom hotkey to `Layout: Switch to Mosaico` in **Settings → Hotkeys**, rename to `"Fabric"`, confirm `Shortcuts` menu updates and hotkey still switches layouts.
5. Follow a link to `/projects/spiti/README` in one pane of a split view: confirm only that pane shows `OutOfScopeBannerView` below the tab strip while the sidebar stays on `Mosaico + Fava`.
6. Open the synced group on iPhone Simulator (and Android JVM tests on M1): confirm `Mosaico` appears in the iPhone drawer switcher with scoped roots & pins, and Android default pins remain synced.
