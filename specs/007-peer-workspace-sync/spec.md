# Feature Specification · Peer workspace sync

- **Branch** `master`
- **Created** 2026-12-06
- **Status** Draft
- **Input** Use one peer-to-peer sync transport on iPhones, Mac desktop folder peers, and Kind2. Kind2 is an always-on peer. Reuse Loro Protocol over Iroh using Iroh's default public relays. Start with an empty workspace and enroll devices from scratch. Keep real Markdown files on Kind2 and on desktop folder peers (such as `~/Sync/household` on macOS for Obsidian). Keep `.household.json` strictly as a people list with no permissions.

This supersedes the Kind2-only network destination in [002](../002-collaborative-ios-notes/spec.md) and the request and live transports used by [006](../006-markdown-workspace-and-block-editor/spec.md). Keep the Markdown workspace, offline editing, people and approval, and live collaboration from [002](../002-collaborative-ios-notes/spec.md), [003](../003-live-note-collaboration/spec.md), and [006](../006-markdown-workspace-and-block-editor/spec.md).

> [Phone-created groups](../008-phone-created-groups/spec.md) supersedes this spec’s membership, enrollment, and confirmation rules.

## User scenarios

### US1 · Sync with Kind2 at different times

1. An approved member edits offline, closes the app, and reopens it with the edit intact.
2. With the other phone offline, the first phone connects to Kind2 and receives confirmation only after Kind2 saves the edit.
3. Kind2 restarts. The second phone opens Household Notes while the first phone is offline and receives the edit and any newly created file exactly once.
4. If the connection drops before confirmation, reopening retries safely. The app distinguishes local saves from confirmed handoff to Kind2.

### US2 · Sync directly when Kind2 is unreachable

1. Two approved phones that have learned each other's identities and have valid membership access edit a synthetic note independently. With Kind2 stopped, they reconnect and converge, including newly created notes and visible live activity.
2. A direct path fails. The phones reconnect through the peer transport's relay and continue exchanging updates through the same sync protocol.
3. A phone goes from Wi-Fi to cellular, backgrounds during an edit, or loses the live connection. Its saved changes remain available. Once the app is active and a peer is reachable, it catches up and restores presence for the open note.
4. When Kind2 returns, either phone can pass it the merged work. Changes that never reached Kind2 remain pending for Kind2 even when both phones can see them.

### US3 · Work in the same Markdown folder

1. A member saves an edit in a normal editor on Kind2 or in a synced desktop folder peer (for example `~/Sync/household` opened in Obsidian on macOS). Connected phones and Kind2 see the edit, and an independent phone edit appears in those same Markdown files.
2. Concurrent additions and edits converge without dropping either document's work. Delete-versus-edit and path collisions retain the affected work for recovery.
3. From a new workspace, a member opens a directory at its `README.md` followed by unlinked files. A sub-note stays a flat Markdown file. Its children live in its companion directory, and existing relative links keep working.

### US4 · Control membership

1. An approved household member shares an invite. A recipient opens the invite or scans its QR code, chooses a display name, and joins the correct workspace after approval.
2. A stranger, a peer from the other environment, and a revoked device with an expired grant receive no workspace data or presence and cannot write to shared notes.
3. Devices that receive a revocation enforce it immediately. With Kind2 offline, a device can continue exchanging data only within the validity of the last verified membership grant. An expired grant leaves local editing available and requires reconnection to Kind2 for shared access.
4. A member can resolve people in mentions and note properties using the locally synced roster, including after relaunching the app offline.

## Functional requirements

- **FR-001** Every notes sync connection among approved phones, desktop folder peers, and Kind2 MUST use Iroh (with Iroh's default public relays and optional custom relay override) and the same Loro Protocol v1 binding. Use the same connection policy for live editing, catch-up, and relay fallback.
- **FR-002** Every peer MUST exchange missing Loro changes for notes and the workspace catalog. Kind2 MUST persist accepted edits and make them available independently of other participants. Desktop folder peers MUST project accepted edits into a real local Markdown directory and reconcile external editor edits back into Loro. Live presence MUST expire and remain ephemeral.
- **FR-003** A successful handoff MUST survive a Kind2 process restart. Retry MUST converge without duplicate logical effects. Interrupted, out-of-order, and unconfirmed work MUST remain recoverable.
- **FR-004** Markdown on Kind2 and on desktop folder peers MUST remain normal readable and editable files (usable from editors such as Obsidian). Relative links, external edits, and safe workspace paths MUST continue to work. A deletion, move, or conflicting path MUST preserve work required for recovery.
- **FR-005** A device MUST authenticate with its own peer identity and current workspace membership. A display name, peer address, or relay MUST grant no authority. Denied peers MUST receive no catalog, note, or presence bytes.
- **FR-006** Workflow verification MUST use disposable identities and Markdown roots, with synthetic or explicitly approved records. Operator logs MUST omit note bodies, note paths, device secrets, invite material, and presence.
- **FR-007** Launch MUST initialize a fresh workspace, empty Markdown root and new enrollment. Retire the previous notes sync routes and old clients' server access at launch.
- **FR-008** Foreground catch-up MUST start after activation and recover after transport loss. Offline editing and last confirmed state MUST remain usable with connectivity or approval unavailable.
- **FR-009** The roster MUST replicate to approved devices and remain available locally for mentions and note properties. Root `.household.json` holds people metadata only with no permission fields or folder-level permission gating. Only workspace authority can change membership.
- **FR-010** Preserve the Option A path layout and native linked-note, checklist and directory workflows from [006](../006-markdown-workspace-and-block-editor/spec.md). Keep successful sync quiet and present actionable waiting or failure states without obstructing the editor or search.

## Key entities

- **Workspace peer** — An approved, distinct device identity and a local replica. Kind2 runs continuously, stores shared updates, and maintains the Markdown folder.
- **Workspace catalog** — The shared view of files, document identities, and removal state.
- **Local checkpoint** — Durable note contents and CRDT recovery state, including work awaiting handoff.
- **Membership grant** — Authority to read and update one designated workspace, independently of connection reachability.
- **Presence session** — Temporary editing activity for an open note.

## Success criteria

- **SC-001** Both test phones converge on the same files and text in the non-overlapping Kind2 test and in the Kind2-unreachable phone test. Capture the selected peer, transport path, and relative order of events using synthetic fixtures.
- **SC-002** Every confirmed edit in the restart trial survives termination and reopening of Kind2. The drop-and-retry trial produces zero duplicate notes or operations visible to users.
- **SC-003** In stable test conditions, a live note edit targets the existing two-second window and workspace catch-up completes within the existing 30-second window. Record real-device results for Wi-Fi, cellular, relay, and app resume.
- **SC-004** Membership, path validation, and fixture isolation tests permit zero unauthorized reads or writes. Verify fresh enrollment from an empty workspace and resolve mentions and properties offline after the first approved roster sync.
