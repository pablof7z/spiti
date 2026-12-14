# Implementation Plan: Split Panes and Workspace Tabs

**Branch**: `041-split-panes-and-tabs` | **Date**: 2026-12-14 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/041-split-panes-and-tabs/spec.md`

## Summary

Add iTerm2-style recursive horizontal and vertical split panes plus workspace tabs to Spiti+ on Mac Catalyst (v1), where each tab owns an independent recursive binary split tree (`SplitNode`) of workspace panes capable of hosting any `WorkspaceSidebarSelection` (Home, notes, Saved Views, Search, Agent, or drafts). Keep single-tab, single-pane mode 100% identical to today (zero added chrome), mount each split pane inside its own native `SwiftUI.NavigationStack` (producing real `UINavigationBar` + `.toolbar` controls without custom material chrome), render the multi-tab strip via a real UIKit `UICollectionView` inside `.safeAreaBar(edge: .top)`, drive draggable dividers with a `UIViewRepresentable` carrying `UIPanGestureRecognizer` + `UIPointerInteraction`, live-sync edits when the same note is open in multiple panes with flush-on-focus-change, and persist tabs and pane layouts locally per household group in `<rootDirectory>/workspace-layout.json`.

## Technical Context

**Language/Version**: Swift 5.0 (Xcode / iOS 26.0 SDK with Mac Catalyst, per `apps/ios/project.yml`)

**Primary Dependencies**: SwiftUI, UIKit (`UICollectionView`, `UICollectionViewCompositionalLayout`, `UICollectionViewCell`, `UINavigationBar`, `UIButton`, `UIContextMenuConfiguration`, `UIPanGestureRecognizer`, `UIPointerInteraction`), `NotesPeer`

**Storage**: Local per-group JSON file `<groupRootDirectory>/workspace-layout.json` written atomically with `.completeFileProtection` (strictly local, never synced via `notes-peer`), matching `PersonalViewsStore`

**Testing**: `XCTest` (`SpitiTests` on Mac Catalyst and iOS Simulator, including positive runtime UIKit hierarchy tests mounting views in `UIHostingController`), `python3 apps/ios/scripts/check-ios-guardrails.py`

**Target Platform**: Mac Catalyst (`#if targetEnvironment(macCatalyst)`) for v1; iPhone and iPad remain single-pane and unchanged

**Project Type**: Native Apple multi-platform app (`apps/ios/Spiti`)

**Performance Goals**: Smooth 60fps divider dragging; same-note live sync across panes within `<1s` (existing `180ms` editor debounce + immediate `revisionTick` propagation); zero single-pane overhead

**Constraints**: Must pass all `apps/ios/scripts/check-ios-guardrails.py` checks (`no-ios-availability-guard`, `no-custom-material-chrome`, `single-codec-boundary`, `pbxproj-in-sync`); minimum readable pane dimensions `280pt × 200pt`; strictly local persistence (no household sync leakage); preserve existing shortcuts (`⌘1`–`⌘3`, `⌘[`/`⌘]`, `⌘O`, `⌘K`, `⌘N`)

**Scale/Scope**: Mac Catalyst workspace layer (`apps/ios/Spiti` + `apps/ios/SpitiTests`); 4 new model/view/store Swift files, targeted updates to 5 existing workspace/command files, and 2 new test suites

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: PASS — No automated agent triggers or external actions added; Agent panes reuse existing group-scoped Agent authentication and pause controls.
- **II. Privacy by Default**: PASS — Persisted tab/pane layout (`workspace-layout.json`) stays strictly local on the user's device with `.completeFileProtection` and is never synced to household peers or external services.
- **III. Clear App Ownership**: PASS — Markdown files remain the single source of truth; tab/pane layout is pure presentation metadata owned by the Mac Catalyst UI layer.
- **IV. Reliable and Reversible Changes**: PASS — Same-note multi-pane editing flushes pending debounced edits on focus/pane/tab/group transitions so keystrokes are never dropped and Markdown is never corrupted; empty drafts are discarded cleanly.
- **V. Verification on Real Workflows**: PASS — Plan includes unit tests for tree/persistence/sync invariants, positive runtime UIKit hierarchy tests in `UIHostingController`, guardrail checks, and Mac Catalyst interactive verification with synthetic data.

