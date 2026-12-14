# Implementation Plan: Multi-Group Spiti Daemon and Hidden Members

**Branch**: `037-spiti-daemon` | **Date**: 2026-12-14 | **Spec**: [spec.md](spec.md)

## Summary

Replace the single-group `notes-kind2` binary with a single multi-group `spiti` binary (`spiti daemon`, `spiti join`, `spiti groups`, `spiti leave`, `spiti list|read|edit`) configured via `~/.spiti/daemon/config.json` and storing groups at `~/spiti/groups/<group-id>` with lowercased slug symlinks. Add a CRDT-safe `hidden_people` map in `notes-peer`, auto-hide daemon peers on `spiti join`, exclude hidden members from `HouseholdRoster.choices`, and expose native `Toggle` management under `Settings > Groups > [group] > Advanced > Members`.

## Technical Context

- **Languages**: Rust 2024 (`crates/notes-peer`, `apps/backend`), Swift 6 / SwiftUI (`apps/ios/Spiti`, iOS 26.0+ & Mac Catalyst).
- **Storage**: Loro CRDT (`CheckpointStore` in `workspace.sqlite` per group) + `FolderProjection` (`markdown/` per group) + JSON daemon config (`~/.spiti/daemon/config.json`).
- **IPC**: Line-delimited JSON over Unix domain socket (`ControlSocketServer` / `ControlRequest`), supporting optional `group` selector and `reload_group` / `remove_group` / `list_groups` ops.
- **Testing**: `cargo test -p notes-peer`, `cargo test -p spiti`, `xcodebuild test` (Mac Catalyst `SettingsTests`, `LayeredSettingsTests`, `MultiDeviceIdentityTests`), `check-ios-guardrails.py`, plus live CLI daemon + join integration test.

## Constitution Check

- **I. Household Control**: Daemon only joins explicitly invited groups; hidden status is user-controllable in `Settings > Groups > [group] > Advanced > Members`.
- **II. Privacy by Default**: No invite tokens logged; `workspace.sqlite` and `markdown/` created `0700`; config file stays local to `~/.spiti/daemon/config.json`.
- **III. Clear App Ownership**: Single `spiti` binary owns headless sync + CLI; `FolderProjection` stays shared in `crates/notes-peer` with zero duplication.
- **IV. Reliable and Reversible Changes**: `hidden_people` is a conflict-free Loro map independent of `people` and `revoked_people`; hiding/unhiding is instant and reversible; symlink updates are atomic and collision-safe.
- **V. Verification on Real Workflows**: Verified with disposable temp state dirs/sockets in Rust integration tests, Swift unit tests, and real CLI smoke run.

## Native UI Contract (iOS / Mac Catalyst)

- `GroupAdvancedView` adds a standard `NavigationLink` row (`Members`, `SettingsIconBadge(systemImage: "person.2", color: .blue, size: 26)` with trailing hidden count when > 0) alongside `Properties` and `Agent`.
- `GroupAdvancedMembersView` uses a native SwiftUI `Form` with `.formStyle(.grouped)`, `.navigationTitle("Members")`, `.navigationBarTitleDisplayMode(.inline)`, and one native SwiftUI `Toggle` (`.toggleStyle(.switch)` on Mac Catalyst) per active member controlling whether the member is hidden from pickers/mentions. No custom switches, no `.ultraThinMaterial` fake chrome, no `#available` guards.
- `HouseholdRoster.choices` filters `active && !hidden`; `HouseholdRoster.allActiveMembers` filters `active` (sorted by name) for `GroupAdvancedMembersView` only.

## Architecture & File Changes

1. **CRDT & FFI (`crates/notes-peer/`)**:
   - `src/group.rs`: add `HIDDEN_PEOPLE = "hidden_people"`, `People::hidden_people: BTreeSet<Uuid>`, `group::set_member_hidden(store, issuer, person_id, hidden)`, `PersonFile.hidden` (`#[serde(default, skip_serializing_if = "is_false")]`).
   - `src/group_mobile.rs`: add `hidden: bool` to `GroupPersonInfo`, `set_member_hidden(&self, store, person_id, hidden)`, and `current_person_id(&self, store)` helper.
   - `src/ffi.rs`: add `pub hidden: bool` to `PeerPerson`, expose `LocalNotes::set_member_hidden(&self, person_id: String, hidden: bool)` and `LocalNotes::current_person_id(&self) -> Result<Option<String>, WorkspaceError>`.
   - `tests/groups.rs`: unit tests for `set_member_hidden` (self-hide, other-member hide/unhide, CRDT merge with concurrent display-name edit, revoked peer rejection).
2. **Multi-Group `spiti` Daemon & CLI (`apps/backend/`)**:
   - Delete `apps/backend/src/main.rs` (`notes-kind2`).
   - Rename package in `apps/backend/Cargo.toml` to `spiti` (lib `spiti_daemon` or `spiti`, single bin `spiti` at `src/bin/spiti.rs`).
   - Add `src/config.rs`: `DaemonConfig` (`~/.spiti/daemon/config.json`), `~` expansion, slugify + collision-safe symlink maintenance.
   - Add `src/daemon.rs`: `GroupManager` holding `HashMap<Uuid, RunningGroup>` (each with `FolderWorkspace`, `LocalNotes`, background sync/presence/reconcile task), hot `load_group(group_id)` / `unload_group(group_id)`, `resolve_group(selector: Option<&str>)`.
   - Update `src/control_socket.rs`: accept `Arc<GroupManager>`, add `group: Option<String>` to `List`/`Read`/`Edit`, add `ListGroups`, `ReloadGroup { group_id }`, `RemoveGroup { group_id }`, and search all loaded groups in `VerifyPeer`.
   - Update `src/bin/spiti.rs`: `spiti daemon`, `spiti join [INVITE|-]`, `spiti groups [--json]`, `spiti leave <GROUP>`, `spiti [--socket PATH] [--group GROUP] list|read|edit`, plus `spiti group create|invite`.
   - Update `apps/backend/deploy/spiti.service` and `apps/backend/tests/` (`peer_service.rs`, `live_edit.rs`).
3. **iOS / Mac App (`apps/ios/`)**:
   - Rebuild `NotesPeerFFI.xcframework` via `apps/ios/scripts/build-notes-peer.sh`.
   - `Spiti/HouseholdRoster.swift`: add `hidden: Bool` to `HouseholdMember`, filter `!hidden` in `choices`, add `allActiveMembers`.
   - `Spiti/WorkspaceSyncCoordinator.swift`: add `setMemberHidden(personID: String, hidden: Bool) throws` (calls `notes.setMemberHidden` + refreshes roster + nudges sync).
   - `Spiti/SettingsView.swift`: add `Members` row in `GroupAdvancedView` and `GroupAdvancedMembersView` with native `Toggle` per active member.
   - `apps/ios/DESIGN.md`: document `Advanced > Members` and hidden-member semantics.
   - `SpitiTests/SettingsTests.swift`: test hidden-member filtering in `choices` vs `allActiveMembers`, `setMemberHidden` round-trip, and history/ID resolution of hidden members.
