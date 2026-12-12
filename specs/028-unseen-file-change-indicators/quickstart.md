# Quickstart & Validation Guide: Local Unseen File Change Indicators

**Feature**: `028-unseen-file-change-indicators`  
**References**: [spec.md](spec.md) · [data-model.md](data-model.md) · [notes-peer-ffi.md](contracts/notes-peer-ffi.md) · [sidebar-unseen-ui.md](contracts/sidebar-unseen-ui.md)

## Prerequisites

- Rust toolchain per `rust-toolchain.toml`
- Xcode + `xcodegen` + an installed iOS 26.0+ simulator (iPhone and iPad)
- Separate git worktree reconciled with `feat/unified-markdown-sync` and `origin/master` (`b252ad2`)
- Synthetic/disposable test directories only (never point automated tests at live household data)

## 1. Verify Rust `notes-peer` Contract & Interrogation Regressions

```sh
cargo test -p notes-peer
```

**Expected outcomes**:
- Local edits under `store.author()` produce `remote_version == ""`.
- Edits from a second household member produce deterministic non-empty `remote_version` (`"<peer_id>:<counter>"`) and Blake3 `content_hash`.
- Same-member edits on another device are excluded from `remote_version`; `FolderPeer` edits are included.
- **Bootstrap regression**: `is_initial_sync_complete` is `false` pre-enroll, right after `enroll()`, and during partial offline download (`received: 1, total: 10`), and becomes `true` only once `CATALOG_ROOM` exists and `received == total`.
- **Mac ephemeral fork regression**: Concurrent local Mac edits via `save_note`, `open_with_folder` (after `ensure_folder_identity`), and `reconcile_folder` record ephemeral peer IDs in `local_fork_authors` and `GroupPeer.extra_loro_peer_ids`, yielding `remote_version == ""` on both the Mac and the same member's iPhone.

## 2. Rebuild UniFFI Swift Package & Regenerate Xcode Project

```sh
# Rebuild NotesPeer Swift bindings using the repository's existing build script
xcodegen generate --spec apps/ios/project.yml
python3 apps/ios/scripts/check-ios-guardrails.py
```

**Expected outcome**: Zero guardrail violations (`pbxproj-in-sync`, `no-ios-availability-guard`, `no-custom-material-chrome`, etc.).

## 3. Run Swift Unit & Two-Peer Sync Tests

Run `SpitiTests` (via `xcodebuildmcp` on a dedicated simulator or M1 simulator workflow):
- **`SeenChangeStoreTests`**:
  - Does NOT bootstrap while `isInitialSyncComplete == false`; baselines cleanly once `isInitialSyncComplete == true` (0 unseen notes on fresh group join).
  - Remote version change on `/path1/path2/path3.md` marks it unseen and persists across re-instantiating `SeenChangeStore` from disk.
  - Opening or calling `markNoteSeen` clears the indicator idempotently.
  - **Move regressions**: Local `moveNode` preserves unseen state (`carriedUnseenNoteIDs`) for unseen notes and keeps seen notes seen; remote move with unchanged `content_hash` transfers seen watermark with 0 false positives; remote move + edit shows unseen.
  - Corrupt `seen-versions.json` recovers cleanly by re-baselining once `isInitialSyncComplete == true`.
- **`WorkspaceSidebarTreeTests`**:
  - Nested unseen file `/path1/path2/path3.md` yields `.descendant` on collapsed `/path1`, moves to `.descendant` on collapsed `/path1/path2` when `/path1` expands, and yields `.direct` only on `path3.md` when both expand.
  - **Hidden files regression**: Unseen checklist leaf `path1/list/item1.md` bubbles `.descendant` onto collapsed `dir:path1` and onto `path1/list.md` (and is included in `"Mark All as Seen"`); unseen `README.md` lights up `.home`; unseen `contacts/maria.md` lights up `.contacts`.
  - **Performance regression**: Updating `unseenPaths` does NOT increment `sidebarRevisionTick`.
  - `WorkspaceSidebarOutlineController` renders the trailing indicator accessory before the disclosure caret, preserves caret alignment, exposes `"Unread changes"` / `"Contains unread changes"` in `accessibilityValue`, and fires `onMarkSeen`.
- **`NotesPeerTests` (two-peer local fixture + Mac folder sync + `NavigationStack`)**:
  - Peer B edits `/path1/path2/path3.md` -> Peer A's `store.unseenPaths` contains `path1/path2/path3.md` even if `refreshFolder()` / `FolderWatcher` runs before `WorkspaceSyncCoordinator` reloads.
  - Pushing `path1/path2/path3.md` over `README.md` in `NavigationStack` and receiving a remote edit to `README.md` keeps `README.md` unseen while `path1/path2/path3.md` is the top visible screen.
  - Opening a locked note still marks it seen.

## 4. Simulator Visual & Accessibility Review

Follow `apps/ios/DESIGN.md#review-a-running-build` on both a compact iPhone (slide-over drawer) and an iPad / Mac Catalyst window (full sidebar):
1. Verify Light and Dark appearances with both `.direct` (filled dot) and `.descendant` (hollow ring) states visible simultaneously, including root `README.md` and `Contacts`.
2. Verify trailing disclosure carets stay aligned across rows with and without unseen indicators.
3. Re-check at `accessibility-extra-extra-extra-large` (`AX3`) Dynamic Type and confirm VoiceOver reads `"Unread changes"` and `"Contains unread changes"` without focusing the decorative dot separately.
4. Restore standard text size (`large`) on the review simulator when finished.
