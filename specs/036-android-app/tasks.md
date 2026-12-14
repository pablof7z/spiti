---

description: "Actionable, dependency-ordered task list for the compatible Spiti+ Android app"
---

# Tasks: Compatible Android App (Spiti+)

**Input**: Design documents from `/specs/036-android-app/`

**Prerequisites**: `plan.md`, `spec.md`, `research.md`, `data-model.md`, `quickstart.md`, `contracts/uniffi-notes-peer.md`, `contracts/workspace-file-formats.md`, `contracts/household-agent-api.md`, `contracts/feature-parity-and-verification.md`

**Tests**: Required by `plan.md` and `contracts/feature-parity-and-verification.md` (5-layer verification stack: L1 shared golden corpus on Swift + JVM Kotlin, L2 Android guardrails + CI, L3 native `notes-peer` instrumented tests on M1 `Spiti_Pixel_8_API_35`, L4 Compose UI + visual review on M1 emulator + Daylight DC-1, L5 automated cross-platform iOS Simulator ↔ Android Emulator ↔ backend E2E).

**Organization**: Tasks are grouped by user story and aligned with milestones M0–M5 so each story is an independently testable, verifiable increment.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies on incomplete tasks)
- **[Story]**: User story label (`[US1]`–`[US4]`), required only for user story phases
- Exact file paths are included in every task

---

## Phase 1: Setup (M0 — Shared Rust Core, Gradle Scaffold & Guardrails)

**Purpose**: Enable Android `cdylib` + JNI DNS in `crates/notes-peer`, scaffold the 3-module Gradle project under `apps/android/`, and install L2 guardrails and CI before feature code starts.

- [X] T001 Add `"cdylib"` to `crate-type` in `crates/notes-peer/Cargo.toml` so `cargo-ndk` emits `libnotes_peer.so` without breaking existing `rlib`/`staticlib` iOS builds
- [X] T002 Wire Android JNI context initialization (`iroh::dns::install_android_jni_context` / `ndk_context` via `JNI_OnLoad` or explicit Android DNS fallback) in `crates/notes-peer/src/transport.rs` per `contracts/uniffi-notes-peer.md`
- [X] T003 [P] Create 3-module Gradle Kotlin DSL scaffold (`:core-peer`, `:core-domain`, `:app`) with Kotlin 2.3, Compose BOM, Material 3, Coroutines, Serialization, JNA, OkHttp, Coil, CameraX, ML Kit Barcode, and ZXing in `apps/android/settings.gradle.kts`, `apps/android/build.gradle.kts`, `apps/android/gradle/libs.versions.toml`, and `apps/android/gradlew`
- [X] T004 [P] Create `apps/android/scripts/build-notes-peer.sh` to resolve valid `ANDROID_HOME` (falling back to `/opt/homebrew/share/android-commandlinetools`), run `cargo ndk -t arm64-v8a -t x86_64 -P 29 build --release --locked -p notes-peer --lib`, copy only `libnotes_peer.so` into `apps/android/core-peer/src/main/jniLibs/<abi>/`, and generate Kotlin bindings via `notes-peer-bindgen --language kotlin`
- [X] T005 [P] Create `apps/android/scripts/check-android-guardrails.py` enforcing Layer 2 rules (single hashtag parser, `android:allowBackup="false"` + `data_extraction_rules.xml`, no `auto_hide_properties` via `pathSettings`, `libnotes_peer.so`-only `jniLibs`, mandatory `interruptSyncWait()`/`interruptPresenceWait()`, no secret/body logging)
- [X] T006 [P] Add `android-guardrails` and `android-core-and-build` CI jobs to `.github/workflows/notes-peer.yml`
- [X] T007 [P] Configure Android app manifest (`android:allowBackup="false"`, `spiti://` custom scheme + `https://notes.f7z.io/{invite,pair}` App Links intent filters, `FileProvider`) in `apps/android/app/src/main/AndroidManifest.xml`, `apps/android/app/src/main/res/xml/data_extraction_rules.xml`, and `apps/android/app/src/main/res/xml/file_paths.xml`

---

## Phase 2: Foundational (M0/M1 — Native Peer Layer, Pure Domain Core & Shared Golden Corpus)

