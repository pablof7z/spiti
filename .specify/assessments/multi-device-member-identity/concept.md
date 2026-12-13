# Concept: Multi-Device Member Identity and Device Linking

- **Slug**: multi-device-member-identity
- **Created**: 2026-12-13
- **Recommended option**: Option A — Live Device Pairing over Direct Peer Channel

## Options

### Option A — Live Device Pairing over Direct Peer Channel
- **Sketch**: From Settings, the user taps **Add a Device**, which opens a short-lived pairing screen showing a compact QR code and copyable pairing link while this device waits. On the new device (from Onboarding or Settings), the user scans the QR code or pastes the link. The two devices connect directly over the existing peer transport, exchange a device label (such as "Pablo's Mac"), and the primary device attaches a new device credential to the user's existing member identity in every joined group, then hands over all group enrollments plus the user's display name and avatar in one shot. In Group Settings > Members, tapping a member shows their linked devices by human-readable label rather than duplicating the person row.
- **Appetite**: medium (1–2 weeks)
- **Trade-offs**:
  - Wins: Fixed, compact QR code that works identically whether the user belongs to 1 group or 15 groups. Solves the inactive-group problem cleanly because the primary device delivers each group's updated roster directly during pairing without needing an always-on server peer. Also transfers profile name and avatar automatically. Reuses the existing person-versus-device separation already built into group membership.
  - Sacrifices: Both devices must be open at the same time during the ~10-second pairing flow (cannot issue a link, close the phone, and redeem it hours later on another device). Does not automatically sync *future* groups created after pairing unless the user links again or joins individually.
- **Rabbit holes**:
  - Partial failure handling if the connection drops mid-transfer across multiple groups (must be atomic or resumable without leaving half-enrolled workspaces).
  - Propagating the new device entry in *inactive* groups to other group peers (such as Kind2) so the new device can sync those inactive groups later even if the primary device is offline.
  - Handling a secondary device that is *already* in one of the groups (either as the same person or as an old duplicate member).

### Option B — Static Multi-Group Bundle Link (Async Invite)
- **Sketch**: Keep the existing static-link invite model. From Settings, **Add a Device** generates new device credentials attached to the user's existing identity in every joined group, briefly syncs each inactive group's roster update out to reachable peers, and packs all per-group invites into a single shareable link (or a sequence of invites when the group count exceeds QR capacity). The new device pastes or scans the link whenever convenient and enrolls into each group sequentially.
- **Appetite**: small-to-medium (1 week for 1–3 groups, grows with chunking/sync orchestration)
- **Trade-offs**:
  - Wins: Works asynchronously (the user can send the link to themselves and open it later while the issuing device is closed) and stays close to the existing single-group invite code path.
  - Sacrifices: Hits QR density and 2048-byte link limits around 3–4 groups. Fails for any inactive group that has no always-on peer (such as Kind2) online to receive the roster change before the issuing device closes. Leaves sensitive long-lived private keys for *all* groups sitting in clipboard/chat history if shared as a link.
- **Rabbit holes**:
  - QR payload overflow and fallback UX when a user belongs to 4+ groups.
  - Waiting for inactive groups to wake up and flush roster updates to remote peers before the link is safe to use offline.

### Option C — Personal Sync Group (Automatic Ongoing Device Sync)
- **Sketch**: Introduce a private personal "my devices" group that pairs all of a user's devices into an ongoing synced account state. Pairing a new device joins it to this personal group, which continuously replicates the user's list of joined households, profile, and per-group device credentials. Creating or joining a new household on one device automatically enrolls the user's other linked devices.
- **Appetite**: large (3–6 weeks)
- **Trade-offs**:
  - Wins: Eliminates membership drift over time; adding a new household on iPhone automatically brings it to iPad and Mac without re-linking.
  - Sacrifices: Introduces a second, always-on background sync layer that conflicts with the single-active-sync design of multi-household groups, expands the security blast radius (one compromised personal device could enroll into future groups silently), and adds substantial conflict/revocation complexity for a small household app.
- **Rabbit holes**:
  - Background sync orchestration alongside active household sync (battery, lifecycle, iOS background limits).
  - Revoking a lost device across both the personal group and every household group cleanly.

## Recommendation

Recommend **Option A — Live Device Pairing over Direct Peer Channel**.

It directly satisfies every goal in `problem.md` without fighting Spiti+'s peer-owned architecture or QR size limits:
1. It builds directly on the existing `GroupPerson` (identity) vs `GroupPeer` (device) split already present in `.household.json`, adding only human-readable device labels and a person-bound peer issuance path.
2. It scales cleanly to any number of joined groups with one compact QR code and avoids leaking a bundle of static private keys into messaging apps or clipboards.
3. It solves inactive-group enrollment cleanly because the primary device is already online and hands off each group's updated membership state directly to the new device.
4. Its appetite (`medium`) stays bounded, whereas Option C (`large`) adds a permanent meta-sync layer before proving that one-time linking is insufficient.

## Out of Scope (for the recommended option)

- Automatic ongoing synchronization of *future* groups created or joined after pairing (can be layered later if real usage demands it).
- Central account servers or cloud key escrow.
- Role-based member permissions (any member can still only add devices to their own identity, or invite new members).
- Automatic deduplication of historical separate `GroupPerson` entries without user action (optional manual "merge duplicate member" or "remove device" can be scoped explicitly during specification).

## Assumptions to Validate

- Users linking their own devices (iPhone to Mac/iPad) almost always have both devices awake together for 10–30 seconds, so requiring a live pairing session is acceptable.
- Once Device B receives each group's updated `.household.json` from Device A during pairing, Device B (or Device A on next sync) can propagate that roster update to other peers (like Kind2) without blocking Device B from opening the group locally.
- Group Settings > Members displaying a member's linked devices (with human-readable labels like "iPhone", "MacBook Pro") is sufficient to make the identity-vs-device distinction clear without exposing raw Endpoint IDs by default.
- Two devices sharing one `GroupPerson` should suppress self-presence indicators when viewing the same note simultaneously (confirm during specification).
