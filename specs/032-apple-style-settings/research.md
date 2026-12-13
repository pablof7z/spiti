# Research: Apple-Style Settings Redesign

**Feature**: `032-apple-style-settings` | **Date**: 2026-12-13 (Revised post-interrogation)

## Decision 1: Single-Instance Modeless Settings Window on Mac Catalyst

- **Decision**:
  1. Enable `UIApplicationSupportsMultipleScenes: true` in `apps/ios/project.yml` (`UIApplicationSceneManifest`).
  2. Declare `WindowGroup("Settings", id: "settings")` in `SpitiApp.swift` with `.defaultSize(width: 720, height: 520)` and `.frame(minWidth: 660, minHeight: 460)`.
  3. Open Settings via a single helper `openSettingsWindow()` that inspects `UIApplication.shared.connectedScenes` for an existing `UIWindowScene` whose `session.userInfo?["com.apple.SwiftUI.sceneID"] as? String == "settings"`; if present, calls `UIApplication.shared.requestSceneSessionActivation(scene.session, userActivity: nil, options: nil, errorHandler: nil)`, otherwise calls `openWindow(id: "settings")`.
  4. Scope `configureMacWindow()` by checking `windowScene.session.userInfo?["com.apple.SwiftUI.sceneID"] as? String != "settings"` (never by `windowScene.title`, which is `""` on Mac Catalyst).
- **Rationale**: Verified via live Mac Catalyst XCTest probe (`/tmp/probe-catalyst-scenes`): `Window` scene fails to compile on Mac Catalyst, `openWindow(id: "settings")` spawns duplicate windows (`PROBE_SETTINGS_SCENE_COUNT=2`) unless deduplicated via `connectedScenes`, and `windowScene.title` is empty (`""`) so scene ID is the only reliable discriminator.
- **Alternatives considered**: Keeping `.sheet` on Mac (violates macOS HIG); switching to native AppKit target (unnecessary rewrite).

## Decision 2: App-Level State Ownership (`agentStore`, `showingSettings`, `SpitiCommands`)

- **Decision**:
  1. Hoist `AgentStore` from `SpitiRoot` (`SpitiApp.swift:1489`) to `SpitiApp` so both the main workspace window and the Mac Settings window share the single live `AgentStore`.
  2. Hoist `@State private var showingSettings = false` from `WorkspaceRootView` (`WorkspaceViews.swift:104`) to `SpitiApp` (above `.id(ObjectIdentifier(sync))`) so tapping an inactive group on iPhone/iPad switches workspaces without tearing down the Settings sheet.
  3. Pass app-level `showSettings` and `newNote` handlers into `SpitiCommands` (guarded by `case .ready` + linked workspace) instead of relying solely on `@FocusedValue(\.workspaceActions)`, so `⌘,` and `⌘N` stay enabled while the Mac Settings window has focus.
- **Rationale**: Interrogation proved that `@FocusedValue(\.workspaceActions)` becomes `nil` when the Settings window is focused (disabling both `⌘,` and `⌘N`), `agentStore` was unreachable from a sibling `WindowGroup`, and `.id(ObjectIdentifier(sync))` destroyed `WorkspaceRootView` (dismissing `showingSettings`) on group switch.

## Decision 3: CRDT-Safe Member Removal (`REVOKED_PEOPLE` Tombstone in `PEOPLE_ROOM`)