**Purpose**: Build and prove the blocking native FFI layer (`:core-peer`) and pure JVM domain layer (`:core-domain`) against a shared cross-platform golden corpus (`tests/fixtures/`) run by both Swift and Kotlin.

**⚠️ CRITICAL**: No user story UI work can begin until this phase passes L1, L2, and L3 gates on M1.

### Shared Golden Corpus & Native Core Tests (Write & Verify First)

- [X] T008 [P] Export shared cross-platform golden fixture corpus from `apps/ios/SpitiTests/` into `tests/fixtures/{frontmatter,markdown,settings,views,agent}/` covering YAML round-trip, `due`/`date`/`date-range`, `lock`/`locked_by` roster refs, segmented codec & subtree checklist sinking, hashtags, `.settings.json` `SavedView` `_0`-wrapped AST, todos, calendar/ICS, contacts, unseen-change move-hash transfer, and Agent Ed25519 signing/SSE streams
- [X] T009 [P] Add Swift golden corpus verification test loading `tests/fixtures/` in `apps/ios/SpitiTests/CrossPlatformFixturesTests.swift` so iOS and Android validate identical fixtures
- [X] T010 [P] Create Layer 3 native instrumented test `apps/android/core-peer/src/androidTest/kotlin/io/f7z/spiti/peer/NotesPeerAndroidInstrumentedTest.kt` proving `libnotes_peer.so` JNA load, app-private SQLite WAL, loopback sync/assets/presence, `DevicePairingHost` ↔ `pairWithDevice`, `removeDevice(null, endpoint)`, and Android JNI DNS

### `:core-peer` Implementation

- [X] T011 Implement `LocalStorageLayout` in `apps/android/core-peer/src/main/kotlin/io/f7z/spiti/peer/LocalStorageLayout.kt` managing `context.filesDir/spiti/` files (`device-identity.json`, `groups.json`, `profile.json`, `profile-avatar.jpg`, `local-settings.json`, per-group `workspace.sqlite`, `seen-versions.json`, `personal-views.json`, `recent-searches.json`) per `data-model.md` (`DeviceIdentity.device_id`, `DeviceIdentity.device_name`, `DeviceIdentity.device_class`, `GroupRegistry`, `UserProfile`)
- [X] T012 Implement `WorkspaceSyncCoordinator` in `apps/android/core-peer/src/main/kotlin/io/f7z/spiti/peer/WorkspaceSyncCoordinator.kt` bound to `ProcessLifecycleOwner` with `Mutex`-serialized `startSync()`/`startPresence()`/`pause()`, `Dispatchers.IO` wrappers, and mandatory `interruptSyncWait()`/`interruptPresenceWait()` on cancellation per `data-model.md` (`PeerSyncSnapshot.phase`, `PeerPresence.editing`) and `contracts/uniffi-notes-peer.md`
- [X] T013 [P] Implement `DevicePairingClient` in `apps/android/core-peer/src/main/kotlin/io/f7z/spiti/peer/DevicePairingClient.kt` wrapping `DevicePairingHost`, `pairWithDevice`, `linkedDevicesAtStatePath`, and `removeDeviceAtStatePath` with nullable `String?` parameters (`null`, never `""`) per `data-model.md` (`PeerDevice.endpoint`, `PeerDevice.deviceId`, `PeerDevice.deviceName`, `PeerDevice.deviceClass`, `PairingTransferResult`)

### `:core-domain` Pure Kotlin Implementation (Zero Android Framework Deps)

