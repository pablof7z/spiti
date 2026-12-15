# Idea Research: In-App Web Links with Split Pane and Background Tab Modifiers

- **Slug**: in-app-web-links
- **Created**: 2026-12-15
- **Evidence confidence (overall)**: medium

## Users & Demand

- Pablo (product owner and primary Mac Catalyst daily driver) directly requested opening web links within Spiti+, specifically calling out split pane and background tab opening via key+click modifiers — [source: user request in conversation] (confidence: high).
- Household notes routinely contain external HTTP/HTTPS links (Markdown links in prose/checklists, frontmatter/contact web URLs, and URLs in Agent chat responses) — [source: `apps/ios/Spiti/SpitiApp.swift:1002,1140`, `apps/ios/Spiti/NotePropertiesView.swift:1348`, `apps/ios/Spiti/AgentChatView.swift:555-561`] (confidence: high).
- Demand from other household members (e.g., iPhone/iPad-only users) is not yet observed or validated — [source: ASSUMPTION] (confidence: low).
- Pablo's core workflow on Mac Catalyst just moved to multi-tab + recursive split-pane workspace layouts (approved 2026-12-14, shipped in `041-split-panes-and-tabs`) — [source: `.specify/assessments/split-panes/decision.md`, `git log`] (confidence: high).

## Prior Art

- **Internal — Mac Catalyst Tabs & Split Panes (`041-split-panes-and-tabs`)**:
  - `WorkspaceLayoutController` already supports foreground tabs (`createTab`), background tabs inserted right of the active tab (`createBackgroundTab`), recursive vertical/horizontal splits (`splitPane`), and local per-group JSON persistence (`WorkspaceLayoutSnapshot`) — [source: `apps/ios/Spiti/WorkspaceLayoutModels.swift`, `apps/ios/Spiti/WorkspaceLayoutController.swift:114-154,292-309`] (confidence: high).
  - `WorkspaceSidebarSelection` currently models 6 variants (`.home`, `.agent`, `.savedView`, `.search`, `.note`, `.newDraft`) and has no `.web` / URL variant; all panes render through this selection enum — [source: `apps/ios/Spiti/WorkspaceSplitView.swift:3-20`] (confidence: high).
- **Internal — Existing Modifier+Click & Link Handling**:
  - `MacKeyModifiers` tracks `.command` and `.shift` across window touches on Mac Catalyst — [source: `apps/ios/Spiti/SpitiCommands.swift:37-108`] (confidence: high).
  - `handleMacModifiedOpen` in `WorkspaceSplitView.swift:834-851` already maps `⌘+Click` → background tab (`createBackgroundTab`) and `⇧+Click` → vertical split pane (`splitPane(axis: .vertical)`) for internal links — [source: `apps/ios/Spiti/WorkspaceSplitView.swift:834-851`] (confidence: high).
  - `MarkdownReadView.swift:1835-1859` provides a link context menu (`Open in Split Right`, `Open in Split Below`, `Open in New Tab`), but currently guards on `url.scheme == MarkdownReadView.linkScheme`, excluding external web URLs — [source: `apps/ios/Spiti/MarkdownReadView.swift:1840-1856`] (confidence: high).
  - External URLs (`http`, `https`, `mailto`, `tel`, `sms`, `household-member`, `spiti` via `WorkspacePath.isExternalURL`) currently bypass `onNavigate` and `handleMacModifiedOpen` and go straight to SwiftUI `@Environment(\.openURL)`, which hands off to the OS default browser — [source: `apps/ios/Spiti/WorkspaceViews.swift:1914-1918`, `apps/ios/Spiti/WorkspacePath.swift:84-89`] (confidence: high).
