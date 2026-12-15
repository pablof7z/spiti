# Research: In-App Web Links (Mac Split Panes & Background Tabs)

**Feature**: `045-in-app-web-links` | **Date**: 2026-12-15

## 1. Web Rendering Engine on Mac Catalyst

- **Decision**: Use `WebKit.WKWebView` wrapped in a Mac Catalyst `UIViewRepresentable` (`WorkspaceWebViewRepresentable`), compiled under `#if targetEnvironment(macCatalyst)`.
- **Rationale**:
  - `SFSafariViewController` cannot be embedded in a split pane or tab, and on Mac Catalyst presenting it simply hands off to the external default browser.
  - `SpitiMacCatalyst.entitlements` already grants `com.apple.security.network.client = true`, so outbound `http`/`https` requests work under App Sandbox with zero entitlement changes.
  - `WKWebView` works cleanly on `MACOSX_DEPLOYMENT_TARGET: "14.5"` and iOS 26.0 Catalyst SDK without availability guards (respecting the `no-ios-availability-guard` guardrail).
  - `WKNavigationDelegate` exposes `WKNavigationAction.modifierFlags` directly for in-page `⌘+Click`, `⇧+Click`, and `⌥+Click` routing, and `WKUIDelegate` handles `target="_blank"` new-window requests cleanly.
- **Alternatives considered**:
  - SwiftUI `WebView` (macOS 26 / iOS 26): rejected because `apps/ios/project.yml` sets `MACOSX_DEPLOYMENT_TARGET: "14.5"`, and `WKWebView` gives direct control over `WKNavigationAction.modifierFlags`, `createWebViewWith`, and `file:` blocking.
  - `SFSafariViewController`: rejected because Mac Catalyst does not embed it in-app.

## 2. Modeling Web Panes in Workspace Layout & Persistence

