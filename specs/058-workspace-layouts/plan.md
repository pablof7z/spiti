# Implementation Plan: Live Multi-Root Workspace Layouts

**Branch**: `058-workspace-layouts` | **Date**: 2026-12-21 | **Spec**: [spec.md](spec.md)  
**Input**: Feature specification from `specs/058-workspace-layouts/spec.md`

## Summary

Implement live, always-active workspaces ("Layouts") in Spiti+ with progressive disclosure (zero chrome when only `Default` exists), a real native `SwiftUI.Menu` switcher rendering the active custom layout's name directly (e.g. `Mosaico ▾`), first-class bindable Commands per layout in `CommandTarget` / `KeymapStore` / `HotkeysSettingsView`, single-owner CRDT-mergeable per-person definitions (`layouts_by_person` object map in `crates/notes-peer`, migrating iOS and Android callers in the same wave), per-window local session geometry (`workspace-layouts/<id>.json` v2 with `expandedNodeIDs` and safe pane detach on switch / reap on delete), multi-root sidebar projection, per-pane out-of-scope banners, and layout-boosted `⌘P` + `⌘K` search.

## Technical Context

**Language/Version**: Swift 6 (iOS 26 / Mac Catalyst 26), Rust (edition 2021, UniFFI bindings in `crates/notes-peer`), Kotlin (Android pin caller migration in `apps/android`)  
**Primary Dependencies**: SwiftUI, UIKit (`UICollectionView` / `UICollectionLayoutListConfiguration`, `UIMenu`, `UIContentUnavailableConfiguration`, `UISegmentedControl`), Loro CRDT (`crates/notes-peer`)  
**Storage**:
- Synced per-person layout definitions (`layouts_by_person[personKey][layoutID]` mergeable `LoroMap` object in root `.settings.json`, owned solely by `crates/notes-peer::LocalNotes`).
- Local per-device session geometry (`WorkspaceLayoutSnapshot` v2 + `active.json`) in `<rootDirectory>/workspace-layouts/` via `WorkspaceLayoutStore`.
**Testing**: `tools/bazelw test //...` (Rust), `tools/xcode-verify` (`SpitiTests`, `SpitiUIReviewTests`), `python3 apps/ios/scripts/check-ios-guardrails.py`, `python3 apps/android/scripts/check-android-guardrails.py`, Android M1 JVM tests  
**Target Platform**: macOS (Mac Catalyst) full tabs/splits/panes/multi-root + iOS/iPadOS synced layout scope & multi-root drawer switching + Android `default` layout pin caller parity  
**Project Type**: Native Apple app + Rust sync kernel + Android caller migration  
**Performance Goals**: Layout switch `< 150ms` with zero `WorkspaceStore` reload or background pane teardown; zero overhead in single-layout `Default` mode  
**Constraints**: Zero dual write paths (`set_note_pinned` / `pinned_by_person` writes retired across iOS and Android in the same wave); zero `legacy*`/`compat*` identifiers (guardrail Rule 19); 100% native SwiftUI/UIKit controls; zero plugin-specific code in host `WorkspaceLayoutController`  
**Scale/Scope**: 1–20 named layouts per group, 1–10 roots per layout, arbitrary recursive split trees per layout

## Constitution Check

*GATE: Passed pre-design and re-verified post-design (incorporating Architecture Audit, Native UI Audit, and Rust/iOS `/interrogate` fixes).*

