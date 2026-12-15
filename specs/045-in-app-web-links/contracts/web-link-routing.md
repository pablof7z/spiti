# Interface Contract: Mac Web Link Routing & Web Pane Actions

**Feature**: `045-in-app-web-links` | **Date**: 2026-12-15

## 1. URL Eligibility Contract (`WorkspacePath.webURL(from:)`)

```swift
static func webURL(from target: String) -> URL?
```

- **Accepts**: Trimmed strings parsing to a `URL` whose lowercased `scheme` is `"http"` or `"https"` and whose `host` is non-empty.
- **Rejects (returns `nil`)**: Relative note paths, wikilinks, `mailto:`, `tel:`, `sms:`, `spiti:`, `household-member:`, `file:`, `javascript:`, `data:`, empty or malformed strings.

## 2. Link Open Modes (`WorkspaceLinkOpenMode`)

Existing enum in `apps/ios/Spiti/MarkdownReadView.swift`, extended for external browser explicit action:

```swift
enum WorkspaceLinkOpenMode {
    case splitVertical       // Open in Split Right
    case splitHorizontal     // Open in Split Below
    case newTab              // Open in New Tab (foreground)
    case backgroundTab       // Open in Background Tab (Cmd+Click)
    case externalBrowser     // Open in Default Browser (Option+Click or context menu)
}
```

## 3. Modifier+Click Matrix (Mac Catalyst)

| Source Surface | Plain Click | `⌘+Click` | `⇧+Click` | `⌥+Click` | `target="_blank"` |
|----------------|-------------|-----------|-----------|-----------|-------------------|
| Note (Read Mode) | External default browser | In-app background tab (right of active) | In-app vertical split right (fallback: foreground tab) | External default browser | — |
| Note (Edit Mode) | External default browser | In-app background tab | In-app vertical split right (fallback: foreground tab) | External default browser | — |
| Contact URL Property | External default browser | In-app background tab | In-app vertical split right (fallback: foreground tab) | External default browser | — |
| Agent Chat Message | External default browser | In-app background tab | In-app vertical split right (fallback: foreground tab) | External default browser | — |
| Link inside Open Web Pane | Navigate in same web pane | In-app background tab | In-app vertical split right (fallback: foreground tab) | External default browser | New foreground in-app tab (background if `⌘` held) |
| Non-`http(s)` Link (anywhere) | OS / Spiti deep-link handler (`file:` blocked in web panes) | Same | Same | Same | Blocked / OS handler |

## 4. Context Menu Contract (Mac Catalyst, `http`/`https` links)

1. **Open in Split Right** (`rectangle.split.2x1`) → `.splitVertical`
2. **Open in Split Below** (`rectangle.split.1x2`) → `.splitHorizontal`
3. **Open in New Tab** (`plus.rectangle.on.rectangle`) → `.newTab`
4. **Open in Default Browser** (`safari`) → `.externalBrowser`

## 5. Web Pane Header & Keyboard Shortcut Contract

### Header Controls (Single Unified Native Bar)
- **Back** (`chevron.backward`) — enabled when `session.canGoBack || pane.canGoBack`
- **Forward** (`chevron.forward`) — enabled when `session.canGoForward || pane.canGoForward`
- **Reload / Stop** (`arrow.clockwise` / `xmark`) — stops if `isLoading`, reloads otherwise
- **Title / Host Label** — current page title or host, full URL in `.help(...)` tooltip
- **Copy Link** (`link`) — copies `currentURL.absoluteString` to `UIPasteboard.general`
- **Open in Browser** (`arrow.up.right.square`) — opens `currentURL` in the system default browser
- **Multi-Pane Controls** (when `isMultiPane == true`) — drag-to-swap handle + standard Split/Close controls matching `macGenericPaneHeaderBar`

### Keyboard Shortcuts (When Web Pane Is Active)
- `⌘[` → `wkWebView.goBack()` if `canGoBack`, else `layoutController.goBack(inPane:)`
- `⌘]` → `wkWebView.goForward()` if `canGoForward`, else `layoutController.goForward(inPane:)`
- `⌘W` → closes active web pane (or active web tab; if single tab + single web pane, navigates back to `.home`)
- `⌘T`, `⌘D`, `⇧⌘D`, `⌥⌘Arrow`, `⇧⌘[`, `⇧⌘]`, `⌘1–9` → routed through `MacWorkspaceCommandRouter.shared.actions` identically to note panes.
