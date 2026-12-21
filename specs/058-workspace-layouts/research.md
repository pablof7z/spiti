# Research: Live Multi-Root Workspace Layouts

**Feature**: `058-workspace-layouts`  
**Date**: 2026-12-21

## Decision 1: Single-Owner CRDT Object Map (`layouts_by_person`) in Rust `LocalNotes`

- **Decision**: Make `crates/notes-peer` (`LocalNotes` in `crates/notes-peer/src/ffi.rs`) the **single owning boundary** for both reading and writing per-person layouts in root `.settings.json`. Store `layouts_by_person[personKey]` as a **JSON object keyed by `layout.id`** (with an `order: u32` field per layout) rather than a JSON array, so `sync_loro_map` (`crates/notes-peer/src/workspace.rs:771-806`) represents each layout as a mergeable `LoroMap` instead of an atomic LWW list. Expose targeted mutations (`person_layouts`, `upsert_person_layout`, `delete_person_layout`, `set_layout_note_pinned`) that mutate the live `LoroMap` inside `update_path_settings`. Normalize `root_paths` via `SettingsPath::from_scope_path(scope)?.scope_path()` (directory scopes, rejecting `"/"` for custom roots) and `pinned_paths` via `WorkspacePath::parse_normalized` (Markdown note paths). On first read, if `layouts_by_person[personKey]` is absent and `pinned_by_person[personKey]` exists, synthesize the `"default"` layout with those pins; on first write, upgrade into `layouts_by_person[personKey]` and clear `pinned_by_person[personKey]`.
- **Rationale**:
  - `sync_loro_map` only merges JSON objects (`JsonValue::Object`); arrays are overwritten atomically (LWW). Keying by `layout.id` ensures concurrent offline edits (e.g. pinning in `Default` on iPhone while creating `Mosaico` on Mac) merge without data loss.
  - Reading and writing through `LocalNotes` eliminates duplicate `.settings.json` JSON parsers across Swift (`LayeredSettings.swift`) and Kotlin (`LayeredSettings.kt`).
  - Migrating Android's 3 `setNotePinned` callers (`apps/android/app/src/main/kotlin/io/f7z/spiti/state/WorkspaceStore.kt:2638,3070,3104`) and pin reads to `personLayouts()` / `setLayoutNotePinned("default", ...)` in the same wave keeps one clean FFI boundary with zero broken builds and zero pin desync.
- **Alternatives considered**:
  - *Array-shaped `layouts_by_person` with whole-list `set_person_layouts`*: Rejected (clobbers concurrent multi-device edits under LWW and introduces TOCTOU races on pin toggles).
  - *Duplicate JSON parsing in Swift `LayeredSettings.swift`*: Rejected (violates single owner; forces 3 parallel parsers across Rust, Swift, and Kotlin).

## Decision 2: Per-Window `activeLayoutID` & Local Session Geometry with Safe Pane Detach

- **Decision**: Keep `WorkspaceStore` (shared per group across windows in `WorkspacePool`) strictly free of `activeLayoutID` state. `WorkspaceStore` owns only group-level synced `[WorkspaceLayoutDefinition]` and parameterized pin APIs (`pinnedPaths(for:)`, `pinnedEntries(for:)`, `isPinned(path:in:)`, `setPinned(_:path:in:)`). Each window's `WorkspaceLayoutController` owns its own `activeLayoutID` and `expandedNodeIDs` (persisted in `WorkspaceLayoutSnapshot` v2; `WorkspaceLayoutStore.load()` accepts versions `1...2` with custom `Decodable` defaulting `expandedNodeIDs` to `[]`). Store snapshots under `<rootDirectory>/workspace-layouts/<layoutID>.json` plus `active.json`, atomically moving an existing `workspace-layout.json` to `workspace-layouts/default.json` on first load. `switchLayout(to:)` flushes editors, saves the outgoing snapshot, and loads the incoming snapshot **without** invoking `onPanesClosed`. `deleteLayout(id:)` collects leaf pane IDs (active or persisted on disk), deletes the snapshot file, and invokes `onPanesClosed(paneIDs)` (which evicts `WorkspaceWebViewPool` and notifies `SpitiPluginHost.notifyPanesClosed(_:)` so plugin panes such as Mac terminal sessions detach on switch and reap only on close/delete).
- **Rationale**: Preserves true multi-window independence (Window 1 in `Default`, Window 2 in `Mosaico` on the same group) while keeping `WorkspaceLayoutController` completely plugin-agnostic.
- **Alternatives considered**:
  - *Storing `activeLayoutID` on `WorkspaceStore`*: Rejected (mutating layout in Window 2 hijacks Window 1).
  - *Keeping `expandedNodeIDs` as `@State` in `WorkspaceSplitView`*: Rejected (cannot persist/restore per layout cleanly in `switchLayout(to:)`).