*Post-Design Re-Check*: All 5 principles remain PASS with zero violations or exceptions.

## Native UI Component & Runtime Hierarchy Test Plan

Every UI surface added or modified in `apps/ios/` uses real native SwiftUI or UIKit platform classes (zero hand-rolled mimics, zero `.ultraThinMaterial`/`.thinMaterial` custom chrome):

| Surface | Native Platform Class(es) | Guardrail Notes | Positive Runtime UIKit Hierarchy Test (`WorkspaceSplitHierarchyTests.swift`) |
| --- | --- | --- | --- |
| Workspace Root & Sidebar | `SwiftUI.NavigationSplitView` + existing `WorkspaceSidebarOutlineView` (`UICollectionView` + `UICollectionLayoutListConfiguration` + `UICollectionViewListCell`) | Unchanged in 1-tab × 1-pane mode; iPhone/iPad unaffected. | Mount single-tab single-pane `WorkspaceSplitView` in `UIHostingController`; assert `0` tab-strip `UICollectionView`s and unchanged single detail `UINavigationBar`. |
| Split Leaf Panes & Per-Pane Headers | Each leaf pane wrapped in `SwiftUI.NavigationStack` (real `UINavigationBar`) + native `.toolbar` (`ToolbarItem`, `ToolbarItemGroup`, `Button`, `Menu`). Active focus indicated by a subtle `1.5pt` `Color.accentColor` border (no material chrome). | Reuses `WorkspaceDocumentScreen`, `SavedViewDetailView`, `WorkspaceSearchView`, and `AgentSessionsView` native `.toolbar` declarations; zero hand-rolled header bars. | Mount 2-pane and 3-pane `WorkspaceSplitTreeView` in `UIHostingController`; walk the live UIKit hierarchy and assert `>= 2` (and `>= 3`) `UINavigationBar` instances exist. |
| Draggable Split Dividers | Native `SwiftUI.Divider()` paired with `SplitDividerHandleView: UIViewRepresentable` hosting a `UIView` with `UIPanGestureRecognizer` and `UIPointerInteraction` (resize cursor on Mac Catalyst). | `HSplitView`/`VSplitView` are unavailable on Mac Catalyst (iOS 26 SDK); `UIPanGestureRecognizer` + `UIPointerInteraction` provides authentic native drag + resize cursor behavior. | Mount 2-pane `WorkspaceSplitTreeView` in `UIHostingController`; walk the live UIKit hierarchy and assert a `UIView` carrying both `UIPanGestureRecognizer` and `UIPointerInteraction` exists. |
| Workspace Tab Strip (`>= 2` tabs) | `WorkspaceTabStripView: UIViewRepresentable` inside `.safeAreaBar(edge: .top)` hosting a horizontal `UICollectionView` (`UICollectionViewCompositionalLayout`) with `UICollectionViewCell` (`UIListContentConfiguration` + `UIBackgroundConfiguration`), native `UIButton` (`UIButton.Configuration.plain()`) close button, `UIContextMenuConfiguration` (`UIAction`), and trailing native SwiftUI `Button` (`plus`, `.buttonStyle(.borderless)`). | Hidden completely when `tabs.count <= 1`. Mirrors `WorkspaceSidebarOutlineView`'s `UICollectionView` + `.safeAreaBar` architecture. | Mount 2-tab `WorkspaceTabStripView` in `UIHostingController`; assert a live `UICollectionView` exists with `numberOfItems(inSection: 0) == 2` and visible `UICollectionViewCell`s containing native `UIButton` close controls. |
| Sidebar & In-Note Link Split Menus | Native `UIContextMenuConfiguration` + `UIAction` in `WorkspaceSidebarOutlineView`; native SwiftUI `.contextMenu` + `Button` on note links. | Adds `Open in Split Right`, `Open in Split Below`, `Open in New Tab` on Mac Catalyst only. | Verify `UIAction` construction and routing to `WorkspaceLayoutController` in `WorkspaceLayoutTests.swift`. |
| Mac Menu Bar & Shortcuts | Native SwiftUI `Commands` (`CommandGroup` / `CommandMenu`) + `.keyboardShortcut(...)` in `SpitiCommands.swift`. | `⌘T`, `⌘D`, `⇧⌘D`, `⌘W`, `⌥⌘Arrow`, `⇧⌘[`, `⇧⌘]`; preserves `⌘1`–`⌘3` and `⌘[`/`⌘]`. | Verify `WorkspaceCommandActions` dispatch and non-collision in `WorkspaceLayoutTests.swift`. |

