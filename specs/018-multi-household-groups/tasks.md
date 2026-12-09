---

description: "Actionable task list for 018-multi-household-groups (Multi-Household Groups & Switching)"
---

# Tasks: Multi-Household Groups & Switching

**Input**: Design documents from `/specs/018-multi-household-groups/`

**Prerequisites**: `plan.md`, `spec.md`, `research.md`, `data-model.md`, `contracts/multi-household-contract.md`, `quickstart.md`

**Organization**: Tasks are grouped by foundational peer/storage infrastructure first, then by user story (`US1`–`US4`) in priority order, followed by cross-cutting verification and documentation polish.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies on incomplete tasks)
- **[Story]**: User story label (`[US1]`, `[US2]`, `[US3]`, `[US4]`)

---

## Phase 1: Foundational — Rust `notes-peer` Group Identity, Rename & UniFFI

**Purpose**: Enable group renaming without breaking peer sync/presence and expose group identity & invite inspection over UniFFI.

- [X] T001 Implement `group::rename_group` validating `Group.name` while preserving immutable `Group.id` per `data-model.md` (`Group.id`, `Group.name`) in `crates/notes-peer/src/group.rs`
- [X] T002 Update `GroupMobile` to add `rename_group` and compare group authorization/sync/presence strictly by immutable `Group.id` (`group_id: Uuid`) per `data-model.md` (`Group.id`) in `crates/notes-peer/src/group_mobile.rs`
- [X] T003 Export `PeerInviteInfo` (`PeerInviteInfo.group_id`, `PeerInviteInfo.group_name` per `data-model.md`), `inspect_invite(token:)`, `LocalNotes::group_id`, and `LocalNotes::rename_group` per `contracts/multi-household-contract.md` in `crates/notes-peer/src/ffi.rs`
- [X] T004 Add Rust unit and live-peer sync-across-rename tests (including non-member/invalid-label rejection and `inspect_invite` validation) in `crates/notes-peer/tests/groups.rs` and `crates/notes-peer/src/group_mobile.rs`
- [X] T005 Run `cargo test -p notes-peer` and `cargo test -p notes-backend`, then rebuild UniFFI Swift bindings and XCFramework via `apps/ios/scripts/build-notes-peer.sh`

**Checkpoint**: Rust tests pass and regenerated `NotesPeer` Swift package exposes `PeerInviteInfo`, `inspectInvite`, `LocalNotes.groupId()`, and `LocalNotes.renameGroup(name:)`.

---

## Phase 2: Foundational — Swift Local Registry & Cache Isolation

**Purpose**: Establish atomic `groups.json` persistence, zero-migration legacy auto-seeding, and cross-group `WorkspaceMedia` cache isolation before wiring UI stories.

- [X] T006 [P] Create `WorkspaceLocation`, `JoinedGroupEntry` (`JoinedGroupEntry.location`, `JoinedGroupEntry.groupID`, `JoinedGroupEntry.name`, `JoinedGroupEntry.memberCount`, `JoinedGroupEntry.lastActiveAt` per `data-model.md`), and `GroupRegistryStore` (`GroupRegistry.schemaVersion`, `GroupRegistry.groups` per `data-model.md`) with atomic persistence, legacy single-group auto-seeding, alphabetical sorting, and post-unlink fallback selection in `apps/ios/Spiti/GroupRegistry.swift`
- [X] T007 [P] Update `WorkspaceMedia` to namespace image cache keys by workspace storage identifier and add `clearAllCache()` per `data-model.md` Cache Isolation Invariant in `apps/ios/Spiti/WorkspaceMedia.swift`
- [X] T008 Update `WorkspaceStore` to expose `groupID`, `cacheNamespace`, and `didUpdateGroupMetadata` callback, and pass `cacheNamespace` to `WorkspaceMedia` in `apps/ios/Spiti/WorkspaceStore.swift`
- [X] T009 Update `WorkspaceSyncCoordinator` to add `renameGroup(_:)` validating `Group.name` per `data-model.md` (`Group.name`), persisting via `LocalNotes.renameGroup(name:)`, reloading `WorkspaceStore`, and waking peers in `apps/ios/Spiti/WorkspaceSyncCoordinator.swift`

**Checkpoint**: Local group registry, cache namespacing, and coordinator rename hooks compile cleanly and are ready for UI stories.

---

## Phase 3: User Story 1 — List Joined Groups & Switch Active Household from Settings (Priority: P1) 🎯 MVP

**Goal**: Display all joined groups in Settings with clear non-color-only active distinction and switch immediately to any inactive group (online or offline) with full isolation and draft protection.

**Independent Test**: Seed two joined groups with distinct notes/contacts/photos, open Settings, tap the inactive group, and verify Settings dismisses and the workspace shows only the newly selected group's content with zero bleed.

- [X] T010 [US1] Wire `GroupRegistryStore`, legacy startup auto-seeding, live metadata sync (`didUpdateGroupMetadata`), draft-guarded `switchGroup(to:)`, `WorkspaceMedia.clearAllCache()`, and Mac local-folder coexistence in `apps/ios/Spiti/SpitiApp.swift`
- [X] T011 [US1] Thread `joinedGroups`, `activeGroupLocation`, and group actions (`switchGroup`, `createGroup`, `joinGroup`, `renameGroup`) through `WorkspaceRootView` into `SettingsView` in `apps/ios/Spiti/WorkspaceViews.swift`
- [X] T012 [US1] Update `SettingsView` `Groups` section to render all joined groups sorted alphabetically, with active `NavigationLink` (`Active · N members`, `accessibilityIdentifier("settings-group-row")`) and inactive switch `Button` (`N members`, selection haptic, draft-error alert, dismiss on switch) per `contracts/multi-household-contract.md` in `apps/ios/Spiti/SettingsView.swift`

