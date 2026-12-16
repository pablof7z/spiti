# Tasks: Kanban Nested Child Notes

**Input**: Design documents from `/specs/050-kanban-nested-notes/`
**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/kanban-nested-notes-contract.md

## Phase 1: Foundational Models & Evaluation

- [X] T001 Add `KanbanChildNotesMode` (custom `Decodable` honoring `decoder.requiresCanonicalSavedQuery`), `KanbanBoardConfig.childNotes`, and `KanbanColumn.childPropertyKey` (normalized in `init`, `init(from:)`, and `encode`) per `data-model.md` in `apps/ios/Spiti/SavedViewModels.swift`
- [X] T002 Add `KanbanChildCardItem`, `KanbanCardItem`, `KanbanColumnBucket.cards` (with computed `entries` and compatibility `init(..., entries:)`), hierarchy folding by nearest matching ancestor (`foo.md` preferred over `foo/README.md`, ignoring empty root `""`), and per-column `childPropertyKey` resolution (with `KanbanPropertyRule.isAssigneeKey` + `HouseholdRoster` formatting) in `apps/ios/Spiti/SavedViewEvaluator.swift`
- [X] T003 Add `rosterSignature: WorkspaceMentions.RosterSignature` to `SavedViewDetailView.EvaluationCacheKey` so grouped child `assigned_to` badges stay fresh on roster updates in `apps/ios/Spiti/SavedViewDetailView.swift`

---

## Phase 2: User Stories 1 & 2 - Grouped/Hidden Modes, Schematic Picker, Card Interactions

- [X] T004 [P] [US1] Update `KanbanBoardView.swift` (`KanbanCompactBoardView` and `KanbanWideBoardView`) to iterate `bucket.cards`, count `bucket.cards.count`, and pass `card: KanbanCardItem` + `onOpenChild: (String) -> Void` to `KanbanCardView` in `apps/ios/Spiti/KanbanBoardView.swift`
- [X] T005 [P] [US2] Update `KanbanCardView.swift` to accept `card: KanbanCardItem` + `onOpenChild: (String) -> Void`, render compact tap-to-open attached child rows below a `Divider` with trailing `propertyValue` capsule, cap at 5 visible rows with an inline `Show N more` / `Show less` toggle, and apply `.buttonStyle(.plain)` + `.contentShape(Rectangle())` on every `Button` in `apps/ios/Spiti/KanbanCardView.swift`
- [X] T006 [US1] Add the Apple-style 3-tile schematic `Nested Notes` picker (`Separate`, `Grouped`, `Hidden`) using native `SwiftUI.Button` tiles with `.buttonStyle(.plain)` and neutral semantic colors in `KanbanColumnsEditorSheet`, and normalize `childPropertyKey` on Save in `apps/ios/Spiti/KanbanColumnsEditorSheet.swift`

---

## Phase 3: User Story 3 - Per-Column Child Row Property Setting

- [X] T007 [US3] Add the `Child Row Property` section (after `Matching Rules`, outside `if !column.isFallback`) with native `SwiftUI.TextField` (`accessibilityIdentifier("kanban-column-child-property-field")`) and native `SwiftUI.Menu` quick-pick (`None`, `status`, `phase`, `assigned_to`) in `KanbanColumnRuleEditorView` in `apps/ios/Spiti/KanbanColumnsEditorSheet.swift`

---

## Phase 4: Tests, Audit & Verification

- [X] T008 Add unit tests for `.separate`, `.grouped`, `.hidden`, depth-2 hiding, `task3` exclusion, root `README.md` non-containment, `foo.md` vs `foo/README.md`, missing intermediate folder, no-fallback invisible parent, live search promotion, `childPropertyKey` + `assigned_to` roster resolution, `Codable` canonical/lenient round-trip, and positive `UIHostingController` hierarchy tests (`testGroupedKanbanBoardMountsNativeCollectionViewListHierarchy`, `testKanbanColumnsEditorMountsNativeListAndSchematicPicker`, `testKanbanColumnRuleEditorMountsNativeFormAndTextField`) in `apps/ios/SpitiTests/KanbanTests.swift`
- [X] T009 Run `python3 apps/ios/scripts/check-ios-guardrails.py` and `xcodebuild test` for `SpitiTests/KanbanTests` and fix any failures
