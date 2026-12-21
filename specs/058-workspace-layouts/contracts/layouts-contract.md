# Contracts: Live Multi-Root Workspace Layouts

**Feature**: `058-workspace-layouts`  
**Date**: 2026-12-21

## 1. Rust `notes-peer` UniFFI Contract (`crates/notes-peer/src/ffi.rs`)

Replaces `LocalNotes::set_note_pinned` with single-owner per-person layout read/write methods on `LocalNotes`:

```rust
#[derive(uniffi::Record, Clone, Debug, PartialEq, Eq)]
pub struct WorkspaceLayoutRecord {
    pub id: String,
    pub order: u32,
    pub name: String,
    pub icon: Option<String>,
    pub root_paths: Vec<String>,
    pub pinned_paths: Vec<String>,
}
```

Methods on `LocalNotes`:
- `person_layouts(&self) -> Result<Vec<WorkspaceLayoutRecord>, WorkspaceError>`
  - Reads `layouts_by_person[person_key]` from root `.settings.json`, sorted by `(order, id)`. Always includes `"default"`, importing any pre-existing `pinned_by_person[person_key]` entries if `layouts_by_person[person_key]` has not been initialized yet.
- `upsert_person_layout(&self, layout: WorkspaceLayoutRecord) -> Result<(), WorkspaceError>`
  - Validates `id` (`[a-z0-9-]`, 1–64 chars), normalizes `root_paths` via `SettingsPath::from_scope_path(scope)?.scope_path()` (rejecting `"/"` for custom roots; forcing `[]` for `"default"`), normalizes `pinned_paths` via `WorkspacePath::parse_normalized`, writes `layouts_by_person[person_key][layout.id]` as a mergeable `LoroMap` inside `update_path_settings`, and removes `pinned_by_person[person_key]` while preserving all other people's keys.
- `delete_person_layout(&self, layout_id: String) -> Result<(), WorkspaceError>`
  - Rejects `"default"`; deletes `layouts_by_person[person_key][layout_id]` inside `update_path_settings`.
- `set_layout_note_pinned(&self, layout_id: String, path: String, pinned: bool) -> Result<(), WorkspaceError>`
  - Targeted pin toggle on `layouts_by_person[person_key][layout_id].pinned_paths` inside `update_path_settings` (avoids whole-list LWW races).
- **Android Caller Migration (Same Wave)**:
  - Migrate `apps/android/app/src/main/kotlin/io/f7z/spiti/state/WorkspaceStore.kt` (lines 2638, 3070, 3104) to `notes.setLayoutNotePinned("default", path, pinned)` and `notes.personLayouts()` for default pins, removing raw `pinned_by_person` parsing from `LayeredSettings.kt` and rebuilding Kotlin bindings via `apps/android/scripts/build-notes-peer.sh`.

## 2. Command Registry & Keymap Contract (`CommandTarget.swift`, `KeymapStore.swift`, `HotkeysSettingsView.swift`)

Static command IDs:
- `CommandID.layoutNew = "layout.new"` ("Layout: New Layout…")
- `CommandID.layoutEditCurrent = "layout.edit-current"` ("Layout: Edit Current Layout…")
- `CommandID.layoutDeleteCurrent = "layout.delete-current"` ("Layout: Delete Current Layout…")

Dynamic switch command helper (single owner of the `"layout.switch."` format):
- `CommandID.switchLayout(id: WorkspaceLayoutID) -> String` → `"layout.switch.<id.rawValue>"`
- `CommandID.layoutID(forSwitchCommand id: String) -> WorkspaceLayoutID?`

Keymap & Settings contract:
- `HotkeysSettingsView` renders a dynamic `"Layouts"` section enumerating all active-group layouts (`CommandTarget.command(id: CommandID.switchLayout(id:))`) even when unbound, so any layout can be bound directly in **Settings → Hotkeys**.
- `KeymapStore` exposes `pruneOverride(for:)` (called on layout delete) and `updateTitle(_:for:)` (called on layout rename so `CommandMenu("Shortcuts")` never shows stale layout names).

## 3. UI Contracts (`apps/ios/Spiti/`)

- **Unified Switcher (`SidebarGroupSwitcherView` + iPad `.toolbarTitleMenu` + iPhone `WorkspaceSidebarDrawerView`)**:
  - Uses real native `SwiftUI.Menu` (backed by `UIMenu` / `NSMenu`, replacing the hand-rolled `WindowDropdownAnchor` card) on Mac header and iPhone drawer, and `.toolbarTitleMenu` + `.navigationTitle` on iPad.
  - When `layouts.count <= 1`: renders identically to today (`groupTitle ▾`, menu shows only Groups + `Manage Groups…`).
  - When `layouts.count > 1`:
    - Header label renders active custom layout's `icon` + `name` directly (e.g. `Mosaico ▾`), or `groupTitle` when on `Default`.
    - Menu contains `SwiftUI.Section("Layouts")` (checkmark on active layout + `+ New Layout…` + nested `Edit…`/`Delete…` submenu or `Layout: Edit Current Layout…`) above `SwiftUI.Section("Groups")`.
- **Layout Editor (`LayoutEditorSheet`)**:
  - Native `SwiftUI.NavigationStack` + `SwiftUI.Form` (`.formStyle(.grouped)`) via `.sheet`.
  - Identity `Section`: native `SwiftUI.TextField` for Name, native `SwiftUI.TextField` + `SwiftUI.Picker` preset for Icon.
  - Workspace Roots `Section`: `ForEach` with `.onMove`/`.onDelete` + `Add Root…` opening `WorkspaceSidebarOutlineView(mode: .pathMultiPicker, directoriesOnly: true)` in `.sheet` (rejecting leaf `.md` notes).
  - Destructive `Delete Layout` button (non-default only) guarded by native `.confirmationDialog`, plus native `.toolbar` (`ToolbarItem` Cancel/Save).
- **Multi-Root Sidebar & Empty State (`WorkspaceSidebarOutlineView`)**:
  - Reuses `UICollectionView` + `UICollectionLayoutListConfiguration(appearance: .sidebar)` + `UICollectionViewListCell` + `UIContextMenuConfiguration` / `UIMenu` (`"Add to Layout"` submenu + `"Open in New Layout…"`).
  - Multi-root layouts project ordered top-level expandable root rows in `.notes` with top-level leaf collapse disabled.
  - When all configured roots of a custom layout have been deleted on disk, sets `UICollectionView.contentUnavailableConfiguration` (`UIContentUnavailableConfiguration.empty()` with `"No active roots in <Layout>"` and native button actions for *Add Roots…* and *Switch to Default*).
- **Out-of-Scope Banner (`OutOfScopeBannerView`)**:
  - Mounted **per-pane** via `.safeAreaInset(edge: .top)` inside each leaf / single-pane detail container (below the tab strip) only when `!activeLayoutScope.isFullVault` and that pane's note path is outside `activeLayoutScope`.
  - Uses native `SwiftUI.Button` (`.bordered` / `.borderless`) + `Divider()` on `Color(.secondarySystemBackground)`.
- **Search Scope Toggle (`LauncherView` `⌘P` & `WorkspaceSearchView` `⌘K`)**:
  - Uses native `SwiftUI.Picker` (`.pickerStyle(.segmented)`, backed by `UISegmentedControl`) or `SwiftUI.Menu` + `SwiftUI.Picker` (`UIButton` + `UIMenu`) to toggle `In <Layout>` vs. `All <Group>`, boosting in-root results by default.
