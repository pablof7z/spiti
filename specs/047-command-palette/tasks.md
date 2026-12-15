# Tasks: Command Palette (`⌘P`)

- [x] **T001**: Add `HotkeyAction.commandPalette` (`⌘P`, global scope) to `apps/ios/Spiti/HotkeysStore.swift` and wire `openCommandPalette` into `apps/ios/Spiti/SpitiCommands.swift`.
- [x] **T002**: Implement `apps/ios/Spiti/CommandPaletteModel.swift` (`WorkspaceCommandItem`, `CommandPaletteCategory`, `CommandPaletteFilter`, `CommandPaletteHistoryStore`, `CommandPalettePathFormatter`).
- [x] **T003**: Implement `apps/ios/Spiti/CommandPaletteView.swift` (native sheet, `QuickOpenTextField`, keyboard navigation, live hotkey badges, accessibility identifiers).
- [x] **T004**: Wire `CommandPaletteView`, contextual command builder, iOS `…` menu trigger, and clipboard toast banner into `apps/ios/Spiti/WorkspaceViews.swift`.
- [x] **T005**: Add unit tests in `apps/ios/SpitiTests/CommandPaletteTests.swift` and regenerate `apps/ios/Spiti.xcodeproj` with `xcodegen`.
- [x] **T006**: Run `check-ios-guardrails.py`, execute unit tests, and sync `.agents/skills/verify-spiti/`.
