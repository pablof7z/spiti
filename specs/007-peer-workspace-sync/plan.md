# Implementation Plan · Peer workspace sync

- **Git branch** `master`
- **Spec Kit feature** `007-peer-workspace-sync`
- **Date** 2026-12-06
- **Spec** [Peer workspace sync](spec.md)

## Summary

Phones, desktop Markdown folder peers (macOS/Linux, e.g. `~/Sync/household` for Obsidian), and Kind2 run the same Rust peer engine. Iroh connects them directly or via Iroh's default public relays (`presets::N0` / `RelayMode::Default`, with optional custom relay override). The engine exchanges standard Loro Protocol v1 messages for notes, the workspace catalog, membership and ephemeral presence. Kind2 serves as the always-on durable authority peer and writable Markdown workspace; desktop folder peers enroll via invite and keep a real synced Markdown folder on disk. Launch from a fresh workspace and replace the legacy HTTP sync requests and live WebSockets together.

## Technical context

| Area | Decision |
| --- | --- |
| Languages | One shared Rust core, one Kind2 Rust executable, generated Swift bindings, existing Swift editor |
| Dependencies | Iroh Rust (`presets::N0` default public relays + optional custom relay override), upstream Rust `loro-protocol` codec with bounded pre-decode validation, Loro, Tokio frame codec, SQLite and UniFFI |
| Storage | Transactional checkpoints per peer, Keychain for iPhone secrets, `0600` keys and SQLite on Kind2 and desktop folder peers, real Markdown files on Kind2 and desktop folder peers (`~/Sync/household`) |
| Deployment | iOS and iPadOS 17.5 minimum, Linux systemd on Kind2, macOS desktop folder peer (`~/Sync/household`), separate staging roots and identities |
| Testing | Rust protocol and storage tests, XCFramework compile and device link, existing iOS suites and UI Review, two staging iPhones on separate networks |
| Targets | Preserve the two-second live edit and 30-second catch-up targets under stable conditions. Validate one household and two phones first. |
| Scope | Workspace replication, locally synced roster, fresh enrollment and live collaboration. Keep the existing editor, Markdown content model and Telegram workflows. |

## Constitution check

| Principle | Design and verification |
| --- | --- |
| I. Household Control | The household controls signed membership. Admission verifies endpoint and workspace before serving any room. Revocation closes learned sessions and leases bound isolated authority. |
| II. Privacy by Default | Peers encrypt notes end to end over Iroh QUIC. Staging and production pin distinct authority and service identities. Pablo approved Iroh's default public relays (`presets::N0`) for staging/normal routing; relays see only encrypted packets and routing metadata, never note text, filenames, presence, or credentials. Diagnostic logs omit private contents. |
| III. Clear App Ownership | The shared Rust engine owns replication and durable state. `apps/backend` owns Markdown projection and external-edit reconciliation for both Kind2 (`serve`) and desktop folder peers (`join` / `sync`). Swift owns the iOS editor and status presentation. |
| IV. Reliable and Reversible Changes | Durable acknowledgements, causal checkpoints, catalog tombstones and recorded file materialization support idempotent retry and recovery for work created after launch. |
| V. Verification on Real Workflows | Automated checks cover rejection, retries, conflicts and restart. Staging verifies the invite, direct and relay paths, offline handoff, reconnect and Markdown round trip on real iPhones. |

**Before research** — The proposal fits the constitution with explicit acceptance and deployment gates.

**After design** — The [data model](data-model.md), [peer contract](contracts/peer-sync.md), and [verification guide](quickstart.md) assign all five principles to testable behavior. Both prior external blockers are now resolved: bounded pre-decode validation removes the `loro-protocol 0.3.0` OOM vector immediately without waiting on upstream PR 68, and Pablo approved Iroh's default public relays (`presets::N0`). No constitution violations remain.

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

The shared core is the only owner of workspace CRDTs, peer sessions, membership verification and confirmation state. Swift receives editor data and operations through generated bindings. The Rust `apps/backend` binary (`notes-kind2`) adds filesystem observation and atomic `.md` projection for both Kind2 (`bootstrap` / `invite` / `revoke` / `serve`) and desktop folder peers (`join` / `sync <state> <markdown-dir>`). The editable Markdown tree stays the household's source of truth on Kind2 and on Pablo's Mac (`~/Sync/household` for Obsidian). SQLite holds the Loro checkpoint and write recovery state. Keep Markdown projection out of iOS so phones need neither a file watcher nor a local server process.

