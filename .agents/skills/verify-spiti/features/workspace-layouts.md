# Workspace layouts

Live multi-root workspace layouts let a person define named, per-person subsets of folders and pins (synced via `layouts_by_person` in root `.settings.json`) paired with independent local per-device tabs, split trees, and sidebar expansion (`<rootDirectory>/workspace-layouts/<id>.json`).

## Sub-features

- `layouts-zero-chrome-default` renders the group name and icon unchanged with zero extra layout rows when only the implicit `Default` layout exists.
- `layouts-switcher` renders `SidebarGroupSwitcherView`'s floating dropdown card with group icons and custom layouts nested beneath the active group (clicking the active group returns to `Default`; no separate `Default`, `Edit`, `New Layout`, or `Open in New Window` items), renders the active custom layout's icon and name directly in the header (e.g. `Mosaico ▾`), and reuses `SidebarLayoutsMenuSection` in iPad `.toolbarTitleMenu`.
- `layouts-detach-and-reap` detaches local tabs/panes without firing `onPanesClosed` when switching layouts (keeping live terminals attached), and reaps both active and persisted leaf pane IDs via `onPanesClosed` when deleting a custom layout.
- `layouts-multi-root-sidebar` projects ordered multi-root subtrees via `WorkspaceSidebarTree.project`, disables passive auto-hoist inside custom layouts, isolates pins per layout, and shows `UIContentUnavailableConfiguration` recovery when all configured roots are deleted.
- `layouts-out-of-scope-banner` keeps the sidebar anchored on out-of-scope navigation and renders native UIKit `OutOfScopeBannerView` (`Add <folder> as Root` | `Switch to Default`) per pane.
- `layouts-strict-search-scope` strictly scopes Launcher (`⌘P`) and Search (`⌘K`) results to the active layout with zero scope-picker chrome.
- `layouts-dynamic-commands` registers `layout.switch.<id>` commands in `KeymapStore` and **Settings → Hotkeys**, surviving renames and pruning overrides on delete.

## How to get to it (user POV)

- Create a layout from Command Palette (`⌘P` → `Layout: New Layout…`) or by right-clicking a sidebar folder (`Open in New Layout…` / `Add to Layout`).
- Switch layouts from the sidebar switcher dropdown, Command Palette (`⌘P`), or a custom hotkey bound in **Settings → Hotkeys → Layouts**; click the active group row to return to the full workspace.
- Edit or delete the active custom layout from Command Palette (`Layout: Edit Current Layout…`, `Layout: Delete Current Layout…`).

## Driving it with verify-spiti.sh

Preconditions:

- `.agents/skills/verify-spiti/scripts/verify-spiti.sh doctor` passes with exit code `0`.
- `build/notes-peer/NotesPeer/Package.swift` is present.

- **Run workspace-layouts verification suite.** Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive workspace-layouts --platform mac --config Debug` (or `--platform ios --config Debug`). All `WorkspaceLayoutTests` and `LayoutNativeUIHierarchyTests` pass (`tests_failed: 0`).
- **Verify native UIKit hierarchy proofs.** Confirm `testSwitcherMountsDropdownTriggerWithDirectLayoutTitleAndOmitsDefaultFromCustomLayouts`, `testLayoutEditorSheetMountsNativeGroupedFormAndTextFields`, `testMultiRootSidebarMountsNativeCollectionViewListCells`, `testAllRootsDeletedShowsNativeContentUnavailableConfiguration`, and `testOutOfScopeBannerMountsNativeButtons` appear in `passed_cases` in `summary.json`.
- **Inspect proof artifacts and clean up.** Read `/tmp/verify-spiti-evidence/<timestamp>-workspace-layouts/summary.json`, run `.agents/skills/verify-spiti/scripts/verify-spiti.sh cleanup`, and verify the evidence directory still exists.

## Gotchas

- Synced layout definitions (`layouts_by_person`) live in root `.settings.json` via Rust `notes-peer`; local tabs/splits/expansion live under `<rootDirectory>/workspace-layouts/<id>.json` and last-active selection lives in `<rootDirectory>/workspace-layout-active.json`.
- Deleting a custom layout must reap both active and inactive on-disk leaf pane IDs via `onPanesClosed`; switching layouts must NOT invoke `onPanesClosed`.
