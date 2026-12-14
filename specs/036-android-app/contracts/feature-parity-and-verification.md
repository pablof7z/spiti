# Contract: Feature Parity Matrix & 5-Layer Cross-Platform Verification

**Feature**: `036-android-app` | **Date**: 2026-12-14 | **Reference**: `apps/ios/`, `m1-simulator-tests`

Android is not done until **every row in the Feature Parity Matrix is implemented** and **all 5 Verification Layers pass**, including live automated iOS Simulator ↔ Android Emulator communication on M1 and Daylight DC-1 tablet verification.

---

## 1. Complete Feature Parity Matrix (iOS → Android)

| # | Area | iOS Reference | Required Android Behavior (Full Parity) | Verification Layer(s) |
| --- | --- | --- | --- | --- |
| 1 | **Onboarding & Deep Links** | `OnboardingView.swift`, `NotesInvite.swift` | Full-screen onboarding when no group joined (`Create a Group`, `Join a Group` via CameraX+MLKit QR scan or pasted link); handle `spiti://invite#peer.<token>`, `spiti://pair#pair.<token>`, `spiti://note?...`, and HTTPS App Links (`https://notes.f7z.io/{invite,pair}`). | L1, L3, L4, L5 |
| 2 | **Unified Shell & Navigation** | `WorkspaceSplitView.swift`, `WorkspaceSidebarDrawerView.swift`, `SidebarGroupSwitcherView.swift` | Phone: `ModalNavigationDrawer` (top-start menu button + edge swipe) + trailing Search icon. Tablet / Daylight DC-1 (≥600dp): `PermanentNavigationDrawer` / two-pane split layout. Order: Group Switcher → `Home` (`/README.md`) → `Agent` → `Views` → `Pinned` → `Notes` tree (folders, emoji icons, unseen dots, swipe/long-press actions, move/drag, soft-delete) → Profile & Settings bar. | L4, L5 |
| 3 | **Search & Quick Open** | `QuickOpenView.swift`, `SearchView.swift`, `RecentSearchesStore.swift`, `WorkspaceFilterUI.swift` | Fuzzy/mistyped title & body search, persisted `recent-searches.json`, filter sheet (tags, assignee, type, dates, custom properties), sort/layout menu, `Save` current search as personal or shared Saved View. | L1, L4 |
| 4 | **Segmented Note Editor (Reading & Editing)** | `SegmentedNoteEditor.swift`, `SegmentedEditorSession.swift`, `SegmentedDocumentCodec.swift`, `MarkdownReadView.swift`, `ScrollingKeyboardToolbar.swift` | Unlocked existing notes open in `Reading` mode (`Edit` menu or double-tap enters `Editing`; `Done` exits). New drafts open in `Editing`. GFM rendering (headings, bold/italic/strike/code, blockquotes, fenced code, tables, HR, hashtags, wikilinks, `.md` links, `@mentions`, uncropped inline photos + full-screen viewer). IME-aware scrolling formatting toolbar, `@`/`#`/`[[` autocomplete popover, smart URL paste with HTML title fetch. | L1, L4, L5 |
| 5 | **Interactive Checklists & Sub-Notes** | `SegmentedChecklistSection.swift`, `MarkdownBlocks.swift`, `TodosModel.swift` | Interactive even in `Reading` mode: toggle, edit text, quick-add (`+`/Enter), delete, drag-reorder, indent/outdent, due date picker, `@mention` picker, quick note, open/create lazy child sub-note (`PendingSubNote` in Option A companion dir `foo/`). Toggling any item sinks it + its contiguous child subtree to bottom of its sibling run. | L1, L4, L5 |
| 6 | **Frontmatter Properties & Inline Promotion** | `NotePropertiesView.swift`, `NoteDocument.swift` | Collapsed summary line under `# Title` honoring `.household.json` `auto_hide_properties` (default `["short-description", "description"]`), open by default for `type: contact`. Leading `Key: value` lines under `# Title` auto-promote on Enter. Type-aware pickers: `due` (`YYYY-MM-DD`), `date` (all-day), `date-range` (all-day or timed), roster picker writing `[@Name](household-member:<uuid>)` for `Assigned to`/`Created by`, phone/email/URL quick actions, inline emoji icon left of `# Title`. Line-preserving YAML writes. | L1, L4, L5 |
| 7 | **Page Lock & Version History** | `NotePropertiesView.swift`, `NoteChangesView.swift`, `NoteChangesModel.swift` | Page Settings → `Lock`/`Unlock` writing `lock: true` and `locked_by: "[@Name](household-member:<uuid>)"`. Locked notes block all edits, checklists, presence, and restore; only locker (matched by member UUID) can unlock. `Changes` shows day-grouped revisions with member or `Agent · <session>` badge, unified diff / full note view, and non-destructive `Restore This Version`. | L1, L3, L4, L5 |
| 8 | **Unseen Changes & Live Presence** | `SeenChangeStore.swift`, `LiveCollaboration.swift`, `HouseholdRoster.swift` | Per-group `seen-versions.json` keyed by `note_id` (`remoteVersion` + BLAKE3 `contentHash`, bootstrapped only after `isInitialSyncComplete`, move-preserving via non-empty hash). Unseen dots on notes, parent folders, and views. Live presence cursors/selection highlights deduplicated per member across endpoints, hidden on locked notes. | L1, L3, L4, L5 |
| 9 | **Saved Search Views** | `SavedViewModels.swift`, `SavedViewEvaluator.swift`, `SavedViewDetailView.swift`, `SavedViewFilterEditor.swift`, `PersonalViewsStore.swift` | Pre-seeded `default-todos`, `default-calendar`, `default-contacts`. Personal (`personal-views.json`) and group-shared (`.settings.json` `saved_views` map) with `Share with group` toggle, exact iOS Codable JSON schema (`title`, `scope`, `viewAs`, layouts, `_0`-wrapped filter AST), emoji/icon, count badge, unread indicator, `current_user` / `unassigned` tokens. | L1, L4, L5 |
| 10 | **Todos View** | `TodosView.swift`, `TodosModel.swift` | Grouped by source file with relative breadcrumbs, nested/grouped/flat layouts, inline + linked child todos, linked-note previews, completed items sunk / collapsed under `Show N completed`, inline `+` quick-add, reorder handles, swipe delete with undo snackbar, filter & sort. | L1, L4, L5 |
| 11 | **Calendar, Event Creation & `.ics`** | `CalendarView.swift`, `CalendarModel.swift`, `CalendarEventCreationView.swift`, `AppleCalendarMirror.swift` | Backed by `date`, `due`, `date-range` notes/contacts. Month (grid + day list / tablet inline pills), Week (24h timeline with overlap lanes: 2 cols phone, full week tablet), Agenda, `Today` jump. Event creation via `+` or press-and-hold 15-min drag selection + destination folder picker. RFC 5545 `.ics` export via Android Share (`FileProvider`). | L1, L4, L5 |
| 12 | **Contacts & OS Import** | `ContactsView.swift`, `ContactImporter.swift` | Backed by `type: contact` notes; searchable list + tag filter sheet. `+` creates blank contact or imports via zero-permission `ActivityResultContracts.PickContact()` mapping primary `role`/`phone`/`email`/`address` to frontmatter and extras to markdown bullets. | L1, L4, L5 |
| 13 | **Photos & Avatars** | `PhotoViews.swift`, `WorkspaceMedia.swift` | Zero-permission `PickVisualMedia` + `TakePicture` camera capture, JPEG downscale (`maxDimension = 1600`, `maxBytes = 900_000`) saved to `assets/yyyyMMdd-<8hex>.jpg`, inserted as directory-relative link (`assets/...` at root, `../assets/...` nested). Avatars cropped square `256px` (`maxBytes = 120_000`, hard limit `128 KiB`). | L1, L3, L4, L5 |
| 14 | **Multi-Group, Members & Multi-Device Pairing** | `GroupRegistry.swift`, `SettingsView.swift`, `InviteViews.swift`, `DevicesSettingsView.swift`, `DevicePairingCoordinator.swift` | Profile (name + avatar propagated to all joined groups). Groups: switch, create, join, leave, rename, Members (`+` invite QR/link, swipe `Remove` revocation), group Appearance, group `auto_hide_properties` (via `LocalNotes.autoHideProperties`). Devices: aggregated linked devices across groups, `Add Device` live pairing QR/link (`DevicePairingHost`), remote device revocation (passing `null` for unused ID). | L3, L4, L5 |
| 15 | **Layered Appearance Settings** | `LayeredSettings.swift`, `SettingsView.swift` | App-level (`local-settings.json`), group-level, and folder-level (`.settings.json`) inheritance for `font`, `heading_font`, `font_size` (`xs`..`xxl`) preserving unknown keys on write. | L1, L4, L5 |
| 16 | **Household Agent Chat** | `AgentSessionsView.swift`, `AgentChatView.swift`, `AgentStore.swift`, `AgentClient.swift` | Per-group enabled switch & endpoint URL (DataStore). Ed25519 request signing (`spiti-agent-v1`, route path starting at `/v1/...` without `/agent` prefix). Session list (running/idle, Telegram/App badges, create/rename/delete), SSE streaming (`turn_started`, `text_delta`, `activity`, `note_link`, `turn_completed`, `turn_stopped`, `turn_failed`), `Last-Event-ID` reconnect, `Send`/`Stop`, `423 paused` handling, offline transcript cache. | L1, L4, L5 |

