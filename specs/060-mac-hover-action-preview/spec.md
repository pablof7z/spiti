# Feature Specification: Mac Hover Action Preview and Unified Navigation Target Wrapper

**Feature Branch**: `060-mac-hover-action-preview`  
**Created**: 2026-12-22  
**Status**: Draft  
**Input**: User request: on the Mac app, show a macOS-idiomatic indication when hovering a link or navigation target so the user knows what clicking will do, updating live when modifier keys (such as Shift, Command, Option) are held or released, with a shared wrapper for navigation targets so modifier handling and hover previews are applied consistently.

## User Scenarios & Testing

### User Story 1 - Live Hover Action Preview on Links (Priority: P1)

As a Mac user reading or editing a note, hovering any link shows what clicking it will do and where it goes, and pressing or releasing modifier keys updates the preview immediately without moving the pointer.

**Why this priority**: Eliminates guessing which modifier opens a split, tab, window, or in-app browser when clicking links.

**Independent Test**: Hover an internal note link and an external URL in the Mac app, hold and release `⇧`, `⌘`, `⇧⌘`, `⌥⌘`, and `⌥` while keeping the pointer stationary, and verify the floating bottom-leading pill updates live to match the exact disposition executed on click.

**Acceptance Scenarios**:

1. **Given** a note with an internal link to `/projects/spiti/architecture`, **When** the user hovers the link with no modifiers held, **Then** a floating bottom-leading glass pill appears showing `Open` and `/projects/spiti/architecture`.
2. **Given** the pointer remains over that link, **When** the user holds `⇧`, **Then** the pill updates immediately to `Open in Split Right` with the split-right symbol (`rectangle.split.2x1`) and `/projects/spiti/architecture`.
3. **Given** the pointer remains over that link, **When** the user switches modifiers to `⌘`, `⇧⌘`, or `⌥⌘`, **Then** the pill updates live to `Open in Background Tab`, `Open in New Tab`, or `Open in New Window`, matching the user's configured `NavigationModifierMap`.
4. **Given** a note with an external link `https://example.com/docs`, **When** hovered with no modifiers, **Then** the pill shows `Open in Browser` (`safari`) and `https://example.com/docs`; **When** holding `⌥` (and `⌥` is not bound to another action), **Then** the pill updates to `Open in App` (`macwindow`) and `https://example.com/docs`.
5. **Given** an embedded web pane showing a web page with a hyperlink, **When** hovered with no modifiers, **Then** the pill shows `Open` and the link URL; **When** holding `⌥`, **Then** it updates to `Open in Browser`; **When** holding `⇧`, **Then** it updates to `Open in Split Right`.
6. **Given** the user clicks the hovered link or moves the pointer away, **Then** the pill dismisses immediately and never lingers after navigation.

---

### User Story 2 - Quiet Modifier-Only Preview on Lists, Sidebar, Cards, and Breadcrumbs (Priority: P1)

As a Mac user moving the pointer across the sidebar, Views, Search, Todos, Kanban cards, or breadcrumbs, plain pointer motion stays quiet (no constant pill flashing), and holding a modifier key reveals the exact non-default open action for the hovered row.

**Why this priority**: Keeps navigation chrome calm during normal browsing while still answering "what will Shift+click or Cmd+click do here?" everywhere in the app.

**Independent Test**: Hover a sidebar note row, a View row, a Search result, a Kanban card, and a breadcrumb with no modifiers (pill stays hidden), then hold `⇧` or `⌘` and verify the pill appears with the exact disposition and destination.

**Acceptance Scenarios**:

1. **Given** the pointer hovers a sidebar note row, View row, Todo row, Search result, or breadcrumb with no modifiers held, **Then** no hover pill is shown.
2. **Given** the pointer hovers a sidebar note row and the user holds `⇧`, **Then** the pill appears showing `Open in Split Right` and the note path.
3. **Given** the pointer hovers a Kanban card whose board `openTarget` is `.splitRight`, **When** hovered with no modifiers, **Then** no pill is shown; **When** holding `⌘`, **Then** the pill shows `Open in Background Tab` and the card's note path.
4. **Given** the user holds a modifier key that is unbound or unsupported for the hovered target (e.g. `⌃`), **Then** no pill is shown for modifier-only targets, and link targets remain on their default disposition label.

