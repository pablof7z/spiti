# Verify Android and iPhone parity

## Build and baseline checks

Push the candidate to `origin` and fetch it in a disposable M1 worktree. Verify `git rev-parse HEAD` against the candidate. On M1 from the repo root:

```sh
runner="$HOME/.agents/skills/m1-simulator-tests/run-android.sh"
"$runner" --host apps/android/scripts/build-notes-peer.sh
cd apps/android
"$runner" --host ./gradlew --no-daemon assembleDebug testDebugUnitTest
"$runner" --emulator ./gradlew --no-daemon connectedDebugAndroidTest
```

Collect the Gradle reports before deleting the test worktree. Use the receiver's UUID for a disposable iPhone simulator. Build the matching NotesPeer package and run the cross-platform fixture tests with `xcodebuild test -project apps/ios/Spiti.xcodeproj -scheme Spiti -destination "id=<uuid>" -only-testing:SpitiTests/CrossPlatformFixturesTests`. Run the repository's Bazel checks for shared Rust and both platform guardrail scripts.

## App scenarios

Run in a disposable group with synthetic members and records.

| Scenario | Verification |
| --- | --- |
| Invite and join, then pair in both directions | Compare stable group IDs, profile, names and assets. Change a note offline and converge on both apps. Revoke a device from an inactive group and confirm denial after reconnection. Install over the Android baseline and check existing state before trying mixed-version enrollment. |
| Groups and members | Warm two groups, switch repeatedly during background sync, and compare the resulting drafts and history. Hide and reveal a member across clients and compare choices, history and membership. |
| Editor | From a note in the sidebar, edit prose, select a link, toggle a nested todo, add a table row and edit cards/code. Exercise hardware arrows and Backspace with the IME open. Save a draft and archive/restore a branch. Inspect the other client's rendered note and the persisted Markdown. |
| Views and navigation | Find a README-backed folder by title. Find a descendant by its title and inspect its ancestor-title breadcrumb. Edit a view and its attachment on both clients. Interleave updates to two members' pins and confirm both lists survive. Long-press a card to move it, drag a card between columns on a wide screen, and create one in a constrained column. Switch between Separate, Grouped, and Hidden. Check child row disclosure, property badges, and parent-only moves. Verify nested filters, mentions, relative windows and archive controls. |
| Calendar, Contacts and Quick Actions | Create a timed event over a DST boundary in a scoped view, inspect export bytes and cross-client dates, and observe a subsequent edit in the opt-in device calendar. Import a test contact and try visible detail actions. Open a child-scoped template Quick Action with editor focus and leave it untouched. Reopen it, edit it and verify the new note on iPhone. Repeat untouched and edited drafts from New Note and Quick Open. |
| Agent and explicit save | Stream and cancel a synthetic session, follow a note link, and compare its attribution. Verify the marker after a durable write, another deliberate Save with unchanged body, dirty leave, unedited leave and retry. Observe ordinary edits through the configured debounce path. |
| Layout | Inspect handset and Daylight screenshots in light and dark with normal and large text. Exercise keyboard, Back, touch and accessibility actions through their normal entry points. |

Select the Daylight USB serial through the M1 runner. Confirm the model and API before installing the verified APK. Record installation, launch and interactive outcomes separately from emulator results.

## Android HTTPS App Links

Build a direct-distribution release on M1 with `:app:assembleRelease`. Align the unsigned APK with Android SDK `zipalign -P 16 -f 4`, then sign it with `apksigner` using the `spiti-android-release` alias in `~/.local/share/spiti/signing/android-release.p12`. The encrypted PKCS#12 has a mirrored copy on the primary Mac. Its password is in that Mac's login Keychain under **Spiti+ Android release signing** with service `io.f7z.spiti.android.release-signing`. Provide the password through `apksigner --ks-pass stdin` without placing it in shell arguments, logs, or the repository. Keep using this signer for updates to direct-distribution installs. For an in-place debug update, compare the installed APK certificate with the build signer first. The Daylight installed during this parity work used the primary Mac’s debug key.

Use the intended distribution APK. On M1 run Android SDK `apksigner verify --print-certs` on that APK and compare its signer SHA-256 with the fingerprint in the website’s `/.well-known/assetlinks.json`. For Play distribution, use the app signing certificate shown in Play Console. The live statement must name `io.f7z.spiti` and include `delegate_permission/common.handle_all_urls`. [Android website association guide](https://developer.android.com/training/app-links/configure-assetlinks)

Serve the committed `apps/backend/deploy/invite/` tree from `/opt/spiti/invite` on Kind2. Update that directory and the `notes.f7z.io` Caddy site when the web handoff changes. Verify that `https://notes.f7z.io/.well-known/assetlinks.json` returns the exact committed JSON after each web handoff update.

Install the intended APK on the selected test device with the M1 runner. Re-verify `io.f7z.spiti` with `adb shell pm verify-app-links --re-verify io.f7z.spiti`, then inspect `adb shell pm get-app-links --user cur io.f7z.spiti` for a `verified` state on `notes.f7z.io`. Open each public HTTPS route with a synthetic offer from a browser or a package-independent `VIEW` intent. Record the device, APK signer and app screen reached for `/invite` and `/pair`. Confirm Android leaves other paths with the browser. [Android verification guide](https://developer.android.com/training/app-links/verify-applinks)

The web fallback is a separate check. Open either public page in a browser and tap **Open Spiti+**. This exercises the page’s `spiti://` link and the app router. Release certificate verification uses the Android system result above.