- [X] T014 [P] Implement `NoteDocument` and `WorkspaceDateRange` in `apps/android/core-domain/src/main/kotlin/io/f7z/spiti/domain/markdown/NoteDocument.kt` with line-preserving YAML frontmatter, reserved keys, strict `due` (`YYYY-MM-DD`), all-day `date`, timed/range `date-range`, `[@Name](household-member:<uuid>)` roster references for `Created by`/`Assigned to`/`locked_by`, UUID-first unlock checks, and inline `Key: value` promotion per `data-model.md` (`NoteDocument.frontmatterLines`, `NoteDocument.properties`, `WorkspaceDateRange.startDate`, `WorkspaceDateRange.startTime`, `WorkspaceDateRange.endDate`, `WorkspaceDateRange.endTime`)
- [X] T015 [P] Implement `NoteMarkdown`, `WorkspaceHashtags`, `SegmentedDocumentCodec`, and `LiveCollaboration` in `apps/android/core-domain/src/main/kotlin/io/f7z/spiti/domain/markdown/SegmentedDocumentCodec.kt`, `apps/android/core-domain/src/main/kotlin/io/f7z/spiti/domain/markdown/WorkspaceHashtags.kt`, and `apps/android/core-domain/src/main/kotlin/io/f7z/spiti/domain/markdown/LiveCollaboration.kt` with lossless round-trip, parent-subtree checklist sinking, `WorkspaceHashtags.spans(in:)` vs `MarkdownBlocks` parity, wikilinks, `@mentions`, and UTF-16 splice/cursor projection per `data-model.md` (`SegmentedDocument.segments`, `SegmentedEditorState.mode`)
- [X] T016 [P] Implement `WorkspacePath`, `WorkspaceScope`, `WorkspaceIndex`, `WorkspaceSidebarTree`, `SeenChangeStore`, `NoteChangesModel`, and `HouseholdRoster` in `apps/android/core-domain/src/main/kotlin/io/f7z/spiti/domain/workspace/` (Option A companion dir, directory-relative asset links `assets/...` vs `../assets/...`, `seen-versions.json` post-initial-sync bootstrap & non-empty BLAKE3 move transfer, line diff hunks, `Agent · <session>` resolution, presence deduplication) per `data-model.md` (`PeerNote.path`, `PeerNote.contentHash`, `PeerNote.remoteVersion`, `PeerNoteChange`, `PeerAsset.path`, `PeerAsset.bytes`, `PeerPerson.detail`, `PeerPerson.active`, `PeerPerson.avatar`, `SeenVersions`)
- [X] T017 [P] Implement `LayeredSettings`, `SavedViewModels`, `SavedViewEvaluator`, `TodosModel`, `CalendarModel`, `CalendarEventCreationModel`, `IcsExporter`, `ContactRecordMapper`, `QuickOpenModel`, and `NotesInviteLinkParser` in `apps/android/core-domain/src/main/kotlin/io/f7z/spiti/domain/views/` and `apps/android/core-domain/src/main/kotlin/io/f7z/spiti/domain/invites/NotesInviteLinkParser.kt` matching exact iOS Codable `.settings.json` `SavedView` `_0`-wrapped filter AST, unknown-key preservation, `current_user`/`unassigned` tokens, and `spiti://` + `https://notes.f7z.io/` link parsing per `data-model.md` (`SettingsNode.appearance`, `SettingsNode.saved_views`, `SettingsNode.saved_views_seeded`, `SavedView`, `TodoItem`, `PendingSubNote`, `CalendarItem`, `ContactRecord`, `PersonalViews`, `RecentSearches`)
- [X] T018 [P] Implement `AgentAuthSigner`, `AgentModels`, and `AgentSseParser` in `apps/android/core-domain/src/main/kotlin/io/f7z/spiti/domain/agent/` signing canonical `spiti-agent-v1` payloads with route path starting at `/v1/...` (excluding `/agent` prefix) and parsing all 7 SSE event types per `contracts/household-agent-api.md`
- [X] T019 Implement JVM golden parity test suite in `apps/android/core-domain/src/test/kotlin/io/f7z/spiti/domain/` running every fixture in `tests/fixtures/` and verify L1 (`:core-domain:testDebugUnitTest` + Swift `CrossPlatformFixturesTests`), L2 (`check-android-guardrails.py`), and L3 (`:core-peer:connectedDebugAndroidTest` on M1 `Spiti_Pixel_8_API_35`) all pass

**Checkpoint**: Foundation verified (L1 + L2 + L3 green on M1) — user story UI implementation can now proceed cleanly.

---

## Phase 3: User Story 1 — Cross-Platform Group Join, Multi-Device Pairing & Unified Shell (Priority: P1) 🎯 MVP

**Goal**: Android users can create or join a Spiti+ household group via QR/link, pair an existing iOS/Android device with full group/profile/avatar transfer, revoke members or devices, and navigate their synced workspace in an idiomatic Material 3 drawer (phone) or two-pane split layout (tablet/Daylight DC-1).

