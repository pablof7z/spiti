# Feature Specification: Command Palette (`⌘P`)

**Feature Branch**: `047-command-palette`  
**Created**: 2026-12-15  
**Status**: Approved for Implementation  
**Input**: Assessment `.specify/assessments/command-palette/decision.md` (verdict: `go`)

## User Scenarios & Testing

### User Story 1 — Open Command Palette and Run a Contextual Note Command (Priority: P1)
As a Spiti+ user on Mac Catalyst or iPadOS (with hardware keyboard), I press `⌘P` while viewing or editing a note, type `copy path` (or `path`), press `Return`, and immediately have the current note's path copied to my clipboard with brief visual confirmation.

**Acceptance Scenarios**:
1. **Given** a note `projects/spiti/ideas/command-palette.md` is active, **When** the user presses `⌘P`, **Then** the Command Palette sheet opens with the search field focused and lists all currently applicable commands.
2. **Given** the Command Palette is open on that note, **When** the user types `copy path` and presses `Return`, **Then** `projects/spiti/ideas/command-palette.md` is copied to `UIPasteboard.general`, the palette dismisses, and a brief confirmation banner appears.
3. **Given** the Command Palette is open on that note, **When** the user runs `Copy Full File Path`, **Then** the absolute mirrored file path (`<mirror-folder>/projects/spiti/ideas/command-palette.md`) is copied to `UIPasteboard.general`.
4. **Given** no note is active (e.g. Search or Agent view), **When** the user opens the Command Palette, **Then** note-specific commands (Copy Relative Path, Copy Full File Path, Copy Wikilink, Pin/Unpin, Lock/Unlock, Page Settings, Delete Note) are omitted instead of silently failing.

### User Story 2 — Discover and Run Workspace, Navigation, Group, and Mac Pane Commands (Priority: P1)
As a Spiti+ user, I can open the Command Palette to invoke workspace actions—such as Quick Open, Search Workspace, New Note, Go to Home, Open Todos/Calendar/Contacts/Saved Views, Open Settings, Switch Group, and (on Mac Catalyst) Toggle Sidebar, New Tab, Split Right, Split Down, Close Pane/Tab, Next/Previous Tab, and New Window—seeing each command's live keyboard shortcut badge.

**Acceptance Scenarios**:
1. **Given** the user customized a hotkey in Settings → Hotkeys, **When** they open the Command Palette, **Then** the command row shows the updated shortcut badge.
2. **Given** the user presses `↑`/`↓` (or `⌃P`/`⌃N`) inside the Command Palette, **Then** the highlighted selection moves smoothly and wraps/clamps predictably; pressing `Esc` dismisses the palette without running a command.
3. **Given** the user executes a command, **When** they reopen the Command Palette with an empty query, **Then** recently used commands appear at the top (in a "Recent" order) for rapid repeat access.

### User Story 3 — Access Command Palette on iPhone Without a Hardware Keyboard (Priority: P2)
As an iPhone user, I can open the Command Palette from the workspace `…` menu (or sidebar drawer) and tap any command with full Dynamic Type and VoiceOver support.

**Acceptance Scenarios**:
1. **Given** the user is on iPhone, **When** they open the `…` menu and tap **Command Palette**, **Then** the Command Palette sheet opens and lets them search and tap any available command.

## Requirements

- **FR-001**: Register `HotkeyAction.commandPalette` in `HotkeysStore` with default global binding `⌘P` (`HotkeyScope.global`, `.navigation` category), exposed in Settings → Hotkeys and the Mac menu bar (`SpitiCommands` + `MacWorkspaceCommandRouter`).
- **FR-002**: Present `CommandPaletteView` as a native SwiftUI `.sheet` (reusing `QuickOpenTextField` for auto-focus and `↑`/`↓`/`⌃P`/`⌃N`/`↵`/`Esc` key commands, and `QuickOpenFuzzyMatcher` for fuzzy matching + highlight ranges).
- **FR-003**: Build a pure, testable `CommandPaletteModel` (`WorkspaceCommandItem`, `CommandPaletteCategory`, `CommandPaletteFilter`, `CommandPaletteHistoryStore`) that filters commands by context, fuzzy-matches title/subtitle/keywords, orders recent commands first on empty query, and tracks selection state.
- **FR-004**: Support contextual active-note commands when an active note exists:
  - Copy Relative File Path (`projects/.../file.md`)
  - Copy Full File Path (absolute mirror folder path)
  - Copy Wikilink (`[[path-without-md]]`)
  - Copy Spiti Link (`spiti://note?...`)
  - Copy Markdown Content
  - Pin / Unpin Note
  - Lock / Unlock Note
  - Page Settings
  - Delete Note
- **FR-005**: Support global workspace commands (New Note, New Note in Root, Quick Open, Search Workspace, Go to Home, Open Saved Views like Todos/Calendar/Contacts, Open Agent if enabled, Go Back, Go Forward, Open Settings, Switch Group per joined group) and Mac Catalyst layout commands (Toggle Sidebar, New Tab, Split Right, Split Down, Close Pane or Tab, Next Tab, Previous Tab, New Window).
- **FR-006**: Show brief, unobtrusive confirmation feedback (toast/banner) when a clipboard command runs.
- **FR-007**: Respect all iOS guardrails (`check-ios-guardrails.py`): iOS 26.0+ direct APIs, no `#available(iOS ...)`, no `.ultraThinMaterial`/`.thinMaterial` fake chrome, native system backgrounds, VoiceOver accessibility identifiers/labels.

## Household Constitution Alignment

- **Privacy & Control**: Runs 100% locally in-app; clipboard writes only occur on explicit user command execution.
- **Clear App Ownership**: Pure SwiftUI/UIKit feature inside `apps/ios/Spiti/`, reusing existing `QuickOpenFuzzyMatcher`, `QuickOpenTextField`, and `HotkeysStore`.
- **Verification**: Unit tests in `apps/ios/SpitiTests/CommandPaletteTests.swift`, guardrail check (`check-ios-guardrails.py`), and `verify-spiti` feature map update + live verification.
