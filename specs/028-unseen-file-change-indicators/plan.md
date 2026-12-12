# Implementation Plan: Local Unseen File Change Indicators

**Branch**: `feat/unified-markdown-sync` (spec `028-unseen-file-change-indicators`) | **Date**: 2026-12-12 (revised post-interrogation + branch/master review) | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/028-unseen-file-change-indicators/spec.md`

## Summary

Track per-device seen remote versions locally so files edited by another household member display a subtle trailing dot in the Spiti+ file tree (with collapsed-folder and hidden-checklist-leaf bubbling, plus root `README.md` and `Contacts` indicators). `notes-peer` exposes read-only `(note_id, remote_version, content_hash)` on `PeerNote` and `is_initial_sync_complete` on `PeerSyncSnapshot`, and records ephemeral Mac `reconcile_external` fork peer IDs locally and on `GroupPeer.extra_loro_peer_ids` so local disk edits never masquerade as collaborator edits. Swift persists per-group watermarks atomically in `<workspaceRoot>/seen-versions.json` via `SeenChangeStore`, tracks the single foreground visible document centrally on `WorkspaceStore` (preventing occluded `NavigationStack` clears), and renders indicators inside `WorkspaceSidebarOutlineView` without bumping `sidebarRevisionTick`.

## Technical Context

**Language/Version**: Rust (edition per `Cargo.toml` / `rust-toolchain.toml`, UniFFI bindings) + Swift 5.0 (`apps/ios/project.yml`)  
**Primary Dependencies**: `loro`, `uniffi`, `rusqlite`, `blake3` (`crates/notes-peer`); SwiftUI, UIKit (`UICollectionViewDiffableDataSource`), `NotesPeer` (`apps/ios/Spiti`)  
**Storage**: Local per-group JSON file `<workspaceRoot>/seen-versions.json` (unsynced, `.atomic` + `.completeFileProtection`); existing SQLite `CheckpointStore` (`peer_setting["local-fork-authors"]` + `CATALOG_ROOM` existence + read-only `oplog_vv()` and `People`)  
**Testing**: `cargo test -p notes-peer`, `XCTest` (`apps/ios/SpitiTests` — `SeenChangeStoreTests`, `WorkspaceSidebarTreeTests`, `NotesPeerTests`), `SpitiUIReview` simulator screenshot & accessibility audit, `python3 apps/ios/scripts/check-ios-guardrails.py`  
**Target Platform**: iOS 26.0+ (iPhone, iPad) and macOS 14.5+ (Mac Catalyst)  
**Project Type**: Native iOS/Mac app backed by a local Rust CRDT peer-sync crate  
**Performance Goals**: <5 ms added to `LocalNotes::notes()` for 500 notes (zero `doc.checkout` calls); <100 ms indicator clear on note open; zero `sidebarTree` rebuilds (`sidebarRevisionTick` untouched) on seen/unseen changes  
**Constraints**: Strictly local per-device seen state (never synced, never modifies Markdown files); no `#available` guards; no custom `.ultraThinMaterial`/`.thinMaterial` chrome; `project.pbxproj` regenerated via `xcodegen`; implement in a separate git worktree after reconciling `feat/unified-markdown-sync` with `origin/master` (`b252ad2`) to avoid colliding with active `029-native-markdown-rendering` edits in the shared checkout  
**Scale/Scope**: Household workspaces up to ~1,000 notes and ~10 household devices per group; single shared UIKit sidebar component (`WorkspaceSidebarOutlineView`) serves Mac, iPad, and iPhone drawer

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: Pass. No automated writes to shared note content. The only `.household.json` addition is `GroupPeer.extra_loro_peer_ids` (`#[serde(default)]`) for this device's own ephemeral fork attribution, matching existing `register_peer_author`.
- **II. Privacy by Default**: Pass. `seen-versions.json` stores only opaque `note_id` UUIDs, numeric `peer_id:counter` strings, and Blake3 hex content hashes — zero note titles, paths, or body text. Stays strictly on-device and out of logs.
- **III. Clear App Ownership**: Pass. `notes-peer` owns CRDT authorship/sync facts (`note_id`, `remote_version`, `content_hash`, `is_initial_sync_complete`, `local_fork_authors`); `Spiti` owns local per-device seen state and sidebar presentation. Markdown files remain untouched.
- **IV. Reliable and Reversible Changes**: Pass. Local writes are atomic (`.atomic`, `.completeFileProtection`). Missing or corrupt `seen-versions.json` falls back cleanly to re-baselining once `is_initial_sync_complete == true` without crashing or mutating shared records.
- **V. Verification on Real Workflows**: Pass. Covered by Rust unit tests (including all 6 interrogation repro scenarios), Swift unit tests, two-peer local-fixture sync tests, and simulator UI review in light/dark + Accessibility Dynamic Type.

