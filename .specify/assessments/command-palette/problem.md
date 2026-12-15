# Problem Definition: Command Palette

- **Slug**: command-palette
- **Created**: 2026-12-15
- **Inputs used**: intake.md | research.md

## Problem Statement

Keyboard-first Spiti+ users on Mac Catalyst and iPadOS (and power users on iPhone) lack a fast, discoverable way to invoke workspace and note-level actions—such as copying the active note's file path, wikilink, or deep link, or toggling workspace controls—without memorizing every shortcut or hunting through menus.

## Affected Users & Stakeholders

- **Users**: Pablo and household members using Spiti+ on Mac Catalyst, iPadOS, and iPhone—especially when coordinating with coding agents or managing notes across groups and panes.
- **Stakeholders**: Pablo (product owner and primary user).

## Goals

- Invoke any supported workspace or active-note command in a few keystrokes via `⌘P` (and from iOS UI without a hardware keyboard).
- Provide essential Obsidian-class clipboard and note actions immediately: copy relative path, copy full mirror file path, copy wikilink, copy `spiti://` link, copy Markdown, toggle edit/read mode, pin/unpin, lock/unlock, page settings, new note, navigation, group switching, and Mac pane/tab actions.
- Only surface commands that apply to the current platform and active context (e.g., note actions only when a note is open; split/tab actions only on Mac Catalyst).
- Display each command's live keyboard shortcut badge (reflecting user customizations in `HotkeysStore`).

## Non-Goals

- Replacing Quick Open (`⌘O`) for file searching or Workspace Search (`⌘K`) for full-text search.
- User-defined custom shell commands or plugin-registered commands in v1.
- Custom non-native floating window chrome that violates `check-ios-guardrails.py` or Apple HIG.

## Success Metrics

- Pressing `⌘P` opens the Command Palette with search focused in <100 ms and executes a fuzzy-matched command (e.g., typing `copy path` + `↵`) in 3–5 keystrokes (baseline: impossible for path copy; multi-click menu traversal for other actions).
- Clipboard commands place the exact expected string on `UIPasteboard.general` and give clear visual confirmation.
- Zero regressions in `check-ios-guardrails.py`, `SpitiTests`, and `verify-spiti` suites.

## Cost of Inaction

Users continue manually typing file paths when referencing notes to agents or other apps, and discoverability of Spiti+'s growing command surface (panes, tabs, saved views, locks, pins, groups) degrades as more features ship.

## Open Questions

- None blocking; reasonable defaults (recent command history, subtle confirmation banner for copy actions, both relative and full path commands) can be specified directly.
