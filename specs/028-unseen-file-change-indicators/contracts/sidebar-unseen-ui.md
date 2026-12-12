# Contract: Sidebar File Tree Unseen Indicator UI

**Feature**: `028-unseen-file-change-indicators`  
**Owner**: `apps/ios/Spiti/{WorkspaceSidebarTree.swift, WorkspaceSidebarOutlineView.swift, WorkspaceSplitView.swift, WorkspaceSidebarDrawerView.swift, WorkspaceStore.swift, WorkspaceViews.swift, SpitiApp.swift}`

## 1. Inputs to `WorkspaceSidebarOutlineView`

Add three lightweight parameters to `WorkspaceSidebarOutlineView` (and `WorkspaceSidebarOutlineController.update(...)`):

- `unseenPaths: Set<String>` — normalized note paths currently marked unseen on this device.
- `hasUnseenContacts: Bool` — `true` when any contact note (`isContact`) is in `unseenPaths`.
- `onMarkSeen: ([String]) -> Void` — callback invoked when the user triggers `"Mark as Seen"` or `"Mark All as Seen"` from a row's context menu.

## 2. Performance Contract (`sidebarRevisionTick`)

- Updating `WorkspaceStore.unseenPaths` MUST NOT increment `WorkspaceStore.sidebarRevisionTick` and MUST NOT trigger `WorkspaceSidebarTree.build(...)`.
- `WorkspaceSidebarOutlineController.update(...)` diffs the newly computed `unseenKindByNodeID` (plus `.home`, `.contacts`, and `.pinned(path)` unseen states) against the previous snapshot and calls `reconfigureItems` **only** on rows whose unseen kind changed.

## 3. Visual & Layout Contract (`WorkspaceSidebarTreeCell` & Drawer Header)

1. **Placement**: Render the unseen indicator as a trailing `UICellAccessory.CustomViewConfiguration(placement: .trailing(displayed: .always))`.
   - When a row also has a trailing disclosure caret (`hasChildren == true`), place the unseen indicator accessory **to the left of** the disclosure caret so all carets stay vertically aligned down the trailing edge.
   - When a row is a leaf (`hasChildren == false`) and has `.direct` or `.descendant` (hidden checklist leaf) unseen changes, place the unseen indicator as the sole trailing accessory.
   - When `unseenKind == .none`, omit the indicator accessory completely (`accessories` matches existing behavior).
2. **Row Coverage**:
   - `.note(id)`: `.direct` if the note itself is unseen; `.descendant` if not directly unseen, has an unseen visible descendant or hidden unseen path under `childDirectory/` (e.g. checklist leaf `path1/list/item1.md`), AND either the node is collapsed or has no visible children.
   - `.pinned(path)`: `.direct` whenever `unseenPaths` contains `path` (case-insensitive).
   - `.home` (`.fullSidebar`) and workspace title header (`WorkspaceSidebarDrawerOverlay` `.compactDrawer`): `.direct` whenever `unseenPaths` contains `"readme.md"`.
   - `.contacts` (`.fullSidebar`): `.descendant` whenever `hasUnseenContacts == true`.
3. **Appearance**:
   - `.direct`: Subtle 7 pt filled circle using `UIColor.tintColor` (adapts automatically to Light, Dark, and Increase Contrast).
   - `.descendant`: Subtle 6 pt hollow ring (`1.5 pt` stroke in `UIColor.tintColor.withAlphaComponent(0.75)`) so it is visually quieter and distinct from `.direct` without relying on color alone.
   - No custom `.ultraThinMaterial` or `.thinMaterial` chrome; no `#available` guards.

## 4. Accessibility Contract

- `cell.accessibilityValue`:
  - `.direct`: append `"Unread changes"` (comma-separated after any existing level/expansion summary).
  - `.descendant`: append `"Contains unread changes"`.
  - `.none`: unchanged from existing value.
- Indicator view itself sets `isAccessibilityElement = false` so VoiceOver reads the row once with its semantic state rather than trapping focus on a decorative dot.
- `cell.accessibilityCustomActions`: include `"Mark as Seen"` / `"Mark All as Seen"` when applicable.

## 5. Context Menu Contract

- On a `.note(id)`, `.pinned(path)`, or `.home` row with `.direct` unseen state: add `"Mark as Seen"` (`UIImage(systemName: "checkmark.circle")`) calling `onMarkSeen([path])`.
- On a `.note(id)` row whose `unseenSubtreePaths` (including hidden checklist leaf sub-notes under `childDirectory/`) is non-empty: add `"Mark All as Seen"` calling `onMarkSeen(unseenSubtreePaths)`.

## 6. Central Active-View Clear Contract (No Occluded `NavigationStack` Clears)

- `WorkspaceStore` maintains a visibility stack (`visibleNoteStack: [(token: UUID, path: String)]`) and `isAppActive: Bool` (fed from `scenePhase == .active` at `SpitiApp` / `WorkspaceRootView`).
- `activeVisiblePath` is strictly the top entry of `visibleNoteStack` (`visibleNoteStack.last?.path`).
- `WorkspaceDocumentScreen` calls `store.beginViewing(token:path:)` on `.onAppear` and `.onChange(of: activePath)` (regardless of `isLocked`), and `store.endViewing(token:)` on `.onDisappear`. It MUST NOT attach `.onChange(of: store.revisionTick)` to call `markNoteSeen`.
- `WorkspaceStore` calls `markNoteSeen(path: activeVisiblePath)` automatically in exactly three places while `isAppActive == true`:
  1. Inside `beginViewing(token:path:)` for the newly top visible path.
  2. Inside `reload()` for `activeVisiblePath` only.
  3. Inside `setAppActive(true)` for `activeVisiblePath` only.
