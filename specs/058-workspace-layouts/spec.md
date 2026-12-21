# Feature Specification: Live Multi-Root Workspace Layouts

**Feature Branch**: `058-workspace-layouts`  
**Created**: 2026-12-21  
**Status**: Approved Design  
**Input**: Live, always-active workspaces ("Layouts") in Spiti+ with multi-root sidebar trees, layout-scoped pinned items, auto-persisted tabs/split panes/terminals, progressive-disclosure switching inside the group switcher dropdown + first-class Commands/Hotkeys, synced scope/pins across devices, and local per-device pane geometry.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Live Named Layouts with Zero-Chrome Default (Priority: P1)

A household member works across distinct projects inside one Spiti+ group (for example, `Personal`). By default, they see zero extra layout chrome—everything behaves identically to today under an implicit **Default** layout. When they create a named layout (such as **Mosaico**), it starts by duplicating Default's pinned items and becomes immediately active. Every tab, split pane, divider ratio, and terminal pane they open or arrange auto-persists to the active layout. Switching between **Default** and **Mosaico** instantly restores each layout's live tabs, splits, and running terminal sessions without killing background shells, and closing/relaunching Spiti+ restores whichever layout was active in each window.

**Why this priority**: Establishes the core live-workspace lifecycle (create, duplicate-from-default, switch, auto-persist, restore on restart, detach/reattach terminals) with zero regression for single-layout users.

**Independent Test**: Create a second layout ("Mosaico"), open multiple tabs, split panes, and a terminal pane, switch back to "Default", verify Default's tabs are intact and Mosaico's background terminal session remains alive, then switch back to "Mosaico" and relaunch the app to confirm full restoration.

**Acceptance Scenarios**:

1. **Given** a group with only the implicit Default layout, **When** the user views the sidebar header and group switcher dropdown, **Then** no layout badge, extra bar, or layout section clutter is shown; the group name appears identically to today.
2. **Given** an existing group with saved tabs/splits and pinned items, **When** the user upgrades to this release, **Then** all existing tabs, split panes, and pinned items seamlessly become the implicit Default layout with zero data loss.
3. **Given** the user creates a new layout named "Mosaico" (via Command Palette or menu), **When** creation completes, **Then** "Mosaico" becomes active, starts with a copy of Default's pinned items, and displays `Mosaico ▾` directly in the sidebar header (not `Personal / Mosaico ▾`).
4. **Given** "Mosaico" has open tabs, split panes, and a running terminal pane, **When** the user switches to "Default" and later switches back to "Mosaico", **Then** Default's tabs/splits are restored immediately, Mosaico's terminal session stays running in the background (detached, not killed), and returning to "Mosaico" reattaches to the exact live tabs, split ratios, and terminal.
5. **Given** a user deletes a custom layout "Mosaico", **When** confirmed, **Then** its local session state is removed, any background terminal sessions belonging solely to it are cleanly terminated, and any window showing it falls back to Default. Default itself cannot be deleted.

---

### User Story 2 - Unified Switcher Dropdown & First-Class Layout Commands (Priority: P1)

A power user switches between layouts rapidly via pointer or keyboard. Layouts appear inside the same sidebar header switcher dropdown as Groups, and every layout is automatically registered as a first-class Command so it can be searched in the Command Palette (`⌘P`) and assigned any custom keyboard shortcut in **Settings → Hotkeys** (or via inline hotkey recording in the Launcher).

**Why this priority**: Progressive disclosure and keyboard-first switching are core to Pablo's workflow; binding hotkeys through the existing command/keymap system avoids hardcoded shortcut slots.

**Independent Test**: Create "Mosaico", verify it appears in the sidebar switcher dropdown alongside Groups, verify `Layout: Switch to Mosaico` appears in the Command Palette and Hotkeys Settings, assign a custom hotkey, rename "Mosaico" to "Fabric", and verify the assigned hotkey still switches to "Fabric".

**Acceptance Scenarios**:

1. **Given** 2 or more layouts exist in the active group, **When** the user opens the sidebar header dropdown, **Then** Layouts for the active group appear in the same dropdown alongside Groups, with a checkmark on the active layout and a `+ New Layout…` action.
2. **Given** "Mosaico" is active in the `Personal` group, **When** the user looks at the sidebar header, **Then** it renders `[icon] Mosaico ▾` directly rather than `Personal / Mosaico ▾`.
3. **Given** a layout "Mosaico" exists, **When** the user opens the Command Palette or Settings → Hotkeys, **Then** `Layout: Switch to Mosaico` is available as a bindable command alongside `Layout: New Layout…`, `Layout: Edit Current Layout…`, and `Layout: Delete Current Layout…`.
4. **Given** a user assigns a custom hotkey to "Mosaico" and later renames it to "Fabric", **When** they press the hotkey, **Then** the window still switches to "Fabric" because the binding tracks the layout's stable identifier.

