# Phase 0 Research: Multi-Household Groups & Switching

**Feature**: `018-multi-household-groups` | **Date**: 2026-12-09 | **Spec**: [spec.md](spec.md)

## 1. Local Multi-Group Persistence & Upgrade Path

- **Decision**: Introduce an atomic JSON group registry at `<storageDirectory>/groups.json` (wrapped by a dedicated `GroupRegistry` model in `apps/ios/Spiti/GroupRegistry.swift`) alongside the existing `<storageDirectory>/active-workspace` pointer and `<storageDirectory>/workspaces/<UUID>/` per-group directories.
- **Rationale**:
  - `SpitiApp` already isolates every created or joined group in its own `workspaces/<UUID>/` directory containing an independent `workspace.sqlite` (`CheckpointStore` with its own Iroh `endpoint_key`, Loro `local_author`, `.household.json` `PEOPLE_ROOM`, `CATALOG_ROOM`, `ASSETS_ROOM`, notes, and assets) and its own `display-name` file.
  - However, `unlink(_:)` also writes private backup workspaces into `workspaces/<UUID>/` (with no `PEOPLE_ROOM`), and legacy installs may still store their first group directly at `<storageDirectory>/workspace.sqlite` (when `active-workspace` does not exist). Scanning `workspaces/` directly would falsely surface private unlink backups or abandoned failed enrollments.
  - An explicit `groups.json` registry cleanly separates **active joined groups** from **unlinked private backups**, tracks `groupID` (for duplicate-join detection), caches `name` and `memberCount` so Settings renders instantaneously without opening every inactive group's SQLite database, and supports a `WorkspaceLocation` (`legacyRoot` vs `workspace(UUID)`) so existing single-group users upgrade with zero file moves or SQLite migrations.
- **Alternatives considered**:
  - *Directory scanning of `workspaces/` opening every `workspace.sqlite` on Settings launch*: Rejected because it would open multiple SQLite databases synchronously on the main actor, confuse unlinked backups with joined groups, and fail to track `lastActiveAt` for post-unlink fallback selection.
  - *Storing multiple groups inside one shared SQLite database*: Rejected because it violates the spec's complete-isolation requirement, complicates Iroh endpoint key ownership, and risks cross-group data or backup contamination.

## 2. Group Renaming & Sync Authorization in `crates/notes-peer`

- **Decision**: Add `group::rename_group` in `crates/notes-peer/src/group.rs`, expose `LocalNotes::rename_group`, `LocalNotes::group_id`, and `inspect_invite(token)` via UniFFI in `crates/notes-peer/src/ffi.rs`, and change all group-identity equality checks in `crates/notes-peer/src/group_mobile.rs` from full `Group` struct equality (`== group`) to UUID equality (`people.group.id == group_id`).
- **Rationale**:
  - Today, `Group` derives `Eq, PartialEq` over both `id: Uuid` and `name: String`. In `crates/notes-peer/src/group_mobile.rs`:
    - `publish_presence` (line 413) filters routes with `current == group`.
    - `room_permission` (line 604) denies access if `&people.group != group`.
    - `SharedRooms::persist_room` (line 731) rejects incoming `PEOPLE_ROOM` updates if `&people.group != self.group`.
  - Without switching those comparisons to `group_id: Uuid`, renaming a group would cause remote peers to reject the `PEOPLE_ROOM` update (`"membership belongs to another group"`) and cause the renaming peer's live endpoint/presence tasks (which hold the pre-rename `Group` value) to fail authorization until app restart.
  - Comparing by immutable `group.id: Uuid` matches how room auth already works (`join.auth == group_id.as_bytes()`), makes `rename_group` safe while endpoints are live, and lets Kind2 (`apps/backend`) accept group renames automatically with zero backend code changes.
  - Exposing `inspect_invite(token: String) -> Option<PeerInviteInfo>` directly from `GroupInvite::decode` gives Swift exact validation parity plus `group_id` (duplicate-join guard) and `group_name` (external invite confirmation prompt) without duplicating Rust's base64url/JSON parser in Swift.
