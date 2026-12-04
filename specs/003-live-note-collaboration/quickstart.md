# Quickstart · Verify Live Note Collaboration

Run after implementation using synthetic or explicitly approved notes. Use the existing [staging preparation](../002-collaborative-ios-notes/quickstart.md#prepare-kind2-staging) and [native UI review workflow](../../apps/ios/DESIGN.md#review-a-running-build).

## Local checks

From the repository root with Node 24.15.x and the Xcode simulator available:

```sh
(
  cd apps/backend
  npm ci
  npm run typecheck
  npm test
)
xcodebuildmcp simulator-management list
xcodebuildmcp simulator test --project-path apps/ios/HouseholdNotes.xcodeproj \
  --scheme HouseholdNotes --configuration Debug --simulator-id "$NOTES_SIMULATOR_ID"
xcodebuildmcp simulator test --project-path apps/ios/HouseholdNotes.xcodeproj \
  --scheme HouseholdNotesUIReview --configuration Debug --simulator-id "$NOTES_SIMULATOR_ID" \
  --derived-data-path build/notes-ui-review
```

- **Backend** — Test denied upgrade, note scoping, two peers sharing one credential, revocation and rotation while connected, lease expiry, actual revision notifications, receipt replay, and restart with an open socket. Confirm `/v1/sync` still serves an older client.
- **iOS** — Inject a revision hint during an outstanding exchange and verify a follow-up when the response is older. Exercise duplicates, reconnect, failed local saves, Unicode ranges, an ambiguous replacement, and an exchange arriving during IME composition.
- **Visual review** — With synthetic peer events, capture the open note without peers, a named caret, and a wrapped selection while scrolled with the keyboard open. Inspect light and dark screenshots at standard and large accessibility type sizes. Exercise system selection, paste, undo, IME input, Back, VoiceOver names, and Reduce Motion. Record device, OS, appearance, and type size.

## kind2 staging

1. Deploy the backend to the existing staging service and validate the additive Caddy route before reloading. Check loopback readiness and an existing client's normal sync. Check denial at the public live route without sending a credential:

   ```sh
   curl --http1.1 --max-time 5 -sS -o /dev/null -w '%{http_code}\n' \
     -H 'Connection: Upgrade' -H 'Upgrade: websocket' \
     -H 'Sec-WebSocket-Version: 13' -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' \
     'https://notes-staging.f7z.io/v1/live'
   ```

   Expect `401`. Use a privately enrolled staging build for positive authorization.

2. Install the same signed Staging build on both phones, repeating the command for each selected device ID:

   ```sh
   xcodebuildmcp device list
   xcodebuildmcp device build-and-run --project-path apps/ios/HouseholdNotes.xcodeproj \
     --scheme HouseholdNotes --configuration Staging --device-id "$NOTES_DEVICE_ID"
   ```

3. Use a disposable staging note and test credentials for scenarios that revoke access. Record the app revision, device and OS, network, results, and elapsed times. Use the normal Notes and Invite entry points.

## Two-phone trials

| Trial | Action | Expected outcome |
| --- | --- | --- |
| First open | Enroll both phones via one shared invite credential with distinct names. Open the same note, then focus its text on phone A. | Phone B can identify A and see its cursor. Both phones can publish separate markers. |
| Latency | Alternate sender roles. Record both screens in the same video. Send 10 short typing bursts and 10 caret or selection changes. Time from the last keystroke or completed gesture to its appearance on the other phone. | At least 9 of 10 in each set are visible within one second on stable Wi-Fi. |
| Concurrent typing | Type at separate positions in the same paragraph, then overlap a replacement. Include an emoji sequence and a composed accent. | The local cursor stays anchored to surviving text. A peer appears only at a valid location. Both notes converge under the existing merge rules. |
| Scope and expiry | Move one phone to another note, then background it. Repeat with airplane mode while the note is open. | Only peers in the open note are visible. Back and background clear promptly. A silent disconnect clears in at most 15 seconds. |
| Reconnect and recovery | Edit on both phones while disconnected. Relaunch the offline app, confirm the draft, and restore connectivity. Restart the backend while both editors are open. | Drafts survive relaunch. Both phones catch up and resume live editing. |
| Access | Revoke the disposable shared credential from the operator path while both phones are joined, then try reconnecting. Check operational logs. | Live updates end and both devices lose sync access. Logs omit names, cursor positions, note text, and credentials. |
| Fallback | Disable the live Caddy route, keeping the sync route active. Edit, disconnect, and reconnect. Restore the live route. | Ordinary sync succeeds over polling. Live editing resumes after reconnection with existing drafts and notes available. |

Use the [base pilot recovery guide](../002-collaborative-ios-notes/quickstart.md#pause-and-recovery) for durable-service issues. For a live-only issue, remove or revert the Caddy live route, reload Caddy, and verify polling with both phones. Keep the staging SQLite database and device checkpoints in place.

## Verification record · 2026-12-04

- Backend typecheck and all 15 tests passed, including credential rotation, live revocation, lease expiry, and restart with an open connection. All 16 iOS unit tests passed, including UTF-16 projection, composition ordering, and reconnect with the saved selection.
- The two native UI review tests passed on the Household Notes UI Review iPhone simulator with iOS 26.5. Inspected light at standard size and dark at the largest accessibility text size. The synthetic collaborator's named caret and wrapped selection were visible with the keyboard open. At the largest size the initials indicator remained available when the inline tag had no space. The UI test found the collaborator's accessible name and verified uninterrupted typing. A full manual VoiceOver, Reduce Motion, and input-method review remains open.
- Backend release `a64d2cb084fe` is active on kind2. The loopback live route rejected missing approval, relayed ten cursor changes in 5–18 ms, and delivered ten committed revision notices followed by public HTTPS sync in 41–74 ms. A disposable credential was revoked and its socket closed. These timings come from a script on kind2. The public WebSocket route and the two-phone latency trial remain open.
- The shared Caddy configuration validated with the live route. Reload and the admin API timed out, so public HTTPS keeps serving the previous route set. The staged backend continues to serve the original sync API through that route set.

## Verification record · 2026-12-05

- The validated Caddy configuration was applied with a controlled restart on kind2. Public HTTPS returned 401 for an unauthenticated WebSocket upgrade. The invite page, Apple association, Blossom endpoint, and Highlighter relay returned their expected responses after the restart.
- Two authorized clients using one disposable credential verified ten public WebSocket cursor or selection updates in 5–6 ms each. Ten edit notifications followed by HTTPS fetch took 32–84 ms each. Revocation closed the connection. These are scripted transport measurements from kind2 over its public hostname.
- The same signed staging build was installed and launched on Pablo's iPhone (iOS 27.3) and Marina's iPhone (iOS 27.2). The scripted results leave the full physical typing and reconnect acceptance trial open.
