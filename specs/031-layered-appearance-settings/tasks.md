# Tasks: Layered Appearance Settings

**Input**: Design documents from `/specs/031-layered-appearance-settings/`

**Prerequisites**: [plan.md](plan.md), [spec.md](spec.md), [research.md](research.md), [data-model.md](data-model.md), [contracts/layered-settings.md](contracts/layered-settings.md), [quickstart.md](quickstart.md)

**Tests**: Included for Rust CRDT sync (`crates/notes-peer/tests/groups.rs`) and Swift resolution/pruning/typography (`apps/ios/SpitiTests/LayeredSettingsTests.swift`) per `spec.md` SC-002–SC-004 and Constitution Principle V.

**Organization**: Tasks are grouped by user story to enable independent implementation and testing of each story.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (`[US1]`, `[US2]`, `[US3]`)
- Exact file paths included in every task description

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Verify build/project baseline before modifying Rust and Swift targets

- [X] T001 Verify `crates/notes-peer` builds cleanly (`cargo check -p notes-peer`) and confirm `apps/ios/project.yml` source membership covers new files in `apps/ios/Spiti/` and `apps/ios/SpitiTests/`

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Core synced storage (`PEOPLE_ROOM.path_settings`), local personal storage (`LocalSettingsStore`), resolution engine, and typography helper required by all user stories

**⚠️ CRITICAL**: No user story UI or rendering work can begin until this phase is complete

- [X] T002 Add case-preserving `SettingsPath` validation (`".settings.json"` / `"<dir>/.settings.json"` with case-folded NFC `comparison_key()`) in `crates/notes-peer/src/workspace_path.rs` and `SETTINGS_ROOM` (`SettingsCatalog` + nested `LoroMap` payload helpers with merge-before-tombstone deduplication per `data-model.md`: `SettingsPath`, `SettingsCatalog`, `NormalizedSettingsPath`) in `crates/notes-peer/src/workspace.rs`
- [X] T003 Wire mixed-version-safe `SETTINGS_ROOM` `catch_up` (skipping `SETTINGS_ROOM` if an un-upgraded peer returns `AuthFailed` after `PEOPLE_ROOM`/`CATALOG_ROOM` succeed), tombstone-safe `push_rooms` (never triggering `ApprovalRequired` on create+tombstone), case-preserving per-directory `.settings.json` folder projection/reconciliation, and UniFFI `LocalNotes::path_settings()` / `LocalNotes::set_path_settings()` per `contracts/layered-settings.md` in `crates/notes-peer/src/folder.rs`, `crates/notes-peer/src/session.rs`, `crates/notes-peer/src/group_mobile.rs`, and `crates/notes-peer/src/ffi.rs`
- [X] T004 [P] Add Rust unit, CRDT sync, and folder reconciliation tests covering per-directory `/.settings.json` and `/path1/.settings.json`, concurrent offline disjoint-key CRDT merge, duplicate-UUID merge-before-tombstone, create+tombstone before push flush (no `ApprovalRequired`), mixed-version peer compatibility, mixed-case APFS folder reconciliation without UUID churn, and non-leakage into `CATALOG_ROOM`/`ASSETS_ROOM` in `crates/notes-peer/tests/groups.rs`
- [X] T005 Rebuild the `NotesPeer` XCFramework via `apps/ios/scripts/build-notes-peer.sh` so `apps/ios` links the updated UniFFI bindings (depends on T002, T003)
- [X] T006 [P] Implement `FontSetting`, `SettingsNode` (supporting `appearance`, `auto_hide_properties`, and preserving unknown/reserved keys such as future path-scoped `members`), `LocalSettingsDocument`, `LocalSettingsStore`, `ResolvedFont`, and `LayeredSettingsResolver` precedence resolution per `data-model.md` (`FontSetting`, `SettingsNode.appearance`, `SettingsNode.appearance.font`, `SettingsNode.auto_hide_properties`, `NormalizedSettingsPath`, `LocalSettingsDocument.schemaVersion`, `LocalSettingsDocument.app`, `LocalSettingsDocument.groupPaths`, `ResolvedFont.value`, `ResolvedFont.source`, `ResolvedFont.inheritedForPersonal`, `ResolvedFont.inheritedForShared`, `ResolvedFont.explicitPersonal`, `ResolvedFont.explicitShared`) in `apps/ios/Spiti/LayeredSettings.swift`
- [X] T007 [P] Implement `AppearanceTypography` (resolving `FontSetting` + text style/weight/italic into Dynamic Type-scaled `UIFont` and SwiftUI `Font` with sequential bold/italic trait application so `PT Mono` preserves bold on `***bold italic***`, enumerating installed device font families via `UIFont.familyNames`, and graceful missing-font fallback) in `apps/ios/Spiti/AppearanceTypography.swift`
- [X] T008 Wire `LocalSettingsStore`, synced `path_settings`, and `.settings.json` inclusion in `FolderWatcher.scanFolder()` (`apps/ios/Spiti/NotesFolder.swift`) into `apps/ios/Spiti/WorkspaceStore.swift`, `apps/ios/Spiti/WorkspaceSyncCoordinator.swift`, and `apps/ios/Spiti/SpitiApp.swift` (including pruning personal overrides when a group is unlinked; depends on T005, T006)

