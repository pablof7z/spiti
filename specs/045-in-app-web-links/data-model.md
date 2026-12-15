# Data Model: In-App Web Links (Mac Split Panes & Background Tabs)

**Feature**: `045-in-app-web-links` | **Date**: 2026-12-15

## 1. Workspace Selection (`WorkspaceSidebarSelection`)

Existing enum in `apps/ios/Spiti/WorkspaceSplitView.swift`, extended with one additive case:

| Case | Associated Values | Notes |
|------|-------------------|-------|
| `.home` | — | Existing |
| `.agent` | — | Existing |
| `.savedView(id: String)` | `id` | Existing |
| `.search` | — | Existing |
| `.note(path: String)` | `path` | Existing |
| `.newDraft(directory: String)` | `directory` | Existing |
| `.web(url: String)` *(new)* | `url`: canonical `http://` or `https://` URL string | `activeNotePath` returns `nil`; `isWeb` helper returns `true`. Equality/hash depends only on `url`, not async page title. |

### Validation Rules
- `WorkspacePath.webURL(from: String) -> URL?` MUST accept only `http` and `https` schemes with a non-empty `host`.
- `file:`, `javascript:`, `data:`, `mailto:`, `tel:`, `sms:`, `spiti:`, `household-member:`, and malformed strings MUST return `nil` and MUST NEVER construct `.web(url:)`.

## 2. Pane State (`WorkspacePaneState`)

Existing struct in `apps/ios/Spiti/WorkspaceLayoutModels.swift`, extended with optional web display metadata:

| Field | Type | Default | Notes |
|-------|------|---------|-------|
| `id` | `UUID` | `UUID()` | Existing stable identity (also keys `WorkspaceWebViewPool`) |
| `selection` | `WorkspaceSidebarSelection` | `.home` | Existing (now supports `.web(url:)`) |
| `webTitle` *(new)* | `String?` | `nil` | Last known `<title>` for `.web` selection; cleared when navigating to a non-web selection |
| `detailNavPath` | `[WorkspaceDestination]` | `[]` | Existing |
| `agentNavPath` | `[AgentSessionsView.AgentSessionRoute]` | `[]` | Existing |
| `history` | `[WorkspaceSidebarSelection]` | `[selection]` | Existing pane history |
| `historyIndex` | `Int` | `history.count - 1` | Existing |
| `pendingAutoFocusPath` | `String?` | `nil` | Existing |

### Display Title Resolution (`displayTitle(using:)`)
For `.web(let urlString)`:
1. If `webTitle` is non-empty after trimming whitespace, return `webTitle`.
2. Else if `URL(string: urlString)?.host` is non-empty, return the host (stripping leading `www.`).
3. Else return `urlString`.

### Tab Strip Icon Resolution
For `.web`: SF Symbol `"globe"` (monochrome tint matching active/inactive tab state in `WorkspaceTabStripCell`).

## 3. Persisted Layout (`PersistedPaneSelection` & `WorkspaceLayoutSnapshot`)

Existing Codable types in `apps/ios/Spiti/WorkspaceLayoutModels.swift`:

- `WorkspaceLayoutSnapshot.currentVersion` remains `1` (backward-compatible additive decoding).
- `PersistedPaneSelection` adds:
  - `case web(url: String, title: String?)`
  - JSON encoding: `{"kind": "web", "url": "https://...", "title": "Optional Title"}`
  - Decoding validates `WorkspacePath.webURL(from: url) != nil`; if a corrupted snapshot contains an invalid/non-HTTP URL, decode gracefully falls back to `.home` instead of failing the entire workspace layout restore.
- `PersistedSplitNode.leaf(id: UUID, selection: PersistedPaneSelection)` converts `.web(url, title)` into `WorkspacePaneState(id: id, selection: .web(url: url), webTitle: title)`.

### Persistence Triggers
- Opening a web tab or split pane persists immediately via `WorkspaceLayoutController.persistImmediately()`.
- Live URL redirects or in-pane web navigation update the pane's `.web(url:)` and `webTitle` via `WorkspaceLayoutController.updateWebPane(id:url:title:)` using the existing debounced persistence path (`scheduleDebouncedPersist()`) so rapid redirects do not thrash disk I/O.

## 4. Runtime Web Session Pool (`WorkspaceWebViewPool`, Mac Catalyst Only)

Ephemeral `@MainActor` registry (not persisted to disk) managing live `WKWebView` instances per pane:

| Field / State | Type | Purpose |
|---------------|------|---------|
| `entries` | `[UUID: WebPaneSession]` | Keyed by `WorkspacePaneState.id`; created lazily ONLY when a `.web` pane mounts in the active tab |
| `accessOrder` | `[UUID]` | LRU tracking for soft memory cap (max 8 live `WKWebView` instances; never evicts a pane visible in the active tab) |
| `WebPaneSession.webView` | `WKWebView` | Isolated `WKWebsiteDataStore.default()`, native delegates attached |
| `WebPaneSession.currentURL` | `URL` | Tracks live URL (updated on navigation/redirect) |
| `WebPaneSession.title` | `String?` | Tracks live page title |
| `WebPaneSession.canGoBack` / `canGoForward` | `Bool` | Drives header buttons and `⌘[` / `⌘]` routing |
| `WebPaneSession.isLoading` / `estimatedProgress` | `Bool` / `Double` | Drives Reload/Stop toggle and native `ProgressView` |
| `WebPaneSession.loadError` | `WebPaneLoadError?` | Captures attempted URL + localized description for `ContentUnavailableView` |

### State Transitions
1. **Restored background tab**: Exists in `WorkspaceLayoutController.tabs` with `.web(url:)` + `webTitle`; **no** `WebPaneSession` in `WorkspaceWebViewPool` (zero network/RAM cost).
2. **Tab selected / pane mounted**: `WorkspaceWebPaneView` requests `pool.session(for: pane.id, initialURL: url)` → creates `WKWebView` and loads `initialURL` once.
3. **In-pane navigation / redirect**: `WKWebView` KVO updates `currentURL`, `title`, `canGoBack`, `canGoForward`, `isLoading`, `estimatedProgress` → notifies `WorkspaceLayoutController.updateWebPane(id:url:title:)`.
4. **Load failure**: Sets `loadError` (ignoring `NSURLErrorCancelled` / policy cancellations) → displays `ContentUnavailableView` with Retry and Open in Browser.
5. **Pane or tab closed / group switched**: `WorkspaceLayoutController` evicts closed `paneID`s from `WorkspaceWebViewPool`, stopping loads and releasing the `WKWebView`.
