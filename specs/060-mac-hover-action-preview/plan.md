# Implementation Plan: Mac Hover Action Preview and Unified Navigation Target Wrapper

**Branch**: `060-mac-hover-action-preview` | **Date**: 2026-12-22 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/060-mac-hover-action-preview/spec.md`

## Summary

Add a Safari-style floating bottom-leading Liquid Glass hover action preview pill to the Mac Catalyst Spiti+ app so hovering any link or modifier-hovering any navigation item shows the exact action and destination that clicking will perform, updating live as modifier keys are pressed or released. Unify disposition presentation (`OpenDispositionPresentation` + shared context-menu builder), link classification (`WorkspaceNavigator.classifyWorkspaceLink`), authoritative path formatting (`LogicalPathCatalog.logicalPath(forStorage:)`), single-consumption end-to-end `OpenDisposition` threading (deleting `handleMacModifiedOpen` and downstream modifier re-reads), and hover reporting across SwiftUI targets and the five UIKit/WebKit hosts (`SegmentedProseTextView`, `WorkspaceSidebarOutlineView`, `SegmentedLinkListSection`, `ReadOnlyLinkList` in `LinkListDisplayCell.swift`, and `WorkspaceWebPaneView`) through one window-scoped `@Observable` `NavigationHoverPreviewController`.

## Technical Context

**Language/Version**: Swift 5.0 (Xcode / SwiftUI + UIKit + WebKit)  
**Primary Dependencies**: SwiftUI, UIKit, WebKit, `SpitiMacBridge` (`NSEvent` modifier monitor already wired into `MacKeyModifiers.state.liveModifiers`)  
**Storage**: N/A (ephemeral in-memory UI hover state; reads existing `KeymapStore.shared.navigationModifiers` and `LogicalPathCatalog`)  
**Testing**: XCTest (`SpitiTests` via `tools/xcode-verify`), static guardrails (`apps/ios/scripts/check-ios-guardrails.py`), live Mac Catalyst interactive verification  
**Target Platform**: Mac Catalyst 26.0 (primary feature); iOS/iPadOS 26.0 (compile-clean zero-overhead pass-through)  
**Project Type**: Native iOS/Mac Catalyst app (`apps/ios/Spiti`)  
**Performance Goals**: Zero full-editor or `WorkspaceSplitView` re-renders on hover or modifier key press; O(1) leaf pill re-evaluation only  
**Constraints**: Native iOS/macOS 26 Liquid Glass (`.glassEffect(.regular, in: .capsule)`), zero extra chrome when idle, `.allowsHitTesting(false)`, multi-window isolation, `Reduce Motion` and Dynamic Type compliance  
**Scale/Scope**: 1 new source file (`NavigationHoverPreview.swift`), pure presentation/classification/policy extensions in `WorkspaceNavigator.swift`, 1 window-level host + breadcrumb adoption in `WorkspaceSplitView.swift`, 1 shared `CollectionViewHoverBridge` (`WorkspaceSidebarOutlineView` + `SegmentedLinkListSection` + `ReadOnlyLinkList` in `LinkListDisplayCell.swift`), 2 host-specific bridges (`SegmentedProseTextView`, `WorkspaceWebPaneView`), full single-wave `OpenDisposition` threading across all navigation callers (`ViewDetailView.swift`, `SearchView.swift`, `SegmentedInlineViewSection.swift`, `MarkdownBlockRenderer.swift`, `NotePropertiesView.swift`, `ContactsView.swift`, `KanbanBoardView.swift`, `SegmentedKanbanColumnSection.swift`, `TodosView.swift`, `WorkspaceViews.swift`), 1 new test file (`NavigationHoverPreviewTests.swift`), and `project.yml` / `pbxproj` regeneration

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: Pass. Purely local visual feedforward for user-initiated pointer hover; no automation, no remote calls, no unsolicited actions.
- **II. Privacy by Default**: Pass. Displays only local note paths or link URLs already visible in the active document/pane; nothing is logged, persisted, or transmitted.
- **III. Clear App Ownership**: Pass. Owned entirely by `apps/ios/Spiti` UI navigation layer (`WorkspaceNavigator` + `NavigationHoverPreview`); Markdown source of truth is untouched.
- **IV. Reliable and Reversible Changes**: Pass. No persistent writes or CRDT mutations; hover state is ephemeral and clears on click, tab switch, or window deactivation.
- **V. Verification on Real Workflows**: Pass. Pure policy, presentation, classification, factory, host-parity, and controller unit tests in `SpitiTests/NavigationHoverPreviewTests.swift`, runtime `UIHostingController` hierarchy tests, static guardrails check, and live Mac Catalyst verification with synthetic workspace screenshots.

*Post-Design Re-Check*: All five principles remain satisfied with zero violations.

## Project Structure

### Documentation (this feature)

```text
specs/060-mac-hover-action-preview/
├── spec.md
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
└── contracts/
    └── navigation-hover-preview.md
