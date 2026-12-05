---

description: "Actionable task list for Household Notes Native UI/UX Conformance"
---

# Tasks: Household Notes Native UI/UX Conformance

**Input**: Design documents from `/specs/004-ios-native-ui-audit/`

**Prerequisites**: `plan.md`, `spec.md`, `research.md`, `data-model.md`, `contracts/ui-conformance.md`, `quickstart.md`

**Tests**: Unit tests for new pure presentation/parsing helpers (`NoteSummary`, `NotesInvite.extract(from:)`) and expanded `HouseholdNotesUIReview` simulator/accessibility review tests are explicitly required by `spec.md` (FR-014, SC-003, SC-004, SC-005).

**Organization**: Tasks are grouped by user story so each increment can be implemented and validated independently.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies on incomplete tasks)
- **[Story]**: Maps to user stories in `spec.md` (`US1`, `US2`, `US3`, `US4`)
- Every task cites exact repository-relative file paths and canonical `data-model.md` fields where applicable.

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Ensure clean presentation helper structure and Xcode project membership readiness.

- [X] T001 Create `NoteSummary` and `NoteSyncIndicator` presentation types implementing `NoteSummary.title`, `NoteSummary.preview`, and `NoteSummary.syncIndicator` per `data-model.md` in `apps/ios/HouseholdNotes/NoteSummary.swift`
- [X] T002 [P] Add `NotesInvite.maxNameUTF8Bytes` and `NotesInvite.extract(from:)` per `data-model.md` in `apps/ios/HouseholdNotes/NotesInvite.swift`
- [X] T003 Regenerate `apps/ios/HouseholdNotes.xcodeproj` via `xcodegen generate --spec apps/ios/project.yml` after adding new Swift source files so target membership stays synchronized with `apps/ios/project.yml`

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Unit tests for presentation/parsing primitives and debug-simulator-only review scenario scaffolding shared across user stories.

- [X] T004 [P] Add unit tests covering `NoteSummary` (trimmed title, `"Untitled"` fallback, preview line extraction, and `waiting` vs. `needsAttention` sync indicators) in `apps/ios/HouseholdNotesTests/NoteSummaryTests.swift`
- [X] T005 [P] Add unit tests covering `NotesInvite.extract(from:)` (direct link, link embedded in message text, trailing punctuation, and invalid/non-invite strings) and `NotesInvite.maxNameUTF8Bytes` in `apps/ios/HouseholdNotesTests/InviteTests.swift`
- [X] T006 Implement `AppLoadState` (per `data-model.md`) and `#if DEBUG && targetEnvironment(simulator)` `UIReviewScenario` routing (`invite-welcome`, `share-invite`, `save-failure`) per `data-model.md` in `apps/ios/HouseholdNotes/HouseholdNotesApp.swift`

**Checkpoint**: Foundational presentation helpers, unit tests, and debug-simulator review routing are in place.

---

## Phase 3: User Story 1 - Start, find, and edit notes with immediate clarity (Priority: P1) 🎯 MVP

**Goal**: Deliver an actionable empty state, trimmed note titles with body previews and blocked-sync status, local note search, auto-focused new notes with placeholder and keyboard Done button, and clear error recovery banners without startup error flashes.

**Independent Test**: Launch on compact iPhone SE simulator with empty store, verify `"Create note"` CTA, enter multi-line text with immediate focus and `"Done"` dismissal, verify title/preview/search on Notes list, and run the synthetic `save-failure` scenario to verify inline recovery banner and Retry.

### Implementation for User Story 1

- [X] T007 [US1] Upgrade startup loading (`ProgressView`) and retryable `"Notes unavailable"` error recovery (using `AppLoadState` from `data-model.md`) in `apps/ios/HouseholdNotes/HouseholdNotesApp.swift`
- [X] T008 [US1] Add `autoFocus`, subtle non-interactive `"Start writing…"` placeholder label, `dismissFocusTrigger`, and `onFocusChange` callbacks while preserving `UITextView` selection/marked-text invariants in `apps/ios/HouseholdNotes/CollaborativeNoteEditor.swift`
- [X] T009 [US1] Upgrade `NotesView` list rows (using `NoteSummary.title`, `NoteSummary.preview`, `NoteSummary.syncIndicator` per `data-model.md`), actionable `ContentUnavailableView` with `"Create note"` CTA, local `.searchable` with `ContentUnavailableView.search`, and creation-failure banner with Retry action in `apps/ios/HouseholdNotes/NotesView.swift`
- [X] T010 [US1] Upgrade `NoteDetail` with new-note `autoFocus`, top-bar `"Done"` keyboard-dismissal button while focused, high-contrast local save-failure recovery banner preserving the draft, and actionable-only sync error visibility in `apps/ios/HouseholdNotes/NotesView.swift`

