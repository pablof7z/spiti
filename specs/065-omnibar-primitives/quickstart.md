# Quickstart Validation: Unified Omnibar Primitives (`065-omnibar-primitives`)

## Automated Verification

1. Static iOS guardrails (native UI, line ceilings, `pbxproj` sync):
   ```sh
   python3 apps/ios/scripts/check-ios-guardrails.py
   ```
2. Command-palette & drill-down test suite on Mac Catalyst via Sira:
   ```sh
   sira run --task "Omnibar primitives 065" \
     --reason "Verify command-palette and drill-down tests on Mac Catalyst" \
     -- .agents/skills/verify-spiti/scripts/verify-spiti.sh drive command-palette --platform mac
   ```

## Manual / Live Verification Scenarios

1. **⌘T Partial-Open Preset:** Press `⌘T`. Confirm Row 1 shows `Open in New Tab` above a full-width input, and Row 3 lists searchable workspace paths. Type a note name and press `↩` → opens in a new tab.
2. **Tab vs `→` on Paths:** Open `⌘P`, type a folder name, press `Tab` → scopes into subtree. Type a child name and press `→` (caret at end) → enters Actions mode directly.
3. **Flat Target Picker & Execute Focus:** Highlight `New Note`, press `→` → Row 1 shows options breadcrumb above full-width input (view switcher hidden). Press `→` on `Target` → flat list shows `Split Right`, `Split Left`, `Split Below`, `Split Above`, `New Tab`, etc. Select `Split Right` + `↩` → returns to options root with `New Note` (`Execute`) highlighted.
4. **Safe `←` Editing & `⇧Tab` Back:** Type `"hello"`, press `←` to index 0, press `←` again → stays in current tier. Press `⇧Tab` → steps back 1 tier.
