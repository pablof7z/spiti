# Validation Quickstart: Inline Notes View Widget

Run these checks after implementation from a checkout of the feature revision.

## Guardrails and targeted tests

```sh
python3 apps/ios/scripts/check-ios-guardrails.py
tools/xcode-verify test \
  -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -only-testing:SpitiTests/InlineViewBlockTests
```

Repeat the targeted tests with `-destination "platform=iOS Simulator,id=$NOTES_SIMULATOR_ID"` using a dedicated simulator. Inspect the results to confirm the named tests executed. Expected coverage includes canonical parse and inheritance, Notes results and limits, sort and archive parity, refresh inputs, independent block state, insertion and undo, and the positive runtime checks in [the plan](plan.md).

## App scenarios

Use a synthetic workspace on an iPhone simulator and Mac Catalyst. Include an iPad for the sheet and grid layout review. Save screenshots and record the commit, device, OS, appearance, text size, and observed outcomes. See [reviewing a running build](../../apps/ios/DESIGN.md#review-a-running-build).

1. **Insert and undo.** Place the caret between two paragraphs in a regular note. Open **Insert Inline View…** in note overflow. Choose a custom Notes query or an existing Notes base, set a filter and limit, and confirm the live count updates. Save, inspect surrounding Markdown, then Undo. Repeat from the Command Palette, including a new unsaved regular note and two split panes showing the same note on Catalyst. Verify Cancel leaves no edit and a stale or read-only destination cannot consume the request.
2. **Compare results.** Use the [standalone and inherited block examples](contracts/inline-view-contract.md) to create a hub with two blocks. Seed eight matching notes and set one limit to four. Check that the header reads eight, four rows appear, and **Show 4 more** and **Show less** affect only that block. Open a row, use the standard Mac link dispositions, and compare the unbounded **Full View** count and order of matching rows, excluding dimmed rows retained by the full View. Repeat with archived matches selected by the query. Verify archive appears only when the target’s permission permits it.
3. **Edit and change layout.** Use **Edit View…** and verify prefilled source, filters, layout, sort, and limit. Change the sort to a custom property. Use **Layout → Cards** and check the new layout after reopening the note. Remove the block, Undo, and verify an unrelated prose edit preserves the other fence byte for byte.
4. **Refresh in place.** Change a matching note’s property from another pane or synthetic peer. Then create, move, archive, or rename a matching item and edit the referenced base View. Verify the count and rows refresh with the hub still open. Repeat a base edit with its projected Full View sheet open. Check that applicable presence and unread criteria refresh when those inputs change.
5. **Recover and check accessibility.** Cover zero results, a malformed fence, a missing or chained base, and Calendar and Kanban fallbacks. Confirm available recovery actions and original Markdown. Verify that a read-only host keeps links, the expand control, and Full View, with edit actions absent. Repeat the changed flow in light and dark appearance and at a large accessibility text size. Check VoiceOver names, traversal, activation, keyboard operation, and absence of clipped controls.
6. **Regressions.** Exercise an existing inline Todo block and Kanban column embed. Compare behavior and Markdown before and after the change. Verify the existing Insert Kanban Column command from the Command Palette.
