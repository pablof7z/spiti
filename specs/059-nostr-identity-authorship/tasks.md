# Tasks: Nostr Identity and Zero-Unknown Authorship

## Phase 1: Core Nostr Identity & `PEOPLE_ROOM` (`crates/notes-peer`)
- [X] **T001** Add `bech32`, `secp256k1`, `sha2` deps to `crates/notes-peer/Cargo.toml` and implement `crates/notes-peer/src/nostr_identity.rs` (plain-text `nsec` generate/load/save, `npub` encode/decode, BIP-340 Schnorr sign/verify, `is_valid_npub`).
- [X] **T002** Update `crates/notes-peer/src/group.rs`: `PEOPLE_ROOM` plain LWW `member_active[npub]`, `members[npub]` (`is_agent`), `peers[endpoint_id] -> npub`, `loro_peers[loro_peer_id] -> npub`, drop monotonic revocation tombstone checks in `validate_successor`, add `add_member_npub`/`remove_member_npub`/`register_endpoint_for_npub`/`register_loro_peer_for_npub`.
- [X] **T003** Update `crates/notes-peer/src/history.rs` & `workspace.rs`: stamp `created_by` on `doc.get_map("note")`, add `METADATA_BACKFILL_COMMIT_MESSAGE`, `content_oplog_vv`, resolve local-only workspaces via `my_npub`, and update `remote_version_token_with_npub` for `npub` + per-agent `loro_peer_id`s.

## Phase 2: In-Place Moves, `FolderProjection` & `search_index` (`crates/notes-peer`)
- [X] **T004** Implement `Catalog::move_path` in `workspace.rs` (removing `"catalog changed an existing path"` from `validate_successor`) and update move/conflict writers (`workspace_ops.rs`, `ffi.rs`, `folder.rs`) to move UUIDs in place.
- [X] **T005** Implement two-phase remote-move reconciliation pass in `FolderProjection` (`folder.rs`) before `reconcile_note_batch` (APFS case-only rename, A<->B swaps, merge external edits before unlink, `job.path == entry.path` deletion guard, `created_by` on external file create) and register `fork_at` in case-only external rename.
- [X] **T006** Update `search_index.rs` (`sync_catalog_in_tx` re-indexing active moved rooms while preserving plugin-owned `search_property` rows, add `created_by` column to `search_note` + bump `SEARCH_INDEX_VERSION`).

## Phase 3: Handshake, 2-Pass Sync, QR Inbox & Link Payload (`crates/notes-peer`)
- [X] **T007** Implement signed `JoinRequest.auth` envelope + 2-pass `PEOPLE_ROOM` sync before `CATALOG_ROOM`/`note/*`/`BLOB_ALPN` in `group_mobile.rs`, plus pushing `PEOPLE_ROOM` before dirty `note/*` after mid-session forks.
- [X] **T008** Implement `NostrInviteInbox` (`{ npub, inbox_endpoint_id, relay, loopback }`) and `NostrLinkPayload` (`{ nsec, groups }`) in `pairing.rs` & `ffi.rs`.
- [X] **T009** Update `property_schema.rs` (`parse_member_reference` accepting `npub1...` + UUID) and `ffi.rs` (Nostr FFI exports, safe `backfill_created_by` preserving resolvable historical creators).

## Phase 4: Agent Attribution, `spiti mv`, `spiti ls` & Host (`crates/spiti-host`, `apps/backend`)
- [X] **T010** Add per-`(host_db, agent_npub)` random `u64` `loro_peer_id` allocation in `CheckpointStore` / `write_tx.rs`, `AGENT_NSEC` proof + `member_active` verification on `ControlSocketServer`, cross-actor commit merge disable, and `is_agent` support in `hooks.rs` / `watch.rs`.
- [X] **T011** Add explicit `moved_pairs` in-place move bindings on `commit_staged_writes` in `tree_edit.rs` (`spiti mv` & `spiti apply` `move_to`) & `write_tx.rs`, preserving UUID, `created_by`, and `updated_by` on pure moves.
- [X] **T012** Add `spiti ls --created-by <me|npub> --sort --limit` (`spiti_cli.rs`, `spiti.rs`, `control_socket.rs`, `workspace_peer.rs`), accept `npub` in `SearchArgs.as_member` / `config.rs` `hook.as_member`.

## Phase 5: Client `npub` Migration (`apps/ios`, `apps/android`, `apps/household-agent`)
- [ ] **T013** Follow-up UI slice: migrate iOS `HouseholdMember.id` (`UUID -> String`) + `apps/backend/search-engine/main.swift` + regenerate UniFFI Swift bindings + wire QR Invite / Device Link UI screens.
- [X] **T014** Update Android `NoteDocument.kt` (`normalizeUuidOrNull` & `MENTION_PATTERN` accepting `npub1...` alongside UUIDs) and verify `apps/household-agent` already uses `string` member IDs; pass `check-android-guardrails.py`.

## Phase 6: Verification, Interrogate, Throwaway Group E2E & TTS29
- [X] **T015** Run host Rust tests + fmt-check via `tools/bazelw`, run throwaway group live E2E test covering all 6 acceptance scenarios, and run `/interrogate` on the implementation diff (fixing all 9 verified findings).
- [X] **T016** Commit, merge verified branch to `master`, push, remove worktree via `tools/worktree-rm`, update Spiti+ focal note, and publish `/tts29`.
