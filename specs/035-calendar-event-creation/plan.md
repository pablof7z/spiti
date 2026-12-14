# Implementation Plan: Calendar Drag-to-Create Events with Workspace Tree Path Picker

**Branch**: `035-calendar-event-creation` | **Date**: 2026-12-14 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `/specs/035-calendar-event-creation/spec.md`

## Summary

Add drag-to-select date and time range creation directly in Spiti+'s Calendar view (Week timed grid, Week all-day band, Month grid, plus toolbar `+` and empty-state parity), presenting a native Apple Calendar-style event creation popover (Mac/iPad) or sheet (iPhone) where the calendar selector picks a destination path in the workspace tree with fuzzy search (`QuickOpenFuzzyMatcher`) and saves a standard Markdown note with `date`, `date-range`, or `due` YAML frontmatter.

## Technical Context

**Language/Version**: Swift 5.0 (iOS 26.0+ / Mac Catalyst 14.5+)
**Primary Dependencies**: SwiftUI, Foundation, Yams (via `NoteDocument`), `NotesPeer` (via `WorkspaceStore`)
**Storage**: Local + CRDT-synced Markdown files via `WorkspaceStore.createNote(inDirectory:title:body:)`
**Testing**: `XCTest` (`SpitiTests`, runnable on Mac Catalyst and iOS Simulator) + `apps/ios/scripts/check-ios-guardrails.py`
**Target Platform**: iOS 26.0+ (iPhone, iPad) and Mac Catalyst
**Project Type**: Native SwiftUI Apple app (`apps/ios/Spiti`)
**Constraints**: No `#available(iOS ...)` guards, no `.ultraThinMaterial`/`.thinMaterial` custom chrome, keep `project.pbxproj` synced via `xcodegen generate --spec apps/ios/project.yml`.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: User-initiated only (explicit drag or `+` + Save); no autonomous writes; disabled when `store.folderUnavailable`. PASS.
- **II. Privacy by Default**: Zero external network calls; operates purely on local workspace notes and existing CRDT sync. PASS.
- **III. Clear App Ownership**: Plain Markdown files with standard `date` / `date-range` / `due` YAML frontmatter remain human-readable and editable; reuses `NoteDocument`, `WorkspaceStore`, `WorkspaceSidebarTree`, and `QuickOpenFuzzyMatcher`. PASS.
- **IV. Reliable and Reversible Changes**: Collision-safe filename generation (`-2`, `-3`), cancellation discards drafts cleanly without disk writes, standard note deletion/version history applies. PASS.
- **V. Verification on Real Workflows**: Unit tests (`CalendarEventCreationTests`) verify drag math, frontmatter round-trip through `WorkspaceCalendarExtractor`, and fuzzy tree destination ranking; verified via live build + deployment. PASS.

## Project Structure

### Documentation (this feature)

```text
specs/035-calendar-event-creation/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   └── calendar-event-creation.md
└── tasks.md
```

### Source Code (repository root)

```text
apps/ios/Spiti/
├── CalendarEventCreationModel.swift   # NEW: CalendarEventDraft, CalendarEventDragSelection, CalendarEventDragMath, CalendarDestinationPickerModel
├── CalendarEventCreationView.swift    # NEW: Apple Calendar-style popover/sheet + inline fuzzy workspace tree destination selector
├── CalendarView.swift                 # EDIT: drag-to-select gestures, live selection overlays, always-present Week all-day strip, toolbar/empty '+' button, popover/sheet presentation
apps/ios/SpitiTests/
└── CalendarEventCreationTests.swift   # NEW: unit tests for drag math, draft serialization/round-trip, and fuzzy tree destination picker
apps/ios/DESIGN.md                     # EDIT: document Calendar drag-to-create and fuzzy destination picker pattern
```

## Complexity Tracking

No constitution violations. All new state is isolated in pure value types (`CalendarEventCreationModel.swift`) and a focused view (`CalendarEventCreationView.swift`), keeping `CalendarView.swift` edits surgical.
