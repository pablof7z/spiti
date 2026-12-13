# Technical Research: Multi-Device Member Identity and Device Linking

**Feature**: `033-multi-device-identity` | **Date**: 2026-12-13

## Decision 1: Per-Install `device_id` on `GroupPeer` vs Single Global Iroh Key

- **Decision**: Keep independent per-group Iroh `SecretKey`s (`endpoint_key` per `CheckpointStore`) and add optional `device_id: Option<Uuid>`, `device_name: Option<String>`, and `device_class: Option<String>` fields to `GroupPeer` in `PEOPLE_ROOM`. Each install persists one `device_id` in Application Support (`device-identity.json`) and stamps it onto its own `GroupPeer` entry on create, enroll, and sync (mirroring `register_peer_author`).
- **Rationale**: When an external household member (Bob) invites Alice to a new group, Bob generates the Iroh `SecretKey` inside `GroupInvite` — Bob cannot know Alice's global device key. Keeping per-group keys preserves external invites unchanged and keeps groups cryptographically unlinkable at the transport layer, while `device_id` lets `Settings > Devices` aggregate and revoke one physical device across all joined groups cleanly.
- **Alternatives considered**:
  - Single global Iroh keypair per device: breaks external per-group `GroupInvite` flow where the inviter mints the keypair.
  - Matching devices by `device_name` string: breaks when a user owns two devices with the same default name (e.g., two `"iPhone"` devices) or renames a device.

## Decision 2: Monotonic `REVOKED_PEERS` Tombstone (Keeping `GroupPeer` Rows Intact)

- **Decision**: Add a monotonic `REVOKED_PEERS` `LoroMap` (`endpoint_id_string -> true`) in `PEOPLE_ROOM` alongside Spec 032's `REVOKED_PEOPLE` map. Do NOT delete `GroupPeer` rows from `PEERS` on device revocation. Gate all authorization (`routes`, `accept_join`, `verify_enrolled_peer`, `roster`, `issue`, `rename_group`, `remove_device`) on `People::is_active_peer(endpoint)` (`peers.contains_key(endpoint) && !revoked_peers.contains(endpoint) && !person_is_revoked`).
- **Rationale**:
  1. `People::author_for_peer_id(u64)` resolves historical Loro commit authors through `GroupPeer.loro_peer_id -> GroupPerson`. Keeping `GroupPeer` intact guarantees edits made on a revoked device keep their `"Alice"` attribution forever instead of degrading to `"Unknown"`.
  2. Under concurrent offline edits (e.g., the removed iPhone runs `register_fork_author` before learning it was revoked), deleting `PEERS[endpoint]` can race with Loro map `insert` and resurrect the peer. A monotonic `REVOKED_PEERS` tombstone converges deterministically in every merge order.
  3. Directly mirrors Spec 032's `REVOKED_PEOPLE` architecture so both member removal and device removal share one mental model.
- **Alternatives considered**:
  - Deleting `PEERS[endpoint]` on revocation: loses `loro_peer_id` historical attribution and risks CRDT resurrection under concurrent offline `register_peer_author` / `register_fork_author`.

## Decision 3: Direct Ephemeral Iroh Pairing Protocol (`household/notes/pair/1`)

- **Decision**: Run a short-lived Iroh endpoint on a dedicated ALPN (`household/notes/pair/1`) when the user opens `Add a Device`. The QR/link encodes `{ endpoint: EndpointId, token: [u8; 32], loopback: Option<SocketAddr> }` (~120 bytes base64url, prefix `pair.`). The receiving device connects over Iroh QUIC (pinning the server's `EndpointId`), sends `PairRequest` containing `token`, its `device_id`, `device_name`, `device_class`, and `existing_group_ids`. The host verifies `token` in constant time, mints a fresh `SecretKey` and commits a new `GroupPeer` bound to `currentMemberID` in each non-revoked joined group (skipping `existing_group_ids`), and responds with `PairResponse` containing profile name/avatar and each group's `{ group_id, group_name, secret_key, people_snapshot, contacts, is_active }`. The host closes the pairing listener immediately after one successful pairing or when the user dismisses the screen.
- **Rationale**:
  - Fixed ~120-byte QR payload works identically for 1 group or 20 groups.
  - Zero long-lived private keys ever appear in QR codes, clipboards, or chat logs.
  - Solves inactive-group enrollment cleanly: the host transfers each inactive group's updated `PEOPLE_ROOM` Loro snapshot directly to the new device during pairing, so the new device can open all groups immediately and sync with other peers (including Kind2) once either device next syncs that group.
  - Committing `GroupPeer` on the host immediately before sending `PairResponse` guarantees the receiving device never ends up with a key the host forgot to commit if the final ACK drops.
- **Alternatives considered**:
  - Static multi-group bundle URL: overflows `MAX_INVITE = 2048` around 4 groups, fails for inactive groups without an always-on peer, and exposes long-lived private keys in clipboard/chat.
  - Personal sync meta-group: requires always-on secondary background sync conflicting with Spec 018 FR-002 and adds disproportionate complexity (KISS).

## Decision 4: Atomic Multi-Group Staging on the Receiving Device

- **Decision**: On the receiving device, `DevicePairingCoordinator` stages every newly paired group into fresh directories under `workspaces/<new-uuid>/` (writing `endpoint_key`, importing `people_snapshot`, and calling `register_peer_author` + `register_device_metadata`). Only after every group stages cleanly does it update `UserProfileStore` and atomically persist `GroupRegistry` + activate the host's active group (or keep current group if already active). Any error or cancellation deletes all newly staged directories before surfacing a recovery alert.
- **Rationale**: Prevents half-enrolled or orphaned workspaces on mid-transfer network failure (Spec 033 FR-007, Constitution Principle IV).

## Decision 5: Per-Person Live Presence & Cursors

- **Decision**: Filter and deduplicate live `PeerPresence` in `WorkspaceSyncCoordinator` / `LiveCollaboration` using `HouseholdRoster`:
  1. Resolve each `PeerPresence.endpoint` to its `HouseholdMember` via `roster.member(forEndpoint:)`.
  2. Drop any presence whose member ID equals `roster.currentMemberID` (hiding the user's own other devices).
  3. Group remaining presences by `member.id` (falling back to `endpoint` only if unmapped) and keep one representative indicator per person (preferring `editing == true`, then non-nil selection, then stable endpoint order).
- **Rationale**: Keeps `crates/notes-peer/src/presence.rs` wire-compatible with existing peers (no breaking presence protocol bump) while guaranteeing strictly per-person presence and cursors across all UI surfaces.

## Decision 6: Coordination Boundaries with Concurrent Specs 031 & 032

- **Spec 032 (Apple-style Settings)**: Plug into reserved `SettingsDestination.devices` (`settings-devices-row`), reuse `DirectQRScannerSheet` for scanning pairing QR codes, follow minimal no-footer Apple Settings style, and support both swipe-to-delete (iOS) and context-menu `Remove` (Mac).
- **Spec 031 (Layered Appearance Settings)**: Pairing transfers group enrollments + profile name/avatar only; personal appearance overrides remain device-local per Spec 031 FR-008.
