# Quickstart: iPhone Sidebar Drawer & Shared Outline View

1. Regenerate Xcode project:
   ```sh
   xcodegen generate --spec apps/ios/project.yml
   ```
2. Run unit tests (`SpitiTests`) on Mac Catalyst / iOS Simulator to verify sidebar tree, scope, and outline logic.
3. Verify on iPhone (simulator + Pablo's iPhone):
   - Tap `Scope ⌄` on any tab → left slide-over drawer opens smoothly over the tab bar.
   - Confirm no `Home`/`Notes` or `Agent` rows appear in the drawer; only `Pinned` (if any) and `Notes` tree appear with the same `.sidebar` styling, selection pill, and indent guides as Mac.
   - Tap a disclosure caret → expands/collapses children in place without closing the drawer.
   - Tap a page → updates active scope across tabs and dismisses the drawer.
   - Tap the drawer's top workspace title → resets scope to root `/README.md` and dismisses.
   - Tap Settings gear in the drawer footer → dismisses drawer and opens Settings.
   - Swipe drawer left or tap dimmed backdrop → dismisses drawer.
4. Verify on Mac (`~/Applications/Spiti+.app`):
   - Top sidebar item reads `Notes` (`⌘1`), followed by `Agent`, `Calendar`, `Todos`, `Contacts`, `Search`, `Pinned`, `Notes` tree.
   - Multi-select, drag-and-drop, and context menus continue working normally.
