# Implementation Plan: Group Auto-Hidden Frontmatter Properties

**Branch**: `030-auto-hide-frontmatter-properties` | **Date**: 2026-12-13 | **Spec**: [spec.md](spec.md)  
**Input**: Feature specification from `/specs/030-auto-hide-frontmatter-properties/spec.md`

## Summary

Extend the replicated `.household.json` (`PEOPLE_ROOM`) Loro document and `PeopleFile` projection in `notes-peer` with `auto_hide_properties: Vec<String>` (defaulting to `["short-description", "description"]` for both new and legacy groups while preserving explicit empty lists). Expose read/write methods through UniFFI (`LocalNotes`), filter collapsed note property previews in `NotePropertiesView.summaryItems` (leaving the open `InlinePropertiesPanel` unfiltered), and add `Settings > Groups > [Active Group] > Properties > Auto-hide [+/-]` in `SettingsView.swift`.

## Technical Context

**Language/Version**: Rust (edition 2024, `crates/notes-peer`, `apps/backend`) + Swift 6 / SwiftUI targeting iOS 26.0+ & Mac Catalyst (`apps/ios`)  
**Primary Dependencies**: `loro`, `serde`/`serde_json`, `uniffi` (`notes-peer` XCFramework via `apps/ios/scripts/build-notes-peer.sh`), SwiftUI  
**Storage**: SQLite `CheckpointStore` (`workspace.sqlite`, `PEOPLE_ROOM = ".household.json"`) + `notes-kind2` Markdown folder `.household.json` projection  
**Testing**: `cargo test -p notes-peer`, `cargo test -p notes-backend`, `python3 apps/ios/scripts/check-ios-guardrails.py`, `xcodebuild test` / `SpitiTests`  
**Target Platform**: iOS 26.0+ (iPhone, iPad) and Mac Catalyst, plus `notes-kind2` Linux/macOS peer  
**Project Type**: Native mobile/desktop app + Rust CRDT sync library  
**Constraints**: Backward-compatible with existing `PEOPLE_ROOM` Loro docs and `.household.json` files; no new external dependencies; native SwiftUI controls only (`no-custom-material-chrome`, `no-ios-availability-guard`).

## Constitution Check

- **I. Household Control**: Pass. Only enrolled peers in `PEOPLE_ROOM.peers` may update `auto_hide_properties`. `spiti` / `household-agent` continue to block `.household.json` edits. No automated writes to note content.
- **II. Privacy by Default**: Pass. Stores only frontmatter key names (e.g. `short-description`, `description`) in the existing encrypted peer-to-peer group room; no external services or private note values involved.
- **III. Clear App Ownership**: Pass. Group metadata lives in `notes-peer`'s `PEOPLE_ROOM`, matching `group.name`, `people`, and `peers`; iOS renders the preview and Settings UI cleanly over UniFFI.
- **IV. Reliable and Reversible Changes**: Pass. Changes are validated before writing, synced via Loro CRDT, and reversible by adding/removing keys in Settings or `.household.json`.
- **V. Verification on Real Workflows**: Pass. Covered by Rust unit + CRDT sync tests, `notes-kind2` `.household.json` reconciliation tests, Swift `NoteDocumentTests`, and iOS guardrails.

## Project Structure

### Documentation (this feature)

```text
specs/030-auto-hide-frontmatter-properties/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   └── group-auto-hide-properties.md
└── tasks.md
```

### Source Code (repository root)

```text
crates/notes-peer/
├── src/
│   ├── group.rs           # DEFAULT_AUTO_HIDE_PROPERTIES, People/PeopleFile field, set_auto_hide_properties()
│   ├── group_mobile.rs    # GroupMobile::set_auto_hide_properties()
│   └── ffi.rs             # LocalNotes::auto_hide_properties(), set_auto_hide_properties()
└── tests/
    └── groups.rs          # Defaults, empty-list persistence, validation, CRDT sync, file reconciliation

apps/ios/
├── Spiti/
│   ├── WorkspaceStore.swift            # @Published autoHidePropertyKeys, loaded from notes.autoHideProperties()
│   ├── WorkspaceSyncCoordinator.swift  # setAutoHideProperties(_:) + reload + sync nudge
│   ├── NotePropertiesView.swift        # summaryItems(for:roster:autoHiddenKeys:) & InlinePropertiesSummaryBar
│   ├── SegmentedNoteEditor.swift       # Pass autoHiddenPropertyKeys into InlinePropertiesSummaryBar
│   ├── WorkspaceViews.swift            # Pass store.autoHidePropertyKeys into SegmentedNoteEditor
│   └── SettingsView.swift              # GroupSettingsView -> Properties row -> GroupPropertiesSettingsView (Auto-hide +/-)
└── SpitiTests/
    └── NoteDocumentTests.swift         # Unit tests for default & custom auto-hide filtering, case-insensitivity, locked-by preservation
```

## Complexity Tracking

No constitution violations or extra abstractions introduced.
