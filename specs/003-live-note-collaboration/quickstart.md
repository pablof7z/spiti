# Quickstart · Verify Live Note Collaboration

For the current implementation and test commands, see [Peer workspace sync](../007-peer-workspace-sync/quickstart.md) and [Run a folder peer](../008-phone-created-groups/quickstart.md).

## Verification record · 2026-12-04

- Backend typecheck and all 15 tests passed, including credential rotation, live revocation, lease expiry, and restart with an open connection. All 16 iOS unit tests passed, including UTF-16 projection, composition ordering, and reconnect with the saved selection.
- The two native UI review tests passed on the Household Notes UI Review iPhone simulator with iOS 26.5. Inspected light at standard size and dark at the largest accessibility text size. The synthetic collaborator's named caret and wrapped selection were visible with the keyboard open. At the largest size the initials indicator remained available when the inline tag had no space. The UI test found the collaborator's accessible name and verified uninterrupted typing. A full manual VoiceOver, Reduce Motion, and input-method review remains open.
- Backend release `a64d2cb084fe` was deployed on Kind2. The loopback live route rejected missing approval, relayed ten cursor changes in 5–18 ms, and delivered ten committed revision notices followed by public HTTPS sync in 41–74 ms. A disposable credential was revoked and its socket closed. These timings come from a script on kind2. The public WebSocket route and the two-phone latency trial remain open.
- The shared Caddy configuration validated with the live route. Reload and the admin API timed out, so public HTTPS keeps serving the previous route set. The deployed backend continues to serve the original sync API through that route set.

## Verification record · 2026-12-05

- The validated Caddy configuration was applied with a controlled restart on kind2. Public HTTPS returned 401 for an unauthenticated WebSocket upgrade. The invite page, Apple association, Blossom endpoint, and Highlighter relay returned their expected responses after the restart.
- Two authorized clients using one disposable credential verified ten public WebSocket cursor or selection updates in 5–6 ms each. Ten edit notifications followed by HTTPS fetch took 32–84 ms each. Revocation closed the connection. These are scripted transport measurements from kind2 over its public hostname.
- The same signed pilot build was installed and launched on Pablo's iPhone (iOS 27.3) and Marina's iPhone (iOS 27.2). The scripted results leave the full physical typing and reconnect acceptance trial open.