**Independent Test**: On M1, run `:app:connectedDebugAndroidTest` for onboarding/navigation and execute E2E-1 + E2E-6 between iOS Simulator and Android Emulator (`Spiti_Pixel_8_API_35`).

### Tests & Backend Prerequisites for User Story 1

- [ ] T020 [P] [US1] Write Compose UI tests for onboarding, QR/link join, group switcher, drawer/split shell, and device pairing/revocation in `apps/android/app/src/androidTest/kotlin/io/f7z/spiti/OnboardingAndShellUiTest.kt`
- [ ] T021 [P] [US1] Update `apps/backend/deploy/notes.f7z.io.caddy`, `apps/backend/deploy/invite/invite.js`, and add `apps/backend/deploy/invite/.well-known/assetlinks.json` so `notes.f7z.io` serves `/pair`, `/.well-known/assetlinks.json`, and `/agent/*` (stripping `/agent` before proxying to `127.0.0.1:3420`)
- [ ] T022 [P] [US1] Add `"android"` and `"android-tablet"` icon mapping in `apps/ios/Spiti/DeviceIdentity.swift` so iOS displays accurate device icons for paired Android devices

### Implementation for User Story 1

- [ ] T023 [US1] Implement `WorkspaceStore` and `SpitiApplication` in `apps/android/app/src/main/kotlin/io/f7z/spiti/state/WorkspaceStore.kt` and `apps/android/app/src/main/kotlin/io/f7z/spiti/SpitiApplication.kt` wiring `LocalStorageLayout`, `WorkspaceSyncCoordinator`, `WorkspaceIndex`, `SeenChangeStore`, and multi-group switching with `setDeviceMetadata` on open/enroll
- [ ] T024 [US1] Implement `MainActivity` and Material 3 theme/deep-link router (`spiti://invite`, `spiti://pair`, `spiti://note`, HTTPS App Links) in `apps/android/app/src/main/kotlin/io/f7z/spiti/MainActivity.kt` and `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/theme/SpitiTheme.kt`
- [ ] T025 [P] [US1] Implement `OnboardingScreen` and CameraX + bundled ML Kit QR scanner / ZXing QR generator components in `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/onboarding/OnboardingScreen.kt` and `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/onboarding/QrComponents.kt`
- [ ] T026 [US1] Implement unified adaptive shell (`ModalNavigationDrawer` on phone, `PermanentNavigationDrawer` two-pane split on ≥600dp tablets/Daylight DC-1), `GroupSwitcher`, and `Notes` hierarchical sidebar tree (unseen dots, emoji icons, swipe/long-press actions, move/drag, soft-delete) in `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/shell/WorkspaceShellScreen.kt` and `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/shell/SidebarTreeContent.kt`
- [ ] T027 [P] [US1] Implement `SettingsScreen`, Profile editor (display name + square 256px avatar ≤120 KB propagated across all groups), Groups & Members management (`+` invite QR/link, swipe `Remove` member revocation, `auto_hide_properties` via `LocalNotes.autoHideProperties()`), and Devices screen (`Add Device` live `DevicePairingHost` QR/link + remote device revocation) in `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/settings/SettingsScreen.kt` and `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/settings/DevicesSettingsScreen.kt`

**Checkpoint**: User Story 1 passes L4 UI tests and E2E-1 + E2E-6 cross-platform invite/sync/pairing/revocation on M1 (MVP achieved).

---

## Phase 4: User Story 2 — Segmented Markdown Editor, Frontmatter, Photos, Lock & Version History (Priority: P1)

**Goal**: Android users can read and edit notes with full Spiti+ fidelity (interactive checklists in reading mode with parent-subtree sinking and lazy sub-notes, IME formatting toolbar, autocomplete, frontmatter property controls & inline promotion, camera/gallery photos, live presence cursors/highlights, unseen dots, page locks, and `Changes` diff/restore).

**Independent Test**: Run `:app:connectedDebugAndroidTest` for editor/lock/history flows and execute E2E-2, E2E-3, and E2E-4 between iOS Simulator and Android Emulator on M1.

### Tests for User Story 2

