# Problem Definition: Multi-Item Side-by-Side Workspace Viewing

- **Slug**: split-panes
- **Created**: 2026-12-14
- **Inputs used**: intake.md, research.md

## Problem Statement

Household members using Spiti+ on larger screens (Mac and iPad) can only view one workspace item at a time, forcing repeated back-and-forth navigation whenever a task requires consulting or comparing multiple items simultaneously (such as reading one note while writing another, checking a Calendar or Todos view alongside a note, or following an Agent session while viewing the edited note).

## Affected Users & Stakeholders

- **Users**: Mac Catalyst Spiti+ users (Pablo as daily driver) who work across multiple notes, saved views, and agent sessions in one sitting.
- **Users (indirect)**: Compact iPhone users, who must not suffer added chrome or navigation regressions from a large-screen capability.
- **Stakeholders**: Pablo (project owner and sole decision-maker for Spiti+ product scope and UX).

## Goals

- Allow viewing and working with multiple workspace items simultaneously inside a single Spiti+ Mac window, organized into tabs where each tab holds its own horizontal and/or vertical split-pane tree (iTerm2-style).
- Persist open tabs and per-tab pane layouts per household group across app launches.
- Make creating tabs, splitting, focusing, switching items, and closing panes/tabs fast and keyboard-friendly on Mac (comparable in ergonomics to iTerm2).
- Preserve the clean, uncluttered single-item experience when only one tab with one pane is open.
- Keep live edits, saves, and collaborator presence reliable—including live-syncing edits immediately when the same note is open in multiple panes.

## Non-Goals

- Adding split-pane or tab UI to iPhone or iPad for v1 (Mac Catalyst only; iPad/iPhone stay single-pane).
- Drag-to-rearrange panes or tearing panes/tabs out into separate OS windows.
- Syncing personal tab/pane layouts across household members or devices (layout is local per-group workspace state, not shared household data).
- Android split-pane support (out of scope for this assessment; Android parity is tracked separately).

## Success Metrics

- **Task continuity (qualitative)**: A user can compare two notes, reference a Saved View (e.g., Todos/Calendar) while editing a note, or monitor an Agent session beside its target note without leaving either view (baseline: impossible in one window today).
- **Zero single-pane regression**: With one item open, the layout, toolbar chrome, and existing shortcuts (`⌘O`, `⌘K`, `⌘N`, `⌘[`/`⌘]`) behave identically to today (baseline: current `master` UI review tests pass unchanged).
- **Interaction speed (qualitative)**: Opening a split, moving focus between items, and closing a split take a single shortcut or menu action without losing scroll position or unsaved edits in remaining panes (baseline: N/A).

## Cost of Inaction

Large-screen Spiti+ users remain limited to a single-item detail view and must keep context-switching via the sidebar or Back/Forward history whenever a workflow spans more than one note or view, making desktop planning and editing feel cramped compared to tools like iTerm2 and Obsidian.

## Open Questions

- Resolved by Pablo (2026-12-14):
  - **Approach**: Recursive H+V split panes + tabs, where each tab has its own pane tree (iTerm2 model).
  - **Platform**: Mac Catalyst only for v1 (simplest path).
  - **Persistence**: Persist tabs and pane layouts per household group across app launches.
  - **Same note in two panes**: Live-synced so edits in one pane reflect immediately in the other pane.
- Remaining for `$speckit-specify`:
  - Exact keyboard shortcut map for tab switching (since `⌘1`–`⌘3` are currently Home/Agent/Search and `⌘[`/`⌘]` are Back/Forward).
