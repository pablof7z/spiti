# Phase 1 Data Model: Multi-Household Groups & Switching

**Feature**: `018-multi-household-groups` | **Date**: 2026-12-09 | **Spec**: [spec.md](spec.md)

## 1. Local Storage Layout (iOS & Mac Catalyst)

```text
<storageDirectory>/                           # Application Support/Spiti (or temp SpitiUIReview/<id>)
├── active-workspace                          # Existing: UTF-8 UUID string of active workspace (absent for legacy root)
├── groups.json                               # NEW: Atomic JSON GroupRegistry of all joined groups
├── workspace.sqlite                          # Legacy single-group install DB (referenced via .legacyRoot if present)
├── display-name                              # Legacy single-group install display name
└── workspaces/
    ├── <workspace-uuid-1>/                   # Active or inactive joined group
    │   ├── workspace.sqlite                  # Isolated CheckpointStore (Iroh key, Loro peer_id, PEOPLE_ROOM, notes, assets)
    │   └── display-name                      # Per-group local display name
    ├── <workspace-uuid-2>/                   # Another joined group (completely isolated)
    │   ├── workspace.sqlite
    │   └── display-name
    └── <backup-uuid>/                        # Private post-unlink backup (NOT listed in groups.json)
        ├── workspace.sqlite
        └── display-name
```

## 2. Swift Domain Entities (`apps/ios/Spiti/GroupRegistry.swift`)

### `WorkspaceLocation`

Identifies where a joined group's local SQLite store and `display-name` file live on disk without moving legacy data.

| Case | Serialized Representation | Resolved Directory |
|------|---------------------------|--------------------|
| `.legacyRoot` | `{"kind":"legacyRoot"}` | `<storageDirectory>/` |
| `.workspace(UUID)` | `{"kind":"workspace","id":"<UUID>"}` | `<storageDirectory>/workspaces/<UUID>/` |

- `storageIdentifier: String`: `"legacy-root"` for `.legacyRoot`, `id.uuidString` for `.workspace(id)`. Used both as stable `Identifiable` ID and as the namespace prefix for `WorkspaceMedia` image cache keys.

### `JoinedGroupEntry`

| Field | Type | Constraints / Semantics |
|-------|------|-------------------------|
| `location` | `WorkspaceLocation` | Unique within `GroupRegistry.groups`; determines on-disk directory |
| `groupID` | `UUID` | Immutable shared `Group.id` from `.household.json`; unique across joined entries (prevents duplicate joins of the same household) |
| `name` | `String` | Cached latest human-readable group name (1–120 UTF-8 bytes, trimmed, non-control); updated on load, sync reload, and rename |
| `memberCount` | `Int` | Cached count of `HouseholdRoster.choices` (≥ 1 when initialized); updated whenever the active workspace reloads |
| `lastActiveAt` | `Date` | Updated when created, joined, or activated; drives deterministic post-unlink fallback selection |

**Display ordering**:
- Sorted alphabetically by `name.localizedCaseInsensitiveCompare`, tie-broken by `location.storageIdentifier` for deterministic, non-jumping rows in Settings.
- Fallback next-group selection on unlink: remaining entry with maximum `lastActiveAt`, tie-broken alphabetically by `name`, then `location.storageIdentifier`.

### `GroupRegistry` (Persisted in `groups.json`)

| Field | Type | Semantics |
|-------|------|-----------|
| `schemaVersion` | `Int` | Currently `1` |
| `groups` | `[JoinedGroupEntry]` | All currently joined groups on this device |

**Persistence & Migration Rules**:
1. Written atomically with `.atomic` and `.completeFileProtection` to `<storageDirectory>/groups.json`.
2. **Legacy auto-seeding**: On startup, if `groups.json` does not exist and the active workspace (`selectedDirectory()`) has `groupID != nil` and `groupName != nil`, seed `groups.json` with a single `JoinedGroupEntry` referencing `.legacyRoot` (if `active-workspace` file is absent) or `.workspace(id)` (if `active-workspace` file holds `id`).
3. **Live metadata refresh**: Whenever the active `WorkspaceStore` reloads (`groupName` or `roster` changes after remote sync, invite issuance, or group rename), update the matching entry's `name` and `memberCount` in `groups.json` if changed.
4. **Consistency check**: If a `groups.json` entry's directory is missing on disk during activation, surface an actionable error rather than crashing.

