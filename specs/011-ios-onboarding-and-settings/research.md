# Research & Technical Decisions: Spiti+ iOS Onboarding & Settings Redesign

## Decision 1: Syncing Edited Display Names to `.household.json`

- **Decision**: Add `group::rename_person` in `crates/notes-peer/src/group.rs`, `GroupMobile::set_display_name` in `crates/notes-peer/src/group_mobile.rs`, and export `LocalNotes::set_display_name(name: String) -> Result<(), WorkspaceError>` in `crates/notes-peer/src/ffi.rs`. Call it from `WorkspaceSyncCoordinator.updateDisplayName(_:)` alongside `WorkspaceStore.setDisplayName(_:)`.
- **Rationale**: Today `WorkspaceStore.setDisplayName` only writes a local `display-name` file used for ephemeral cursor presence, while `.household.json` retains the original name from group creation or invite issuance. Once Settings shows a top Profile card and `Settings > Group > Members`, any local-only edit would immediately contradict the member's own name in Members. Using `People::put_person` on the existing Loro `PEOPLE_ROOM` document propagates the rename to all peers automatically on the next sync with zero schema changes.
- **Alternatives considered**: Keeping display-name edits local-only (rejected: causes immediate UI contradiction between Profile and Members); exposing full `replace_people_file` over UniFFI (rejected: unnecessary surface area for this milestone).

## Decision 2: Unlinked Onboarding Gate & Post-Unlink Routing

- **Decision**: Gate `SpitiRoot` on `!sync.isLinked && sync.store.folder == nil` to render `OnboardingView` inside a `NavigationStack`. Keep `SpitiApp.unlink(_:)`'s private backup workspace copy intact before switching to the new unlinked `WorkspaceSyncCoordinator`, which causes `SpitiRoot` to transition straight to `OnboardingView`. On Mac (`DevicePlatform.isMac`), include a quiet secondary `Open Local Folder…` button on `OnboardingView` and keep the `Notes Folder` section in Settings.
- **Rationale**: Directly fulfills the owner's decision ("if there is no group linked the app should go through onboarding", "unlinking goes back to onboarding", "keep Notes folder on Mac") while preserving Spec 008's data-safety guarantee (no notes destroyed if unlink fails or needs recovery) and Mac local-folder ergonomics.
- **Alternatives considered**: Presenting onboarding as a non-dismissible sheet over an empty Home screen (rejected: flashes empty Home chrome underneath and weakens first-run polish); deleting local notes on unlink (rejected: violates Constitution Principle IV — Reliable and Reversible Changes).

## Decision 3: Visual Hierarchy & Reusable Native Components

- **Decision**: Model Settings after Apple's iOS Settings and Telegram iOS Settings using native SwiftUI `List` / `Form` with `.insetGrouped` style, `.navigationBarTitleDisplayMode(.large)` on the root Settings screen, a top Profile hero card (`MemberAvatarView` + bold display name + secondary subtitle), colored rounded-square SF Symbol badges (`SettingsIconBadge`), trailing count metadata (`Members  3 >`), and isolated bottom destructive section for `Unlink This [Device]` inside `Settings > Group`.
- **Rationale**: Matches both visual references provided by the user, uses 100% built-in iOS 17.5 SwiftUI primitives (automatic Light/Dark, Dynamic Type, VoiceOver, haptics), and fixes every Severity 3 HIG/usability issue identified in the assessment.
- **Alternatives considered**: Adding Settings as a 4th bottom tab (rejected: user asked to fix the Settings sheet, and Spiti+ intentionally keeps 3 content tabs); custom UIKit table view (rejected: unnecessary complexity over native SwiftUI `Form`/`List`).

## Decision 4: UI Review & Synthetic Fixture Compatibility

- **Decision**: In `DEBUG` simulator/Catalyst review builds (`SpitiApp.makeStore`), pre-link a synthetic group (`"Household"` with member `"Alex"`) for workspace-focused review scenarios (`sample-workspace`, `sidebar-showcase`, `save-failure`) so existing tests open directly into the workspace with a realistic linked Settings state, while adding dedicated `onboarding` and `linked-settings` review scenarios to exercise unlinked onboarding and multi-member Settings directly.
- **Rationale**: Real user builds stay strictly gated on `!sync.isLinked`, while automated UI review tests remain fast, deterministic, and isolated on synthetic data (Constitution Principle V).
- **Alternatives considered**: Rewriting every existing UI test to tap through Create a Group first (rejected: slow and couples unrelated CRM/editor tests to onboarding UI).
