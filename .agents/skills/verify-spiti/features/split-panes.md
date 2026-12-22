# Split panes

Mac Catalyst split panes and workspace tabs let a user view and edit multiple notes or Views side by side in a recursive horizontal/vertical split tree without sibling panes losing navigation identity or triggering cross-pane re-render cascades.

## Sub-features

- `split-single-pane-clean` mounts exactly one `UINavigationBar`, zero tab-strip `UICollectionView` instances, and zero split dividers in single-tab, single-pane mode.
- `split-recursive-hierarchy` mounts a real `UINavigationBar` per leaf pane and native `SplitDividerUIView` handles with `UIPanGestureRecognizer` and `UIPointerInteraction` enforcing `280pt × 200pt` minimum pane sizes.
- `split-tab-strip` mounts `WorkspaceTabStripView` backed by a real `UICollectionView`, `WorkspaceTabCollectionViewCell` items, and native `UIButton` close controls when two or more tabs are open.
- `split-sibling-identity` preserves the exact `ObjectIdentifier` of sibling `UINavigationBar` instances when the active pane changes selection or focus.
- `split-scoped-ticks` keeps plain body edits from bumping structural sidebar/link ticks (`todosRevisionTick`, `linkMetadataTick`) so typing in one pane does not cascade re-renders across sibling panes.
- `split-live-sync-and-persistence` live-syncs duplicate views of the same note, flushes on focus/tab change, and persists per-group layout in `<rootDirectory>/workspace-layout.json`.
- `detached-windows` opens any target (note, View, web URL, or quick-action draft) in an independent sidebar-free Mac Catalyst window (`WindowGroup(id: "detached", for: DetachedWindowTarget.self)`) with its own window chrome toolbar, clickable breadcrumbs, independent Properties inspector state, live shared `WorkspaceStore`, and ephemeral layout (`layoutStore: nil`).
- `hover-action-preview` shows a Safari-style floating bottom-leading Liquid Glass pill (`NavigationHoverPreviewPill`, `.allowsHitTesting(false)`) on Mac Catalyst when hovering navigation targets, updating live as modifiers (`⇧`, `⌘`, `⇧⌘`, `⌥⌘`, `⌥`) change and ducking to bottom-trailing when the pointer enters the bottom-leading avoidance zone.

## How to get to it (user POV)

- On Mac Catalyst, press `⌘D` to split vertically (right) or `⇧⌘D` to split horizontally (below), or right-click a sidebar row, link, card, URL property, tab, or Kanban card and choose `Open in Split Right`, `Open in Split Below`, `Open in New Tab`, or `Open in New Window` (or `⌘⌥`-click any link/row, or run `Open in New Window` from Command Palette / note `...` menu).
- Hover any link target on Mac Catalyst to see the floating bottom-leading preview pill immediately, or hover a sidebar row, View/Search row, Todo, Kanban card, or breadcrumb and hold a navigation modifier (`⇧`, `⌘`, `⇧⌘`, `⌥⌘`, `⌥`) to preview the exact open disposition before clicking.
- Press `⌘T` to open a new workspace tab and `⇧⌘[` / `⇧⌘]` to switch tabs; press `⌥⌘Arrow` or click a pane to move focus.
- Drag a divider between panes to resize, and press `⌘W` to close the active pane (collapsing its sibling cleanly) before closing the tab or window.

## Driving it with verify-spiti.sh

Preconditions:

- `.agents/skills/verify-spiti/scripts/verify-spiti.sh doctor` passes with exit code `0`.
- `build/notes-peer/NotesPeer/Package.swift` is present.

- **Run split-panes verification suite.** Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive split-panes --platform ios --config Debug` (and `--platform mac --config Debug` on Mac Catalyst). All `WorkspaceSplitHierarchyTests`, `WorkspaceLayoutTests`, `NavigationHoverPreviewTests`, and `SegmentedEditorTests/testSidebarRevisionTickSkipsPlainBodyEditsAndBumpsOnStructuralChanges` pass (`tests_failed: 0`).
- **Verify sibling `UINavigationBar` structural identity.** Confirm `testSiblingPanePreservesStructuralIdentityWhenActivePaneUpdates` and `testMultiPaneSplitTreeMountsRealNavigationBarsAndNativeDividerHandle` appear in `passed_cases` in `summary.json`.
- **Verify scoped tick isolation and same-note live sync.** Confirm `testSidebarRevisionTickSkipsPlainBodyEditsAndBumpsOnStructuralChanges`, `testSameNoteLiveSyncBetweenTwoEditorSessions`, and `testFlushHandlersInvokedOnFocusChangeCloseAndTabSwitch` appear in `passed_cases` in `summary.json`.
- **Inspect proof artifacts and clean up.** Read `/tmp/verify-spiti-evidence/<timestamp>-split-panes/summary.json`, run `.agents/skills/verify-spiti/scripts/verify-spiti.sh cleanup`, and verify the evidence directory still exists.

## Gotchas

- `workspace-layout.json` is stored locally per household group and is never synced across devices; corrupt layout JSON must fall back cleanly to single-pane Home without crashing (`testPersistenceRoundTripCorruptFallbackAndStoreReconciliation`).
- In single-tab, single-pane mode, the tab strip and divider handles must NOT mount; asserting their presence in single-pane mode is a regression.
- Mac Catalyst `xcodebuild test` runs with `CODE_SIGNING_ALLOWED=NO` when invoked via `--platform mac`; if ad-hoc Catalyst test hosting is blocked by local signing/sandbox settings, run `--platform ios` first and note the Mac Catalyst precondition in the verification report.
