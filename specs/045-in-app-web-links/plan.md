# Implementation Plan: In-App Web Links (Mac Split Panes & Background Tabs)

**Branch**: `045-in-app-web-links` | **Date**: 2026-12-15 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/045-in-app-web-links/spec.md`

## Summary

Add Mac Catalyst in-app web panes and tabs (`WKWebView`) as first-class destinations in Spiti+'s existing `WorkspaceLayoutController` tab and recursive split-pane workspace. Unmodified plain clicks on `http`/`https` links from notes, contact properties, and Agent messages continue opening in the user's external default browser, while `⌘+Click` opens a background web tab, `⇧+Click` opens a vertical split pane right (with clean fallback to a new tab if the pane cannot split), and right-click context menus expose **Open in Split Right**, **Open in Split Below**, **Open in New Tab**, and **Open in Default Browser**. Each web pane uses a single unified native header bar (Back, Forward, Reload/Stop, host/title, Copy Link, Open in Browser, plus split/close controls in multi-pane mode), honors `⌘+Click` / `⇧+Click` / `⌥+Click` / `target="_blank"` inside loaded pages, persists locally per household group with lazy loading of background tabs, and remains strictly isolated from household files and iOS/iPadOS/Android builds.

## Technical Context

**Language/Version**: Swift 5.0 (Xcode 16+ / iOS 26.0 SDK, Mac Catalyst target)
**Primary Dependencies**: SwiftUI, UIKit, WebKit (`WKWebView`, `WKNavigationDelegate`, `WKUIDelegate`), `NotesPeer` (unchanged)
**Storage**: Local per-group JSON via existing `WorkspaceLayoutStore` (Application Support, never synced) + app-sandboxed `WKWebsiteDataStore.default()`
**Testing**: XCTest (`SpitiTests` on Mac Catalyst), `python3 apps/ios/scripts/check-ios-guardrails.py`, iOS simulator compile check, manual Mac Catalyst E2E verification
**Target Platform**: Mac Catalyst (`MACOSX_DEPLOYMENT_TARGET: "14.5"`, `SUPPORTS_MACCATALYST: YES`) for v1; iOS 26.0 build must remain unchanged and warning-free
**Project Type**: Native Apple workspace app (`apps/ios/Spiti`)
**Performance Goals**: Zero network requests or `WKWebView` instantiations for restored background web tabs at launch; instant tab switching with pooled `WKWebView`s (LRU soft cap: 8); debounced layout persistence on web redirects
**Constraints**: Must pass `check-ios-guardrails.py` (`no-ios-availability-guard`, `no-custom-material-chrome`, `pbxproj-in-sync`); native SwiftUI/UIKit/WebKit controls only; strict `http`/`https` allowlist blocking `file:` access; zero changes to household Markdown files or CRDT sync
**Scale/Scope**: 1 new Mac-only Swift file (`WorkspaceWebPaneView.swift`), targeted extensions to 7 existing Swift files, and 1 new unit test file (`WorkspaceWebLinkTests.swift`)

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: Pass — No automated agent actions or background writes are added; all web navigation is explicitly user-initiated.
- **II. Privacy by Default**: Pass — Web panes use app-sandboxed `WKWebsiteDataStore.default()`, block `file:` URLs, never read or expose household Markdown files or credentials, and never sync open web tabs across devices or household members.
- **III. Clear App Ownership**: Pass — Reuses Spiti+'s existing `WorkspaceLayoutController`, `WorkspaceLayoutStore`, and `MacKeyModifiers` without adding new packages, daemons, or Markdown schema changes.
- **IV. Reliable and Reversible Changes**: Pass — Additive `PersistedPaneSelection.web` decoding keeps existing v1 layout snapshots compatible and falls back to `.home` on invalid URLs; household Markdown files are never modified.
- **V. Verification on Real Workflows**: Pass — Covered by unit tests (`WorkspaceWebLinkTests`, `WorkspaceLayoutTests`), `check-ios-guardrails.py`, and synthetic Mac Catalyst end-to-end verification in [quickstart.md](quickstart.md).

**Post-Design Re-Check**: All five principles remain satisfied after Phase 1 design. No constitution violations or exceptions required.

## Native UI Component Commitment

Every new UI surface in this feature uses real native Apple components (no hand-rolled mimics and no `.ultraThinMaterial`/`.thinMaterial` chrome) and includes a **positive runtime UIKit hierarchy test** in `SpitiTests/WorkspaceWebLinkTests.swift` (mounting the view in `UIHostingController` inside a live `UIWindow` and asserting the real UIKit/WebKit class exists in the view tree):

| UI Surface | Native Platform Class | Runtime UIKit Hierarchy Test |
|------------|-----------------------|------------------------------|
| Embedded web page content | `WebKit.WKWebView` wrapped in `UIViewRepresentable` (`#if targetEnvironment(macCatalyst)`) | Mount `WorkspaceWebPaneView` in `UIHostingController` and assert a live `WKWebView` descendant exists in the view hierarchy when visible |
| Web pane navigation & action bar | Native SwiftUI `.safeAreaBar(edge: .top, spacing: 0)` hosting standard SwiftUI `Button` controls (`.buttonStyle(.plain)`), native `Menu` for overflow/split actions, and native `ProgressView(value:)` (zero `.ultraThinMaterial`/`.thinMaterial`) | Mount `WorkspaceWebPaneView` in `UIHostingController` and assert native `UIButton` / bar controls and `UIProgressView` (while loading) exist in the live hierarchy without custom material views |
| Web load error state | Native SwiftUI `ContentUnavailableView` with standard `Button` actions (**Retry**, **Open in Browser**) | Mount `WorkspaceWebPaneView` with a simulated load error in `UIHostingController` and assert the `ContentUnavailableView` / `UIContentUnavailableView` error surface and action buttons are present in the live hierarchy |
| Note read-mode link context menu | Native `UITextViewDelegate` `UITextItem.MenuConfiguration` + `UIMenu` + `UIAction` (`MarkdownReadView.swift`) | Exercise `MarkdownReadView` `UITextView` coordinator `menuConfigurationFor` for an `https://` `UITextItem` and assert the returned `UIMenu` contains `UIAction` items for Split Right, Split Below, New Tab, and Open in Default Browser |
| Contact URL property context menu | Native SwiftUI `.contextMenu` on `NotePropertiesView` `.url` `Button` | Mount `NotePropertiesView` `.url` row in `UIHostingController` and verify a `UIContextMenuInteraction` is attached in the live view hierarchy |
| Tab strip web item | Existing native `UICollectionView` (`WorkspaceTabStripCollectionView` + `WorkspaceTabStripCell`) with SF Symbol `"globe"` | Mount `WorkspaceTabStripCollectionView` with a `.web` tab item in `UIHostingController` and assert a live `UICollectionView` + configured `WorkspaceTabStripCell` with `"globe"` icon renders |
| External browser handoff & clipboard | Native `@Environment(\.openURL)` / `UIApplication.shared.open` and `UIPasteboard.general` | Unit test verifying plain-click routing invokes the external URL handler rather than creating an in-app web pane |

