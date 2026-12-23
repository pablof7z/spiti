# Implementation Plan: Reopen Closed Tab (`⇧⌘T`)

**Branch**: `064-reopen-closed-tab` | **Date**: 2026-12-23 | **Spec**: [spec.md](spec.md)

## Summary

Add a bounded, per-layout in-memory closed-tab/pane restore stack to `WorkspaceLayoutController`, exposed on Mac Catalyst via `CommandID.reopenClosedTab` (`"tabs.reopen-closed"`) bound to `⇧⌘T`, File menu **Reopen Closed Tab**, and Launcher. Extract shared leaf-stripping and path-reconciliation primitives on `WorkspaceTab` and `WorkspacePaneState` so live tabs, `currentSnapshot()`, and closed entries share one implementation, and move `CommandID.calendarToday`'s Mac default from `⇧⌘T` to `⌃⌘T` to eliminate same-scope shortcut conflict.

## Technical Context

- **Language / Platform**: Swift 6 / SwiftUI + Mac Catalyst (`apps/ios/Spiti`)
- **State Owner**: `WorkspaceLayoutController` (`@MainActor ObservableObject`) + value models in `WorkspaceLayoutModels.swift`
- **Command / Keymap Surface**: `CommandTarget.swift`, `KeymapStore.swift`, `SpitiCommands.swift`, `WorkspaceViews.swift`
- **Native UI**: Standard SwiftUI `CommandGroup` `Button("Reopen Closed Tab")` in File menu + existing Launcher command row; zero custom views or mimics.
- **Persistence**: Closed-tab history is in-memory per `WorkspaceLayoutID` (capped at 25 entries, cleared on `deleteLayout`); no `WorkspaceLayoutSnapshot` schema bump required. Restored tabs persist immediately via existing `persistImmediately()`.
- **Verification**: `python3 apps/ios/scripts/check-ios-guardrails.py` + `tools/xcode-verify test` for `WorkspaceLayoutTests` and `KeymapStoreTests`.

## Constitution Check

- **I. Household Control**: User-triggered local UI shortcut only; no autonomous or remote actions.
- **II. Privacy by Default**: In-memory per-device layout state only; never synced via `notes-peer` or logged.
- **III. Clear App Ownership**: `WorkspaceLayoutController` remains the sole owner of tab/pane lifecycle and reconciliation.
- **IV. Reliable and Reversible Changes**: Makes accidental tab/pane/batch closes reversible while preserving immediate `onPanesClosed` teardown and stale-target pruning on note moves/deletions.
- **V. Verification on Real Workflows**: Covered by unit tests in `WorkspaceLayoutTests` and `KeymapStoreTests` plus Mac Catalyst Release build & deploy.

## Architecture & File Changes

1. **`apps/ios/Spiti/WorkspaceLayoutModels.swift`**:
   - Add `ClosedTabSnapshot`, `ClosedPaneSnapshot`, and `ClosedWorkspaceEntry` (`tab`, `pane`, `tabBatch`).
   - Add `SplitNode.RemovedPaneMetadata` (`siblingAnchorPaneID: UUID`, `axis: SplitAxis`, `placement: SplitPlacement`, `ratio: Double`) returned alongside `(node, fallbackFocusID)` from `SplitNode.removingPane(id:)`.
   - Add `WorkspaceTab.strippingLeaves(where:) -> WorkspaceTab?` (shared by `currentSnapshot()`, closed-entry sanitization, and deleted-note pruning).
   - Add `WorkspacePaneState.remappingMovedPaths(_:)` and `WorkspacePaneState.pruningDeletedNotes(_:fallbackSelection:)` (shared by live `tabs` and `closedHistoryByLayout`).
   - Add `WorkspacePaneState.sanitizedForClosedHistory()` (clears `pendingAutoFocusPath` and `detailNavPath`, checks `selection.persistedSelection != .empty`).

