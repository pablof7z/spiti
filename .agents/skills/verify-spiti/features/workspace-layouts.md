# Workspace layouts

Live multi-root workspace layouts let a person define named, per-person subsets of folders and pins (synced via `layouts_by_person` in root `.settings.json`) paired with independent local per-device tabs, split trees, and sidebar expansion (`<rootDirectory>/workspace-layouts/<id>.json`).

## Sub-features

- `layouts-zero-chrome-default` hides the `Layouts` menu section and renders the group name unchanged when only the implicit `Default` layout exists.
- `layouts-native-switcher` mounts `SidebarGroupSwitcherView` as a native `SwiftUI.Menu` (`UIButton` with `showsMenuAsPrimaryAction == true` / `UIMenu`) rendering the active custom layout name directly (e.g. `Mosaico ▾`) alongside `Groups`, and reuses `SidebarLayoutsMenuSection` in iPad `.toolbarTitleMenu`.
- `layouts-detach-and-reap` detaches local tabs/panes without firing `onPanesClosed` when switching layouts (keeping live terminals attached), and reaps both active and persisted leaf pane IDs via `onPanesClosed` when deleting a custom layout.
- `layouts-multi-root-sidebar` projects ordered multi-root subtrees via `WorkspaceSidebarTree.project`, disables passive auto-hoist inside custom layouts, isolates pins per layout, and shows `UIContentUnavailableConfiguration` recovery when all configured roots are deleted.
- `layouts-out-of-scope-banner` keeps the sidebar anchored on out-of-scope navigation and renders native UIKit `OutOfScopeBannerView` (`Add <folder> as Root` | `Switch to Default`) per pane.
- `layouts-search-boost` boosts in-layout results by default in Launcher (`⌘P`) and Search (`⌘K`) and mounts a native segmented `LayoutSearchScopePicker` (`In <Layout>` | `All <Group>`).
- `layouts-dynamic-commands` registers `layout.switch.<id>` commands in `KeymapStore` and **Settings → Hotkeys**, surviving renames and pruning overrides on delete.

## How to get to it (user POV)

- Open the sidebar group/layout switcher dropdown on Mac, iPad, or compact iPhone and choose `New Layout…` (or right-click a folder and choose `Open in New Layout…` / `Add Root to Layout`).
- Switch layouts from the unified switcher dropdown, Command Palette (`⌘P`), or a custom hotkey bound in **Settings → Hotkeys → Layouts**.
- Edit or delete the active custom layout from the switcher menu (`Edit "<Name>"…`) or Command Palette (`Layout: Edit Current Layout…`, `Layout: Delete Current Layout…`).

## Driving it with verify-spiti.sh

Preconditions:

- `.agents/skills/verify-spiti/scripts/verify-spiti.sh doctor` passes with exit code `0`.
- `build/notes-peer/NotesPeer/Package.swift` is present.

- **Run workspace-layouts verification suite.** Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive workspace-layouts --platform mac --config Debug` (or `--platform ios --config Debug`). All `WorkspaceLayoutTests` and `LayoutNativeUIHierarchyTests` pass (`tests_failed: 0`).
- **Verify native UIKit hierarchy proofs.** Confirm `testSwitcherMountsNativeMenuButtonAndDirectLayoutTitle`, `testLayoutEditorSheetMountsNativeGroupedFormAndTextFields`, `testMultiRootSidebarMountsNativeCollectionViewListCells`, `testAllRootsDeletedShowsNativeContentUnavailableConfiguration`, `testOutOfScopeBannerMountsNativeButtons`, and `testSearchScopeToggleMountsNativeSegmentedControl` appear in `passed_cases` in `summary.json`.
- **Inspect proof artifacts and clean up.** Read `/tmp/verify-spiti-evidence/<timestamp>-workspace-layouts/summary.json`, run `.agents/skills/verify-spiti/scripts/verify-spiti.sh cleanup`, and verify the evidence directory still exists.

## Gotchas

- Synced layout definitions (`layouts_by_person`) live in root `.settings.json` via Rust `notes-peer`; local tabs/splits/expansion live under `<rootDirectory>/workspace-layouts/<id>.json` and last-active selection lives in `<rootDirectory>/workspace-layout-active.json`.
- Deleting a custom layout must reap both active and inactive on-disk leaf pane IDs via `onPanesClosed`; switching layouts must NOT invoke `onPanesClosed`.
