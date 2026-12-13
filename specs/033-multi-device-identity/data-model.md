# Data Model: Multi-Device Member Identity and Device Linking

**Feature**: `033-multi-device-identity` | **Date**: 2026-12-13

## 1. Extended Group Membership Schema (`crates/notes-peer/src/group.rs`)

### `GroupPeer` (Backward-Compatible Extension)

```rust
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct GroupPeer {
    pub endpoint: EndpointId,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub person: Option<Uuid>,
    #[serde(default, skip_serializing_if = "Option::is_none", with = "optional_peer_id")]
    pub loro_peer_id: Option<u64>,
    #[serde(default, skip_serializing_if = "Vec::is_empty", with = "peer_id_list")]
    pub extra_loro_peer_ids: Vec<u64>,
    // NEW (all optional for full backward compatibility with older peers):
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub device_id: Option<Uuid>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub device_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub device_class: Option<String>, // "iphone" | "ipad" | "mac"
}
```

### `People` (with Monotonic Revocation Sets)

```rust
pub struct People {
    pub group: Group,
    pub people: BTreeMap<Uuid, GroupPerson>,
    pub peers: BTreeMap<EndpointId, GroupPeer>,
    pub avatars: BTreeMap<Uuid, Vec<u8>>,
    pub auto_hide_properties: Vec<String>,
    pub revoked_people: BTreeSet<Uuid>,        // From Spec 032 (REVOKED_PEOPLE LoroMap)
    pub revoked_peers: BTreeSet<EndpointId>,   // NEW (REVOKED_PEERS LoroMap)
}
```

- **Active peer invariant**:
  ```rust
  pub fn is_active_peer(&self, endpoint: &EndpointId) -> bool {
      let Some(peer) = self.peers.get(endpoint) else { return false };
      if self.revoked_peers.contains(endpoint) {
          return false;
      }
      if let Some(person_id) = peer.person {
          if self.revoked_people.contains(&person_id) {
              return false;
          }
      }
      true
  }
  ```
- **Validation rules**:
  - `device_name`, when present, must pass `label()` (trimmed, non-empty, `<= 120` UTF-8 bytes, no control characters).
  - `device_class`, when present, is normalized to `"iphone" | "ipad" | "mac"` (unknown values accepted on read for forward compatibility).
  - `GroupPeer` rows are never deleted from `PEERS` on revocation so `author_for_peer_id(u64)` preserves historical edit attribution forever.

## 2. Local Per-Install Device Identity (`apps/ios/Spiti/DeviceIdentity.swift`)

Stored at `<storageDirectory>/device-identity.json` with `.completeFileProtection`:

```swift
struct DeviceIdentity: Codable, Equatable {
    static let currentSchemaVersion = 1
    var schemaVersion: Int
    let deviceID: UUID
    var deviceName: String   // Default: platform device name (e.g. "iPhone", "MacBook Pro")
    var deviceClass: String  // "iphone" | "ipad" | "mac"
}
```

- Generated once on first launch and persisted for the lifetime of the app installation.
- Stamped onto the local `GroupPeer` in every group on create, enroll, pair, and sync startup via `LocalNotes.setDeviceMetadata(deviceId:deviceName:deviceClass:)`.

## 3. Aggregated Linked Devices Model (`Settings > Devices`)

Derived on demand across all `JoinedGroupEntry` workspaces in `GroupRegistry`:

```swift
struct LinkedDeviceSummary: Identifiable, Equatable {
    enum Key: Hashable {
        case deviceID(UUID)
        case legacyEndpoint(String) // Fallback for peers without device_id
    }
    let key: Key
    let displayName: String         // deviceName or fallback ("Linked Device")
    let deviceClass: String?        // Drives SF Symbol (iphone / ipad / laptopcomputer)
    let isCurrentDevice: Bool
    let groupIDs: [UUID]            // Groups where this device is active for currentMemberID
    let endpointsByGroup: [UUID: [String]]

    var id: Key { key }
}
```

- **Aggregation rule**:
  1. For each joined group, read active `PeerDevice` entries belonging to `currentMemberID`.
  2. Group entries by `device_id` (or `legacyEndpoint` when `device_id == nil`).
  3. Mark `isCurrentDevice = true` if `key == .deviceID(localDeviceIdentity.deviceID)` or if `endpointsByGroup` contains the local group's `endpoint_id`.
  4. Sort with `isCurrentDevice` first, then alphabetically by `displayName`, tie-breaking by stable key string.

## 4. State Transitions

### A. `issue_peer_for_person` (Host during Pairing)
- **Preconditions**: Caller's `endpoint` satisfies `roster.is_active_peer(&caller)` and maps to `person = Some(caller_person_id)`.
- **Mutation**:
  1. Generate fresh `SecretKey`.
  2. Insert `GroupPeer { endpoint: key.public(), person: Some(caller_person_id), device_id: Some(req.device_id), device_name: Some(req.device_name), device_class: Some(req.device_class), loro_peer_id: None, extra_loro_peer_ids: [] }` into `PEERS`.
  3. Commit and save `PEOPLE_ROOM`, export full Loro snapshot bytes for `PEOPLE_ROOM`.
- **Postcondition**: New device is authorized as `caller_person_id` in this group; `roster.people.len()` is unchanged.

### B. `enroll_paired_group` (Client during Pairing)
- **Preconditions**: Target workspace store does not yet contain `PEOPLE_ROOM`.
- **Mutation**:
  1. Write `endpoint_key = bundle.secret_key` to `CheckpointStore`.
  2. Import `bundle.people_snapshot` into `PEOPLE_ROOM`.
  3. Stamp local `loro_peer_id` (`register_peer_author`) and local device metadata (`register_device_metadata`) into `PEOPLE_ROOM`.
- **Postcondition**: Workspace is immediately openable offline with full group identity and roster, and ready to sync notes from any reachable group peer (including the host or Kind2).

### C. `remove_device` (Swipe / Context-Menu Delete in `Settings > Devices`)
- **Preconditions**:
  1. Target is NOT the current device (`!summary.isCurrentDevice`).
  2. User confirms destructive alert (`"Remove <Device Name>?"`).
- **Mutation** (iterated across every joined group in `summary.groupIDs`):
  1. In each group's `CheckpointStore`, verify caller is active and maps to `caller_person_id`.
  2. Find every `GroupPeer` where `peer.person == Some(caller_person_id)` and (`peer.device_id == Some(target_device_id)` OR legacy `peer.endpoint == target_endpoint`).
  3. Reject if any matched endpoint equals caller's own `endpoint_id`.
  4. Insert `endpoint.to_string() -> true` into `REVOKED_PEERS` `LoroMap` and save `PEOPLE_ROOM`.
  5. Nudge sync on the active group; inactive groups propagate on next activation.
- **Postcondition**: Target device disappears immediately from `Settings > Devices`, loses sync authorization (`ApprovalRequired`) once propagated, and historical edits from that device still display `caller_person_id`'s name.
