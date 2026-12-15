# Implementation Plan: Fizzy-Style Kanban View

**Branch**: `042-kanban-view` | **Date**: 2026-12-14 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `specs/042-kanban-view/spec.md`

## Summary

Add **Kanban** as a fifth `View as:` presentation in Spiti+ Saved Views (alongside Notes, Todos, Calendar, and Contacts), inspired by 37signals' **Fizzy**. A Saved View's board filter selects matching Markdown notes as cards; each column defines an ordered set of writable YAML frontmatter `key: value` rules (including `empty`/`null` and dynamic `assigned_to: me`). Placement uses left-to-right first-match-wins with a toggleable `Maybe?` catch-all column, and moving a card writes only the target column's explicit keys via `NoteDocument` while preserving the note body and unrelated properties. Wide screens (Mac/iPad) render Fizzy-style folded vertical strips alongside native `SwiftUI.List` columns with drag-and-drop; compact iPhone screens render a native `SwiftUI.List` (`.insetGrouped`) with collapsible `Section(isExpanded:)` sections and one-tap "Move to…" actions.

## Technical Context

**Language/Version**: Swift 5.0 (Xcode project generated via `xcodegen` from `apps/ios/project.yml`)
**Primary Dependencies**: SwiftUI, UIKit, Foundation, Yams (6.2.2), swift-markdown, NotesPeer (Rust FFI)
**Storage**: Local-first Markdown files with YAML frontmatter (`NoteDocument`); household-shared Saved Views in root `.settings.json` (per-view CRDT map); personal Saved Views in `personal-views.json`
**Testing**: XCTest (`SpitiTests` unit tests + `UIHostingController` live UIKit hierarchy tests) + `SpitiUIReviewTests` + `python3 apps/ios/scripts/check-ios-guardrails.py`
**Target Platform**: iOS 26.0+ (iPhone, iPad, Mac Catalyst) — direct iOS 26 APIs, no `#available(iOS ...)` fallbacks
**Project Type**: Native Apple multi-form-factor app (`apps/ios/Spiti`)
**Performance Goals**: Instant board re-evaluation on inline search/sort/move; zero main-thread synchronous folder reconciles; sublinear catalog loads preserved
**Constraints**: Plain readable Markdown source of truth (Constitution III); explicit user-driven mutations only, no silent background auto-close (Constitution I & IV); 100% real native SwiftUI/UIKit controls (no `.ultraThinMaterial`/`.thinMaterial` fake chrome or hand-rolled list/disclosure mimics)
**Scale/Scope**: Household workspaces with tens to hundreds of notes per project board and 2–10 columns per Kanban view

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

- **I. Household Control**: PASS — No background automation or auto-close mutations; every frontmatter change is triggered explicitly by a user drag or "Move to…" action and respects note locks (`lock: true`).
- **II. Privacy by Default**: PASS — All evaluation and frontmatter edits stay local/peer-synced within the household workspace; no external services or diagnostic content leaks.
- **III. Clear App Ownership**: PASS — Kanban lives cleanly inside Spiti+'s existing Saved Views and uses plain, human-readable YAML frontmatter in Markdown notes as the single source of truth.
- **IV. Reliable and Reversible Changes**: PASS — Moves use `NoteDocument`'s validated frontmatter writer, touch only the target column's explicit keys, leave note bodies and unrelated properties untouched, and converge via normal peer sync.
- **V. Verification on Real Workflows**: PASS — Unit tests, positive runtime UIKit hierarchy tests, `check-ios-guardrails.py`, and synthetic-data simulator reviews across iPhone, iPad, and Mac Catalyst (Light/Dark + Accessibility Dynamic Type).

## Project Structure

### Documentation (this feature)

```text
specs/042-kanban-view/
├── plan.md
├── research.md
├── data-model.md
├── quickstart.md
├── contracts/
│   └── kanban-view-contract.md
└── checklists/
    └── requirements.md
```

### Source Code (repository root)

