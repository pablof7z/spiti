# Phase 0 Research: Split Panes and Workspace Tabs

**Feature**: `041-split-panes-and-tabs` | **Date**: 2026-12-14

## Decisions

### 1. Recursive Split Tree Representation & Layout Container
- **Decision**: Model each tab's pane layout as a recursive binary tree (`SplitNode` with `.leaf(WorkspacePaneState)` and `.split(id: UUID, axis: SplitAxis, ratio: Double, first: SplitNode, second: SplitNode)`). Render the tree in Mac Catalyst using a dedicated SwiftUI `WorkspaceSplitTreeView` that computes exact child frames from available geometry, clamping ratios to enforce `minPaneWidth = 280` and `minPaneHeight = 200`, paired with a native `SwiftUI.Divider()` and a `UIViewRepresentable` drag handle (`SplitDividerHandleView`) backed by `UIPanGestureRecognizer` and `UIPointerInteraction`.
- **Rationale**: SwiftUI's `HSplitView` and `VSplitView` are native macOS-AppKit-only and unavailable under Mac Catalyst (iOS 26 SDK). `UISplitViewController` only supports 2–3 horizontal columns and cannot nest horizontal and vertical splits. A recursive binary tree with `UIPanGestureRecognizer` + `UIPointerInteraction` provides authentic macOS resize cursors, smooth dragging, exact minimum-size clamping, and zero dependency on private APIs.
- **Alternatives considered**:
  - `UISplitViewController`: Rejected — cannot represent horizontal splits or arbitrary recursive nesting.
  - `DragGesture` on a pure SwiftUI `Color.clear` overlay: Rejected — lacks native `UIPointerInteraction` resize cursors on Mac Catalyst and cannot be positively verified as a UIKit gesture/pointer control in hierarchy tests.

