# Data Model: Mac Hover Action Preview

## Core Types

### `OpenDispositionPresentation` (in `WorkspaceNavigator.swift`)

Single source of truth for action titles, feedforward suffixes, and SF Symbols across:
- `NavigationModifierAction.feedforwardSuffix`
- `WorkspaceNavigationPolicy.feedforwardSuffix(...)`
- `WorkspaceNavigationPolicy.hoverPreview(...)`
- `WorkspaceNavigator.openDispositionContextActions(...)` (backing `workspaceNoteContextActions`, `MarkdownCardsGridView`, `SegmentedProseTextView`, `SegmentedLinkListSection`, `SegmentedInlineViewSection`, and `WorkspaceWebPaneView`)

```swift
struct OpenDispositionPresentation: Equatable, Hashable, Sendable {
    let actionTitle: String
    let feedforwardSuffix: String?
    let systemImage: String
}

extension OpenDisposition {
    func presentation(surface: NavigationSurface, support: DispositionSupport) -> OpenDispositionPresentation
}
```

Mapping:

| `OpenDisposition` | `actionTitle` | `feedforwardSuffix` | `systemImage` |
| --- | --- | --- | --- |
| `.currentPane` (when `support` includes `.externalApp` and `surface != .webPane`) | `"Open in App"` | `"in App"` | `"macwindow"` |
| `.currentPane` (default) | `"Open"` | `nil` | `"arrow.right.circle"` |
| `.split(.right)` | `"Open in Split Right"` | `"in Split Right"` | `"rectangle.split.2x1"` |
| `.split(.left)` | `"Open in Split Left"` | `"in Split Left"` | `"rectangle.split.2x1"` |
| `.split(.down)` | `"Open in Split Below"` | `"in Split Below"` | `"rectangle.split.1x2"` |
| `.split(.up)` | `"Open in Split Above"` | `"in Split Above"` | `"rectangle.split.1x2"` |
| `.newTab` | `"Open in New Tab"` | `"in New Tab"` | `"plus.rectangle.on.rectangle"` |
| `.backgroundTab` | `"Open in Background Tab"` | `"in Background Tab"` | `"rectangle.stack.badge.plus"` |
| `.newWindow` | `"Open in New Window"` | `"in New Window"` | `"macwindow.badge.plus"` |
| `.externalApp` | `"Open in Browser"` | `"in Browser"` | `"safari"` |

`NavigationModifierAction.feedforwardSuffix` derives directly from `disposition.presentation(surface: .launcher, support: .allPaneTargets()).feedforwardSuffix ?? ""`.

### `WorkspaceClassifiedLink` (in `WorkspaceNavigator.swift`)

Shared pure link classification result produced by `WorkspaceNavigator.classifyWorkspaceLink(_ target: String, from sourcePath: String, store: WorkspaceStore) -> WorkspaceClassifiedLink?` and consumed by both `WorkspaceNavigator.openWorkspaceLink(...)` and `NavigationHoverTarget.workspaceLink(...)`:

```swift
enum WorkspaceClassifiedLink: Equatable, Sendable {
    case pluginURL(URL)
    case webURL(URL)
    case externalURL(URL)
    case note(storagePath: String)
    case attachment(assetPath: String, displayName: String)
}
```

### `NavigationHoverVisibility`

```swift
enum NavigationHoverVisibility: Equatable, Hashable, Sendable {
    /// Shown on plain hover and on modifier-overridden hover (links, URLs, web-pane anchors).
    case always
    /// Hidden on plain hover; shown only when held modifiers resolve to a non-default disposition
    /// (sidebar rows, View/Search/Todo rows, Kanban cards, breadcrumbs).
    case modifiersOnly
}
```

### `NavigationHoverTarget`

Immutable value describing a hovered navigation target. Direct memberwise construction is private to `WorkspaceNavigator.swift`; callers use canonical factories so path formatting and link classification never leak into UI views.

