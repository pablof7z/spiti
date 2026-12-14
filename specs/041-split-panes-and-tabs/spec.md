# Feature Specification: Split Panes and Workspace Tabs

**Feature Branch**: `041-split-panes-and-tabs`

**Created**: 2026-12-14

**Status**: Draft

**Input**: User description: "I want to be able to have split panes such that I can open different items, just like on iterm2 (horizontal and vertical panes)" — refined via assessment `split-panes` (approved 2026-12-14): recursive horizontal and vertical split panes plus workspace tabs where each tab holds its own pane tree, Mac desktop v1, persisted locally per household group, and live-synced when the same note is open in multiple panes.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Split Panes Horizontally and Vertically (Priority: P1)

A Mac user working in Spiti+ wants to split the workspace detail area into side-by-side (vertical split) and stacked (horizontal split) panes—and nest splits inside existing panes just like iTerm2—so they can view and work on multiple workspace items at the same time in one window.

**Why this priority**: Recursive horizontal and vertical splitting is the core capability requested by the user and delivers immediate multi-item productivity even before tabs or persistence are added.

**Independent Test**: Open Spiti+ on Mac, split the current pane vertically (`⌘D`), split the new right pane horizontally (`⇧⌘D`) to form a 3-pane layout, drag both dividers to resize, and close the extra panes (`⌘W`) until back to a single pane with zero extra pane chrome.

**Acceptance Scenarios**:

1. **Given** a single open workspace item on Mac, **When** the user triggers Split Vertically (`⌘D` or menu), **Then** the workspace divides into left and right panes separated by a draggable divider, and focus moves to the newly created pane.
2. **Given** an active pane in a split layout, **When** the user triggers Split Horizontally (`⇧⌘D` or menu), **Then** only the active pane divides into top and bottom panes while sibling panes keep their existing items and layout.
3. **Given** two or more open panes, **When** the user drags a divider between panes, **Then** the adjacent panes resize smoothly in real time without dropping below a readable minimum size.
4. **Given** two or more open panes, **When** the user closes the focused pane (`⌘W` or pane close control), **Then** the focused pane closes, its sibling expands to fill the reclaimed space, and focus moves to an adjacent remaining pane.
5. **Given** a single open pane (initial state or after closing all splits), **When** the user views the window, **Then** no extra pane header bar or split divider appears and the window layout is visually identical to the existing single-item workspace.

---

### User Story 2 - Navigate and Open Any Workspace Item in the Focused Pane (Priority: P1)

A Mac user with multiple panes open wants clear visual focus and predictable navigation so that sidebar clicks, Quick Open, Back/Forward history, and links always act on the focused pane, while also being able to open items directly into a new split.

**Why this priority**: Without clear active-pane focus and full item-type support (notes, Saved Views, Search, Agent), split panes cannot reliably open different items side by side.

**Independent Test**: Open two panes, focus the left pane and open a Saved View (e.g., Todos or Calendar), focus the right pane via `⌥⌘Right` and open a note via the sidebar or Quick Open (`⌘O`), then navigate Back (`⌘[`) in the right pane without changing the left pane.

**Acceptance Scenarios**:

1. **Given** multiple open panes, **When** the user clicks inside a pane or presses a spatial focus shortcut (`⌥⌘Left` / `Right` / `Up` / `Down`), **Then** that pane becomes the active pane with a subtle, unmistakable focus indicator and the sidebar selection updates to reflect its item.
2. **Given** an active pane among multiple panes, **When** the user selects any item in the sidebar (Home, a note, a Saved View such as Todos/Calendar/Contacts, Search, or Agent) or picks a note via Quick Open (`⌘O`), **Then** that item opens in the active pane without disturbing other panes.
3. **Given** a pane displaying a note or Saved View, **When** the user uses Back (`⌘[`) or Forward (`⌘]`), **Then** navigation history steps backward or forward independently within the active pane without altering other panes.
4. **Given** any sidebar item or in-note link, **When** the user invokes "Open in Split Right" or "Open in Split Below" from its context menu, **Then** a new split pane opens in that direction displaying the chosen item and receives focus.
5. **Given** multiple open panes, **When** the user looks at each pane, **Then** each pane displays a compact header showing its item title/context and per-item actions (such as Edit/Done, item menu, and Close Pane) without colliding with other panes' controls.

---

### User Story 3 - Live-Synced Editing Across Panes (Priority: P2)