- **I. Household Control**: Layouts are strictly per-person (`layouts_by_person[personKey]`) and local geometry never leaves the device; no automated agent actions or external disclosures are introduced. **PASS**
- **II. Privacy by Default**: Pane geometry, open web URLs, and pane IDs remain strictly local in `<rootDirectory>/workspace-layouts/` with `.completeFileProtection` and are never synced or logged. **PASS**
- **III. Clear App Ownership**: Rust `LocalNotes` is the sole owner of `.settings.json` `layouts_by_person` parsing, validation, CRDT merging, and move/delete reconciliation; `WorkspaceStore` owns group-level synced definitions (zero per-window state); `WorkspaceLayoutController` owns per-window `activeLayoutID`, tabs/splits, `expandedNodeIDs`, and `onPanesClosed` lifecycle; `WorkspacePool` owns per-window scene focus mapping; `WorkspaceSidebarTree` owns multi-root projection; `CommandTarget`/`KeymapStore` own commands and hotkeys. **PASS**
- **IV. Reliable and Reversible Changes**: Mergeable `LoroMap` keyed by `layout.id` prevents concurrent-edit clobber; atomic local file writes (`.atomic`); lossless one-time upgrade from `pinned_by_person` and `workspace-layout.json`; non-deletable `Default` layout; `.confirmationDialog` before delete; graceful v1→v2 decoding and corrupted-snapshot fallback. **PASS**
- **V. Verification on Real Workflows**: Rust CRDT/reconciliation tests, Swift unit + positive runtime UIKit hierarchy tests for every UI surface, Android M1 binding/JVM tests, and disposable-workspace Mac + iPhone simulator verification. **PASS**

## Project Structure

### Documentation (this feature)

```text
specs/058-workspace-layouts/
├── spec.md
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── checklists/
│   └── requirements.md
└── contracts/
    └── layouts-contract.md
```

### Source Code (repository root)

```text
crates/notes-peer/
├── src/ffi.rs                                  # WorkspaceLayoutRecord + LocalNotes::{person_layouts, upsert_person_layout, delete_person_layout, set_layout_note_pinned}
├── src/workspace_ops.rs                        # Reconcile layouts_by_person root_paths & pinned_paths in SETTINGS_ROOM on move_note_tree / delete_notes_with_assets
└── tests/settings.rs                           # LoroMap concurrent merge, directory root_paths normalization, upgrade from pinned_by_person, move/delete reconciliation

apps/android/
├── core-domain/.../LayeredSettings.kt          # Remove raw pinned_by_person parser (reads through LocalNotes.personLayouts())
└── app/.../state/WorkspaceStore.kt             # Migrate 3 setNotePinned call sites + pin reads to LocalNotes.personLayouts() / setLayoutNotePinned("default", ...)

apps/ios/Spiti/
├── WorkspaceLayoutModels.swift                 # WorkspaceLayoutID, WorkspaceLayoutDefinition, WorkspaceLayoutScope, v2 WorkspaceLayoutSnapshot (reads v1...v2)
├── WorkspaceLayoutStore.swift                  # Multi-layout <rootDirectory>/workspace-layouts/<id>.json + active.json + all-snapshot move/delete reconciliation
├── WorkspaceLayoutController.swift             # Per-window activeLayoutID + expandedNodeIDs, switchLayout(to:) (no onPanesClosed), deleteLayout(id:) (reaps active + disk leaf IDs)
├── LayeredSettings.swift                       # Remove pinnedPathsByPerson JSON parsing/writing (delegated solely to LocalNotes)
├── WorkspaceStore.swift                        # Group-level layouts: [WorkspaceLayoutDefinition] + parameterized pinnedPaths(for:)/setPinned(_:path:in:) (zero activeLayoutID)
├── WorkspacePool.swift                         # Per-window activeLayoutByWindow + windowSceneID mapping + focusWindow(_:) via requestSceneSessionActivation
├── Plugins/SpitiPluginHost.swift               # Optional notifyPanesClosed(_:) fan-out for plugin panes (including external/future terminal panes)
├── WorkspaceSidebarTree.swift                  # WorkspaceSidebarTree.project(tree:rootPaths:hoistState:)
├── WorkspaceSidebarOutlineView.swift           # Multi-root top-level rows, directoriesOnly guard in .pathMultiPicker, UIContentUnavailableConfiguration empty state, "Add to Layout" UIMenu
├── SidebarGroupSwitcherView.swift              # Replace hand-rolled WindowDropdownAnchor card with native SwiftUI.Menu (Layouts + Groups sections, direct active layout header label)
├── WorkspaceSidebarDrawerView.swift            # iPhone compact drawer: wire synced layout switcher, active layout projection, scoped pins
├── LayoutEditorSheet.swift                     # NEW: Native SwiftUI NavigationStack + grouped Form (Name TextField, Icon TextField/Picker, Roots ForEach + picker, confirmationDialog)
├── OutOfScopeBannerView.swift                  # NEW: Per-pane .safeAreaInset(edge: .top) banner with native SwiftUI.Button controls + Divider()
├── CommandTarget.swift                         # CommandID.layoutNew/Edit/Delete + CommandID.switchLayout(id:) / layoutID(forSwitchCommand:)
├── KeymapStore.swift                           # pruneOverride(for:), updateTitle(_:for:), dynamic layout command registration
├── HotkeysSettingsView.swift                   # Add dynamic "Layouts" section listing all layouts (bound and unbound)
├── LauncherModel.swift & LauncherView.swift    # Surface layout commands + WorkspaceLayoutScope boosting + native scope Picker (⌘P)
├── SearchView.swift                            # Apply WorkspaceLayoutScope boosting + native scope Picker (⌘K)
├── WorkspaceSplitView.swift                    # Per-window layout switch without echo-navigation, iPad .navigationTitle/.toolbarTitleMenu, per-pane OutOfScopeBannerView
└── WorkspaceViews.swift                        # Wire WorkspaceLayoutStore multi-layout init, onPanesClosed -> WebViewPool + SpitiPluginHost, mobile drawer layout state

apps/ios/SpitiTests/
├── WorkspaceLayoutTests.swift                  # Store v1->v2 migration, all-snapshot reconciliation, multi-window isolation, switch/detach/delete/reap, scope, keymap rename/delete
└── LayoutNativeUIHierarchyTests.swift          # Positive runtime UIKit hierarchy tests for every new/modified native UI surface
```

