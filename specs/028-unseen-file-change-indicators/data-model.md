# Data Model: Local Unseen File Change Indicators

**Feature**: `028-unseen-file-change-indicators`  
**Date**: 2026-12-12 (updated post-interrogation + branch/master review)

## 1. Sync-Boundary Entities (`crates/notes-peer`)

### `PeerNote` (extended existing UniFFI record)

| Field | Type | Source | Notes |
| --- | --- | --- | --- |
| `path` | `String` | `catalog` (`WorkspacePath`) | Existing normalized relative Markdown path (e.g. `path1/path2/path3.md`). |
| `markdown` | `String` | `LoroText("content")` | Existing note content. |
| `pending` | `Bool` | `CheckpointStore` | Existing local-pending flag. |
| `updated_at_ms` | `Int64` | `LoroMap("note")["updated_at_ms"]` | Existing wall-clock timestamp. |
| `note_id` *(new)* | `String` | `catalog` `Uuid` (hyphenated lowercase) | Unique per catalog claim (re-allocated on rename/move per `Catalog::validate_successor`). |
| `remote_version` *(new)* | `String` | Filtered `doc.oplog_vv()` | Canonical sorted `"<peer_id>:<counter>,..."` string of other-member operations; `""` if none. |
| `content_hash` *(new)* | `String` | `blake3::hash(markdown.as_bytes()).to_hex()` | Privacy-preserving content digest used to detect unchanged remote moves. |

### `PeerSyncSnapshot` (extended existing UniFFI record)

| Field | Type | Source | Notes |
| --- | --- | --- | --- |
| `is_initial_sync_complete` *(new)* | `Bool` | `group_id.is_some() && store.has_room(CATALOG_ROOM) && note_download.is_some_and(\|d\| d.received == d.total)` | Authoritative gate for first-run baselining (remains `false` before enroll syncs `CATALOG_ROOM` or during partial offline downloads). |

### `GroupPeer` (`.household.json`, backward-compatible extension)

| Field | Type | Notes |
| --- | --- | --- |
| `extra_loro_peer_ids` *(new)* | `Vec<u64>` | `#[serde(default, skip_serializing_if = "Vec::is_empty")]`. Records ephemeral Loro peer IDs minted by `FolderProjection::reconcile_external` on this device so both this device and the same member's other devices attribute those forks to the same member. |

### `CheckpointStore` local setting

- `peer_setting["local-fork-authors"]`: local-only JSON array of `u64` ephemeral Loro peer IDs created by `reconcile_external` on this device (ensures immediate attribution even before/without `.household.json` sync).

#### Filtering rule for `remote_version`

For each `(peer_id: u64, counter: i32)` in `doc.oplog_vv()` where `counter > 0`:
1. Exclude if `peer_id == store.author()` (edited on this device).
2. Exclude if `local_fork_authors.contains(&peer_id)` (ephemeral fork created by `reconcile_external` on this device).
3. If `current_member_id` is known and `people.author_for_peer_id(peer_id)` (checking both `loro_peer_id` and `extra_loro_peer_ids`) is `Some(PeerAuthor::Person(p))` with `p.id == current_member_id`, exclude (edited by the same member on another device).
4. Include all remaining `(peer_id, counter)` pairs (other household members, `FolderPeer`, agent sessions, or unattributed legacy peers).
5. Sort ascending by `peer_id` and join as `"{peer_id}:{counter}"` separated by `","`.

---

## 2. Local Persistence Entity (`apps/ios/Spiti/SeenChangeStore.swift`)

### `SeenChangeSnapshot`

Persisted as UTF-8 JSON at `<workspaceRoot>/seen-versions.json` using `.atomic` + `.completeFileProtection`.

```json
{
  "version": 1,
  "bootstrapped": true,
  "seenByNoteID": {
    "550e8400-e29b-41d4-a716-446655440000": {
      "remoteVersion": "9182736455:12,4455667788:3",
      "contentHash": "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262"
    }
  },
  "carriedUnseenNoteIDs": []
}
```

| Field | Type | Validation / Invariants |
| --- | --- | --- |
| `version` | `Int` | Schema version (`1`). Unknown/corrupt files fall back to an unbootstrapped empty snapshot. |
| `bootstrapped` | `Bool` | `false` until `is_initial_sync_complete == true` seeds initial notes. While `false`, unseen set is always empty. |
| `seenByNoteID` | `[String: SeenEntry]` | Maps `note_id` -> `{ remoteVersion, contentHash }`. Contains zero note paths, titles, or body text. Pruned to active catalog `note_id`s after move-transfer evaluation. |
| `carriedUnseenNoteIDs` | `Set<String>` | `note_id`s moved locally via `WorkspaceStore.moveNode` while previously unseen, kept unseen until the user opens or marks them seen. |

