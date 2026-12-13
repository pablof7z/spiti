# Decision: Multi-Device Member Identity and Device Linking

- **Slug**: multi-device-member-identity
- **Decided**: 2026-12-13
- **Verdict**: go
- **Artifacts reviewed**: intake.md | research.md | problem.md | concept.md

## Scorecard

| Criterion | Rating | Justification |
|-----------|--------|---------------|
| Problem validity | strong | Direct project-owner ask backed by existing multi-device test expectations (`unseen_metadata.rs`) and shipped multi-household support (`018`). |
| Evidence strength | strong | Every constraint and prior-art claim is verified directly against current Rust (`notes-peer`) and Swift (`Spiti`) source files. |
| Value vs. inaction | strong | Eliminates N×M onboarding friction and permanent duplicate-member clutter in rosters, `@mentions`, edit history, and unseen badges. |
| Feasibility / appetite | strong | `.household.json` already separates `GroupPerson` (identity) from `GroupPeer` (device); Option A builds on existing Iroh transport within a `medium` appetite. |
| Strategic fit | strong | Preserves peer-owned, offline-capable architecture with no central account server and avoids leaking static multi-group secret keys into chat or clipboards. |
| Risk posture | adequate | Key risks (partial multi-group failure, inactive-group roster propagation to remote peers like Kind2, already-duplicated members) are understood and bounded, with clear decisions to confirm in specification. |

## Verdict & Rationale

**Go.** The codebase already has the hardest data-model foundation in place (`GroupPerson` vs `GroupPeer` in `.household.json`, multi-endpoint `PeerPerson`, person-level edit attribution, and same-member unseen-change suppression). The remaining work is exposing person-bound device credentials with human-readable device labels, orchestrating a live direct-peer pairing flow from Settings across all joined groups (Option A), and surfacing linked devices cleanly under Group Settings > Members.

## If go — Handoff to `$speckit-specify`

- **Problem**: A household member using Spiti+ on multiple devices currently has to join every group separately on each device, creating duplicate member entries that clutter rosters, mentions, edit history, and unseen-change indicators.
- **Chosen approach**: **Option A — Live Device Pairing over Direct Peer Channel**. Settings adds an **Add a Device** flow that opens a short-lived Iroh pairing listener with a compact fixed-size QR code and link. Scanning/pasting on the new device connects directly to the primary device, attaches a labeled `GroupPeer` to the user's existing `GroupPerson` in every joined group, transfers all group enrollments plus profile name/avatar atomically, and surfaces per-member linked devices in Group Settings > Members.
- **In scope / out of scope**:
  - In scope: Person-bound `GroupPeer` issuance, optional backward-compatible device label/class metadata on `GroupPeer`, live multi-group pairing from Settings (and receiving from Onboarding or Settings), inactive-group roster handoff during pairing (plus best-effort push or next-sync propagation to remote peers), Group Settings > Members showing linked devices per member, and self-presence filtering across same-person devices.
  - Out of scope: Automatic ongoing sync of *future* groups created after pairing, central account servers, and role-based admin permissions.
- **Success metrics**: 1 pairing flow links all M joined groups (down from M separate invite flows); 1 member entry per person across all groups with unified edit attribution and unseen-change suppression; zero corruption on canceled or partial pairing; human-readable device labels in Group Settings.
- **Carried-forward open questions (resolved by project owner on 2026-12-13)**:
  1. **Device management in v1 (Resolved)**: Users manage their own linked devices in top-level **Settings > Devices** (not buried per group). Every device carries a stable per-install `device_id` and human-readable label recorded on its `GroupPeer` entries across groups. Swiping to delete a device in **Settings > Devices** removes every `GroupPeer` with that `device_id` belonging to the user across all joined groups. Outside Settings, the app shows only member identities (1 row per person in Group Settings > Members, mentions, and history).
  2. **Future group drift (Resolved — KISS)**: One-time linking of all currently joined groups via Option A is sufficient for v1; no personal sync meta-group.
  3. **Same-person live presence (Resolved)**: Presence and live cursors are strictly per person, not per device. A user never sees their own other device on the same note, and remote collaborators with multiple devices open are deduplicated to one person.
  4. **Already-joined group on target device**: When Device B is already in Group A and pairs with Device A (which has Groups A and B), skip or relink Group A cleanly without duplicating the workspace (finalize exact edge-case behavior in `$speckit-specify`).