---

### User Story 3 - Multi-Root Sidebar Trees, Scoped Pins & Cross-Device Scope Sync (Priority: P2)

Inside the **Mosaico** layout, the user configures two workspace roots—`/projects/mosaico` and `/projects/fava`—and pins layout-specific items (such as `Mosaico Work Board` and `Fava2 Parity Checklist`). The sidebar tree displays those two roots as peer top-level expandable sections instead of the entire `/` vault, and pins added or removed in Mosaico affect only Mosaico. Because layout definitions (name, icon, roots, pins) sync per person across devices, opening Spiti+ on iPhone or iPad and selecting **Mosaico** in the switcher immediately scopes the drawer tree and pinned items to Mosaico and Fava.

**Why this priority**: Multi-root trees and layout-scoped pins turn Layouts from window geometry into a true working context across Mac, iPad, and iPhone.

**Independent Test**: Configure `/projects/mosaico` and `/projects/fava` as roots on "Mosaico" and pin a note inside "Mosaico". Verify Default's tree (`/`) and pins are unaffected, verify "Mosaico" shows both roots as top-level sidebar sections, and verify the synced definition appears on a second peer device.

**Acceptance Scenarios**:

1. **Given** "Mosaico" has roots `["/projects/mosaico", "/projects/fava"]`, **When** "Mosaico" is active, **Then** the sidebar tree renders `Mosaico` and `Fava` as peer top-level root sections (no unrelated `/` folders) and disables passive single-folder pinned auto-hoisting.
2. **Given** "Mosaico" is active, **When** the user pins or unpins a note, **Then** only Mosaico's pinned list changes; Default's pinned list remains untouched.
3. **Given** the user right-clicks any folder in Default or Search, **When** they choose "Add Root to Layout" (or edit roots in Layout Settings), **Then** the folder is appended to the target layout's root list and immediately appears in that layout's sidebar.
4. **Given** a layout definition is edited on Mac, **When** sync completes on iPhone or iPad for the same person, **Then** the layout name, icon, roots, and pinned items are available in the mobile switcher, while tabs, split panes, and terminals remain local per device.
5. **Given** a note or folder referenced in a layout's `rootPaths` or `pinnedPaths` is moved or deleted, **When** workspace reconciliation runs, **Then** moved paths are remapped cleanly and deleted paths are pruned without crashing or corrupting the layout.

---

### User Story 4 - Out-of-Scope Link Navigation & Layout-Boosted Search (Priority: P2)

While working in **Mosaico** (roots `/projects/mosaico` and `/projects/fava`), the user clicks a wikilink to `/projects/spiti/README`. The note opens directly in the active pane without resetting or collapsing the Mosaico sidebar tree, and a quiet one-line banner at the top of the pane offers two quick actions: **Add `/projects/spiti` as Root** or **Switch to Default**. When searching via `⌘K`, notes inside Mosaico's roots rank first while the rest of the group stays accessible below with a scope toggle.

**Why this priority**: Prevents multi-root layouts from feeling like a cage when following cross-project links or searching.

**Independent Test**: In "Mosaico", follow a link to a note outside both roots. Confirm the note opens in place, the sidebar remains anchored to Mosaico + Fava, and clicking "Add as Root" or "Switch to Default" on the banner performs the expected action.

**Acceptance Scenarios**:

1. **Given** "Mosaico" is active with roots `["/projects/mosaico", "/projects/fava"]`, **When** the user opens `/projects/spiti/README` via link or Quick Open, **Then** the note opens in the active pane, the sidebar stays anchored to Mosaico + Fava, and a quiet banner appears offering `Add as Root` and `Switch to Default`.
2. **Given** the quiet out-of-scope banner is visible, **When** the user activates `Add as Root`, **Then** the note's top-level project/parent folder is added to Mosaico's roots and the banner dismisses.
3. **Given** "Mosaico" is active, **When** the user searches in Quick Open (`⌘K`), **Then** matching paths under Mosaico's roots are boosted above out-of-scope matches, with a toggle to filter strictly to `In Mosaico` vs. `All <Group>`.

---

### Edge Cases