| Field | Type | Invariant |
| --- | --- | --- |
| `id` | `String` | Stable token identifying the emitting control/bridge so stale exit events cannot clear a newer target. |
| `destinationLabel` | `String` | Non-empty user-facing destination string formatted exclusively by `LogicalPathCatalog.logicalPath(forStorage:)` or `URL.absoluteString` (never raw `.md` suffixes or internal UUIDs). |
| `support` | `DispositionSupport` | Reuses `WorkspaceNavigator.swift`'s `DispositionSupport`. |
| `surface` | `NavigationSurface` | Reuses `WorkspaceNavigator.swift`'s `NavigationSurface`. |
| `visibility` | `NavigationHoverVisibility` | `.always` for links; `.modifiersOnly` for list/chrome rows. |
| `excludedModifiers` | `Set<NavigationModifiers>` | Optional set of modifier chords reserved by the host control (e.g., `Shift`/`Cmd` multi-selection in `WorkspaceSidebarOutlineView` or `SegmentedLinkListSection`) so hover preview never advertises a navigation action that click intercepts for selection. |

Canonical factories (in `WorkspaceNavigator.swift`):
- `NavigationHoverTarget.note(id:storagePath:catalog:surface:defaultDisposition:visibility:excludedModifiers:)` → formats label via `catalog.logicalPath(forStorage: storagePath)` (backed by Rust `LogicalPathResolver`), uses `DispositionSupport.allPaneTargets(default:)`.
- `NavigationHoverTarget.webURL(id:url:surface:visibility:)` → formats `url.absoluteString`, uses `DispositionSupport.webLink(surface:)`.
- `NavigationHoverTarget.workspaceLink(id:rawTarget:from:store:surface:visibility:excludedModifiers:)` → delegates to `WorkspaceNavigator.classifyWorkspaceLink(rawTarget, from: sourcePath, store: store)`:
  - `.note(storagePath)` → `.note(id:storagePath:catalog: store.pathCatalog, ...)`
  - `.webURL(url)` → `.webURL(...)`
  - `.pluginURL(url)` / `.externalURL(url)` → `url.absoluteString` with `.navigable(default: .externalApp, supported: [.externalApp])`
  - `.attachment(_, displayName)` → `displayName` with `.navigable(default: .externalApp, supported: [.externalApp])`
  - `nil` (unresolved) → trimmed `rawTarget` with `.allPaneTargets()`
- `NavigationHoverTarget.sidebarSelection(id:selection:catalog:surface:visibility:excludedModifiers:)` → delegates `.note(path:)` to `catalog.logicalPath(forStorage:)` and derives `DispositionSupport` matching `WorkspaceNavigationPolicy.resolve(selection:...)`.

### `NavigationHoverPreview`

Pure presentation value returned by `WorkspaceNavigationPolicy.hoverPreview(...)`.

```swift
struct NavigationHoverPreview: Equatable, Hashable, Sendable {
    let presentation: OpenDispositionPresentation
    let destinationLabel: String
    let disposition: OpenDisposition
}
```

## Pure Resolution Rules (`WorkspaceNavigationPolicy.hoverPreview`)

```swift
static func hoverPreview(
    for target: NavigationHoverTarget,
    modifiers: NavigationModifiers,
    modifierMap: NavigationModifierMap = .defaults
) -> NavigationHoverPreview?
```

1. Guard `case .navigable(let defaultDisposition, _) = target.support` else return `nil`.
2. If `!modifiers.isEmpty && target.excludedModifiers.contains(modifiers)`, return `nil` (host claims this modifier chord for selection/editing, not navigation).
3. Compute `resolved = WorkspaceNavigationPolicy.resolve(support: target.support, surface: target.surface, modifiers: modifiers, modifierMap: modifierMap)`.
4. If `target.visibility == .modifiersOnly` and (`modifiers.isEmpty` or `resolved == defaultDisposition`), return `nil`.
5. Return `NavigationHoverPreview(presentation: resolved.presentation(surface: target.surface, support: target.support), destinationLabel: target.destinationLabel, disposition: resolved)`.

## State Machine (`NavigationHoverPreviewController`)

Owned per window (`@State` on `WorkspaceSplitView`, injected via `@Environment(\.navigationHoverPreview)`).

| State Property | Type | Transitions |
| --- | --- | --- |
| `activeTarget` | `NavigationHoverTarget?` | `beginHover(target)` sets `activeTarget = target`; `endHover(id:)` clears only when `activeTarget?.id == id`; `clear()` unconditionally clears (on click/navigation, tab switch, window deactivation). |
| `prefersTrailingCorner` | `Bool` | `updatePointerAvoidance(inBottomLeadingZone:)` sets `true` when pointer enters bottom-leading avoidance zone (`x < 380 && y > height - 76`), `false` when it leaves. |
