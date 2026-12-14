# Quickstart Validation Guide: Split Panes and Workspace Tabs

**Feature**: `041-split-panes-and-tabs` | **Date**: 2026-12-14

## Prerequisites

- macOS with Xcode installed (targeting iOS 26.0+ / Mac Catalyst, per `apps/ios/project.yml`).
- `xcodegen` installed (`brew install xcodegen`).
- Repository root: `/Users/pablofernandez/Work/household`.

## 1. Project Generation & Guardrails

Regenerate the Xcode project after adding new Swift files and verify all iOS guardrails pass:

```sh
xcodegen generate --spec apps/ios/project.yml
python3 apps/ios/scripts/check-ios-guardrails.py
```

**Expected**: Exit code `0`, zero violations (`no-ios-availability-guard`, `no-custom-material-chrome`, `pbxproj-in-sync`, etc.).

## 2. Unit & Runtime UIKit Hierarchy Tests (`SpitiTests`)

Run the Mac Catalyst / iOS unit test suite (including `WorkspaceLayoutTests` and `WorkspaceSplitHierarchyTests`):

```sh
xcodebuild test \
  -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -only-testing:SpitiTests/WorkspaceLayoutTests \
  -only-testing:SpitiTests/WorkspaceSplitHierarchyTests
```

**Expected**:
- All split-tree operations (vertical split, horizontal split, recursive nesting, ratio clamping, minimum-size rejection, spatial focus, close pane/tab collapse, path remapping on move/rename, fallback on delete/Agent disable, per-group JSON round-trip and corrupt-file recovery) pass.
- Runtime UIKit hierarchy tests verify:
  - 1 tab × 1 pane mounts with zero tab-strip `UICollectionView` and zero extra pane `UINavigationBar`s.
  - 2-pane and 3-pane layouts mount with `>= 2` / `>= 3` live `UINavigationBar` instances and live `UIView` divider handles carrying `UIPanGestureRecognizer` + `UIPointerInteraction`.
  - 2-tab strip mounts a live `UICollectionView` with `numberOfItems(inSection: 0) == 2`.
- Same-note live sync test verifies edits in Pane 1 appear in Pane 2 on `revisionTick` without losing keystrokes or resetting Pane 1's state, and flush-on-focus-change commits pending debounced edits.

## 3. Existing Single-Pane & iPhone/iPad Regression Check

Run the full `SpitiTests` suite on both Mac Catalyst and an iOS Simulator:

```sh
xcodebuild test \
  -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -destination 'platform=macOS,variant=Mac Catalyst'
```

**Expected**: All existing tests (`SegmentedEditorTests`, `WorkspaceStoreTests`, etc.) pass with zero regressions.

## 4. End-to-End Mac Catalyst Interactive Verification

Launch the Mac Catalyst build with synthetic data and verify the 5 user stories from [spec.md](spec.md):

1. **Single-pane baseline**: Launch app → verify zero tab strip and zero extra pane header chrome.
2. **Recursive H+V splits & resizing**: Press `⌘D` (vertical split), then `⇧⌘D` (horizontal split on right pane) → verify 3 panes; drag both dividers → verify smooth resize and minimum size clamping.
3. **Multi-item focus & navigation**: Focus each pane with `⌥⌘Arrow` or click → open Todos in pane 1, a note in pane 2, Agent in pane 3; verify sidebar highlight tracks active pane and `⌘[` / `⌘]` navigates only the active pane; right-click a sidebar item → `Open in Split Right` / `Open in New Tab`.
4. **Same-note live sync**: Open the same note in two panes, edit prose and toggle a checkbox in the focused pane → verify the second pane updates live within 1 second with no cursor jump in the focused pane.
5. **Tabs & persistence**: Press `⌘T`, split the second tab, switch tabs with `⇧⌘[` / `⇧⌘]`, quit and relaunch (and switch household groups and back) → verify full layout restores cleanly; close panes/tabs with `⌘W` back to 1 tab × 1 pane → verify tab strip and pane headers disappear.
