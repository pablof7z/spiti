# Validate menu stability

Use a disposable compact iPhone simulator with the NotesPeer package built. Check the coordinator in a synthetic local group and exercise Note Actions in the default light appearance at standard text size.

```sh
xcodebuildmcp simulator test --scheme Spiti --simulator-id "$SPITI_SIMULATOR_ID" \
  --extra-args -only-testing:SpitiTests/NotesPeerTests
xcodebuildmcp simulator test --scheme SpitiUIReview --simulator-id "$SPITI_SIMULATOR_ID" \
  --extra-args -only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testPinSetIconAndDeleteNoteFromActionsMenu
```

The coordinator test must witness multiple real reloads with one transition from waiting to synced. Inspect the screenshots from the Note Actions test and verify the menu opens and actions complete. To confirm the physical-device symptom, open the originally affected menu on the fixed build and record several polls with the SwiftUI Instruments template. Expect zero recurring menu updates attributable to an unchanged sync status.