## Architecture & Single-Owner Boundaries

| Concern | Single Owning Boundary | Why No Special Case / Dual Path Exists |
| --- | --- | --- |
| Layout ID format & `"default"` identity | `WorkspaceLayoutID` (`WorkspaceLayoutModels.swift`) | Consumers check `id.isDefault`; zero raw `"default"` string branching in views or stores |
| Synced layout definitions, pins & CRDT merge | `crates/notes-peer/src/ffi.rs` (`LocalNotes`) + `workspace_ops.rs` | Sole owner of `layouts_by_person` read, targeted `LoroMap` write, upgrade from `pinned_by_person`, and move/delete reconciliation; Swift `LayeredSettings.swift` and Kotlin `LayeredSettings.kt` drop raw pin JSON parsing; Android callers migrate in the same wave |
| Per-window active layout & `expandedNodeIDs` | `WorkspaceLayoutController` (per window) + `WorkspacePool` (`activeLayoutByWindow`, `windowSceneID`) | `WorkspaceStore` stays group-shared with zero per-window state; `WorkspacePool.focusWindow(_:)` prevents concurrent writers to the same live layout |
| Local tab/split/expanded persistence | `WorkspaceLayoutStore` (`workspace-layouts/<id>.json` + `active.json`) | Atomically moves `workspace-layout.json` → `default.json` on first load, reads v1...v2 cleanly, and reconciles moved/deleted paths across all persisted layout files |
| Pane detach vs. reap lifecycle | `WorkspaceLayoutController` (`switchLayout` vs. `deleteLayout` / `closePane`) → `WorkspaceWebViewPool` + `SpitiPluginHost.notifyPanesClosed` | `switchLayout` never fires `onPanesClosed`; `deleteLayout` collects active or persisted leaf IDs and fires `onPanesClosed`; host stays 100% plugin-agnostic |
| Multi-root containment & search boost | `WorkspaceLayoutScope` (`WorkspaceLayoutModels.swift`) | Single pure primitive shared by `WorkspaceSidebarTree`, `WorkspaceSplitView` (per-pane banner), `LauncherModel` (`⌘P`), and `SearchView` (`⌘K`) |
| Sidebar tree projection & empty state | `WorkspaceSidebarTree.project(tree:rootPaths:hoistState:)` + `WorkspaceSidebarOutlineView` | Single `UICollectionView` renders both `Default` (with auto-hoist) and multi-root layouts (with top-level leaf collapse disabled and `UIContentUnavailableConfiguration` when all roots are deleted) |
| Layout command IDs & hotkey bindings | `CommandID.switchLayout(id:)` + `KeymapStore` (`updateTitle`/`pruneOverride`) + `HotkeysSettingsView` | Reuses `CommandTarget.command(id:)`; dynamic section exposes unbound layouts in Settings → Hotkeys and keeps `Shortcuts` menu titles in sync across renames |

