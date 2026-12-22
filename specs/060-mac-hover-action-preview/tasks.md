# Tasks: Mac Hover Action Preview and Unified Navigation Target Wrapper

**Input**: Design documents from `/specs/060-mac-hover-action-preview/`  
**Prerequisites**: `plan.md`, `spec.md`, `research.md`, `data-model.md`, `contracts/navigation-hover-preview.md`, `quickstart.md`

**Tests**: Included per `spec.md` (SC-001, SC-002) and `plan.md` (Native UI Component Commitments).

**Organization**: Tasks are grouped by user story so each story can be implemented and verified independently.

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Ensure the worktree project configuration and static guardrails baseline are ready before code changes.

- [X] T001 Verify clean `python3 apps/ios/scripts/check-ios-guardrails.py` baseline and confirm `apps/ios/project.yml` target membership for `Spiti` and `SpitiTests`

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Core presentation, link classification, pure hover policy, single-consumption end-to-end `OpenDisposition` threading, and window-scoped hover controller. MUST complete before any user story rollout.

- [X] T002 Add `OpenDispositionPresentation` (`data-model.md`: `OpenDispositionPresentation.actionTitle`, `OpenDispositionPresentation.feedforwardSuffix`, `OpenDispositionPresentation.systemImage`) and `OpenDisposition.presentation(surface:support:)` plus `WorkspaceNavigator.openDispositionContextActions(...)` in `apps/ios/Spiti/WorkspaceNavigator.swift`; refactor `NavigationModifierAction.feedforwardSuffix`, `WorkspaceNavigationPolicy.feedforwardSuffix(...)`, and `WorkspaceNavigator.workspaceNoteContextActions(...)` to derive from it
- [X] T003 Extract `WorkspaceClassifiedLink` and `WorkspaceNavigator.classifyWorkspaceLink(_:from:store:)` in `apps/ios/Spiti/WorkspaceNavigator.swift` and update `WorkspaceNavigator.openWorkspaceLink(...)` to consume it
- [X] T004 Add `NavigationHoverVisibility`, `NavigationHoverTarget` (`data-model.md`: `NavigationHoverTarget.id`, `NavigationHoverTarget.destinationLabel`, `NavigationHoverTarget.support`, `NavigationHoverTarget.surface`, `NavigationHoverTarget.visibility`, `NavigationHoverTarget.excludedModifiers`) with private memberwise init and canonical boundary factories (`.note` via `LogicalPathCatalog.logicalPath(forStorage:)`, `.webURL`, `.workspaceLink`, `.sidebarSelection`), `NavigationHoverPreview` (`data-model.md`: `NavigationHoverPreview.presentation`, `NavigationHoverPreview.destinationLabel`, `NavigationHoverPreview.disposition`), and `WorkspaceNavigationPolicy.hoverPreview(...)` in `apps/ios/Spiti/WorkspaceNavigator.swift`
- [X] T005 Thread explicit `OpenDisposition` end-to-end across `WorkspaceNavigator.openExternalURL`, `WorkspaceNavigator.openWorkspaceLink` (`onOpenNote: (String, OpenDisposition) -> Void`), `WorkspaceNavigator.openKanbanCardNote`, `MarkdownBlockRenderContext.onOpenLink` (`apps/ios/Spiti/MarkdownBlockRenderer.swift`), `NoteEditorView.handleOpenLinkedTarget` (routing `.currentPane` to `onNavigate` and non-`.currentPane` dispositions to `@Environment(\.workspaceOpenResolvedNote)` in `apps/ios/Spiti/WorkspaceViews.swift`), `ReadOnlyLinkList.onOpen` (`apps/ios/Spiti/LinkListDisplayCell.swift`), `ViewDetailView.swift`, `SearchView.swift`, `SegmentedInlineViewSection.swift`, and `WorkspaceViews.openEntry(..., disposition:)`; delete `WorkspaceSplitView.handleMacModifiedOpen` and downstream `MacKeyModifiers.consumeCurrent()` dual-path reads
- [X] T006 Create `apps/ios/Spiti/NavigationHoverPreview.swift` implementing `NavigationHoverPreviewController` (`data-model.md`: `NavigationHoverPreviewController.activeTarget`, `NavigationHoverPreviewController.prefersTrailingCorner`), `@Environment(\.navigationHoverPreview)`, `NavigationTargetButton`, `.navigationHoverTarget(_:)`, shared `CollectionViewHoverBridge`, and `NavigationHoverPreviewPill` (`.glassEffect(.regular, in: .capsule)`, `.allowsHitTesting(false)`, `Reduce Motion`, accessibility identifier `"mac-hover-action-preview-pill"`)
- [X] T007 Mount window-scoped `@State` `NavigationHoverPreviewController`, inject `@Environment(\.navigationHoverPreview)`, overlay `NavigationHoverPreviewPill` with `.onContinuousHover(coordinateSpace: .local)` bottom-leading corner avoidance, and clear active hover on tab change or `scenePhase != .active` in `apps/ios/Spiti/WorkspaceSplitView.swift`