### 2. Per-Pane Chrome & Native Navigation Bars
- **Decision**: Keep single-tab, single-pane mode 100% identical to today (one `NavigationStack` directly inside `NavigationSplitView`'s `detail:`, promoting its `.toolbar` into the window titlebar). When a tab has 2+ panes, render each leaf pane inside its own `NavigationStack` with `.navigationBarTitleDisplayMode(.inline)` and native `.toolbar` items (compact title/breadcrumb, Edit/Done, `[...]` `Menu`, and Close Pane `Button`). Subtle active-pane focus is indicated using a 1.5pt `Color.accentColor` border (or system separator when unfocused) on the leaf container—no custom material chrome.
- **Rationale**: Every existing Spiti+ detail screen (`WorkspaceDocumentScreen`, `SavedViewDetailView`, `WorkspaceSearchView`, `AgentSessionsView`) already declares its actions via SwiftUI `.toolbar`. Wrapping each split leaf in its own `NavigationStack` gives every pane a real native `UINavigationBar` without duplicating toolbar logic, avoids `.ultraThinMaterial`/`.thinMaterial` custom chrome (`no-custom-material-chrome` guardrail), and ensures zero visual collision between sibling panes.
- **Alternatives considered**:
  - Custom `HStack` header bar per pane with `.ultraThinMaterial`: Rejected — violates `no-custom-material-chrome` and duplicates native `.toolbar` controls as a hand-rolled nav bar mimic.
  - Single shared window toolbar only (no per-pane header): Rejected — makes it unclear which item is in each pane, hides inactive panes' Edit/Done or close buttons, and breaks per-pane `[...]` menus.

### 3. Workspace Tab Strip on Mac Catalyst
- **Decision**: Render the Mac workspace tab strip inside `.safeAreaBar(edge: .top)` (hidden completely when `tabs.count <= 1`) using a real UIKit `UICollectionView` (`WorkspaceTabStripView: UIViewRepresentable`) with a horizontal single-row `UICollectionViewCompositionalLayout`, `UICollectionViewListCell` / `UICollectionViewCell` with `UIBackgroundConfiguration` and `UIListContentConfiguration`, a native `UIButton` (`UIButton.Configuration.plain()`, `xmark`) close button per tab, native `UIContextMenuConfiguration` (`Close Tab`, `Close Other Tabs`), and a trailing native SwiftUI `Button` (`plus`, `.buttonStyle(.borderless)`) to open a new tab.
- **Rationale**: Mirrors Spiti+'s existing `WorkspaceSidebarOutlineView` (`UICollectionView` + `UIViewRepresentable`) and `.safeAreaBar(edge: .top)` pattern in `WorkspaceSplitView.swift`. Avoids a hand-rolled `HStack` of custom-styled buttons pretending to be a tab strip, natively supports horizontal scrolling when many tabs are open, supports native right-click context menus, and is verifiable in runtime UIKit hierarchy tests (`UICollectionView` present).
- **Alternatives considered**:
  - `UISegmentedControl` / SwiftUI `Picker(.segmented)`: Rejected — cannot display per-tab close (`×`) buttons, right-click context menus, or horizontal overflow scrolling.
  - Pure SwiftUI `HStack` + custom `ButtonStyle` tab pills: Rejected — hand-rolled mimic of a native collection/tab bar.

### 4. Same-Note Live Sync & Collaborator Presence Across Panes
- **Decision**: Reuse `SegmentedNoteEditor`'s existing `bodyText` observation (`SegmentedNoteEditor.swift#L526-L530`), where editing in Pane A persists via `WorkspaceStore.edit` (`180ms` debounce) and increments `store.revisionTick`, causing Pane B (whose `session.persistedBody != newValue`) to call `session.loadFromBody(newValue)` with preserved block IDs while Pane A (whose `session.persistedBody == newValue`) keeps its cursor untouched. Add two focused safeguards:
  1. Register a per-pane flush callback (`EditorFlushHandle`) with the layout controller so switching pane focus, closing a pane, switching tabs, or switching groups immediately flushes any pending debounced edit in the outgoing pane before the incoming pane can mutate the same file.
  2. Scope `WorkspaceStore.visibleNoteStack` / `WorkspaceSyncCoordinator` active-note presence updates to the **focused pane only** (only the active pane registers as the active presence note; unfocused panes remain subscribed to `store.revisionTick` for live display updates without broadcasting competing presence).
- **Rationale**: Leverages the existing single source of truth (`WorkspaceStore`) without inventing a parallel CRDT or shared-session coupling layer, prevents keystroke loss when jumping rapidly between two panes showing the same note, and guarantees accurate collaborator presence.
- **Alternatives considered**:
  - Sharing one `SegmentedEditorSession` instance across two panes: Rejected — `SegmentedEditorSession` owns per-view focus (`focusedItemID`, `focusedProseID`, `proseFocusTokens`), so sharing one session across two mounted views would fight over focus and scroll position.

### 5. Local Per-Group Persistence
- **Decision**: Create `WorkspaceLayoutStore` following the exact atomic file pattern of `PersonalViewsStore` (`apps/ios/Spiti/PersonalViewsStore.swift`), writing `<rootDirectory>/workspace-layout.json` with `.atomic` and `.completeFileProtection` (strictly local to the device, never synced via `notes-peer`). Store a versioned `WorkspaceLayoutSnapshot` (`version: Int = 1`) containing `tabs`, `activeTabID`, and each tab's `root: SplitNode` and `activePaneID`. On load (or group switch), validate every leaf's selection against the loaded `WorkspaceStore` (falling back deleted notes/Saved Views or disabled Agent to `.home`). Debounce divider-drag persistence slightly (`250ms`) while persisting structural changes (open/close tab, split/close pane, navigate) immediately.
- **Rationale**: `PersonalViewsStore` and `SeenChangeStore` already live in `<rootDirectory>` per household group, giving automatic per-group isolation, atomic crash-safe writes, and zero leakage into household sync.
- **Alternatives considered**:
  - `UserDefaults`: Rejected — harder to keep strictly isolated per group workspace directory and inconsistent with `PersonalViewsStore` / `RecentSearchesStore`.

### 6. Keyboard Shortcuts & Menu Commands
- **Decision**: Extend `WorkspaceCommandActions` and `SpitiCommands` (`apps/ios/Spiti/SpitiCommands.swift`) on Mac Catalyst with:
  - `New Tab` (`⌘T`)
  - `Split Vertically` (`⌘D`)
  - `Split Horizontally` (`⇧⌘D`)
  - `Close Pane` / `Close Tab` (`⌘W` — enabled when `tabs.count > 1` or `activeTab.paneCount > 1`; falls through to standard window close when 1 tab × 1 pane)
  - `Focus Pane Left / Right / Up / Down` (`⌥⌘Left` / `Right` / `Up` / `Down`)
  - `Previous Tab` (`⇧⌘[`), `Next Tab` (`⇧⌘]`)
  - Preserve existing `⌘1` (Home), `⌘2` (Agent), `⌘3` (Search), `⌘[` (Back), `⌘]` (Forward), `⌘O` (Quick Open), `⌘K` (Search), `⌘N` (New Note) operating on the focused pane.
- **Rationale**: Matches iTerm2's primary muscle memory (`⌘T`, `⌘D`, `⇧⌘D`, `⌘W`, `⌥⌘Arrow`) without breaking any existing Spiti+ shortcuts.