## Project Structure

### Documentation (this feature)

```text
specs/041-split-panes-and-tabs/
├── plan.md                                  # This file
├── research.md                              # Phase 0 architectural decisions
├── data-model.md                            # Split tree, tab, controller, and persistence models
├── quickstart.md                            # Runnable verification and Mac smoke checklist
├── contracts/
│   └── workspace-layout-and-ui.md           # Native UI, shortcut, and JSON persistence contracts
└── checklists/
    └── requirements.md                      # Specification quality checklist
```

### Source Code (repository root)

```text
apps/ios/
├── project.yml                              # Source membership (regenerated via xcodegen)
├── DESIGN.md                                # Document Mac split-pane & tab pattern
├── Spiti/
│   ├── WorkspaceLayoutModels.swift          # NEW: SplitAxis, SplitDirection, SplitNode, WorkspacePaneState, WorkspaceTab, WorkspaceLayoutSnapshot
│   ├── WorkspaceLayoutStore.swift           # NEW: Atomic per-group JSON persistence (<rootDirectory>/workspace-layout.json)
│   ├── WorkspaceLayoutController.swift      # NEW: @MainActor state owner for tabs, recursive splits, spatial focus, history, flush hooks, move/delete sync
│   ├── WorkspaceSplitTreeView.swift         # NEW: Mac Catalyst recursive split renderer, SplitDividerHandleView (UIPanGestureRecognizer + UIPointerInteraction), WorkspaceTabStripView (UICollectionView)
│   ├── WorkspaceSplitView.swift             # MODIFIED: Integrate Mac tab strip + multi-pane detail container (preserving 1-tab × 1-pane fast path)
│   ├── WorkspaceViews.swift                 # MODIFIED: Wire WorkspaceLayoutController on Mac Catalyst, active-pane presence scoping, per-pane flush handles, link context menus
│   ├── WorkspaceSidebarOutlineView.swift    # MODIFIED: Add Mac Catalyst UIContextMenuConfiguration actions ("Open in Split Right", "Open in Split Below", "Open in New Tab")
│   ├── SpitiCommands.swift                  # MODIFIED: Add Mac Catalyst tab/split/focus/close Commands and keyboard shortcuts
│   └── SegmentedNoteEditor.swift            # MODIFIED (minimal): Ensure active-pane flush-on-focus-change integrates cleanly with existing bodyText live reload
└── SpitiTests/
    ├── WorkspaceLayoutTests.swift           # NEW: Tree ops, clamping, spatial focus, tab lifecycle, persistence round-trip, move/delete/agent fallback, same-note live sync
    └── WorkspaceSplitHierarchyTests.swift   # NEW: Positive UIHostingController runtime UIKit hierarchy tests for UINavigationBar, UICollectionView tab strip, and UIPanGestureRecognizer + UIPointerInteraction dividers
```

**Structure Decision**: All changes live within the existing `apps/ios/Spiti` and `apps/ios/SpitiTests` targets, gated to Mac Catalyst (`#if targetEnvironment(macCatalyst)`) for UI chrome so iPhone and iPad code paths stay untouched. Pure layout/tree/store types compile on both iOS and Mac Catalyst so unit tests run everywhere.

## Complexity Tracking

No Constitution Check violations. All architectural choices stay within existing Spiti+ patterns (`PersonalViewsStore`, `WorkspaceSidebarOutlineView`, `SegmentedNoteEditor`, `SpitiCommands`).
