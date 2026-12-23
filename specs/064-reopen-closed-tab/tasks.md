# Tasks: Reopen Closed Tab (`⇧⌘T`)

**Branch**: `064-reopen-closed-tab` | **Plan**: [plan.md](plan.md)

## Phase 1: Models & Shared Primitives
- [X] T001 Add `ClosedTabSnapshot`, `ClosedPaneSnapshot`, `ClosedWorkspaceEntry`, `SplitNode.RemovedPaneMetadata`, `WorkspaceTab.strippingLeaves(where:)`, and `WorkspacePaneState` sanitization/path-reconciliation helpers in `apps/ios/Spiti/WorkspaceLayoutModels.swift`.

## Phase 2: Controller Closed-History & Reconciliation
- [X] T002 Add `maxClosedHistoryCount`, `@Published closedHistoryByLayout`, `canReopenClosedTab`, recording in `closeTab`/`closePane`/`resetSinglePaneToEmpty`/`closeOtherTabs`, `reopenClosedTab()`, `deleteLayout` cleanup, and unified reconciliation (`currentSnapshot`, `remapMovedPaths`, `handleDeletedNotes`, `reconcileDeletedNotes`, `sanitizeAgainstStore`) in `apps/ios/Spiti/WorkspaceLayoutController.swift`.

## Phase 3: Command, Keymap, Menu Bar, and Launcher Wiring
- [X] T003 Add `CommandID.reopenClosedTab = "tabs.reopen-closed"` in `apps/ios/Spiti/CommandTarget.swift`.
- [X] T004 Register `CommandID.reopenClosedTab` (`⇧⌘T`) and reassign `CommandID.calendarToday` `macDefault` to `⌃⌘T` in `apps/ios/Spiti/KeymapStore.swift`.
- [X] T005 Wire `CommandMenuCapabilities.hasReopenClosedTab`, catalog entry, and File menu `Button("Reopen Closed Tab")` in `apps/ios/Spiti/SpitiCommands.swift`.
- [X] T006 Wire `macReopenClosedTabAction`, `CommandMenuCapabilities`, Launcher action, and `dispatchCommandTarget` in `apps/ios/Spiti/WorkspaceViews.swift`.

## Phase 4: Tests & Verification
- [X] T007 Add comprehensive unit tests in `apps/ios/SpitiTests/WorkspaceLayoutTests.swift` and verify `apps/ios/SpitiTests/KeymapStoreTests.swift`.
- [X] T008 Run `python3 apps/ios/scripts/check-ios-guardrails.py` and `tools/xcode-verify test` for `WorkspaceLayoutTests` and `KeymapStoreTests`.