*Explicitly Apple-only (not ported to Android)*: Mac Catalyst multi-window & external folder security-scoped bookmarks; Apple EventKit calendar mirroring (replaced by `.ics` share); iOS Liquid Glass chrome (replaced by idiomatic Material 3).

---

## 2. 5-Layer Verification Architecture

Every layer has an automated command and a pass/fail predicate. No milestone is complete until its required layers pass.

### Layer 1: Cross-Platform Shared Golden Corpus (`tests/fixtures/`)
- **What it proves**: Byte-for-byte / semantic parity between Swift (`apps/ios/SpitiTests`) and Kotlin (`apps/android/core-domain`) so the two clients cannot silently drift.
- **Structure**:
  - `tests/fixtures/frontmatter/` — YAML round-trip, `due`/`date`/`date-range`, `lock`/`locked_by` roster refs, inline property promotion
  - `tests/fixtures/markdown/` — `SegmentedDocumentCodec` round-trip, checklist parent-subtree sinking, hashtags (`WorkspaceHashtags` vs `MarkdownBlocks`), wikilinks, root vs nested `assets/...` links
  - `tests/fixtures/settings/` — `.settings.json` `SavedView` & `_0`-wrapped filter AST JSON, unknown-key preservation, `SavedViewEvaluator` expected outputs
  - `tests/fixtures/views/` — Todos extraction/hierarchy, Calendar items + `.ics` output, Contact import markdown, `SeenChangeStore` move-hash transfer
  - `tests/fixtures/agent/` — Canonical `spiti-agent-v1` signing payloads (including stripped `/v1/...` path) + SSE event stream fixtures
