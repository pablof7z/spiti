# Contract: Navigation Hover Preview & Unified Navigation Wrapper

## 1. Pure Policy, Presentation & Link Classification Contract (`WorkspaceNavigator.swift`)

```swift
struct OpenDispositionPresentation: Equatable, Hashable, Sendable {
    let actionTitle: String
    let feedforwardSuffix: String?
    let systemImage: String
}

extension OpenDisposition {
    func presentation(surface: NavigationSurface, support: DispositionSupport) -> OpenDispositionPresentation
}

enum WorkspaceClassifiedLink: Equatable, Sendable {
    case pluginURL(URL)
    case webURL(URL)
    case externalURL(URL)
    case note(storagePath: String)
    case attachment(assetPath: String, displayName: String)
}

extension WorkspaceNavigator {
    static func classifyWorkspaceLink(
        _ target: String,
        from sourcePath: String,
        store: WorkspaceStore
    ) -> WorkspaceClassifiedLink?

    static func openDispositionContextActions(
        dispositions: [OpenDisposition],
        surface: NavigationSurface,
        support: DispositionSupport,
        handler: @escaping (OpenDisposition) -> Void
    ) -> [UIMenuElement]
}

extension WorkspaceNavigationPolicy {
    static func hoverPreview(
        for target: NavigationHoverTarget,
        modifiers: NavigationModifiers,
        modifierMap: NavigationModifierMap = .defaults
    ) -> NavigationHoverPreview?
}
```

**Single-consumption end-to-end click contract (zero dual paths)**:
- Modifier consumption (`MacKeyModifiers.consumeCurrent()`) happens **only** at the input boundary:
  - SwiftUI targets: inside `NavigationTargetButton`
  - UIKit/WebKit targets: inside the tap/selection/navigation handler of `SegmentedProseTextView`, `WorkspaceSidebarOutlineView`, `SegmentedLinkListSection`, `ReadOnlyLinkList`, and `WorkspaceWebPaneView`
  - Plugin navigation boundaries (`openPluginPath`, `openPluginPaneTarget` in `WorkspaceViews.swift`) when a plugin invokes `PluginNavigationHost` without an explicit disposition
- Resolved `OpenDisposition` is passed explicitly end-to-end across every intermediate callback and navigator helper in one wave:
  - `MarkdownBlockRenderContext.onOpenLink: (String, OpenDisposition) -> Void`
  - `NoteEditorView.handleOpenLinkedTarget(_:disposition:)`
  - `WorkspaceNavigator.openExternalURL(_:surface:disposition:openURL:openWebLink:)`
  - `WorkspaceNavigator.openWorkspaceLink(_:from:store:surface:disposition:openURL:openWebLink:onOpenWebURL:onOpenNote:onOpenAttachment:onMissingAttachment:)` with `onOpenNote: (String, OpenDisposition) -> Void`
  - `WorkspaceNavigator.openKanbanCardNote(path:disposition:openLinkInSplit:onOpenPage:)`
  - `ReadOnlyLinkList.onOpen: (String, OpenDisposition) -> Void` (`ViewDetailView.swift`, `SearchView.swift`)
  - `SegmentedInlineViewSection.swift` (`openWorkspaceLink` + context menus)
  - `WorkspaceViews.openEntry(_:disposition:)`
- Delete `WorkspaceSplitView.handleMacModifiedOpen` and all fallback `MacKeyModifiers.consumeCurrent()` reads inside `openExternalURL`, `openKanbanCardNote`, and `openEntry`.

## 2. Environment & Controller Contract (`NavigationHoverPreview.swift`)

```swift
@MainActor
@Observable
final class NavigationHoverPreviewController {
    private(set) var activeTarget: NavigationHoverTarget?
    private(set) var prefersTrailingCorner: Bool = false

    func beginHover(_ target: NavigationHoverTarget)
    func endHover(id: String)
    func clear()
    func updatePointerAvoidance(inBottomLeadingZone: Bool)
}

extension EnvironmentValues {
    @Entry var navigationHoverPreview: NavigationHoverPreviewController? = nil
}
```

## 3. Unified SwiftUI Navigation Wrapper Contract (`NavigationHoverPreview.swift`)

```swift
/// Wraps any SwiftUI navigation button so hover preview and modifier-click resolution
/// share one `NavigationHoverTarget` declaration and consume modifiers exactly once.
struct NavigationTargetButton<Label: View>: View {
    let target: NavigationHoverTarget
    let action: (OpenDisposition) -> Void
    @ViewBuilder let label: () -> Label
}

extension View {
    /// Attaches hover preview reporting for SwiftUI navigation views whose activation
    /// is owned by an enclosing native control.
    func navigationHoverTarget(_ target: NavigationHoverTarget?) -> some View
}
```

**Behavior on Mac Catalyst**:
- `NavigationTargetButton` resolves `WorkspaceNavigationPolicy.resolve(...)` once using `MacKeyModifiers.consumeCurrent().union(MacKeyModifiers.currentHardwareModifiers())` and `KeymapStore.shared.navigationModifiers`, calls `controller?.clear()`, and invokes `action(disposition)`.
- `.navigationHoverTarget(target)` calls `controller?.beginHover(target)` on hover enter and `controller?.endHover(id: target.id)` on hover exit and `onDisappear`.