- **Alternatives considered**:
  - *Keeping group name immutable in v1*: Rejected because Pablo explicitly asked in `multi-household-items.md`: *"Tapping on the active group opens its settings, where I can configure things like its name, members, etc."*
  - *Storing a local-only nickname override in `groups.json`*: Rejected because household members expect renaming a household in Group Settings to update the shared group name across devices.

## 3. Process-Wide State & Media Cache Isolation Across Group Switches

- **Decision**: Namespace `WorkspaceMedia`'s static `NSCache` keys by workspace storage identifier (and call `WorkspaceMedia.clearAllCache()` on every workspace switch), verify zero unsaved failed drafts (`store.hasUnsavedDrafts`) before switching, and await `current.stopSharing()` before activating the target `WorkspaceSyncCoordinator`.
- **Rationale**:
  - Code audit of `apps/ios/Spiti/` revealed that `WorkspaceMedia.cache` (`NSCache<NSString, UIImage>`) is currently keyed solely by relative asset path (e.g., `"assets/20261209-abcd1234.jpg"`). If Group A and Group B share a relative asset path, switching groups without namespacing/clearing the cache would display Group A's cached photo inside Group B!
  - `SpitiApp` already attaches `.id(ObjectIdentifier(sync))` to `SpitiRoot`, which guarantees SwiftUI tears down `WorkspaceRootView` and resets all `@State` (`selectedTab`, `homeNavPath`, `splitDetailNavPath`, `contactsNavPath`, `searchNavPath`, `sidebarSelection`, `sidebarHistory`, `expandedNodeIDs`, `searchQuery`, `searchSelectedTags`, `showingSettings`) cleanly on every switch.
  - Checking `UserDefaults` across the app confirmed only two global UI preferences exist (`todos-sort-order` and `calendar-view-mode`), neither of which holds household content.
  - Awaiting `current.stopSharing()` guarantees the previous group's Iroh endpoint, sync loop, and presence worker are completely closed before the newly activated group binds its endpoint.
- **Alternatives considered**:
  - *Keeping inactive groups' `WorkspaceSyncCoordinator` instances alive in memory*: Rejected because Pablo specified *"Only one group can be active at a time"* and keeping multiple Iroh endpoints/sync loops open wastes battery/network and increases complexity.

## 4. Settings UX, Group Switching & Active Group Orientation (UX Heuristics + iOS HIG Review)

- **Decision**:
  - Replace the single-row `Group` section in `SettingsView` with a **Groups** section whose header carries a trailing **`+` `Menu`** button (`Create a Group`, `Join a Group`), listing every joined group sorted alphabetically by name (stable tie-break by `workspaceID`).
  - Render the **active** group row as a `NavigationLink` (native disclosure chevron `>`, colored `SettingsIconBadge`, semibold title, `"Active · N members"` subtitle, preserving `accessibilityIdentifier("settings-group-row")` for backward compatibility with existing UI tests) opening `GroupSettingsView`.
  - Render each **inactive** group row as a plain `Button` (muted/secondary `SettingsIconBadge`, regular title, `"N members"` subtitle, no chevron) that switches the app to that group, triggers selection haptic feedback, and dismisses Settings.
  - Inside `GroupSettingsView`, add a top **Group Name** section with an inline `TextField`, validation matching `NotesInvite.maxNameUTF8Bytes` (120 UTF-8 bytes, non-blank), keyboard `.done` submit, and a conditional toolbar `Save` button when edited—directly above `Members` and the isolated bottom destructive `Unlink This [Device]` section.
  - On Mac/iPad sidebar (`WorkspaceSplitView`), display the active group's name as the sidebar navigation title when linked (falling back to `"Spiti+"` when unlinked or in local-folder mode) so multi-household users pass Krug's Trunk Test ("Where am I?") at a glance.