## 3. Shared Replicated Group Entity (`crates/notes-peer`)

### `Group` (`crates/notes-peer/src/group.rs`)

| Field | Type | Mutability | Role |
|-------|------|------------|------|
| `id` | `Uuid` | **Immutable** | Authoritative room auth key (`group.id.as_bytes()`), sync authorization identity, and duplicate-join detection key |
| `name` | `String` | **Mutable** via `group::rename_group` | Human-readable household label (trimmed, 1–120 UTF-8 bytes, no control / U+2028 / U+2029 chars) stored in `PEOPLE_ROOM` Loro map `"group"["identity"]` |

**Validation & Replication Invariants**:
- `group::rename_group(store, endpoint, name)`:
  1. Requires `store.contains(PEOPLE_ROOM)` and `roster.peers.contains_key(&endpoint)`.
  2. Validates `label(name)?` (same 1–120 UTF-8 byte & control-char rule as `create` and `rename_person`).
  3. Preserves `roster.group.id` unchanged; replaces `group.name` in Loro map `GROUP / IDENTITY` and commits/saves `PEOPLE_ROOM`.
  4. No-op (does not emit redundant CRDT commit) when trimmed name equals current `roster.group.name`.
- **Identity comparison rule**: All authorization and persistence checks in `crates/notes-peer/src/group_mobile.rs` (`publish_presence`, `room_permission`, `SharedRooms::persist_room`, `serve_presence`, `serve_documents`) compare strictly by `group_id: Uuid` rather than full `Group` struct equality so remote or local renames never drop sync or presence.

### `PeerInviteInfo` (`crates/notes-peer/src/ffi.rs`)

| Field | Type | Semantics |
|-------|------|-----------|
| `group_id` | `String` | Canonical UUID string of `GroupInvite.group.id` |
| `group_name` | `String` | Group name embedded in the invite token at issuance time |

## 4. State Transitions

```text
[Unlinked / Onboarding]
  |-- Create a Group ------------------> [Active: Group A] (registry: [A])
  |-- Join a Group --------------------> [Active: Group A] (registry: [A])
  |-- Mac: Open Local Folder ----------> [Active: Local Folder] (registry: [])

[Active: Group A] (registry: [A])
  |-- Settings + -> Create Group B ----> [Active: Group B] (registry: [A, B]; A paused)
  |-- Settings + -> Join Group B ------> [Active: Group B] (registry: [A, B]; A paused)
  |-- External invite (new Group B) ---> Confirm -> [Active: Group B] (registry: [A, B]; A paused)
  |-- External invite (existing A) ----> Alert "Already in A" (stays on A)
  |-- Rename Group A ------------------> [Active: Group A'] (PEOPLE_ROOM updated + synced; registry updated)
  |-- Unlink Group A (only group) -----> Backup A -> [Unlinked / Onboarding] (registry: [])

[Active: Group B] (registry: [A, B])
  |-- Tap inactive Group A ------------> Guard drafts -> Pause B -> Clear media cache -> [Active: Group A]
  |-- External invite (existing A) ----> Alert "Already in A" -> Switch -> [Active: Group A]
  |-- Unlink Group B (A remains) ------> Backup B -> Remove B -> Pause B -> [Active: Group A] (registry: [A])
  |-- Mac: Choose Local Folder --------> Pause B -> [Active: Local Folder] (registry: [A, B], all inactive)

[Active: Local Folder (Mac)] (registry: [A, B])
  |-- Tap inactive Group A ------------> Guard drafts -> Clear bookmark -> [Active: Group A]
```

## 5. Cache Isolation Invariant

- `WorkspaceMedia` cache keys are formatted as `"\(cacheNamespace)::\(normalizedAssetPath)"` (where `cacheNamespace` is `WorkspaceLocation.storageIdentifier` or folder path) AND `WorkspaceMedia.clearAllCache()` is invoked during every workspace transition in `SpitiApp.activate(_:)`.
- `SpitiRoot` retains `.id(ObjectIdentifier(sync))` so switching groups constructs a fresh `WorkspaceRootView` with clean navigation paths, sidebar selection/history, search state, and collaborator overlays.