- [ ] T028 [P] [US2] Write Compose UI tests for reading/editing mode transitions, interactive checklist toggling + subtree sinking, frontmatter inline promotion, locked-note read-only enforcement, and `Changes` restore in `apps/android/app/src/androidTest/kotlin/io/f7z/spiti/EditorAndHistoryUiTest.kt`

### Implementation for User Story 2

- [ ] T029 [US2] Implement `SegmentedNoteEditorScreen` and `MarkdownReadContent` in `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/editor/SegmentedNoteEditorScreen.kt` supporting Reading vs Editing mode, GFM rendering (headings, styles, blockquotes, fenced code, tables, HR, hashtags, wikilinks, `.md` links, `@mentions`, uncropped inline photos + full-screen viewer), and live presence collaborator cursors/highlights
- [ ] T030 [P] [US2] Implement interactive `ChecklistSection` (toggle, inline edit, quick-add `+`/Enter, delete, drag-reorder, indent/outdent, due date picker, `@mention` picker, quick note, lazy `PendingSubNote` creation in Option A companion directory, parent-subtree sinking) in `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/editor/ChecklistSection.kt`
- [ ] T031 [P] [US2] Implement IME-aware scrolling formatting toolbar, `@`/`#`/`[[` autocomplete popover, and smart URL paste with HTML title fetching in `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/editor/EditorToolbarAndAutocomplete.kt`
- [ ] T032 [P] [US2] Implement `NotePropertiesSheet` & collapsible summary header (honoring `.household.json` `auto_hide_properties`, open by default on `type: contact`, type-aware `due`/`date`/`date-range` pickers, household roster picker writing `[@Name](household-member:<uuid>)`, phone/email/URL quick actions, inline emoji icon left of `# Title`, Page Settings `Lock`/`Unlock`) in `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/editor/NotePropertiesView.kt`
- [ ] T033 [P] [US2] Implement zero-permission `PickVisualMedia` + `TakePicture` photo pipeline (JPEG downscale ≤1600px / ≤900 KB to `assets/yyyyMMdd-<8hex>.jpg`, directory-relative link `assets/...` from root or `../assets/...` nested) and full-screen photo viewer in `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/editor/MediaAttachments.kt`
- [ ] T034 [P] [US2] Implement `NoteChangesScreen` (day-grouped revisions, member and `Agent · <session>` badges, unified line diff / full note toggle, non-destructive `Restore This Version` disabled when locked) in `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/editor/NoteChangesScreen.kt`

**Checkpoint**: User Story 2 passes L4 UI + visual review (light/dark/`fontScale=1.5`/IME) and E2E-2, E2E-3, E2E-4 on M1.

---

## Phase 5: User Story 3 — Saved Search Views, Todos, Calendar, Contacts, Search & Layered Appearance (Priority: P2)

**Goal**: Android users have full parity for pre-seeded and custom Saved Views (personal & shared), Todos, Calendar (Month/Week/Agenda + drag event creation + `.ics`), Contacts (+ Android Contacts import), Quick Open/Search, and Layered Appearance settings.

**Independent Test**: Run `:app:connectedDebugAndroidTest` for views/calendar/contacts/search and execute E2E-5 between iOS Simulator and Android Emulator on M1.

### Tests for User Story 3

- [ ] T035 [P] [US3] Write Compose UI tests for Saved View creation/sharing, Todos undo delete, Calendar Month/Week/Agenda + event creation, Contacts search/create, and Quick Open filtering in `apps/android/app/src/androidTest/kotlin/io/f7z/spiti/ViewsAndSearchUiTest.kt`

### Implementation for User Story 3

