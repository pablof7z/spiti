# Data Model: Unified Omnibar Primitives (`065-omnibar-primitives`)

## Core State Transitions & Types

### 1. `LauncherCaretBoundary` (`apps/ios/Spiti/LauncherDrillDownModel.swift`)
- `canDrillIn(textLength:selectionStart:selectionEnd:) -> Bool`: `textLength == 0 || (selectionStart == selectionEnd && selectionEnd == textLength)`
- `canDrillOut(textLength:selectionStart:selectionEnd:) -> Bool`: `textLength == 0` (strictly empty query; never pops while editing non-empty text)

### 2. `LauncherCommandOptionsTier` (`apps/ios/Spiti/LauncherDrillDownModel.swift`)
- Cases: `.root`, `.target`, `.parameter(String)` (deletes `.splitDirection`)
- `LauncherOptionRow.Kind`: deletes `.splitDirectionBranch`; `.target` emits `.dispositionLeaf(OpenDisposition)` directly for every supported disposition in `DispositionSupport`.

### 3. `LauncherCommandOptionsSession` (`apps/ios/Spiti/LauncherDrillDownModel.swift`)
- On `.dispositionLeaf`, `.parameterCompletion`, `.clearParameter`, and `commitTextParameter`: returns to `tierStack = [.root]` with `selectedRowID = Self.executeRowID` (so `↩` executes immediately).
- Supports immediate apply-and-execute when invoked with `⌘↩` (or disposition submit) inside a value picker.

### 4. `LauncherPresentationState` (`apps/ios/Spiti/CommandTarget.swift`)
- Adds optional `lockedDisposition: OpenDisposition? = nil` (carried cleanly on `LauncherPresentationState` — transient session state, not persisted on `WorkspaceStore`).
- When `lockedDisposition != nil`:
  - Row 1 renders a compact top context pill (`Open in New Tab`, etc.) alongside any active `LauncherScopeBar` breadcrumb, with a trailing clear/close button.
  - Row 2 (`QuickOpenTextField`) stays full width with `launcher-view-switcher` hidden.
  - Submitting any path or prospective create/open item applies `explicitModifiers` if held, otherwise `lockedDisposition`.

### 5. `LauncherRanker.rightArrowTransition` (`apps/ios/Spiti/LauncherModel.swift`)
- Separates `Tab` (`tabTransition`: folder → `.enterSubtree`, leaf → `.lockTargetActions`, parameterized command → `.composeCommand`) from `→` (`rightArrowTransition`: folder OR leaf → `.lockTargetActions` straight into actions, command/prospective → `.openOptions` / `.composeCommand`).

### 6. `ExecutableCommandDescriptor.matchingAutoBindings` (`apps/ios/Spiti/ExecutableCommand.swift`)
- Matches typed semantic outputs (`param.semanticType.isTypedForPipeAutoBinding && $0.field.semanticType == param.semanticType`), preferring non-`mayBeMissing` outputs first and falling back to `mayBeMissing: true` outputs when no guaranteed match exists.
