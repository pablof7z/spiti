# Implementation Plan: Command Palette (`⌘P`)

**Branch**: `047-command-palette` | **Date**: 2026-12-15 | **Spec**: [spec.md](spec.md)

## Architecture & Native UI Audit

- **Native components only** (satisfies `speckit-native-ui-audit-plan` & `check-ios-guardrails.py`):
  - Presentation: native SwiftUI `.sheet(isPresented: $showingCommandPalette)` on `WorkspaceRootView` (identical to `QuickOpenView`).
  - Input field: existing `QuickOpenTextField` (`UIViewRepresentable` wrapping `KeyCommandTextField` `UITextField`) with auto-focus and `UIKeyCommand` arrows/return/escape.
  - Background & surfaces: `Color(uiColor: .systemBackground)` and `Color(uiColor: .secondarySystemGroupedBackground)` — zero `.ultraThinMaterial` or `.thinMaterial`.
  - Menu integration: `SpitiCommands` (`CommandMenu` / `CommandGroup`) + `MacWorkspaceCommandRouter` + `HotkeysStore.HotkeyAction.commandPalette` (`⌘P`).
  - iPhone trigger: native `Button` inside the existing `Menu` (`ellipsis` note actions menu) and sidebar drawer.
  - Feedback toast: native capsule overlay with `Color(uiColor: .secondarySystemBackground)` and subtle shadow/border, auto-dismissing after 1.8s, respecting Reduce Motion.

## File Plan

1. **`apps/ios/Spiti/HotkeysStore.swift`**
   - Add `case commandPalette = "commandPalette"` to `HotkeyAction` (title `"Command Palette…"`, category `.navigation`, scope `.global`, default binding `⌘P`).
2. **`apps/ios/Spiti/SpitiCommands.swift`**
   - Add `let openCommandPalette: () -> Void` to `WorkspaceCommandActions`.
   - Wire menu item `Command Palette…` in `SpitiCommands` using `.hotkeyShortcut(.commandPalette)`.
3. **`apps/ios/Spiti/CommandPaletteModel.swift`** *(new)*
   - `CommandPaletteCategory`: `.note`, `.clipboard`, `.navigation`, `.views`, `.groups`, `.window`, `.settings`.
   - `WorkspaceCommandItem`: `id`, `title`, `subtitle`, `category`, `systemImage`, `keywords`, `hotkeyAction`, `perform: @MainActor () -> Void`.
   - `CommandPaletteMatch`: wraps item + fuzzy score + matched title indices + `isRecent`.
   - `CommandPaletteFilter.filter(items:query:recentIDs:)`: fuzzy-matches across `title`, `category.title`, `subtitle`, and `keywords` via `QuickOpenFuzzyMatcher`; when query is empty, floats recent IDs first (in MRU order) then preserves section order.
   - `CommandPaletteHistoryStore`: lightweight `UserDefaults`-backed MRU list (capped at 12 IDs) with injectable `UserDefaults` for deterministic unit tests.
   - `CommandPalettePathFormatter`: pure helpers for relative path, full mirror path, wikilink (`[[...]]`), and `spiti://` deep link.
4. **`apps/ios/Spiti/CommandPaletteView.swift`** *(new)*
   - Native SwiftUI sheet mirroring `QuickOpenView`'s layout, keyboard navigation (`↑`, `↓`, `⌃P`, `⌃N`, `↵`, `Esc`), matched-character bolding, category subtitle, live shortcut badge from `HotkeysStore.shared`, empty state, and VoiceOver identifiers (`command-palette-sheet`, `command-palette-search`, `command-palette-row-<id>`).
5. **`apps/ios/Spiti/WorkspaceViews.swift`**
   - Add `@State private var showingCommandPalette = false` and `@State private var commandPaletteToast: String?`.
   - Expose `openCommandPalette` in `WorkspaceCommandActions` (and `MacWorkspaceCommandRouter`).
   - Add `Command Palette…` button to the iOS `…` menu.
   - Assemble contextual `[WorkspaceCommandItem]` from `activeNotePath`, `store`, `sync`, `layoutController`, `joinedGroups`, and `agentStore`.
   - Present `.sheet(isPresented: $showingCommandPalette)` with `CommandPaletteView` and render subtle toast overlay when `commandPaletteToast != nil`.
6. **`apps/ios/SpitiTests/CommandPaletteTests.swift`** *(new)*
   - Unit tests for `CommandPaletteFilter` (fuzzy matching, keyword matching, recent ordering, empty query), `CommandPaletteHistoryStore` (MRU dedup/cap), `CommandPalettePathFormatter` (relative path, mirror path, wikilink, deep link), and `HotkeyAction.commandPalette` (`⌘P` default binding, no global conflict).
7. **Project generation & verification**
   - Run `xcodegen generate --spec apps/ios/project.yml`.
   - Run `python3 apps/ios/scripts/check-ios-guardrails.py`.
   - Run Mac Catalyst / iOS unit tests (`CommandPaletteTests`, `HotkeysTests`, `QuickOpenTests`) and update `.agents/skills/verify-spiti/`.
