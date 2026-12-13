# Feature Specification: Apple-Style Settings Redesign

**Feature Branch**: `032-apple-style-settings`
**Created**: 2026-12-13
**Status**: Approved (post-interrogation)
**Related Concurrent Work**:
- `specs/031-layered-appearance-settings/` (DigDig `54186`): adds top-level `Appearance` pane in Settings, group-root `Appearance` (`group-appearance-row`), and per-group personal-override cleanup on group leave.
- `.specify/assessments/multi-device-member-identity/` (DigDig `54188`): approved (`go`) top-level `Devices` pane in Settings; keeps `Group Settings > Members` strictly 1 row per person.

## User Scenarios & Testing *(mandatory)*

### User Story 1 - Native Apple Settings Shell Across Mac, iPad, and iPhone (Priority: P1)

A household member opens Settings from the sidebar gear button or `⌘,` on Mac. On Mac, Settings opens in a single-instance modeless Settings window with standard macOS window chrome (traffic lights, `⌘W` to close, no blocking modal sheet, no iOS large title, no prominent blue `Done` pill) using a two-column System Settings split layout. Focusing Settings keeps `⌘,` (re-focus Settings) and `⌘N` (New Note) enabled. On iPad, Settings uses the same two-column split inside a sheet with a plain `✕` close button. On iPhone, Settings uses a clean `.insetGrouped` sheet with `.inline` navigation titles and a plain `✕` close button.

Top-level Settings items are:
1. **`[User Name]`** card at the top (`Name & Avatar`) → edits display name and avatar photo.
2. **`Groups >`** (subtitle showing the active group name) → manages and switches groups.
3. **`Storage >`** *(Mac only)* → single tappable `Location` row showing the current folder path; tapping opens the folder picker directly (no `Choose Folder…` or `Use App Storage` rows).

The shell is structured as a typed destination list so upcoming sibling top-level panes (`Appearance` from Spec 031, `Devices` from multi-device identity) plug in without changing navigation structure.

**Acceptance Scenarios**:
1. **Given** Spiti+ is running on Mac Catalyst, **When** the user presses `⌘,` or clicks the sidebar gear button, **Then** a single modeless Settings window opens with a left sidebar (`[Profile]`, `Groups`, `Storage`) and right detail pane, keeping its native macOS titlebar, with no blue `Done` pill and no giant iOS large title.
2. **Given** the Settings window is already open on Mac, **When** the user presses `⌘,` again (or clicks the gear button), **Then** the existing Settings window comes to front without spawning a duplicate window, and `⌘N` still creates a new note.
3. **Given** Spiti+ is running on Mac and the user opens `Storage`, **When** they see the pane, **Then** it shows a single `Location` row with the current path; clicking it opens the folder picker directly.
4. **Given** a display name like `Pablo (Mac)`, **When** no photo is set, **Then** both Settings (`MemberAvatarView`) and the sidebar drawer (`ContactAvatarBadge`) render alphanumeric initials `PM` (never punctuation like `P(`).

---

### User Story 2 - Groups Switching, Creation, Direct QR Join, and Swipe-to-Leave (Priority: P1)

Inside `Groups`, the user sees all joined groups with the active group clearly distinguished. A native top-right `+` toolbar menu offers `Create a Group` and `Join a Group`. Tapping `Join a Group` opens the camera QR code scanner directly (no paste-link intermediate screen; links received in chat open via `spiti://` deep link). Tapping an inactive group switches to it immediately while keeping Settings open so the active indicator and `Groups` subtitle update in place. Tapping the active group enters that group's settings. Swiping left on any group (or right-clicking on Mac) reveals a destructive `Leave` action with confirmation.

**Acceptance Scenarios**:
1. **Given** the user is in `Groups` with multiple joined groups (on Mac, iPad, or iPhone), **When** they tap an inactive group, **Then** Spiti+ switches to that group immediately and updates the `Groups` subtitle in place without unexpectedly dismissing Settings.
2. **Given** the user taps `+` → `Join a Group`, **Then** the QR code scanner opens directly without a paste-link screen.
3. **Given** the user swipes left on an inactive group and confirms `Leave`, **Then** that group is removed from the joined groups list (and any per-group personal overrides are pruned) without disrupting the currently active group.
4. **Given** the user swipes left on the active group and confirms `Leave`, **Then** the device stops syncing with that group (preserving a local backup), prunes per-group personal overrides, and switches to a remaining group or closes Settings and returns to Onboarding if it was the last group.

