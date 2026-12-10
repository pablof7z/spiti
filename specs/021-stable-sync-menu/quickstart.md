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

Choose a new output directory for each run. The runner creates a disposable iPhone 17 and a loopback peer with synthetic notes. Pass `--runtime` and `--device-type` to select a different installed runtime and compatible phone. XCUITest holds Home, Contacts, a note, and its open actions menu still. Each window must contain at least three successful sync rounds. A real edit from the loopback peer must arrive in the note and produce recorded view updates.

The Instruments Logging template collects debug-only signposts from the workspace, Home, Contacts, note, and menu. They count view evaluations at those points. For framework-level updates, use the SwiftUI template on a physical device.

The script reports recurring evaluations in `report.json` and saves the trace and XCTest result. Repeated updates are findings to review. A failed UI assertion, missing markers, or a failed control makes the run fail.

## Nightly run on the M1 laptop

The `app.pfer.spiti.idle-render.sync` LaunchAgent pulls `origin/master` every 15 minutes. The test job pulls again at 03:37 local time and runs only from a clean checkout at the fetched revision. Both jobs use `~/Library/Application Support/SpitiIdleRender/checkout` and share a lock. Push verified work promptly and land ready PRs on `master` for the M1 to pick up.

The `app.pfer.spiti.idle-render` LaunchAgent runs on an iPhone 18 Pro simulator on iOS 27.0 in Pablo's macOS login session. It skips tests after recent keyboard or pointer activity. Start a run with `launchctl kickstart "gui/$(id -u)/app.pfer.spiti.idle-render"`. The agent log at `~/Library/Logs/SpitiIdleRender/launchd.log` records the run directory.

After the build and test commands exit, a fresh Codex session reviews the run in a separate checkout at the tested revision. It reviews both failed tests and recurring signatures in successful reports. It can validate a fix on the M1, open a PR, and merge it after GitHub checks and reviews pass. The local review summary is `review.md`, the session transcript is `review.jsonl`, and the build and review exit codes are recorded separately. Run directories under `~/Library/Logs/SpitiIdleRender/runs` are retained for about a week.

Both agents invoke a copy of `apps/ios/scripts/launch-idle-render.sh` in `~/Library/Application Support/SpitiIdleRender`. Refresh that copy when changing the launcher. Each test uses the freshly pulled test and review scripts. Change the runtime and device arguments in the test agent plist when updating the simulator.

The [GitHub Actions workflow](../../.github/workflows/ios-idle-render.yml) can also be started manually.
