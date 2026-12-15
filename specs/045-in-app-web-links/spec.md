# Feature Specification: In-App Web Links (Mac Split Panes & Background Tabs)

**Feature Branch**: `045-in-app-web-links`

**Created**: 2026-12-15

**Status**: Draft

**Input**: User description: "Support opening web links within Spiti+ on Mac, including opening as a split pane or a background tab with the proper key+click modifiers; Mac only for v1, plain click from app content continues opening in the external default browser, and open web tabs/panes persist locally across launches."

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Open Web Links in a Background Tab or Split Pane via Key+Click Modifiers (Priority: P1)

A Mac Spiti+ user reading or editing a household note, viewing a contact's website property, or reading an Agent conversation wants to inspect a referenced `http` or `https` link without losing their place or switching to an external browser window. They hold Command (`⌘`) and click the link to queue it in a background tab, or hold Shift (`⇧`) and click the link to open it side-by-side in a vertical split pane next to the current pane—while a plain unmodified click continues opening the link in their default external browser.

**Why this priority**: This is the core user request and matches Spiti+'s existing Mac modifier+click muscle memory for internal notes (`⌘+Click` background tab, `⇧+Click` vertical split pane) while preserving external-browser defaults for plain clicks.

**Independent Test**: Open a Mac household workspace containing a note with an `https://` link. Plain-click the link and verify it opens in the external default browser without changing the Spiti+ layout. `⌘+Click` the same link and verify a new background tab appears immediately to the right of the active tab while focus remains on the note. `⇧+Click` the link and verify a new vertical split pane opens to the right displaying the web page alongside the note.

**Acceptance Scenarios**:

1. **Given** a Mac user is viewing or editing a note containing an `https://` link, **When** they click the link without modifier keys, **Then** the link opens in the system's default external browser and Spiti+'s active tab and pane layout remain unchanged.
2. **Given** a Mac user is viewing or editing a note, contact property, or Agent message containing an `http://` or `https://` link, **When** they `⌘+Click` the link, **Then** a new web tab is created in the background immediately to the right of the active tab without switching focus away from the active pane.
3. **Given** a Mac user is viewing or editing a note, contact property, or Agent message containing an `http://` or `https://` link, **When** they `⇧+Click` the link, **Then** the active pane splits vertically to the right and opens the web link in the new split pane.
4. **Given** a Mac user right-clicks an `http://` or `https://` link in a note, **When** the context menu opens, **Then** the menu offers **Open in Split Right**, **Open in Split Below**, **Open in New Tab**, and **Open in Default Browser**, and selecting each action performs the corresponding behavior.
5. **Given** a Mac user clicks a non-web link (`mailto:`, `tel:`, `sms:`, `spiti:`), with or without modifiers, **When** the link is activated, **Then** it is never opened in an in-app web pane and continues to be handled by the system or Spiti+ deep-link handler as before.

---

### User Story 2 - Browse and Control an Open Web Pane Inside the Workspace (Priority: P2)

Once a web page is open in a Spiti+ tab or split pane, the user needs basic navigation controls and a one-click escape hatch to their external browser (for example, when hitting a login wall, paywall, or site requiring browser extensions), as well as consistent modifier+click behavior when following links inside the loaded web page.

**Why this priority**: Without minimal navigation controls, an external-browser escape hatch, and predictable in-page link handling, an embedded web pane quickly becomes a dead end during real research workflows.

**Independent Test**: Open a web link in a split pane alongside a note. Click a link inside the loaded web page and verify it navigates within that pane. Use Back, Forward, and Reload controls in the web pane header, copy the current URL, and click **Open in Browser** to verify the current URL opens externally. `⌘+Click` a link inside the web page to open it in a background tab, and `⇧+Click` a link inside the web page to open it in a split pane to the right.

**Acceptance Scenarios**:

1. **Given** an open web pane displaying a loaded page, **When** the user views the pane header, **Then** they see the page title or host, Back and Forward navigation controls, a Reload/Stop control, a Copy Link action, and an **Open in Browser** action.
2. **Given** an open web pane, **When** the user plain-clicks a standard `http`/`https` link inside that web page, **Then** the web pane navigates to the new URL in place and updates its title, URL display, and Back/Forward availability.
3. **Given** an open web pane, **When** the user `⌘+Click`s a link inside the web page, **Then** the target URL opens in a new background tab immediately to the right of the active tab; **When** they `⇧+Click` a link inside the web page, **Then** it opens in a vertical split pane to the right; **When** they `⌥+Click` a link inside the web page, **Then** it opens in the system's default external browser.
4. **Given** a web page requests opening a link in a new window (e.g., `target="_blank"`), **When** triggered by the user, **Then** Spiti+ opens the target URL in a new in-app foreground tab rather than silently ignoring the click.
5. **Given** a web pane is focused inside a multi-pane or multi-tab layout, **When** the user invokes standard workspace keyboard shortcuts (close pane/tab, switch tabs, move pane focus, navigate Back/Forward), **Then** the shortcuts work predictably without getting trapped by the web page.
6. **Given** a web pane is displaying a page in the window tab strip, **When** the user views the tab strip, **Then** the tab shows the page's title (or host name before the title loads) with a recognizable web icon so it is visually distinct from notes and views.

