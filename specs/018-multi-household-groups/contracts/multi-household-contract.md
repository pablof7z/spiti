# Phase 1 Contracts: Multi-Household Rust FFI & Settings UI

**Feature**: `018-multi-household-groups` | **Date**: 2026-12-09 | **Spec**: [spec.md](spec.md)

## 1. Rust `notes-peer` UniFFI Contract (`crates/notes-peer/src/ffi.rs`)

### New Exported Record & Free Function

```rust
#[derive(uniffi::Record)]
pub struct PeerInviteInfo {
    pub group_id: String,
    pub group_name: String,
}

#[uniffi::export]
pub fn inspect_invite(token: String) -> Option<PeerInviteInfo>
```

- **Behavior**: Decodes `token` with `GroupInvite::decode(&token)`. Returns `Some(PeerInviteInfo)` on a valid invite token or `None` if malformed/oversized/invalid contacts.
- **Privacy**: Does NOT expose the invite's private key or peer addresses to Swift UI code.

### New `LocalNotes` Methods

| Method | Signature | Behavior & Errors |
|--------|-----------|-------------------|
| `group_id` | `pub fn group_id(&self) -> Result<Option<String>, WorkspaceError>` | Returns `Ok(Some(uuid))` when `PEOPLE_ROOM` exists, `Ok(None)` when unlinked, `Err(WorkspaceError::Read)` on storage failure. |
| `rename_group` | `pub fn rename_group(&self, name: String) -> Result<(), WorkspaceError>` | Verifies caller's `endpoint_id` is in `PEOPLE_ROOM.peers`, validates `label(&name)` (non-blank, ≤ 120 UTF-8 bytes, no control chars), updates `GROUP / IDENTITY` keeping `group.id` immutable, saves `PEOPLE_ROOM`. Returns `Err(WorkspaceError::ApprovalRequired)` if caller is not a peer in `PEOPLE_ROOM`, `Err(WorkspaceError::Save)` on validation or storage error. |

### Backward Compatibility

- All existing `LocalNotes` FFI methods (`group_name`, `create_group`, `roster`, `issue_invite`, `set_display_name`, `enroll`, `synchronize`, `pause`, etc.) remain signature-compatible.
- Existing peers on older builds continue reading `.household.json` cleanly; updated `notes-peer` builds compare group identity strictly by `group.id` so renames propagate cleanly without dropping connections.

## 2. Swift App Lifecycle Contract (`SpitiApp` & `GroupRegistry`)

### Workspace Transitions

| Operation | Preconditions | Side Effects | Failure Behavior |
|-----------|---------------|--------------|------------------|
| `switchGroup(to: JoinedGroupEntry)` | `!current.store.hasUnsavedDrafts`; target != currently active location | Awaits `current.stopSharing()`, clears `WorkspaceMedia` cache, writes `active-workspace` (or removes it for `.legacyRoot`), clears Mac `bookmarkKey`, updates `lastActiveAt` + metadata in `groups.json`, activates target coordinator | Throws actionable error; keeps current workspace active and syncing |
| `createGroup(name:displayName:)` | `!current.store.hasUnsavedDrafts` (if currently active); valid names | Creates `workspaces/<newID>/`, calls `createGroup` + `seedStarterHomeIfEmpty`, appends entry to `groups.json`, stops sharing previous coordinator, writes `active-workspace`, activates new coordinator | Deletes newly created `workspaces/<newID>/` if creation fails; current workspace untouched |
| `joinGroup(_ invite: NotesInvite)` | `!current.store.hasUnsavedDrafts` (if currently active); `groupID` not already in registry | Creates `workspaces/<newID>/`, calls `enroll(invite)` against peers, appends entry to `groups.json`, stops sharing previous coordinator, writes `active-workspace`, activates new coordinator | Deletes `workspaces/<newID>/` on enrollment failure; current workspace untouched |
| `unlinkActiveGroup()` | Active workspace is linked | Stops sharing active coordinator, copies notes/assets to private backup `workspaces/<backupID>/`, removes active entry from `groups.json`. If remaining entries exist → activates most-recently-active remaining group; else → activates unlinked backup workspace (showing `OnboardingView`) | Restores `current.setActive(phase == .active)`; keeps entry in `groups.json`; shows unlink failure alert |
| `renameActiveGroup(_ name: String)` | Active workspace is linked; `sync.status != .approvalRequired`; valid trimmed name (1–120 UTF-8 bytes) | Calls `notes.renameGroup(name:)`, reloads `WorkspaceStore`, updates `groups.json` cached name, wakes sync loop | Throws error; leaves name unchanged and surfaces inline error |

## 3. Settings & Group Settings UI Contract

### `SettingsView`

1. **Profile Section** (unchanged position at top):
   - Displays active group's display name and initials avatar; drills into `ProfileSettingsView` (edits apply to active group's local `display-name` and active group's `.household.json`).
