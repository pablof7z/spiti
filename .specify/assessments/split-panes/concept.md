# Concept: Split Panes (Horizontal and Vertical)

- **Slug**: split-panes
- **Created**: 2026-12-14
- **Recommended option**: Option A — Recursive iTerm2-Style Split Panes + Tabs (Mac Catalyst v1, persisted per group)

## Options

### Option A — Recursive iTerm2-Style Split Panes + Tabs (Mac Catalyst v1)
- **Sketch**: On Mac Catalyst, replace the single detail view inside `WorkspaceSplitView` with workspace **tabs**, where each tab owns a recursive binary split tree supporting both vertical (side-by-side) and horizontal (top/bottom) splits separated by draggable dividers with minimum pane sizes. Any workspace item (Home, note, Saved View, Search, Agent) can open in any pane. One pane in the active tab is always focused (subtle focus indicator): sidebar clicks, Quick Open (`⌘O`), and Back/Forward (`⌘[`/`⌘]`) operate on the focused pane. `⌘T` opens a new tab, `⌘D` splits vertically, `⇧⌘D` splits horizontally, `⌘W` closes the focused pane (or closes the tab when it has one pane and >1 tab is open), and `⌥⌘Arrow` moves focus spatially between panes; sidebar rows and note links also offer "Open in Split Right / Below" and "Open in New Tab". When only one tab with one pane is open, zero extra tab/pane chrome is shown (identical to today). When multiple tabs or panes are open, native tab strip and compact per-pane headers (title/breadcrumb, Edit/Done, `[...]`, close) use standard system colors and dividers. Open tabs and pane trees persist locally per household group across launches, and opening the same note in two panes stays live-synced as you type.
- **Appetite**: medium (1.5–2.5 weeks)
- **Trade-offs**: Directly matches Pablo's full iTerm2 mental model (tabs + nested H/V panes + persistence + live same-note sync) while keeping v1 Mac-only to avoid iPad touch/size-class complexity. Costs slightly more than split-only because of the tab strip, persistence schema/recovery (handling deleted/moved notes on restore), and cursor-safe live sync between two open editors of the same note.
- **Rabbit holes**: Drag-and-drop pane/tab rearrangement or tear-off windows; live cursor-preserving sync when the *same* note is actively edited in two panes at once; recovering persisted layouts when notes are renamed/deleted offline; native toolbar/tab-bar integration under Mac Catalyst's single titlebar.

### Option B — Bounded 2-Pane Split (Side-by-Side or Stacked)
- **Sketch**: Allow splitting the detail area into at most two panes—either side-by-side or top/bottom—with a single draggable divider and a toggle to switch orientation or close the secondary pane. Both panes can host any workspace item, share the same active-pane focus model, and collapse cleanly back to the unchanged single-pane view.
- **Appetite**: small (3–5 days)
- **Trade-offs**: Smaller layout and state surface, easy to test on both Mac and iPad, and covers the most frequent 2-item workflows (two notes, Calendar/Todos + note, Agent + note). Still requires solving the hardest parts (per-pane header chrome, active-pane focus, same-note sync) while stopping short of iTerm2-style combined horizontal + vertical layouts.
- **Rabbit holes**: Hitting the 2-pane ceiling quickly when users press `⌘D` then `⇧⌘D` expecting nested splits, leading to a later rewrite into a split tree anyway.

### Option C — Native Multi-Window Workspace ("Open in New Window")
- **Sketch**: Extend Spiti+'s existing multi-scene support (`UIApplicationSupportsMultipleScenes: true`) so users can open multiple workspace windows (`⌘⇧N` or "Open in New Window" on any sidebar item/link) and arrange them side by side or stacked using macOS / iPadOS window tiling.
- **Appetite**: small–medium (~1 week)
- **Trade-offs**: 100% native OS toolbars and window management with zero custom divider or per-pane header chrome, and works across multiple displays. Sacrifices the fast single-window iTerm2 flow: every window duplicates the sidebar/titlebar, tiling requires OS window management rather than `⌘D`/`⇧⌘D`/`⌘W`, and focus switching isn't unified inside the workspace.
- **Rabbit holes**: Synchronizing shared `WorkspaceStore` / `WorkspaceSyncCoordinator` lifecycle and group switching cleanly across multiple live scenes.

## Recommendation

**Option A — Recursive iTerm2-Style Split Tree (Mac + iPad regular width)**, tightly scoped for v1.

Both Option A and Option B must solve the exact same core integration challenges in Spiti+ (per-pane headers without fake material chrome, active-pane focus routing for sidebar/Quick Open/history, and safe multi-pane editing). Once those are solved, a recursive binary split tree adds modest data-structure complexity while directly delivering the iTerm2 horizontal + vertical experience Pablo asked for—without painting the app into a 2-pane corner. Option C is a useful future complement for multi-monitor users, not a substitute for in-window split panes.

## Out of Scope (for the recommended option)

- iPhone and iPad split panes / tabs for v1 (Mac Catalyst only).
- Drag-to-rearrange / drag-to-dock panes or tearing panes/tabs out into separate OS windows.
- Syncing tab/pane layouts across household members or devices.
- Android split-pane implementation.

## Assumptions to Validate

- Approved by Pablo (2026-12-14): Option A (recursive H+V split panes + tabs per window, Mac Catalyst v1, persisted per group, live-synced when the same note is open in multiple panes).
- Single-tab, single-pane mode must remain visually identical to today (no tab bar or pane header until a second tab or split is created).
- Tab-switching shortcuts (`⇧⌘[` / `⇧⌘]` or `⌃Tab` / `⌃⇧Tab`) should avoid colliding with existing `⌘1`–`⌘3` (Home/Agent/Search) and `⌘[`/`⌘]` (Back/Forward).
