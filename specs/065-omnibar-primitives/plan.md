# Implementation Plan: Unified Omnibar Primitives, Flat Target Picker & Partial-Open Presets (`065-omnibar-primitives`)

**Branch**: `065-omnibar-primitives` | **Date**: 2026-12-25 | **Spec**: [spec.md](spec.md)
**Input**: Feature specification from `specs/065-omnibar-primitives/spec.md`

## Summary

Unify Spiti+'s Omnibar around a single extracted `LauncherSearchHeaderView` (Row 1 shared `LauncherContextHeaderBar` above full-width Row 2 `QuickOpenTextField`), a real native `SwiftUI.List` for options and flat `Target` selection, orthogonal `Tab` (subtree scope) vs `→` (actions/options) vs `←` (empty-query only) / `⇧Tab` (always step back) navigation, `⌘T` routed through the single `environment.openLauncher(with:)` boundary with `lockedDisposition = .newTab`, removal of inline `|` pipe authoring from the Omnibar (keeping `CommandPipelineEditorSheet`), and fixes for `matchingAutoBindings` (`mayBeMissing`) and multi-step `popScopeLevel`.

## Technical Context

- **Language / Version:** Swift 5 (iOS 26.0 / Mac Catalyst 14.5+, SwiftUI + UIKit `UITextField`)
- **Primary Dependencies:** `SpitiPluginKit`, `NotesPeer` (no Rust changes required)
- **Storage:** Existing `KeymapStore` / `CommandPreferencesFile` (no new persisted schema required)
- **Testing:** `SpitiTests` (`LauncherDrillDownTests`, `LauncherTests`, `CommandPipelineTests`) via `tools/xcode-verify` / `verify-spiti.sh` under Sira admission
- **Target Platform:** iOS 26 & Mac Catalyst (Android: `not-verified`, iOS/Mac UI scope only)
- **Constraints:** `LauncherView.swift` shrinks below its 2,614 non-comment line ceiling by extracting `LauncherSearchHeaderView.swift` and moving pure state transitions to model files; zero new `@Published` properties on `WorkspaceStore`.

## Constitution Check

- **I. Household Control:** `⌘T` and `→`/`←` remain strictly user-triggered interactive navigation with no unapproved automation.
- **II. Privacy by Default:** Zero changes to data collection, logs, or external transmission.
- **III. Clear App Ownership:** Single navigation owner (`OpenDisposition` / `workspace.open-uri`), single header layout owner (`LauncherSearchHeaderView.swift` + shared `LauncherContextHeaderBar`), single launcher-open boundary (`environment.openLauncher(with:)`), single workflow authoring surface (`CommandPipelineEditorSheet`).
- **IV. Reliable and Reversible Changes:** Caret-boundary gating prevents accidental scope loss on `←`; `Esc` always dismisses in 1 press.
- **V. Verification on Real Workflows:** Covered by unit & mounted `UIHostingController` hierarchy/interaction tests in `LauncherDrillDownTests`, `LauncherTests`, and `CommandPipelineTests`, plus `check-ios-guardrails.py`.

## Native UI Commitment & Runtime Evidence Contract

Every UI surface touched or modified by this plan uses real native SwiftUI/UIKit platform components — zero hand-rolled list, menu, or text-field mimics:

| Surface | Native Platform Component | Mounted UIKit Hierarchy / Accessibility Evidence |
| --- | --- | --- |
| **Omnibar modal presentation** | Existing `.sheet` (`UISheetPresentationController`) on compact iOS / floating `UIHostingController` modal overlay on Mac Catalyst (unchanged host container) | Existing `BlockWorkspaceWorkflowTests` + `LauncherTests` mounted `UIHostingController` |
| **Search input (Row 2)** | `UITextField` (`QuickOpenTextField.KeyCommandTextField` via `UIViewRepresentable`) with native `UIKeyCommand` (`Tab`, `⇧Tab`, `↑`, `↓`, `Esc`) and `pressesBegan` (`→`/`←`) | Mounted `UIHostingController` test asserting `UITextField` instance in view hierarchy, identical full-width `frame.minX`/`frame.width` with Row 1 active vs inactive, and `UIKeyCommand` / caret-boundary `→`/`←` / `⇧Tab` behavior |
| **View switcher (`[Recent ⌄]`)** | `SwiftUI.Menu` + `SwiftUI.Picker` (`accessibilityIdentifier: "launcher-view-switcher"`) | Mounted `UIHostingController` accessibility test locating `launcher-view-switcher` at root, switching tabs via the control, and asserting `launcher-view-switcher` is absent whenever `presentation.hasActiveHeaderContext` is true (`lockedDisposition`, `activeScope`, `commandOptions`, `composition`) |
| **Top context strip (Row 1)** | Single shared `LauncherContextHeaderBar` using native `SwiftUI.ScrollView(.horizontal)` + `ScrollViewReader` + native `SwiftUI.Button` (`"launcher-context-back"`, `"launcher-context-clear"`) + `SwiftUI.Label` / `SwiftUI.Text` (system SF Symbols via `Image(systemName:)`, zero custom press mimics or custom-drawn chevrons) | Mounted `UIHostingController` test asserting a mounted UIKit `UIScrollView`, Row 1 geometry strictly above `UITextField` (`maxY <= textField.minY`), and accessibility-driven runtime interactions activating `"launcher-context-back"` (pops 1 context tier) and `"launcher-context-clear"` (clears Row 1 context) |
| **Row 1 content slots (`LauncherScopeBar`, `LauncherCommandOptionsHeaderView`, `LauncherPipelineHeaderView`)** | Native `SwiftUI.Button` for clickable breadcrumb/parameter segments, `SwiftUI.Label` / `SwiftUI.Text` for badges (`"launcher-locked-disposition-badge"`, `"launcher-scope-actions-badge"`), and `Image(systemName:)` separators; `launcher-composition-pipe-button` removed from `LauncherPipelineCompositionView` | Mounted `UIHostingController` test asserting Row 1 mounting above `UITextField`, absence of `launcher-composition-pipe-button`, and accessibility-targeted tap on breadcrumb `SwiftUI.Button` segments |
| **Command Options & Flat `Target` Picker (Row 3)** | **`SwiftUI.List`** (`.listStyle(.plain)`) backed by UIKit `UICollectionView` / `UITableView` (replaces `ScrollView` + `LazyVStack`); rows use native `SwiftUI.Button` + `SwiftUI.Label` / `SwiftUI.Text` (zero custom press-highlight `ButtonStyle` or custom-drawn chevrons); text parameter entry reuses `QuickOpenTextField` (`UITextField`) in Row 2 | Mounted `UIHostingController` test asserting a mounted `UICollectionView` or `UITableView` inside `LauncherCommandOptionsListView`, locating `"launcher-option-row-option.target"`, flat disposition rows, and `"launcher-option-row-option.execute"` by accessibility identifier, verifying selection returns to `Execute` and `⌘↩` apply-and-execute |
| **Footer status bar (Row 4)** | Existing compact SwiftUI footer `HStack` (`targetFooter` — read-only live shortcut hints, not interactive toolbar chrome; unchanged) | Existing `LauncherTests` footer verb assertions |
| **Multi-step Workflow Editor** | Existing `CommandPipelineEditorSheet` (`SwiftUI.NavigationStack` + `SwiftUI.Form` with `.formStyle(.grouped)` inside `.sheet` / `UISheetPresentationController`) | Existing `CommandPipelineNativeUITests` + `CommandPipelineTests` verifying auto-binding of `mosaico.send` → `workspace.open-uri` |

## Architecture & Module Ownership

### 1. Single Shared Row 1 Header & Extracted `LauncherSearchHeaderView.swift`
- Extract `LauncherSearchHeaderView.swift` (new cohesive single-owner file, shrinking `LauncherView.swift` well below its line ceiling) containing:
  - `LauncherContextHeaderBar`: ONE shared Row 1 container (consistent 12pt typography, optional leading back `Button`, scrollable content slot, trailing clear `Button` with `accessibilityIdentifier: "launcher-context-clear"`).
  - `LauncherSearchHeaderView`: owns the unified 2-tier `VStack` (Row 1 `LauncherContextHeaderBar` when `presentation.hasActiveHeaderContext`, Row 2 full-width `QuickOpenTextField` with `launcher-view-switcher` hidden whenever Row 1 is active).
- `LauncherScopeBar`, `LauncherCommandOptionsHeaderView`, and `LauncherPipelineHeaderView` become lightweight content views plugged into `LauncherContextHeaderBar` (zero duplicated bar chrome, back buttons, or close buttons).

### 2. Pure Model State Machine (`CommandTarget.swift`, `LauncherModel.swift`, `LauncherDrillDownModel.swift`)
- **`LauncherPresentationState`** (`CommandTarget.swift`):
  - Adds `var lockedDisposition: OpenDisposition? = nil`.
  - Adds single projected `var hasActiveHeaderContext: Bool` (`spec.pathScope != nil || commandOptions != nil || composition != nil || lockedDisposition != nil`) — single source of truth used by `LauncherSearchHeaderView` to show Row 1 and hide `launcher-view-switcher`.
  - Single-owner disposition resolution:
    - Outside `commandOptions` (existing path / prospective path): `presentation.effectiveDisposition(modifierOverride:)` returns `modifierOverride ?? lockedDisposition`.
    - Inside `commandOptions`: `commandOptions.selectedDisposition` is the sole owner (seeded once on drill-in from `lockedDisposition ?? dispositionSupport.defaultDisposition`). On `.root` execute (or `applyAndExecute` on a non-disposition parameter row), resolve `modifierOverride ?? commandOptions.selectedDisposition`; on `applyAndExecute` for a `.dispositionLeaf` row, execute with the newly applied `commandOptions.selectedDisposition` without letting the submit chord's modifier override the explicitly chosen `Target`.
  - Adds pure `mutating func popTopContext(hasVisibleDescendants: Bool) -> LauncherPopOutcome` governing step-back order:
    1. If `commandOptions != nil`: `drillOut()` (restoring parent selection on exit).
    2. Else if `composition != nil`: step back parameter (`activeParameterIndex > 0`), OR step back to previous step (`activeStepIndex > 0`, fixing the Step-2 Backspace bug!), OR exit composition.
    3. Else if `spec.pathScope != nil`: pop scope level.
    4. Else if `lockedDisposition != nil`: clear `lockedDisposition = nil`.
  - When drilling into `commandOptions` via `→` while `lockedDisposition != nil`, `LauncherCommandOptionsSession` is seeded with `initialDisposition: presentation.lockedDisposition ?? dispositionSupport.defaultDisposition` and `commandOptions` owns Row 1 while active (no conflicting dual disposition badge).