- [ ] T036 [P] [US3] Implement `QuickOpenAndSearchScreen` (fuzzy search, persisted `recent-searches.json`, icon-only filter sheet, sort/layout menu, `Save` as Saved View) in `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/shell/SearchAndQuickOpenScreen.kt`
- [ ] T037 [P] [US3] Implement `SavedViewScreen` and `SavedViewFilterEditorSheet` (pre-seeded `default-todos`, `default-calendar`, `default-contacts`; personal `personal-views.json` vs shared `.settings.json` `saved_views` map with `Share with group` toggle, emoji/icon picker, count badge, unread indicator, `current_user`/`unassigned` filter rules) in `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/views/SavedViewScreen.kt`
- [ ] T038 [P] [US3] Implement `TodosScreen` (grouped by source file with relative breadcrumbs, nested/grouped/flat layouts, linked-note previews, completed collapse `Show N completed`, inline `+` quick-add, drag-reorder, swipe delete with undo snackbar) in `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/views/TodosScreen.kt`
- [ ] T039 [P] [US3] Implement `CalendarScreen` (Month grid + day list/tablet inline pills, Week 24h overlap timeline, Agenda, `Today` jump), `CalendarEventCreationSheet` (`+` and press-and-hold 15-min drag selection + destination folder picker), and `.ics` Share (`FileProvider`) in `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/views/CalendarScreen.kt` and `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/views/CalendarEventCreationSheet.kt`
- [ ] T040 [P] [US3] Implement `ContactsScreen` (`type: contact` searchable list + tag filter sheet) and zero-permission `ActivityResultContracts.PickContact()` importer in `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/views/ContactsScreen.kt`
- [ ] T041 [P] [US3] Implement Layered Appearance settings UI and typography resolver (app-level `local-settings.json`, group-level, and folder-level `.settings.json` inheritance for `font`, `heading_font`, `font_size` preserving unknown keys) in `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/settings/AppearanceSettingsScreen.kt`

**Checkpoint**: User Story 3 passes L4 UI tests and E2E-5 cross-platform Saved Views, Calendar, and Contacts sync on M1.

---

## Phase 6: User Story 4 — Household Agent Chat & Streaming Attribution (Priority: P2)

**Goal**: Android users can converse with the shared Household Agent using Ed25519-signed HTTP + SSE streaming, open note-link chips, respect per-group enable/pause controls, and see `Agent · <session>` attribution across Android and iOS.

**Independent Test**: Run `:app:connectedDebugAndroidTest` for Agent sessions/chat and execute E2E-7 against a disposable local `apps/household-agent` + `notes-kind2` instance on M1.

### Tests for User Story 4

- [ ] T042 [P] [US4] Write unit and Compose UI tests for `AgentStore` (DataStore preferences, canonical `/v1/...` signing, SSE streaming, `Last-Event-ID` reconnect, `423 paused`, redacted logging) in `apps/android/app/src/androidTest/kotlin/io/f7z/spiti/AgentChatUiTest.kt`

### Implementation for User Story 4

- [ ] T043 [US4] Implement `AgentStore` and OkHttp + `okhttp-sse` HTTP client (Jetpack DataStore keys `spiti-agent-disabled-<group_uuid_lower>` and `spiti-agent-endpoint-<group_uuid_lower>`, `AgentAuthSigner`, `Last-Event-ID` reconnect, `client_message_id` idempotency, offline transcript cache, redacted interceptor) in `apps/android/app/src/main/kotlin/io/f7z/spiti/state/AgentStore.kt` per `data-model.md` (`AgentGroupConfig`) and `contracts/household-agent-api.md`
- [ ] T044 [US4] Implement `AgentSessionsScreen`, `AgentChatScreen` (streaming `text_delta`, inline `activity` rows, tappable `note_link` chips, `Send`/`Stop`, `423 paused` banner), and Group Advanced → Agent settings controls in `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/agent/AgentSessionsScreen.kt` and `apps/android/app/src/main/kotlin/io/f7z/spiti/ui/agent/AgentChatScreen.kt`

**Checkpoint**: User Story 4 passes L4 UI tests and E2E-7 cross-platform Household Agent streaming + `Changes` attribution on M1.

---

## Phase 7: Polish, Full Cross-Platform E2E & Daylight DC-1 Sign-Off (M5b)

**Purpose**: Automate and execute the complete Layer 5 cross-platform iOS Simulator ↔ Android Emulator ↔ backend E2E harness on M1, review visual screenshots across phone and physical Daylight DC-1 tablet, and prove all 5 verification layers green.

