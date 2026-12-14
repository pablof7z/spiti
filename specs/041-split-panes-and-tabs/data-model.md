# Data Model: Split Panes and Workspace Tabs

**Feature**: `041-split-panes-and-tabs` | **Date**: 2026-12-14

## Core Types (`WorkspaceLayoutModels.swift`)

### `SplitAxis`
```swift
enum SplitAxis: String, Codable, Equatable, Hashable, Sendable {
    /// Side-by-side panes (vertical divider line, iTerm2 `⌘D`).
    case vertical
    /// Stacked top-and-bottom panes (horizontal divider line, iTerm2 `⇧⌘D`).
    case horizontal
}
```

### `SplitDirection` (Spatial Focus Navigation)
```swift
enum SplitDirection: Equatable, Hashable, Sendable {
    case left, right, up, down
}
```

### `PersistedPaneSelection`
Codable projection of `WorkspaceSidebarSelection` (excludes transient `.newDraft` unless committed; restores `.newDraft` as `.home` on relaunch):
- `case home`
- `case agent`
- `case savedView(id: String)`
- `case search`
- `case note(path: String)`

### `WorkspacePaneState`
Represents a single leaf pane inside a tab's split tree.
- `id: UUID` — stable identity for SwiftUI view identity, focus tracking, and flush-handle registration.
- `selection: WorkspaceSidebarSelection` — current root item displayed in this pane (`.home`, `.note(path:)`, `.savedView(id:)`, `.search`, `.agent`, `.newDraft(directory:)`).
- `detailNavPath: [WorkspaceDestination]` — ephemeral in-pane pushed navigation stack (not persisted across launches).
- `agentNavPath: [AgentSessionsView.AgentSessionRoute]` — ephemeral in-pane Agent session route stack.
- `history: [WorkspaceSidebarSelection]` — per-pane Back/Forward history stack (default `[selection]`).
- `historyIndex: Int` — current pointer into `history` (`0 <= historyIndex < history.count`).
- `pendingAutoFocusPath: String?` — ephemeral auto-focus hint for newly created notes in this pane.

### `SplitNode`
Recursive binary tree (`indirect enum SplitNode: Equatable, Identifiable`):
- `case leaf(WorkspacePaneState)`
- `case split(id: UUID, axis: SplitAxis, ratio: Double, first: SplitNode, second: SplitNode)`

**Invariants**:
1. Every `SplitNode` contains at least one `.leaf`.
2. Every `leaf.id` and `split.id` is unique within a `WorkspaceTab`.
3. `ratio` is always clamped to `[0.15, 0.85]` in model state and further clamped at layout time by minimum readable pane dimensions (`minPaneWidth = 280`, `minPaneHeight = 200`).
4. Closing a leaf replaces its parent `.split` with the surviving sibling subtree (never leaves a 1-child `.split`).
5. Splitting a leaf replaces that `.leaf(existing)` with `.split(id: UUID(), axis: axis, ratio: 0.5, first: .leaf(existing), second: .leaf(newPane))` and focuses `newPane.id`.

### `WorkspaceTab`
- `id: UUID` — stable tab identifier.
- `root: SplitNode` — root of this tab's recursive split tree.
- `activePaneID: UUID` — must always match a `.leaf` ID inside `root`.
- Computed `paneCount: Int` — count of leaves in `root`.
- Computed `activePane: WorkspacePaneState` — leaf matching `activePaneID` (fallback: first leaf).
- Computed `displayTitle(using store: WorkspaceStore) -> String` — active pane's item title (e.g., note title, Saved View title, `"Home"`, `"Agent"`, `"Search"`), with pane count badge/suffix when `paneCount > 1` (e.g. `"Kitchen (3)"` or trailing count).

### `WorkspaceLayoutSnapshot` (Persisted Schema)
Stored locally per household group in `<rootDirectory>/workspace-layout.json`:
- `version: Int = 1`
- `activeTabID: UUID`
- `tabs: [PersistedWorkspaceTab]`
  - `id: UUID`
  - `activePaneID: UUID`
  - `root: PersistedSplitNode` (`.leaf(id: UUID, selection: PersistedPaneSelection)` or `.split(id: UUID, axis: SplitAxis, ratio: Double, first: PersistedSplitNode, second: PersistedSplitNode)`)

## Controller & Store (`WorkspaceLayoutController.swift`, `WorkspaceLayoutStore.swift`)

### `WorkspaceLayoutController` (`@MainActor @Observable` or `ObservableObject`)
Single owner of Mac tab and split-pane state for the active `WorkspaceStore`:
- **State**: `tabs: [WorkspaceTab]`, `activeTabID: UUID`, `paneFlushHandles: [UUID: () -> Void]`.
- **Single-pane fast check**: `var isSingleTabSinglePane: Bool { tabs.count == 1 && activeTab.paneCount == 1 }`.
- **Mutations**:
  - `splitActivePane(axis: SplitAxis, opening target: WorkspaceSidebarSelection? = nil, availableSize: CGSize? = nil) -> Bool` — validates minimum size budget (when `availableSize` is provided) before splitting; flushes outgoing pane; focuses new pane; persists.
  - `closeActivePaneOrTab() -> Bool` — returns `true` if a pane or tab was closed, `false` if at 1 tab × 1 pane (caller defers to standard window close). Flushes closing pane first.
  - `closePane(id: UUID)` / `closeTab(id: UUID)` / `closeOtherTabs(keeping id: UUID)`.
  - `createTab(opening target: WorkspaceSidebarSelection = .home)`.
  - `selectTab(id: UUID)` / `selectAdjacentTab(delta: Int)` (wraps cleanly).
  - `focusPane(id: UUID)` — flushes outgoing pane, updates `activePaneID`.
  - `focusPane(in direction: SplitDirection, rects: [UUID: CGRect])` — computes spatial neighbor from live leaf frames (preferring overlapping projection along the perpendicular axis and shortest edge distance), flushes outgoing pane, focuses target.
  - `updateSplitRatio(splitID: UUID, ratio: Double)` — updates ratio in memory immediately and schedules debounced persistence (`250ms`).
  - `navigateActivePane(to selection: WorkspaceSidebarSelection, recordHistory: Bool = true)` / `goBackInActivePane()` / `goForwardInActivePane()`.
  - `remapMovedPaths(_ pathMapping: [String: String])` — updates every leaf across all tabs whose `.note(path:)` moved/renamed.
  - `handleDeletedNotes(_ deletedPaths: Set<String>)` / `handleDeletedSavedView(id: String)` / `handleAgentDisabled()` — replaces affected leaves across all tabs with `.home`.
  - `sanitizeAgainstStore(_ store: WorkspaceStore, agentEnabled: Bool)` — run on restore to replace missing notes, deleted Saved Views, or disabled Agent with `.home`.
  - `flushAllPanes()` — invoked before group switch or app background/termination.

### `WorkspaceLayoutStore`
- File path: `<groupRootDirectory>/workspace-layout.json`.
- Atomic write with `.completeFileProtection`, JSON pretty-printed with sorted keys.
- Corrupt or unreadable files safely return `nil` (controller initializes a clean single-tab, single-pane `.home` layout).
- Never touched by `notes-peer` sync.
