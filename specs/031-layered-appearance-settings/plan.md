# Implementation Plan: Layered Appearance Settings

**Branch**: `031-layered-appearance-settings` | **Date**: 2026-12-13 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/031-layered-appearance-settings/spec.md`

## Summary

Introduce a generic, layered settings system for Spiti+ supporting app-level personal settings and cascading path-level settings (both group-shared and personal), starting with an **Appearance** tab/section in Settings and path-level Appearance controls for font family (`System Default`, `Serif`, `Monospace`, or installed device fonts like `PT Mono`).

Shared path settings are stored in per-directory `.settings.json` Loro CRDT rooms (`settings/<uuid>`) indexed by a dedicated `SETTINGS_ROOM` (`"settings"`) in `crates/notes-peer` (mirroring `CATALOG_ROOM` + `note/<uuid>` and `ASSETS_ROOM` + `asset/<uuid>`). Each directory projects its own `.settings.json` (`/.settings.json`, `/path1/.settings.json`, `/engineering/.settings.json`), keeping future per-path ACL settings (like `/pablos-path/.settings.json` with a path-scoped `members` list) isolated inside their own directory/room while remaining invisible to note lists, search, and widgets. Personal app-level and per-group path overrides live locally in `LocalSettingsStore` (`local-settings.json`). A pure-Swift `LayeredSettingsResolver` enforces strict precedence (deeper path wins; personal beats shared at the same depth; app-level personal sits at depth 0 above shared `/`; `default` at app-level is unset, while `default` at path-level explicitly resets to system default) and auto-prunes redundant overrides on write. `AppearanceTypography` applies the resolved font consistently across `MarkdownReadView`, `SegmentedNoteEditor`, `SegmentedProseTextView`, and `SegmentedChecklistSection` while preserving Dynamic Type scaling and monospaced code blocks.

## Technical Context

**Language/Version**: Rust (edition 2024, `crates/notes-peer`) + Swift 5/6 & SwiftUI/UIKit targeting iOS 26.0+ & Mac Catalyst (`apps/ios`)  
**Primary Dependencies**: `loro`, `serde`/`serde_json`, `uniffi` (`notes-peer` XCFramework via `apps/ios/scripts/build-notes-peer.sh`), SwiftUI, UIKit (`UIFont`, `UIFontDescriptor`, `UIFontMetrics`)  
**Storage**: SQLite `CheckpointStore` (`SETTINGS_ROOM = "settings"` + per-directory `settings/<uuid>` Loro rooms) + `notes-kind2` per-directory `.settings.json` projection for shared path settings; local `storageDirectory/local-settings.json` (`.completeFileProtection`, atomic writes) for personal app-level and per-group path overrides  
**Testing**: `cargo test -p notes-peer`, `python3 apps/ios/scripts/check-ios-guardrails.py`, `xcodebuild test` / `SpitiTests` (`LayeredSettingsTests`), and simulator UI review (`SpitiUIReview`)  
**Target Platform**: iOS 26.0+ (iPhone, iPad) and Mac Catalyst (`MACOSX_DEPLOYMENT_TARGET: 14.5`), plus `notes-kind2` folder peer  
**Project Type**: Native iOS/Mac Catalyst app + Rust CRDT sync library  
**Performance Goals**: Instant (<16ms / single render frame) font resolution and UI refresh on setting change; O(path depth) resolution lookup in memory  
**Constraints**: Backward-compatible with existing `PEOPLE_ROOM` Loro docs and `.household.json` files; preserve unknown JSON keys for future settings categories; offline-first; no new external dependencies; native SwiftUI controls only (`no-custom-material-chrome`, `no-ios-availability-guard`, `pbxproj-in-sync`)  
**Scale/Scope**: Typical household groups have dozens to hundreds of paths and a handful of overrides; extensible to future non-appearance settings categories without schema rewrites

## Constitution Check

*GATE: Evaluated before Phase 0 research and re-checked after Phase 1 design.*

- **I. Household Control**: **Pass.** Only enrolled group members may sync/update `SETTINGS_ROOM` and `settings/<uuid>` rooms. Storing each path's settings in its own `<dir>/.settings.json` room prepares clean isolation for future per-path ACLs. Personal overrides remain strictly local to the user's device. No automated writes to note content.
- **II. Privacy by Default**: **Pass.** Shared settings store only non-sensitive workspace preferences inside the existing encrypted peer-to-peer group sync. Personal overrides never leave the device. No external services or diagnostic log leakage.
- **III. Clear App Ownership**: **Pass.** `notes-peer` owns `SETTINGS_ROOM` + per-directory `.settings.json` sync and folder projection (mirroring `CATALOG_ROOM` and `ASSETS_ROOM`); `LocalSettingsStore` owns device-local personal settings; Swift owns resolution, auto-pruning, typography, and UI. Markdown note files remain untouched and human-readable.
- **IV. Reliable and Reversible Changes**: **Pass.** Shared writes validate `SettingsPath` and JSON object structure before committing to Loro CRDT; per-directory rooms merge conflict-free across offline peers; auto-pruning tombstones empty settings files cleanly; unknown keys are preserved on round-trip.
- **V. Verification on Real Workflows**: **Pass.** Verified via Rust unit + CRDT sync + per-directory `.settings.json` folder reconciliation tests (`cargo test -p notes-peer`), Swift unit tests (`LayeredSettingsTests` covering all precedence, pruning, and fallback rules), `check-ios-guardrails.py`, and simulator UI review in light/dark mode and Accessibility Dynamic Type.

## Project Structure

### Documentation (this feature)

```text
specs/031-layered-appearance-settings/
├── spec.md                           # Feature specification
├── plan.md                           # This file
├── research.md                       # Phase 0 architecture & design decisions
├── data-model.md                     # Entities, JSON schemas, resolution output
├── quickstart.md                     # End-to-end validation guide
└── contracts/
    └── layered-settings.md           # Rust UniFFI, Swift resolver, and UI contracts
