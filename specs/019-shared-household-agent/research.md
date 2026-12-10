# Phase 0 Technical Research: Shared Household Agent (Spec 019)

**Feature**: `019-shared-household-agent`  
**Date**: 2026-12-09  
**Inputs**: `spec.md`, `.specify/memory/constitution.md`, `crates/notes-peer`, `apps/backend`, `apps/household-telegram`, `apps/ios`, `opensidian` `edit --json` CLI, and `@earendil-works/pi-coding-agent` RPC documentation.

---

## Decision 1 — Pi Session Runtime on `kind2`

- **Decision**: Run each household agent session as a real, persistent Pi session via `pi --mode rpc --session <path> --session-dir <group-sessions-dir>` (strict LF-delimited JSONL framing over stdin/stdout, never Node `readline`), managed by a dedicated Node 24/TypeScript service (`apps/household-agent`) on `kind2`.
- **Rationale**:
  - Pablo explicitly wants each conversation to map 1-to-1 to a real Pi session running on `kind2` so he controls models, providers, skills, and web-research tools directly in Pi's `kind2` configuration with zero artificial app-side read limits.
  - Verified in `@earendil-works/pi-coding-agent/docs/rpc.md`: `--mode rpc` supports streaming events over stdout, structured `prompt`, `steer`, `followUp`, and `abort` commands, persistent session files (`--session` / `--session-dir`), and `--append-system-prompt` (used to inform the agent about `spiti edit` and pass `SPITI_SESSION_ID` / `SPITI_SESSION_TITLE`).
  - Spawning/managing idle Pi RPC subprocesses on demand (pooling active sessions with an idle timeout and transparently resuming from the same `--session` JSONL file on next prompt) keeps `kind2` RAM low while preserving full Pi session continuity across restarts.
- **Alternatives considered**:
  - Embedding `@earendil-works/pi-agent-core` directly (as `apps/household-telegram` did): rejected because `pi-agent-core` does not load Pablo's `kind2` Pi CLI extensions, skills, auth/model defaults, or JSONL session store out of the box.
  - Running one shared Pi process for all household sessions: rejected because Pablo explicitly requires each new conversation to map to a distinct, individually resumable Pi session.

---

## Decision 2 — Live Document Editing Interface (`spiti edit` CLI + `notes-kind2` Local RPC)

- **Decision**: Expose a local Unix domain socket control plane from the running `notes-kind2` peer daemon (e.g. `/run/spiti/<group>/peer.sock`, mode `0660`, shared service group) and ship a thin `spiti` CLI (`spiti edit`, `spiti read`, `spiti list`) in `apps/backend` that talks to `notes-kind2` over that socket. Model `spiti edit --json` directly on `opensidian edit --json` (versioned JSON request with per-file `base { sha256, text }`, `after { text }`, and structured per-file conflict responses without failing the whole batch), plus convenient single-file CLI flags for Pi's bash usage.
- **Rationale**:
  - `notes-kind2` already owns the single `CheckpointStore` + Loro/Iroh peer connection for the workspace (`apps/backend/src/main.rs`). Direct disk writes by Pi would bypass live presence/cursors, bypass `lock: true` checks, race with 2-second folder polling (`reconcile_files`), and lose session-level attribution.
  - Routing `spiti edit` through `notes-kind2` over a local Unix socket gives:
    1. **Hard safety enforcement at the peer boundary**: rejects `.household.json`, rejects paths outside the Markdown root, and parses YAML frontmatter to reject writes/deletes when `lock: true`.
    2. **Conflict-safe 3-way merging**: compares `base.sha256` against live Loro text; non-overlapping human edits merge cleanly, while overlapping conflicts preserve human work and return `status: "conflict"` with current text + `sha256`.
    3. **Live collaborator presence, cursor & incremental typing**: `notes-kind2` calls `Presence::edit(Some(room), "Agent · <session_title>", true, Some(start), Some(end))` (already supported by `crates/notes-peer/src/presence.rs` and rendered live in `apps/ios/Spiti/LiveCollaboration.swift`!), applies diff operations in paced bursts (line/sentence chunks so edits stream naturally without turning large research drafts into multi-minute crawls), advances `selection_start`/`selection_end` with each burst, pushes Loro updates immediately, and clears presence on completion or error.
    4. **Clean on-disk projection**: updates the projected Markdown file atomically immediately after commit so Pi's standard read/grep tools always see up-to-date files without triggering duplicate `reconcile_external` commits.