---

### User Story 3 - Persist Open Web Tabs and Panes Across App Launches (Priority: P3)

A Mac user keeps reference web pages open alongside household notes in tabs or split panes, quits Spiti+, and reopens the app later. Their open web tabs and split panes are restored in the same positions and ratios as when they left, without eagerly loading every background web tab at startup.

**Why this priority**: Matches the local per-group layout persistence of note tabs and split panes, making mixed note+web workspaces durable across sessions while keeping startup fast and memory usage bounded.

**Independent Test**: Open a layout with one note tab, one split tab (note + web page), and one background web tab. Quit and relaunch Spiti+ into the same household group. Verify all three tabs and the split ratio restore with their titles/hosts intact, that the active tab's web pane loads when visible, and that the background web tab does not load network content until the user selects it.

**Acceptance Scenarios**:

1. **Given** a Mac workspace layout containing one or more web tabs or web split panes, **When** the user quits and relaunches Spiti+ in the same household group, **Then** every open web tab and split pane restores in its exact tab order, split orientation, and ratio with its last navigated `http`/`https` URL.
2. **Given** a restored layout with background web tabs that are not currently visible, **When** Spiti+ launches, **Then** background web tabs display their saved title or host in the tab bar immediately and defer loading web content until the user switches to that tab.
3. **Given** a user switches between two household groups on Mac, **When** they switch away and back, **Then** each household group restores its own independent set of note and web tabs/panes.

---

### Edge Cases

- **Unreachable or offline URL**: When a web pane fails to load (offline, DNS failure, TLS error, invalid host), the pane displays a clear inline error state with the attempted URL, a **Retry** action, and an **Open in Browser** action rather than a blank white surface.
- **No room to split**: When `⇧+Click` or **Open in Split Right / Below** is triggered in a pane that is already at its minimum readable width or height, Spiti+ does not crush existing panes below their minimum dimensions; it gracefully falls back to opening the web link in a new tab (or leaves the layout intact with clear feedback).
- **Non-HTTP redirects or links inside a web page**: If a loaded web page navigates to or links to a non-`http(s)` scheme (such as `mailto:`, `tel:`, `spiti:`, or `file:`), Spiti+ blocks local `file:` access and hands off safe external schemes (`mailto:`, `tel:`, `spiti:`) to the system or Spiti+ handler instead of attempting to render them inside the web pane.
- **Redirects and live URL updates**: When a web link redirects (e.g., short URL → final destination), the pane header, Copy Link action, **Open in Browser** action, and persisted tab state reflect the current final URL and page title.
- **Malformed or unsafe URLs**: Links with invalid syntax or unsupported schemes never crash or create broken empty web panes; they are ignored or handed to the standard handler.
- **Closing the last pane or tab**: Closing a web pane inside a split removes only that pane and returns focus to a sibling pane; closing a web tab removes that tab; the standard rule preventing closing the last remaining single pane/tab continues to apply (or resets to Home if the only pane is a web pane and the user closes it).
- **Privacy and local-data isolation**: Web panes never gain access to local household Markdown files, synced household data, or device credentials, and web cookies/cache remain strictly separate from synced household data.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: On Mac, unmodified plain clicks on `http://` and `https://` links inside notes (read and edit modes), contact web properties, and Agent messages MUST continue opening in the system's default external browser without altering the active Spiti+ tab or split layout.
- **FR-002**: On Mac, `⌘+Click` on any `http://` or `https://` link inside notes, contact web properties, or Agent messages MUST open that URL in a new in-app web tab created in the background immediately to the right of the active tab, without changing focus.
- **FR-003**: On Mac, `⇧+Click` on any `http://` or `https://` link inside notes, contact web properties, or Agent messages MUST open that URL in a new vertical split pane immediately to the right of the source pane and focus the new pane (falling back cleanly if the pane cannot split further).
- **FR-004**: On Mac, the right-click context menu for `http://` and `https://` links MUST provide **Open in Split Right**, **Open in Split Below**, **Open in New Tab**, and **Open in Default Browser**.
- **FR-005**: Non-web URL schemes (`mailto:`, `tel:`, `sms:`, `household-member:`, `spiti:`, and local `file:`) MUST NOT open in an in-app web pane; safe external and Spiti+ schemes MUST continue using existing system or deep-link routing, and `file:` URLs MUST be blocked from web panes.
- **FR-006**: Every in-app web pane MUST display a compact native header containing Back, Forward, Reload/Stop, the current page title or host/URL, a Copy Link action, and an **Open in Browser** action that opens the current URL in the system's default external browser.
- **FR-007**: Inside an open in-app web pane, plain-clicking an `http`/`https` link MUST navigate within that pane; `⌘+Click` MUST open the link in a background tab; `⇧+Click` MUST open the link in a vertical split pane to the right; `⌥+Click` MUST open the link in the external default browser; and user-triggered new-window requests (`target="_blank"`) MUST open in a new foreground in-app tab.
- **FR-008**: In-app web panes MUST integrate cleanly with existing Mac workspace chrome and shortcuts, including tab bar titles and icons, active-pane focus borders, split divider resizing, drag-to-swap panes, Back/Forward history (`⌘[` / `⌘]`), closing pane/tab (`⌘W`), and pane/tab focus navigation (`⌥⌘Arrow`, `⇧⌘[` / `⇧⌘]`, `⌘1–9`).
- **FR-009**: Open web tabs and split panes MUST persist locally per household group as part of the workspace layout snapshot (storing at minimum the last navigated `http`/`https` URL and last known title) and restore across app launches in the same tab order and split geometry.
- **FR-010**: Restored or background web tabs MUST defer loading web content until the tab becomes visible, while immediately displaying their persisted title or host in the tab strip.
- **FR-011**: When a web pane fails to load a page, it MUST present a clear error state with **Retry** and **Open in Browser** actions.
- **FR-012**: In-app web browsing MUST be scoped exclusively to Mac for v1; iPhone, iPad, and Android link behavior MUST remain unchanged.
- **FR-013**: In-app web content MUST remain strictly isolated from local household Markdown files, sync storage, and household credentials, and open web tabs MUST NOT sync across devices or household members.

