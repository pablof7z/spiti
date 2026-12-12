# Feature Specification: Local Unseen File Change Indicators

**Feature Branch**: `feat/unified-markdown-sync` (spec `028-unseen-file-change-indicators`)  
**Created**: 2026-12-12  
**Updated**: 2026-12-12 (revised after adversarial interrogation + recent branch/master review)  
**Status**: Ready for Tasks  
**Input**: "I want to keep track locally of what changes a device has already seen, so for example if there was a change in file /path1/path2/path3.md by someone else in the group I should be able to see a little subtle indicator in the file tree for that file"

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Spot Unseen Remote Changes in the File Tree (Priority: P1)

As a household member opening Spiti+ on my iPhone, iPad, or Mac, I want to see a subtle indicator next to any note in the file tree that someone else in my household group has edited since this device last viewed it, so I can tell at a glance what changed without opening every note.

**Why this priority**: This is the core user outcome: surfacing unseen collaborator edits directly in the existing file tree.

**Independent Test**: Using two synced peers in a disposable household group, Peer B edits `/path1/path2/path3.md` while Peer A is not viewing it. On Peer A, the file tree shows a subtle unseen indicator on `/path1/path2/path3.md`. When Peer A opens `/path1/path2/path3.md`, the indicator clears immediately and stays cleared across app restarts.

**Acceptance Scenarios**:

1. **Given** Peer A has completed initial sync and baselined the group workspace while viewing `/README.md`, **When** Peer B (another household member) edits `/path1/path2/path3.md` and sync completes, **Then** Peer A's file tree displays a subtle unseen indicator on `/path1/path2/path3.md`.
2. **Given** `/path1/path2/path3.md` shows an unseen indicator on Peer A, **When** Peer A opens `/path1/path2/path3.md` (via the sidebar, iPhone drawer, `Cmd+O` quick opener, note link, Todos, Calendar, Search, or Agent), **Then** the indicator clears immediately on Peer A without affecting Peer B or any other device.
3. **Given** Peer A edits `/path1/path2/path3.md` locally on this device (in-app or via Mac folder sync), **When** the edit saves and syncs, **Then** neither Peer A nor another device belonging to the same household member shows an unseen indicator for that edit.
4. **Given** Peer A has unseen changes on `/path1/path2/path3.md` and has not opened it, **When** Peer A quits and relaunches Spiti+, **Then** the unseen indicator persists on `/path1/path2/path3.md`.

---

### User Story 2 - Discover Unseen Changes Inside Collapsed Folders and Hidden Sub-Notes (Priority: P2)

As a household member with nested folders like `/path1/path2/path3.md` or checklist sub-notes like `/path1/list/item1.md`, I want collapsed parent folders (and parent checklist pages whose leaf sub-notes are hidden in the tree) to show a subtle indicator when a descendant file has unseen changes, so remote edits buried inside collapsed branches or hidden checklist leaves are never invisible.

**Why this priority**: Deeply nested paths (`/path1/path2/path3.md`) are often collapsed in the sidebar, and leaf checklist sub-notes are intentionally hidden from `WorkspaceSidebarTree`; without prefix-aware bubbling, those unseen edits would be invisible.

**Independent Test**: Peer B edits `/path1/path2/path3.md` while `/path1` is collapsed on Peer A. Peer A sees a subtle descendant indicator on `/path1`. Expanding `/path1` moves the indicator down to collapsed `/path1/path2`; expanding `/path1/path2` shows the direct unseen indicator on `path3.md` while `/path1` and `/path1/path2` no longer show descendant indicators. Similarly, when Peer B edits hidden checklist leaf `/path1/list/item1.md`, collapsed `/path1` and `path1/list.md` show the descendant indicator.

**Acceptance Scenarios**:

1. **Given** `/path1` is collapsed and `/path1/path2/path3.md` has an unseen remote change, **When** Peer A views the file tree, **Then** `/path1` displays a subtle descendant unseen indicator.
2. **Given** `/path1` is expanded and `/path1/path2` is expanded, **When** `/path1/README.md` itself has no unseen change and has no hidden unseen children, **Then** only `path3.md` shows the unseen indicator (expanded ancestors do not stack redundant dots).
3. **Given** `/path1/list/item1.md` is a hidden checklist leaf sub-note of `path1/list.md` and Peer B edits it, **When** Peer A views the file tree, **Then** `path1/list.md` (and collapsed `/path1`) shows a subtle descendant unseen indicator, and `"Mark All as Seen"` on `path1/list.md` or `/path1` clears `path1/list/item1.md`.
4. **Given** Peer B edits root `README.md` or a contact `contacts/maria.md`, **When** Peer A views the sidebar, **Then** the `Notes` (`.home`) row (or iPhone drawer root header) surfaces the unseen indicator for `README.md`, and the `Contacts` (`.contacts`) row surfaces the unseen indicator for edited contacts.