**Checkpoint**: Foundation ready — pure policy, single-consumption click threading, unified wrapper, and window-scoped pill host are in place.

---

## Phase 3: User Story 1 - Live Hover Action Preview on Links (Priority: P1) 🎯 MVP

**Goal**: Hovering any link (prose links, link-list rows, card links, URL properties, and web-pane hyperlinks) shows the floating Liquid Glass pill with live modifier updates and exact click parity.

**Independent Test**: Hover internal and external links in a note and hyperlinks in a web pane, toggle `⇧`, `⌘`, `⇧⌘`, `⌥⌘`, and `⌥` without moving the pointer, and verify the pill matches the executed disposition and dismisses on click or exit.

### Tests for User Story 1

- [X] T008 [P] [US1] Add pure unit tests for `OpenDisposition.presentation(surface:support:)`, `WorkspaceNavigator.classifyWorkspaceLink(...)`, `NavigationHoverTarget` factories, and `WorkspaceNavigationPolicy.hoverPreview(...)` (`.always` visibility, custom `NavigationModifierMap`, external URL `⌥` flip on `.note` vs `.webPane`) in `apps/ios/SpitiTests/NavigationHoverPreviewTests.swift`

### Implementation for User Story 1

- [X] T009 [P] [US1] Attach `UIHoverGestureRecognizer` on `MarkdownInputTextView` reusing `Coordinator.interactiveHit(at:in:)` and `NavigationHoverTarget.workspaceLink(...)`, thread resolved `OpenDisposition` on tap, and replace hardcoded disposition menu items with `WorkspaceNavigator.openDispositionContextActions(...)` in `apps/ios/Spiti/SegmentedProseTextView.swift`
- [X] T010 [P] [US1] Attach shared `CollectionViewHoverBridge` on `SelfSizingLinkListCollectionView` with a shared click/edit/multi-select parity helper (tightening `didSelectItemAt` multi-select checks from `contains(.shift)`/`contains(.command)` to exact `== [.shift]`/`== [.command]`, returning `nil` when `allowsEditing && (isNoteActivelyEditing || isListFocused || !selectedRowIDs.isEmpty)`, and passing `excludedModifiers: [.shift, .command]` when `allowsEditing == true`), resolve `OpenDisposition` once from `modifierTracker` + `MacKeyModifiers.currentHardwareModifiers()` on tap, and replace hardcoded disposition menu items with `openDispositionContextActions(...)` in `apps/ios/Spiti/SegmentedLinkListSection.swift`
- [X] T011 [P] [US1] Adopt `NavigationTargetButton` (`.always`) in `MarkdownCardsGridView` and replace hardcoded card context-menu labels/icons with `OpenDisposition.presentation(...)` in `apps/ios/Spiti/MarkdownBlockRenderer.swift`
- [X] T012 [P] [US1] Adopt `NavigationTargetButton` (`.always`) for external URL rows in `apps/ios/Spiti/NotePropertiesView.swift` and `apps/ios/Spiti/ContactsView.swift`
- [X] T013 [P] [US1] Inject `spitiLinkHover` `WKUserScript` + weak `WKScriptMessageHandler` filtered through `WebPaneNavigationPolicy.classify(...)` into `NavigationHoverTarget.webURL(...)`, clear hover on navigation start/`deinit`, and replace hardcoded disposition menu items with `openDispositionContextActions(...)` in `apps/ios/Spiti/WorkspaceWebPaneView.swift`
- [X] T014 [P] [US1] Replace hardcoded disposition context menu items with `WorkspaceNavigator.openDispositionContextActions(...)` in `apps/ios/Spiti/SegmentedInlineViewSection.swift`