---

### User Story 3 - Corner Avoidance, Multi-Window Isolation, and Shared Navigation Wrapper (Priority: P2)

As a Mac user with multiple windows or split panes, the hover pill stays isolated to the hovered window, ducks to the bottom-trailing corner if the pointer approaches the bottom-leading corner, and never intercepts clicks or steals focus.

**Why this priority**: Prevents visual occlusion of links near the bottom-left of a pane and guarantees consistent modifier resolution across navigation targets.

**Independent Test**: Move the pointer onto a link near the bottom-left corner of a window and verify the pill shifts to bottom-trailing; hover a link in Window A and verify Window B does not display a pill; verify navigation targets resolve clicks and hover previews through one shared policy and consume modifiers exactly once.

**Acceptance Scenarios**:

1. **Given** a link positioned near the bottom-leading edge of the content area, **When** hovered, **Then** the pill shifts to the bottom-trailing corner so it does not cover the link under the pointer.
2. **Given** two open Spiti+ Mac windows (e.g. main window and detached window), **When** hovering a link in one window, **Then** only that window shows the hover pill.
3. **Given** a SwiftUI navigation target wrapped with `NavigationTargetButton`, **When** hovered and clicked with any modifier chord, **Then** both the hover preview and the click execution resolve through the exact same `WorkspaceNavigationPolicy` inputs and consume modifiers once, threading the resolved `OpenDisposition` end-to-end.
4. **Given** iPhone or iPad (non-Mac Catalyst), **Then** the wrapper compiles to a zero-overhead pass-through with no hover pill rendered.

### Edge Cases

- Rapid pointer movement from Target A to Target B where `onHover(false)` for A fires after `onHover(true)` for B must not clear B's preview (guarded by target token identity).
- Window resigning active / switching tabs / opening Launcher / clicking a link must clear any active hover preview so no stale pill remains visible.
- Very long URLs or deeply nested note paths must middle-truncate cleanly within a bounded max width so the pill never overflows the window or wraps to multiple lines.
- Clicking or scrolling through the area visually occupied by the pill must pass straight through (`.allowsHitTesting(false)`).
- Reduce Motion enabled must cross-fade opacity without scale/slide movement.
- Unresolved/broken internal links still show the link target cleanly without crashing or showing internal storage `.md` extensions or UUIDs.
- Inline links inside cached SwiftUI `Text(AttributedString)` table cells and checklist text (`MarkdownInlineTextView`) do not have per-link hover hit-testing in SwiftUI and are intentionally excluded rather than attaching an inaccurate whole-cell hover target; row-level navigation buttons in `TodosView` still participate via `NavigationTargetButton`.

## Requirements

### Functional Requirements