2. **`apps/ios/Spiti/WorkspaceLayoutController.swift`**:
   - Add `static let maxClosedHistoryCount = 25`.
   - Add `@Published private(set) var closedHistoryByLayout: [WorkspaceLayoutID: [ClosedWorkspaceEntry]] = [:]`.
   - Add `var canReopenClosedTab: Bool`.
   - Record sanitized entries in `closePane(id:)` (only when `remaining != nil` so delegating to `closeTab`/`resetSinglePaneToEmpty` never double-records), `resetSinglePaneToEmpty(id:)`, `closeTab(id:)`, and `closeOtherTabs(keeping:)`.
   - Add `@discardableResult func reopenClosedTab() -> Bool`:
     - Pops most recent entry for `activeLayoutID`.
     - Restores `.tab`, `.pane` (re-splitting `siblingAnchorPaneID` in `tabID` if present, else opening as a new tab), or `.tabBatch` (reinserting in ascending `index` order).
     - Guards against UUID collisions with currently open tabs/panes.
     - Flushes outgoing `activePaneID` and calls `persistImmediately()`.
   - Clear `closedHistoryByLayout[layoutID]` in `deleteLayout(id:)`.
   - Refactor `currentSnapshot()`, `remapMovedPaths(_:)`, `handleDeletedNotes(_:)`, `reconcileDeletedNotes(against:)`, and `sanitizeAgainstStore(_:)` to use the shared `WorkspaceTab`/`WorkspacePaneState` helpers and cover `closedHistoryByLayout`.

3. **`apps/ios/Spiti/CommandTarget.swift`**:
   - Add `static let reopenClosedTab = "tabs.reopen-closed"`.

4. **`apps/ios/Spiti/KeymapStore.swift`**:
   - Reassign `CommandID.calendarToday` `macDefault` to `HotkeyBinding(key: .character("t"), modifiers: [.command, .control])` (`⌃⌘T`; `iPadDefault` unchanged).
   - Add `BuiltInCommandDefinition` for `CommandID.reopenClosedTab`: title `"Reopen Closed Tab"`, `scope: .global`, `host: .menuBar`, `isMacOnly: true`, `macDefault: HotkeyBinding(key: .character("t"), modifiers: [.command, .shift])`, `iPadDefault: nil`.

5. **`apps/ios/Spiti/SpitiCommands.swift`**:
   - Add `var hasReopenClosedTab: Bool = false` to `CommandMenuCapabilities`.
   - Add `CommandID.reopenClosedTab` to `catalogEntries` (unavailable reason `"No recently closed tab"`).
   - Add `Button("Reopen Closed Tab")` right after `Button("New Tab")` in File menu with `.hotkeyShortcut(shortcut(for: CommandID.reopenClosedTab))` and `.disabled(!capabilities.hasReopenClosedTab)`.

6. **`apps/ios/Spiti/WorkspaceViews.swift`**:
   - Add `macReopenClosedTabAction` gated on `layoutController.canReopenClosedTab`, calling `layoutController.reopenClosedTab()` and syncing `sidebarSelection = layoutController.activeSelection`.
   - Wire `hasReopenClosedTab: macReopenClosedTabAction != nil` into `CommandMenuCapabilities`.
   - Add Launcher action (`CommandID.reopenClosedTab`, `"Reopen Closed Tab"`, `systemImage: "arrow.uturn.backward.square"`).
   - Handle `case CommandID.reopenClosedTab:` in `dispatchCommandTarget`.

7. **Tests (`apps/ios/SpitiTests/WorkspaceLayoutTests.swift` & `KeymapStoreTests.swift`)**:
   - Cover tab restore at original index + navigation history, split-tree tab restore, single-tab last-pane reset restore, split-pane restore into parent tab + fallback when sibling/tab closed, `closeOtherTabs` batch restore, empty/transient suppression, 25-entry cap eviction, layout isolation + `deleteLayout` clearing, `remapMovedPaths` + `handleDeletedNotes` + `reconcileDeletedNotes` on closed entries, and `CommandID.reopenClosedTab` / `calendarToday` conflict-free defaults.