- **Rationale (UX Heuristics & iOS HIG Assessment)**:
  - **Krug's "Don't Make Me Think" & Trunk Test**: Pairing `"Active · N members"` + disclosure chevron `>` vs `"N members"` with no chevron makes the tap behavior self-evident without reading instructions—active drills into settings, inactive switches immediately. Putting the active group name in the Mac/iPad sidebar title ensures constant orientation.
  - **Nielsen #1 (Visibility of System Status) & #5 (Error Prevention)**: Guarding switches against `hasUnsavedDrafts`, confirming external invite links with `"Join “<Group Name>”?"`, detecting already-joined groups via `group_id`, and showing inline validation on group rename prevent accidental switches and data loss.
  - **Nielsen #4 (Consistency & Standards) & Apple HIG**: Uses `.insetGrouped` `List`, native `Menu` on the header `+` button (≥ 44×44pt hit target via `.contentShape(Rectangle())` / generous padding), standard `NavigationLink` disclosure only for drill-down rows, semantic typography/colors in Light & Dark modes, non-color-only active state indicators, and full VoiceOver labels + hints (`"Opens group settings"` vs `"Switches to this group"`).
  - **Superseding Spec 011 FR-005**: Spec `011-ios-onboarding-and-settings` intentionally excluded `Create a Group` from Settings under the single-household model so Settings stayed uncluttered when only one group was possible. Under the new multi-household model, placing a compact `+` menu right on the `Groups` section header satisfies multi-group creation/joining while keeping Settings rows clean and free of a standalone "Create a Group" row.
  - **Projected Heuristic & HIG Score**: 10/10 on UX Heuristics and 10/10 on iOS HIG (0 Severity 3+ issues), subject to simulator visual + `performAccessibilityAudit()` verification in Light/Standard and Dark/AXXXL during implementation.
- **Alternatives considered**:
  - *Putting a separate "Create a Group" / "Join a Group" button row at the bottom of the Groups section*: Rejected because Pablo specifically asked for `+` to the right of the `"Group"` header, and keeping creation/joining inside a compact header `+` menu preserves the calm Settings hierarchy from Spec 011.
  - *Separate push screen `RenameGroupView` instead of inline `Group Name` field in `GroupSettingsView`*: Rejected because an inline `TextField` right inside `GroupSettingsView` matches Apple Home's Home Settings pattern, removes an unnecessary navigation level, and immediately exposes name + members + unlink on one clean form.
  - *Opening a picker sheet from `+` instead of a native `Menu`*: Rejected because a native SwiftUI `Menu` with 2 items (`Create a Group`, `Join a Group`) is lighter, requires zero modal layering, and works natively on iPhone, iPad, and Mac Catalyst.

## 5. Multi-Group Unlink & External Invite Link Behavior

- **Decision**:
  - **Unlink with remaining groups**: Stop sharing the active group, copy its notes/assets to a new private offline backup workspace (outside `groups.json`, identical to existing safety behavior), remove the unlinked entry from `groups.json`, and immediately activate the remaining joined group with the most recent `lastActiveAt` (fallback: alphabetical first). Update unlink confirmation/footer copy dynamically when other groups remain (`"Stops syncing with <Group> and switches to <Next Group>. A private copy of your notes stays backed up on this <Device>."`) vs when it's the last group (`"...and returns to setup."`).
  - **External invite link while already linked**: Decode `PeerInviteInfo` via `inspect_invite(token)`:
    - If `groupID` is already active: alert `"You’re already in “<Group Name>”."`
    - If `groupID` is already joined (inactive): alert `"You’re already in “<Group Name>”."` with **Switch** / **Cancel**.
    - If `groupID` is new: alert `"Join “<Group Name>”?"` with **Join** / **Cancel**; confirming checks `hasUnsavedDrafts`, enrolls into a new `workspaces/<UUID>/` directory, registers in `groups.json`, stops sharing the previous group, and activates the newly joined group.
    - If enrollment fails, delete the newly created empty workspace directory so no orphan directories accumulate, and keep the previously active group untouched and active.
- **Rationale**: Eliminates the single-group dead-end ("Unlink this device first") while protecting against stray tapped links, duplicate local group entries, and partial-failure orphan state.
- **Alternatives considered**:
  - *Always returning to Onboarding after unlinking one of multiple groups*: Rejected because dropping a user who still has another joined household onto an empty "Create or Join" onboarding screen feels broken and strands their remaining group.
  - *Silently joining and switching on external invite URL without confirmation*: Rejected because an accidental link tap from Messages could unexpectedly switch households mid-task.