A Mac user wants to edit a note in one pane while consulting another note, Saved View, or Agent session in another pane—and when the same note is open in two panes, wants edits made in one pane to appear live in the other pane without losing work.

**Why this priority**: Spiti+ is an active writing and household-coordination workspace; split panes are only trustworthy if editing, checklist toggling, and same-note views stay consistent and never lose keystrokes or scroll position.

**Independent Test**: Open the same note in two side-by-side panes, enter edit mode in the left pane and type text and toggle a checklist item, and verify the right pane reflects both changes live without resetting the left pane's cursor or losing characters.

**Acceptance Scenarios**:

1. **Given** two different items open in separate panes (for example, a Todos or Calendar Saved View on the left and a note on the right), **When** the user edits the note or toggles a checklist item in one pane, **Then** the other pane updates any derived view automatically while preserving its scroll position.
2. **Given** the same note open in two panes simultaneously, **When** the user edits text, properties, or checklist items in the focused pane, **Then** the other pane reflects the updated content live without clobbering uncommitted typing or jumping the active editor's cursor.
3. **Given** the same note open in two panes simultaneously, **When** the user locks or unlocks the note in one pane, **Then** both panes immediately reflect the locked/unlocked state.
4. **Given** multiple panes open in a shared household group, **When** the user focuses and edits a note in one pane, **Then** collaborator presence reported to other household members reflects only the focused pane's active note.

---

### User Story 4 - Workspace Tabs with Independent Pane Layouts (Priority: P2)

A Mac user wants to organize distinct tasks into workspace tabs within the same Mac window—where each tab holds its own independent split-pane layout (just like iTerm2 tabs)—so they can switch between whole multi-pane contexts in one keystroke.

**Why this priority**: Tabs multiply the value of split panes by letting users keep separate multi-pane setups (for example, a planning tab with Calendar + Todos and a writing tab with Agent + a note) without crowding a single screen.

**Independent Test**: Press `⌘T` to create a second tab, split the second tab into two panes, switch back to the first tab via `⇧⌘[` or clicking the tab strip, confirm the first tab's layout is intact, then close the second tab's panes one by one with `⌘W` until the tab strip disappears again.

**Acceptance Scenarios**:

1. **Given** a single open workspace view on Mac, **When** the user creates a new tab (`⌘T`, menu, or "Open in New Tab" on a sidebar item/link), **Then** a tab strip appears showing both tabs, the new tab becomes active, and the first tab preserves its existing pane layout and scroll state.
2. **Given** multiple tabs where each tab has its own split-pane arrangement, **When** the user switches tabs by clicking a tab or pressing the next/previous tab shortcut (`⇧⌘]` / `⇧⌘[` or `⌃Tab` / `⌃⇧Tab`), **Then** the selected tab's exact pane layout, open items, and focused pane are restored immediately.
3. **Given** an active tab with multiple panes, **When** the user presses `⌘W`, **Then** only the focused pane closes; **When** the active tab has only one pane left and another tab exists, **Then** `⌘W` closes the active tab and activates a neighboring tab.
4. **Given** only one tab remaining after closing all other tabs, **When** the user views the window, **Then** the tab strip hides automatically so a single-tab, single-pane workspace has zero extra chrome.
5. **Given** multiple open tabs, **When** the user views the tab strip, **Then** each tab displays a clear label reflecting its active item (or active item plus pane count when split) and a close affordance.

---

### User Story 5 - Persist Tabs and Pane Layouts Per Household Group (Priority: P3)

A Mac user wants their open tabs, split-pane layouts, divider proportions, and focused pane to be remembered locally for each household group across app restarts and group switches, so they can pick up right where they left off.

**Why this priority**: Without persistence, setting up multi-tab and multi-pane layouts after every restart or group switch creates friction that discourages daily use.

**Independent Test**: Arrange two tabs with a 3-pane split layout and custom divider proportions in Group A, quit and relaunch Spiti+ (and switch to Group B and back to Group A), and verify Group A restores the exact tabs, pane items, divider proportions, and focused pane.

**Acceptance Scenarios**:

