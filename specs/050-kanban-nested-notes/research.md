# Research: Kanban Nested Child Notes

## Decision 1: Hierarchy ownership rule

- **Decision**: Use `WorkspacePath.companionDirectory(for:)` (after normalizing via `WorkspacePath.normalize` and stripping leading `/`) to map every note to its owned subtree (`foo.md` and `foo/README.md` both map to `foo`). Exclude empty companion directories (`""`, i.e., root `README.md`) from acting as parent containers. When both `foo.md` and `foo/README.md` exist in the on-board set, `foo.md` deterministically owns the `foo` key and `foo/README.md` nests under it.
- **Rationale**: Matches `WorkspaceSidebarTree.swift`, `WorkspacePath.navigationTrail`, and `WorkspaceIndex.directoryCards` so Kanban nesting matches the sidebar tree users already see.
- **Alternatives considered**: Pure filesystem directory parent (`parentDirectory(of:)`), rejected because in Spiti a leaf note `feature1.md` can own children in companion folder `feature1/` without being moved to `feature1/README.md`.

## Decision 2: Folding stage in evaluation pipeline

- **Decision**: Run `evaluateEntries` (including `extraSearchText` and archive mode), then determine each entry's column eligibility (explicit column match or fallback column if present), and fold only the on-board entries into a forest by nearest matching ancestor.
- **Rationale**: Prevents non-matching helper docs (`task3` without `status`) from appearing on cards, prevents invisible parents (excluded when no fallback column exists) from swallowing visible children, and automatically promotes matching children during live board search when their parent does not match the search query.
- **Alternatives considered**: Folding over the full `WorkspaceIndex.entries` before filtering, rejected because it requires extra scans and breaks search promotion and helper-doc exclusion.

## Decision 3: Child row property resolution

- **Decision**: Store `childPropertyKey: String?` on `KanbanColumn` (including fallback columns). Resolve each attached child's value inside `SavedViewEvaluator.bucketKanbanEntries` using the parent card's bucket column `childPropertyKey`, formatting assignee keys (`KanbanPropertyRule.isAssigneeKey`) through `HouseholdRoster` / `HouseholdMember.fallbackName(for:)`.
- **Rationale**: Keeps `KanbanCardView` a pure renderer and ensures `assigned_to` displays human-readable member names rather than raw `household-member:<uuid>` tokens.
- **Alternatives considered**: Passing `WorkspaceStore` or roster lookup closures into `KanbanCardView` to re-parse frontmatter at render time, rejected to keep presentation logic out of views and keep evaluation unit-testable in `SavedViewEvaluator`.

## Decision 4: Visual mode picker in KanbanColumnsEditorSheet

- **Decision**: Use a 3-column row of native `SwiftUI.Button` schematic tiles inside a `Section` of the existing `.insetGrouped` `List`, drawing text-free miniature 2-column Kanban diagrams with native SwiftUI shapes (`RoundedRectangle`, `Capsule`) and system semantic colors.
- **Rationale**: Matches Apple's Settings visual layout selector pattern (Appearance / Mail preview), communicates the structural difference at a glance in both light and dark mode without footer prose, and respects the neutral global `AccentColor` guardrail.
- **Alternatives considered**: Segmented `Picker` with a paragraph footer, rejected by user in favor of an Apple-style text-free wireframe illustration.
