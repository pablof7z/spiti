# Tasks: Spiti+ iOS Onboarding & Settings Redesign

**Input**: Design documents from `/specs/011-ios-onboarding-and-settings/`
**Prerequisites**: plan.md, spec.md, research.md, data-model.md, quickstart.md

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (US1, US2, US3, US4)
- Include exact file paths in descriptions

## Phase 1: Setup & Foundational (Rust Synced Display Name & Shared Platform Helper)

**Purpose**: Enable synced display-name updates in `notes-peer`, rebuild the Swift XCFramework, and provide accurate device-class helpers (`iPhone` / `iPad` / `Mac`).

- [X] T001 Add `group::rename_person` validating `HouseholdMember.name` constraints per `specs/011-ios-onboarding-and-settings/data-model.md` (`HouseholdMember.name`) in `crates/notes-peer/src/group.rs`
- [X] T002 Add `GroupMobile::set_display_name` and multi-peer replication unit test verifying synced rename across peers in `crates/notes-peer/src/group_mobile.rs`
- [X] T003 Export `LocalNotes::set_display_name(name: String)` over UniFFI in `crates/notes-peer/src/ffi.rs`
- [X] T004 Run `cargo test --locked --workspace` and rebuild `NotesPeer` Swift package & XCFramework via `apps/ios/scripts/build-notes-peer.sh`
- [X] T005 [P] Create `DevicePlatform` helper providing accurate `isMac` and `deviceName` (`iPhone` / `iPad` / `Mac`) in `apps/ios/Spiti/DevicePlatform.swift`
- [X] T006 [P] Add `WorkspaceSyncCoordinator.updateDisplayName(_:)` following `DisplayNameUpdate` in `specs/011-ios-onboarding-and-settings/data-model.md` (local store + `LocalNotes.setDisplayName` + reload + live presence refresh + sync wakeup) in `apps/ios/Spiti/WorkspaceSyncCoordinator.swift`

**Checkpoint**: Rust synced rename tested and packaged; Swift coordinator and device platform helper ready.

---

## Phase 2: User Story 1 - Dedicated Group Onboarding & Post-Unlink Routing (Priority: P1) 🎯 MVP

**Goal**: Unlinked launches (and post-unlink devices) present a dedicated, uncluttered Create-or-Join onboarding screen (with Mac-only secondary local-folder option), transitioning cleanly into the workspace on Create or Join.

**Independent Test**: Fresh launch opens directly to Onboarding with Create a Group and Join a Group; Create enters the workspace; Unlink returns directly to Onboarding.

- [X] T007 [P] [US1] Create `OnboardingView` and `CreateGroupView` enforcing `HouseholdGroup.name` and `HouseholdMember.name` constraints per `specs/011-ios-onboarding-and-settings/data-model.md` (plus Mac-only secondary `Open Local Folder…`) in `apps/ios/Spiti/OnboardingView.swift`
- [X] T008 [US1] Gate `SpitiRoot` on `DeviceLinkState` (`!sync.isLinked && sync.store.folder == nil`) per `specs/011-ios-onboarding-and-settings/data-model.md` to show `OnboardingView`, handle incoming invite links cleanly across linked/unlinked states, and add `onboarding` / `linked-settings` review scenarios plus pre-linked workspace review fixtures in `apps/ios/Spiti/SpitiApp.swift`
- [X] T009 [US1] Simplify `WorkspaceRootView` to remove unlinked `joinGroup`/`createGroup` Settings plumbing in `apps/ios/Spiti/WorkspaceViews.swift`

**Checkpoint**: Dedicated onboarding renders on unlinked launch and after unlinking; Mac local folder users remain unblocked.

---

## Phase 3: User Story 2 & User Story 3 - Native Settings Hierarchy, Synced Profile & `Settings > Group > Members` (Priority: P1)

**Goal**: Redesign Settings after Apple iOS Settings and Telegram iOS: Profile hero card -> Edit Profile (synced), Group row + count -> Group -> Members (avatars, `You` badge, disambiguation, Invite Member), isolated bottom Unlink, zero `Create a Group`, zero `Notes folder` on iOS (kept on Mac).