## Project Structure

### Documentation (this feature)

```text
specs/045-in-app-web-links/
├── plan.md              # This file ($speckit-plan output)
├── research.md          # Phase 0 research decisions
├── data-model.md        # Phase 1 model & persistence design
├── quickstart.md        # Phase 1 verification guide
├── contracts/
│   └── web-link-routing.md
├── checklists/
│   └── requirements.md
└── tasks.md             # Phase 2 output ($speckit-tasks - not created here)
```

### Source Code (repository root)

```text
apps/ios/
├── project.yml                                 # Regenerate Spiti.xcodeproj via xcodegen
├── Spiti/
│   ├── WorkspacePath.swift                     # Add webURL(from:) strict http/https validator
│   ├── WorkspaceLayoutModels.swift             # Add webTitle on WorkspacePaneState & PersistedPaneSelection.web
│   ├── WorkspaceLayoutController.swift         # Add updateWebPane(id:url:title:), close/evict callbacks, web pane fallback on last-pane close
│   ├── WorkspaceWebPaneView.swift              # NEW (#if targetEnvironment(macCatalyst)): WorkspaceWebViewPool, WKWebView UIViewRepresentable, unified native header, ContentUnavailableView error state
│   ├── WorkspaceSplitView.swift                # Add .web(url:) to WorkspaceSidebarSelection, wire Mac modifier+click & context-menu web routing, render WorkspaceWebPaneView, wire Cmd+[/Cmd+] & pool cleanup
│   ├── WorkspaceViews.swift                    # Route external http/https links through Mac modifier check before openURL fallback
│   ├── MarkdownReadView.swift                  # Extend WorkspaceLinkOpenMode (.backgroundTab, .externalBrowser) & enable link context menu for http/https links
│   ├── NotePropertiesView.swift                # Wire Mac modifier+click & native .contextMenu on .url contact property buttons
│   └── AgentChatView.swift                     # Wire Mac modifier+click on http/https links in OpenURLAction
└── SpitiTests/
    ├── WorkspaceLayoutTests.swift              # Extend with .web persistence, backward-compat decode, and displayTitle tests
    └── WorkspaceWebLinkTests.swift             # NEW: URL scheme validation, modifier routing, split-fallback, lazy pool & LRU eviction tests
```

**Structure Decision**: Keep all changes inside `apps/ios/Spiti/` and `apps/ios/SpitiTests/`, isolating all WebKit and Mac web-pane UI code in `WorkspaceWebPaneView.swift` guarded with `#if targetEnvironment(macCatalyst)` so iOS/iPadOS builds pay zero runtime or UI cost.

## Complexity Tracking

No constitution violations; table intentionally empty.
