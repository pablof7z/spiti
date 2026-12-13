# Implementation Plan: Saved Search Views Replacing Fixed Navigation

**Branch**: `034-saved-search-views` | **Date**: 2026-12-13 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `/specs/034-saved-search-views/spec.md`

## Summary

Unify Spiti+ navigation across iPhone, iPad, and Mac by removing the compact iPhone 5-tab bottom bar and hardcoded `Todos`, `Calendar`, and `Contacts` sidebar destinations, renaming top `Notes` to `Home`, and replacing them with a `Views` sidebar section above `Pinned` pre-seeded with editable `Todos`, `Calendar`, and `Contacts` views. Upgrade Search to a 3-tier progressive experience (casual text + type/tag chips, native faceted filters, and an opt-in recursive `All`/`Any` rule builder) backed by a pure-Swift predicate evaluator, supporting "Pin for everybody" (synced via existing root `SETTINGS_ROOM` `.settings.json` with dynamic `Me` resolution) and "Pin for me" (`personal-views.json`), all three todo layouts (`nested`, `grouped`, `list`), live sidebar item counts and unread indicators (`SeenChangeStore`), and simple `created_at` frontmatter stamping on newly created notes.

## Technical Context

**Language/Version**: Swift 6 / iOS 26.0+ & Mac Catalyst 26.0+ (no Rust/FFI changes required; reuses existing `NotesWorkspace.pathSettings` / `setPathSettings`)  
**Primary Dependencies**: SwiftUI, UIKit (`UICollectionView` sidebar outline), Yams (YAML frontmatter), existing `NotesPeer` XCFramework  
**Storage**: Synced household views in root `SETTINGS_ROOM` (`.settings.json` via `SettingsNode`); personal views in `<rootDirectory>/personal-views.json`; unseen state in existing `<rootDirectory>/seen-versions.json`; note `created_at` in Markdown YAML frontmatter  
**Testing**: XCTest (`SpitiTests` on Mac Catalyst), `apps/ios/scripts/check-ios-guardrails.py`, `SpitiUIReview` / simulator screenshot verification  
**Target Platform**: iOS 26.0+ (iPhone & iPad) and Mac Catalyst (macOS arm64)  
**Project Type**: Native Apple mobile + desktop app (`apps/ios/Spiti`)  
**Performance Goals**: Instant interactive filter evaluation (<50ms for typical household workspaces of 50–1,000 notes) and smooth 60fps sidebar/list rendering  
**Constraints**: Offline-first, zero `#available(iOS ...)` guards, zero `.ultraThinMaterial`/`.thinMaterial` custom chrome, `pbxproj` kept in sync via `xcodegen`, full VoiceOver & Accessibility XXXL compliance  
**Scale/Scope**: Household workspaces (1–20 members, tens to low thousands of Markdown notes, 3–30 saved views)

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: PASS — Household-shared views require active peer membership (enforced by `setPathSettings` approval check) and never grant automated agent permissions; deleting/editing shared views clearly labels household impact.
- **II. Privacy by Default**: PASS — Personal views ("Pin for me") remain strictly local in `<rootDirectory>/personal-views.json` and never leave the device; no external services or telemetry added.
- **III. Clear App Ownership**: PASS — Reuses existing `SETTINGS_ROOM` (`.settings.json`) and keeps Markdown notes as the readable, editable source of truth (`created_at` is plain YAML frontmatter).
- **IV. Reliable and Reversible Changes**: PASS — `SETTINGS_ROOM` writes preserve unrelated keys (`appearance`, `auto_hide_properties`, `children`), work offline, and reconcile via CRDT; `PersonalViewsStore` uses atomic writes.
- **V. Verification on Real Workflows**: PASS — Unit tests in `SpitiTests` use disposable temp stores; simulator UI verification uses synthetic data; `check-ios-guardrails.py` runs before commit.

*Post-Design Re-Check*: All 5 principles remain satisfied with zero violations.

## Project Structure

### Documentation (this feature)

```text
specs/034-saved-search-views/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   └── saved-views-contract.md
└── tasks.md
```

### Source Code (repository root)

```text
apps/ios/Spiti/
├── SavedViewModels.swift          # NEW: SavedView, FilterGroup, FilterNode, FilterRule, defaults, JSON codec
├── SavedViewEvaluator.swift       # NEW: Pure predicate evaluator, dynamic Me/TODAY, counts, unread status
├── PersonalViewsStore.swift       # NEW: Atomic per-group local store for "Pin for me" views
├── LayeredSettings.swift          # EDIT: Accessors for saved_views & saved_views_seeded on SettingsNode
├── NoteDocument.swift             # EDIT: Parse/set created_at timestamp
├── WorkspaceIndex.swift           # EDIT: Expose createdAt on WorkspaceEntrySummary & snapshots
├── WorkspaceStore.swift           # EDIT: Stamp created_at on createNote; load/save household & personal views; evaluate sidebar view summaries
├── WorkspaceSyncCoordinator.swift # EDIT: Sync helper for persisting household saved views + nudgeSync
├── SearchView.swift               # EDIT: 3-tier progressive Search (Tier 1 casual, Tier 2 facets, Tier 3 Advanced Rules + Save View sheet)
├── SavedViewDetailView.swift      # NEW: Unified renderer for any SavedView (Notes, Todos [nested/grouped/list], Calendar, Contacts) + view menu
├── TodosView.swift                # EDIT: Support TodoViewLayout (.nested, .grouped, .list) and custom filter/items injection
├── WorkspaceSidebarOutlineView.swift # EDIT: Rename Notes -> Home, remove hardcoded Todos/Calendar/Contacts, add Views section with counts & unread dots
├── WorkspaceSidebarDrawerView.swift  # EDIT: Show Home, Agent, Views, Pinned, Notes in compact drawer; support selecting views & Agent
├── WorkspaceSplitView.swift       # EDIT: Replace .calendar/.todos/.contacts with .savedView(id:); wire Views section
├── WorkspaceViews.swift           # EDIT: Remove compactTabView & WorkspaceTab; unified NavigationStack on iPhone with top-bar Search button
├── SpitiCommands.swift            # EDIT: Update Go menu (Home ⌘1, Agent ⌘2, Search ⌘K/⇧⌘F)
└── DESIGN.md                      # EDIT: Document unified navigation & Saved Views patterns

apps/ios/SpitiTests/
└── SavedViewsTests.swift          # NEW: Comprehensive unit tests for AST evaluation, storage, defaults, counts/unread, layouts, created_at
```

**Structure Decision**: Keep all Saved Views domain models, evaluation logic, and personal persistence in three focused, pure-Swift files (`SavedViewModels.swift`, `SavedViewEvaluator.swift`, `PersonalViewsStore.swift`), integrate cleanly with existing `LayeredSettings.swift`, `WorkspaceStore.swift`, `TodosView.swift`, `SearchView.swift`, and the unified sidebar/navigation views, and regenerate `Spiti.xcodeproj` via `xcodegen`.

## Complexity Tracking

No constitution violations; table not needed.
