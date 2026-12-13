# Idea Research: Multi-Device Member Identity and Device Linking

- **Slug**: multi-device-member-identity
- **Created**: 2026-12-13
- **Evidence confidence (overall)**: high

## Users & Demand

- The project owner directly requested linking N devices under one member identity ("Pablo") and an "Add Device" flow in Settings that enrolls a new device into all joined groups at once — [source: intake.md] (confidence: high).
- Multi-device single-person usage (Mac + iPhone belonging to the same member) is already modeled in Spiti+ integration tests to prevent a user's own Mac edits from flagging as unseen remote edits on their iPhone — [source: `crates/notes-peer/tests/unseen_metadata.rs:122-162`] (confidence: high).
- Multi-household membership is already shipped, meaning a single person commonly belongs to multiple independent groups on the same device — [source: `specs/018-multi-household-groups/spec.md`, `apps/ios/Spiti/GroupRegistry.swift`] (confidence: high).
- Users with 2+ devices and 2+ groups currently suffer multiplicative friction (N devices times M groups) and pollutions in member rosters, `@mention` pickers, edit history attribution, and unseen-change badges — [source: `crates/notes-peer/src/group.rs:129-150`, `apps/ios/Spiti/HouseholdRoster.swift:42-52`] (confidence: high).

## Prior Art

- **Internal data model (`GroupPerson` vs `GroupPeer`)** — `.household.json` already separates member identity (`people: BTreeMap<Uuid, GroupPerson>`) from device credentials (`peers: BTreeMap<EndpointId, GroupPeer>` with `person: Option<Uuid>`). `PeerPerson.endpoints` and `HouseholdMember.endpoints` already collect multiple endpoints per person, `history.rs` attributes commits through `GroupPeer -> GroupPerson`, `unseen_metadata.rs` suppresses unseen indicators across same-person devices, and `household-agent` authenticates per-device Ed25519 keys and resolves them to `person.id` and `person.name` — [source: `crates/notes-peer/src/group.rs:384-431`, `crates/notes-peer/src/ffi.rs:256-281`, `crates/notes-peer/src/history.rs:505-513`, `apps/backend/src/workspace_peer.rs:59-84`, `apps/household-agent/src/auth.ts`] (confidence: high).
- **Internal gap in invite issuance** — `group::issue()` unconditionally generates a brand-new `GroupPerson` UUID for every invite; there is no API to issue a `GroupPeer` key attached to an existing `GroupPerson.id` — [source: `crates/notes-peer/src/group.rs:129-150`] (confidence: high).
- **Internal unified local profile** — `UserProfileStore` already stores a single display name and avatar per device in `storageDirectory` and reconciles it into each group's roster on activation — [source: `apps/ios/Spiti/UserProfile.swift`, `apps/ios/Spiti/WorkspaceStore.swift:84-101`] (confidence: high).
- **External precedent (Signal Linked Devices, WhatsApp Companion Mode, Element/Matrix QR login)** — Decentralized and E2EE apps link secondary devices by encoding a short ephemeral rendezvous address and public key in a QR code, then transferring per-group or account credentials over an authenticated direct channel between the two devices while both are open, rather than stuffing all group secrets into a static QR code — [source: ASSUMPTION based on standard E2EE client architecture] (confidence: medium).

## Market & Context

- Today's workaround is issuing a separate invite per group for each additional device. That creates duplicate `GroupPerson` entries in every group (triggering disambiguation suffixes like `Pablo (a1b2c3d4)` in `HouseholdMember.choiceLabel`), splits edit history and unseen-change tracking across fake identities, and requires repeating the QR/link flow once per group — [source: `apps/ios/Spiti/HouseholdRoster.swift:42-52`, `crates/notes-peer/src/group.rs:129-150`] (confidence: high).
- Cost of doing nothing grows linearly with both device count (iPhone, iPad, Mac) and group count (household, vacation home, shared projects). Every new device permanently clutters every group's member list because in-app member/device removal does not exist yet — [source: `specs/018-multi-household-groups/spec.md:141`] (confidence: high).

## Data & Constraints