- **`LauncherDrillDownModel.swift`**:
  - `LauncherCaretBoundary.canDrillOut` returns `textLength == 0` ONLY (never fires on non-empty text).
  - `LauncherCommandOptionsTier`: delete `.splitDirection` tier; `LauncherOptionRow.Kind`: delete `.splitDirectionBranch`.
  - `LauncherDispositionOptionTree.targetRows`: projects exclusively from the single compiler-checked exhaustive `OpenDisposition.pickerOrder` catalog (owned by `OpenDisposition.swift`) filtered by `supported: Set<OpenDisposition>` into one flat filterable list (no nested split sub-tier, no hand-stitched `.externalApp` outside `OpenDisposition`).
  - `LauncherCommandOptionsSession.drillIn` & `commitTextParameter`: return to `.root` with `selectedRowID = Self.executeRowID` after updating any disposition or parameter value.
  - `LauncherCommandOptionsSession.applyAndExecute(row:)`: composes `drillIn(row: row, allowExecute: false)` and returns `.execute` when `.updatedValue`.
- **`LauncherModel.swift`**:
  - Parameterize existing `LauncherRanker.tabTransition` into `LauncherRanker.drillTransition(mode: LauncherDrillMode, ...)` (`.tab` vs `.rightArrow`), where `.rightArrow` on a folder enters `.lockTargetActions` directly while `.tab` enters `.enterSubtree` (zero duplicated non-folder branches).

### 3. Single `⌘T` Launcher-Open Boundary & Pipeline Auto-Binding
- **`WorkspaceCommandDispatcher.swift`**:
  - Route `CommandID.newTab` (`⌘T`) through the existing single launcher-opening boundary (`environment.openLauncher(with: LauncherPresentationState(spec: LauncherPresetSpec(tab: .paths, pathScope: nil, query: ""), lockedDisposition: .newTab))`) — zero dual path bypassing `openLauncher`.
- **`QuickOpenTextField.swift`**:
  - Add `onShiftTab: (() -> Void)? = nil` wired to `UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(handleShiftTab))`.
  - Remove `onPipe` (`|`) interception.
- **`LauncherPipelineCompositionView.swift`**:
  - Remove `+ |` pipe button (`launcher-composition-pipe-button`) and `onTapPipe`.
- **`ExecutableCommand.swift`**:
  - Update `matchingAutoBindings` to reuse `param.semanticType.isTypedForPipeAutoBinding`: prefer the most recent matching upstream output where `mayBeMissing != true`, and fall back to the most recent matching upstream output where `mayBeMissing == true` when no guaranteed match exists.

## Runtime Signal Trace

- **Trigger & Direction:** User keyboard events (`⌘T` via `WorkspaceCommandRouter`, `Tab`/`⇧Tab`/`↑`/`↓`/`Esc` via `UIKeyCommand`, `→`/`←` via `pressesBegan`, `↩`/`⌘↩` via `UITextFieldDelegate` / `UIKeyCommand`) push synchronously on `@MainActor`. Zero polling or timers.
- **Wakeup Work & Blast Radius:**
  - `⌘T` opens `@Observable LauncherSessionController` with `lockedDisposition = .newTab` and runs one synchronous `LauncherRanker.rank` pass on cached in-memory `WorkspaceEntrySummary` items (no disk I/O or FFI).
  - `Tab`/`→`/`←`/`⇧Tab` mutate only `@Binding var presentation: LauncherPresentationState` on `@MainActor` (invalidating only `LauncherView` and `LauncherSearchHeaderView`; zero `@Published` mutations on `WorkspaceStore`).
  - `↩`/`⌘↩` dismiss `LauncherSessionController` and dispatch the selected command or `workspace.open` navigation through `WorkspaceCommandRouter` / `WorkspaceNavigator` with the resolved `OpenDisposition`.
- **Uncancelled Blocking FFI:** None added.