**Checkpoint**: User Story 1 (MVP) is independently functional and verifiable across all link surfaces.

---

## Phase 4: User Story 2 - Quiet Modifier-Only Preview on Lists, Sidebar, Cards, and Breadcrumbs (Priority: P1)

**Goal**: Plain hover across sidebar rows, View/Search lists, Todos, Kanban cards, and breadcrumbs stays quiet; holding a modifier chord reveals the exact non-default open action without contradicting host multi-selection.

**Independent Test**: Hover sidebar rows, View/Search rows, Todo rows, Kanban cards, and breadcrumbs with no modifiers (pill stays hidden), then hold `⇧` / `⌘` / `⇧⌘` / `⌥⌘` and verify only executable non-default actions appear.

### Tests for User Story 2

- [X] T015 [P] [US2] Add unit tests for `.modifiersOnly` visibility, `NavigationHoverTarget.excludedModifiers` multi-select parity, Kanban custom `defaultDisposition` suppression/override, and unbound/unsupported modifier chords in `apps/ios/SpitiTests/NavigationHoverPreviewTests.swift`

### Implementation for User Story 2

- [X] T016 [P] [US2] Attach shared `CollectionViewHoverBridge` with a shared row modifier-ownership helper (tightening `didSelectItemAt` `.note` multi-select checks from `contains(.shift)`/`contains(.command)` to exact `== [.shift]`/`== [.command]` and passing `excludedModifiers: [.shift, .command]` for `.note` rows; empty for `.pinned`/`.home`/`.view`/`.search`) via `NavigationHoverTarget.sidebarSelection(..., catalog:)` and resolve `OpenDisposition` once from `modifierTracker` + `MacKeyModifiers.currentHardwareModifiers()` on selection in `apps/ios/Spiti/WorkspaceSidebarOutlineView.swift`
- [X] T017 [P] [US2] Attach shared `CollectionViewHoverBridge` on `ReadOnlyLinkList` (`SelfSizingLinkListCollectionView`) using `NavigationHoverTarget.note(..., catalog:)` (`.modifiersOnly`) in `apps/ios/Spiti/LinkListDisplayCell.swift`
- [X] T018 [P] [US2] Adopt `NavigationTargetButton` (`.modifiersOnly`) on `MacBreadcrumb` / `macBreadcrumbRow` in `apps/ios/Spiti/WorkspaceSplitView.swift`
- [X] T019 [P] [US2] Adopt `NavigationTargetButton` (`.modifiersOnly`, custom `openTarget.openDisposition` default) in `apps/ios/Spiti/KanbanBoardView.swift` and `apps/ios/Spiti/SegmentedKanbanColumnSection.swift`
- [X] T020 [P] [US2] Adopt `NavigationTargetButton` (`.modifiersOnly`) for todo note rows in `apps/ios/Spiti/TodosView.swift`

**Checkpoint**: User Stories 1 and 2 both work independently with 1:1 hover/click parity.

---

## Phase 5: User Story 3 - Corner Avoidance, Multi-Window Isolation, and Runtime Verification (Priority: P2)

**Goal**: Verify corner avoidance, token-safe rapid hover exit, multi-window isolation, non-Mac Catalyst zero-overhead pass-through, and native UIKit/SwiftUI/WebKit runtime view hierarchies.