```

### Source Code (repository root)

```text
crates/notes-peer/
├── src/
│   ├── workspace_path.rs             # SettingsPath validator (".settings.json" and "<dir>/.settings.json", case-preserving with comparison_key())
│   ├── workspace.rs                  # SETTINGS_ROOM ("settings") and SettingsCatalog (paths + tombstones; nested LoroMap per settings/<uuid> + merge-on-dedup)
│   ├── folder.rs                     # Per-directory `.settings.json` disk projection & reconciliation (case-preserving on APFS)
│   ├── group_mobile.rs               # Mixed-version-safe SETTINGS_ROOM catch_up, tombstone-safe push_rooms, GroupMobile::set_path_settings()
│   ├── session.rs                    # Catalog successor validation for SETTINGS_ROOM
│   └── ffi.rs                        # LocalNotes::path_settings(), set_path_settings()
└── tests/
    └── groups.rs                     # Per-directory .settings.json validation, tombstoning/pruning, CRDT sync, folder reconciliation

apps/ios/
├── Spiti/
│   ├── LayeredSettings.swift         # FontSetting, SettingsNode (preserving unknown keys), LocalSettingsStore, LayeredSettingsResolver (precedence + auto-pruning)
│   ├── AppearanceTypography.swift    # UIFont / SwiftUI Font resolution with Dynamic Type & missing-font fallback
│   ├── WorkspaceStore.swift          # @Published sharedPathSettings & localSettings, resolvedFont(forNotePath:), write helpers
│   ├── WorkspaceSyncCoordinator.swift # setSharedPathSettings(path:json:) + reload + sync nudge
│   ├── SpitiApp.swift                # Wire LocalSettingsStore in storageDirectory; prune personal group overrides on unlink
│   ├── SettingsView.swift            # Appearance row -> AppearanceSettingsView; GroupSettingsView -> Appearance row -> PathAppearanceSheet("/")
│   ├── PathAppearanceSheet.swift     # Path-level Appearance sheet (Everyone in Group vs. Only for Me, font picker, inherited provenance, auto-prune)
│   ├── WorkspaceSidebarOutlineView.swift # Sidebar context menu "Appearance…" action
│   ├── WorkspaceViews.swift          # Note [...] menu "Appearance…", pass resolved FontSetting into SegmentedNoteEditor
│   ├── SegmentedNoteEditor.swift     # Apply resolved FontSetting to title and pass down to reader/prose/checklist
│   ├── NotesFolder.swift             # Include `.settings.json` in FolderWatcher.scanFolder() so external disk edits trigger reconciliation
│   ├── MarkdownReadView.swift        # Apply resolved FontSetting with sequential bold/italic traits (preserving PT Mono Bold on bold-italic)
│   ├── MarkdownProseParser.swift     # Pass FontSetting into MarkdownProseStyler.style() for edit-mode body, headings, bold/italic
│   ├── SegmentedProseTextView.swift  # Pass FontSetting to MarkdownProseStyler and restyle in updateUIView when FontSetting changes
│   └── SegmentedChecklistSection.swift # Apply resolved FontSetting to checklist row text & previews
└── SpitiTests/
    └── LayeredSettingsTests.swift    # Exhaustive precedence, auto-pruning, unknown-key preservation, and typography fallback tests
```

**Structure Decision**: Extends the existing `crates/notes-peer` + `apps/ios/Spiti` architecture directly, following the exact `PEOPLE_ROOM` + UniFFI + `WorkspaceStore` + `SettingsView` pattern established by `030-auto-hide-frontmatter-properties` and `UserProfileStore`.

## Complexity Tracking

No constitution violations or unjustified abstractions.