- **External Precedents**:
  - **Obsidian (Core "Web Viewer" plugin)**: Opens web links in workspace tabs or split panes alongside notes so users can reference web pages without leaving the workspace, with a toggle for whether plain clicks open in-app or externally and an "Open in default browser" escape hatch — [source: ASSUMPTION / industry knowledge] (confidence: medium).
  - **macOS browsers (Safari / Brave / Arc) & iTerm2**: `⌘+Click` universally opens a background tab; `⇧+Click` in Spiti+ already opens a vertical split pane (matching internal link behavior); `⌥+Click` or context menu is commonly used for alternate open targets — [source: `apps/ios/Spiti/WorkspaceSplitView.swift:839-849` + ASSUMPTION] (confidence: high for Spiti+, medium for external).

## Market & Context

- Today, clicking any `http://` or `https://` link in a Spiti+ note, contact property, or Agent message switches focus out of Spiti+ to the user's external browser (e.g., Brave/Safari). Comparing a web page (recipe, vendor listing, travel booking, documentation, calendar/event page) with a household note requires manually tiling two OS windows or repeatedly `⌘Tab`-switching — [source: `apps/ios/Spiti/WorkspaceViews.swift:1914-1918` + ASSUMPTION] (confidence: medium).
- Cost of doing nothing: Mac window managers (macOS tiling, Raycast/Rectangle) can tile a browser beside Spiti+, so the workflow is possible today, but it breaks the single-workspace tab/split flow and prevents keeping reference web pages grouped with the household context — [source: ASSUMPTION] (confidence: medium).

## Data & Constraints

- **Deployment Targets & Entitlements**: Spiti+ targets iOS 26.0 and Mac Catalyst (`MACOSX_DEPLOYMENT_TARGET: "14.5"`). `SpitiMacCatalyst.entitlements` already includes `com.apple.security.network.client = true` (outbound HTTP/HTTPS allowed under App Sandbox) — [source: `apps/ios/project.yml:3-4,66-72`, `apps/ios/SpitiMacCatalyst.entitlements:17-18`] (confidence: high).
- **Web Rendering Engine Constraints**:
  - `SFSafariViewController` cannot be embedded in a split pane or tab, and on Mac Catalyst presenting it simply opens the URL in the external default browser — [source: Apple Mac Catalyst SDK behavior] (confidence: high).
  - Embedding web pages inside tabs/panes requires `WKWebView` (WebKit). `WKWebView` uses an app-isolated `WKWebsiteDataStore` (default persistent or non-persistent): it does **not** share cookies, logins, browser extensions (ad blockers, 1Password extension), or history with Safari/Brave — [source: Apple WebKit architecture] (confidence: high).
  - `WKNavigationDelegate` and `WKUIDelegate` expose `WKNavigationAction.modifierFlags`, allowing `⌘+Click` / `⇧+Click` on links *inside* loaded web pages to route into Spiti+ background tabs or split panes, and `target="_blank"` popups to open as new tabs instead of silently failing — [source: Apple WebKit API] (confidence: high).
- **UI Guardrails & Chrome**:
  - `check-ios-guardrails.py` forbids `.ultraThinMaterial`/`.thinMaterial` custom chrome (`no-custom-material-chrome`) and `#available(iOS ...)` guards (`no-ios-availability-guard`). Any web pane navigation bar (back/forward/reload/URL/open-in-browser) must use native toolbar/plain controls — [source: `apps/ios/scripts/check-ios-guardrails.py:58-69`] (confidence: high).
  - Keyboard shortcuts: Spiti+ already binds `⌘[`/`⌘]` (pane history back/forward), `⌘W` (close pane/tab), `⌘T` (new tab), `⌘D`/`⇧⌘D` (splits), `⌘L`/`⌘R` are currently unbound — [source: `apps/ios/Spiti/SpitiCommands.swift:147-315`] (confidence: high).