---

### User Story 3 - Active Group Settings (`Members` and `Advanced`) (Priority: P1)

Tapping the active group opens `<Active Group Name>` with:
- Editable group `Name` (saves on Return or focus loss)
- **`Members >`** (showing active member count)
- *(Reserved slot for Spec 031 `Appearance >` directly alongside `Members >` and `Advanced >`)*
- **`Advanced >`**

Inside **`Members`**, each active person is shown as a single row (avatar, name, `You` badge on self). A top-right `+` toolbar button opens the add-member QR/invite flow (no `"Invite member"` text row in the list). Swiping left on any other member (or right-clicking on Mac) reveals destructive `Remove` with confirmation, revoking that member (and all of their linked devices) in the group's shared roster while preserving their `GroupPerson` record as inactive (`active: false`) so past edit attribution (`note_changes`) and `(former member)` labels stay intact and concurrent CRDT edits cannot brick sync or resurrect the member.

Inside **`Advanced`**, the user accesses **`Properties >`** (auto-hide frontmatter keys) and **`Agent >`** (status and endpoint URL).

**Acceptance Scenarios**:
1. **Given** the user opens `Members` for the active group, **When** they look at the list, **Then** there is no `"Invite member"` button row; adding a member is triggered from the top-right `+` toolbar button.
2. **Given** the user swipes left on another member and confirms `Remove`, **Then** the member is revoked via a monotonic revocation set in `PEOPLE_ROOM` (revoking all their `GroupPeer` entries while keeping `GroupPerson` for history), removed from active `Members`, and blocked on subsequent sync (`ApprovalRequired`) even across concurrent offline edits.
3. **Given** a removed member edited a note previously, **When** viewing `[...] → Changes` or note properties, **Then** their historical author attribution and `(former member)` badge remain intact (never degraded to `"Household device"`).
4. **Given** the user tries to swipe on their own (`You`) row in `Members`, **Then** `Remove` is not offered (leaving the group is done by swiping the group in `Groups`).
5. **Given** the user opens `Advanced`, **Then** `Properties` and `Agent` are cleanly accessible without explanatory footer paragraphs.

---

### Edge Cases

- **Camera unavailable / denied on `Join a Group`**: If camera access is denied, restricted, or unavailable (e.g., Simulator or camera-less Mac), show a concise system alert (with `Open Settings` when denied) instead of stalling on a black screen. Automated UI tests on camera-less Simulators join via `spiti://` deep links, matching real link-tap behavior.
- **Last remaining group left**: Leaving the last joined group stops sharing, preserves a local backup copy, closes the Settings window/sheet (`dismissWindow(id: "settings")` on Mac), and transitions to Onboarding.
- **Mac multi-scene hygiene**: Enabling `UIApplicationSupportsMultipleScenes: true` must scope `configureMacWindow()` by SwiftUI scene ID (`!= "settings"`), enforce single-instance Settings activation via `requestSceneSessionActivation`, lift `agentStore` and `showingSettings` to `SpitiApp`, and keep `⌘,` and `⌘N` working while Settings is focused.
- **Minimalism ("less is more")**: Omit explanatory footer text across Settings panes; rely on native Apple layout, labels, icons, and confirmation alerts.
- **Offline member removal & CRDT convergence**: Revocation is recorded in a monotonic `REVOKED_PEOPLE` map in `PEOPLE_ROOM` rather than deleting `PEOPLE[uuid]`, so concurrent `register_fork_author` or `set_display_name` writes from the removed peer never fail `People::load` (`"unknown person"`) and never resurrect a 0-device active member.

## Requirements *(mandatory)*