**Checkpoint**: User Story 1 is independently functional — existing single-group installs auto-register and multi-group switching works online and offline.

---

## Phase 4: User Story 2 — Create or Join Additional Groups from Settings & External Invites (Priority: P1)

**Goal**: Let linked users tap `+` beside the `Groups` header in Settings to create or join another household without unlinking, and handle incoming external invite links with confirmation and duplicate-join detection.

**Independent Test**: While active in Group A, tap `+` → `Create a Group` in Settings to create Group B, verify both appear in Settings; repeat with `Join a Group` and external invite links (new group confirmation + already-joined detection + failed-join cleanup).

- [X] T013 [P] [US2] Add optional `onCreated` callback to `CreateGroupView` so Settings navigation dismisses cleanly on creation in `apps/ios/Spiti/OnboardingView.swift`
- [X] T014 [US2] Add the trailing `+` native `Menu` (`Create a Group`, `Join a Group`, `accessibilityIdentifier("settings-add-group-button")`) to the `Groups` section header and push `CreateGroupView` / `InviteWelcomeView` inside Settings' `NavigationStack` per `contracts/multi-household-contract.md` in `apps/ios/Spiti/SettingsView.swift`
- [X] T015 [US2] Update `SpitiApp` and `SpitiRoot` for multi-group `createGroup` / `joinGroup` (draft guard, `groupID` duplicate check via `inspectInvite`, orphan workspace cleanup on error, preserving previous groups) and external invite link confirmation / switch-to-existing alerts per `contracts/multi-household-contract.md` in `apps/ios/Spiti/SpitiApp.swift`

**Checkpoint**: Linked users can create or join additional groups seamlessly from Settings `+` and external invite links without unlinking or leaving orphan workspaces.

---

## Phase 5: User Story 3 — Configure Active Group Settings (Rename, Members, Multi-Group Unlink) (Priority: P1)

**Goal**: Tapping the active group opens Group Settings where users can rename the group (replicated to peers), manage/invite members, and unlink that group (falling back to another joined group when one remains, or Onboarding when unlinking the last group).

**Independent Test**: Open active Group Settings, rename the group and verify immediate local + Settings update, verify Members & Invite still work, unlink one of two groups to verify direct switch to the remaining group, and unlink the last group to verify return to Onboarding.

- [X] T016 [US3] Add the inline editable `Group Name` section (validation, keyboard submit, conditional toolbar `Save` button, approval-required disable state) and dynamic multi-group vs last-group unlink copy to `GroupSettingsView` per `contracts/multi-household-contract.md` in `apps/ios/Spiti/SettingsView.swift`
- [X] T017 [US3] Update `SpitiApp.unlink(_:)` to remove the unlinked entry from `GroupRegistryStore` after preserving its offline backup and immediately activate the fallback remaining group when any joined groups remain (or Onboarding when none remain) per `data-model.md` in `apps/ios/Spiti/SpitiApp.swift`

**Checkpoint**: Active group renaming, member management, and multi-group unlink fallback work end-to-end.

---

## Phase 6: User Story 4 — Orientation, Isolation & Verification (Priority: P2)

**Goal**: Keep multi-household orientation clear on iPad/Mac, guarantee zero media/state bleed, update design documentation, and verify with unit tests and Light/Dark/AXXXL simulator accessibility audits.

- [X] T018 [P] [US4] Update Mac/iPad sidebar navigation title to `store.groupName ?? "Spiti+"` in `apps/ios/Spiti/WorkspaceSplitView.swift`
- [X] T019 [P] [US4] Update `apps/ios/DESIGN.md` to reflect the multi-household `Groups` section (`+` menu, active vs inactive rows), editable `Group Name` in `GroupSettingsView`, multi-group unlink fallback, and sidebar active group title
- [X] T020 [P] [US4] Add unit tests for `GroupRegistryStore` (persistence, legacy auto-seeding, alphabetical sorting, post-unlink fallback), `WorkspaceMedia` cross-group cache isolation, `inspectInvite`, and group rename in `apps/ios/SpitiTests/MultiHouseholdTests.swift` and `apps/ios/SpitiTests/SettingsTests.swift`
- [X] T021 [US4] Add multi-household switching, Settings `+` Create/Join, Group Settings rename, and multi-group unlink UI + `performAccessibilityAudit()` test scenario in `apps/ios/SpitiApp.swift` (review scenario if needed) and `apps/ios/SpitiUIReviewTests/BlockWorkspaceWorkflowTests.swift`
- [X] T022 [US4] Regenerate `apps/ios/Spiti.xcodeproj` via `xcodegen generate --spec apps/ios/project.yml`, run `SpitiTests` and `SpitiUIReview` in Light/Standard and Dark/Accessibility-XXXL, inspect captured screenshots, and verify Mac Catalyst build per `quickstart.md`

---

## Dependencies & Execution Order

- **Phase 1 (Rust `notes-peer`)** blocks **Phase 2** (`WorkspaceStore.groupID`, `WorkspaceSyncCoordinator.renameGroup`, `inspectInvite`).
- **Phase 2 (Swift Registry & Cache)** blocks **Phase 3–5**.
- **Phase 3 (US1)** establishes the `Groups` list and switching foundation used by **Phase 4 (US2)** and **Phase 5 (US3)**.
- **Phase 6 (US4)** completes orientation, docs, automated tests, and full simulator + Mac Catalyst verification.

## Implementation Strategy

Execute Phases 1 through 6 sequentially with parallel batches where marked `[P]`, verifying Rust tests after Phase 1, Swift compilation after Phase 2–5, and full unit + Light/Dark/AXXXL UI review + Mac Catalyst build in Phase 6 before committing and deploying to iPhone and Mac.