**Checkpoint**: Foundation ready — synced and local layered settings load, resolve, and persist; typography helper is available. User story implementation can now begin.

---

## Phase 3: User Story 1 - Configure App-Level Appearance (Priority: P1) 🎯 MVP

**Goal**: Users can open **Settings → Appearance**, pick a font family (`System Default`, `Serif`, `Monospace`, or an installed device font like `PT Mono`), and immediately see notes render in the resolved font across read and edit modes.

**Independent Test**: Open Settings → Appearance, choose Serif (or PT Mono on Mac), dismiss Settings, and confirm open notes render in that font in both `.reading` and `.editing` modes while inline code stays monospace; reset to System Default and confirm notes return to the system default (or active group's shared root font if set).

### Implementation for User Story 1

- [X] T009 [P] [US1] Apply resolved `FontSetting` via `AppearanceTypography` (with sequential bold/italic trait resolution replacing combined `withSymbolicTraits`) to body, headings, lists, blockquotes, and tables (keeping inline code and fenced code blocks monospaced) in `apps/ios/Spiti/MarkdownReadView.swift`
- [X] T010 [P] [US1] Pass resolved `FontSetting` into `MarkdownProseStyler.style(markdown:accentColor:fontSetting:)` in `apps/ios/Spiti/MarkdownProseParser.swift` and re-apply styling in `SegmentedProseTextView.updateUIView` whenever `fontSetting` changes in `apps/ios/Spiti/SegmentedProseTextView.swift`
- [X] T011 [P] [US1] Apply resolved `FontSetting` via `AppearanceTypography` to checklist item text fields and linked-note body previews in `apps/ios/Spiti/SegmentedChecklistSection.swift`
- [X] T012 [US1] Apply resolved `FontSetting` to note title and thread `resolvedFont` from `WorkspaceStore` into `MarkdownReadView`, `SegmentedProseTextView`, and `SegmentedChecklistSection` in `apps/ios/Spiti/SegmentedNoteEditor.swift` and `apps/ios/Spiti/WorkspaceViews.swift` (depends on T009, T010, T011)
- [X] T013 [US1] Add `Appearance` row (`settings-appearance-row`) and `AppearanceSettingsView` (`appearance-font-picker` with `System Default`, `Serif`, `Monospace`, searchable installed fonts including `PT Mono`, and live preview) per `contracts/layered-settings.md` in `apps/ios/Spiti/SettingsView.swift`

**Checkpoint**: User Story 1 is complete and independently testable — app-level Appearance settings work end-to-end across read and edit modes.

---

## Phase 4: User Story 2 - Configure Shared & Personal Path-Level Appearance (Priority: P1)

**Goal**: Users can configure Appearance on a group root or any folder/note path, choose whether it applies to **Everyone in Group** (shared) or **Only for Me** (personal), and see settings cascade to all descendant notes with deeper paths winning and personal beating shared at the same depth.

**Independent Test**: Set shared `/` font to Monospace, verify descendants render in Monospace; set shared `/path1` to System Default, verify `/path1/path2/path3/file.md` renders in System Default; set personal `/path1/path2` to Serif, verify only this user sees Serif under `/path1/path2` while other members see System Default.

### Implementation for User Story 2

- [X] T014 [P] [US2] Create `PathAppearanceSheet` presenting target scope path, `Everyone in Group` / `Only for Me` segmented `Picker` (`path-appearance-scope-picker`), inherited provenance caption, font family picker, and live preview per `contracts/layered-settings.md` in `apps/ios/Spiti/PathAppearanceSheet.swift`
- [X] T015 [US2] Add `Appearance…` context menu item (`sidebar-appearance-action`) targeting `scopePath(forNotePath:)` in `apps/ios/Spiti/WorkspaceSidebarOutlineView.swift`, `apps/ios/Spiti/WorkspaceSplitView.swift`, and `apps/ios/Spiti/WorkspaceSidebarDrawerView.swift` (depends on T014)
- [X] T016 [P] [US2] Add `Appearance…` action (`note-appearance-action`) to the note `[...]` toolbar menu presenting `PathAppearanceSheet` for the active note's scope path in `apps/ios/Spiti/WorkspaceViews.swift` (depends on T014)
- [X] T017 [P] [US2] Add `Appearance` row (`group-appearance-row`) in `GroupSettingsView` opening `PathAppearanceSheet` for group root `"/"` and an active path overrides summary section in `AppearanceSettingsView` in `apps/ios/Spiti/SettingsView.swift` (depends on T014)

**Checkpoint**: User Stories 1 and 2 are both complete and independently testable — app-level, shared path-level, and personal path-level Appearance settings all work and cascade properly.

---

## Phase 5: User Story 3 - Automatic Pruning of Redundant Overrides (Priority: P2)

**Goal**: Changing a path's font (shared or personal) back to the value it would already inherit removes the override key (and any resulting empty containers/path entry) instead of writing a redundant value, so future ancestor edits continue cascading cleanly.

**Independent Test**: With `/path1` resolving to Monospace and `/path1/path2` overridden to Serif (personal or shared), set `/path1/path2` back to Monospace and confirm the `/path1/path2` font key is deleted; then change `/path1` to Serif and confirm `/path1/path2` automatically inherits Serif.

### Implementation for User Story 3

- [X] T018 [US3] Implement `setAppFont`, `setPersonalPathFont`, and `updatedSharedNodeForFont` auto-pruning mutations (removing `SettingsNode.appearance.font` and empty parent containers when the new value matches `ResolvedFont.inheritedForPersonal` / `ResolvedFont.inheritedForShared`, while preserving unknown JSON keys per `data-model.md` and `contracts/layered-settings.md`) in `apps/ios/Spiti/LayeredSettings.swift`
- [X] T019 [US3] Route `WorkspaceStore` personal/app writes, `WorkspaceSyncCoordinator` shared writes (passing `nil` to `set_path_settings` when `updatedSharedNodeForFont` returns `nil`), and `PathAppearanceSheet` reset-to-inherited controls through the auto-pruning APIs in `apps/ios/Spiti/WorkspaceStore.swift`, `apps/ios/Spiti/WorkspaceSyncCoordinator.swift`, and `apps/ios/Spiti/PathAppearanceSheet.swift` (depends on T018)
- [X] T020 [P] [US3] Add unit tests covering all 7 precedence levels, explicit `default` path resets, shared and personal auto-pruning (including subsequent ancestor cascade), unknown-key preservation, and missing custom font fallback in `apps/ios/SpitiTests/LayeredSettingsTests.swift` (depends on T018)

**Checkpoint**: All three user stories are complete, verified by unit tests, and independently functional.

---

## Phase 6: Polish & Cross-Cutting Concerns

**Purpose**: Project sync, guardrails, full test suite execution, and HIG/visual review

- [X] T021 Regenerate `apps/ios/Spiti.xcodeproj/project.pbxproj` via `xcodegen generate --spec apps/ios/project.yml` and run `python3 apps/ios/scripts/check-ios-guardrails.py` to confirm zero guardrail violations
- [X] T022 Run `cargo test -p notes-peer` and Swift `SpitiTests` (`LayeredSettingsTests` + `SettingsTests`) to confirm all automated tests pass
- [X] T023 Execute the simulator UI validation scenarios from `specs/031-layered-appearance-settings/quickstart.md` in light mode, dark mode, and Accessibility Dynamic Type (`accessibility-extra-extra-extra-large`) per `apps/ios/DESIGN.md`, and document the new Appearance settings patterns in `apps/ios/DESIGN.md`

---

## Dependencies & Execution Order

### Phase Dependencies

- **Phase 1 (Setup)**: Starts immediately.
- **Phase 2 (Foundational)**: Depends on Phase 1. Blocks all user stories (`T002` → `T003` → `T005` → `T008`; `T004`, `T006`, `T007` can run in parallel once their direct prerequisites exist).
- **Phase 3 (US1 - App-Level Appearance, P1)**: Depends on Phase 2 (`T008`).
- **Phase 4 (US2 - Path-Level Shared & Personal Appearance, P1)**: Depends on Phase 2 (`T008`); can run in parallel with US1 once `T008` is done (coordinate edits to `SettingsView.swift` and `WorkspaceViews.swift`).
- **Phase 5 (US3 - Auto-Pruning, P2)**: Depends on `T006`, `T008`, and `T014`.
- **Phase 6 (Polish)**: Depends on Phases 3, 4, and 5.

### Parallel Opportunities

- **Foundational (Phase 2)**:
  - `T004` (Rust tests) in parallel with `T006` (`LayeredSettings.swift`) and `T007` (`AppearanceTypography.swift`).
- **User Story 1 (Phase 3)**:
  - `T009` (`MarkdownReadView.swift`), `T010` (`SegmentedProseTextView.swift`), and `T011` (`SegmentedChecklistSection.swift`) all touch separate files and run in parallel.
- **User Story 2 (Phase 4)**:
  - After `T014` (`PathAppearanceSheet.swift`), `T015` (sidebar), `T016` (note toolbar), and `T017` (`SettingsView.swift`) can run in parallel.

### Parallel Example: User Story 1

```bash
# Run typography wiring across all three note rendering surfaces in parallel:
Task T009: Apply resolved FontSetting in apps/ios/Spiti/MarkdownReadView.swift
Task T010: Apply resolved FontSetting in apps/ios/Spiti/SegmentedProseTextView.swift
Task T011: Apply resolved FontSetting in apps/ios/Spiti/SegmentedChecklistSection.swift
```

---

## Implementation Strategy

### MVP First (User Story 1 Only)

1. Complete Phase 1 (Setup) and Phase 2 (Foundational).
2. Complete Phase 3 (User Story 1 — Settings → Appearance + note typography).
3. **STOP and VALIDATE**: Verify app-level font selection renders immediately in read and edit modes and preserves Dynamic Type.

### Incremental Delivery

1. Phase 1 + Phase 2 → Synced `PEOPLE_ROOM.path_settings`, `LocalSettingsStore`, `LayeredSettingsResolver`, and `AppearanceTypography` ready.
2. Add Phase 3 (US1) → App-level Appearance tab + live font rendering (MVP).
3. Add Phase 4 (US2) → Path-level Appearance sheet from sidebar, note menu, and active group root with shared vs. personal scope.
4. Add Phase 5 (US3) → Auto-pruning of redundant overrides + exhaustive `LayeredSettingsTests`.
5. Phase 6 → `xcodegen`, `check-ios-guardrails.py`, full test suites, and simulator UI review.