```

### Source Code (repository root)

```text
apps/ios/
├── project.yml                              # Regenerate Spiti.xcodeproj via xcodegen
├── DESIGN.md                                # Document Mac hover action preview pattern
├── Spiti/
│   ├── WorkspaceNavigator.swift             # Add OpenDispositionPresentation, openDispositionContextActions(...), classifyWorkspaceLink(...), canonical NavigationHoverTarget factories (using LogicalPathCatalog.logicalPath(forStorage:)), hoverPreview(...), and end-to-end OpenDisposition threading on openExternalURL / openWorkspaceLink / openKanbanCardNote
│   ├── NavigationHoverPreview.swift         # NEW: NavigationHoverVisibility, NavigationHoverTarget, NavigationHoverPreview, NavigationHoverPreviewController, NavigationTargetButton, .navigationHoverTarget, CollectionViewHoverBridge, NavigationHoverPreviewPill
│   ├── WorkspaceSplitView.swift             # Own window-scoped NavigationHoverPreviewController, inject environment, mount NavigationHoverPreviewPill + .onContinuousHover corner avoidance, adopt NavigationTargetButton on MacBreadcrumb / macBreadcrumbRow (.modifiersOnly), delete handleMacModifiedOpen, clear hover on tab change / scene deactivation
│   ├── SegmentedProseTextView.swift         # UIHoverGestureRecognizer -> interactiveHit(at:in:) -> NavigationHoverTarget.workspaceLink bridge; thread resolved OpenDisposition on tap; reuse openDispositionContextActions
│   ├── WorkspaceSidebarOutlineView.swift    # Shared CollectionViewHoverBridge + shared multi-select modifier-ownership helper (excluding Shift/Cmd on .note rows) -> NavigationHoverTarget.sidebarSelection(..., catalog:) (.modifiersOnly); resolve OpenDisposition once on selection
│   ├── SegmentedLinkListSection.swift       # Shared CollectionViewHoverBridge + shared edit/multi-select parity helper (nil during inline edit; excluding Shift/Cmd when editable) -> NavigationHoverTarget.workspaceLink (.always); thread OpenDisposition on tap; reuse openDispositionContextActions
│   ├── LinkListDisplayCell.swift            # Shared CollectionViewHoverBridge on ReadOnlyLinkList -> NavigationHoverTarget.note(..., catalog:) (.modifiersOnly); thread OpenDisposition via ReadOnlyLinkList.onOpen: (String, OpenDisposition) -> Void
│   ├── ViewDetailView.swift                 # Thread OpenDisposition from ReadOnlyLinkList.onOpen into openEntry(..., disposition:)
│   ├── SearchView.swift                     # Thread OpenDisposition from ReadOnlyLinkList.onOpen into openEntry(..., disposition:)
│   ├── SegmentedInlineViewSection.swift     # Thread OpenDisposition through openWorkspaceLink and reuse openDispositionContextActions
│   ├── WorkspaceWebPaneView.swift           # WKUserScript a[href] hover -> weak WKScriptMessageHandler -> WebPaneNavigationPolicy.classify -> NavigationHoverTarget.webURL (.always); reuse openDispositionContextActions
│   ├── MarkdownBlockRenderer.swift          # Thread OpenDisposition in MarkdownBlockRenderContext.onOpenLink; adopt NavigationTargetButton in MarkdownCardsGridView (.always); reuse openDispositionContextActions
│   ├── NotePropertiesView.swift             # Adopt NavigationTargetButton for URL properties (.always), passing resolved OpenDisposition
│   ├── ContactsView.swift                   # Adopt NavigationTargetButton for external URLs (.always), passing resolved OpenDisposition
│   ├── KanbanBoardView.swift                # Adopt NavigationTargetButton (.modifiersOnly, custom openTarget default), passing resolved OpenDisposition
│   ├── SegmentedKanbanColumnSection.swift   # Adopt NavigationTargetButton (.modifiersOnly, custom openTarget default), passing resolved OpenDisposition
│   ├── TodosView.swift                      # Adopt NavigationTargetButton for todo note rows (.modifiersOnly), threading resolved OpenDisposition
│   └── WorkspaceViews.swift                 # Thread resolved OpenDisposition through NoteEditorView.handleOpenLinkedTarget, openEntry(..., disposition:), and openExternalURL callers; delete duplicate downstream MacKeyModifiers.consumeCurrent() reads
└── SpitiTests/
    └── NavigationHoverPreviewTests.swift    # NEW: unit tests for OpenDispositionPresentation, classifyWorkspaceLink, hoverPreview policy (incl. excludedModifiers), target factories, controller state, and UIHostingController runtime hierarchy tests