## Native UI Component Commitments

| UI Surface | Real Native Platform Class | Runtime Hierarchy Test |
| --- | --- | --- |
| Unified Switcher Header & Dropdown (`SidebarGroupSwitcherView`, iPhone drawer, iPad title menu) | Native `SwiftUI.Menu` (backed by `UIMenu` / `NSMenu`, replacing hand-rolled `WindowDropdownAnchor` card) with `SwiftUI.Section("Layouts")` & `SwiftUI.Section("Groups")` on Mac/iPhone; `.navigationTitle` + `.toolbarTitleMenu` on iPad | `LayoutNativeUIHierarchyTests/testSwitcherMountsNativeMenuButtonAndDirectLayoutTitle` (asserts live `UIButton` with `showsMenuAsPrimaryAction == true` / non-nil `UIMenu` and active layout title) |
| Layout Create / Edit Sheet (`LayoutEditorSheet`) | `SwiftUI.NavigationStack` + `SwiftUI.Form` (`.formStyle(.grouped)`) via `.sheet`, native `TextField` (Name), native `TextField` + `Picker` (Icon), `Section`, `ForEach` (`.onMove`/`.onDelete`), `.toolbar` (`ToolbarItem`), `.confirmationDialog` | `LayoutNativeUIHierarchyTests/testLayoutEditorSheetMountsNativeGroupedFormAndTextFields` (asserts live `UICollectionView` + `UITextField` in `UIHostingController`) |
| Root Folder Picker | Existing `WorkspaceSidebarOutlineView(mode: .pathMultiPicker, directoriesOnly: true)` (`UICollectionView` + `UICollectionViewListCell`) presented in `.sheet` | Existing `WorkspaceSidebarOutlineView` tests + directories-only selection test |
| Multi-Root Sidebar Tree & Context Menus (`WorkspaceSidebarOutlineView`) | Existing `UICollectionView` + `UICollectionLayoutListConfiguration(appearance: .sidebar)` + `UICollectionViewListCell` + `UIContextMenuConfiguration` / `UIMenu` | `LayoutNativeUIHierarchyTests/testMultiRootSidebarMountsNativeCollectionViewListCells` (asserts live `UICollectionView` + `UICollectionViewListCell` with 2 projected root rows) |
| All-Roots-Deleted Sidebar Empty State | `UICollectionView.contentUnavailableConfiguration` (`UIContentUnavailableConfiguration.empty()` with native button actions for *Add Roots…* and *Switch to Default*) | `LayoutNativeUIHierarchyTests/testAllRootsDeletedShowsNativeContentUnavailableConfiguration` (asserts live `contentUnavailableConfiguration != nil` / `UIContentUnavailableView`) |
| Per-Pane Out-of-Scope Link Banner (`OutOfScopeBannerView`) | `.safeAreaInset(edge: .top)` per pane hosting native `SwiftUI.Button` (`.bordered` / `.borderless`) + `Divider()` on `Color(.secondarySystemBackground)` | `LayoutNativeUIHierarchyTests/testOutOfScopeBannerMountsNativeButtons` (asserts live `UIButton` controls in `UIHostingController`) |
| Quick Open (`⌘P`) & Search (`⌘K`) Scope Toggle (`LauncherView`, `SearchView`) | Native `SwiftUI.Picker` (`.pickerStyle(.segmented)`, backed by `UISegmentedControl`) or `SwiftUI.Menu` + `SwiftUI.Picker` (`UIButton` + `UIMenu`) | `LayoutNativeUIHierarchyTests/testSearchScopeToggleMountsNativeSegmentedOrMenuControl` (asserts live `UISegmentedControl` or `UIButton` with `UIMenu`) |
| Layout Commands & Hotkey Binding (`HotkeysSettingsView`) | Existing `SwiftUI.List` in `HotkeysSettingsView` with dynamic `Section("Layouts")` | `KeymapStoreTests` + existing `HotkeysSettingsView` tests |