**Behavior on iOS / iPadOS**:
- `NavigationTargetButton` resolves the target's `defaultDisposition` and invokes `action(disposition)` with zero hover overhead.
- `.navigationHoverTarget(_:)` returns `self` unchanged.

## 4. Shared UIKit & WebKit Hover Bridge Contracts

### Shared `CollectionViewHoverBridge` (`NavigationHoverPreview.swift`)

```swift
#if targetEnvironment(macCatalyst)
@MainActor
final class CollectionViewHoverBridge: NSObject {
    init(
        collectionView: UICollectionView,
        hoverTokenPrefix: String,
        resolveTarget: @escaping (IndexPath) -> NavigationHoverTarget?,
        onHoverTargetChange: @escaping (NavigationHoverTarget?) -> Void
    )
    func clearHover()
}
#endif
```

### Host Click/Selection Parity Rules

- **`WorkspaceSidebarOutlineView`**: Tighten `didSelectItemAt`'s multi-select intercept on `.note` rows from `contains(.shift)` / `contains(.command)` to exact single-modifier checks (`modifiers == [.shift]` and `modifiers == [.command]`) via a shared host helper consulted by both `didSelectItemAt` and `CollectionViewHoverBridge`. Pass `excludedModifiers: [.shift, .command]` to `NavigationHoverTarget.sidebarSelection(...)` for `.note` rows so `Shift+Click` and `Cmd+Click` keep multi-selection without misleading hover previews, while multi-key navigation chords (`⇧⌘` New Tab, `⌥⌘` New Window) both preview and execute cleanly. For `.pinned`, `.home`, `.view`, and `.search` rows (which never multi-select), `excludedModifiers` is empty.
- **`SegmentedLinkListSection`**: Tighten `didSelectItemAt`'s editable multi-select intercept from `contains(.shift)` / `contains(.command)` to exact single-modifier checks (`modifiers == [.shift]` and `modifiers == [.command]`) via a shared host helper consulted by both `didSelectItemAt` and `CollectionViewHoverBridge`. When `allowsEditing && (isNoteActivelyEditing || isListFocused || !selectedRowIDs.isEmpty)`, clicking edits inline or toggles selection rather than opening the link, so `resolveTarget` returns `nil`. Otherwise, when `allowsEditing == true`, pass `excludedModifiers: [.shift, .command]` to match `didSelectItemAt` 1:1.
- **`NoteEditorView.handleOpenLinkedTarget(_:disposition:)`**: For `.note(resolved)` targets, route `.currentPane` to `onNavigate(.file(path: resolved, autoFocus: ...))` and any non-`.currentPane` disposition directly to `@Environment(\.workspaceOpenResolvedNote)` (deleting `WorkspaceSplitView.handleMacModifiedOpen`).

### All Non-SwiftUI Host Bridges

| Host View | Mechanism | Target Factory | Visibility | Cleanup |
| --- | --- | --- | --- | --- |
| `SegmentedProseTextView` | `UIHoverGestureRecognizer` + `interactiveHit(at:in:)` | `NavigationHoverTarget.workspaceLink(...)` | `.always` | `.ended` / `.cancelled` / nil hit / tap / dismantle |
| `WorkspaceSidebarOutlineView` | `CollectionViewHoverBridge` | `NavigationHoverTarget.sidebarSelection(..., catalog:)` | `.modifiersOnly` | `.ended` / `.cancelled` / nil indexPath / selection / dismantle |
| `SegmentedLinkListSection` | `CollectionViewHoverBridge` | `NavigationHoverTarget.workspaceLink(...)` | `.always` (or `nil` during inline edit) | `.ended` / `.cancelled` / nil indexPath / tap / dismantle |
| `ReadOnlyLinkList` (`LinkListDisplayCell.swift`) | `CollectionViewHoverBridge` | `NavigationHoverTarget.note(..., catalog:)` | `.modifiersOnly` | `.ended` / `.cancelled` / nil indexPath / tap / dismantle |
| `WorkspaceWebPaneView` | `WKUserScript` (`a[href]` mouseover/mouseout/focusin/focusout) -> weak `WKScriptMessageHandler` (`spitiLinkHover`) -> `WebPaneNavigationPolicy.classify(...)` | `NavigationHoverTarget.webURL(...)` | `.always` | `null` payload / disallowed scheme / navigation start / `deinit` |

*Scope note*: `MarkdownInlineTextView` renders cached SwiftUI `Text(AttributedString)` inside unfocused table cells and checklist text where SwiftUI offers no per-link hover hit-testing; it is intentionally excluded rather than reporting an inaccurate whole-cell target.

## 5. Floating Pill UI Contract

- Rendered as a single overlay inside `WorkspaceSplitView` (Mac Catalyst only, covering both main and detached windows).
- Styling: `.glassEffect(.regular, in: .capsule)`, `.caption` semantic font, single line with `.truncationMode(.middle)`, max width `480pt`, `.allowsHitTesting(false)`.
- Accessibility identifier: `"mac-hover-action-preview-pill"` (with combined label `"<actionTitle> <destinationLabel>"` for XCTest inspection).
- Alignment: `.bottomLeading` by default, shifting to `.bottomTrailing` when `controller.prefersTrailingCorner == true`.