- **FR-001**: On Mac Catalyst, Settings MUST open in a dedicated, single-instance modeless window (`WindowGroup(id: "settings")`) triggered by `⌘,` and the sidebar gear button, with `UIApplicationSupportsMultipleScenes: true`, explicit `connectedScenes` + `requestSceneSessionActivation` deduplication, and `configureMacWindow()` scoped to exclude `sceneID == "settings"`.
- **FR-002**: On Mac Catalyst and regular-width iPad, Settings MUST render as a `NavigationSplitView` with top-level sidebar destinations `[Profile]`, `Groups` (subtitle: active group name), and `Storage` (Mac only), using a typed `SettingsDestination` enum extensible by Spec 031 (`Appearance`) and multi-device identity (`Devices`).
- **FR-003**: On compact iPhone, Settings MUST render as a native `.insetGrouped` `NavigationStack` sheet with `.inline` titles and a plain `xmark` close button, with `showingSettings` owned above `.id(ObjectIdentifier(sync))` so switching groups does not tear down the sheet.
- **FR-004**: `Storage` (Mac only) MUST contain a single tappable `Location` row that opens `.fileImporter(allowedContentTypes: [.folder])` directly; `Choose Folder…` and `Use App Storage` rows MUST be removed.
- **FR-005**: `Groups` MUST display all joined groups, expose a top-right `+` toolbar `Menu` (`Create a Group`, `Join a Group`), switch immediately on tapping an inactive group, push `<Active Group Name>` on tapping the active group, and support swipe-to-`Leave` (plus context menu on Mac) for both active and inactive groups.
- **FR-006**: `Join a Group` from Settings MUST open the QR code scanner directly (reusing `InviteQRScanner` / `CameraQRScanner` from `InviteViews.swift`) without an intermediate paste-link screen, and show a concise alert when camera access is unavailable or denied.
- **FR-007**: Active Group settings MUST contain inline `Name`, `Members >`, and `Advanced >` (`Properties >`, `Agent >`), while leaving a clean integration point for Spec 031's `group-appearance-row`.
- **FR-008**: `Members` MUST expose a top-right `+` toolbar button to add a member (no `"Invite member"` row text) and swipe-to-`Remove` (plus context menu on Mac) for non-self active members, backed by a CRDT-safe `NotesPeer` `remove_member(person_id)` API (`crates/notes-peer/src/group.rs`, `group_mobile.rs`, `ffi.rs`) that tombstones `person_id` in `REVOKED_PEOPLE`, revokes all of that person's `GroupPeer` endpoints, preserves `GroupPerson` for history (`active: false` in `roster()`), and syncs `PEOPLE_ROOM`.
- **FR-009**: A single shared alphanumeric initials helper (`AvatarInitials.from(_:)`) MUST be used by both `MemberAvatarView` and `ContactAvatarBadge` so names like `Pablo (Mac)` render `PM` everywhere.
- **FR-010**: Explanatory footer paragraphs MUST be omitted across Settings panes unless an error state requires actionable feedback.
- **FR-011**: `AgentStore` MUST be lifted to `SpitiApp` so the Mac Settings window's `Advanced > Agent` pane reads and updates the live `AgentStore`, and `SpitiCommands` `⌘,` and `⌘N` MUST remain enabled while the Settings window is focused.

## Success Criteria *(mandatory)*

- **SC-001**: On Mac Catalyst, `⌘,` and sidebar gear open a single modeless Settings window (calling it twice keeps scene count = 1) with native titlebar, sidebar + detail split, live `Agent` state, enabled `⌘,` / `⌘N`, and 1-row `Storage` pane.
- **SC-002**: On iPhone, Settings opens as a clean `.insetGrouped` sheet matching the exact hierarchy (`[Profile]`, `Groups >` → `[Active Group]` → `Members >` / `Advanced >`) and stays open when switching groups.
- **SC-003**: Rust unit/integration tests prove `remove_member(person_id)` converges cleanly across concurrent `register_fork_author` and `set_display_name` partitions (no `"unknown person"`, no ghost resurrection), preserves `note_changes` author attribution + `active: false` in `roster()`, rejects self-removal, and returns `ApprovalRequired` to removed peers on sync.
- **SC-004**: Swift unit tests cover shared alphanumeric initials (`MemberAvatarView` + `ContactAvatarBadge`), inactive-group leave without disrupting active group, and Settings navigation/member-removal wiring; `SpitiUIReviewTests/BlockWorkspaceWorkflowTests.swift` is updated for the new Settings hierarchy.
- **SC-005**: `python3 apps/ios/scripts/check-ios-guardrails.py` passes with zero errors, `apps/ios/scripts/build-notes-peer.sh` rebuilds `NotesPeer`, and `apps/ios/DESIGN.md` reflects the new Settings pattern.