- **How it runs**:
  - JVM (M1 or CI): `./gradlew :core-domain:testDebugUnitTest`
  - Swift (iOS/CI): `SpitiTests` loads the exact same fixture files from `tests/fixtures/`.

### Layer 2: Android Guardrails & CI (`.github/workflows/notes-peer.yml`)
- **Script**: `apps/android/scripts/check-android-guardrails.py` (mirrors `apps/ios/scripts/check-ios-guardrails.py`), enforcing:
  1. Single authoritative hashtag parser in `:core-domain` (no ad-hoc `#tag` regexes in `:app`).
  2. `android:allowBackup="false"` and `data_extraction_rules.xml` present in `AndroidManifest.xml`.
  3. `auto_hide_properties` is never read/written via `pathSettings` (must use `autoHideProperties()` / `setAutoHideProperties()`).
  4. `build-notes-peer.sh` packages only `libnotes_peer.so` (never `libiroh*.so`).
  5. `WorkspaceSyncCoordinator` calls `interruptSyncWait()` and `interruptPresenceWait()` on cancellation.
  6. No logging of `X-Spiti-Signature`, note bodies, or SSE deltas in `:app` / `:core-peer`.
- **CI jobs** added to `.github/workflows/notes-peer.yml`:
  - `android-guardrails`: runs `python3 apps/android/scripts/check-android-guardrails.py`.
  - `android-core-and-build`: installs Android NDK + targets, runs `apps/android/scripts/build-notes-peer.sh`, `./gradlew :core-domain:testDebugUnitTest :app:assembleDebug`.

### Layer 3: Native `notes-peer` Android Instrumented Tests (M1 Emulator)
- **Suite**: `:core-peer:connectedDebugAndroidTest` (`NotesPeerAndroidInstrumentedTest.kt`) run via M1's `run-android.sh --emulator` (`Spiti_Pixel_8_API_35` ARM64):
  - Loads `libnotes_peer.so` via JNA without `UnsatisfiedLinkError`.
  - Exercises `LocalNotes.open` inside `context.filesDir` (SQLite WAL + atomic writes).
  - Creates a group, issues invite, enrolls a second peer, syncs Markdown + binary asset, exchanges live presence, and runs `DevicePairingHost` ↔ `pairWithDevice` + `removeDevice(null, endpoint)`.
  - Verifies real Iroh DNS resolver initialization via Android JNI context (`n0-dns-resolver`) without panic.