- **FR-001**: On Mac Catalyst, every main window and detached window MUST host a window-scoped floating hover action preview pill anchored to the bottom-leading corner of the content area (ducking to bottom-trailing when the pointer enters the bottom-leading avoidance zone).
- **FR-002**: The pill MUST reflect live hardware modifier changes (`MacKeyModifiers.state.liveModifiers`) and user-customized bindings (`KeymapStore.shared.navigationModifiers`) immediately while hovering a target, without requiring pointer movement.
- **FR-003**: Link targets (prose links in `SegmentedProseTextView`, link-list rows in `SegmentedLinkListSection`, card links in `MarkdownCardsGridView` (`MarkdownBlockRenderer.swift`), URL properties in `NotePropertiesView` and `ContactsView`, and hyperlinks in `WorkspaceWebPaneView`) MUST use `.always` visibility, showing both default and modifier-overridden actions.
- **FR-004**: List and navigation chrome targets (sidebar/pinned rows in `WorkspaceSidebarOutlineView`, View/Search rows in `ReadOnlyLinkList` (`LinkListDisplayCell.swift`), Todo rows in `TodosView.swift`, Kanban cards in `KanbanBoardView.swift` and `SegmentedKanbanColumnSection.swift`, and breadcrumbs in `WorkspaceSplitView.swift`) MUST use `.modifiersOnly` visibility, remaining hidden on plain hover and appearing only when held modifiers resolve to a non-default disposition.
- **FR-005**: SwiftUI navigation targets MUST use a single shared wrapper (`NavigationTargetButton`) backed by canonical `NavigationHoverTarget` boundary factories so hover preview and modifier-click resolution share one source of truth (`WorkspaceNavigationPolicy`), consume modifiers exactly once at the click boundary, and thread the resolved `OpenDisposition` end-to-end for both notes and external URLs.
- **FR-006**: The UIKit/WebKit navigation hosts (`SegmentedProseTextView`, `WorkspaceSidebarOutlineView`, `SegmentedLinkListSection`, `ReadOnlyLinkList` in `LinkListDisplayCell.swift`, and `WorkspaceWebPaneView`) MUST bridge hovered targets into the exact same window-scoped `NavigationHoverPreviewController` using canonical `NavigationHoverTarget` factories, shared link classification (`WorkspaceNavigator.classifyWorkspaceLink`), and one shared `CollectionViewHoverBridge` for all three `UICollectionView` hosts.
- **FR-007**: Hovering or toggling modifier keys MUST NOT trigger full editor, list, or `WorkspaceSplitView` body re-renders; only the floating pill view observes hover and live-modifier state.
- **FR-008**: The pill MUST use native iOS 26 / macOS 26 Liquid Glass styling (`.glassEffect(.regular, in: .capsule)`), semantic typography, SF Symbols from one shared `OpenDispositionPresentation` source shared with `NavigationModifierAction`, `WorkspaceNavigationPolicy.feedforwardSuffix`, `WorkspaceNavigator.workspaceNoteContextActions`, and `MarkdownCardsGridView` context menus, `.allowsHitTesting(false)`, and `Reduce Motion` support.
- **FR-009**: On non-Mac Catalyst platforms (iOS/iPadOS), the feature MUST have zero visual presence and zero runtime hover overhead.

### Key Entities

- **`OpenDispositionPresentation`**: Shared pure presentation record (`actionTitle`, `feedforwardSuffix`, `systemImage`) owned by `OpenDisposition` and reused everywhere an open disposition is displayed.
- **`WorkspaceClassifiedLink`**: Shared pure classification result produced by `WorkspaceNavigator.classifyWorkspaceLink(...)` and consumed by both `openWorkspaceLink(...)` and `NavigationHoverTarget.workspaceLink(...)`.
- **`NavigationHoverTarget`**: Immutable value constructed only via canonical boundary factories (`.note`, `.webURL`, `.workspaceLink`, `.sidebarSelection`) describing a hovered navigation target.
- **`NavigationHoverPreview`**: Pure resolved preview model produced by `WorkspaceNavigationPolicy.hoverPreview(...)`.
- **`NavigationHoverPreviewController`**: Window-scoped `@MainActor @Observable` state holder owning the active `NavigationHoverTarget?` and corner-ducking state.

## Success Criteria

### Measurable Outcomes

- **SC-001**: Pure unit tests verify 100% of `OpenDisposition.presentation(surface:support:)`, `WorkspaceNavigator.classifyWorkspaceLink(...)`, `WorkspaceNavigationPolicy.hoverPreview(...)`, and `NavigationHoverTarget` boundary factory formatting across default bindings, custom `NavigationModifierMap` bindings, `.always` vs `.modifiersOnly` visibility, external URL `⌥` flipping on `.note` vs `.webPane`, Kanban custom `defaultDisposition`, and unsupported/unbound chords.
- **SC-002**: Unit tests verify `NavigationHoverPreviewController` token-safe exit (`endHover(id:)` for stale ID does not clear newer target), `clear()`, and corner avoidance state transitions.
- **SC-003**: Static guardrail check (`python3 apps/ios/scripts/check-ios-guardrails.py`) passes cleanly with zero regressions.
- **SC-004**: Running Mac Catalyst build visually demonstrates the Liquid Glass floating pill on link hover, live modifier switching (`⇧` → Split Right, `⌘` → Background Tab, `⇧⌘` → New Tab, `⌥⌘` → New Window, `⌥` → in App/Browser), quiet plain hover on sidebar/View/Search/Todo/Kanban/breadcrumb targets with modifier-triggered appearance, and corner ducking.