- **Invite token and QR size ceiling** — `GroupInvite` is capped at `MAX_INVITE = 2048` bytes in both Rust and Swift (`crates/notes-peer/src/group.rs:21`, `apps/ios/Spiti/NotesInvite.swift:10`). One single-group `GroupInvite` encodes a `Group`, a 32-byte `SecretKey`, and up to 8 32-byte `EndpointId` contacts (~400 to 550 base64url bytes). Packing 4+ groups into one static invite token exceeds 2048 bytes and produces dense QR codes that fail camera scans on compact phones — [source: `crates/notes-peer/src/group.rs:584-614`] (confidence: high).
- **Single active sync session** — Only the currently active group runs Iroh peer sync and presence (`specs/018-multi-household-groups/spec.md` FR-002). Writing a new `GroupPeer` into an inactive group's local `.household.json` does not propagate to other group peers (such as Kind2) until that group syncs, and the issuing device is not listening on inactive groups' Iroh endpoints — [source: `specs/018-multi-household-groups/spec.md:94,101`, `apps/ios/Spiti/SpitiApp.swift:1259`] (confidence: high).
- **Per-group isolated keys and UUIDs** — Each joined group has its own SQLite `CheckpointStore`, its own Iroh `SecretKey` (`endpoint_key`), and its own `GroupPerson.id` (UUID). There is no global account key or cross-group personal CRDT room — [source: `crates/notes-peer/src/group_mobile.rs:306-312`, `apps/ios/Spiti/GroupRegistry.swift:20-86`] (confidence: high).
- **Missing device metadata** — `GroupPeer` contains `{ endpoint, person, loro_peer_id, extra_loro_peer_ids }` with no device label, device class, or added timestamp, so UI cannot identify which device is which without extending `GroupPeer` (backward-compatibly with `#[serde(default)]`) — [source: `crates/notes-peer/src/group.rs:392-408`] (confidence: high).
- **Live presence self-display** — `PeerPresence` carries `endpoint` and `name`, not `person_id`. Two devices belonging to the same `GroupPerson` viewing the same note would see each other as a remote collaborator unless filtered by `currentMember.endpoints` — [source: `crates/notes-peer/src/presence.rs:49-55`, `apps/ios/Spiti/HouseholdRoster.swift:91-93`] (confidence: high).
- **Constitutional boundaries** — Must preserve Privacy by Default (no invite secrets or private keys in logs), Clear App Ownership (simplest design without introducing a central account server), and Reliable & Reversible Changes (partial failures during multi-group linking must not corrupt existing groups or leave orphaned broken workspaces) — [source: `.specify/memory/constitution.md`] (confidence: high).

## Evidence Against the Idea

- **Multi-group orchestration complexity** — Enrolling a new device into M groups at once introduces partial-failure states (e.g., 2 of 3 groups succeed, 1 fails or cannot reach a peer) and requires either a live device-to-device pairing session or temporary activation of inactive groups to push `.household.json` updates — [source: `specs/018-multi-household-groups/spec.md:101`] (confidence: high).
- **Membership drift over time** — If "Add Device" only links currently joined groups, later creating or joining a new group on Device A will not automatically add Device B. Solving ongoing cross-device group-list sync would require a new personal CRDT/account layer that Spiti+ intentionally avoids today — [source: `apps/ios/Spiti/GroupRegistry.swift`, `.specify/memory/constitution.md`] (confidence: high).
- **Existing duplicates remain unless merged** — Adding device linking prevents future duplicates, but users who already joined twice from two devices will still see duplicate members until they either unlink one device or get a merge/reassign action — [source: `crates/notes-peer/src/group.rs:129-150`] (confidence: high).

## Gaps & Open Questions

- [NEEDS CLARIFICATION: Is one-time linking of all currently joined groups sufficient (re-link or join later groups individually), or is automatic ongoing sync of the user's group list across devices required?]
- [NEEDS CLARIFICATION: Should v1 include per-device removal (revoking a lost device) and/or merging an existing duplicate `GroupPerson` into another, or defer both to a follow-up?]
- [NEEDS CLARIFICATION: Should "Add Device" require both devices to be online together for a live pairing handshake (like Signal/WhatsApp), or must it also work asynchronously via a pasted link while the issuing device is offline?]
- [NEEDS CLARIFICATION: Can a device that already belongs to Group A use "Add Device" from a device that belongs to Groups A and B (skipping Group A or replacing its duplicate peer)?]

## Sources

- Repository files: `crates/notes-peer/src/group.rs`, `crates/notes-peer/src/group_mobile.rs`, `crates/notes-peer/src/ffi.rs`, `crates/notes-peer/src/history.rs`, `crates/notes-peer/src/presence.rs`, `crates/notes-peer/tests/unseen_metadata.rs`, `apps/backend/src/workspace_peer.rs`, `apps/household-agent/src/auth.ts`, `apps/ios/Spiti/GroupRegistry.swift`, `apps/ios/Spiti/HouseholdRoster.swift`, `apps/ios/Spiti/NotesInvite.swift`, `apps/ios/Spiti/UserProfile.swift`, `apps/ios/Spiti/SettingsView.swift`, `apps/ios/Spiti/SpitiApp.swift`, `apps/ios/Spiti/OnboardingView.swift`, `specs/018-multi-household-groups/spec.md`, `.specify/memory/constitution.md` (local repo, no external URLs fetched).