---

### User Story 3 - Clean Baseline, Multi-Group Isolation, and Manual Clear (Priority: P3)

As a household member upgrading Spiti+, joining a group with existing notes, or switching between multiple household groups, I want existing pre-existing notes not to flood my file tree with false unread dots, I want each group's seen state isolated, and I want a context-menu option to mark a file or folder as seen without opening every note.

**Why this priority**: Prevents noisy first-run UX, preserves multi-group boundaries, and gives a quick way to clear indicators.

**Independent Test**: On a fresh device joining a group with 10 existing notes (including offline interruption mid-download), no pre-existing notes show unseen indicators once initial sync completes. Switching to a second group preserves the first group's unseen state. Right-clicking / long-pressing an unseen note or folder offers `"Mark as Seen"` (or `"Mark All as Seen"`), which clears the indicator.

**Acceptance Scenarios**:

1. **Given** a fresh device joins a group with 10 pre-existing notes (even if it goes offline mid-download and later reconnects), **When** initial catalog and note download finishes (`is_initial_sync_complete == true`), **Then** all 10 pre-existing notes are baselined as seen and show zero unseen indicators.
2. **Given** Peer A belongs to Group 1 and Group 2, **When** Group 1 has unseen changes on `groceries.md` and Peer A switches to Group 2 and back to Group 1, **Then** Group 1's unseen indicator on `groceries.md` is preserved and does not leak into Group 2.
3. **Given** a note or folder has unseen changes, **When** the user invokes the sidebar context menu action `"Mark as Seen"` (or `"Mark All as Seen"` for a folder/checklist parent with unseen descendants), **Then** the corresponding note(s) — including hidden checklist sub-notes under that path — are marked seen immediately.

### Edge Cases

- **Active note edited remotely while open vs occluded `NavigationStack` ancestors**: Only the single top visible document tracked by `WorkspaceStore` (`activeVisiblePath`) is auto-marked seen when a remote reload arrives while the app is foreground-active (`scenePhase == .active`). Occluded ancestor `WorkspaceDocumentScreen` instances mounted behind a pushed child note in `NavigationStack` must never clear unseen indicators on background notes.
- **Locked notes**: Viewing a locked note still marks it seen, even though live presence reporting is disabled for locked notes.
- **Note created by another member after baseline**: A newly synced note created by Peer B after Peer A's initial baseline has no prior seen watermark and a non-empty remote version, so it appears as unseen until Peer A opens it.
- **Note renamed or moved (local or remote)**: `Catalog` forbids mutating an existing `Uuid`'s path and allocates a new `note_id` on every move/rename (including case-only renames and `resolve_catalog_conflicts`).
  - On a **local move** (`WorkspaceStore.moveNode`), carry forward seen/unseen state from `oldPath -> newPath` so moving an unseen file locally does not silently clear it and moving a seen file does not falsely mark it unseen.
  - On a **remote move**, if a newly appearing `note_id` has the exact same content hash as a previously seen note that disappeared in the same reload (or was recently seen), transfer the seen watermark to the new `note_id` so unchanged remote moves do not trigger false unseen indicators; if the content also changed, it rightly appears unseen.