**Checkpoint**: User Story 1 delivers complete solo note discovery, writing, search, and error recovery on iPhone.

---

## Phase 4: User Story 2 - Read and collaborate comfortably at every text size and appearance (Priority: P1)

**Goal**: Eliminate Dynamic Type avatar clipping and vanished caret name tags in live collaboration, add `+N` collaborator overflow indication, and show high-contrast color-coded participant rows in the People menu.

**Independent Test**: Run `testLiveSelectionWithNativeKeyboard` (with 2 and 3+ synthetic peers) in Light/Standard and Dark/AXXXL on compact iPhone SE simulator; inspect screenshots and confirm `performAccessibilityAudit()` passes with 0 failures.

### Implementation for User Story 2

- [X] T011 [US2] Add `CollaboratorColor.swatchImage(for:)` and update `MarkerOverlay.drawName` to cap caret tag font via `UIFontMetrics` (`maximumPointSize: 18`), add a contrasting collaborator border, truncate gracefully at accessibility sizes, and clamp placement inside the editor viewport in `apps/ios/HouseholdNotes/CollaborativeNoteEditor.swift`
- [X] T012 [US2] Bound toolbar collaborator avatar diameter (`28pt` with clamped inner Dynamic Type), add `+N` overflow badge when `peers.count > 2`, render `"People in note"` `Menu` rows as full-contrast color-swatched items, and support `HOUSEHOLD_NOTES_UI_REVIEW_PEERS` synthetic peer count in `apps/ios/HouseholdNotes/NotesView.swift`

**Checkpoint**: User Story 2 brings live collaboration UI into full compliance with `contracts/editor.md`, Apple HIG Dynamic Type, and Dark Mode legibility.

---

## Phase 5: User Story 3 - Configure display name and onboard household devices without guesswork (Priority: P2)

**Goal**: Restore always-visible labeling and clear interactive button affordance in Settings, make Invite Welcome scrollable with resilient paste feedback and accurate camera restriction handling, and make Share Invite guidance and QR accessibility complete.

**Independent Test**: Exercise Settings (empty, edited, saved, reopened, keyboard submit), Invite Welcome (AXXXL scroll, invalid clipboard paste alert, valid embedded invite link), and Share Invite (empty guidance, >240-byte validation, VoiceOver-labeled QR code) with `performAccessibilityAudit()`.

### Implementation for User Story 3

- [X] T013 [P] [US3] Update `SettingsView` with always-visible primary `"Display name"` label, `.textContentType(.name)` and `.submitLabel(.done)` / `.onSubmit`, high-contrast `.borderedProminent` `"Save name"` button disabled when blank or unchanged, self-clearing `"Name saved"` status on re-edit, and `.sensoryFeedback` haptics in `apps/ios/HouseholdNotes/SettingsView.swift`
- [X] T014 [P] [US3] Update `InviteWelcomeView` (wrap in `ScrollView`, extract invite URLs via `NotesInvite.extract(from:)` per `data-model.md` with clear invalid-paste error callback, handle `.restricted` camera status distinctly) and `ShareInviteView` (contextual guidance, `NotesInvite.maxNameUTF8Bytes` validation per `data-model.md`, `.submitLabel(.done)`, and VoiceOver-exposed `Image(code, scale: 1, label:)` for `InviteQRCode`) in `apps/ios/HouseholdNotes/InviteViews.swift`
- [X] T015 [US3] Update device-agnostic `"This device is already set up."` invite message and invalid-paste alert wiring in `apps/ios/HouseholdNotes/HouseholdNotesApp.swift`

**Checkpoint**: User Story 3 delivers clear, accessible Settings and Invite flows across standard and largest Dynamic Type sizes.

---

## Phase 6: User Story 4 - Navigate naturally across phone and tablet with native ergonomics and verified review coverage (Priority: P3)

**Goal**: Add adaptive two-column iPad split navigation, hardware keyboard shortcuts (`⌘N`, `⌘,`), subtle tactile confirmations, and comprehensive synthetic simulator UI review tests covering all flows and appearances on phone and tablet.

**Independent Test**: Run `HouseholdNotesTests` and `HouseholdNotesUIReview` on disposable iPhone SE (3rd gen) and iPad simulators in Light/Standard and Dark/AXXXL; visually inspect all exported screenshots.