**Independent Test**: Run `NavigationHoverPreviewTests` (controller state + `UIHostingController` hierarchy tests) and exercise bottom-leading corner ducking and multi-window isolation in a live Mac Catalyst build.

### Tests for User Story 3

- [X] T021 [P] [US3] Add `NavigationHoverPreviewController` unit tests (token-safe `endHover(id:)`, `clear()`, `updatePointerAvoidance(inBottomLeadingZone:)`) in `apps/ios/SpitiTests/NavigationHoverPreviewTests.swift`
- [X] T022 [P] [US3] Add positive runtime `UIHostingController` / UIKit / WebKit hierarchy tests verifying `NavigationHoverPreviewPill` (non-zero bounds, `hitTest(_:with:) == nil`, `"mac-hover-action-preview-pill"`), `NavigationTargetButton`, `UIHoverGestureRecognizer` attachment on `MarkdownInputTextView` and `CollectionViewHoverBridge`, and `spitiLinkHover` `WKUserScript` registration in `apps/ios/SpitiTests/NavigationHoverPreviewTests.swift`

---

## Phase 6: Polish & Cross-Cutting Concerns

**Purpose**: Regenerate Xcode project, update documentation, run guardrails and test suites, and capture live Mac Catalyst proof.

- [X] T023 Regenerate `apps/ios/Spiti.xcodeproj` via `xcodegen generate --spec apps/ios/project.yml` and update Mac hover action preview documentation in `apps/ios/DESIGN.md`
- [X] T024 Run `python3 apps/ios/scripts/check-ios-guardrails.py` and `tools/xcode-verify test -project apps/ios/Spiti.xcodeproj -scheme Spiti -configuration Debug -destination "platform=macOS,variant=Mac Catalyst" -only-testing:SpitiTests/NavigationHoverPreviewTests` and fix any issues
- [X] T025 Run live Mac Catalyst visual verification per `specs/060-mac-hover-action-preview/quickstart.md` (light/dark screenshots of link hover, live modifier updates, quiet sidebar hover + modifier reveal, corner ducking, and multi-window isolation)

---

## Dependencies & Execution Order

- **Phase 1 (Setup)** → **Phase 2 (Foundational)**: T002 → T003 → T004 → T005 → T006 → T007 (sequential core boundary buildout).
- **Phase 3 (US1 - Links)**, **Phase 4 (US2 - Lists/Sidebar/Cards/Breadcrumbs)**, and **Phase 5 (US3 - Corner Avoidance & Runtime Tests)**: All unblock immediately after Phase 2; tasks within each phase marked `[P]` touch independent files and can run in parallel.
- **Phase 6 (Polish)**: Depends on Phases 3–5 completion.

## Parallel Examples

- **User Story 1**: T009 (`SegmentedProseTextView.swift`), T010 (`SegmentedLinkListSection.swift`), T011 (`MarkdownBlockRenderer.swift`), T012 (`NotePropertiesView.swift`, `ContactsView.swift`), T013 (`WorkspaceWebPaneView.swift`), and T014 (`SegmentedInlineViewSection.swift`) can all run in parallel after Phase 2.
- **User Story 2**: T016 (`WorkspaceSidebarOutlineView.swift`), T017 (`LinkListDisplayCell.swift`), T018 (`WorkspaceSplitView.swift`), T019 (`KanbanBoardView.swift`, `SegmentedKanbanColumnSection.swift`), and T020 (`TodosView.swift`) can all run in parallel after Phase 2.

## Implementation Strategy

- **MVP**: Complete Phase 1 + Phase 2 + Phase 3 (US1) to deliver live floating hover previews across all link surfaces with unified presentation and single-consumption modifier threading.
- **Full Delivery**: Add Phase 4 (US2 quiet modifier-only previews across sidebar/Views/Search/Todos/Kanban/breadcrumbs) and Phase 5–6 (runtime hierarchy tests, guardrails, live Mac Catalyst proof).
