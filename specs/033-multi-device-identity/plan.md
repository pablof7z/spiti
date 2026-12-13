# Implementation Plan: Multi-Device Member Identity and Device Linking

**Branch**: `033-multi-device-identity` *(to be created in an isolated worktree after Spec 032 lands, or Rust core in parallel)* | **Date**: 2026-12-13 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/033-multi-device-identity/spec.md`

## Summary

Enable a household member to use Spiti+ across multiple personal devices under one member identity, link all joined groups in a single live pairing flow from **Settings > Devices**, revoke any other device across all joined groups with swipe/context-menu removal, and enforce strictly per-person presence and cursors everywhere outside Settings.

- **Identity vs Device in `crates/notes-peer`**: Build on the existing `GroupPerson` (identity UUID) vs `GroupPeer` (Iroh `EndpointId`) split in `PEOPLE_ROOM` (`.household.json`). Extend `GroupPeer` backward-compatibly with optional `device_id: Option<Uuid>`, `device_name: Option<String>`, and `device_class: Option<String>`, stamped automatically on create/enroll/sync via a persistent per-install `DeviceIdentityStore`.
- **CRDT-safe per-device revocation**: Mirror Spec 032's monotonic `REVOKED_PEOPLE` map with a monotonic `REVOKED_PEERS` map in `PEOPLE_ROOM`. Keep `GroupPeer` rows in `PEERS` (never delete them) while gating authorization, routing, sync, and active roster/device views on `is_active_peer(endpoint)` (`!revoked_peers.contains(endpoint) && !revoked_people.contains(person)`). This guarantees concurrent offline edits cannot resurrect a removed device AND preserves `loro_peer_id -> GroupPerson` historical edit attribution forever.
- **Live multi-group device pairing over Iroh**: Add a dedicated short-lived pairing ALPN (`household/notes/pair/1`) on an ephemeral Iroh endpoint. The QR/link carries only `{ endpoint, token (32B), loopback }` (~120 bytes base64url, fixed size for any number of groups). Upon authenticated connection, the primary device commits a new labeled `GroupPeer` bound to its existing `GroupPerson.id` in every non-revoked joined group (skipping groups the target already belongs to) and streams the per-group bootstrap bundle (new `SecretKey`, `PEOPLE_ROOM` snapshot, contacts, active flag) plus profile name and avatar. The receiving device stages all workspaces atomically before committing `GroupRegistry`.
- **Apple-style Settings > Devices & per-person presence**: Plug `case devices` (`settings-devices-row`) directly into Spec 032's `SettingsDestination` enum, reuse Spec 032's `DirectQRScannerSheet` plus `spiti://pair#<token>` deep links, keep Group Settings > Members strictly 1 row per active person, and collapse live presence/cursors in `WorkspaceSyncCoordinator` / `LiveCollaboration` to 1 entry per remote `GroupPerson` while hiding all endpoints belonging to `currentMemberID`.

## Technical Context