### Implementation for User Story 4

- [X] T016 [US4] Implement adaptive `NavigationSplitView` for `.regular` horizontal size class (with `"Select a note"` detail placeholder and `.id(selectedID)` detail isolation) while preserving `NavigationStack` on `.compact`, plus `.keyboardShortcut("n", modifiers: .command)`, `.keyboardShortcut(",", modifiers: .command)`, and subtle `.sensoryFeedback` haptics in `apps/ios/HouseholdNotes/NotesView.swift`
- [X] T017 [US4] Expand `NotesWorkflowTests` to cover search filtering, empty-state `"Create note"` flow, `performAccessibilityAudit()` on live collaboration (including 3-peer `+1` overflow), synthetic `invite-welcome` (scroll + accessibility audit), synthetic `share-invite` (QR accessibility label + audit), synthetic `save-failure` recovery banner + Retry, and adaptive iPad split-view navigation in `apps/ios/HouseholdNotesUIReviewTests/NotesWorkflowTests.swift`

**Checkpoint**: All four user stories are implemented and backed by automated unit, UI, and accessibility tests.

---

## Phase 7: Polish & Cross-Cutting Concerns

**Purpose**: Documentation alignment, project regeneration verification, multi-simulator visual & accessibility verification, and cleanup.

- [X] T018 [P] Update `apps/ios/DESIGN.md` to document the expanded synthetic UI review scenarios (`invite-welcome`, `share-invite`, `save-failure`, `HOUSEHOLD_NOTES_UI_REVIEW_PEERS`) and adaptive iPad split-view pattern
- [X] T019 Run `xcodegen generate --spec apps/ios/project.yml` and verify `HouseholdNotes` unit tests pass (`xcodebuild test -scheme HouseholdNotes`) on disposable iPhone SE simulator
- [X] T020 Run `HouseholdNotesUIReview` in Light/Standard and Dark/AXXXL on disposable compact iPhone SE simulator and on a disposable iPad simulator per `specs/004-ios-native-ui-audit/quickstart.md`, export and visually inspect actual screenshots, and confirm 0 unexempted accessibility audit failures
- [X] T021 Re-score UX Heuristics and iOS HIG Design against post-fix screenshots/code (verifying SC-001 ≥9/10 and SC-002 ≥9/10), clean up disposable audit simulators and temporary `build/ui-audit-*` directories, and confirm the paired `Household Notes UI Review` simulator (`897C4EFA-925B-49D4-BB94-584D5D20D620`) remains untouched

---

## Dependencies & Execution Order

### Phase Dependencies

- **Phase 1 (Setup)**: Starts immediately (`T001` and `T002` in parallel, then `T003` `xcodegen`).
- **Phase 2 (Foundational)**: Depends on Phase 1 (`T004`, `T005`, `T006` in parallel).
- **Phase 3 (US1)**, **Phase 4 (US2)**, **Phase 5 (US3)**: Depend on Phase 2; `T013` (`SettingsView.swift`) and `T014` (`InviteViews.swift`) are parallelizable with `NotesView.swift` / `CollaborativeNoteEditor.swift` work.
- **Phase 6 (US4)**: `T016` builds on `NotesView.swift` after `T009`, `T010`, `T012`; `T017` runs after `T006`–`T016`.
- **Phase 7 (Polish & Verification)**: Depends on all implementation tasks `T001`–`T017`.

### Parallel Opportunities

- `T001` (`NoteSummary.swift`) + `T002` (`NotesInvite.swift`)
- `T004` (`NoteSummaryTests.swift`) + `T005` (`InviteTests.swift`) + `T006` (`HouseholdNotesApp.swift`)
- `T013` (`SettingsView.swift`) + `T014` (`InviteViews.swift`) alongside `T008`/`T011` (`CollaborativeNoteEditor.swift`)

### Implementation Strategy

1. Build foundational helpers and unit tests (`T001`–`T006`).
2. Complete P1 stories (`US1` + `US2`: `T007`–`T012`) to fix all core writing and live-collaboration AXXXL defects.
3. Complete P2 story (`US3`: `T013`–`T015`) for Settings and Invite flows.
4. Complete P3 story (`US4`: `T016`–`T017`) for iPad split view, keyboard shortcuts, haptics, and expanded UI review tests.
5. Run full multi-simulator + accessibility + screenshot inspection verification (`T018`–`T021`), then run `$speckit-converge`.
