# Verification guide · Peer workspace sync

Run the local Rust checks and build the framework before app integration:

```sh
cargo test --locked --workspace
cargo clippy --locked --workspace --all-targets -- -D warnings
apps/ios/scripts/build-notes-peer.sh
```

The framework build writes a local Swift package under `build/notes-peer/NotesPeer`.

For a disposable round-trip test, run a folder peer with a fresh state directory and Markdown root using Iroh's default public relays (`presets::N0`), enroll a Mac folder peer with a temporary Markdown directory, and enroll a test iPhone. Verify live edits round-trip across Mac (Obsidian) ↔ Kind2 ↔ iPhone.

## Build and local tests

From the repository root, run the shared crate and the existing simulator suites after generating the signed-off Swift package artifact. Use the package build instructions delivered with the peer core. Run native XcodeGen from the repository root after changing package and target membership.

```sh
cargo test --locked -p notes-peer
cargo test --locked -p notes-kind2 --test peer_service
xcodegen generate --spec apps/ios/project.yml
xcodebuildmcp simulator list
xcodebuildmcp simulator test --scheme HouseholdNotes --configuration Debug \
  --simulator-id "$NOTES_SIMULATOR_ID" --derived-data-path build/notes-peer-tests
xcodebuildmcp simulator test --scheme HouseholdNotesUIReview --configuration Debug \
  --simulator-id "$NOTES_SIMULATOR_ID" --derived-data-path build/notes-peer-review
```

The Kind2 service test starts the Rust executable with a new state directory and Markdown root. It bootstraps the authority, issues and redeems an invite over the Loro membership room, and hands an edit from one fixture client to another across a Kind2 process restart. It also checks invite reuse and revocation. The executable currently binds loopback and accepts only explicitly named fixture identities. Use synthetic data.

### Trusted simulator handoff

For a separate local fixture, bootstrap a new state directory with `notes-kind2 bootstrap STATE` and create an empty Markdown directory. Launch each Debug simulator app with `HOUSEHOLD_NOTES_PEER_REVIEW=1` and its own UUID in `HOUSEHOLD_NOTES_UI_REVIEW_ID`. Read the public endpoint IDs with `notes-kind2 fixture-id PHONE_DATABASE`, using each app sandbox’s `tmp/HouseholdNotesUIReview/UUID/workspace.sqlite`. Start `notes-kind2 serve-local STATE MARKDOWN PORT ENDPOINT_A ENDPOINT_B`. Issue each invite with `notes-kind2 invite STATE "Synthetic member" INVITE_FILE PORT`. The app link is `household-notes://invite#peer.<invite-file-content>`.

Exercise the native Paste action, write a synthetic note, and wait for confirmation. Close the first app and restart Kind2 with the same state and port. Enroll the second app and open the note. The targeted simulator test `BlockWorkspaceWorkflowTests/testFreshPeerInviteAndNoteHandoff` accepts this fixture through `NOTES_PEER_REVIEW_ID`, `NOTES_PEER_REVIEW_INVITE`, and either `NOTES_PEER_REVIEW_WRITE` or `NOTES_PEER_REVIEW_EXPECT` in the test runner environment. Use the iPhone app’s own Settings screen to create member invites; the operator command prepares fresh fixtures and initial enrollment.

Kind2 reads the optional root `.household.json` with a `people` array of entries with `id` (UUID), `name`, and optional `detail`. It validates each file before updating the signed roster.


Expect local tests for the real Iroh binding, upstream binary fixtures, frame bounds, room admission, replay, out-of-order imports, backpressure, paths and interrupted writes. Include engine restarts after each durable write boundary and before ACK. Confirm the shared core links on a device and simulator at the declared deployment floor.

### Desktop / Mac Markdown folder peer (`~/Sync/household`)

```sh
# 1. On Kind2: issue a single-use invite for the Mac
notes-kind2 invite /var/lib/household-notes/peer /tmp/mac.invite "Pablo Mac"

# 2. On macOS: enroll and start syncing ~/Sync/household
notes-kind2 join ~/.local/share/household-notes-mac < /tmp/mac.invite
notes-kind2 serve ~/.local/share/household-notes-mac ~/Sync/household
```

Verify that editing or creating a `.md` file inside `~/Sync/household` (for example in Obsidian) propagates to Kind2's Markdown directory and to the enrolled iPhone, and that edits on the iPhone appear atomically inside `~/Sync/household`.

Use the live presence fixture to exercise the editor without household data. Run
`cargo run --locked -p notes-peer --example presence_review -- /absolute/path/to/fresh-fixture`
with `umask 077`. Pass the contents of its `invite` file to
`testFreshPeerInviteAndNoteHandoff` as `NOTES_PEER_REVIEW_INVITE`, a fresh UUID as
`NOTES_PEER_REVIEW_ID`, and the fixture directory as `NOTES_PEER_REVIEW_PRESENCE_DIR`.
The test joins on the simulator, opens Notes, checks Alex's presence in the
editor, then signals Alex's departure. Keep the fixture directory private and
discard it after the run. The public-relay engine check is
`cargo test --locked -p notes-peer presence_pushes_over_public_relay_with_direct_udp_disabled -- --ignored --nocapture`.

