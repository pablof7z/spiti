# Research: Local Unseen File Change Indicators

**Feature**: `028-unseen-file-change-indicators`  
**Date**: 2026-12-12 (updated post-interrogation + branch/master review)

## Decision 1: How to detect "changed by someone else" cheaply and accurately

- **Decision**: Compute deterministic `remote_version: String` and `content_hash: String` (Blake3 hex of Markdown) per note inside `crates/notes-peer` from `LoroDoc::oplog_vv()`, `store.author()`, `local_fork_authors`, and `People::author_for_peer_id(peer_id)`, and expose `(note_id, remote_version, content_hash)` on `PeerNote`.
- **Rationale**:
  - `doc.oplog_vv()` is already in memory on every `LoroDoc` and maps `loro_peer_id: u64 -> counter: i32` in O(peers), avoiding `note_changes(path)` checkouts and wall-clock `updated_at_ms` skew.
  - Filtering out `store.author()`, `local_fork_authors`, and peers belonging to `current_member_id` (including `GroupPeer.extra_loro_peer_ids`) yields an exact, monotonic fingerprint of edits made by other household members, `FolderPeer`, or agents.
  - Exposing `content_hash` (Blake3 is already a dependency of `crates/notes-peer`, used in `folder.rs`) enables privacy-preserving detection of unchanged remote moves without storing any note text locally.
- **Alternatives considered**:
  - *Swift-side `notifyExternalEdit == true` guard for Mac folder sync*: Rejected after interrogation proved `refreshFolder()` and polling `FolderWatcher` (commit `3bc6909`) race remote sync reloads and swallow real collaborator edits under `notifyExternalEdit: true`, while `save_note` and `open_with_folder` (commit `9688bd8`) bypass `reconcileFolder()` entirely.

## Decision 2: Attributing Mac `reconcile_external` ephemeral Loro peer IDs at the root cause

- **Decision**: Whenever `FolderProjection::reconcile_external` (`crates/notes-peer/src/folder.rs`) forks a branch on an ephemeral `peer_id != store.author()`, persist that `peer_id` in `CheckpointStore` (`local_fork_authors` in `peer_setting`) AND add it to this device's `GroupPeer.extra_loro_peer_ids: Vec<u64>` (`#[serde(default)]`) in `.household.json` when a group is active. Update `People::author_for_peer_id` to check both `peer.loro_peer_id` and `peer.extra_loro_peer_ids`.
- **Rationale**:
  - Fixes both Finding 3 (local `save_note` and `open_with_folder` ephemeral forks falsely marking files unseen on this Mac and on the same member's iPhone) and Finding 4 (removes the racy Swift `notifyExternalEdit` guard entirely).
  - Backward-compatible with existing `.household.json` files via `#[serde(default)]`.
- **Alternatives considered**:
  - *Forcing `branch.set_peer_id(author)` in `reconcile_external`*: Unsafe in Loro when `oplog_vv().get(&author) != base.get(&author)` because reusing a peer ID at an older counter corrupts CRDT causality.

## Decision 3: Authoritative first-run bootstrap gate (`is_initial_sync_complete`)

- **Decision**: Expose `is_initial_sync_complete: bool` on `PeerSyncSnapshot` (`crates/notes-peer/src/group_mobile.rs`), defined as: `group_id.is_some() && store.has_room(CATALOG_ROOM) && note_download.is_some_and(|d| d.received == d.total)`. Gate first-run baselining in `SeenChangeStore` strictly on `is_initial_sync_complete == true`.
- **Rationale**:
  - Interrogation proved `is_downloading_missing` is `false` before sync connects (`WorkspaceStore.init`, `WorkspaceSyncCoordinator.enroll()`) and during offline partial reopens (`received: 1, total: 10`), causing premature empty/partial baselining that flooded newly joined devices with false unseen dots.
  - Checking `store.has_room(CATALOG_ROOM)` guarantees a joining device has received the group catalog, and `d.received == d.total` guarantees every cataloged note room is downloaded locally (including `0 == 0` for a brand-new locally created group).
- **Alternatives considered**:
  - *Gating on `!isDownloadingMissing`*: Proven broken on fresh enroll and partial offline reopen.

## Decision 4: Handling renames and moves without breaking `Catalog` invariants

- **Decision**: Keep `Catalog::validate_successor`'s immutable-path invariant untouched. Store `SeenEntry { remoteVersion: String, contentHash: String }` per `note_id` plus `carriedUnseenNoteIDs: Set<String>` in `<workspaceRoot>/seen-versions.json`.
  - **Local moves (`WorkspaceStore.moveNode`)**: Use `pathMapping: [oldPath: newPath]` to transfer seen status (if `oldPath` was seen, seed `new_id` as seen; if `oldPath` was unseen, insert `new_id` into `carriedUnseenNoteIDs` until viewed).
  - **Remote moves**: During `reload()`, if a newly seen `note_id` has a `content_hash` matching a previously seen `note_id` that disappeared from the catalog, transfer the seen watermark to `(new_id, new_remote_version)` automatically.
- **Rationale**: Interrogation proved `Catalog` rejects rewriting an existing `Uuid`'s path and both `moveNode` and case-only renames (`9688bd8`) mint new `Uuid`s. Content-hash transfer handles remote moves and `resolve_catalog_conflicts` cleanly while keeping `seen-versions.json` free of private note text.

## Decision 5: Sidebar tree coverage, performance (`sidebarRevisionTick`), and active-view tracking

- **Decision**:
  - **Prefix-aware bubbling**: Compute `SidebarUnseenKind` in `WorkspaceSidebarTree.unseenKindByNodeID(in:unseenPaths:expandedNodeIDs:)` by matching `unseenPaths` against both visible node paths and each node's `childDirectory` prefix. Hidden checklist leaf sub-notes (`path1/list/item1.md`) bubble `.descendant` onto `path1/list.md` (even when `path1/list.md` has no visible tree children) and collapsed `dir:path1`, and are included in `"Mark All as Seen"`.
  - **Root `README.md` & contacts**: Surface `.direct` on `.home` (and iPhone drawer header) when `README.md` is unseen, and `.descendant` on `.contacts` when any contact path is unseen.
  - **Preserve typing-lag fix (`b252ad2`)**: Never bump `WorkspaceStore.sidebarRevisionTick` for seen/unseen changes; `WorkspaceSidebarOutlineController` diffs `unseenKindByNodeID` and calls `reconfigureItems` only on affected rows.
  - **Single foreground visible document (`activeVisiblePath`)**: Replace per-view `.onChange(of: revisionTick)` with a visibility stack on `WorkspaceStore` (`beginViewing(path:)` / `endViewing(path:)`) + app-level `isAppActive` (`scenePhase == .active`). Only the top visible path is auto-marked seen on `reload()` or foreground resume, preventing occluded `NavigationStack` ancestors from clearing unseen dots.
