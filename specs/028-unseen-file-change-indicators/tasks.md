# Tasks: Local Unseen File Change Indicators

**Input**: Design documents from `specs/028-unseen-file-change-indicators/`  
**Prerequisites**: [plan.md](plan.md), [spec.md](spec.md), [research.md](research.md), [data-model.md](data-model.md), [contracts/](contracts/)

## Phase 1: Rust Authorship, Fork Attribution, and Sync Readiness (`crates/notes-peer`)

- [x] **T001** In `crates/notes-peer/src/checkpoint.rs`, add `has_room(&self, room: &str) -> Result<bool>`, `local_fork_authors(&self) -> Result<HashSet<u64>>`, and `record_local_fork_author(&mut self, peer_id: u64) -> Result<()>` backed by `peer_setting["local-fork-authors"]`.
- [x] **T002** In `crates/notes-peer/src/group.rs`, add `#[serde(default, skip_serializing_if = "Vec::is_empty")] pub extra_loro_peer_ids: Vec<u64>` to `GroupPeer`, update `People::author_for_peer_id` to match `extra_loro_peer_ids`, and add `register_fork_author(&mut store, endpoint, peer_id)`.
- [x] **T003** In `crates/notes-peer/src/folder.rs`, record ephemeral fork peer IDs (`branch.peer_id() != author`) in `FolderProjection::reconcile_external` via `record_local_fork_author` and `register_fork_author` (when a group is enrolled).
- [x] **T004** In `crates/notes-peer/src/group_mobile.rs`, add `is_initial_sync_complete: bool` to `PeerSyncSnapshot` (`group_id.is_some() && store.has_room(CATALOG_ROOM) && note_download.is_some_and(|d| d.received == d.total)`).
- [x] **T005** In `crates/notes-peer/src/workspace.rs` and `crates/notes-peer/src/ffi.rs`, add pure `remote_version_token(...)` and extend `PeerNote` with `note_id`, `remote_version`, and `content_hash` (Blake3 hex) computed in O(peers) with zero `doc.checkout` calls.
- [x] **T006** Add Rust unit and integration tests in `crates/notes-peer` covering local edits, collaborator edits, same-member other-device edits, `FolderPeer` edits, `is_initial_sync_complete` bootstrap gating, and Mac ephemeral fork attribution (`save_note`, `open_with_folder`, same-member iPhone).
- [x] **T007** Run `cargo test -p notes-peer` and rebuild the `NotesPeer` Swift package via `apps/ios/scripts/build-notes-peer.sh`.

## Phase 2: Pure Local Seen State (`apps/ios/Spiti`)

- [x] **T008** Create `apps/ios/Spiti/SeenChangeStore.swift` implementing `SeenEntry`, `SeenChangeSnapshot` (`Codable`, `Equatable`), and `SeenChangeStore` with atomic persistence (`<rootDirectory>/seen-versions.json`), `reconcile(notes:isInitialSyncComplete:)`, remote content-hash move transfer, local `recordLocalMove(...)`, idempotent `markSeen` / `markAllSeen`, pruning, and corrupt-file recovery.
- [x] **T009** Create `apps/ios/SpitiTests/SeenChangeStoreTests.swift` verifying bootstrap gating, unseen detection, persistence across reload, idempotent clear, local and remote move transfer, pruning, and corrupt-file fallback.

## Phase 3: Store & Central Active-View Integration (`apps/ios/Spiti`)

- [x] **T010** Update `apps/ios/Spiti/WorkspaceStore.swift` to retain `rootDirectory`, host `SeenChangeStore`, publish `unseenPaths: Set<String>` (without bumping sidebar tree rebuilds), track `visibleNoteStack` (`beginViewing` / `endViewing`) and `isAppActive`, auto-mark only `activeVisiblePath` on view/reload/foreground (including locked notes), expose `markNoteSeen` / `markNotesSeen`, and hand off local moves in `moveNode`.
- [x] **T011** Update `apps/ios/Spiti/WorkspaceSyncCoordinator.swift` to pass `isInitialSyncComplete` into `WorkspaceStore` reloads/sync snapshots.
- [x] **T012** Update `apps/ios/Spiti/WorkspaceViews.swift` and `apps/ios/Spiti/SpitiApp.swift` so `WorkspaceDocumentScreen` calls `beginViewing` / `endViewing` (with no per-view `revisionTick` clear listener) and `SpitiApp` forwards `scenePhase == .active` into `WorkspaceStore.setAppActive(_:)`.

## Phase 4: Sidebar Tree & Cell Rendering (`apps/ios/Spiti`)

- [x] **T013** Update `apps/ios/Spiti/WorkspaceSidebarTree.swift` with `SidebarUnseenKind` (`.none`, `.direct`, `.descendant`), prefix-aware `unseenKindByNodeID(in:unseenPaths:expandedNodeIDs:)` (covering collapsed folders and hidden checklist leaf sub-notes), and `unseenSubtreePaths(for:in:)`.
- [x] **T014** Update `apps/ios/Spiti/WorkspaceSidebarOutlineView.swift`, `WorkspaceSplitView.swift`, and `WorkspaceSidebarDrawerView.swift` to pass `unseenPaths`, `hasUnseenContacts`, and `onMarkSeen`, render the trailing `.direct` filled dot and `.descendant` hollow ring before disclosure carets (and on `.pinned`, `.home`, `.contacts`, and iPhone drawer root header), diff unseen states with `reconfigureItems`, append VoiceOver `accessibilityValue` + custom actions, and add `"Mark as Seen"` / `"Mark All as Seen"` context menus.

## Phase 5: Project Sync, Tests, Guardrails, and Poteto Review

- [x] **T015** Extend `apps/ios/SpitiTests/WorkspaceSidebarTreeTests.swift` and `apps/ios/SpitiTests/NotesPeerTests.swift` covering nested folder bubbling, hidden checklist leaves, `README.md` / `Contacts`, cell accessories, VoiceOver values, two-peer unseen -> open -> seen, `refreshFolder()` race, and occluded `NavigationStack` views.
- [x] **T016** Run `xcodegen generate --spec apps/ios/project.yml`, `python3 apps/ios/scripts/check-ios-guardrails.py`, `cargo test -p notes-peer`, and `xcodebuild test` (`SpitiTests`).
- [x] **T017** Perform Poteto diff review (deslop + adversarial verification), commit cleanly on `feat/unseen-file-change-indicators`, and report verified results.
