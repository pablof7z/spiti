# Quickstart: Collaborative iOS Notes

For the current implementation and test commands, see [Peer workspace sync](../007-peer-workspace-sync/quickstart.md) and [Run a folder peer](../008-phone-created-groups/quickstart.md).

## Initial workflow verification

These observations describe the initial pilot build, before automatic overlap handling.

- 2026-12-04 — The kind2 service is enabled, loopback readiness passes, and `the original HTTPS sync route` serves the API with trusted TLS. Missing and invalid credentials were rejected. The public readiness path returned 404.
- Direct HTTPS trials with two approved test installations passed in both reconnect orders. Replaying a creation returned the original receipt. Competing replacements and a removal versus rewrite left review records available after service restart.
- The trial pause and resume preserved the database. A consistent SQLite backup passed integrity checking, restored into a separate loopback service, and retained unresolved reviews. Approval and revocation in the restored copy were isolated from the deployed database.
- Nine Node 24.15.0 backend tests and ten app unit tests passed. Two iOS 26.5 simulator installations enrolled through Settings, reopened unconfirmed edits while the service was paused, and checkpointed the same merged note after sequential relaunch. The second launch reached the merged server state in 2.3 seconds. A UI test displayed both versions of a test conflict. The iOS 17 deployment target still needs a compatible runtime for verification.
- The signed pilot build installed and launched on Pablo's iPhone. The physical UI test timed out waiting for the device. CoreDevice reported that Marina's iPhone was locked and could not mount its developer disk image. HTTPS was checked over Wi-Fi. Cellular reachability and the physical two-device trial remain pending.