### Layer 4: Android UI, Accessibility & Visual Review (M1 Emulator + Daylight DC-1)
- **Suite**: `:app:connectedDebugAndroidTest` (Compose UI tests + screenshot capture) executed on:
  1. **M1 ARM64 Phone Emulator (`Spiti_Pixel_8_API_35`)** via `run-android.sh --emulator`: light mode, dark mode, large font (`fontScale = 1.5`), IME open on editor.
  2. **Daylight DC-1 over USB (via M1)** when connected: verifies tablet two-pane split layout (`≥600dp`), `device_class = "android-tablet"`, monochrome/high-contrast legibility on reflective display, and real touch/stylus/keyboard flows.
- **Deliverable**: Captured screenshots reviewed directly (matching `apps/ios/DESIGN.md#review-a-running-build`), reporting scenario, device, API level, appearance, font scale, and any visual/UX gaps.

### Layer 5: Automated Cross-Platform iOS Simulator ↔ Android Emulator ↔ Backend E2E (`scripts/verify-cross-platform-sync.sh`)
Runs on **M1** (which hosts both Xcode iOS Simulators and `Spiti_Pixel_8_API_35` ARM64 Android Emulator, plus optional Daylight DC-1 USB) using a **disposable synthetic household group** and disposable local `notes-kind2` + `apps/household-agent` processes:

| Scenario | Driver & Entry Points | Pass Predicate |
| --- | --- | --- |
| **E2E-1: Bidirectional Invite & Initial Sync** | iOS Simulator creates disposable group + invite (`spiti://invite#peer.<token>`); Android receives link via `adb shell am start -a android.intent.action.VIEW -d ...` (and reverse Android → iOS). | Both clients reach `PeerSyncPhase.Synced`, `isInitialSyncComplete == true`, identical note list + default views (`Todos`, `Calendar`, `Contacts`). |
| **E2E-2: Live Note, Frontmatter, Checklist & Photo Sync** | Android edits prose, adds `Assigned to` (`[@Name](household-member:<uuid>)`), `due`, `icon`, toggles parent checklist item (verifying subtree sink), and attaches a root-level photo (`assets/...`). | iOS renders exact title/icon/properties/photo, matches `current_user` filter, and displays live presence cursor while Android edits. |
| **E2E-3: Offline Concurrent Edits & History Restore** | Android switches to airplane mode (`adb shell cmd connectivity airplane-mode enable`), both iOS and Android edit different parts of the same note, Android reconnects. | Both converge to identical Markdown with zero lost edits; `Changes` on both shows both authors; `Restore This Version` works non-destructively. |
| **E2E-4: Cross-Platform Page Lock & Rename Safety** | iOS locks a note (`lock: true`, `locked_by` roster ref), then renames its display name. | Android renders locked read-only state (editing/checklists/restore blocked); original iOS member can still unlock; second member cannot. |
| **E2E-5: Shared Saved View, Calendar Timed Event & Contact** | Android creates a shared `SavedView` (with custom property + `current_user` filter), a timed `date-range` Calendar event, and a `type: contact` note. | iOS decodes the shared `SavedView` without dropping it, displays the timed event in Week/Month views, and renders the contact in Contacts. |
| **E2E-6: Multi-Device Pairing & Revocation** | iOS starts `Add Device` (`spiti://pair#pair.<token>`); Android pairs via intent/QR; iOS then revokes Android device (and reverse). | All joined groups + profile name + avatar transfer on pair; revocation transitions Android to `ApprovalRequired` and blocks Household Agent (`401`/`403`). |
| **E2E-7: Household Agent Streaming & Attribution** | Android sends a prompt to disposable `apps/household-agent` backed by `notes-kind2` editing a note. | Android streams SSE `text_delta` + tappable `note_link`; iOS receives the edited note and displays `Agent · <session>` in `Changes`. |
| **E2E-8: Clean Teardown & Evidence** | Script captures side-by-side iOS + Android screenshots and shuts down disposable simulator, emulator, and backend processes. | Zero leaked simulators (`xcrun simctl list devices | grep -c Booted == 0`), zero leaked emulators, archived test report + screenshots. |
