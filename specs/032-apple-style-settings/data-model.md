# Data Model: Apple-Style Settings Redesign

**Feature**: `032-apple-style-settings` | **Date**: 2026-12-13 (Revised post-interrogation)

## 1. Settings Navigation Model (Swift / `Spiti`)

### `SettingsDestination` (Top-Level Sidebar / Root List)

```swift
enum SettingsDestination: Hashable {
    case profile
    case groups
    case storage // Mac Catalyst only
    // Reserved sibling cases for concurrent specs (not implemented in 032):
    // case appearance  // Spec 031-layered-appearance-settings
    // case devices     // Assessment multi-device-member-identity
}
```

- **State ownership**:
  - `SpitiApp` owns `loadState`, `agentStore` (hoisted from `SpitiRoot`), and `showingSettings` (hoisted from `WorkspaceRootView` above `.id(ObjectIdentifier(sync))`).
  - `SettingsView` owns local `@State private var selection: SettingsDestination? = .groups` for Mac/iPad `NavigationSplitView`.
- **Platform behavior**:
  - Mac Catalyst: `WindowGroup("Settings", id: "settings")` renders `SettingsView` in a single-instance modeless window (deduplicated via `connectedScenes` + `requestSceneSessionActivation`, excluded from `configureMacWindow()` titlebar hiding via `sceneID != "settings"`).
  - Regular-width iPad: `.sheet(isPresented: $showingSettings)` renders `SettingsView` with `NavigationSplitView` + plain `xmark` close button.
  - Compact iPhone: `.sheet(isPresented: $showingSettings)` renders `SettingsView` with `NavigationStack` + `.insetGrouped` `List` + plain `xmark` close button.

## 2. Group List & Active Group Hierarchy

- **Groups List (`GroupsListView`)**:
  - Source of truth: `joinedGroups: [JoinedGroupEntry]` (sorted alphabetically) + `activeGroupLocation: WorkspaceLocation?`.
  - Row behavior:
    - `entry.location == activeGroupLocation`: `NavigationLink` → `GroupSettingsView` (`Active · N members` subtitle + disclosure chevron `>`).
    - `entry.location != activeGroupLocation`: `Button` → calls `switchGroup(entry)` immediately (keeps Settings open so active state and `Groups` subtitle update in place).
  - Row swipe / context menu:
    - Destructive `Leave` → confirmation alert (`"Leave <Name>?"`) → calls `leaveGroup(entry)`.
- **Active Group Settings (`GroupSettingsView`)**:
  - `Name`: inline `TextField` bound to `store.groupName`, saves on Return / focus loss via `sync.renameGroup(_:)`.
  - `Members >`: `NavigationLink` → `GroupMembersView` (shows active member count).
  - *(Reserved slot for Spec 031 `Appearance >` / `group-appearance-row`, directly alongside `Members >` and `Advanced >`.)*
  - `Advanced >`: `NavigationLink` → `GroupAdvancedView` (`Properties >`, `Agent >`).

## 3. CRDT-Safe Member Removal Model (`crates/notes-peer`)

### Existing + Extended Roster Entities (`crates/notes-peer/src/group.rs`)
- `GroupPerson`: `{ id: Uuid, name: String, detail: Option<String> }` *(unchanged; retained on removal for history)*
- `GroupPeer`: `{ endpoint: EndpointId, person: Option<Uuid>, loro_peer_id: Option<u64>, extra_loro_peer_ids: Vec<u64> }` *(unchanged)*
- `People`:
  ```rust
  pub struct People {
      pub group: Group,
      pub people: BTreeMap<Uuid, GroupPerson>,
      pub peers: BTreeMap<EndpointId, GroupPeer>,
      pub avatars: BTreeMap<Uuid, Vec<u8>>,
      pub auto_hide_properties: Vec<String>,
      pub revoked_people: BTreeSet<Uuid>, // NEW: monotonic tombstone set in PEOPLE_ROOM
  }
  ```

### State Transition: `remove_member(person_id: Uuid)`
- **Preconditions**:
  1. Group is initialized and caller is an active member.
  2. `person_id != caller_person_id` (self-removal is rejected; use `Leave Group`).
  3. Idempotent if `person_id` is already in `revoked_people` or absent from `people`.
- **Mutation**:
  1. Insert `person_id.to_string() -> true` into `REVOKED_PEOPLE` `LoroMap` in `PEOPLE_ROOM`.
  2. Remove all `GroupPeer` entries from `PEERS` where `peer.person == Some(person_id)`.
  3. **Keep** `GroupPerson` in `PEOPLE` (and `loro_peer_id` / attribution mapping intact).
  4. Persist updated `PEOPLE_ROOM` in `CheckpointStore` and nudge peer sync.
- **Postconditions**:
  - `LocalNotes::roster()` (`crates/notes-peer/src/ffi.rs`) sets `active: !people.revoked_people.contains(&person.id)`.
  - `GroupMembersView` displays only active members (`member.active == true`).
  - `note_changes`, `NotePropertiesView`, and `WorkspaceFilterHelpers` preserve historical author attribution and `(former member)` labels.
  - Concurrent `register_fork_author` or `set_display_name` from a removed peer never fails `People::load` (`"unknown person"`) and never resurrects the member; any peer whose `person` is in `revoked_people` is denied sync (`ApprovalRequired`).

## 4. Storage Location State (Mac Only)

- **Entity**: `store.folder?.url` (security-scoped bookmark per `WorkspaceLocation` in `SpitiApp`).
- **Display**: Single tappable `Location` row showing `url.path` (or `"App Storage"` when `store.folder == nil`).
- **Transition**: Tapping `Location` opens `.fileImporter(allowedContentTypes: [.folder])` → calls `changeFolder(url)` without closing the Mac Settings window.

## 5. Shared Avatar Initials Rule (`AvatarInitials`)

- **Shared helper**: `AvatarInitials.from(_ name: String) -> String`, called by both `MemberAvatarView` (`SettingsView.swift`) and `ContactAvatarBadge` (`ContactsView.swift`).
- **Normalization**: Split on whitespace; keep only `CharacterSet.alphanumerics` scalars per token; drop empty tokens.
- **Output**: 0 tokens → `"?"`; 1 token → first scalar uppercased; 2+ tokens → first scalar of first token + first scalar of last token uppercased (`"Pablo (Mac)"` → `"PM"`).
