# Phase 0 Research: Mac Hover Action Preview and Unified Navigation Target Wrapper

## Decisions

### 1. Floating Pill Styling and Native Control Choice

- **Decision**: Render the hover preview as a native SwiftUI overlay in `WorkspaceSplitView` styled with `.glassEffect(.regular, in: .capsule)`, semantic `.caption` typography, SF Symbols from `OpenDispositionPresentation`, `.allowsHitTesting(false)`, and `.transition` gated by `@Environment(\.accessibilityReduceMotion)`.
- **Rationale**: Spiti+ targets iOS 26.0 / macOS 26.0 (`apps/ios/project.yml`) and already uses `.glassEffect(.regular, in: .capsule)` for floating overlays in `SegmentedNoteEditor.swift` and `SegmentedMermaidSection.swift`.

### 2. Single Source of Truth for Disposition Presentation, Link Classification, Path Formatting, and Click Resolution

- **Decision**:
  1. Extract `OpenDispositionPresentation` (`actionTitle`, `feedforwardSuffix`, `systemImage`) onto `OpenDisposition.presentation(surface:support:)` and a shared `WorkspaceNavigator.openDispositionContextActions(...)` builder in `WorkspaceNavigator.swift`. Refactor `NavigationModifierAction.feedforwardSuffix`, `WorkspaceNavigationPolicy.feedforwardSuffix(...)`, `WorkspaceNavigationPolicy.hoverPreview(...)`, `WorkspaceNavigator.workspaceNoteContextActions(...)`, `MarkdownCardsGridView`, `SegmentedProseTextView`, `SegmentedLinkListSection`, `SegmentedInlineViewSection`, and `WorkspaceWebPaneView` to derive all open-disposition titles and SF Symbols from it.
  2. Extract `WorkspaceNavigator.classifyWorkspaceLink(_:from:store:)` so both `WorkspaceNavigator.openWorkspaceLink(...)` and `NavigationHoverTarget.workspaceLink(...)` share identical link classification.
  3. Format all note destination labels exclusively through `LogicalPathCatalog.logicalPath(forStorage:)` (backed by Rust `LogicalPathResolver` in `WorkspacePath.swift:88`) — never add a parallel stateless Swift path-stripping helper.
  4. Enforce single modifier consumption at the input boundary and thread resolved `OpenDisposition` end-to-end across `MarkdownBlockRenderContext.onOpenLink`, `NoteEditorView.handleOpenLinkedTarget`, `WorkspaceNavigator.openWorkspaceLink` / `openExternalURL` / `openKanbanCardNote`, `ReadOnlyLinkList.onOpen` (`ViewDetailView.swift`, `SearchView.swift`), `SegmentedInlineViewSection.swift`, and `WorkspaceViews.openEntry`. Delete `WorkspaceSplitView.handleMacModifiedOpen` and redundant downstream `MacKeyModifiers.consumeCurrent()` reads in the same wave.
- **Rationale**: Eliminates double-consumption of `MacKeyModifiers.consumeCurrent()`, deletes all parallel `"Open in ..."` string/icon tables across the app, preserves `LogicalPathCatalog` as the single storage→logical path authority, and guarantees hover preview and click execution cannot drift.

### 3. Host Selection/Editing Parity (`WorkspaceSidebarOutlineView` & `SegmentedLinkListSection`)

- **Decision**: Add `excludedModifiers: Set<NavigationModifiers>` to `NavigationHoverTarget` and share one modifier-ownership helper between click handling (`didSelectItemAt`) and `CollectionViewHoverBridge` in both `WorkspaceSidebarOutlineView` and `SegmentedLinkListSection`.
  - On sidebar `.note` rows where `Shift`/`Cmd` perform multi-selection, `excludedModifiers: [.shift, .command]` prevents the hover pill from advertising split/tab opens that click intercepts for selection.
  - On editable `SegmentedLinkListSection` rows when `isNoteActivelyEditing || isListFocused`, `resolveTarget` returns `nil` because clicking starts inline editing rather than navigating; when clicking opens links while `allowsEditing == true`, `excludedModifiers: [.shift, .command]` matches `didSelectItemAt`'s row multi-selection intercept.
- **Rationale**: A hover preview that contradicts what clicking actually does is worse than no preview. Sharing one policy helper per host keeps preview and execution 1:1.

### 4. Isolation of Re-renders (`@Observable` Scoping)

- **Decision**: Hold `NavigationHoverPreviewController` as `@State` on `WorkspaceSplitView` and inject it via `@Environment(\.navigationHoverPreview)`. Only the leaf `NavigationHoverPreviewPill` view reads `controller.activeTarget`, `controller.prefersTrailingCorner`, and `MacKeyModifiers.state.liveModifiers`.
- **Rationale**: Isolating observation to `NavigationHoverPreviewPill` keeps hover and modifier updates O(1) with zero re-rendering of `WorkspaceSplitView`, `SegmentedNoteEditor`, or list views.

### 5. Shared UIKit & WebKit Hover Bridges (and `MarkdownInlineTextView` Boundary)

- **Decision**:
  1. Reuse one `CollectionViewHoverBridge` (`UIHoverGestureRecognizer` + `collectionView.indexPathForItem(at:)` + token-safe cleanup) across all three `UICollectionView` hosts: `WorkspaceSidebarOutlineView`, `SegmentedLinkListSection`, and `ReadOnlyLinkList` (`LinkListDisplayCell.swift`).
  2. `SegmentedProseTextView`: attach `UIHoverGestureRecognizer` on `MarkdownInputTextView` (Mac Catalyst only) reusing `Coordinator.interactiveHit(at:in:)` and `NavigationHoverTarget.workspaceLink(...)`.
  3. `WorkspaceWebPaneView`: inject a minimal `WKUserScript` (`atDocumentEnd`, `forMainFrameOnly: false`) posting hovered `a[href]` URLs to a weak `WKScriptMessageHandler` (`spitiLinkHover`) filtered through `WebPaneNavigationPolicy.classify(...)`.
  4. `MacBreadcrumb` / `macBreadcrumbRow` in `WorkspaceSplitView.swift`: adopt `NavigationTargetButton` (`.modifiersOnly`, `.breadcrumb`).
  5. `MarkdownInlineTextView`: intentionally omit whole-box hover on cached SwiftUI `Text(AttributedString)` cells because SwiftUI `Text` provides no per-link hover hit-testing.

### 6. Corner Ducking Mechanism

- **Decision**: Attach `.onContinuousHover(coordinateSpace: .local)` on the content-area container in `WorkspaceSplitView` (Mac Catalyst only) to check whether the pointer is inside the bottom-leading avoidance zone (`x < 380 && y > containerHeight - 76`) and update `controller.updatePointerAvoidance(inBottomLeadingZone:)`.
