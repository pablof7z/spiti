# Idea Research: Command Palette

- **Slug**: command-palette
- **Created**: 2026-12-15
- **Evidence confidence (overall)**: high

## Users & Demand

- Direct user request from Pablo in `projects/spiti/ideas/command-palette.md`: "Expecting a command palette is pretty basic; we should have a cmd+P that allows me to open a command, for example 'copy current file path' and typical stuff like that; like what Obsidian supports." — [source: Spiti+ `personal:projects/spiti/ideas/command-palette.md`] (confidence: high)
- Spiti+ is used daily on Mac Catalyst and iOS as a keyboard-driven personal/household workspace alongside Obsidian and coding agents where copying note paths, switching views, and running note actions quickly is frequent. — [source: codebase (`QuickOpenView.swift`, `HotkeysStore.swift`, `SpitiCommands.swift`)] (confidence: high)

## Prior Art

- **Quick Open (`apps/ios/Spiti/QuickOpenView.swift`, `QuickOpenModel.swift`)**: Spiti+ already has a native sheet-based `⌘O` Quick Open modal with `QuickOpenTextField` (`KeyCommandTextField` intercepting `↑`/`↓`/`⌃P`/`⌃N`/`↵`/`Esc`), `QuickOpenFuzzyMatcher.match(query:candidate:)`, `QuickOpenSelection`, and Mac Catalyst sheet sizing (`540..600 x 400..480`). — [source: `apps/ios/Spiti/QuickOpenView.swift`, `apps/ios/Spiti/QuickOpenModel.swift`] (confidence: high)
- **Hotkeys & Menu Routing (`apps/ios/Spiti/HotkeysStore.swift`, `apps/ios/Spiti/SpitiCommands.swift`)**: Spiti+ already has a customizable `HotkeyAction` registry with Settings UI (`HotkeysSettingsView.swift`), conflict detection, and `MacWorkspaceCommandRouter` so menu shortcuts fire reliably even when `UITextView` is first responder. Globally (`HotkeyScope.global`), **`⌘P` is currently unbound** (it is only used inside `QuickOpenView` for `.quickOpenTogglePin`). — [source: `apps/ios/Spiti/HotkeysStore.swift:622-682`] (confidence: high)
- **Obsidian Command Palette**: `⌘P` opens a fuzzy-searchable list of all currently applicable commands (contextual note actions + global workspace actions), showing each command's keyboard shortcut badge and recently-used ordering, with immediate execution on Enter. — [source: product precedent / ASSUMPTION] (confidence: high)

## Market & Context

- Today in Spiti+, several actions require hunting through the `…` toolbar menu, navigating Settings/Sidebar, or manually typing a note's path—and copying the current note's relative path, absolute mirror path, wikilink, or `spiti://` deep link is not even exposed as a one-shot action. — [source: `apps/ios/Spiti/WorkspaceViews.swift`] (confidence: high)

## Data & Constraints

- **iOS 26.0+ & Guardrails (`apps/ios/scripts/check-ios-guardrails.py`)**: Must target iOS 26.0+ directly (no `#available(iOS ...)`), use native system backgrounds and `.sheet` (no `.ultraThinMaterial`/`.thinMaterial`), never call synchronous `reconcileFolder()`, and keep `Spiti.xcodeproj` regenerated via `xcodegen`. — [source: `apps/ios/scripts/check-ios-guardrails.py`, `apps/ios/DESIGN.md`] (confidence: high)
- **Active note resolution differs by platform/layout**: Mac Catalyst uses `layoutController.activeSelection.activeNotePath`; iPad uses `splitDetailNavPath.last` falling back to `sidebarSelection`; iPhone uses `compactNavPath.last` falling back to `sidebarSelection`. — [source: `apps/ios/Spiti/WorkspaceViews.swift`, `WorkspaceLayoutController.swift`] (confidence: high)
- **Mirror folder path**: On Mac Catalyst, `store.folder?.url` is the mirrored folder (falling back to `store.markdownFolderURL`), whereas `activePath` is the canonical workspace-relative path (e.g. `projects/spiti/README.md`). — [source: `apps/ios/Spiti/WorkspaceStore.swift`] (confidence: high)

## Evidence Against the Idea

- Spiti+ already has Quick Open (`⌘O`) and Workspace Search (`⌘K`), so adding a third modal risks overlap if the Command Palette duplicates note search instead of focusing purely on executable commands.
- Adding a large, static list of commands that silently no-op when no note is open would feel broken; commands must be context-aware (enabled/filtered to the active screen and platform).

## Gaps & Open Questions

- [NEEDS CLARIFICATION: Should recently executed commands float to the top when the query is empty?]
- [NEEDS CLARIFICATION: Should we show brief confirmation feedback (e.g. subtle toast or status feedback) after clipboard commands like "Copy Relative File Path"?]

## Sources

- Spiti+ Personal group: `projects/spiti/ideas/command-palette.md`
- Repository files: `apps/ios/Spiti/QuickOpenView.swift`, `QuickOpenModel.swift`, `HotkeysStore.swift`, `SpitiCommands.swift`, `WorkspaceViews.swift`, `WorkspaceStore.swift`, `WorkspaceLayoutController.swift`, `apps/ios/DESIGN.md`, `apps/ios/scripts/check-ios-guardrails.py`
