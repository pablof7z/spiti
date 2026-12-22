# Implementation Plan: Nostr Identity and Zero-Unknown Authorship

## Architecture Overview
1. **`crates/notes-peer/src/nostr_identity.rs`**: Self-contained Nostr keypair & BIP-340 Schnorr signing/verification module using existing `secp256k1` (0.33), `bech32` (0.12), and `sha2` (0.11) crates already locked in `Cargo.lock`. Plain-text `nsec` persistence helper (`load_or_create_nsec`).
2. **`crates/notes-peer/src/group.rs`**: Extend `PEOPLE_ROOM` with `member_active[npub] -> bool`, `members[npub]` (with `is_agent: bool`), `peers[endpoint_id] -> npub`, and `loro_peers[loro_peer_id] -> npub` while keeping clean read support for legacy UUID rosters. Remove monotonic revocation tombstone checks in `People::validate_successor`.
3. **`crates/notes-peer/src/workspace.rs`, `workspace_ops.rs`, `folder.rs`, `search_index.rs`, `history.rs`, `checkpoint.rs`**:
   - In-place `Catalog::move_path` + remote-move pass in `FolderProjection` + APFS two-step case-only rename + `job.path == entry.path` guard.
   - `search_index::sync_catalog_in_tx` path-change re-indexing + `search_note.created_by` column (`SEARCH_INDEX_VERSION` bump).
   - `doc.get_map("note").insert("created_by", npub)` + `METADATA_BACKFILL_COMMIT_MESSAGE` + local-only `my_npub` fallback + per-agent `loro_peer_id` table in `CheckpointStore`.
4. **`crates/notes-peer/src/session.rs`, `group_mobile.rs`, `pairing.rs`, `ffi.rs`, `property_schema.rs`**:
   - Signed `JoinRequest.auth` envelope + 2-pass `PEOPLE_ROOM` sync before `CATALOG_ROOM`/`note/*`/`BLOB_ALPN`.
   - `NostrInviteInbox` (`{ npub, inbox_endpoint_id, relay, loopback }`) and `NostrLinkPayload` (`{ nsec, groups }`).
   - `parse_member_reference` accepting `npub1...` and legacy UUIDs.
5. **`crates/spiti-host` & `apps/backend`**:
   - Per-`(host_db, agent_npub)` `loro_peer_id` in `FolderWorkspace`/`write_tx.rs` + `AGENT_NSEC` proof on `ControlSocketServer`.
   - Explicit `moved_from` / `doc_id` bindings in `tree_edit.rs` / `write_tx.rs`.
   - `spiti ls --created-by <me|npub> --sort --limit` + `search-engine/main.swift` `String` member IDs.
6. **`apps/ios`, `apps/android`, `apps/household-agent`**:
   - Migrate member/author IDs from `UUID` to `String` (`npub`) across iOS, Android, and `household-agent`, unify `SpitiLocalStore.Keys.nostrNsec`, and run platform static guardrails.

## Verification Strategy
- Reuse warm Bazel output base via `tools/bazelw --output_base=... test //...` and `--config=fmt-check` (respecting M3 build-slot and disk constraints).
- Throwaway group E2E verification covering all 6 acceptance scenarios (fresh `nsec`, 2-device link, 1-way QR person invite, Agent A/B add/edit/remove/re-add, remote & local moves + disk forks, `spiti ls --created-by me --sort=-createdAt --limit 1`).
- Static guardrails: `check-ios-guardrails.py` and `check-android-guardrails.py`.
- Full `/interrogate` pass on the final diff.