### State Transitions

1. **Initial Load (`bootstrapped == false`)**:
   - While `isInitialSyncComplete == false` (pre-enroll, mid-download, or offline partial download): keep `bootstrapped = false`, report zero unseen paths.
   - Once `isInitialSyncComplete == true`: populate `seenByNoteID[note.noteId] = SeenEntry(remoteVersion: note.remoteVersion, contentHash: note.contentHash)` for every loaded note, set `bootstrapped = true`, persist atomically.
2. **Sync Reload (`bootstrapped == true`)**:
   - **Remote move transfer**: Compute `disappearedSeenHashes` = set of `entry.contentHash` for `note_id`s that were in `seenByNoteID` (and were seen, not unseen) whose `note_id` is no longer in the loaded notes. For any newly appearing `note_id` not in `seenByNoteID` whose `contentHash` is in `disappearedSeenHashes`, seed `seenByNoteID[note.noteId] = SeenEntry(remoteVersion: note.remoteVersion, contentHash: note.contentHash)` so unchanged remote moves (or `resolve_catalog_conflicts` relocations) do not cause false unseen indicators.
   - **Unseen classification** for each loaded note:
     - Unseen if `carriedUnseenNoteIDs.contains(note.noteId)`.
     - Else if `note.remoteVersion.isEmpty` -> **seen**.
     - Else if `seenByNoteID[note.noteId]?.remoteVersion == note.remoteVersion` -> **seen**.
     - Else -> **unseen**.
   - **Active visible document**: If `isAppActive == true` and `activeVisiblePath` matches a loaded note, immediately mark that single top visible note seen (never occluded `NavigationStack` ancestors).
   - Prune `seenByNoteID` and `carriedUnseenNoteIDs` to active `note_id`s and persist atomically if changed.
3. **Local Move (`WorkspaceStore.moveNode`)**:
   - Using `pathMapping: [oldPath: newPath]` and the pre-move unseen status:
     - If `oldPath` was **unseen**: insert `newNoteID` into `carriedUnseenNoteIDs`.
     - If `oldPath` was **seen**: set `seenByNoteID[newNoteID] = SeenEntry(remoteVersion: newRemoteVersion, contentHash: newContentHash)`.
4. **User Views Note (`beginViewing`) or Invokes "Mark as Seen" / "Mark All as Seen"**:
   - Remove `noteId` from `carriedUnseenNoteIDs`, set `seenByNoteID[noteId] = SeenEntry(remoteVersion, contentHash)`, persist atomically if changed, recompute `unseenPaths` (without bumping `sidebarRevisionTick`).
   - Idempotent: repeated calls for the same state perform zero disk writes.

---

## 3. UI Presentation Entity (`apps/ios/Spiti/WorkspaceSidebarTree.swift`)

### `SidebarUnseenKind`

```swift
enum SidebarUnseenKind: Hashable {
    case none
    case direct
    case descendant
}
```

### Computation Rules (Pure Functions)

Given `nodes: [WorkspaceSidebarNode]`, `unseenPaths: Set<String>` (lowercased normalized paths), and `expandedNodeIDs: Set<String>`:

1. **Direct match**: `isDirect = unseenPaths.contains(node.notePath.lowercased())`.
2. **Visible & hidden descendant match**: `hasUnseenDescendant(node)` is `true` if either:
   - Any visible child node recursively is directly unseen or has an unseen descendant, OR
   - Any path in `unseenPaths` is strictly inside `node.childDirectory` (case-insensitive prefix `"<childDirectory>/"`) AND is NOT `node.notePath` itself — this covers hidden checklist leaf sub-notes (`path1/list/item1.md`)!
3. **Effective `SidebarUnseenKind` for `node`**:
   - `.direct` if `isDirect`.
   - `.descendant` if `!isDirect` AND `hasUnseenDescendant(node)` AND (`!expandedNodeIDs.contains(node.id)` OR `node.children == nil || node.children!.isEmpty` — so a checklist parent with hidden unseen leaves still shows `.descendant` even though it has no visible children to expand!).
   - `.none` otherwise.
4. **Top-level rows**:
   - `.home` (and iPhone drawer root header): `.direct` if `unseenPaths.contains("readme.md")`.
   - `.contacts`: `.descendant` if any contact entry path in `WorkspaceIndex` is in `unseenPaths`.
   - `.pinned(path)`: `.direct` if `unseenPaths.contains(path.lowercased())`.
5. **Subtree collection for `"Mark All as Seen"`**:
   - `unseenSubtreePaths(for node, in unseenPaths)` returns all paths in `unseenPaths` equal to `node.notePath` or prefixed by `"<node.childDirectory>/"` (including hidden checklist leaf sub-notes).
