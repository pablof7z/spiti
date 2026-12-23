# Feature Specification: Reopen Closed Tab (`⇧⌘T`)

**Feature Branch**: `064-reopen-closed-tab`
**Created**: 2026-12-23
**Status**: Ready for Planning
**Input**: User request: "shift+cmd+t to undo closing a tab would be pretty great"

## User Scenarios & Testing

### User Story 1 - Reopen Accidentally Closed Tab at Original Position (Priority: P1)
As a Spiti+ Mac user, when I close a tab with `⌘W` or the tab close button, pressing `⇧⌘T` (or invoking **File → Reopen Closed Tab** / Launcher **Reopen Closed Tab**) restores that tab at its original position in the tab strip with its split-pane geometry, active pane, and per-pane back/forward navigation history intact.

**Acceptance Scenarios**:
1. **Given** 3 open tabs `[A, B, C]` where `B` is active and has back/forward history `[B0, B1]`, **When** I close `B` and press `⇧⌘T`, **Then** `B` is reinserted at index 1, becomes the active tab, and `⌘[` navigates back to `B0`.
2. **Given** a multi-pane tab `T` with a vertical split at ratio `0.35`, **When** I close `T` and press `⇧⌘T`, **Then** `T` returns with both panes, the same split axis and `0.35` ratio, and the same active pane focused.
3. **Given** a single remaining tab showing a note, **When** I press `⌘W` (resetting the single pane to `.empty`) and then press `⇧⌘T`, **Then** the restored note tab replaces the `.empty` placeholder tab.

### User Story 2 - Reopen Closed Split Pane and Close-Other-Tabs Batches (Priority: P1)
Because `⌘W` (`closeActivePaneOrTab`) closes the active pane when a tab has multiple panes, and tab-strip menus support **Close Other Tabs**, `⇧⌘T` must also undo both operations cleanly.

**Acceptance Scenarios**:
1. **Given** a tab split into panes `[P1, P2]` at ratio `0.4`, **When** I close `P2` with `⌘W` and press `⇧⌘T`, **Then** `P2` is re-split into the same tab beside `P1` with the original axis, placement, and `0.4` ratio, and focused.
2. **Given** a closed split pane whose original tab or sibling pane was subsequently closed, **When** I press `⇧⌘T`, **Then** `P2` reopens cleanly as a new tab without crashing or losing state.
3. **Given** 4 open tabs `[A, B, C, D]`, **When** I invoke **Close Other Tabs** keeping `B`, and then press `⇧⌘T`, **Then** `A`, `C`, and `D` are all restored as one atomic batch at their original slots.

### User Story 3 - Safe Reconciliation, Layout Isolation, and Shortcut Hygiene (Priority: P2)
Closed-tab history must never reopen deleted notes, stale moved paths, blank/transient tabs, or tabs from another workspace layout, and `⇧⌘T` must not conflict with any other global shortcut.

**Acceptance Scenarios**:
1. **Given** a closed tab pointing to `/notes/old`, **When** `/notes/old` is moved to `/notes/new`, **Then** `⇧⌘T` opens `/notes/new`.
2. **Given** a closed tab whose note is deleted locally or via sync (`reconcileDeletedNotes`), **When** I press `⇧⌘T`, **Then** the deleted entry is pruned and skipped.
3. **Given** an `.empty` or `.newDraft` or `isTransientUpdatePane` tab is closed, **When** I check `canReopenClosedTab`, **Then** it is not recorded.
4. **Given** I close a tab in Layout A and switch to Layout B, **When** I check `canReopenClosedTab` in Layout B, **Then** Layout A's closed tab is not reopened in Layout B; switching back to Layout A preserves it; deleting Layout A clears it.
5. **Given** `CommandID.reopenClosedTab` uses `⇧⌘T` on Mac, **Then** `CommandID.calendarToday` uses a non-conflicting Mac default (`⌃⌘T`) and `KeymapStoreTests.testBuiltInDefaultsHaveNoSameScopeConflicts` passes.

## Requirements

- **FR-001**: `WorkspaceLayoutController` MUST maintain an in-memory, per-`WorkspaceLayoutID` closed-history stack capped at 25 entries (`maxClosedHistoryCount = 25`), evicting oldest entries on overflow and clearing on `deleteLayout(id:)`.
- **FR-002**: Closing a tab (`closeTab`), a split pane (`closePane`), resetting the last pane (`resetSinglePaneToEmpty`), or closing multiple tabs (`closeOtherTabs`) MUST record a sanitized immutable memento on the active layout's closed stack.
- **FR-003**: Restorable filtering MUST derive from `WorkspaceSidebarSelection.persistedSelection != .empty` using a shared `WorkspaceTab.strippingLeaves(where:)` helper reused by `currentSnapshot()`.
- **FR-004**: `WorkspaceLayoutController.reopenClosedTab()` MUST restore tabs at clamped original `tabstripIndex`, split panes into their parent tab beside their surviving sibling anchor (falling back to a new tab if gone), and batches atomically, preserving per-pane `history` and `historyIndex`, flushing the outgoing active pane, and persisting immediately.
- **FR-005**: `remapMovedPaths`, `handleDeletedNotes`, `reconcileDeletedNotes`, and `sanitizeAgainstStore` MUST reconcile `closedHistoryByLayout` using shared `WorkspacePaneState` and `WorkspaceTab` helpers.
- **FR-006**: `CommandID.reopenClosedTab` (`"tabs.reopen-closed"`) MUST be registered in `KeymapStore` (`isMacOnly: true`, `macDefault: ⇧⌘T`, `iPadDefault: nil`), `SpitiCommands` (File menu item + catalog entry + `CommandMenuCapabilities.hasReopenClosedTab`), and `WorkspaceViews` (Launcher action + command dispatch + `sidebarSelection` sync).
- **FR-007**: `CommandID.calendarToday`'s `macDefault` MUST move from `⇧⌘T` to `⌃⌘T` so built-in defaults have zero same-scope conflicts.
- **FR-008**: Immediate teardown (`onPanesClosed`) MUST remain unchanged; no deferred live-webview/PTY zombie buffers.

## Success Criteria

- Pressing `⇧⌘T` on Mac Catalyst reopens closed tabs, split panes, last-tab resets, and Close-Other-Tabs batches accurately.
- `python3 apps/ios/scripts/check-ios-guardrails.py` passes with zero errors.
- `WorkspaceLayoutTests` and `KeymapStoreTests` pass with new regression coverage for every scenario above.