- **Alternatives considered**:
  - Having Pi edit raw Markdown files on disk and relying on `notes-kind2`'s 2-second `reconcile_files` poll: rejected because it cannot show live presence/cursors, cannot enforce `lock: true`, cannot attach per-session attribution, and risks overwriting concurrent phone edits.
  - Opening a second independent Loro/Iroh peer per `spiti edit` invocation: rejected because each CLI call would need cold Iroh handshake/relay discovery (adding seconds of latency) and pollute `.household.json` with ephemeral peers.

---

## Decision 3 — Agent & Session Attribution in `Changes` History

- **Decision**: Encode structured agent session metadata in Loro's native commit message (`meta.message`, already used for `RESTORE_COMMIT_MESSAGE = "restore"` in `crates/notes-peer/src/history.rs`) using a compact prefix `agent-session:<session_id>:<truncated_title>`, and extend `NoteChange` / `PeerNoteChange` (UniFFI) with optional `agent_session_id` and `agent_session_title` fields.
- **Rationale**:
  - Zero breaking changes to the Loro document schema or existing synced peers: older clients simply ignore the custom commit message and still show the enrolled `Agent` peer author from `.household.json`.
  - In `crates/notes-peer/src/history.rs`, extending the burst-coalescing check (`should_merge`) to require matching `agent_session_id` guarantees that edits from two different agent sessions within 30 seconds remain distinct entries in **Changes** rather than collapsing together.
  - `NoteChangesModel.swift` and `NoteChangesView.swift` can immediately display `"Agent · <session title>"` (with a subtle `sparkles` badge) while reusing the exact existing unified diff and one-tap **Restore This Version** flow.
- **Alternatives considered**:
  - Storing attribution inside Markdown frontmatter or HTML comments: rejected because it pollutes user-editable Markdown (violating Constitution Principle III) and breaks when multiple sessions edit the same note.
  - Minting a new Iroh `peer_id` in `.household.json` for every agent session: rejected because `.household.json` is the household membership roster and would bloat endlessly.

---

## Decision 4 — Device Authentication & Streaming Transport Between Spiti+ and `kind2`

- **Decision**: Expose an HTTPS API + Server-Sent Events (SSE) stream on `kind2` behind Caddy (`agent.f7z.io`), authenticating enrolled Spiti+ devices with Ed25519 request signatures produced by each device's existing Iroh `SecretKey` (via a small UniFFI export `sign_agent_auth` on `LocalNotes`) and verified live by `kind2` against the active group's `.household.json` `People.peers` map.
- **Rationale**:
  - `crates/notes-peer/src/group_mobile.rs` already holds each device's persistent `iroh::SecretKey` (Ed25519), and `.household.json` replicates every enrolled peer's public `EndpointId` and linked `person` UUID to `kind2`.
  - Per-request Ed25519 signature verification (`X-Spiti-Group`, `X-Spiti-Endpoint`, `X-Spiti-Timestamp`, `X-Spiti-Signature` over `method + path + timestamp + body_sha256`, 60-second replay window) requires **zero extra passwords, zero OAuth servers, and zero token-revocation lag**: the moment a device is unlinked/removed from `.household.json`, its requests are rejected immediately.
  - **SSE (`text/event-stream`) over HTTPS** with monotonic per-session event sequence numbers (`Last-Event-ID`) beats raw WebSockets here: native `URLSession.bytes(for:)` on iOS 17+ / Mac Catalyst works through cellular NATs, proxies, and Caddy HTTP/2 effortlessly, and mobile reconnects resume exact missed tokens/events from `Last-Event-ID` with zero custom framing or heartbeat state machine.
- **Alternatives considered**:
  - WebSockets: viable, but requires extra ping/pong keepalive, custom reconnect replay envelopes, and stateful connection management when SSE + HTTP POST gives identical real-time token streaming with native HTTP/2 multiplexing and built-in `Last-Event-ID` resume.
  - Shared group password or static API key: rejected because static keys cannot identify which household member owns which session and cannot be revoked per device on unlink.

---

## Decision 5 — Unified Telegram Bridge & Retirement of Isolated `tasks.md`