- [ ] T045 Create automated cross-platform verification script `scripts/verify-cross-platform-sync.sh` on M1 orchestrating iOS Simulator (`xcrun simctl`), Android Emulator (`run-android.sh --emulator` `Spiti_Pixel_8_API_35`), and disposable `notes-kind2` + `apps/household-agent` across E2E-1 through E2E-8 with side-by-side screenshot capture and clean teardown
- [ ] T046 Execute full Layer 1–5 verification suite on M1 (`build-notes-peer.sh`, `check-android-guardrails.py`, Swift + Kotlin `tests/fixtures/`, `:core-peer:connectedDebugAndroidTest`, `:app:connectedDebugAndroidTest`, `scripts/verify-cross-platform-sync.sh`) and archive screenshots and Gradle/Xcode reports
- [ ] T047 Deploy debug APK to physical Daylight DC-1 over USB on M1 (`adb install -r` + `ANDROID_SERIAL="$serial" ./gradlew :app:connectedDebugAndroidTest`), verify two-pane tablet layout (`device_class = "android-tablet"`) and high-contrast legibility, and confirm live sync with an iOS peer in a disposable household group
- [ ] T048 [P] Update root `AGENTS.md` and `specs/036-android-app/quickstart.md` with any observed M1/Daylight verification nuances and confirm zero leaked simulators/emulators on M1

---

## Dependencies & Execution Order

### Phase Dependencies

- **Phase 1 (Setup / M0)**: No dependencies — starts immediately.
- **Phase 2 (Foundational / M0–M1)**: Depends on Phase 1 — **BLOCKS** all user stories until L1 (Swift + Kotlin golden corpus), L2 (guardrails), and L3 (M1 emulator `notes-peer` instrumented tests) pass.
- **Phase 3 (US1 / M2 — MVP)**: Depends on Phase 2.
- **Phase 4 (US2 / M3)**: Depends on Phase 2 (integrates into US1's `WorkspaceShellScreen` / `WorkspaceStore`).
- **Phase 5 (US3 / M4)**: Depends on Phase 2 (integrates into US1's shell and US2's editor navigation).
- **Phase 6 (US4 / M5a)**: Depends on Phase 2 (integrates into US1's shell and Settings).
- **Phase 7 (Polish & Sign-Off / M5b)**: Depends on Phases 3–6 completing.

### Parallel Opportunities

- **Phase 1**: T003, T004, T005, T006, T007 can all run in parallel after T001–T002.
- **Phase 2**: T008, T009, T010 can run in parallel; T014–T018 (`:core-domain` packages) can all run in parallel alongside T011–T013 (`:core-peer`).
- **Phase 3 (US1)**: T020, T021, T022 can run in parallel; T025 and T027 can run in parallel once T023–T024 exist.
- **Phase 4 (US2)**: T030, T031, T032, T033, T034 can all run in parallel after T029 establishes the editor screen shell.
- **Phase 5 (US3)**: T036–T041 are independent Compose screens/features and can all run in parallel.

### Parallel Example: Phase 2 (`:core-domain`)

```bash
# Run all independent :core-domain packages in parallel:
Task: "T014 NoteDocument & WorkspaceDateRange in apps/android/core-domain/.../markdown/NoteDocument.kt"
Task: "T015 SegmentedDocumentCodec & WorkspaceHashtags in apps/android/core-domain/.../markdown/"
Task: "T016 WorkspaceIndex, SeenChangeStore & HouseholdRoster in apps/android/core-domain/.../workspace/"
Task: "T017 LayeredSettings, SavedViews, Todos, Calendar, Contacts in apps/android/core-domain/.../views/"
Task: "T018 AgentAuthSigner & AgentSseParser in apps/android/core-domain/.../agent/"
```

---

## Implementation Strategy

### MVP First (Phases 1–3)

1. Complete Phase 1 (Setup) + Phase 2 (Foundational) and verify L1 + L2 + L3 green on M1.
2. Complete Phase 3 (User Story 1 — Onboarding, Unified Shell, Multi-Group, Pairing/Revocation) and verify E2E-1 + E2E-6 between iOS Simulator and Android Emulator on M1.
3. Deliver incremental milestones: US2 (Full Editor/Frontmatter/Lock/Changes) → US3 (Views/Todos/Calendar/Contacts/Search/Appearance) → US4 (Household Agent) → Phase 7 (Full E2E-1..E2E-8 + Daylight DC-1 sign-off).
