# Implementation Plan: Kanban Nested Child Notes

**Branch**: `050-kanban-nested-notes` | **Date**: 2026-12-16 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `/specs/050-kanban-nested-notes/spec.md`

## Summary

Add a 3-mode `childNotes` setting (`separate`, `grouped`, `hidden`) to `KanbanBoardConfig` and an optional `childPropertyKey` setting to `KanbanColumn`. Fold matching on-board notes by nearest matching ancestor using `WorkspacePath.companionDirectory(for:)` inside `SavedViewEvaluator.bucketKanbanEntries`, render grouped child rows (capped at 5 with inline expand) inside `KanbanCardView` with per-column formatted property badges, and add an Apple-style 3-tile schematic wireframe selector to `KanbanColumnsEditorSheet` plus a `Child Row Property` editor to `KanbanColumnRuleEditorView`.

## Technical Context

**Language/Version**: Swift 6 (iOS 26.0+ / Mac Catalyst, shared with `apps/backend/search-engine/main.swift`)
**Primary Dependencies**: SwiftUI, UIKit (`UIHostingController`, `UICollectionView`, `UICollectionViewListCell`), Foundation
**Storage**: Saved View ` ```spiti-view ` JSON blocks (`SavedViewDocument`), note `views:` YAML frontmatter (`NoteDocument`), and personal/shared view JSON (`personal-views.json`, `.settings.json`) — backwards-compatible optional fields
**Testing**: XCTest (`SpitiTests/KanbanTests.swift`, `apps/backend/search-engine/Tests/SavedQueryTests.swift`), `python3 apps/ios/scripts/check-ios-guardrails.py`, `verify-spiti`
**Target Platform**: iOS 26.0+ (iPhone, iPad) and Mac Catalyst
**Project Type**: Native Apple SwiftUI/UIKit app + shared Swift search-engine evaluator
**Performance Goals**: Pure O(N * depth) dictionary lookup in `bucketKanbanEntries`; zero extra disk reads or index scans
**Constraints**: Target iOS 26.0+ directly (no `#available`), neutral global `AccentColor` (no terracotta on pickers/badges/icons), no fake material chrome, `project.pbxproj` stays in sync with `project.yml`

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: No new automation or external triggers. Board configuration is user-owned Saved View metadata.
- **II. Privacy by Default**: All evaluation is local over already-indexed workspace entries; no data leaves the device.
- **III. Clear App Ownership**: Model and evaluation live in `SavedViewModels.swift` and `SavedViewEvaluator.swift` (shared by iOS/Mac and backend search-engine); UI lives in `KanbanBoardView.swift`, `KanbanCardView.swift`, and `KanbanColumnsEditorSheet.swift`. Markdown files remain plain human-editable files.
- **IV. Reliable and Reversible Changes**: Moving a grouped card mutates only the parent note via the existing `onMoveCard` path; children are never modified. Legacy views decode cleanly with `childNotes = .separate` and `childPropertyKey = nil`.
- **V. Verification on Real Workflows**: Verified with unit tests in `KanbanTests.swift` (evaluation, serialization, edge cases, and live `UIHostingController` UIKit hierarchy tests), `check-ios-guardrails.py`, simulator screenshot review (light + dark + accessibility type size), and `verify-spiti`.

## Project Structure

### Documentation (this feature)

```text
specs/050-kanban-nested-notes/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   └── kanban-nested-notes-contract.md
├── checklists/
│   └── requirements.md
└── tasks.md
```

### Source Code (repository root)

```text
apps/ios/Spiti/
├── SavedViewModels.swift          # KanbanChildNotesMode, KanbanBoardConfig.childNotes, KanbanColumn.childPropertyKey
├── SavedViewEvaluator.swift       # KanbanCardItem, KanbanChildCardItem, hierarchy folding + property resolution
├── KanbanBoardView.swift          # Pass KanbanCardItem and onOpenPage to KanbanCardView; bucket counts use cards.count
├── KanbanCardView.swift           # Grouped child rows (max 5 + Show N more), per-row tap-to-open, property badge
├── KanbanColumnsEditorSheet.swift # 3-tile schematic Nested Notes picker + per-column Child Row Property editor
└── SavedViewDetailView.swift      # Include WorkspaceMentions.RosterSignature in EvaluationCacheKey for child assigned_to updates

apps/ios/SpitiTests/
└── KanbanTests.swift              # Unit tests for modes/edge cases/Codable + positive UIHostingController hierarchy tests
```

No new Swift source files are required, so `apps/ios/project.yml` and `apps/ios/Spiti.xcodeproj/project.pbxproj` remain unchanged (verified by `check-ios-guardrails.py`).

## Native UI Surface Commitment

Every UI surface touched in `apps/ios/Spiti/` uses real native SwiftUI/UIKit platform classes and has a positive runtime UIKit hierarchy test in `apps/ios/SpitiTests/KanbanTests.swift`:

| UI Surface | Native Platform Class | Runtime Hierarchy Test |
| --- | --- | --- |
| Wide & Compact Kanban columns | `SwiftUI.List` (backed by `UICollectionView` + `UICollectionViewListCell`), `SwiftUI.Section`, `SwiftUI.ScrollView` | `testGroupedKanbanBoardMountsNativeCollectionViewListHierarchy` mounts `KanbanBoardView` in `UIHostingController` and asserts `UICollectionView` and `UICollectionViewListCell` in the live window hierarchy |
| Grouped Kanban card & attached child rows | Single `SwiftUI.List` cell containing `SwiftUI.Button` (parent open + per-child open + `Show N more` toggle), `SwiftUI.Divider`, `SwiftUI.Menu` (Move), `.contextMenu`, `.draggable` | Covered by `testGroupedKanbanBoardMountsNativeCollectionViewListHierarchy` asserting the grouped card renders inside a live `UICollectionViewListCell` |
| Kanban Board Settings (`Nested Notes` schematic picker) | `SwiftUI.NavigationStack` + `SwiftUI.List` (`.insetGrouped`, backed by `UICollectionView` + `UICollectionViewListCell`) + `SwiftUI.Section` + 3 native `SwiftUI.Button` schematic tiles using vector shapes (`RoundedRectangle`, `Capsule`) | `testKanbanColumnsEditorMountsNativeListAndSchematicPicker` mounts `KanbanColumnsEditorSheet` in `UIHostingController` and asserts `UICollectionView` and `UICollectionViewListCell` in the live window hierarchy |
| Column Editor (`Child Row Property`) | `SwiftUI.Form` (backed by `UICollectionView`) + `SwiftUI.Section` (placed after Matching Rules, outside `if !column.isFallback`) + `SwiftUI.TextField` (`UITextField`, id `kanban-column-child-property-field`) + native `SwiftUI.Menu` for quick-pick property keys | `testKanbanColumnRuleEditorMountsNativeFormAndTextField` mounts `KanbanColumnRuleEditorView` (fallback column) in `UIHostingController` and asserts `UICollectionView` and the specific `kanban-column-child-property-field` `UITextField` in the live window hierarchy |

## Complexity Tracking

No constitution violations. No new abstractions, external dependencies, or files beyond the existing Kanban modules.
