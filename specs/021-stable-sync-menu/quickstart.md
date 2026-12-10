# Validate menu stability

Use a disposable compact iPhone simulator with the NotesPeer package built. Check the coordinator in a synthetic local group and exercise Note Actions in the default light appearance at standard text size.

```sh
xcodebuildmcp simulator test --scheme Spiti --simulator-id "$SPITI_SIMULATOR_ID" \
  --extra-args -only-testing:SpitiTests/NotesPeerTests
xcodebuildmcp simulator test --scheme SpitiUIReview --simulator-id "$SPITI_SIMULATOR_ID" \
  --extra-args -only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testPinSetIconAndDeleteNoteFromActionsMenu
```

The coordinator test must witness multiple real reloads with one transition from waiting to synced. Inspect the screenshots from the Note Actions test and verify the menu opens and actions complete. To confirm the physical-device symptom, open the originally affected menu on the fixed build and record several polls with the SwiftUI Instruments template. Expect zero recurring menu updates attributable to an unchanged sync status.

## Detect recurring updates across screens

With Xcode, the iOS 26.5 simulator runtime, and Rust installed, run from the repository root.

```sh
apps/ios/scripts/build-notes-peer.sh
python3 apps/ios/scripts/check-idle-render.py build/idle-render
```

Choose a new output directory for each run. The runner creates a disposable iPhone 17 and a loopback peer with synthetic notes. XCUITest holds Home, Contacts, a note, and its open actions menu still. Each window must contain at least three successful sync rounds. A real edit from the loopback peer must arrive in the note and produce recorded view updates.

The Instruments Logging template collects debug-only signposts from the workspace, Home, Contacts, note, and menu. They count view evaluations at those points. For framework-level updates, use the SwiftUI template on a physical device.

The script reports recurring evaluations in `report.json` and saves the trace and XCTest result. Repeated updates are findings to review. A failed UI assertion, missing markers, or a failed control makes the run fail. The [nightly workflow](../../.github/workflows/ios-idle-render.yml) uses the same runner.