**Independent Test**: Open Settings on a linked device; verify Profile hero card, Edit Profile syncs name to both Profile and Members, Group drills to Members with Invite Member, Unlink is isolated at bottom of Group, and `Create a Group` / iOS `Notes folder` are absent.

- [X] T010 [P] [US2] Redesign `SettingsView` with `SettingsIconBadge`, `MemberAvatarView` (`HouseholdMember.avatarInitials`, `HouseholdMember.avatarColor` per `specs/011-ios-onboarding-and-settings/data-model.md`), top Profile hero card, `ProfileSettingsView` (`DisplayNameUpdate`), and Mac-only `Notes Folder` section (removing `Create a Group` everywhere and `Notes Folder` on iOS) in `apps/ios/Spiti/SettingsView.swift`
- [X] T011 [US3] Implement `GroupSettingsView` (`Settings > Group` with Members row + count and isolated bottom destructive `Unlink This [Device]`) and `GroupMembersView` (`Settings > Group > Members` with sorted member rows, `You` indicator, name disambiguation, and `Invite Member` entry) in `apps/ios/Spiti/SettingsView.swift`
- [X] T012 [P] [US3] Update `ShareInviteView` title to `"Invite Member"`, add `"Copy Invite Link"` alongside `ShareLink`, and polish QR card presentation in `apps/ios/Spiti/InviteViews.swift`
- [X] T013 [US2] Regenerate Xcode project via `xcodegen generate --spec apps/ios/project.yml` so new Swift source files are included in `apps/ios/Spiti.xcodeproj/project.pbxproj`

**Checkpoint**: Full Onboarding + Settings + Profile + Group + Members + Invite + Unlink flow builds cleanly on iOS and Mac Catalyst.

---

## Phase 4: User Story 4 - Unit Tests, Simulator UI Review & Polish (Priority: P2)

**Goal**: Verify Light Mode, Dark Mode, Dynamic Type up to AXXXL, VoiceOver accessibility audits, unit tests, Mac Catalyst build, and update native UI design documentation.

**Independent Test**: Run `SpitiTests`, `SpitiUIReview` in Light/Standard and Dark/AXXXL, inspect exported screenshots, and verify Mac Catalyst build passes.

- [X] T014 [P] [US2] Update `apps/ios/SpitiTests/SettingsTests.swift` to verify `updateDisplayName` updates both local `displayName` and the synced `HouseholdRoster` member name
- [X] T015 [P] [US4] Update `apps/ios/SpitiUIReviewTests/BlockWorkspaceWorkflowTests.swift` to verify full Onboarding → Create Group → Settings (no `Create a Group`, no `Notes folder` on iOS) → Edit Profile (synced to Members) → Group → Members → Invite Member → Unlink → Onboarding flow with screenshots and accessibility audits
- [X] T016 [P] [US4] Update `apps/ios/DESIGN.md` to document the dedicated Onboarding and redesigned Settings / Group / Members patterns
- [X] T017 [US4] Run `SpitiTests`, `SpitiUIReview` (Light/Standard + Dark/AXXXL), export & inspect screenshots visually, verify Mac Catalyst build, and restore simulator defaults per `specs/011-ios-onboarding-and-settings/quickstart.md`

---

## Dependencies & Execution Order

- **Phase 1 (T001–T006)**: T001 → T002 → T003 → T004 sequentially; T005 & T006 can run in parallel once T004 finishes.
- **Phase 2 (T007–T009)**: Depends on Phase 1; T007 can run alongside T010/T012; T008–T009 integrate Onboarding into `SpitiApp` and `WorkspaceViews`.
- **Phase 3 (T010–T013)**: Depends on Phase 1; T013 (`xcodegen`) runs after new Swift files exist.
- **Phase 4 (T014–T017)**: Depends on Phases 2–3; T014–T016 run in parallel, followed by T017 end-to-end verification.
