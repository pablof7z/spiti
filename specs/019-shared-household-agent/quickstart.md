# Quickstart & Validation Guide: Shared Household Agent (Spec 019)

**Feature**: `019-shared-household-agent`  
**References**: [spec.md](spec.md) · [data-model.md](data-model.md) · [spiti-edit-cli.md](contracts/spiti-edit-cli.md) · [agent-streaming-api.md](contracts/agent-streaming-api.md) · [telegram-bridge.md](contracts/telegram-bridge.md)

All verification exercises use **disposable synthetic workspaces, disposable identities, and test/staging chats** per Constitution Principle V before enabling production household access.

---

## 1. Prerequisites

- Rust toolchain (`rust-toolchain.toml`) and `cargo`
- Node.js 24.x (`apps/household-agent`) and `@earendil-works/pi-coding-agent` (`pi --mode rpc`)
- Xcode + `xcodegen` + `xcodebuildmcp` with an installed compact iPhone simulator (and iPad/Mac Catalyst for sidebar verification)
- For `kind2` staging/production verification: enrolled `notes-kind2` peer, Caddy routes (`agent.f7z.io`, `household-bot.f7z.io`), and `whisper.cpp` Base model at `/opt/household-telegram/whisper`

---

## 2. Automated Verification Commands

### A. Rust Peer, Attribution, Auth Signing & `spiti edit` CLI
```sh
cargo test -p notes-peer
cargo test -p notes-kind2
```
**Expected outcomes**:
- `LocalNotes::sign_agent_auth` signatures verify against `.household.json` `EndpointId` and fail for unlinked/unknown peers.
- `history::extract_note_changes` parses `agent-session:<id>:<title>` commit messages, keeps edits from distinct sessions uncoalesced, and preserves one-tap restore.
- `spiti edit --json` applies clean edits, 3-way merges non-overlapping concurrent edits (`status: "merged"`), preserves human work on overlapping edits (`status: "conflict"`), and hard-rejects `lock: true` notes (`status: "locked"`), `.household.json`, and path traversal (`status: "forbidden_path"`).
- Live presence (`Presence::edit`) publishes `"Agent · <title>"` with moving UTF-16 selection offsets during incremental edit bursts and clears automatically upon completion or error.

### B. Streaming Agent Server & Unified Telegram Bridge (`apps/household-agent`)
```sh
cd apps/household-agent
npm run typecheck
npm test
```
**Expected outcomes**:
- Multi-session CRUD maps 1-to-1 to Pi RPC JSONL sessions under `sessions_dir` and enforces strict `(group_id, owner_member_id)` isolation.
- Ed25519 signed-header auth accepts enrolled peers, rejects expired/tampered signatures (`401`), and immediately rejects revoked peers (`403`).
- SSE `/stream` emits live `text_delta`, `activity`, `note_link`, and terminal events and replays missed events cleanly using `Last-Event-ID`.
- `/stop` sends Pi RPC `abort` and halts an active turn cleanly; duplicate `client_message_id` retries deduplicate without rerunning the turn.
- Telegram webhook tests verify: authorized DM / `@mention` / reply-to-session continuation, `/new` session creation visible in the member's App session list, Brain dump routing into Spiti+ docs with **zero writes to legacy `tasks.md`**, voice note transcription + temp-file cleanup, silence on ordinary group chat and unauthorized users, and `/pause` / `/resume` blocking both Telegram and App turns.
- Diagnostic log assertions confirm zero prompt bodies, replies, note contents, audio bytes, or credentials appear in logs.

### C. Spiti+ iOS & macOS Unit + UI Review Suite (`apps/ios`)
```sh
xcodegen generate --spec apps/ios/project.yml
xcodebuildmcp simulator test --scheme SpitiUIReview --configuration Debug \
  --simulator-id "$NOTES_SIMULATOR_ID" --derived-data-path build/notes-ui-review
```
**Expected outcomes**:
- Unit tests pass for `AgentClient` Ed25519 request signing, SSE parser + `Last-Event-ID` reconnect, multi-group session scoping, offline cache fallback, and `NoteChangeEntry` agent+session formatting.
- Simulator UI review exercises the synthetic `agent-showcase` scenario on compact iPhone (Light/Standard and Dark/Accessibility-XXXL) and iPad/Mac Catalyst sidebar:
  - Bottom tab bar shows `Home`, `Agent`, `Contacts`, and trailing `Search`; Mac/iPad sidebar shows `Home`, `Agent`, `Calendar`, `Todos`, `Contacts`, `Search` with `⌘1`–`⌘6`.
  - Session list displays multiple sessions with status badges, allows starting a new session, streams mock replies and tappable edited-note chips, supports **Stop**, and shows clean offline/unconfigured states.
  - Note **Changes** sheet displays `"Agent · <session title>"` attribution and restores cleanly.
  - Zero unresolved `performAccessibilityAudit()` failures.

---

## 3. End-to-End Live Collaboration Drill (Disposable Workspace)

1. Start a disposable `notes-kind2 serve` peer with `--control-socket /tmp/spiti-test/peer.sock` and join a simulator/Mac Spiti+ client to that disposable group.
2. Start `apps/household-agent` pointed at `/tmp/spiti-test/peer.sock` and a test Pi session directory.
3. Open an unlocked note `projects/kitchen.md` in Spiti+.
4. In the Spiti+ **Agent** tab (or synthetic Telegram webhook), ask the agent to append a short comparison to `projects/kitchen.md`.
5. **Verify live**:
   - Agent response streams live in the Agent tab with a tappable link to `projects/kitchen.md`.
   - Switching to (or watching side-by-side on Mac) `projects/kitchen.md` shows the agent's collaborator avatar, live cursor moving through the edited section, and incremental edits arriving within 2 seconds.
   - Opening `[...]` → **Changes** shows the edit attributed to the agent and its session title, with working **Restore This Version**.
6. Lock `projects/kitchen.md` (`lock: true`) and repeat a write request → verify the agent reports refusal and the note is unchanged.

---

## 4. `kind2` Deployment & Cutover Checklist

1. Follow `SPITI-RELEASE.md` to back up staging/existing state, deploy production `spiti.service` (`notes-kind2 serve /var/lib/spiti/peer /var/lib/spiti/markdown --control-socket /run/spiti/peer.sock`), and enroll `kind2` as an `Agent` member in the live Spiti+ group.
2. Install `/usr/local/bin/spiti` CLI and verify `spiti list --json` works under the `household-agent` service user.
3. Deploy `household-agent.service` (with Pi CLI + operator config on `kind2` and Caddy site `agent.f7z.io` + updated `household-bot.f7z.io` upstream).
4. Stop and disable legacy `household-telegram.service` once synthetic + live staging verification passes; archive `/var/lib/household-telegram/tasks.md` read-only so zero new writes go to it.
5. Verify on real iPhone + Mac + Telegram: live streaming Agent tab, live cursor/typing edits on a test note, `Changes` session attribution + restore, Telegram voice note landing in Spiti+ docs, and `/pause` + `/resume`.