```text
apps/ios/
├── project.yml                         # Regenerate Spiti.xcodeproj after adding new Swift files
├── Spiti/
│   ├── SavedViewModels.swift           # Add .kanban to SavedViewPresentation + KanbanBoardConfig/Column/Rule models
│   ├── SavedViewEvaluator.swift        # Add Kanban evaluation (first-match-wins, Maybe? bucket, sidebar count)
│   ├── WorkspaceStore.swift            # Add applyKanbanMove(path:to:...) with lock check & overlap detection
│   ├── SavedViewFilterEditor.swift     # Expose Kanban options (Columns…, Show "Maybe?" toggle) in native Menu
│   ├── SavedViewDetailView.swift       # Render KanbanBoardView when viewAs == .kanban + wire move/editor sheets
│   ├── SearchView.swift                # Support .kanban in Search preview / Save View flow
│   ├── KanbanBoardView.swift           # [NEW] Adaptive container (KanbanWideBoardView + KanbanCompactBoardView)
│   ├── KanbanCardView.swift            # [NEW] Lightweight note card row content + "Move to…" context menu
│   └── KanbanColumnsEditorSheet.swift  # [NEW] Native .sheet Form/List column & property-rule editor
└── SpitiTests/
    ├── KanbanTests.swift               # [NEW] Matching, write-back, lock, overlap, codable, & UIKit hierarchy tests
    └── SavedViewsTests.swift           # Extend presentation/serialization tests for .kanban
```

**Structure Decision**: Extends the existing `apps/ios/Spiti/` Saved Views subsystem directly with three focused new view files (`KanbanBoardView.swift`, `KanbanCardView.swift`, `KanbanColumnsEditorSheet.swift`) and one dedicated test file (`KanbanTests.swift`), keeping `project.pbxproj` regenerated via `xcodegen`.

## Native UI Surface Mapping & Runtime Hierarchy Verification

Every new and modified UI surface in `apps/ios/Spiti/` uses authentic Apple platform components (iOS 26.0+ / Mac Catalyst):

| UI Surface | Real Native Platform Class | Guardrail / HIG Compliance | Positive Runtime UIKit Hierarchy Test (`KanbanTests.swift`) |
| --- | --- | --- | --- |
| View Options Menu (`View as: Kanban`, `Columns…`, `Show "Maybe?" Column`, `Sort`) | `SwiftUI.ToolbarItemGroup` + native `SwiftUI.Menu` + `SwiftUI.Toggle` + `SwiftUI.Button` (inside existing `SavedViewDisplayMenu` / `.toolbar`) | No custom material overlays or floating popovers | `testSavedViewKanbanToolbarMountsNativeMenu`: mount `SavedViewDetailView` (in `NavigationStack`) with `viewAs == .kanban` in `UIHostingController`, force layout, assert `UINavigationBar` exists and `SavedViewDisplayMenu` exposes Kanban options |
| Compact iPhone Board (`KanbanCompactBoardView`) | `SwiftUI.List` (`.listStyle(.insetGrouped)`) + native collapsible `SwiftUI.Section(isExpanded:)` + native `.contextMenu` / `SwiftUI.Menu` ("Move to…") | Real `UICollectionView` + `UICollectionViewListCell` + native system disclosure chevrons (no hand-rolled accordion or custom chevron) | `testCompactBoardMountsRealUICollectionViewAndCells`: mount populated `KanbanCompactBoardView` in `UIHostingController`, force layout, assert both `UICollectionView` and `UICollectionViewListCell` exist in the live UIKit view hierarchy |
| Regular Mac/iPad Board (`KanbanWideBoardView`) | `SwiftUI.ScrollView(.horizontal)` + per-column `SwiftUI.List` (`.listStyle(.plain)`, `.scrollContentBackground(.hidden)`) for expanded columns + native `SwiftUI.Button` in expanded column header to fold + native `SwiftUI.Button` for folded vertical strips + native `.draggable` / `.dropDestination` + `.contextMenu` | Real `UIScrollView` + per-column `UICollectionView` + `UICollectionViewListCell` (no `VStack`/`ForEach`/`Divider` fake lists); solid semantic colors (no `.ultraThinMaterial`/`.thinMaterial` chrome) | `testWideBoardMountsRealScrollViewAndColumnCollectionViews`: mount populated `KanbanWideBoardView` (with expanded and folded columns) in `UIHostingController`, force layout, assert horizontal `UIScrollView`, per-column `UICollectionView`, and `UICollectionViewListCell` exist in the live UIKit view hierarchy |
| Card Row & Actions (`KanbanCardView`) | Native `SwiftUI.Button` inside a `SwiftUI.List` row (never `.onTapGesture` on a custom `VStack`) for opening the source note, paired with native `.contextMenu` and an explicit native `SwiftUI.Menu` ("Move to…") for one-tap accessible moves | Native `UICollectionViewListCell` row behavior, VoiceOver focus/actions, and system menu presentation | Covered by `testCompactBoardMountsRealUICollectionViewAndCells` and `testWideBoardMountsRealScrollViewAndColumnCollectionViews` asserting populated `UICollectionViewListCell` instances in the live `UIHostingController` tree |
| Column & Rule Configuration (`KanbanColumnsEditorSheet`) | Native `.sheet` + `SwiftUI.NavigationStack` + `.toolbar` (`SwiftUI.ToolbarItem` with `SwiftUI.Button` for Cancel/Save/Add and `SwiftUI.EditButton`) + `SwiftUI.Form` / `SwiftUI.List` (`.listStyle(.insetGrouped)`) + `.onMove` + `.onDelete` + `SwiftUI.Toggle` + `SwiftUI.Picker` + `SwiftUI.TextField` + `SwiftUI.NavigationLink` | Standard iOS/macOS grouped settings sheet with native navigation bar buttons, drag-reorder handles, and swipe-to-delete | `testColumnsEditorMountsRealNavigationAndCollectionView`: mount `KanbanColumnsEditorSheet` in `UIHostingController`, force layout, assert `UINavigationBar`, `UICollectionView`, and `UICollectionViewListCell` exist in the live UIKit view hierarchy |
| Empty Board & Zero-Columns States (`KanbanBoardView`) | `SwiftUI.ContentUnavailableView` with native `SwiftUI.Button` actions inside the `actions:` closure (adjust filters / clear search for empty board; add column / enable `Maybe?` when all explicit columns are deleted with `Maybe?` off) | Authentic Apple empty-state presentation (no hand-rolled `VStack`/`Image`/`Text` empty-state mimic) | `testEmptyBoardStatesMountRealContentUnavailableActions`: mount both empty-board and zero-columns states of `KanbanBoardView` in `UIHostingController`, force layout, assert real `UIButton` controls exist in the live UIKit view hierarchy |
| Locked Note Refusal & First-Match Overlap Feedback | Native SwiftUI `.alert` (system `UIAlertController`) with concise plain-language message and native `OK` `Button` for both locked-note refusal and first-match-wins overlap notice | Pure system alert presentation; zero hand-rolled bottom banners or `.ultraThinMaterial`/`.thinMaterial` chrome | Verified via deterministic unit state assertions on the `.alert` presentation bindings in `KanbanTests.swift` |