## Real-device scenarios

| Scenario | Exercise | Expected result |
| --- | --- | --- |
| Enroll and sync roster | Start with empty stores. Bootstrap the workspace, share the invite, and open it or scan its QR on the second phone. Update a person in Kind2's `.household.json`, then reopen the phone offline. Try reuse and an invite for a different group. | The intended workspace opens. One endpoint redeems the invite. Both phones resolve the synced person in mentions and properties, including offline. Unauthorized installations receive no note or roster contents. |
| Non-overlapping phones | With B inactive, edit and create a fixture on A. Wait for Kind2 confirmation, close A, restart Kind2, then open B. Repeat with roles reversed and once with a dropped acknowledgement. | Both docs arrive once with correct Markdown. Retried operations settle and show confirmation only from persisted coverage. |
| Kind2 unavailable | Stop Kind2. On two preapproved phones with fresh roster grants, edit separate lines offline, then bring the phones online. Also add a linked child. Repeat with the approved relay forced by a test network configuration. | Both phones converge without Kind2. The active path is observable as direct or relayed. Changes remain pending for Kind2 until it returns, then reach the Markdown workspace. |
| Foreground recovery | Switch between Wi-Fi and cellular, background with a note open, reopen, and force-quit and relaunch with unsynced text. Repeat during a relay disconnect. | Local text survives. The active app rejoins and recovers missing edits. Old presence clears and returns only for the active note. |
| Filesystem | Edit a fixture externally on Kind2 while a phone edits a different line. Create, move, remove and recreate a path. Simulate a failed write and a simultaneous filesystem change. | Both changes survive, external files are discoverable, and removal does not resurrect an old ID. A path conflict preserves both inputs. Confirmation waits for projection. |
| Access expiry | Revoke a peer at Kind2, distribute the revocation to one connected phone and test an isolated peer with an expired roster. Attempt catalog, note and presence reads and writes. | Known revocation takes effect immediately. After expiry the isolated peer can still edit locally. Sharing resumes for an approved device after it refreshes its roster on Kind2. A revoked device remains denied. Diagnostic evidence contains no household content. |

Use the [native UI review](../../apps/ios/DESIGN.md#review-a-running-build) with synthetic data for existing enrollment, pending/success states, roster and presence. Review actual screenshots in light and dark appearance at standard and accessibility text sizes. Record model, OS, appearance and text size. Verify native screen choices against the [iOS product baseline](../002-collaborative-ios-notes/spec.md).

## Fresh launch rehearsal

1. Start the new test peer with an empty Markdown root, fresh identities and a fresh roster. Enroll both phones. Check that the deployed configuration exposes only the new notes sync path and that the previous client cannot exchange notes with the new peer.
2. In the actual Release app, exercise open/cancel, write/link, tap to navigate back, checklists and search. Confirm the leaf note and its companion directory use Option A, and the landing page shows unlinked files.
3. With the Release app connected and later interrupted, inspect the editor with the keyboard open and recheck search. Confirm successful sync stays quiet and waiting or failure feedback appears only when actionable. Compare compact iPhone and iPad screenshots using the native review guide.
4. After writing synthetic edits on the new peer, pause it and recover from its verified checkpoint. Confirm the restored peer serves those edits through the same sync path.

Record the tested source revision, exact dependency pins, iOS floor, test environments, relay ownership, and all observed failures. Release approval depends on the [plan's gates](plan.md#release-decisions).

## Rollout record (2026-12-06)

- **Rust suite:** `cargo clippy --locked --workspace --all-targets -- -D warnings` (0 warnings) and `cargo test --locked --workspace` (20/20 passed, including `bounded_decoder_rejects_oversized_doc_update_count` and `desktop_folder_peer_round_trips_markdown_edits_with_kind2_and_phone`).
- **iOS verification:** Rebuilt `NotesPeerFFI.xcframework` (`aarch64-apple-ios` + `aarch64-apple-ios-sim`, iOS 17.5 floor); passed all `HouseholdNotes` unit tests and `HouseholdNotesUIReview` (`testReadmeUnlinkedAppendixSwipeDrillInAndCheckboxToggling` + `testSettingsInviteAndSaveFailureRecovery`) on disposable iPhone 16 Pro (`iOS 26.5`, Light / Standard) with screenshots inspected and 0 accessibility audit issues.
- **Kind2 deployment:** Built Linux release `notes-kind2` on `kind2` (`x86_64`), bootstrapped fresh test workspace at its peer state and Markdown root using Iroh's default public relays (`presets::N0`), enabled the peer service, and retired legacy HTTP/WS sync routes in `/etc/caddy/Caddyfile` (`POST /v2/workspace/sync` → `404`, `GET /invite` → `200`).
- **Mac desktop folder peer:** Installed `~/.local/bin/notes-kind2`, enrolled against Kind2 over Iroh default public relays, verified live bidirectional Markdown round-trip (`~/Sync/household/README.md` ↔ Kind2), and started LaunchAgent `app.pfer.household.notes.peer`.
- **iPhone Release app:** Built, installed, and launched `app.pfer.household.notes` on `Pablo’s iPhone`; fresh single-use invite link copied to clipboard for 1-tap enrollment.