```

**Structure Decision**: Keep all pure navigation policy, presentation (`OpenDispositionPresentation`), link classification (`WorkspaceNavigator.classifyWorkspaceLink`), and canonical target factories (backed by `LogicalPathCatalog.logicalPath(forStorage:)`) alongside `WorkspaceNavigationPolicy` in `apps/ios/Spiti/WorkspaceNavigator.swift`. Place the window-scoped controller, SwiftUI wrapper (`NavigationTargetButton`), shared `CollectionViewHoverBridge`, and floating Liquid Glass pill in `apps/ios/Spiti/NavigationHoverPreview.swift`. Intentionally omit `MarkdownInlineTextView` (cached SwiftUI `Text(AttributedString)` has no per-link hover hit-test API).

## Architecture & Sequencing Notes

1. **Shared presentation, link classification, and end-to-end `OpenDisposition` threading first** (`WorkspaceNavigator.swift`): add `OpenDispositionPresentation`, `OpenDisposition.presentation(surface:support:)`, and `openDispositionContextActions(...)`; refactor `NavigationModifierAction.feedforwardSuffix`, `WorkspaceNavigationPolicy.feedforwardSuffix(...)`, `workspaceNoteContextActions(...)`, and all parallel context menus (`MarkdownBlockRenderer`, `SegmentedProseTextView`, `SegmentedLinkListSection`, `SegmentedInlineViewSection`, `WorkspaceWebPaneView`) to derive from it; extract `WorkspaceNavigator.classifyWorkspaceLink(...)`; add `WorkspaceNavigationPolicy.hoverPreview(...)`; thread explicit `OpenDisposition` end-to-end through `openExternalURL`, `openWorkspaceLink`, `openKanbanCardNote`, `MarkdownBlockRenderContext.onOpenLink`, `NoteEditorView.handleOpenLinkedTarget`, `ReadOnlyLinkList.onOpen`, `ViewDetailView`, `SearchView`, `SegmentedInlineViewSection`, and `WorkspaceViews.openEntry`, deleting `WorkspaceSplitView.handleMacModifiedOpen` and downstream `MacKeyModifiers.consumeCurrent()` shims in the same wave.
2. **Core hover types, controller, wrapper, and pill** (`NavigationHoverPreview.swift` + `WorkspaceSplitView.swift`): implement `NavigationHoverTarget` with canonical boundary factories backed by `LogicalPathCatalog.logicalPath(forStorage:)`, `NavigationHoverPreviewController`, `NavigationTargetButton`, `CollectionViewHoverBridge`, and `NavigationHoverPreviewPill`. Mount the pill and `.onContinuousHover(coordinateSpace: .local)` corner avoidance in `WorkspaceSplitView` (covering main and detached windows), adopt `NavigationTargetButton` on `MacBreadcrumb` / `macBreadcrumbRow`, and clear active hover on tab change or `scenePhase != .active`.
3. **Single-wave SwiftUI caller migration**: adopt `NavigationTargetButton` across `MarkdownBlockRenderer.swift` (`MarkdownCardsGridView`), `NotePropertiesView.swift`, `ContactsView.swift`, `KanbanBoardView.swift`, `SegmentedKanbanColumnSection.swift`, and `TodosView.swift`.
4. **UIKit and WebKit bridges with click/selection parity**: attach `CollectionViewHoverBridge` to all three `UICollectionView` hosts (`WorkspaceSidebarOutlineView` and `SegmentedLinkListSection` sharing their click/multi-select/inline-edit modifier helpers with hover, plus `ReadOnlyLinkList` in `LinkListDisplayCell.swift`), attach `UIHoverGestureRecognizer` to `MarkdownInputTextView` in `SegmentedProseTextView`, and wire `WKUserScript` + weak `WKScriptMessageHandler` (`spitiLinkHover`) through `WebPaneNavigationPolicy.classify(...)` in `WorkspaceWebPaneView`.
5. **Project sync and verification**: run `xcodegen generate --spec apps/ios/project.yml`, `python3 apps/ios/scripts/check-ios-guardrails.py`, `NavigationHoverPreviewTests`, and live Mac Catalyst verification.

## Native UI Component Commitments

| UI Surface | Native SwiftUI / UIKit Platform Class | Runtime Hierarchy Test (`SpitiTests/NavigationHoverPreviewTests.swift`) |
| --- | --- | --- |
| Floating hover preview pill (`NavigationHoverPreviewPill`) | SwiftUI `HStack` + `Image(systemName:)` + `Text` with native iOS 26 / macOS 26 `.glassEffect(.regular, in: .capsule)` inside `WorkspaceSplitView` `.overlay(alignment:)` with `.onContinuousHover(coordinateSpace: .local)` | Mount `NavigationHoverPreviewPill` in `UIHostingController` with an active `NavigationHoverTarget`, pump run loop, and assert the hosted UIKit view tree renders the glass capsule with non-zero bounds, UIKit hit-test pass-through (`hitTest(_:with:) == nil`), and accessibility identifier `"mac-hover-action-preview-pill"`. |
| Unified navigation wrapper (`NavigationTargetButton`) | Native SwiftUI `Button` with `.onHover` modifier | Mount `NavigationTargetButton` in `UIHostingController` and assert it renders a native button control in the hosted view hierarchy. |
| Prose, sidebar, link-list, and View/Search hover observation | Native UIKit `UIHoverGestureRecognizer` (via shared `CollectionViewHoverBridge` on `WorkspaceSidebarOutlineView`, `SegmentedLinkListSection`, and `ReadOnlyLinkList` `UICollectionView`s, and directly on `MarkdownInputTextView` `UITextView`) | Assert `UIHoverGestureRecognizer` is attached to `MarkdownInputTextView` (`UITextView`) and `CollectionViewHoverBridge`-managed `UICollectionView` instances on Mac Catalyst without replacing native cursors or `UICollectionViewListCell` configurations. |
| Web pane link hover bridge | Native WebKit `WKUserScript` + weak `WKScriptMessageHandler` on `WKWebView.configuration.userContentController` | Unit test `WebPaneNavigationPolicy.classify(...)` boundary filtering of `spitiLinkHover` payloads and assert `userContentController.userScripts` contains the `spitiLinkHover` script on Mac Catalyst. |

## Complexity Tracking

No constitution violations; no extra complexity justifications required.
