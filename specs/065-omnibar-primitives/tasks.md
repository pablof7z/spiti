# Tasks: Unified Omnibar Primitives (`065-omnibar-primitives`)

## Phase 1 — Pure Model State Machine & Pipeline Auto-Binding
- [X] T001 Restrict `LauncherCaretBoundary.canDrillOut` to `textLength == 0`, delete `.splitDirection` / `.splitDirectionBranch`, flatten `LauncherDispositionOptionTree.targetRows` directly from `supported: Set<OpenDisposition>`, return `selectedRowID = Self.executeRowID` on value update, and add `applyAndExecute(row:)` in `apps/ios/Spiti/LauncherDrillDownModel.swift`.
- [X] T002 Parameterize `LauncherRanker.tabTransition` into `LauncherRanker.drillTransition(mode: .tab | .rightArrow, ...)` in `apps/ios/Spiti/LauncherModel.swift`.
- [X] T003 Add `lockedDisposition`, `hasActiveHeaderContext`, `effectiveDisposition(modifierOverride:)`, and `popTopContext(hasVisibleDescendants:)` to `LauncherPresentationState` in `apps/ios/Spiti/CommandTarget.swift`.
- [X] T004 Update `ExecutableCommandDescriptor.matchingAutoBindings` to prefer `!mayBeMissing` and fall back to `mayBeMissing: true` using `isTypedForPipeAutoBinding` in `apps/ios/Spiti/ExecutableCommand.swift`.

## Phase 2 — Extracted Native Header, Native List Options, & `⌘T` Single Boundary
- [X] T005 Add `onShiftTab` (`⇧Tab` `UIKeyCommand`) and remove `onPipe` (`|`) interception from `apps/ios/Spiti/QuickOpenTextField.swift`.
- [X] T006 Extract `apps/ios/Spiti/LauncherSearchHeaderView.swift` (`LauncherContextHeaderBar` + `LauncherSearchHeaderView`), adapt `LauncherScopeBar`, `LauncherCommandOptionsHeaderView`, and `LauncherPipelineHeaderView` as lightweight Row 1 slot views, and remove `+ |` from `LauncherPipelineCompositionView.swift`.
- [X] T007 Convert `LauncherCommandOptionsListView` (`apps/ios/Spiti/LauncherCommandOptionsView.swift`) from `ScrollView` + `LazyVStack` to real native `SwiftUI.List` (`.listStyle(.plain)`).
- [X] T008 Wire `LauncherView.swift` to `LauncherSearchHeaderView`, `drillTransition(mode:)`, `popTopContext`, `effectiveDisposition`, and `⌘↩` picker apply-and-execute (shrinking `LauncherView.swift` net line count).
- [X] T009 Route `CommandID.newTab` (`⌘T`) through `environment.openLauncher(with:)` with `tab: .paths` and `lockedDisposition: .newTab` in `apps/ios/Spiti/WorkspaceCommandDispatcher.swift`.

## Phase 3 — Mounted Native UI Tests, Guardrails & Adversarial Interrogate
- [X] T010 Regenerate `apps/ios/Spiti.xcodeproj` with `xcodegen generate --spec apps/ios/project.yml` and run `python3 apps/ios/scripts/check-ios-guardrails.py`.
- [X] T011 Update & add tests in `LauncherDrillDownTests.swift`, `LauncherTests.swift`, and `CommandPipelineTests.swift` covering mounted `UITextField` + `UICollectionView`/`UITableView` (`SwiftUI.List`), `launcher-view-switcher` visibility, full-width `UITextField` geometry, flat `Target` rows, post-picker `Execute` focus, strict `←` empty-only gating, `Tab` vs `→`, `⌘T` locked-disposition open, and `mayBeMissing` auto-binding.
- [X] T012 Run `verify-spiti.sh drive command-palette --platform mac` via Sira, then run `/interrogate` and iterate until clean.