*Post-Phase 1 re-check*: All five principles remain satisfied with zero violations.

## Project Structure

### Documentation (this feature)

```text
specs/028-unseen-file-change-indicators/
├── spec.md                       # Feature specification
├── plan.md                       # This file
├── research.md                   # Phase 0 decisions & rationale
├── data-model.md                 # Entities, state transitions, storage schema
├── quickstart.md                 # End-to-end verification guide
└── contracts/
    ├── notes-peer-ffi.md         # PeerNote, PeerSyncSnapshot & local_fork_authors contract
    └── sidebar-unseen-ui.md      # Prefix-aware tree propagation, cell accessory, active-view clear triggers
```

### Source Code (repository root)

```text
crates/notes-peer/
└── src/
    ├── checkpoint.rs             # has_room(room) + local_fork_authors() / record_local_fork_author(u64)
    ├── group.rs                  # GroupPeer.extra_loro_peer_ids (#[serde(default)]) + author_for_peer_id check
    ├── folder.rs                 # Record ephemeral fork peer_id in reconcile_external
    ├── group_mobile.rs           # PeerSyncSnapshot.is_initial_sync_complete
    ├── workspace.rs              # Pure remote_version_token(...) helper
    └── ffi.rs                    # Extend PeerNote with note_id, remote_version, content_hash

apps/ios/
├── project.yml                   # Regenerate Spiti.xcodeproj after adding new Swift files
├── Spiti/
│   ├── SeenChangeStore.swift     # NEW: Pure value model + atomic per-workspace JSON persistence + move transfer
│   ├── WorkspaceStore.swift      # unseenPaths, activeVisiblePath stack, isAppActive, markNoteSeen, moveNode handoff
│   ├── WorkspaceSidebarTree.swift        # Prefix-aware unseenKindByNodeID + unseenSubtreePaths (incl. hidden checklist leaves)
│   ├── WorkspaceSidebarOutlineView.swift # Trailing subtle dot accessory (.note, .pinned, .home, .contacts), VoiceOver, Mark as Seen
│   ├── WorkspaceSidebarDrawerView.swift  # Pass unseenPaths + mark-seen callbacks + README indicator on drawer header
│   ├── WorkspaceSplitView.swift          # Pass unseenPaths + mark-seen callbacks into outline view
│   ├── WorkspaceViews.swift              # beginViewing/endViewing on WorkspaceDocumentScreen; isAppActive at root
│   └── SpitiApp.swift                    # Forward scenePhase active state to WorkspaceStore
└── SpitiTests/
    ├── SeenChangeStoreTests.swift        # NEW: Bootstrap gating, move transfer, pruning, corrupt fallback
    ├── WorkspaceSidebarTreeTests.swift   # Extend for nested folders, hidden checklist leaves, README/Contacts, accessories, VoiceOver
    └── NotesPeerTests.swift              # Extend two-peer sync + Mac folder reconcile + enroll bootstrap tests
```

**Structure Decision**: Keep CRDT authorship, ephemeral fork registration, and initial-sync readiness inside `crates/notes-peer` (where `LoroDoc`, `CheckpointStore`, `FolderProjection`, and `People` live). Keep all per-device seen semantics, move transfer, active-view tracking, and UI rendering in `apps/ios/Spiti` without adding FFI write methods or touching `sidebarRevisionTick`.

## Architecture & Sequencing

1. **Worktree & Branch Prep**:
   - Create a dedicated git worktree (separate from the shared checkout where `029-native-markdown-rendering` is active) reconciling `feat/unified-markdown-sync` with `origin/master` (`b252ad2` `sidebarRevisionTick` + `Cmd+O`).