1. **Given** a Mac user has arranged multiple tabs and nested split panes in a household group, **When** they quit and relaunch Spiti+, **Then** the same tabs, split orientations, divider proportions, open items, and active tab/pane are restored.
2. **Given** a user belongs to multiple household groups with different tab/pane setups, **When** they switch from Group A to Group B and later back to Group A, **Then** each group restores its own locally saved tab and pane layout independently without leaking items across groups.
3. **Given** a persisted layout references a note or Saved View that was deleted while the app was closed (or in another device's sync), **When** Spiti+ restores the layout, **Then** the missing item falls back gracefully to Home (or removes only the invalid leaf if empty) without crashing or losing valid sibling panes.
4. **Given** a user's tab and pane layout is persisted locally, **When** syncing with other household members, **Then** personal tab and pane layout state is never shared with or overwritten by other household members.

---

### Edge Cases

- **Minimum pane size reached**: When splitting a pane would cause either resulting pane to fall below a readable minimum width or height, the app prevents creating an unusable sliver pane and keeps the current layout intact.
- **Window resized smaller**: When the user shrinks the Mac window while multiple panes are open, pane ratios clamp gracefully to respect minimum readable dimensions without clipping essential header controls or crashing.
- **Note renamed or moved while open in panes**: When a note open in one or more panes (including in background tabs) is moved or renamed from the sidebar or via sync, all panes displaying that note update automatically to the new path without closing.
- **Note or Saved View deleted while open in panes**: When an open note or Saved View is deleted (locally or via sync), any pane showing it falls back cleanly to Home without disrupting sibling panes.
- **Agent disabled while open in a pane**: If the household Agent is disabled in Settings while an Agent pane is open, that pane falls back cleanly to Home.
- **Unsaved draft in a closing pane or switching group**: Closing a pane containing a non-empty unsaved draft flushes/commits the draft safely; closing a pane containing an empty draft discards it without writing an empty file.
- **Closing the final pane of the final tab**: Pressing `⌘W` when only one tab and one pane remain performs normal Mac window closing rather than leaving an empty canvas.
- **Shortcut compatibility**: Existing workspace shortcuts (`⌘1` Home, `⌘2` Agent, `⌘3` Search, `⌘[` Back, `⌘]` Forward, `⌘O` Quick Open, `⌘K` Search, `⌘N` New Note) continue to work on the active pane without conflict.
- **iPhone and iPad unaffected**: Compact iPhone and iPad layouts remain strictly single-pane with zero visual, navigation, or shortcut regressions.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: On Mac, the system MUST allow users to split the active workspace pane vertically (side by side) or horizontally (top and bottom), recursively nesting splits to any depth permitted by the window size and minimum readable pane dimensions.
- **FR-002**: On Mac, the system MUST allow users to drag dividers between adjacent panes to adjust their relative proportions smoothly while enforcing minimum readable pane widths and heights.
- **FR-003**: On Mac, the system MUST maintain exactly one focused (active) pane per active tab, display a clear visual focus indicator whenever two or more panes are visible, and let users move focus by clicking a pane or using spatial keyboard shortcuts (`⌥⌘Left`, `⌥⌘Right`, `⌥⌘Up`, `⌥⌘Down`).
- **FR-004**: On Mac, every pane MUST be able to display any standard workspace item: Home, any Markdown note, a new draft, any Saved View (including Todos, Calendar, and Contacts), Search, or Agent.
- **FR-005**: On Mac, sidebar selections, Quick Open (`⌘O`), New Note (`⌘N`), and per-pane Back/Forward history (`⌘[` / `⌘]`) MUST target the currently focused pane without altering unfocused panes, and focusing a different pane MUST synchronize the sidebar highlight to that pane's item.
- **FR-006**: On Mac, users MUST be able to open any sidebar item or in-note link directly into a new vertical split, horizontal split, or new tab via context menu actions.
- **FR-007**: On Mac, when two or more panes are visible in a tab, each pane MUST display a compact native header containing its item identity and per-pane actions (including Edit/Done, item actions menu, and Close Pane) without colliding with sibling panes or violating native desktop appearance guidelines.
- **FR-008**: On Mac, when only one tab with one pane is open, the system MUST hide all tab-strip and pane-header chrome so the workspace looks and behaves identically to the existing single-item experience.
- **FR-009**: On Mac, the system MUST allow users to create (`⌘T`), switch between (`⇧⌘[` / `⇧⌘]`, `⌃Tab` / `⌃⇧Tab`, or clicking the tab strip), and close workspace tabs, where each tab maintains its own independent split-pane tree, open items, navigation history, and active pane.
- **FR-010**: On Mac, triggering Close (`⌘W`) MUST close the focused pane when the active tab has two or more panes, close the active tab when it has one pane and another tab exists, and defer to standard window closing when only one tab and one pane remain.
- **FR-011**: When the same note is open in multiple panes simultaneously, edits to prose, title, frontmatter properties, checklists, or lock state made in one pane MUST appear live in all other panes showing that note without losing keystrokes, corrupting Markdown, or jumping the active editor's cursor.
- **FR-012**: Collaborator presence reported to household peers MUST reflect only the focused pane's active note (and remain hidden for locked notes).
- **FR-013**: The system MUST persist each household group's Mac tab list, per-tab split-pane trees, divider ratios, open item references, and active tab/pane locally on the user's device and restore them on app relaunch or when switching back to that group.
- **FR-014**: Persisted tab and pane layout state MUST remain private and local to the device (never synced to household peers or external services), and restoration MUST gracefully handle deleted, renamed, or unavailable items without crashing.
- **FR-015**: Moving or renaming a note MUST automatically update all open panes across all tabs referencing that note; deleting a note or Saved View (or disabling Agent) MUST gracefully fall back any affected pane to Home while preserving sibling panes.
- **FR-016**: Pending edits and non-empty drafts in a pane MUST flush safely before that pane closes, before switching groups, or before app termination; empty drafts MUST NOT create empty files.
- **FR-017**: Split panes and workspace tabs MUST be scoped to Mac for v1; iPhone and iPad layouts, navigation, and existing automated UI checks MUST remain unchanged.

### Key Entities *(include if feature involves data)*

- **Workspace Tab**: A top-level tab inside a Mac window with a stable identifier, a derived display label (based on its active pane's item), a root Split Node, and the identifier of its currently focused pane.
- **Split Node**: A recursive binary tree node representing either a leaf **Workspace Pane** or a **Split Container** with an orientation (horizontal or vertical), a relative split ratio between `0` and `1` (clamped by minimum pane sizes), and two child Split Nodes (first and second).
- **Workspace Pane**: A leaf view with a stable identifier, its current workspace item selection (Home, note, Saved View, Search, Agent, or draft), and its own independent navigation history stack.
- **Persisted Group Layout**: Local, device-only saved state keyed by household group containing the ordered list of Workspace Tabs, their Split Node trees, active tab identifier, and each tab's active pane identifier.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: A Mac user can create a 3-pane layout combining vertical and horizontal splits (e.g., Agent + Todos + Note), resize dividers, navigate independently in each pane, and close back to a single pane using only keyboard shortcuts in under 15 seconds.
- **SC-002**: With 1 tab and 1 pane open, 100% of existing single-pane Mac, iPad, and iPhone layout and navigation tests pass with zero visual or shortcut regressions.
- **SC-003**: When editing a note open in two panes simultaneously, changes typed or toggled in the focused pane become visible in the second pane within 1 second with zero dropped characters and zero unintended cursor jumps in the active pane.
- **SC-004**: Quitting and relaunching Spiti+ (or switching between two household groups and returning) restores 100% of valid open tabs, split orientations, divider ratios, and active pane focus for that group.
- **SC-005**: Deleting or renaming a note open in one or more panes (including background tabs) produces zero crashes and leaves all remaining panes usable.

## Assumptions

- **Platform scope**: Mac desktop only for v1, as requested by Pablo; iPad and iPhone remain single-pane and can adopt split panes later if needed without redesigning the underlying tree model.
- **Keyboard shortcuts**: `⌘T` (New Tab), `⌘D` (Split Vertically / side by side), `⇧⌘D` (Split Horizontally / top and bottom), `⌘W` (Close Pane / Close Tab), `⌥⌘Arrow` (Focus Pane Left/Right/Up/Down), `⇧⌘[` / `⇧⌘]` and `⌃Tab` / `⌃⇧Tab` (Previous / Next Tab). This preserves Spiti+'s existing `⌘1`–`⌘3` (Home/Agent/Search) and `⌘[`/`⌘]` (Back/Forward) shortcuts without breaking muscle memory.
- **Default content for new splits and tabs**: Splitting a pane via `⌘D` / `⇧⌘D` opens the same item as the source pane (or Home if triggered from an empty draft) so the user can immediately view another part of the same item or press `⌘O` / click the sidebar to switch it—matching fast keyboard workflows. Opening a new tab via `⌘T` starts on Home (with the sidebar/Quick Open ready).
- **Minimum pane dimensions**: Panes enforce a practical minimum readable size (approximately 280pt wide by 200pt tall on Mac) so text, checklists, and headers remain legible and accessible.
- **No drag-to-rearrange or tear-off in v1**: Users arrange layouts via splitting, resizing dividers, and closing panes/tabs; dragging panes to reorder or tear off into separate OS windows is deferred to keep v1 clean and reliable.