- **Decision**: Implement `remove_member(&self, store: &mut CheckpointStore, person_id: Uuid) -> Result<()>` in `crates/notes-peer/src/group.rs` + `group_mobile.rs`, exposed via `LocalNotes::remove_member(person_id: String)` in `crates/notes-peer/src/ffi.rs` (NOT `lib.rs`):
  1. Add a monotonic `REVOKED_PEOPLE` `LoroMap` (`uuid_str -> true`) in `PEOPLE_ROOM` alongside existing `PEOPLE`, `PEERS`, `AVATARS`, `AUTO_HIDE_PROPERTIES` (`People` struct gets `revoked_people: BTreeSet<Uuid>`).
  2. `remove_member(person_id)`:
     - Rejects self-removal (returns `WorkspaceError::Unavailable` or dedicated error variant added in `ffi.rs`).
     - Is idempotent if `person_id` is already in `revoked_people`.
     - Inserts `person_id` into `REVOKED_PEOPLE` and removes all `GroupPeer` entries in `PEERS` whose `peer.person == Some(person_id)`.
     - **Retains** `GroupPerson` in `PEOPLE` (never deletes `PEOPLE[person_id]`).
  3. In `People::load` / sync enforcement (`group_mobile.rs`): any `GroupPeer` whose `person` is in `revoked_people` is treated as revoked (not admitted to sync; receives `ApprovalRequired`) even if a concurrent offline edit (such as Mac `register_fork_author`) re-wrote `PEERS[endpoint]`.
  4. In `LocalNotes::roster()` (`ffi.rs:266-281`): set `active: !people.revoked_people.contains(&person.id)` instead of hardcoding `active: true`. Active `Members` UI filters `member.active`; `note_changes`, `NotePropertiesView`, and `WorkspaceFilterHelpers` retain full historical attribution and `(former member)` badges.
  5. Rebuild the `NotesPeer` XCFramework via `apps/ios/scripts/build-notes-peer.sh`.
- **Rationale**: Interrogation proved with live Rust repros against `crates/notes-peer` that deleting `PEOPLE[id]` + `PEERS[ep]` fails `People::load` with `"unknown person"` on concurrent `register_fork_author`, resurrects a 0-device active member on concurrent `set_display_name`, and wipes historical `note_changes` author attribution. A separate monotonic `REVOKED_PEOPLE` map solves all three with minimal schema surface and aligns with `multi-device-member-identity` (`54188`).

## Decision 4: Leaving Both Active and Inactive Groups & Spec 031 Alignment

- **Decision**: Generalize `SpitiApp.unlink(_ current:)` into `leaveGroup(_ entry: JoinedGroupEntry) async throws`:
  - Active group: existing backup + `stopSharing()` + switch to fallback (or close Settings window/sheet and return to Onboarding if last).
  - Inactive group: preserve local backup, remove `entry.location` from `GroupRegistry`, clear its folder bookmark, and persist the registry without touching `activeLocation`.
  - Both paths invoke a single `cleanupRemovedGroup(groupID:)` hook so Spec `031-layered-appearance-settings` (`LocalSettingsStore` personal path override pruning) runs identically for active and inactive group leaves.
- **Concurrent Spec 031 & Multi-Device Identity Alignment**:
  - Top-level `SettingsDestination` reserves sibling cases for `appearance` (`settings-appearance-row`, Spec 031) and `devices` (DigDig `54188`).
  - Active `GroupSettingsView` cleanly accommodates Spec 031's `group-appearance-row` without colliding with `Members` or `Advanced`.

## Decision 5: Direct QR Scanner on `Join a Group` & Camera-Unavailable Handling

- **Decision**: Extract camera permission + scanner logic from `InviteWelcomeView` (`InviteViews.swift`) into `DirectQRScannerSheet`, presented directly from `Groups` → `+` → `Join a Group`. If camera is unavailable or denied (Simulator, camera-less Mac, denied permission), show a concise system alert (with `Open Settings` when denied). Links received outside Settings continue to open via `.onOpenURL` (`spiti://`), and `BlockWorkspaceWorkflowTests` updates its Simulator join test to use `spiti://` deep link + updated Settings identifiers.

## Decision 6: Shared Alphanumeric Initials Helper

- **Decision**: Extract `AvatarInitials.from(_ name: String) -> String` (stripping non-alphanumeric scalars per whitespace token) and use it in both `MemberAvatarView` (`SettingsView.swift`) and `ContactAvatarBadge` (`ContactsView.swift`).
- **Rationale**: Interrogation proved `WorkspaceSidebarDrawerView.swift:321` renders the user's footer avatar with `ContactAvatarBadge`, which would still show `"P("` for `"Pablo (Mac)"` if only `MemberAvatarView` were fixed.

## Decision 7: Single-Row `Storage` on Mac

- **Decision**: Replace the 3-row `Notes Folder` section with a Mac-only `Storage` pane containing one tappable `Location` row opening `.fileImporter(allowedContentTypes: [.folder])`. Keep the `.failed` recovery screen's `Use app storage` button untouched for broken-bookmark recovery.
