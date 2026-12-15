# Decision: In-App Web Links with Split Pane and Background Tab Modifiers

- **Slug**: in-app-web-links
- **Decided**: 2026-12-15
- **Verdict**: go
- **Artifacts reviewed**: intake.md, research.md, problem.md, concept.md

## Scorecard

| Criterion | Rating | Justification |
|-----------|--------|---------------|
| Problem validity | strong | Direct daily-driver request from Pablo; confirmed in source that all external `http`/`https` links currently jump to the OS browser and break Spiti+'s new tab/split-pane flow. |
| Evidence strength | adequate | Existing Mac Catalyst tab/split architecture, modifier tracking (`⌘+Click`, `⇧+Click`), link entry points, sandbox network entitlements, WebKit vs. `SFSafariViewController` limits, and UI guardrails are all verified directly in source and SDK rules. |
| Value vs. inaction | strong | Lets Mac users read and research web pages side-by-side with household notes or queue links in background tabs without leaving Spiti+ or manually tiling OS windows. |
| Feasibility / appetite | adequate | Option A fits a credible `medium` appetite (4–7 days) by reusing `WorkspaceLayoutController`, `SplitNode`, and `MacKeyModifiers`, provided browser feature creep is kept out of scope. |
| Strategic fit | strong | Natural extension of `041-split-panes-and-tabs` on Mac Catalyst and aligns with Constitution Principles II & III (isolated web storage, clean ownership, no exposure of local household files). |
| Risk posture | adequate | Main risks—embedded WebView lacking Safari/Brave cookies and extensions, Catalyst keyboard/focus capture, RAM from restored web tabs, and scope creep—are clearly bounded by lazy loading, an always-accessible Open in Browser escape hatch, and explicit non-goals. |

## Verdict & Rationale

**Go** — confirmed by Pablo (2026-12-15) to proceed to `$speckit-specify` with **Option B: Modifier-Triggered In-App Web Panes & Tabs (Mac Catalyst v1, plain click stays external, persistent across launches)**. All six scorecard criteria are `adequate` or `strong`, the underlying Mac Catalyst tab and split-pane infrastructure is already shipped, and keeping plain clicks in the external default browser avoids trapping authenticated sites in a cookie-less embedded web view while delivering one-action in-app split panes and background tabs on demand.

## If needs-clarification

- N/A (verdict is `go`; all three product defaults confirmed by Pablo on 2026-12-15).

## If go — Handoff to `$speckit-specify`

- **Problem**: Clicking `http`/`https` links in Mac Spiti+ notes, contact properties, or Agent messages always pulls focus to an external browser, with no way to open a web link side-by-side in a split pane or queue it in an in-app background tab.
- **Chosen approach**: Option B — Mac Catalyst v1 in-app web panes and tabs (`WKWebView`) where unmodified plain clicks on `http`/`https` links continue opening in the user's external default browser, while `⌘+Click` opens the link in an in-app background tab, `⇧+Click` opens it in a vertical split pane to the right, and right-click context menus offer `Open in Split Right`, `Open in Split Below`, `Open in New Tab`, and `Open in Default Browser`. Inside an open web pane, a compact native navigation header provides Back, Forward, Reload, domain/URL with Copy, and Open in Default Browser; links clicked inside the web page navigate in-pane on plain click and honor `⌘+Click` (background tab) and `⇧+Click` (split pane right), with `target="_blank"` opening a new in-app tab. Open web tabs/panes persist locally with the workspace layout across launches and lazy-load when activated.
- **In scope / out of scope**:
  - *In scope*: Mac Catalyst only for v1; `http`/`https` links from notes (read & edit), Agent messages, contact properties, and links inside open web panes; modifier+click (`⌘+Click` background tab, `⇧+Click` split right; plain click stays external from Spiti+ content) and context-menu routing; compact native web header; lazy-loaded local persistence across launches.
  - *Out of scope*: iPhone/iPad/Android in-app web views, full browser features (omnibox search, bookmarks, downloads, extensions, ad blocker, Find-in-Page, DevTools), shared Safari/Brave cookies, cross-device web tab sync, non-`http(s)` URL schemes (`mailto:`, `tel:`, `sms:`, `spiti:`, `file:`).
- **Success metrics**: One-click (with modifier) or one-menu-action opening of any web link into an in-app split pane or background tab; plain clicks from Spiti+ content continue opening in the external browser with zero regressions; seamless focus/shortcut behavior between note panes and web panes; persisted web tabs restore cleanly across launches without eager memory bloat.
- **Carried-forward open questions**:
  - Confirm `⌥+Click` behavior inside an already-open web pane (e.g., open link in external default browser) and whether `⇧⌘+Click` should open a foreground in-app tab.
