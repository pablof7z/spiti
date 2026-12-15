# Concept: In-App Web Links with Split Pane and Background Tab Modifiers

- **Slug**: in-app-web-links
- **Created**: 2026-12-15
- **Recommended option**: Option A — First-Class In-App Web Panes & Tabs (Mac Catalyst v1)

## Options

### Option A — First-Class In-App Web Panes & Tabs (Mac Catalyst v1)
- **Sketch**: On Mac Catalyst, external `http`/`https` links become first-class pane/tab destinations alongside notes, Saved Views, and Agent. Plain click opens the web page inside the active pane; `⌘+Click` opens it in a background tab; `⇧+Click` opens it in a split pane to the right (matching Spiti+'s existing internal-link gestures); `⌥+Click` opens directly in the default external browser. Right-click context menus on links offer Split Right, Split Below, New Tab, and Open in Default Browser. Inside an open web pane, a compact native header provides Back/Forward, Reload, URL/title display (with copy URL), and a one-click Open in Default Browser button; links clicked inside the web page honor the same `⌘+Click` / `⇧+Click` modifiers and `target="_blank"` opens a new tab. Open web tabs/panes persist locally with the workspace layout and lazy-load when focused.
- **Appetite**: medium (4–7 days)
- **Trade-offs**: Delivers the most cohesive "stay in Spiti+" research and reading experience and directly matches how internal notes behave in tabs and splits. Sacrifices Safari/Brave cookies, password-manager extensions, and ad blockers on plain clicks—making the one-click "Open in Browser" button and `⌥+Click` escape hatch essential for authenticated sites.
- **Rabbit holes**: Trying to turn the web pane into a full browser (editable omnibox with search engine, downloads, DevTools, reader mode, Find-in-Page, custom ad blocking, OAuth popup windows); eager loading of many persisted web tabs burning RAM on launch; `WKWebView` stealing Spiti+ keyboard shortcuts (`⌘W`, `⌘[`, `⌘]`, `⌥⌘Arrow`).

### Option B — Modifier-Triggered In-App Web Panes (Plain Click Stays External)
- **Sketch**: Same Mac Catalyst embedded web pane/tab capability and native compact controls as Option A, except an unmodified plain click on a web link continues opening in the user's default external browser. Opening inside Spiti+ is triggered explicitly via `⌘+Click` (background tab), `⇧+Click` (split pane), or the link context menu (`Open in Split Right` / `Split Below` / `New Tab`).
- **Appetite**: small (3–5 days)
- **Trade-offs**: Avoids trapping authenticated web apps (Google Docs, banks, SSO links) in a cookie-less embedded web view on casual clicks, while still delivering full in-app split-pane and background-tab workflows on demand. Sacrifices the "stay inside Spiti+ by default" feel—plain-clicking a reference article still pulls focus to an external browser unless the user remembers a modifier.
- **Rabbit holes**: Same `WKWebView` shortcut/focus handling as Option A; user confusion if plain-clicking a link *inside* an already-open web pane behaves differently from plain-clicking in a note.

### Option C — Cross-Platform In-App Web (Mac Catalyst Panes + iOS/iPadOS Safari Sheet)
- **Sketch**: Combines Option A on Mac Catalyst with native `SFSafariViewController` modal sheets for `http`/`https` links on iPhone and iPad. Mobile users stay inside Spiti+ when reading web links while automatically keeping their Safari cookies, AutoFill, Reader mode, and content blockers; Mac users get full tab/split-pane web views.
- **Appetite**: medium (1–2 weeks)
- **Trade-offs**: Unifies the "web links open inside Spiti+" story across Apple devices without forcing a degraded `WKWebView` onto iPhone/iPad. Increases verification scope (Mac Catalyst + iOS simulator + iPhone/iPad flows) and introduces platform divergence (Safari cookies work on iOS/iPadOS, not on Mac).
- **Rabbit holes**: Keeping link-routing behavior consistent across `MarkdownReadView`, `SegmentedNoteEditor`, `AgentChatView`, `NotePropertiesView`, and mobile sheets, plus iOS UI review & sheet-dismissal edge cases.

## Recommendation

Recommend **Option A — First-Class In-App Web Panes & Tabs (Mac Catalyst v1)** (with an easy follow-up path to add a "Plain click opens externally" toggle from Option B or iOS Safari sheets from Option C if needed).

It directly answers Pablo's request ("opening web links within the app, including opening as a split pane or a background tab with the proper key+click modifiers"), reuses the exact Mac Catalyst tab/split-tree architecture and `⌘+Click` / `⇧+Click` muscle memory just shipped in `041-split-panes-and-tabs`, and stays bounded to a `medium` appetite by keeping web panes focused on lightweight viewing with a one-click external-browser escape hatch.

## Out of Scope (for the recommended option)

- iPhone, iPad, and Android in-app web views (defer to a follow-up once Mac Catalyst web panes prove their ergonomics).
- Browser features: editable search/address bar omnibox, bookmarks, history sync, downloads manager, extensions, ad blocking, Reader mode, Find-in-Page, DevTools.
- Sharing cookies or logins with Safari/Brave/Chrome.
- Syncing open web tabs across devices or household members.
- Non-`http(s)` schemes (`mailto:`, `tel:`, `sms:`, `spiti:`, `file:`)—these continue routing through OS / Spiti deep-link handlers.

## Assumptions to Validate

- Pablo wants unmodified plain clicks on `http`/`https` links to open inside Spiti+ (Option A) rather than staying external by default (Option B)—or wants a simple preference to choose.
- Matching Spiti+'s existing Mac modifier convention (`⌘+Click` = background tab, `⇧+Click` = split pane right, plus `⌥+Click` = external browser) matches Pablo's expectations for "the proper key+click modifiers."
- Persisting open web tab URLs locally (lazy-loaded on activation) is preferable to discarding web tabs on app quit.
- A minimal web pane header (Back, Forward, Reload, domain/URL with Copy, Open in Default Browser) is sufficient without an editable address bar in v1.
