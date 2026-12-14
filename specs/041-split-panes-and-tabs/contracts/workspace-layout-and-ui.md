# UI & Persistence Contracts: Split Panes and Workspace Tabs

**Feature**: `041-split-panes-and-tabs` | **Date**: 2026-12-14

## 1. Native UI Surface Contracts (`apps/ios/`)

Every Mac Catalyst UI surface introduced or modified by this feature MUST use real native SwiftUI/UIKit platform classes and include a positive runtime UIKit hierarchy test mounting the view in `UIHostingController`.

| Surface | Platform Scope | Native Platform Class(es) | Guardrail / Behavior Contract | Positive Runtime UIKit Hierarchy Test |
| --- | --- | --- | --- | --- |
| Workspace Split Root | Mac Catalyst + iPad | `SwiftUI.NavigationSplitView` | Single-tab single-pane renders the exact existing `NavigationStack` detail column with zero added chrome. | Existing `WorkspaceSplitView` tests + single-pane hierarchy test asserting 1 `UINavigationBar` and 0 tab-strip `UICollectionView`s. |
| Recursive Split Pane Container & Leaf Panes | Mac Catalyst (`>= 2` panes) | Each leaf wrapped in `SwiftUI.NavigationStack` (producing real `UINavigationBar` + `.toolbar` + `Menu` + `Button`); separator is native `SwiftUI.Divider()`. | No hand-rolled header bar; no `.ultraThinMaterial`/`.thinMaterial`. Each leaf's `.toolbar` renders title/context, Edit/Done, `[...]` `Menu`, and Close Pane `Button`. | Mount 2-pane and 3-pane `WorkspaceSplitTreeView` in `UIHostingController`; assert `>= 2` (or `>= 3`) `UINavigationBar` instances exist in the live UIKit view tree. |
| Draggable Split Divider Handle | Mac Catalyst (`>= 2` panes) | `SplitDividerHandleView: UIViewRepresentable` hosting a `UIView` with `UIPanGestureRecognizer` and `UIPointerInteraction`. | Enforces `minPaneWidth = 280`, `minPaneHeight = 200`; exposes native horizontal/vertical resize pointer cursor on hover; accessible via VoiceOver adjustable actions. | Mount 2-pane `WorkspaceSplitTreeView` in `UIHostingController`; assert a `UIView` with an attached `UIPanGestureRecognizer` and `UIPointerInteraction` exists in the live view tree. |
| Workspace Tab Strip | Mac Catalyst (`>= 2` tabs) | `WorkspaceTabStripView: UIViewRepresentable` inside `.safeAreaBar(edge: .top)` hosting a horizontal `UICollectionView` (`UICollectionViewCompositionalLayout`) with `UICollectionViewCell` (`UIListContentConfiguration` / `UIBackgroundConfiguration`), native `UIButton` (`UIButton.Configuration.plain()`) close control, native `UIContextMenuConfiguration`, and native SwiftUI `Button` (`plus`, `.buttonStyle(.borderless)`). | Hidden completely when `tabs.count <= 1`. No custom `.ultraThinMaterial` chrome or hand-rolled `HStack` button strip. | Mount 2-tab `WorkspaceTabStripView` in `UIHostingController`; assert `UICollectionView` with `numberOfItems(inSection: 0) == 2` exists in the live view tree. |
| Sidebar & Note Link Split Context Menus | Mac Catalyst | Native `UIContextMenuConfiguration` + `UIAction` in `WorkspaceSidebarOutlineView`; native SwiftUI `.contextMenu` + `Button` on note links. | Adds `Open in Split Right`, `Open in Split Below`, `Open in New Tab` actions. | Unit/UI test verifying `UIAction` titles and dispatch callbacks to `WorkspaceLayoutController`. |
| Mac Menu Bar Commands | Mac Catalyst | Native SwiftUI `Commands` (`CommandMenu` / `CommandGroup`) + `.keyboardShortcut(...)` in `SpitiCommands.swift`. | `⌘T`, `⌘D`, `⇧⌘D`, `⌘W`, `⌥⌘Arrow`, `⇧⌘[`, `⇧⌘]`; preserves `⌘1`–`⌘3`, `⌘[`/`⌘]`, `⌘O`, `⌘K`, `⌘N`. | Command dispatch unit tests verifying routing to `WorkspaceLayoutController` and non-collision with existing shortcuts. |

## 2. Keyboard Shortcut Contract (Mac Catalyst)

| Action | Shortcut | Behavior |
| --- | --- | --- |
| New Tab | `⌘T` | Creates a new tab rooted at Home and activates it. |
| Split Vertically (Right) | `⌘D` | Splits active pane left/right (opening same item, or Home for empty draft) if size allows; focuses new pane. |
| Split Horizontally (Below) | `⇧⌘D` | Splits active pane top/bottom if size allows; focuses new pane. |
| Close Pane / Tab | `⌘W` | Closes active pane if `paneCount > 1`; closes active tab if `paneCount == 1 && tabs.count > 1`; passes through to window close if `1 tab × 1 pane`. |
| Focus Pane Left / Right / Up / Down | `⌥⌘Left` / `Right` / `Up` / `Down` | Moves active pane focus spatially using live pane frames. |
| Previous / Next Tab | `⇧⌘[` / `⇧⌘]` | Cycles active tab backward / forward (when `tabs.count > 1`). |
| Back / Forward (existing) | `⌘[` / `⌘]` | Steps active pane's independent navigation history. |
| Home / Agent / Search (existing) | `⌘1` / `⌘2` / `⌘3` | Navigates the active pane to Home / Agent / Search. |
| Quick Open / Search / New Note (existing) | `⌘O` / `⌘K` / `⌘N` | Opens or creates target in the active pane. |

## 3. Local Persistence Contract (`<rootDirectory>/workspace-layout.json`)

```json
{
  "activeTabID": "11111111-1111-1111-1111-111111111111",
  "tabs": [
    {
      "activePaneID": "22222222-2222-2222-2222-222222222222",
      "id": "11111111-1111-1111-1111-111111111111",
      "root": {
        "axis": "vertical",
        "first": {
          "id": "22222222-2222-2222-2222-222222222222",
          "kind": "leaf",
          "selection": { "kind": "note", "path": "projects/kitchen.md" }
        },
        "id": "33333333-3333-3333-3333-333333333333",
        "kind": "split",
        "ratio": 0.5,
        "second": {
          "axis": "horizontal",
          "first": {
            "id": "44444444-4444-4444-4444-444444444444",
            "kind": "leaf",
            "selection": { "kind": "savedView", "id": "default-todos" }
          },
          "id": "55555555-5555-5555-5555-555555555555",
          "kind": "split",
          "ratio": 0.5,
          "second": {
            "id": "66666666-6666-6666-6666-666666666666",
            "kind": "leaf",
            "selection": { "kind": "agent" }
          }
        }
      }
    }
  ],
  "version": 1
}
```

- File protection: `.atomic` + `.completeFileProtection`.
- Scope: Local device only, per household group directory (never synced).
- Forward/corruption safety: Unknown `version` or invalid JSON falls back to a clean single-tab, single-pane `.home` layout without throwing to the user.