2. **Rust Authorship, Fork Attribution, and Sync Readiness (`crates/notes-peer`)**:
   - In `checkpoint.rs`: add `has_room(&self, room: &str) -> Result<bool>`, `local_fork_authors(&self) -> Result<HashSet<u64>>`, and `record_local_fork_author(&mut self, peer_id: u64) -> Result<()>` (persisted in `peer_setting["local-fork-authors"]`).
   - In `group.rs`: add `#[serde(default, skip_serializing_if = "Vec::is_empty")] pub extra_loro_peer_ids: Vec<u64>` to `GroupPeer`, update `People::author_for_peer_id` to match `extra_loro_peer_ids`, and add `group::register_fork_author(&mut store, endpoint, peer_id)`.
   - In `folder.rs`: in `FolderProjection::reconcile_external`, whenever `branch.peer_id() != author`, persist `branch.peer_id()` via `record_local_fork_author` (and register it on `GroupPeer.extra_loro_peer_ids` if a group is enrolled).
   - In `group_mobile.rs`: add `is_initial_sync_complete: bool` to `PeerSyncSnapshot` (`group_id.is_some() && store.has_room(CATALOG_ROOM) && note_download.is_some_and(|d| d.received == d.total)`).
   - In `workspace.rs` & `ffi.rs`: add pure `remote_version_token(...)` excluding `store.author()`, `local_fork_authors`, and `current_member_id` peers; expose `note_id`, `remote_version`, and `content_hash` (Blake3 hex) on `PeerNote`.
   - Write Rust unit tests covering all 3 Rust interrogation findings (`bootstrap`, `rename/move`, `local Mac ephemeral forks` on both same Mac and same-member iPhone).
   - Rebuild the `NotesPeer` Swift package (`build/notes-peer/NotesPeer`).

3. **Pure Local Seen State (`apps/ios/Spiti/SeenChangeStore.swift`)**:
   - Implement `SeenChangeSnapshot` (`Codable`, `Equatable`) and `SeenChangeStore` operating on `<rootDirectory>/seen-versions.json`.
   - Implement `reconcile(notes:isInitialSyncComplete:)`:
     - Only baselines when `!bootstrapped && isInitialSyncComplete`.
     - Transfers seen watermarks on unchanged remote moves (deleted `old_id` with matching `contentHash` -> `new_id`).
     - Preserves `carriedUnseenNoteIDs` from local moves until viewed.
   - Implement `recordLocalMove(oldNoteID:newNoteID:newRemoteVersion:newContentHash:)`, `markSeen(noteID:remoteVersion:contentHash:)`, `markAllSeen(_:)`, and `prune(keeping:)`.
   - Unit-test all transitions, idempotency, corrupt-file recovery, and local/remote moves before wiring UI.

4. **Store & Active-View Integration (`WorkspaceStore.swift`, `WorkspaceViews.swift`, `SpitiApp.swift`)**:
   - Retain `rootDirectory` on `WorkspaceStore` and host `SeenChangeStore`.
   - Publish `unseenPaths: Set<String>` without incrementing `sidebarRevisionTick`.
   - Add a visibility stack (`beginViewing(path:)` / `endViewing(path:)`) and `isAppActive: Bool` on `WorkspaceStore`. Only the top visible path is auto-marked seen during `reload()`, `beginViewing(path:)`, or when `isAppActive` becomes `true` — regardless of `isLocked`.
   - Wire `moveNode` to call `recordLocalMove(...)` using its `pathMapping`.
   - Remove any reliance on `notifyExternalEdit == true` for seen-state suppression.

5. **Sidebar Tree & Cell Rendering (`WorkspaceSidebarTree.swift`, `WorkspaceSidebarOutlineView.swift`, `WorkspaceSplitView.swift`, `WorkspaceSidebarDrawerView.swift`)**:
   - Add pure `WorkspaceSidebarTree.unseenKindByNodeID(in:unseenPaths:expandedNodeIDs:)` and `unseenSubtreePaths(for:unseenPaths:)` using both node paths and `childDirectory` prefixes so hidden checklist leaf sub-notes bubble `.descendant` onto their parent checklist page and collapsed ancestor folders.
   - Surface `.direct` on `.home` (and iPhone drawer root header) when `README.md` is unseen, `.descendant` on `.contacts` when any contact is unseen, and `.direct` on `.pinned(path)` when pinned notes are unseen.
   - Pass `unseenPaths` and `onMarkSeen: ([String]) -> Void` into `WorkspaceSidebarOutlineView` from `WorkspaceSplitView` and `WorkspaceSidebarDrawerOverlay`. Diff `unseenKindByNodeID` inside `WorkspaceSidebarOutlineController` and call `reconfigureItems` only on affected rows.
   - Regenerate `apps/ios/Spiti.xcodeproj` via `xcodegen generate --spec apps/ios/project.yml` and run `python3 apps/ios/scripts/check-ios-guardrails.py`.

## Complexity Tracking

No Constitution violations. `GroupPeer.extra_loro_peer_ids` is a backward-compatible additive field on an existing `.household.json` record that solves Mac ephemeral fork attribution at the root cause across all devices.
