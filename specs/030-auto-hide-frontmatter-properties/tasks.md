# Tasks: Group Auto-Hidden Frontmatter Properties

**Input**: Design documents from `/specs/030-auto-hide-frontmatter-properties/`  
**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/

## Phase 1: Rust `notes-peer` Core & FFI

- [X] T001 Add `DEFAULT_AUTO_HIDE_PROPERTIES`, `default_auto_hide_properties()`, `auto_hide_properties` on `People` and `PeopleFile`, `normalize_property_keys()`, and `group::set_auto_hide_properties()` in `crates/notes-peer/src/group.rs`
- [X] T002 Update `People::apply_file_changes()` in `crates/notes-peer/src/group.rs` to reconcile `auto_hide_properties` edits from `.household.json`
- [X] T003 Expose `GroupMobile::set_auto_hide_properties()` in `crates/notes-peer/src/group_mobile.rs` and `LocalNotes::auto_hide_properties()` / `set_auto_hide_properties()` in `crates/notes-peer/src/ffi.rs`
- [X] T004 Add Rust unit and sync tests in `crates/notes-peer/tests/groups.rs` covering defaults, legacy docs/JSON, empty-list persistence, case-insensitive dedup, authorization, and `reconcile_people()`

## Phase 2: NotesPeer XCFramework & Swift Bindings

- [X] T005 Run `./apps/ios/scripts/build-notes-peer.sh` to regenerate `NotesPeer` Swift bindings and XCFramework

## Phase 3: iOS State, Preview Filtering & Settings UI

- [X] T006 Add `defaultAutoHidePropertyKeys` and `@Published private(set) var autoHidePropertyKeys` to `apps/ios/Spiti/WorkspaceStore.swift`, loaded during `reload()`
- [X] T007 Add `setAutoHideProperties(_:)` to `apps/ios/Spiti/WorkspaceSyncCoordinator.swift` (persisting via `store.notes`, reloading store, and nudging sync)
- [X] T008 Update `NotePropertiesView.summaryItems(for:roster:autoHiddenKeys:)` and `InlinePropertiesSummaryBar` in `apps/ios/Spiti/NotePropertiesView.swift`, and thread `store.autoHidePropertyKeys` through `apps/ios/Spiti/SegmentedNoteEditor.swift` and `apps/ios/Spiti/WorkspaceViews.swift`
- [X] T009 Add `Properties` navigation row in `GroupSettingsView` and implement `GroupPropertiesSettingsView` (`Auto-hide` section with `+` / `-` controls) in `apps/ios/Spiti/SettingsView.swift`

## Phase 4: Verification & Polish

- [X] T010 Add Swift unit tests in `apps/ios/SpitiTests/NoteDocumentTests.swift` for default hiding of `short-description`/`description`, case-insensitive matching, custom lists, empty list, and `Locked by` preservation
- [X] T011 Run `cargo test -p notes-peer`, `cargo test -p notes-backend`, `python3 apps/ios/scripts/check-ios-guardrails.py`, and iOS/Catalyst `SpitiTests`
