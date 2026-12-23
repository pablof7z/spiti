# Quickstart Validation: Reopen Closed Tab (`⇧⌘T`)

## Automated Verification
1. Static guardrails:
   ```sh
   python3 apps/ios/scripts/check-ios-guardrails.py
   ```
2. Unit tests (Mac Catalyst / iOS Simulator via `tools/xcode-verify`):
   ```sh
   tools/xcode-verify test \
     -project apps/ios/Spiti.xcodeproj \
     -scheme Spiti \
     -destination "platform=macOS,arch=arm64,variant=Mac Catalyst" \
     -only-testing:SpitiTests/WorkspaceLayoutTests \
     -only-testing:SpitiTests/KeymapStoreTests
   ```
   Expected: all existing and new closed-tab restore + keymap conflict tests pass.

## Manual Verification (Mac Catalyst)
1. Open 3 tabs, navigate inside the middle tab, close it with `⌘W`, press `⇧⌘T`: tab returns at index 1 with `⌘[` back history intact.
2. Split a tab with `⌘D`, close one pane with `⌘W`, press `⇧⌘T`: pane re-splits into the same tab.
3. Open **File → Reopen Closed Tab** (or Launcher → "Reopen Closed Tab"): disabled when stack is empty, enabled after a close, displays `⇧⌘T`.