**Language/Version**: Rust (stable, `crates/notes-peer`, `apps/backend`), Swift 5.0 (iOS 26.0+ / Mac Catalyst, `apps/ios/project.yml`)
**Primary Dependencies**: `iroh`, `loro`, `loro-protocol`, `uniffi`, `tokio`, `serde`, `uuid` (Rust); SwiftUI, VisionKit / AVFoundation (reusing Spec 032 `DirectQRScannerSheet`), `NotesPeer` XCFramework (`apps/ios/scripts/build-notes-peer.sh`)
**Storage**: Per-group SQLite `CheckpointStore` + Loro `PEOPLE_ROOM` (`.household.json`), Application Support `device-identity.json` (new, per-install persistent `device_id`), `groups.json` (`GroupRegistry`), `profile.json` + `profile-avatar.jpg` (`UserProfileStore`)
**Testing**: `cargo test -p notes-peer`, `cargo test -p notes-kind2`, `XCTest` (`SpitiTests/MultiDeviceIdentityTests.swift`), `SpitiUIReviewTests`, `python3 apps/ios/scripts/check-ios-guardrails.py`
**Target Platform**: iOS 26.0+ (iPhone, iPad) and Mac Catalyst (macOS 14.5+ / arm64); Rust backend/folder peer (`notes-kind2`)
**Project Type**: Mobile + Mac Catalyst desktop app with shared Rust peer-sync library
**Performance Goals**: End-to-end multi-group pairing under 30s (typical <5s on LAN/relay for 3–10 groups); `Settings > Devices` aggregation under 50ms across 10 joined groups; zero UI blocking during pairing or revocation
**Constraints**: Offline-capable CRDT-safe convergence; fixed-size compact QR (~120 bytes) regardless of group count; atomic workspace staging on pairing failure; passes all checks in `check-ios-guardrails.py`; integrates cleanly with Spec 032 (`SettingsDestination`, `DirectQRScannerSheet`, `REVOKED_PEOPLE`) and Spec 031 (device-local personal appearance overrides)
**Scale/Scope**: 1–20 joined groups per user, 1–10 personal devices per user, 2–20 members per group

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Principle | Status | How Met |
| --- | --- | --- |
| I. Household Control | PASS | Only active members can link devices to their own `GroupPerson.id` (never another member's identity). Removing a device requires explicit confirmation and revokes sync access across every joined group via monotonic `REVOKED_PEERS`. |
| II. Privacy by Default | PASS | Pairing QR/link holds only an ephemeral one-time rendezvous token, never long-lived group private keys. No pairing tokens, secret keys, or note bodies are logged. No external account server is introduced. |
| III. Clear App Ownership | PASS | `crates/notes-peer` owns `PEOPLE_ROOM` schema, `REVOKED_PEERS`, pairing protocol (`pairing.rs`), and person-bound peer issuance. `apps/ios/Spiti` owns `DeviceIdentityStore`, multi-group staging orchestration, `Settings > Devices` UI, and per-person presence filtering. |
| IV. Reliable and Reversible Changes | PASS | `REVOKED_PEERS` is monotonic and idempotent across concurrent offline edits while preserving `GroupPeer` rows for historical edit attribution. Pairing stages all new workspaces before committing `GroupRegistry`, cleaning up all staged directories on error. |
| V. Verification on Real Workflows | PASS | Covered by Rust integration tests (loopback multi-group pairing, partial failure, concurrent CRDT revocation, history preservation), backend `verify_enrolled_peer` tests, Swift unit tests (device aggregation, per-person presence deduplication), `check-ios-guardrails.py`, and UI review on iPhone + Mac Catalyst. |

## Project Structure

### Documentation (this feature)

```text
specs/033-multi-device-identity/
├── spec.md                              # Feature specification (aligned with 031 & 032)
├── plan.md                              # This file
├── research.md                          # Phase 0 technical decisions
├── data-model.md                        # Phase 1 entities, schemas & state transitions
├── quickstart.md                        # Phase 1 verification guide
└── contracts/
    └── device-linking-contract.md       # Pairing wire protocol, UniFFI & Settings UI contracts
```

### Source Code (repository root)

```text
crates/notes-peer/
├── src/
│   ├── transport.rs           # Add PAIRING_ALPN = b"household/notes/pair/1" and bind helper
│   ├── group.rs               # Extend GroupPeer with device_id/device_name/device_class; add REVOKED_PEERS LoroMap + is_active_peer(); add register_device_metadata(), issue_peer_for_person(), revoke_device_peers()
│   ├── pairing.rs             # NEW: Ephemeral Iroh pairing server & client, PairingInvite token codec, PairRequest/PairResponse wire messages
│   ├── group_mobile.rs        # Wire is_active_peer() into routes()/accept_join(); add register_device_metadata(), enroll_paired_group(), remove_device()
│   ├── ffi.rs                 # Export PeerDevice, DevicePairingSession, pair_with_device(), inspect_pairing_link(), LocalNotes::set_device_metadata(), LocalNotes::remove_device(), LocalNotes::linked_devices()
│   └── lib.rs                 # Expose pairing module
└── tests/
    └── multi_device.rs        # NEW: End-to-end loopback multi-group pairing, revocation CRDT convergence, history preservation, already-joined skip, interrupted transfer

apps/backend/
└── src/
    └── workspace_peer.rs      # Update verify_enrolled_peer() to check roster.is_active_peer(&parsed)

apps/ios/
├── scripts/build-notes-peer.sh # Rebuild NotesPeer XCFramework
├── project.yml                # Register new Swift source files (DeviceIdentity.swift, DevicePairingCoordinator.swift, DevicesSettingsView.swift)
├── Spiti/
│   ├── DeviceIdentity.swift           # NEW: Persistent per-install device_id (UUID), default device_name, device_class in Application Support
│   ├── DevicePairingCoordinator.swift # NEW: Multi-group pairing host/client orchestration, atomic workspace staging, cross-group device aggregation & removal
│   ├── DevicesSettingsView.swift      # NEW: Settings > Devices pane + Add a Device live QR/link sheet (minimal Apple style, swipe/context-menu Remove)
│   ├── NotesInvite.swift              # Extend URL/QR parser to distinguish spiti://invite#peer. vs spiti://pair#pair. (and https://notes.f7z.io/pair#pair.)
│   ├── HouseholdRoster.swift          # Add LinkedDevice model & per-person presence deduplication helper
│   ├── LiveCollaboration.swift        # Filter self-member presence & deduplicate remote presence by person_id
│   ├── WorkspaceSyncCoordinator.swift # Stamp local device metadata on startup; deduplicate published collaborators by person_id
│   ├── SettingsView.swift             # Plug SettingsDestination.devices (settings-devices-row) into Spec 032's SettingsView
│   ├── OnboardingView.swift           # Route scanned/pasted pairing links into DevicePairingCoordinator seamlessly
│   └── SpitiApp.swift                 # Wire DeviceIdentityStore, DevicePairingCoordinator, deep-link spiti://pair handling, and multi-group refresh
└── SpitiTests/
    └── MultiDeviceIdentityTests.swift # NEW: DeviceIdentity persistence, cross-group device aggregation, per-person presence deduplication, pairing URL parsing
```

**Structure Decision**: Keep all cryptography, `PEOPLE_ROOM` CRDT state, and the Iroh pairing wire protocol in `crates/notes-peer` (new `pairing.rs` module alongside `group.rs`). Keep Swift UI and multi-workspace filesystem staging cleanly modularized in three focused files (`DeviceIdentity.swift`, `DevicePairingCoordinator.swift`, `DevicesSettingsView.swift`) that plug into Spec 032's `SettingsDestination` and `DirectQRScannerSheet` with minimal diff to existing files.

## Post-Design Constitution Re-Check

All five principles remain **PASS** after Phase 1 design. Keeping `GroupPeer` rows intact under `REVOKED_PEERS` (instead of deleting them) strengthens Principle IV by preserving historical author attribution across revocations and preventing CRDT resurrection races.

## Complexity Tracking

*No violations to justify.*