- **Deleted note**: When a note is deleted, its stale watermark is pruned on the next local persistence pass.
- **Mac `FolderWatcher` / `reconcile_external` ephemeral forks**: Local disk edits reconciled on a Mac (via `FolderWatcher`, `refreshFolder()`, `save_note`, or `open_with_folder` after `ensure_folder_identity()`) must never produce false unseen indicators on that Mac or on the same member's other devices, and must never swallow real collaborator edits that race a folder poll.
- **Pinned sidebar rows**: If a pinned note has an unseen change, its `.pinned(path)` row in the sidebar displays the same subtle direct unseen indicator.
- **Corrupt or unreadable local seen-state file**: Fails safe by re-baselining current notes (once `is_initial_sync_complete == true`) without crashing, blocking sync, or mutating any shared household data.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: `notes-peer` MUST expose per-note `note_id`, deterministic `remote_version`, and `content_hash` (Blake3 hex of Markdown) on `PeerNote`, plus `is_initial_sync_complete: bool` on `PeerSyncSnapshot`, without running full note-history checkouts.
- **FR-002**: `remote_version` MUST include only operations authored by peers other than the local device (`store.author()`), other than locally recorded ephemeral fork authors (`local_fork_authors`), and other than the current household member (`current_member_id`, including any `extra_loro_peer_ids` recorded for that member's devices in `.household.json`), sorted deterministically by peer ID.
- **FR-003**: Whenever `FolderProjection::reconcile_external` commits a forked branch under an ephemeral Loro `peer_id != store.author()`, `notes-peer` MUST record that `peer_id` locally in `CheckpointStore` (`local_fork_authors`) and attach it to this device's `GroupPeer.extra_loro_peer_ids` in `.household.json` (when enrolled in a group) so neither this Mac nor the same member's other devices misattribute local disk forks as collaborator edits.
- **FR-004**: `PeerSyncSnapshot.is_initial_sync_complete` MUST be `true` if and only if a group is present, the `CATALOG_ROOM` checkpoint exists in `CheckpointStore`, and `note_download()` reports `received == total`. First-run baselining in `SeenChangeStore` MUST wait until `is_initial_sync_complete == true`.
- **FR-005**: Spiti+ MUST persist seen watermarks strictly locally per device and per household group (never synced to peers and never modifying Markdown files), stored atomically inside `<workspaceRoot>/seen-versions.json`.
- **FR-006**: A note MUST be considered unseen if and only if the group has been baselined, the note is either in `carriedUnseenNoteIDs` (from a local move of an unseen note) OR its `remote_version` is non-empty and differs from the locally stored seen `remote_version` for that `note_id` (after applying content-hash move transfer for unchanged remote renames).
- **FR-007**: `WorkspaceStore` MUST track the single foreground visible document (`activeVisiblePath` via a visibility stack updated by `WorkspaceDocumentScreen`) and `isAppActive` (from `scenePhase`). Only the top visible document may auto-mark seen on `reload()` or foreground activation, regardless of whether the note is locked or read-only.
- **FR-008**: `WorkspaceSidebarOutlineView` (used across Mac sidebar, iPad sidebar, and iPhone slide-over drawer) MUST compute `SidebarUnseenKind` using both `[WorkspaceSidebarNode]` and full `unseenPaths` prefix matching so:
  - Direct unseen notes (and matching `.pinned(path)` rows) show `.direct`.
  - Collapsed ancestor folders AND parent checklist notes with hidden unseen leaf sub-notes show `.descendant`.
  - Root `README.md` unseen state surfaces on `.home` (and the iPhone drawer root header); contact unseen state surfaces on `.contacts`.
  - Updating `unseenPaths` MUST NOT increment `WorkspaceStore.sidebarRevisionTick` or rebuild `sidebarTree`; `WorkspaceSidebarOutlineController` diffs `unseenKindByNodeID` and calls `reconfigureItems` only on affected rows.
- **FR-009**: The indicator MUST remain subtle and aligned with native sidebar chrome, keeping trailing disclosure carets vertically aligned, supporting Light and Dark appearances, Dynamic Type, Increase Contrast, and VoiceOver (`accessibilityValue` includes `"Unread changes"` or `"Contains unread changes"`).
- **FR-010**: The sidebar context menu MUST offer `"Mark as Seen"` on notes with direct unseen changes and `"Mark All as Seen"` on folders/checklist parents containing unseen descendants (including hidden checklist leaf sub-notes under that path).

### Non-Goals

- No synced read receipts or sharing of seen state with other household members.
- No per-line or per-paragraph diff highlighting inside the editor (users can already inspect diffs via `[...] -> Changes`).
- No unread count badges on the iPhone bottom tab bar or scope header in this iteration.

### Key Entities

- **NoteRemoteRevision**: Read-only sync metadata exposed per `PeerNote` (`note_id: String`, `remote_version: String`, `content_hash: String`).
- **SeenChangeSnapshot**: Local per-group JSON record persisted in `<workspaceRoot>/seen-versions.json` containing schema version, `bootstrapped: Bool`, `seenByNoteID: [String: SeenEntry]` (storing `remoteVersion` + `contentHash`), and `carriedUnseenNoteIDs: Set<String>`.
- **SidebarUnseenKind**: Computed UI state per sidebar row: `.none`, `.direct`, or `.descendant`.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: Computing `note_id`, `remote_version`, and `content_hash` for 500 notes in `LocalNotes::notes()` adds less than 5 ms overhead and performs zero `doc.checkout(...)` calls.
- **SC-002**: 100% of remote edits from another household member appear as unseen in the file tree within one sync reload cycle and clear immediately (<100 ms) upon opening the note, without triggering a full `sidebarTree` rebuild.
- **SC-003**: Zero false unseen indicators on fresh group join (including mid-download offline interruption), Mac `FolderWatcher` / `refreshFolder()` / `save_note` / `open_with_folder` local disk reconciles, unchanged remote moves, or occluded `NavigationStack` ancestor views — all verified by automated Rust and Swift tests.
- **SC-004**: Sidebar indicator passes Light/Dark appearance, Accessibility Dynamic Type (`AX3`), VoiceOver value announcements, and `check-ios-guardrails.py`.
