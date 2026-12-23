# Data Model: Reopen Closed Tab (`⇧⌘T`)

## Entities (`apps/ios/Spiti/WorkspaceLayoutModels.swift`)

- **`ClosedTabSnapshot`**:
  - `tab: WorkspaceTab` — sanitized tab memento preserving `id`, `root: SplitNode` (with split ratios), `activePaneID`, and per-leaf `selection`, `webTitle`, `history`, `historyIndex`.
  - `index: Int` — original zero-based index in `tabs`.
- **`ClosedPaneSnapshot`**:
  - `tabID: UUID` — owning tab ID at close time.
  - `pane: WorkspacePaneState` — sanitized pane memento.
  - `siblingAnchorPaneID: UUID` — surviving leaf ID in the sibling subtree of the removed pane's parent split.
  - `axis: SplitAxis` — parent split axis.
  - `placement: SplitPlacement` — `.before` if removed pane was `first`, `.after` if `second`.
  - `ratio: Double` — parent split ratio.
- **`ClosedWorkspaceEntry`**:
  - `.tab(ClosedTabSnapshot)`
  - `.pane(ClosedPaneSnapshot)`
  - `.tabBatch([ClosedTabSnapshot])` — ordered by ascending `index`.

## Invariants
- Every leaf inside a stored `ClosedWorkspaceEntry` satisfies `selection.persistedSelection != .empty` and `!selection.isTransientUpdatePane`, with `pendingAutoFocusPath == nil` and `detailNavPath == []`.
- Per-layout stack depth is bounded to `<= 25` (`WorkspaceLayoutController.maxClosedHistoryCount`).
- Every path remap or note deletion applied to open `tabs` is also applied to all entries in `closedHistoryByLayout`.