## Phased Delivery Slices

### Slice 1 — Rust CRDT Layout Store, Android Pin Caller Migration & Live Mac Layouts
1. Add `WorkspaceLayoutRecord` and `LocalNotes::{person_layouts, upsert_person_layout, delete_person_layout, set_layout_note_pinned}` (mergeable `LoroMap` keyed by `layout.id`, directory-scope normalization via `SettingsPath::from_scope_path`, note normalization via `WorkspacePath::parse_normalized`) in `crates/notes-peer/src/ffi.rs`, add `SETTINGS_ROOM` move/delete reconciliation in `workspace_ops.rs`, and remove `set_note_pinned`.
2. Regenerate UniFFI Swift bindings (`apps/ios/scripts/build-notes-peer.sh`) and Kotlin bindings (`apps/android/scripts/build-notes-peer.sh` on M1); migrate Android's 3 `setNotePinned` call sites + pin reads in `WorkspaceStore.kt` and remove raw `pinned_by_person` parsing from `LayeredSettings.kt` and `LayeredSettings.swift`.
3. Add `WorkspaceLayoutID`, `WorkspaceLayoutDefinition`, `WorkspaceLayoutScope`, and `WorkspaceLayoutSnapshot` v2 (`expandedNodeIDs`, reading v1...v2) in `WorkspaceLayoutModels.swift`.
4. Generalize `WorkspaceLayoutStore` to `<rootDirectory>/workspace-layouts/<id>.json` + `active.json` (with atomic first-load move from `workspace-layout.json` and all-snapshot move/delete reconciliation).
5. Upgrade `WorkspaceLayoutController` with per-window `activeLayoutID`, `expandedNodeIDs`, `switchLayout(to:)` (no `onPanesClosed`), and `deleteLayout(id:)` (reaps active + disk leaf IDs via `onPanesClosed` → `WorkspaceWebViewPool` + `SpitiPluginHost.notifyPanesClosed`); add `windowSceneID` + `focusWindow(_:)` in `WorkspacePool`.
6. Refactor `SidebarGroupSwitcherView` to native `SwiftUI.Menu` (Layouts + Groups sections, direct active layout header label), build native `LayoutEditorSheet`, and wire `CommandID.switchLayout(id:)` + `KeymapStore` (`updateTitle`/`pruneOverride`) + `HotkeysSettingsView` dynamic Layouts section.

### Slice 2 — Multi-Root Sidebar, Mobile Drawers, Per-Pane Banner & Search Boost
1. Add `WorkspaceSidebarTree.project(tree:rootPaths:hoistState:)`, wire multi-root top-level rows, `directoriesOnly` `.pathMultiPicker`, `"Add to Layout"` `UIMenu`, and `UIContentUnavailableConfiguration` empty state into `WorkspaceSidebarOutlineView`.
2. Wire synced layout switching, scoped pins, and multi-root projection into iPhone `WorkspaceSidebarDrawerView` and iPad `.navigationTitle` / `.toolbarTitleMenu` (`WorkspaceSplitView.swift`).
3. Mount `OutOfScopeBannerView` per pane via `.safeAreaInset(edge: .top)` in `WorkspaceSplitView` and wire `WorkspaceLayoutScope` in-root boosting + native scope `Picker` into `LauncherModel`/`LauncherView` (`⌘P`) and `SearchView` (`⌘K`).
4. Run full verification: `tools/bazelw test //...`, `tools/bazelw build --config=fmt-check //...`, `python3 apps/ios/scripts/check-ios-guardrails.py`, `python3 apps/android/scripts/check-android-guardrails.py`, `tools/xcode-verify` (`WorkspaceLayoutTests` + `LayoutNativeUIHierarchyTests`), and disposable-workspace Mac + iPhone simulator verification.