2. **Groups Section** (visible whenever `sync.sharingEnabled && (!groups.isEmpty || sync.isLinked)`):
   - **Section Header**:
     ```text
     GROUPS                                                     [+]
     ```
     - Leading: `Text("Groups")` in standard section header styling (`HighContrastTint.secondaryText`).
     - Trailing: Native SwiftUI `Menu` with `Image(systemName: "plus")` label, ≥ 44×44pt hit area, `.accessibilityLabel("Add Group")`, `.accessibilityIdentifier("settings-add-group-button")`, containing:
       1. `Button("Create a Group", systemImage: "plus.circle")` → navigates to `CreateGroupView` inside Settings' `NavigationStack` (pre-filled with current `displayName`; dismisses Settings on success).
       2. `Button("Join a Group", systemImage: "qrcode.viewfinder")` → navigates to `InviteWelcomeView` inside Settings' `NavigationStack` (shows `"Joining group…"` overlay while enrolling; dismisses Settings on success).
   - **Rows** (sorted alphabetically by `name`, tie-break `storageIdentifier`):
     - **Active Group Row** (`entry.location == activeLocation && store.folder == nil`):
       - `NavigationLink` → `GroupSettingsView`.
       - Leading: `SettingsIconBadge(systemImage: "house.fill", color: .blue)`.
       - Content: Semibold group name + secondary subtitle `"Active · \(memberCountText)"` (or `"Active"` if count is 0).
       - Trailing: Standard `NavigationLink` disclosure chevron.
       - Accessibility: `accessibilityIdentifier("settings-group-row")`, combined element reading `"<Group Name>, Active, <N> members"`, hint `"Opens group settings"`.
     - **Inactive Group Row** (`entry.location != activeLocation || store.folder != nil`):
       - `Button` (no disclosure chevron).
       - Leading: `SettingsIconBadge(systemImage: "house.fill", color: Color(.systemGray))`.
       - Content: Regular group name + secondary subtitle `"\(memberCountText)"` (when count > 0).
       - Tap action: Calls `switchGroup(to: entry)`, triggers `UISelectionFeedbackGenerator().selectionChanged()`, dismisses Settings. If blocked by unsaved drafts, presents an alert in Settings without switching.
       - Accessibility: `accessibilityIdentifier("settings-inactive-group-row-\(entry.location.storageIdentifier)")`, combined element reading `"<Group Name>, <N> members"`, hint `"Switches to this group"`.
3. **Notes Folder Section** (Mac-only, unchanged behavior):
   - Remains below `Groups` on Mac Catalyst. Choosing a local folder pauses the active synced group while keeping all joined groups intact in `Groups` (rendered as inactive rows so one tap switches back to any synced group).

### `GroupSettingsView` (Active Group Settings)

1. **Approval-required banner** (unchanged, shown when `sync.status == .approvalRequired`):
   - `"Sharing paused. Unlink this <Device> to join again."`
2. **Group Name Section** (NEW, top of form):
   - Header: `"Group Name"`
   - Editable `TextField("Group name", text: $draftGroupName)` with `.textInputAutocapitalization(.words)`, `.submitLabel(.done)`, `.disabled(sync.status == .approvalRequired)`, `.accessibilityIdentifier("group-name-field")`.
   - Inline validation message for blank name (`"Enter a group name."`) or >120 UTF-8 bytes (`"Shorten the group name to save."`) or save error (`"Couldn’t save the group name. Try again."`).
   - Conditional toolbar `Save` button (`.confirmationAction`, `accessibilityIdentifier("group-name-save-button")`) shown whenever `trimmedGroupName != savedGroupName && !trimmedGroupName.isEmpty && !groupNameTooLong && sync.status != .approvalRequired`.
   - Footer: `"Visible to all members of this group."`
3. **Members Section** (unchanged):
   - `NavigationLink` to `GroupMembersView` with `SettingsIconBadge(systemImage: "person.2.fill", color: .green)`, `"Members"`, trailing member count, `accessibilityIdentifier("group-members-row")`.
4. **Destructive Unlink Section** (updated footer/alert wording for multi-group context):
   - Button `"Unlink This <Device>"` (`.destructive`, `accessibilityIdentifier("group-unlink-button")`).
   - When other joined groups remain (`remainingGroupCount > 0`):
     - Footer & alert explain that this device stops syncing with `<Group>`, switches to `<Next Group>` (or another joined group), and keeps a private local backup copy of `<Group>`'s notes.
   - When this is the last joined group (`remainingGroupCount == 0`):
     - Keeps existing wording: stops syncing with `<Group>`, returns to setup, and keeps a private local backup copy locally.

### Main Workspace Orientation (`WorkspaceSplitView`)

- Regular-width sidebar (`WorkspaceSplitView`): `.navigationTitle(store.groupName ?? "Spiti+")` so iPad and Mac users always see which household is active.

### External Invite Link Handling (`SpitiRoot`)

- When an incoming invite URL arrives while linked:
  1. Validate URL with `NotesInvite(url:)` and inspect with `inspectInvite(token:)`.
  2. If `groupID` matches the currently active group → alert `"You’re already in “<Group Name>”."` with `OK`.
  3. If `groupID` matches an inactive joined group → alert `"You’re already in “<Group Name>”."` with **Switch to Group** and **Cancel**.
  4. Otherwise → alert `"Join “<Group Name>”?"` with **Join** and **Cancel**; tapping **Join** enrolls into a new isolated workspace and switches to it without unlinking existing groups.