## Decision 3: Multi-Window Scene Focus Guard

- **Decision**: Pass `windowSceneID` into `WorkspacePool.registerWindow(_:location:windowSceneID:)` so `WorkspacePool` can resolve the matching `UIWindowScene.session` from `UIApplication.shared.connectedScenes` and call `UIApplication.shared.requestSceneSessionActivation(...)` to focus Window A if Window B attempts to switch to a layout already active in Window A on the same group. Detached windows (`DetachedWindowTarget`) remain sidebar-free and unbound.
- **Rationale**: Prevents two main windows from concurrently overwriting the same live `workspace-layouts/<id>.json` snapshot.

## Decision 4: Native UI Switcher, Multi-Root Projection & Out-of-Scope Navigation

- **Decision**:
  - Replace the hand-rolled dropdown card in `SidebarGroupSwitcherView` (`WindowDropdownAnchor` + `VStack`/`GroupSwitcherRowButtonStyle`) with a real native `SwiftUI.Menu` (backed by `UIMenu` / `NSMenu`) with `SwiftUI.Section("Layouts")` (only when `layouts.count > 1`) and `SwiftUI.Section("Groups")`, rendering the active custom layout's own icon and name directly in the header label (e.g. `Mosaico ▾`). Update iPad `.navigationTitle` + `.toolbarTitleMenu` (`WorkspaceSplitView.swift:593-625`) and iPhone `WorkspaceSidebarDrawerView.swift` to match.
  - Project multi-root subtrees via `WorkspaceSidebarTree.project(tree:rootPaths:hoistState:)` as top-level expandable root rows in `WorkspaceSidebarOutlineView`'s `.notes` section (`UICollectionView` + `UICollectionViewListCell`), disabling top-level leaf collapse in `partitionSiblingsForDisplay` when multi-root is active, and displaying `UICollectionView.contentUnavailableConfiguration` when all roots of a custom layout have been deleted.
  - Mount `OutOfScopeBannerView` per-pane inside each leaf / single-pane detail container via `.safeAreaInset(edge: .top)` so split panes evaluate out-of-scope status independently below the tab strip.
  - Apply `WorkspaceLayoutScope` in-root boosting + a native `SwiftUI.Picker(.segmented)` (`UISegmentedControl`) or `SwiftUI.Menu` + `Picker` (`UIButton` + `UIMenu`) scope toggle (`In <Layout>` / `All <Group>`) to both `LauncherModel`/`LauncherView` (`⌘P`) and `WorkspaceSearchView` (`⌘K`).
- **Rationale**: Commits 100% to native Apple platform controls with zero hand-rolled mimics and covers Mac, iPad, and iPhone consistently.

## Decision 5: First-Class Layout Commands, Hotkeys Settings & Move/Delete Reconciliation

- **Decision**: Register `CommandID.layoutNew`, `CommandID.layoutEditCurrent`, `CommandID.layoutDeleteCurrent`, and dynamic `CommandID.switchLayout(id:)` (`"layout.switch.<id>"`) via `CommandTarget.command(id:)`. Add a dynamic `"Layouts"` section to `HotkeysSettingsView` so unbound layout switch commands are immediately visible and bindable in Settings → Hotkeys. Add `KeymapStore.pruneOverride(for:)` and `updateTitle(_:for:)` so renames keep `CommandMenu("Shortcuts")` labels fresh and deletes remove stale bindings. Reconcile moved/deleted notes and directory roots directly inside Rust `workspace_ops::move_note_tree` / `delete_notes_with_assets` (updating `layouts_by_person` in `SETTINGS_ROOM` across all layouts, covering CLI and remote peers too) and across all persisted `<id>.json` files in `WorkspaceLayoutStore`.
- **Rationale**: Eliminates stale titles, invisible unbound commands in Hotkeys Settings, and orphaned paths in inactive layouts.
