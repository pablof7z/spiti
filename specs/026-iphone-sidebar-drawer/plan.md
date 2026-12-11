# Implementation Plan: iPhone Sidebar Drawer & Shared Outline View

**Branch**: `026-iphone-sidebar-drawer` | **Date**: 2026-12-11 | **Spec**: [spec.md](spec.md)

## Summary

Unify tree rendering across Mac, iPad, and iPhone by parameterizing `WorkspaceSidebarOutlineView` with a `mode` (`fullSidebar` vs `compactDrawer`), renaming the Mac/iPad `Home` sidebar item and command to `Notes`, and replacing the iPhone `.sheet` (`WorkspaceTreeSheetView`) with a left slide-over drawer (`WorkspaceSidebarDrawerView`) overlaid above `compactTabView`.

## Technical Context

- **Language / Frameworks**: Swift 5, SwiftUI + UIKit (`UICollectionView`, `UICollectionLayoutListConfiguration(appearance: .sidebar)`), Mac Catalyst 14.5+, iOS 17.5+
- **Project Generation**: `apps/ios/project.yml` -> `xcodegen generate --spec apps/ios/project.yml`
- **Tests**: `SpitiTests` (unit tests), `SpitiUIReviewTests` (UI automation on iOS simulator)

## Constitution Check

- **I. Household Control**: UI-only navigation change; no automation or permission boundary changes.
- **II. Privacy by Default**: No new data collection, network calls, or logs.
- **III. Clear App Ownership**: Removes duplicated tree rendering code (`WorkspaceTreeSheetView`) in favor of one shared `WorkspaceSidebarOutlineView`.
- **IV. Reliable and Reversible Changes**: Existing note creation/pinning/deletion actions reuse `WorkspaceStore` confirmation dialogs and undo-safe paths.
- **V. Verification on Real Workflows**: Verified via unit tests (`SpitiTests`), simulator build/screenshot check, and physical deployment to Pablo's iPhone and Mac.

## Design & Architecture

### 1. Parameterize `WorkspaceSidebarOutlineView`
- Add `enum WorkspaceSidebarMode: Equatable { case fullSidebar, compactDrawer }` (default `.fullSidebar`).
- In `.fullSidebar` (Mac/iPad):
  - Top section renders `[.home, .agent, .calendar, .todos, .contacts, .search]`.
  - `.home` cell title changes from `"Home"` to `"Notes"` (default system image `"doc.text"` when `rootIcon == nil`, keeping `accessibilityIdentifier = "sidebar-home"` for backward compatibility or updating cleanly alongside tests).
  - `allowsMultipleSelection = true`, drag-and-drop enabled.
- In `.compactDrawer` (iPhone):
  - `Section.top` is omitted completely — `desiredSections` contains only `.pinned` (when `!pinnedItems.isEmpty`) and `.notes`.
  - `allowsMultipleSelection = false`.
  - `dragInteractionEnabled = false` so touch scrolling and horizontal drawer-dismiss pan gestures never fight accidental drag initiation.
  - Selecting a pinned item or note triggers `onOpenPinned` / `onSelect` (which sets `activeScopePath` and dismisses the drawer).
  - Tapping a disclosure chevron expands/collapses children in place without dismissing the drawer.
  - Context menus (`Pin`/`Unpin`, `New note in…`, `Expand`/`Collapse`, `Delete`) work in drawer mode too.
  - `SidebarTreeGuidesOverlayView` and `treeGuideMetrics` work identically on iPhone and iPad/Mac.

### 2. Left Slide-Over Drawer (`WorkspaceSidebarDrawerView`)
- Replace `WorkspaceTreeSheetView.swift` with `WorkspaceSidebarDrawerView.swift` (keeping `WorkspaceScopeTitleButton` in the same file so all callers keep working cleanly).
- Drawer presentation in `WorkspaceRootView`:
  - Overlay `WorkspaceSidebarDrawerOverlay` on top of `compactTabView` (covering the tab bar as well, just like Notion/Obsidian/ChatGPT on iOS).
  - Backdrop: translucent black (`Color.black.opacity(0.32 * progress)`), tap to dismiss.
  - Panel: leading-aligned, width `min(max(screenWidth * 0.84, 280), 330)`, full height, `.regularMaterial` / system grouped/sidebar surface with subtle trailing hairline border and shadow.
  - Interactive horizontal drag gesture on the drawer (and backdrop) to scrub-close with velocity/distance threshold, animated with `.spring(response: 0.32, dampingFraction: 0.88)` (or instant when `accessibilityReduceMotion` is true).
  - Subtle left-edge swipe gesture on compact root screens (only when `homeNavPath.isEmpty` / top of stack so it never conflicts with iOS's native interactive pop back gesture!).
  - Top header inside drawer: tappable workspace/group title button (shows active household name + subtle root indicator when scoped to a child page; tapping resets scope to `/README.md` and closes the drawer).
  - Body: `WorkspaceSidebarOutlineView(mode: .compactDrawer, ...)`.
  - Bottom footer: pinned profile avatar + display name + active group + `Settings` gear button (`tree-sheet-settings-button` accessibility ID preserved for UI tests) blending into the drawer material.

### 3. Command & Spec Updates
- Update `SpitiCommands.swift`: `Button("Notes")` for `⌘1`.
- Update `apps/ios/DESIGN.md`: document the compact iPhone slide-over drawer reusing `WorkspaceSidebarOutlineView`, omission of `Home`/`Agent` in compact drawer, and `Home` → `Notes` rename on Mac/iPad.
- Update `apps/ios/SpitiTests` and `apps/ios/SpitiUIReviewTests` for the drawer and `Notes` rename.
- Regenerate `apps/ios/Spiti.xcodeproj` via `xcodegen generate --spec apps/ios/project.yml`.