## Sequence

1. **Verify the binding.** Pin the reviewed upstream codec. Prove Rust-to-Rust Iroh and standard Loro frames with trusted synthetic data. Test frame bounds, compatibility fixtures, reconnect, role reversal, version repair and fragments. Generate the same core as a Swift XCFramework and prove simulator and device link on the chosen deployment target.
2. **Implement shared persistence and workspace rooms.** Give the engine one transaction boundary for catalog edits, note saves, pending imports and checkpoints. Integrate Kind2's controlled Markdown projection and external edit watcher. Exercise direct handoff, stale edits, path collisions, catalog changes and restart at write boundaries.
3. **Connect iOS and enrollment.** Integrate the Swift workspace facade and app lifecycle. Keep the invite link and QR entry points while enrolling new identities. Persist the synced roster for offline mentions and properties. Restore room subscriptions after transport loss, keep confirmed sync quiet, and clear expired presence.
4. **Verify a fresh launch.** Bootstrap isolated staging peers with empty stores and enroll two phones. Exercise the real Staging app, including Option A links and checklist behavior, offline roster, direct and relay paths, and actionable sync failure. Verify the deployment exposes only the new notes sync path before production activation.

## Removal at launch

Replace the existing Node notes sync server with the Rust peer. Remove the legacy `/v1/sync`, `/v1/live`, `/v2/workspace/sync`, and `/v2/live` handlers and matching routes. Remove HTTP invite issuance after peer enrollment replaces it. Remove the Swift and JS workspace sync clients, duplicate Loro dependencies, and obsolete server/client tests and config. Keep a static invite landing page only where needed for the current link and app handoff. A static page carries provisioning instructions and serves no notes or sync payloads.

## Alignment with Spec 006 and the roster follow-up

DigDig session 51609, messages 884, 889 and 914, establishes real editable Markdown, the directory landing view, and Option A. Keep `README.md` followed by unlinked files, flat leaf notes with companion directories, ordinary relative links, and the block editor’s native navigation and checklist behavior. The peer engine replaces sync below those workflows.

Message 1211 asked for a locally synced roster and suggested `.household.json`. Pablo subsequently confirmed (2026-12-06): **no permissions and no folder gating in `.household.json`**—keep root `.household.json` strictly as an operator-editable people list on Kind2, replicated via the signed `membership` room for offline mentions and note properties.

Pablo also confirmed (2026-12-06) that the desktop peer must run on his Mac pointed at `~/Sync/household` so editing Markdown files in Obsidian syncs bidirectionally with Kind2 and his iPhone.

Messages 708–709 and 867 document a Debug/Staging gap. Check the actual Staging build with a reachable peer, an interrupted sync and the keyboard or search open. Use the existing UI review to preserve compact-phone and iPad layout, the editor gestures, and unobtrusive success state.

## Release decisions

- **Bounded decoder (`T023`)** — Enforce strict pre-decode validation (checking `room_id <= 128` and `DocUpdate` element `count <= remaining_bytes`) in `crates/notes-peer/src/transport.rs` right before calling `loro_protocol::decode()`, tested with adversarial OOM payloads, and remove the localhost-only `require_bounded_decoder()` gate. Upgrade to an upstream `loro-protocol` release once PR 68 publishes.
- **Public Iroh relays (`T025`)** — Approved by Pablo (2026-12-06): use Iroh's default public relays (`presets::N0` / `RelayMode::Default`) by default (`relay: None` in `WorkspaceIdentity`), while keeping optional custom `RelayUrl` support for isolated tests or future self-hosting.
- **Desktop Markdown folder peer (`T027`)** — Add `join <state> <invite>` and `sync <state> <markdown-dir>` subcommands to `notes-kind2`, verified with a round-trip test and live deployment syncing `~/Sync/household` on macOS ↔ Kind2 ↔ iPhone.
- **Recovery** — Pause the peer if activation fails. After the workspace is in use, recover from its verified durable checkpoint using the same peer protocol.