### Key Entities *(include if feature involves data)*

- **Web Pane Destination**: A first-class workspace pane selection representing a web browsing session, holding its initial/current `http`/`https` URL and last known page title.
- **Persisted Web Layout Entry**: The locally stored representation of a web pane within a household group's saved tab/split-tree layout, capturing the last navigated URL and display title so the tab strip renders immediately on relaunch while deferring page loading until activated.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: A Mac user can open any `http`/`https` link from a note, contact property, or Agent message into an in-app background tab (`⌘+Click`) or vertical split pane (`⇧+Click`) in 1 click, and open the current page in their default external browser in 1 click from the web pane header.
- **SC-002**: 100% of unmodified plain clicks on `http`/`https` links in Spiti+ content and 100% of non-web scheme links (`mailto:`, `tel:`, `spiti:`) preserve their existing external/deep-link behavior with zero regressions.
- **SC-003**: A restored workspace layout with 5+ persisted web tabs launches without loading background web pages until each tab is selected, while displaying recognizable titles/hosts for every tab immediately.
- **SC-004**: Standard workspace navigation and tab/pane shortcuts (close, switch tabs, move focus across split panes, Back/Forward) succeed on the first keypress whether focus is in a note pane or a web pane.

## Assumptions

- **Mac-only v1**: This feature targets Mac Spiti+ only, matching the v1 scope of split panes and workspace tabs. iPhone, iPad, and Android are out of scope for v1.
- **Browser parity boundary**: Embedded web panes do not share cookies, logins, password-manager extensions, or ad blockers with Safari, Brave, or Chrome; keeping plain clicks external and offering a prominent **Open in Browser** action is the intended workflow for authenticated sites.
- **No full-browser chrome**: Editable omnibox/search bar, bookmarks, history list, downloads manager, Find-in-Page, Reader mode, and extensions are out of scope for v1.
- **Local-only persistence**: Open web tabs persist locally per household group on the current Mac only and are never written to shared household Markdown files or synced over peer sync.
- **Modifier consistency**: `⌘+Click` (background tab) and `⇧+Click` (vertical split right) match Spiti+'s existing Mac internal-link gestures; `⌥+Click` inside a web pane provides a fast external-browser escape hatch.
