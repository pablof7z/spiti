# Quickstart: Collaborative iOS Notes

Use this guide once the implementation and test targets exist. Keep pilot data synthetic or explicitly approved. The [specification](spec.md) defines acceptance.

## Local validation

From the repository root, with Node 24.15+ and Xcode set up:

```sh
(
  cd apps/backend
  npm ci
  npm run typecheck
  npm test
)
xcodebuildmcp simulator list
xcodebuildmcp simulator test --project-path apps/ios/HouseholdNotes.xcodeproj \
  --scheme HouseholdNotes --simulator-id "$NOTES_SIMULATOR_ID"
```

Server tests use temporary SQLite files and synthetic data. Exercise adjacent edits, Unicode graphemes, overlapping replacement and removal, ambiguous repeated text, lost acknowledgements, recovery of previously queued edits, denied authorization, and restart across the same database. The iOS tests use an injected transport and temporary checkpoints to verify writing offline, typing while sync is in flight, retry after a dropped response, and keeping unsaved text available when a checkpoint write fails.

For changes to the iOS interface, run the [native UI review](../../apps/ios/DESIGN.md#review-a-running-build).

## Prepare kind2 staging

1. Recheck kind2, free space and the proposed loopback port. Verify `notes-staging.f7z.io` still resolves to kind2. Configure Caddy to issue a trusted certificate and route the staging hostname to the dedicated service. The service uses a separate systemd user, app-local Node runtime, and staging state directory.
2. Deploy the staging service and verify its local readiness probe, then verify HTTPS from Wi-Fi and cellular. A request to the sync route without a credential should return `401`, with no note data:

   ```sh
   curl -sS -o /dev/null -w '%{http_code}\n' \
     -H 'Content-Type: application/json' --data '{}' \
     "https://$NOTES_STAGING_HOST/v1/sync"
   ```

3. Use the backend's local operator command to bootstrap a named invite for the first phone. On kind2, run the following from a private operator terminal.

   ```sh
   sudo -u household-notes /opt/household-notes-staging/runtime/bin/node \
     /opt/household-notes-staging/current/src/operator.ts \
     --state-dir /var/lib/household-notes-staging invite "Pablo"
   ```

   Open the returned invite link on the first phone. From **Settings → Invite someone**, that phone can name and invite the next recipient by link or QR code. An invite shares the inviter’s current credential. Revoking that credential disables sync for everyone who used it.

   Configure Xcode development signing for the Staging build. Launch and verify each device separately:

   ```sh
   xcodebuildmcp device list
   xcodebuildmcp device build-and-run --project-path apps/ios/HouseholdNotes.xcodeproj \
     --scheme HouseholdNotes --configuration Staging --device-id "$NOTES_DEVICE_ID"
   ```

   The Staging configuration signs `app.pfer.household.notes.staging` with Associated Domains so iOS can open invite links in the app. Sign into Xcode with access to team `456SHKPP26` to provision a device build. When the browser blocks **Open Household Notes**, tap **Copy invite link** and then **Paste** on the app’s welcome screen. In-app QR scanning accepts the same invite directly.

## Staging acceptance

| Trial | Action | Expected outcome |
| --- | --- | --- |
| Device-local setup | Set different display names, then reopen both apps. | Names persist independently. An unapproved installation gets no shared notes and makes no writes, even if it uses an approved name. |
| Offline editing | Open the shared note on both devices, disable connectivity on each, then edit separate lines. Create another local note. Close and reopen both apps while offline. | Local text survives and displays as pending. The new note has one local entry. |
| Sequential reconnect | Reconnect the first device and confirm sync, close the first app, then reconnect the second. Reopen the first after the second confirms sync. Repeat with the roles reversed. | Each active device sees both changes within the spec's 30-second window. The offline-created note appears once. |
| Overlap | Replace the same sentence differently while offline. Repeat with one device removing a passage while the other rewrites it. | Both devices show the edit that synced last for that passage and preserve independent edits. Both can continue editing directly. |
| Lost response and restart | In the automated test, drop a successful response after the service commits. In staging, also restart the service after syncing overlapping changes. | A retry yields one logical save. After restart another authorized installation sees the confirmed merged text. |
| Environment and logs | Observe requests and operational logs during the trial, with synthetic fixtures. | The app uses the staging destination and only staging data changes. Note bodies and credentials are absent from diagnostic and proxy logs. |

Record device OS versions, observed reconnect times, failures and retry outcomes. An approved trial on iOS 17 is required before claiming that minimum version is verified.

## Pause and recovery

```sh
sudo systemctl stop household-notes-staging.service
sudo systemctl start household-notes-staging.service
```

Stopping sync leaves the database and device checkpoints intact. Check service logs and disk space before resuming after a write failure. Use a consistent SQLite backup written to approved storage. Restore with the staging service stopped. If restoring an older point, inspect retained device drafts and reconcile missing confirmed or pending work before resuming. Rotate or revalidate approvals in the restored database so revoked credentials stay revoked. Verify the restored staging database and repeat the two-device check before reopening normal staging use.

## Initial staging verification

These observations describe the initial pilot build, before automatic overlap handling.

- 2026-12-04 — The kind2 service is enabled, loopback readiness passes, and `https://notes-staging.f7z.io/v1/sync` serves the API with trusted TLS. Missing and invalid credentials were rejected. The public readiness path returned 404.
- Direct HTTPS trials with two approved test installations passed in both reconnect orders. Replaying a creation returned the original receipt. Competing replacements and a removal versus rewrite left review records available after service restart.
- The staged pause and resume preserved the database. A consistent SQLite backup passed integrity checking, restored into a separate loopback service, and retained unresolved reviews. Approval and revocation in the restored copy were isolated from the deployed database.
- Nine Node 24.15.0 backend tests and ten app unit tests passed. Two iOS 26.5 simulator installations enrolled through Settings, reopened unconfirmed edits while the service was paused, and checkpointed the same merged note after sequential relaunch. The second launch reached the merged server state in 2.3 seconds. A UI test displayed both versions of a staged conflict. The iOS 17 deployment target still needs a compatible runtime for verification.
- The signed Staging build installed and launched on Pablo's iPhone. The physical UI test timed out waiting for the device. CoreDevice reported that Marina's iPhone was locked and could not mount its developer disk image. HTTPS was checked over Wi-Fi. Cellular reachability and the physical two-device trial remain pending.
