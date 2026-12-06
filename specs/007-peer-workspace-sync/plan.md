# Implementation Plan · Peer workspace sync

- **Git branch** `master`
- **Spec Kit feature** `007-peer-workspace-sync`
- **Date** 2026-12-06
- **Spec** [Peer workspace sync](spec.md)

## Summary

Phones and Kind2 run the same peer engine. Iroh connects them directly or via its relay path. The engine exchanges standard Loro Protocol v1 messages for notes, the workspace catalog, membership and ephemeral presence. Kind2 serves as the durable replica and writable Markdown workspace. Launch from a fresh workspace and replace the current HTTP sync requests and live WebSockets together.

## Technical context

| Area | Decision |
| --- | --- |
| Languages | One shared Rust core, one Kind2 Rust executable, generated Swift bindings, existing Swift editor |
| Dependencies | Iroh Rust with an approved custom relay, upstream Rust `loro-protocol` codec, Loro, Tokio frame codec, SQLite and UniFFI |
| Storage | Transactional checkpoints per peer, Keychain for iPhone secrets, service-private key and SQLite on Kind2, real Markdown files on Kind2 |
| Deployment | Proposed iOS and iPadOS 17.5 minimum, Linux systemd on Kind2, separate staging roots and identities |
| Testing | Rust protocol and storage tests, XCFramework compile and device link, existing iOS suites and UI Review, two staging iPhones on separate networks |
| Targets | Preserve the two-second live edit and 30-second catch-up targets under stable conditions. Validate one household and two phones first. |
| Scope | Workspace replication, locally synced roster, fresh enrollment and live collaboration. Keep the existing editor, Markdown content model and Telegram workflows. |

## Constitution check

| Principle | Design and verification |
| --- | --- |
| I. Household Control | The household controls signed membership. Admission verifies endpoint and workspace before serving any room. Revocation closes learned sessions and leases bound isolated authority. |
| II. Privacy by Default | Peers encrypt notes end to end. Staging and production pin distinct authority and service identities. Operator-approved relay locations receive routing metadata only. Diagnostic logs omit note text, filenames, presence and credentials. |
| III. Clear App Ownership | The shared engine owns replication and durable state. Kind2's workspace module owns Markdown I/O and external edits. Swift owns the editor and status presentation. |
| IV. Reliable and Reversible Changes | Durable acknowledgements, causal checkpoints, catalog tombstones and recorded file materialization support idempotent retry and recovery for work created after launch. |
| V. Verification on Real Workflows | Automated checks cover rejection, retries, conflicts and restart. Staging verifies the invite, direct and relay paths, offline handoff, reconnect and Markdown round trip on real iPhones. |

**Before research** — The proposal fits the constitution with explicit acceptance and deployment gates.

**After design** — The [data model](data-model.md), [peer contract](contracts/peer-sync.md), and [verification guide](quickstart.md) assign all five principles to testable behavior. Staging activation depends on a bounded upstream decoder, verified platform support, and approval of the relay deployment.

## Structure

```text
specs/007-peer-workspace-sync/
├── spec.md
├── plan.md
├── research.md
├── data-model.md
├── contracts/peer-sync.md
└── quickstart.md

crates/notes-peer/                  shared peer, Loro documents and persistence
apps/backend/                       Kind2 executable, operator commands and deploy files
apps/ios/HouseholdNotes/            editor, enrollment, and Swift workspace facade
apps/ios/project.yml                generated binding and deployment target
```

The shared core is the only owner of workspace CRDTs, peer sessions, membership verification and confirmation state. Swift receives editor data and operations through generated bindings. The Kind2 executable adds filesystem observation and local administration. The editable Markdown tree stays the household's source of truth. SQLite holds the Loro checkpoint and write recovery state. Keep Markdown projection specific to Kind2 so a phone neither needs a file watcher nor depends on the Kind2 server process.

## Sequence

1. **Verify the binding.** Pin the reviewed upstream codec. Prove Rust-to-Rust Iroh and standard Loro frames with trusted synthetic data. Test frame bounds, compatibility fixtures, reconnect, role reversal, version repair and fragments. Generate the same core as a Swift XCFramework and prove simulator and device link on the chosen deployment target.
2. **Implement shared persistence and workspace rooms.** Give the engine one transaction boundary for catalog edits, note saves, pending imports and checkpoints. Integrate Kind2's controlled Markdown projection and external edit watcher. Exercise direct handoff, stale edits, path collisions, catalog changes and restart at write boundaries.
3. **Connect iOS and enrollment.** Integrate the Swift workspace facade and app lifecycle. Keep the invite link and QR entry points while enrolling new identities. Persist the synced roster for offline mentions and properties. Restore room subscriptions after transport loss, keep confirmed sync quiet, and clear expired presence.
4. **Verify a fresh launch.** Bootstrap isolated staging peers with empty stores and enroll two phones. Exercise the real Staging app, including Option A links and checklist behavior, offline roster, direct and relay paths, and actionable sync failure. Verify the deployment exposes only the new notes sync path before production activation.

## Removal at launch

Replace the existing Node notes sync server with the Rust peer. Remove the legacy `/v1/sync`, `/v1/live`, `/v2/workspace/sync`, and `/v2/live` handlers and matching routes. Remove HTTP invite issuance after peer enrollment replaces it. Remove the Swift and JS workspace sync clients, duplicate Loro dependencies, and obsolete server/client tests and config. Keep a static invite landing page only where needed for the current link and app handoff. A static page carries provisioning instructions and serves no notes or sync payloads.

## Alignment with Spec 006 and the roster follow-up

DigDig session 51609, messages 884, 889 and 914, establishes real editable Markdown, the directory landing view, and Option A. Keep `README.md` followed by unlinked files, flat leaf notes with companion directories, ordinary relative links, and the block editor’s native navigation and checklist behavior. The peer engine replaces sync below those workflows.

Message 1211 asks for a locally synced roster and suggests a root `.household.json` plus possible future directory overrides. Deliver the local roster now. Plan `.household.json` as an operator-editable people file on Kind2 and replicate the validated, signed roster in the existing membership room. Keep authorization at workspace scope for this release. Future restricted folders require scoped catalog and room access, including protection of path and content history.

Messages 708–709 and 867 document a Debug/Staging gap. Check the actual Staging build with a reachable peer, an interrupted sync and the keyboard or search open. Use the existing UI review to preserve compact-phone and iPad layout, the editor gestures, and unobtrusive success state.

## Release decisions

- **Upstream prerequisite** — Use a reviewed bounded Rust decoder upstream. The fix is pending at plan time. Trusted local fixtures can validate other work while it is outstanding. [Research](research.md#reuse-the-loro-wire-protocol-on-iroh)
- **Planning assumptions** — iOS 17.5 minimum, a 24-hour offline access window, 15-minute single-use invites, and a self-hosted relay outside Kind2's failure domain. Verify supported devices and approve relay metadata handling before activation.
- **Recovery** — Pause the peer if activation fails. After the workspace is in use, recover from its verified durable checkpoint using the same peer protocol.