- **Non-HTTP Schemes**: `WorkspacePath.isExternalURL` includes `mailto:`, `tel:`, `sms:`, `household-member:`, and `spiti:`. Only `http://` and `https://` should ever open in an in-app web view; other schemes must continue handing off to the OS / Spiti deep-link handler — [source: `apps/ios/Spiti/WorkspacePath.swift:84-89`] (confidence: high).
- **Security & Privacy (Constitution Principle II)**: Loading arbitrary third-party web pages inside the app introduces web content in-process/WebContent-process alongside private household notes; web storage (cookies/cache) should stay strictly isolated from household CRDT/note files and never expose local file URLs (`file://`) to web content — [source: `.specify/memory/constitution.md:22-28`] (confidence: high).

## Evidence Against the Idea

- **Browser Feature Creep ("Mini-Browser Trap")**: Embedded `WKWebView` panes lack the user's primary browser extensions (ad blockers, password managers), existing authenticated sessions (Google, Amazon, banks), downloads manager, DevTools, and full tab ergonomics. Users frequently hit login walls or CAPTCHAs and immediately need "Open in Browser" anyway — [source: Apple WebKit architecture + ASSUMPTION] (confidence: high).
- **Memory & Process Overhead**: Each live `WKWebView` spawns/uses a WebContent process; persisting many web tabs across launches (if restored eagerly) can significantly increase RAM and startup work compared to lightweight Markdown notes — [source: Apple WebKit architecture] (confidence: medium).
- **Modifier & Focus Friction**: `WKWebView` captures keyboard focus and pointer events differently from SwiftUI/`UITextView`. Ensuring `⌘W`, `⌘[`, `⌘]`, `⌘1–9`, `⌥⌘Arrow`, and `⌘+Click`/`⇧+Click` inside web pages behave seamlessly without stealing or swallowing events requires careful Catalyst testing — [source: `apps/ios/Spiti/SpitiCommands.swift:27-34,37-108` + ASSUMPTION] (confidence: medium).
- **Plain-Click Default Ambiguity**: Some users expect plain click on a web link to open in their default browser (where they are already logged in) and only want in-app viewing via modifier/context menu, while others expect plain click to stay inside Spiti+ (Obsidian Web Viewer style) with a modifier or button to open externally — [source: ASSUMPTION] (confidence: high).

## Gaps & Open Questions

- [NEEDS CLARIFICATION: Should a plain (unmodified) click on an `http(s)` link open inside Spiti+ (replacing/navigating the active pane) or open in the external default browser? Or should this be a simple Settings toggle?]
- [NEEDS CLARIFICATION: Should v1 target Mac Catalyst only (matching the `split-panes` v1 scope), or also add an in-app web sheet (`SFSafariViewController` / `WKWebView`) on iPhone/iPad?]
- [NEEDS CLARIFICATION: Should open web tabs/panes persist across app restarts in `WorkspaceLayoutSnapshot` (lazy-loaded on activation), or be session-only?]
- [NEEDS CLARIFICATION: Should links clicked *inside* an open web pane also honor `⌘+Click` (background tab) and `⇧+Click` (split pane), and should `⌥+Click` (or another modifier) open directly in the external browser?]
- [NEEDS CLARIFICATION: Should web panes be read/browse-only with a minimal header (Back, Forward, Reload, editable or read-only URL/domain, Open in Default Browser), or also support typing a new URL / Find-in-Page (`⌘F`)?]

## Sources

- Local repository: `apps/ios/Spiti/WorkspaceLayoutModels.swift`, `apps/ios/Spiti/WorkspaceLayoutController.swift`, `apps/ios/Spiti/WorkspaceSplitView.swift`, `apps/ios/Spiti/WorkspaceViews.swift`, `apps/ios/Spiti/SpitiCommands.swift`, `apps/ios/Spiti/MarkdownReadView.swift`, `apps/ios/Spiti/WorkspacePath.swift`, `apps/ios/Spiti/AgentChatView.swift`, `apps/ios/project.yml`, `apps/ios/SpitiMacCatalyst.entitlements`, `apps/ios/scripts/check-ios-guardrails.py`, `.specify/memory/constitution.md`, `.specify/assessments/split-panes/decision.md`.
- No external URLs fetched.
