# Feature Specification: Multi-Group Spiti Daemon and Hidden Members

**Feature Branch**: `037-spiti-daemon`  
**Created**: 2026-12-14  
**Status**: Approved  
**Input**: User description: "Replace notes-kind2 with a single multi-group `spiti` daemon (`spiti daemon`, `spiti join <invite>`), configured in `~/.spiti/daemon/config.json`, storing groups under `~/spiti/groups/<group-id>` with lowercased slug symlinks `groups/<slug> -> <group-id>`. Support marking members as hidden in the app under `Settings > Groups > [group] > Advanced > Members` so background peers (like `@kind2`) do not appear in assignment or mention pickers, and auto-mark the daemon as a hidden member on join."

## User Scenarios & Testing

### User Story 1 — Run One Daemon for All Joined Groups (Priority: P1)

As a household operator, I want a single `spiti` command (`spiti daemon` and `spiti join <invite>`) that runs one always-on sync daemon for every group it has joined, without managing separate `notes-kind2` binaries or per-group service units.

**Acceptance Scenarios**:
1. **Given** no `notes-kind2` binary exists and `~/.spiti/daemon/config.json` is absent or specifies `state_dir` / `socket_path`, **When** I start `spiti daemon`, **Then** it loads all joined groups under `<state_dir>/groups/<group-id>`, syncs each group continuously, reconciles Markdown files, and listens on its control socket.
2. **Given** `spiti daemon` is running, **When** I run `spiti join <invite>`, **Then** the group is enrolled under `<state_dir>/groups/<group-id>`, a relative symlink `<state_dir>/groups/<group-name-slug> -> <group-id>` is created, and the running daemon immediately begins syncing the new group without a restart.
3. **Given** a joined group is renamed by any member, **When** the daemon reconciles, **Then** the slug symlink under `<state_dir>/groups/` updates to the new lowercased slug without breaking the `<group-id>` canonical directory or clobbering another group's symlink.

### User Story 2 — Auto-Hide Daemon Peers on Join (Priority: P1)

As a household member assigning tasks or mentioning people, I want any daemon peer that joins a group via `spiti join` to automatically mark itself as hidden so I never accidentally assign a todo to `@kind2`.

**Acceptance Scenarios**:
1. **Given** a fresh group invite for a daemon, **When** `spiti join <invite>` completes, **Then** the daemon's member record in the group CRDT is marked `hidden = true` and synced to all peers.
2. **Given** a hidden member exists in a group, **When** I open `@mention` autocomplete, checklist assignee menus, frontmatter `Assigned to` / `Created by` pickers, or person filters in Spiti+, **Then** the hidden member does not appear as a selectable choice.
3. **Given** a hidden member previously authored or was assigned to an existing item, **When** I view `Changes` history or that existing assignment, **Then** the member's name and avatar still resolve accurately.

### User Story 3 — Manage Hidden Members in App Settings (Priority: P1)

As a household member, I want to hide or unhide any active group member under `Settings > Groups > [group] > Advanced > Members` so I can control which members appear in pickers and mentions.

**Acceptance Scenarios**:
1. **Given** I am in `Settings > Groups > [group] > Advanced`, **When** I tap `Members`, **Then** I see every active member of the group (both visible and hidden) with a native toggle indicating whether the member is hidden from pickers.
2. **Given** I toggle a member to hidden in `Advanced > Members`, **When** the change saves, **Then** it replicates via CRDT to other devices, removes the member from pickers/mentions and the standard `Members` list, and keeps their peer sync access active.
3. **Given** I toggle a previously hidden member back to visible, **When** the change saves, **Then** the member reappears in pickers, mentions, and the standard `Members` list.

### Edge Cases

- **Slug collisions:** Two groups whose names slugify to the same string (e.g. `"Home"` and `"home!"`) must not overwrite each other's symlinks; the second group uses `<slug>-<short-group-id>`.
- **Empty or non-ASCII group name:** Slug generation falls back to `<group-id>` if no ASCII alphanumeric characters remain.
- **Invalid `~/.spiti/daemon/config.json`:** Daemon fails fast at startup with a clear error rather than silently ignoring malformed JSON.
- **Daemon offline during `spiti join`:** `spiti join <invite>` still enrolls, auto-hides, writes state and symlink, and exits cleanly so the next `spiti daemon` startup picks it up.
- **Revoked vs. hidden:** Revoking a member (`REVOKED_PEOPLE`) revokes sync access; hiding a member (`HIDDEN_PEOPLE`) keeps sync access active and only suppresses UI picker/mention visibility. Concurrent name edits and hide toggles must not clobber each other.
- **Existing `spiti list|read|edit` commands:** With one joined group, `--group` is optional and defaults to that group; with multiple joined groups, `--group <id-or-slug>` selects the target group (and omitting it returns a clear error listing available groups).

## Functional Requirements

- **FR-001**: Remove `notes-kind2` binary and package references; consolidate all daemon and CLI behavior into a single `spiti` binary.
- **FR-002**: Read daemon configuration from `~/.spiti/daemon/config.json` (overridable via `--config`), with defaults `state_dir = ~/spiti`, `socket_path = ~/.spiti/daemon/spiti.sock` (or `SPITI_PEER_SOCKET`), and `reconcile_interval_secs = 2`.
- **FR-003**: Store each joined group at `<state_dir>/groups/<group-id>/` (`workspace.sqlite` and `markdown/`) and maintain a relative symlink `<state_dir>/groups/<lowercased-slug> -> <group-id>`.
- **FR-004**: Support `spiti daemon`, `spiti join <invite>` (arg or stdin), `spiti groups`, `spiti leave <group>`, and multi-group `spiti list|read|edit` over the daemon control socket.
- **FR-005**: Store per-person hidden state in a conflict-free `hidden_people` map inside `PEOPLE_ROOM` (`.household.json` CRDT) and expose `hidden: bool` + `set_member_hidden(person_id, hidden)` across `notes-peer` and UniFFI.
- **FR-006**: Auto-mark the daemon's own member record as `hidden = true` during `spiti join`.
- **FR-007**: Exclude hidden members from `HouseholdRoster.choices` (pickers, `@mention` autocomplete, filters, standard `Members` list, member count) while keeping them resolvable by ID/endpoint for history and existing assignments.
- **FR-008**: Add `Settings > Groups > [group] > Advanced > Members` using native SwiftUI `Form` + `Toggle` controls to hide/unhide any active member.

## Success Criteria

- `notes-kind2` no longer exists anywhere in the build or deploy targets; `spiti` is the sole backend binary.
- Running `spiti daemon` + `spiti join <invite>` hot-loads a new group into `~/spiti/groups/<group-id>` with a valid `<slug>` symlink and syncs notes within seconds without restarting the daemon.
- A daemon joining via `spiti join` automatically appears as `hidden = true` on connected peers and is excluded from all assignment/mention pickers.
- Toggling a member's hidden state in `Settings > Groups > [group] > Advanced > Members` persists in the CRDT and immediately updates picker visibility across views.