- **Decision**: Consolidate `apps/household-telegram` into `apps/household-agent` (single `kind2` service owning both the HTTPS App API and the `https://household-bot.f7z.io/telegram/webhook` listener), retaining local `whisper.cpp` + `ffmpeg` voice transcription, webhook secret validation, actor/group allowlists, quiet-group filtering, and `/pause`/`/resume`, while routing all accepted Telegram text and voice messages into real Pi sessions that write exclusively to Spiti+ docs via `spiti edit`. Retire `/var/lib/household-telegram/tasks.md` completely.
- **Rationale**:
  - Eliminates two competing services and guarantees Spiti+ Markdown documents are the single source of truth (Constitution Principle III & Pablo's Decision #4).
  - Mapping each authorized Telegram user ID to their household `person` UUID in `household-agent`'s config unifies ownership: a session started on Telegram (`DM`, `@mention`, `/new`, or Brain dump) immediately appears in that same member's Spiti+ **Agent** tab session list and can be continued seamlessly from either surface!
  - Preserves existing `whisper.cpp` Base model at `/opt/household-telegram/whisper` and cleans up temporary audio/transcript files immediately after transcription.
- **Alternatives considered**:
  - Running `household-telegram.service` and `household-agent.service` as two separate bots: rejected because Pablo explicitly wants one unified household agent with zero isolated Telegram task list.

---

## Decision 6 — Spiti+ App Navigation, UX Heuristics & Apple HIG Fit

- **Decision**:
  - **Compact iPhone (post-Spec 020)**: Spec 020 (`acf94d4`) expanded the compact iPhone bottom tab bar to `Home`, `Calendar`, `Todos`, `Contacts`, plus trailing detached `Tab(role: .search)` `Search` (5 items). Adding **Agent** (`sparkles` symbol) makes 6 items total, which exceeds the 5-tab compact iPhone bar limit (and iOS 26 Liquid Glass pill's 4-tab + detached Search budget). We will add `.agent` to `WorkspaceTab` and verify on compact iPhone simulator whether Liquid Glass renders 5 pill tabs + detached Search cleanly or collapses into a `More` tab; if it collapses into `More`, `Agent` should take a primary visible slot (`Home`, `Agent`, `Calendar`, `Todos`, plus detached `Search`, keeping `Contacts` reachable via overflow/Search/sidebar — to confirm visually during simulator review).
  - **iPad / Mac Catalyst Sidebar**: Add **Agent** directly under **Home** in `WorkspaceSidebarSelection` (`Home`, `Agent`, `Calendar`, `Todos`, `Contacts`, `Search`, with `⌘1`–`⌘6` in `SpitiCommands` and full Back/Forward sidebar history).
  - **UX & HIG Review Findings (applied proactively)**:
    - *Trunk Test & Orientation*: **Agent** tab root shows the member's sessions for the active household group (`NavigationStack` on iPhone; split detail or pushed chat on Mac/iPad) with active group awareness when switching groups (Spec 018).
    - *Visibility of System Status*: Live streaming text, compact inline activity rows (`Researching…`, `Editing kitchen.md` with tappable note links), explicit **Stop** control while running, and clear offline / paused / no-agent-configured states with direct recovery actions.
    - *Error Prevention & Freedom*: Backing out of an untouched new session creates no empty row; message send failures preserve composer draft text and offer retry; agent edits require no modal confirmation dialogs because Spiti+ **Changes** provides one-tap non-destructive undo (Nielsen Heuristic #3: undo beats confirmation dialogs).
    - *Accessibility*: Semantic text styles, semantic system colors (4.5:1+ WCAG AA in Light & Dark), 44×44pt minimum touch targets on Send/Stop/New Session/note chips, keyboard-aware bottom composer respecting safe areas, and VoiceOver status announcements.
- **Alternatives considered**:
  - Placing Agent inside a modal sheet or buried under Home: rejected because Pablo explicitly requested a top-level **Agent** tab with a session list, and HIG favors top-level tabs for primary destinations.

---

## Decision 7 — Multi-Group & `kind2` Production Readiness

- **Decision**: Configure `apps/household-agent` with a multi-group registry (`groups: [{ groupId, name, peerSocket, markdownDir, sessionsDir, telegramBindings }]`) and include the production `spiti.service` enrollment/migration step from `SPITI-RELEASE.md` in deployment and quickstart verification. In Spiti+, default the agent base URL to `https://agent.f7z.io` with an optional per-group endpoint setting in Group Settings (so test/staging groups or self-hosted groups work cleanly, and Mac local-folder-only mode gracefully shows "Agent unavailable for local folders").
- **Rationale**:
  - Spec 018 (`0c14faf`) shipped multi-household groups; scoping sessions, auth verification, and `spiti edit` sockets by `groupId` prevents any cross-group data leak.
  - Live `kind2` check on 2026-12-08 confirmed only `household-notes-staging.service` is currently running; designing `spiti.service` + `household-agent.service` to validate first on a disposable/staging group before enrolling the live production group satisfies Constitution Principle V cleanly.
