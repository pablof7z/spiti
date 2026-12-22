# Quickstart Validation: Omnibar-First Hotkeys & Unified Editor Settings

1. Regenerate Xcode project after deleting `HotkeysSettingsView.swift`:
   ```bash
   xcodegen generate --spec apps/ios/project.yml
   ```
2. Run static iOS guardrails:
   ```bash
   python3 apps/ios/scripts/check-ios-guardrails.py
   ```
3. Run targeted unit tests via `tools/xcode-verify`:
   ```bash
   tools/xcode-verify test -project apps/ios/Spiti.xcodeproj -scheme Spiti -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:SpitiTests/KeymapStoreTests -only-testing:SpitiTests/LauncherTests
   ```
4. Verify in running Mac app:
   - Open Settings (`⌘,`): verify single `Editor` row, no `Appearance` or `Hotkeys` rows; `Editor` shows fonts, font size, preview, Mac Toolbar, and Navigation Modifiers.
   - Bind a hotkey to a test note in the omnibar, delete the note, and verify the hotkey is released.
   - Search `Reset All Hotkeys` in the omnibar and verify confirmation alert appears.
   - Right-click a Saved Launcher Command in the omnibar and verify `Rename Command…` and `Delete Command` actions.