## Implementation Phases

1. **Models & Evaluation (`SavedViewModels.swift`, `SavedViewEvaluator.swift`)**:
   - Add `.kanban` to `SavedViewPresentation` and `KanbanBoardConfig`, `KanbanColumn`, `KanbanColumnColor`, `KanbanPropertyRule`, `KanbanRuleTarget` to `SavedViewModels.swift`.
   - Implement `SavedViewEvaluator.evaluateKanban` (board filter + inline search → sorted notes → left-to-right first-match-wins across explicit columns → optional `Maybe?` catch-all bucket → sidebar `matchingCount` and `hasUnread`).
2. **Frontmatter Write-Back (`WorkspaceStore.swift`)**:
   - Add `WorkspaceStore.applyKanbanMove(path:to:)` reusing `NoteDocument` property mutation APIs, enforcing `!doc.isLocked`, normalizing assignee keys (`assigned_to` / `Assigned to`), resolving `currentUser`, and returning typed move outcomes including earlier-column overlap detection.
3. **Native Kanban UI (`KanbanBoardView.swift`, `KanbanCardView.swift`, `KanbanColumnsEditorSheet.swift`, `SavedViewDetailView.swift`, `SavedViewFilterEditor.swift`, `SearchView.swift`)**:
   - Build `KanbanWideBoardView` (Mac/iPad folded vertical strips + native `List` columns + `.draggable`/`.dropDestination`) and `KanbanCompactBoardView` (iPhone native `.insetGrouped` `List` with collapsible `Section(isExpanded:)` + "Move to…" menu).
   - Build `KanbanColumnsEditorSheet` (`NavigationStack` + `Form`/`List` with `.onMove`, `.onDelete`, rule editor, color picker, folded toggle, `Maybe?` toggle, and validation).
   - Wire `.kanban` into `SavedViewDetailView`, `SavedViewFilterEditor`, and `SearchView`.
4. **Verification (`KanbanTests.swift`, `SavedViewsTests.swift`, `project.yml`, Simulator Review)**:
   - Regenerate `Spiti.xcodeproj` via `xcodegen`, run `check-ios-guardrails.py`, run `KanbanTests` (including all 5 `UIHostingController` live UIKit hierarchy tests) and `SavedViewsTests`, and run synthetic-data simulator checks across iPhone, iPad, and Mac Catalyst.

## Post-Design Constitution Re-Check

All five constitutional principles remain satisfied with zero exceptions: plain Markdown frontmatter source of truth, explicit user-initiated writes with lock protection, forward-compatible `.settings.json` storage, and full native UI + automated test verification.
