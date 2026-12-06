# Tasks · Peer workspace sync

**Design** [Spec](spec.md) · [Plan](plan.md) · [Research](research.md) · [Data model](data-model.md) · [Peer contract](contracts/peer-sync.md) · [Verification guide](quickstart.md)

## Phase 1 · Setup

- [X] T001 Set up the Rust workspace, locked dependencies and platform toolchain in `Cargo.toml`, `Cargo.lock`, `rust-toolchain.toml` and `crates/notes-peer/Cargo.toml`. Treat the current upstream codec as suitable for trusted local fixtures until T023. (FR-001)
- [X] T002 [P] Create the shared engine library and production Linux and iOS build jobs in `crates/notes-peer/src/lib.rs` and `.github/workflows/notes-peer.yml`. Package one generated UniFFI XCFramework for simulator and device. (FR-001)
- [X] T003 [P] Add direct and relayed integration fixtures using isolated workspaces, synthetic notes and signed test peers in `crates/notes-peer/tests/support/mod.rs`. Keep fixtures separate from deployed app data and endpoint keys. (FR-001, FR-006)

## Phase 2 · Foundation

- [ ] T004 Implement the Iroh ALPN binding over Tokio framing using the upstream Loro Protocol codec in `crates/notes-peer/src/transport.rs` and `crates/notes-peer/src/session.rs`. Implement bidirectional requester roles on one connection, room/version exchange, fragments, bounds, ACKs and reconnect. Implement `Workspace.approved relay address` from [Identity and enrollment](data-model.md#identity-and-enrollment). (FR-001, FR-002, FR-003)
- [X] T005 [P] Implement workspace provisioning and signed membership verification in `crates/notes-peer/src/membership.rs`. Implement `Workspace.UUID`, `Workspace.environment`, `Workspace.pinned Kind2 endpoint ID and authority public key`, `Peer.Iroh keypair and endpoint ID`, `Peer.stable household person ID`, and `Roster.Workspace ID`, `Roster.monotonic sequence`, `Roster.issued and expiry timestamps`, `Roster.people records and authorized endpoint entries` and `Roster.COSE signature` from [Identity and enrollment](data-model.md#identity-and-enrollment). Provide signed fixture admission for local tests and reject room access before serving content. (FR-005, FR-006, FR-009)
- [X] T006 [P] Implement the SQLite transaction layer in `crates/notes-peer/src/checkpoint.rs` for `Checkpoint.committed Loro snapshot`, `Checkpoint.optional pending causal bytes`, `Checkpoint.applied version` and `Checkpoint.per-room handoff coverage` from [Persistence](data-model.md#persistence-and-progress). Verify restore order and failure/restart boundaries in `crates/notes-peer/tests/checkpoint.rs`. (FR-003, FR-008)
- [X] T007 Prove one fresh peer can join and synchronize a synthetic Loro document across Iroh using upstream fixtures in `crates/notes-peer/tests/loro_binding.rs`. Link the same packaged Rust core into `apps/ios/project.yml` at the proposed iOS 17.5 floor and verify an iPhone and simulator artifact before expanding the integration. Regenerate the Xcode project with XcodeGen. (FR-001, FR-002, FR-005)

## Phase 3 · US1 · Sync with Kind2 at different times

**Independent test** — Phone A saves offline, later hands its edit to Kind2 and closes. Restart Kind2 and open phone B. The edit appears once.

- [X] T008 [US1] Implement the catalog and note room store in `crates/notes-peer/src/workspace.rs`. Implement `Workspace catalog.entries`, `Workspace catalog.tombstones`, `Note.immutable document UUID`, `Note.Loro text named content` and `Note.current Markdown` from [Workspace documents](data-model.md#workspace-documents). A discovered note becomes available after its contents are saved. (FR-002, FR-003)
- [X] T009 [US1] Implement Kind2's Rust executable, fresh service configuration and durable file handoff in `apps/backend/Cargo.toml`, `apps/backend/src/main.rs` and `apps/backend/src/markdown.rs`. Implement `Kind2 file projection.work queue`, `Kind2 file projection.target path and expected prior checkpoint or fingerprint` and `Kind2 file projection.last applied Markdown revision` from [Persistence](data-model.md#persistence-and-progress). Confirm batches only after integrated state and required file writes are durable. Log outcomes and timings without private fields. (FR-002, FR-003, FR-004, FR-006, FR-007)
- [X] T010 [US1] Expose workspace operations, save outcomes and peer progress in `crates/notes-peer/src/ffi.rs` and integrate the iOS workspace facade in `apps/ios/HouseholdNotes/WorkspaceStore.swift`. Implement `Sync progress.saved locally`, `Sync progress.pending Kind2 handoff` and `Sync progress.confirmed Kind2 coverage of a document version` from [Persistence](data-model.md#persistence-and-progress). (FR-003, FR-008)
- [X] T011 [US1] Run interrupted acknowledgment, offline relaunch, causal recovery and non-overlapping handoff through Kind2 restart in `apps/backend/tests/peer_handoff.rs` and `apps/ios/HouseholdNotesTests/WorkspaceStoreTests.swift`. Repeat with the sender roles reversed. (SC-001, SC-002)

## Phase 4 · US2 · Sync directly when Kind2 is unreachable

**Independent test** — Two preapproved phones with valid roster access sync with Kind2 stopped, then hand the merged changes to Kind2 when it returns.

- [X] T012 [US2] Connect phones as both requester and receiver, rejoin reachable approved peers, and drive lifecycle recovery from `crates/notes-peer/src/session.rs` and `apps/ios/HouseholdNotes/HouseholdNotesApp.swift`. Keep peer-to-peer delivery distinct from confirmed Kind2 handoff. (FR-001, FR-002, FR-008)
- [X] T013 [US2] Implement ephemeral presence in `crates/notes-peer/src/presence.rs` and feed existing editor indicators in `apps/ios/HouseholdNotes/WorkspaceViews.swift`. Implement `Presence.document UUID`, `Presence.authenticated endpoint`, `Presence.session`, `Presence.display name`, `Presence.editing position/activity` and `Presence.expiry` from [Workspace documents](data-model.md#workspace-documents). (FR-002, FR-008, FR-010)
- [X] T014 [US2] Run local direct and relay-only peer scenarios with Kind2 offline, join recovery, and a delayed Kind2 confirmation in `crates/notes-peer/src/mobile/tests.rs`. Record physical-network switch and background/resume results in T025. (SC-001, SC-003)

## Phase 5 · US3 · Work in the same Markdown folder

**Independent test** — Edit the same Markdown file from Kind2 and an iPhone, then create a linked child and confirm the files, links and edits on both.

- [ ] T015 [US3] Implement workspace path validation, stable path allocation, tombstones, directory landing selection and Option A companion paths in `crates/notes-peer/src/workspace_path.rs` and `crates/notes-peer/src/workspace.rs`. Implement `Path claim.catalog UUID and portable path`, `Path claim.comparison key for normalization and case folding`, `Tombstone.document UUID`, `Tombstone.delete operation and recoverable content history` and `Directory landing.canonical README.md` from [Workspace documents](data-model.md#workspace-documents). (FR-002, FR-004, FR-010)
- [X] T016 [US3] Integrate external Markdown create, edit, remove and move plus projection recovery in `apps/backend/src/markdown.rs`. Enforce root-contained writes, preserve displaced external work and prevent deleted IDs from reappearing at a recreated path. (FR-003, FR-004)
- [X] T017 [US3] Integrate directory landing, unlinked files, linked sub-notes and checklist behavior with the new store in `apps/ios/HouseholdNotes/WorkspaceViews.swift` and `apps/ios/HouseholdNotes/BlockNoteEditor.swift`. Preserve existing layout, navigation and editor actions when applying remote changes. (FR-004, FR-010)
- [ ] T018 [US3] Exercise safe paths, file conflicts, delete-versus-edit, crash recovery and the editor's Option A workflows in `apps/backend/tests/workspace_files.rs` and `apps/ios/HouseholdNotesUIReviewTests/BlockWorkspaceWorkflowTests.swift`. (SC-002, SC-004)

## Phase 6 · US4 · Control membership

**Independent test** — Enroll a fresh device from an invite, resolve people offline and verify denial for a reused invite or revoked identity.

- [X] T019 [US4] Implement authority signing, initial and fresh enrollment, revocation and idempotent invite redemption in `crates/notes-peer/src/membership.rs` and `apps/backend/src/operator.rs`. Implement `Invite.workspace ID and Kind2 address`, `Invite.high-entropy invite ID`, `Invite.inviter`, `Invite.proposed person or display name`, `Invite.validity interval` and `Invite.COSE signature` from [Identity and enrollment](data-model.md#identity-and-enrollment). (FR-005, FR-006, FR-007)
- [X] T020 [P] [US4] Read and validate Kind2's root `.household.json` in `apps/backend/src/people.rs`. Implement `People file.root .household.json`, `People file.stable person IDs`, `People file.display names` and `People file.optional details` from [Identity and enrollment](data-model.md#identity-and-enrollment). Publish validated people metadata through the Kind2 signing authority and exclude the file from ordinary notes. (FR-004, FR-005, FR-009)
- [X] T021 [US4] Switch the existing share sheet, invite URL, QR onboarding and offline roster lookup to the peer engine in `apps/ios/HouseholdNotes/InviteViews.swift`, `apps/ios/HouseholdNotes/NotesInvite.swift` and `apps/ios/HouseholdNotes/HouseholdNotesApp.swift`. Implement `Peer.device-local display name` from [Identity and enrollment](data-model.md#identity-and-enrollment). (FR-005, FR-007, FR-009)
- [ ] T022 [US4] Verify denied cross-environment and revoked peers, invite reuse, admission refresh, and mention/property resolution after offline relaunch in `crates/notes-peer/tests/membership.rs` and `apps/ios/HouseholdNotesUIReviewTests/BlockWorkspaceWorkflowTests.swift`. (SC-004)

## Phase 7 · Unblock network, Mac folder peer & live launch

- [X] T023 Add deterministic bounded pre-decode frame validation (checking `room_id <= 128` and `DocUpdate` element `count <= remaining_bytes`) in `crates/notes-peer/src/transport.rs` right before calling `loro_protocol::decode()`, verify adversarial OOM payloads are cleanly rejected in `crates/notes-peer/tests/loro_binding.rs`, and remove the localhost-only `require_bounded_decoder()` gate. (FR-001, FR-006)
- [X] T024 Wire Iroh's default public relays (`presets::N0` / `RelayMode::Default`) via `PeerNetwork::Public` (`WorkspaceIdentity.relay: Option<RelayUrl>` defaulting to `None`), keeping `PeerNetwork::Loopback` and optional custom `RelayUrl` for isolated tests. Verify direct + public-relay dialing in `crates/notes-peer/src/transport.rs`, `crates/notes-peer/src/provisioning.rs`, and `crates/notes-peer/src/mobile.rs`. (FR-001, FR-006)
- [X] T025 Add desktop/Mac Markdown folder-peer mode (`notes-kind2 join <state> <invite>` and `notes-kind2 sync <state> <markdown-dir>`) in `apps/backend/src/main.rs` reusing `Kind2Workspace` + `MarkdownRoot` so macOS (`~/Sync/household`) joins via invite, syncs bidirectionally with Kind2 and sibling peers over Iroh, projects `.md` files atomically, and reconciles Obsidian edits back into Loro. Add end-to-end integration tests in `apps/backend/tests/peer_service.rs`. (FR-001, FR-002, FR-004)
- [X] T026 Complete remaining verification items (`T004`, `T015`, `T018`, `T022`) and verify zero legacy HTTP/WS sync paths remain active in `apps/backend/deploy/notes-staging.f7z.io.caddy` (keeping only static invite handoff). Rebuild the UniFFI `NotesPeer` XCFramework via `apps/ios/scripts/build-notes-peer.sh` and run `cargo test --locked --workspace` + iOS unit & UI review tests. (FR-001, FR-007, SC-001, SC-002, SC-004)
- [X] T027 Ship end-to-end across all three peers: cross-build/deploy `notes-kind2` to Kind2 Linux with fresh staging state & systemd unit (retiring legacy Node sync), install the new `Staging` iOS build on Pablo's iPhone, enroll and start the Mac folder peer syncing `~/Sync/household` (with optional LaunchAgent), and verify live Markdown round-trip across **Mac (`~/Sync/household`) ↔ Kind2 ↔ iPhone**. Record outcomes in `specs/007-peer-workspace-sync/quickstart.md`. (FR-006, FR-007, SC-001, SC-002, SC-003, SC-004)

## Dependencies and implementation strategy

- T001 precedes T002 and T003. T004, T005 and T006 can proceed independently on the shared crate interfaces. T007 proves the binding and native build before user-story integration.
- US1 is the first local milestone. US2 and US3 build on the shared store and Kind2 persistence. The membership foundation is required before any user story exercises room admission. US4 completes the user-facing fresh enrollment and local roster workflow.
- T023 gates network intake. T024 removes old paths in the staged cutover build. T025 and T026 verify that exact build and its fresh workspace launch.

US1 can verify backend durable handoff and iOS offline state independently after T008. US2 can develop presence alongside connection recovery. US3 can develop editor workflow verification while the filesystem integration proceeds. US4 can implement people-file validation independently of invite issuance. Ship all four stories together as one transport and fresh workspace.

## Local verification

Two iPhone 17 Pro simulators on iOS 26.5 enrolled through the native paste flow into a fresh Kind2 workspace. The first wrote a note in light appearance at standard text size. The second received it after Kind2 restarted, in dark appearance at the largest accessibility text size. The Swift app manages its workspace and invites through the Rust engine.

The Rust suite covers direct and isolated relay-only sync with Kind2 offline, ephemeral presence and delayed Kind2 confirmation, Markdown writes and interrupted acknowledgements, editor races with file projection, causal recovery, roster updates from the people file, and denied or reused invites. The app preserves offline notes and the cached roster after relaunch.

The cutover source contains one sync transport. The static invite handoff remains. Network staging and physical-device verification remain gated by T023 and the approved relay. The service and app restrict the current codec to trusted local fixtures.