- **Multiple main windows on the same group**: Each main window maintains its own `activeLayoutID`. If Window 2 switches to a layout already open in Window 1, the app focuses Window 1 (or explicitly detaches/warns) rather than letting two windows overwrite the same live snapshot simultaneously. Detached sidebar-free windows never modify any layout.
- **Switching groups**: Each group owns its own layouts and remembers its last active layout ID locally per window/device. Switching from `Personal` (on `Mosaico`) to `Household` switches to Household's last active layout (`Default`).
- **All roots deleted**: If every root in a custom layout is deleted on disk, the sidebar displays a clear empty state ("No active roots in Mosaico") with a button to add roots or switch to Default rather than silently collapsing to `/`.
- **Legacy `.settings.json` compatibility**: Older peers or first-launch upgrades that only have `pinned_by_person` in root `.settings.json` seamlessly materialize the implicit `default` layout with those pins and write back without corrupting other household members' entries.
- **Invalid/corrupted local layout snapshot**: If `workspace-layouts/<id>.json` is missing or unreadable, the layout initializes cleanly to a single tab at its first root (or Home for Default) without failing app launch.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: Every group MUST have an implicit non-deletable `default` layout representing root `/` with existing auto-hoist behavior.
- **FR-002**: When a group has only the `default` layout, the UI MUST render zero layout-specific chrome in the sidebar header, footer, or dropdown.
- **FR-003**: Users MUST be able to create a new layout (starting by cloning Default's pinned items), rename it, change its icon, edit its ordered root paths, and delete custom layouts.
- **FR-004**: Switching layouts MUST auto-persist the outgoing layout's live tabs, split trees, divider ratios, active pane, and expanded sidebar nodes, and restore the incoming layout's persisted local state.
- **FR-005**: Switching layouts MUST NOT terminate background terminal sessions belonging to the outgoing layout; only closing a pane/tab or deleting a layout MAY terminate its terminal sessions.
- **FR-006**: When 2 or more layouts exist in the active group, the sidebar header switcher dropdown MUST list the group's layouts alongside groups, and the sidebar header MUST display the active custom layout's own icon and name directly (e.g. `Mosaico ▾`).
- **FR-007**: Every layout MUST register as a first-class command keyed by stable layout ID so it is invocable from the Command Palette and bindable to any custom hotkey in Settings → Hotkeys, surviving layout renames and cleaning up on delete.
- **FR-008**: Layout definitions (`id`, `name`, `icon`, `rootPaths`, `pinnedPaths`) MUST sync per person across devices via the group's shared settings store without exposing one person's layouts as another person's defaults.
- **FR-009**: Layout session geometry (tabs, split panes, ratios, active tab/pane, expanded sidebar nodes, last active layout ID per group) MUST persist strictly locally per device and never sync across peers.
- **FR-010**: Custom layouts with non-empty `rootPaths` MUST render each root as a peer top-level section in the sidebar tree (on Mac, iPad, and iPhone) and disable passive single-folder pinned auto-hoisting.
- **FR-011**: Pinning or unpinning a note MUST update only the active layout's `pinnedPaths`.
- **FR-012**: Opening a note outside the active layout's `rootPaths` MUST open the note in the active pane without resetting the sidebar tree and display a quiet banner with `Add as Root` and `Switch to Default` actions.
- **FR-013**: Quick Open (`⌘P`) and Workspace Search (`⌘K`) in a multi-root layout MUST boost in-root matches above out-of-scope matches and provide a scope toggle (`In <Layout>` / `All <Group>`).
- **FR-014**: Moving or deleting notes/folders MUST remap or prune affected entries across all layouts' `rootPaths`, `pinnedPaths`, and open local pane snapshots.

### Key Entities

- **Layout Definition (Synced, per person, per group)**: Stable `id` (`"default"` or UUID string), `name`, optional `icon`, ordered `rootPaths` (empty for Default = full `/`), and ordered `pinnedPaths`.
- **Layout Session Snapshot (Local, per device, per group, per layout ID)**: `activeTabID`, `tabs` (recursive split trees, selections, ratios, web titles, plugin virtual paths), and `expandedNodeIDs`.
- **Window Layout Binding (Local, per window, per group)**: Active `layoutID` currently attached to a main window, plus per-group last-used `layoutID` for restore on restart.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Users with only the Default layout experience zero visual or behavioral change in sidebar chrome, startup time, or pin behavior.
- **SC-002**: Switching between two live layouts with multiple tabs, splits, and a running terminal completes in under 150ms and preserves 100% of open tabs, split ratios, and live background terminal processes.
- **SC-003**: A custom hotkey bound to a layout switches to that layout in 1 keystroke and continues working after renaming the layout.
- **SC-004**: Layout definitions (name, icon, roots, pins) created or edited on Mac appear on a linked iPhone/iPad after sync and scope the mobile drawer tree and pins accurately, while Mac pane geometry never leaks into synced state.
- **SC-005**: Following an out-of-scope link inside a multi-root layout keeps the sidebar tree intact 100% of the time and resolves either via `Add as Root` or `Switch to Default` in 1 click.

## Assumptions

- Terminal panes remain Mac-only and backed by `tmux -L spiti-terminal`; no iOS terminal execution is added.
- Multi-root sidebar editing is available on Mac via context menus and a native Layout Editor sheet, and synced read/switch support is available on iPhone and iPad drawers.
- Android's existing default-pin callers migrate to the new `layouts_by_person` schema in the same wave so cross-device default pins never desync; full multi-root Android UI is tracked separately.