- **Decision**: Add `case web(url: String)` to `WorkspaceSidebarSelection`, add `webTitle: String? = nil` to `WorkspacePaneState`, and add `case web(url: String, title: String?)` to `PersistedPaneSelection` (keeping `WorkspaceLayoutSnapshot.currentVersion = 1` with backward-compatible Codable decoding).
- **Rationale**:
  - Storing `url` on `WorkspaceSidebarSelection.web(url:)` lets every existing layout operation (`createTab`, `createBackgroundTab`, `splitPane`, `navigatePane`, `closePane`, `swapPanes`, `goBack`/`goForward`) work uniformly for notes and web panes.
  - Keeping `webTitle` on `WorkspacePaneState` (rather than inside `WorkspaceSidebarSelection` equality) prevents SwiftUI view identity churn or duplicate pane history entries when a page's `<title>` loads asynchronously.
  - Encoding `web` in `PersistedPaneSelection` with `kind: "web"`, `url`, and optional `title` is 100% backward-compatible with existing v1 `WorkspaceLayoutSnapshot` JSON files on disk.
  - `WorkspaceTab.displayTitle(using:)` and `WorkspaceTabStripItem` immediately render the saved `webTitle` (falling back to the URL's host, then the raw URL) with the SF Symbol `"globe"` before the web view is ever instantiated.
- **Alternatives considered**:
  - Putting `title` inside `WorkspaceSidebarSelection.web(url:title:)`: rejected because async title updates would mutate selection equality and history entries.
  - Bumping `WorkspaceLayoutSnapshot.currentVersion` to 2: unnecessary because adding a new `Kind` enum case is strictly additive and decodes existing v1 snapshots without migration loss.

## 3. Lazy Loading & WebView Lifecycle Across Tab Switches

- **Decision**: Maintain a `@MainActor` `WorkspaceWebViewPool` owned by the workspace view/controller, keyed by `pane.id`, that instantiates a `WKWebView` lazily only when a `.web` pane is actually mounted/visible in the active tab, reuses it across tab switches during the session, and tears it down when its pane or tab is closed (plus LRU eviction above a soft cap of 8 live web views).
- **Rationale**:
  - On app launch with persisted background web tabs, `WorkspaceSplitView` only renders `controller.activeTab`; inactive tabs never mount a `WorkspaceWebPaneView` and therefore never create a `WKWebView` or perform network requests (satisfying FR-010 and SC-003).
  - Once the user visits a web tab and switches briefly to a note tab and back, reusing the pooled `WKWebView` preserves scroll position, DOM state, and back/forward list without re-fetching the page.
  - Evicting on `closePane` / `closeTab` and capping live instances bounds WebContent memory.
- **Alternatives considered**:
  - Creating a fresh `WKWebView` on every SwiftUI view mount without pooling: rejected because switching tabs back and forth would reload web pages and lose scroll position and web history.
  - Eagerly pre-creating `WKWebView`s for all restored tabs: rejected because it violates FR-010 and burns RAM/network on launch.

## 4. Modifier+Click & Context-Menu Routing Across All Link Entry Points

- **Decision**: Centralize web-link eligibility in `WorkspacePath.webURL(from:)` (strictly `http` / `https` with non-empty host) and route all Mac Catalyst web link activations through a single workspace environment handler (`workspaceOpenWebLink`) and existing `MacKeyModifiers` tracker:
  - **Notes (Read & Edit)**: `WorkspaceViews.handleOpenLinkedTarget` checks `WorkspacePath.webURL(from:)` on Mac Catalyst: `⌘+Click` → background tab, `⇧+Click` → vertical split right (fallback to foreground tab if no room), unmodified plain click → `openURL(url)` (external default browser).
  - **Contact URL Properties**: `NotePropertiesView` `.url` button checks `MacKeyModifiers` on Mac Catalyst (same `⌘+Click` / `⇧+Click` / plain click external) and exposes a native `.contextMenu` with Split Right, Split Below, New Tab, Open in Default Browser.
  - **Agent Chat Messages**: `AgentChatView` `OpenURLAction` checks `MacKeyModifiers` on Mac Catalyst for `http`/`https` links (same routing; plain click returns `.systemAction` to external browser).
  - **Read-Mode Link Context Menu**: `MarkdownReadView.swift` (`UITextViewDelegate.menuConfigurationFor`) recognizes both internal links and external `http`/`https` links; for `http`/`https`, it shows **Open in Split Right**, **Open in Split Below**, **Open in New Tab**, and **Open in Default Browser**.
  - **Inside `WKWebView`**: `WKNavigationDelegate.decidePolicyFor` inspects `navigationAction.modifierFlags` (and `MacKeyModifiers` fallback) on `.linkActivated`: `.option` → external browser, `.command` → background tab, `.shift` → vertical split right (fallback to foreground tab), unmodified → `.allow` (in-pane navigation).
- **Rationale**: Reuses the exact `⌘+Click` / `⇧+Click` gestures already shipped in `WorkspaceSplitView.handleMacModifiedOpen` and `MacKeyModifiers`, ensures zero divergence between internal and web link muscle memory, and guarantees non-web schemes (`mailto:`, `tel:`, `sms:`, `spiti:`, `household-member:`) never enter a web pane.
- **Alternatives considered**:
  - Tracking modifiers only inside `MarkdownReadView`: rejected because links also appear in `SegmentedNoteEditor`, `NotePropertiesView`, `AgentChatView`, and inside `WKWebView`.

## 5. Unified Native Web Pane Header & Shortcut Integration

- **Decision**: Render a single compact native header bar (via SwiftUI `.safeAreaBar(edge: .top)` with plain native `Button` controls and native `Menu`—zero `.ultraThinMaterial`/`.thinMaterial`) for `.web` panes, combining web navigation (Back, Forward, Reload/Stop, host/title with URL tooltip, Copy Link, Open in Browser) with standard multi-pane controls (drag-to-swap handle, Split Right, Split Below, Close) when in multi-pane mode. Wire `⌘[`/`⌘]` (`goBack`/`goForward` in `WorkspaceCommandActions`) to check the active web pane's `WKWebView.canGoBack`/`canGoForward` first before falling back to pane history.
- **Rationale**:
  - Avoids stacked double headers when a web pane is inside a split layout.
  - Complies with `no-custom-material-chrome` in `apps/ios/scripts/check-ios-guardrails.py` and Apple HIG.
  - `MacWorkspaceCommandRouter.shared.actions` already bypasses SwiftUI `@FocusedValue` loss when a UIKit view (`WKWebView`) holds first responder, so `⌘W`, `⌘T`, `⌘D`, `⇧⌘D`, `⌘[`, `⌘]`, `⌥⌘Arrow`, `⇧⌘[`/`⇧⌘]`, and `⌘1–9` remain reliable.
  - Clicking inside a `WKWebView` triggers `onFocusPane(pane.id)` via a non-interfering `UIGestureRecognizer` (`cancelsTouchesInView = false`, `shouldRecognizeSimultaneouslyWith = true`) so active-pane focus borders and keyboard routing always follow the clicked web pane.
- **Alternatives considered**:
  - Stacking a separate web toolbar underneath `macGenericPaneHeaderBar`: rejected because it wastes vertical space in horizontal splits and duplicates title/navigation chrome.
  - Custom material floating pill toolbar: rejected because it violates `no-custom-material-chrome`.

## 6. Security, Privacy & Error Handling

- **Decision**:
  - Enforce a strict scheme allowlist (`http`, `https`) in `WorkspacePath.webURL(from:)` and `WKNavigationDelegate.decidePolicyFor`. Explicitly `.cancel` `file:`, `javascript:` (for top-level navigation), and unknown schemes; hand off `mailto:`, `tel:`, `sms:`, `spiti:` to `UIApplication.shared.open` / Spiti deep links.
  - Use `WKWebsiteDataStore.default()` (app-sandboxed, isolated from household Markdown folders and peer sync).
  - Display native `ContentUnavailableView` on provisional/navigation failure (ignoring `NSURLErrorCancelled` / WebKit frame-load-interrupted errors from policy cancellations) with attempted URL, error description, **Retry**, and **Open in Browser**.
- **Rationale**: Directly satisfies Constitution Principle II (Privacy by Default) and FR-005, FR-011, FR-013.
