# Feature Specification: iPhone Sidebar Drawer & Shared Outline View

**Feature Branch**: `026-iphone-sidebar-drawer`  
**Created**: 2026-12-11  
**Status**: Approved  

## Summary

Replace the compact iPhone `.sheet` workspace tree (`WorkspaceTreeSheetView`) with a native-feeling left slide-over drawer that directly embeds the same `WorkspaceSidebarOutlineView` (`UICollectionView` `.sidebar` outline) used on Mac and iPad. Rename the top-level `Home` destination to `Notes` on Mac/iPad (matching the iPhone `Notes` tab) and omit the top `Notes`/`Agent` section inside the compact iPhone drawer so the drawer focuses strictly on `Pinned` and the `Notes` page tree, framed by the workspace title header and a pinned profile/settings footer.

## User Scenarios & Acceptance Criteria

### US1 — Polished Slide-Over Drawer on Compact iPhone (P1)
- Tapping the centered `Scope ⌄` title button on any compact iPhone tab (`Notes`, `Todos`, `Calendar`, `Contacts`, `Search`) or swiping from the leading edge opens a left slide-over drawer (~82% width, max 320pt) over a dimmed backdrop.
- The drawer renders the exact same `WorkspaceSidebarOutlineView` (`UICollectionLayoutListConfiguration(appearance: .sidebar)`) as Mac/iPad: rounded selection highlight, consistent row density, continuous vertical indent guides, disclosure carets, context menus, and checklist icon omission.
- The compact drawer omits the top section (no `Home`/`Notes` row and no `Agent` row); it shows `Pinned` (when any items are pinned) and the `Notes` page tree.
- Tapping the workspace title header at the top of the drawer resets the active scope to the root workspace (`/README.md`) and closes the drawer.
- Tapping a pinned item or page node switches the active scope across all 5 compact tabs while staying on the current tab, and dismisses the drawer.
- Single-selection only on iPhone (`allowsMultipleSelection = false`).
- Tapping the dimmed backdrop or dragging the drawer left dismisses it cleanly (with Reduce Motion respected and VoiceOver escape/close support).
- The bottom footer shows the user's avatar, display name, active group name, and the `Settings` gear button; tapping `Settings` dismisses the drawer and opens `SettingsView`.

### US2 — Rename `Home` to `Notes` on Mac & iPad (P1)
- In the Mac/iPad sidebar (`WorkspaceSidebarOutlineView`), the first top-level item previously labeled `Home` is labeled `Notes` (keeping `rootIcon` when set, falling back to `doc.text` or `house` — using `doc.text` to match the iPhone `Notes` tab).
- In `SpitiCommands.swift`, the `⌘1` menu command is labeled `Notes` instead of `Home`.
- Existing Mac/iPad sidebar functionality (multi-selection, drag-and-drop reparenting/pinning, context menus, back/forward history, breadcrumbs) remains intact.

### US3 — Single Tree Rendering Implementation (P2)
- `WorkspaceTreeSheetView` is replaced by `WorkspaceSidebarDrawerView` (drawer chrome + `WorkspaceSidebarOutlineView` + `WorkspaceScopeTitleButton`).
- No duplicated SwiftUI `List` tree flattening or custom `.insetGrouped` tree rows remain.

## Boundaries & Constraints
- No changes to data storage, sync protocol, permissions, or Markdown format.
- iOS 17.5+ and Mac Catalyst 14.5+ deployment targets preserved.
- Compact iPhone keeps its 5-tab `TabView` (`Notes`, `Todos`, `Calendar`, `Contacts`, `Search`).
