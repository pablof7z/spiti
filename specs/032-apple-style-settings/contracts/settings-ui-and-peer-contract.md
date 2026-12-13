# Contracts: Apple-Style Settings UI & Peer Member Removal

**Feature**: `032-apple-style-settings` | **Date**: 2026-12-13 (Revised post-interrogation)

## 1. UI Navigation & Accessibility Contract (`apps/ios/Spiti`)

| Surface | Element | Accessibility ID | Action / Target |
| --- | --- | --- | --- |
| Settings Root | Profile row | `settings-profile-row` | Opens `ProfileSettingsView` |
| Settings Root | Groups row (subtitle = active group name) | `settings-groups-row` | Opens `GroupsListView` |
| Settings Root (Mac only) | Storage row | `settings-storage-row` | Opens `StorageSettingsView` |
| Settings Root (iPhone/iPad) | Close button (`xmark`) | `settings-done-button` | Dismisses sheet |
| Groups List | Top-right `+` menu | `settings-add-group-button` | `Create a Group` (`settings-menu-create-group`), `Join a Group` (`settings-menu-join-group`) |
| Groups List | Active group row | `settings-group-row` | Pushes `GroupSettingsView` |
| Groups List | Inactive group row | `settings-inactive-group-row-<id>` | Switches active group immediately (Settings stays open) |
| Groups List | Swipe / context `Leave` | `settings-leave-group-<id>` | Confirmation alert → `leaveGroup(entry)` |
| Join a Group | QR Scanner | `settings-join-qr-scanner` | Direct camera QR scan → `joinGroup(invite)` (alert if camera unavailable/denied) |
| Active Group | Name field | `group-name-field` | Inline rename (saves on Return / focus loss) |
| Active Group | Members row | `group-members-row` | Pushes `GroupMembersView` |
| Active Group | Advanced row | `group-advanced-row` | Pushes `GroupAdvancedView` |
| Members | Top-right `+` button | `members-invite-button` | Presents `ShareInviteView` (no `"Invite member"` list row) |
| Members | Member row (active members only) | `member-row-current` / `member-row-<name>` | Swipe / context `Remove` on non-self → confirmation → `sync.removeMember(personID:)` |
| Advanced | Properties row | `group-properties-row` | Pushes `GroupPropertiesSettingsView` |
| Advanced | Agent row | `group-agent-row` | Pushes `GroupAgentSettingsView` |
| Storage (Mac only) | Single `Location` row | `current-notes-folder` | Opens `.fileImporter(allowedContentTypes: [.folder])` |

## 2. `NotesPeer` UniFFI Contract (`crates/notes-peer/src/ffi.rs`)

### Rust / UniFFI method on `LocalNotes`
```rust
/// Revokes a household member by recording `person_id` in `REVOKED_PEOPLE`
/// and removing all of their `GroupPeer` entries while preserving `GroupPerson`
/// for historical edit attribution (`active: false` in `roster()`).
/// Rejects self-removal. Idempotent if already revoked.
pub fn remove_member(&self, person_id: String) -> Result<(), WorkspaceError>
```
- Exposed in `crates/notes-peer/src/ffi.rs` (`#[uniffi::export]` on `LocalNotes`).
- `WorkspaceError` in `crates/notes-peer/src/ffi.rs` adds `CannotRemoveSelf` (or returns `WorkspaceError::Unavailable` on self-removal/invalid UUID).
- `LocalNotes::roster()` in `crates/notes-peer/src/ffi.rs` sets `active: !people.revoked_people.contains(&person.id)`.
- XCFramework must be rebuilt with `apps/ios/scripts/build-notes-peer.sh`.

### Swift wrapper on `WorkspaceSyncCoordinator`
```swift
func removeMember(personID: String) throws
```
- Calls `try store.notes.removeMember(personId: personID)`
- Reloads `store.roster` and updates `GroupRegistry` active member count
- Nudges peer sync so peers receive the updated `PEOPLE_ROOM`

## 3. `SpitiApp` Multi-Window & Command Contract (Mac Catalyst)

- `Info.plist` (via `apps/ios/project.yml`):
  ```yaml
  UIApplicationSceneManifest:
    UIApplicationSupportsMultipleScenes: true
  ```
- Scene declaration in `SpitiApp`:
  - `SpitiApp` owns `loadState`, `agentStore`, and `showingSettings` (above `.id(ObjectIdentifier(sync))`).
  - Primary `WindowGroup` for workspace content (`configureMacWindow()` skips any scene where `session.userInfo?["com.apple.SwiftUI.sceneID"] as? String == "settings"`).
  - Secondary `WindowGroup("Settings", id: "settings")` for `SettingsView` (standard macOS titlebar, `.defaultSize(width: 720, height: 520)`, `.frame(minWidth: 660, minHeight: 460)`).
- Single-instance activation helper checks `UIApplication.shared.connectedScenes` for `sceneID == "settings"` and calls `requestSceneSessionActivation(...)` before falling back to `openWindow(id: "settings")`.
- `SpitiCommands`: `⌘,` and `⌘N` read app-level readiness/callbacks rather than `@FocusedValue(\.workspaceActions)` alone so both remain enabled when the Settings window is focused.
- Leaving the last group calls `dismissWindow(id: "settings")` on Mac (or `showingSettings = false` on iOS/iPadOS) before presenting Onboarding.
