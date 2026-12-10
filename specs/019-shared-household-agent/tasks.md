---
description: "Dependency-ordered task list for Spec 019 — Shared Household Agent (Spiti+ Agent Tab, Telegram & Live Document Editing)"
---

# Tasks: Shared Household Agent (Spiti+ Agent Tab, Telegram & Live Document Editing)

**Input**: Design documents from `/specs/019-shared-household-agent/`  
**Prerequisites**: [plan.md](plan.md), [spec.md](spec.md), [research.md](research.md), [data-model.md](data-model.md), [quickstart.md](quickstart.md), and contracts ([spiti-edit-cli.md](contracts/spiti-edit-cli.md), [agent-streaming-api.md](contracts/agent-streaming-api.md), [telegram-bridge.md](contracts/telegram-bridge.md))

**Tests**: Verification and test tasks are included per Household Constitution Principle V and [quickstart.md](quickstart.md) (repeatable checks for intended outcomes, blocked actions, failures, retries, and iOS/macOS accessibility audits using disposable synthetic workspaces).

**Organization**: Tasks are grouped by user story (`US1`–`US4`) so each story can be implemented, tested, and verified independently.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies on incomplete tasks)
- **[Story]**: Maps to user stories from [spec.md](spec.md) (`US1`, `US2`, `US3`, `US4`)
- Exact repository file paths are included in every task description

---

## Phase 1: Setup (Shared Infrastructure)

**Purpose**: Initialize the unified `apps/household-agent` package, Rust backend dependencies, and `kind2` deployment templates.

- [X] T001 Create `apps/household-agent` Node 24 + TypeScript package (`package.json`, `tsconfig.json`, `src/`, `test/`, `deploy/`) per `specs/019-shared-household-agent/plan.md`
- [X] T002 [P] Add required Rust dependencies (SHA-256 hashing and 3-way line merge support) to `apps/backend/Cargo.toml` and verify `cargo check -p notes-peer -p notes-kind2`
- [X] T003 [P] Create Caddy reverse-proxy template for `agent.f7z.io` (HTTPS + SSE unbuffered proxy) in `apps/backend/deploy/agent.f7z.io.caddy`
- [X] T004 [P] Create systemd unit templates for `apps/household-agent/deploy/household-agent.service` and update `apps/backend/deploy/spiti.service` with `--control-socket /run/spiti/peer.sock`

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: Core peer identity signing, Loro session attribution, `notes-kind2` Unix control socket, operational SQLite store, Ed25519 request verification, and 1-to-1 Pi RPC session pool required by all user stories.

**⚠️ CRITICAL**: Complete Phase 2 before starting any user story phase.

- [X] T005 Expose enrolled device identity and Ed25519 signing helper (`LocalNotes.endpoint_id`, `LocalNotes.sign_agent_auth` per `specs/019-shared-household-agent/data-model.md`) in `crates/notes-peer/src/group_mobile.rs` and `crates/notes-peer/src/ffi.rs`
- [X] T006 [P] Extend Loro history parsing and burst coalescing in `crates/notes-peer/src/history.rs` and UniFFI `PeerNoteChange` in `crates/notes-peer/src/ffi.rs` to parse `agent-session:<session_uuid>:<sanitized_title>` into `NoteChange.agent_session_id`, `NoteChange.agent_session_title`, `PeerNoteChange.agent_session_id`, and `PeerNoteChange.agent_session_title` (per `specs/019-shared-household-agent/data-model.md`)
- [X] T007 [P] Add Rust unit tests for Ed25519 signing and `agent-session:` history attribution + distinct-session bucket separation in `crates/notes-peer/tests/history.rs` and `crates/notes-peer/tests/groups.rs`
- [X] T008 Rebuild the `NotesPeer` UniFFI bindings and Apple XCFramework via `apps/ios/scripts/build-notes-peer.sh` so `apps/ios` sees `endpoint_id`, `sign_agent_auth`, and `PeerNoteChange` agent session fields
- [X] T009 Implement the `notes-kind2` local Unix domain socket server (`health`, `verify_peer`, `list`, `read` operations per `specs/019-shared-household-agent/contracts/spiti-edit-cli.md`, mode `0660`) in `apps/backend/src/control_socket.rs` and wire `--control-socket` into `apps/backend/src/main.rs`
- [X] T010 [P] Implement strict multi-group configuration loader and path/permission validator (`groups.group_id`, `groups.peer_socket`, `groups.markdown_dir`, `groups.sessions_dir` per `specs/019-shared-household-agent/data-model.md`) in `apps/household-agent/src/config.ts`
- [X] T011 [P] Implement SQLite operational store and schema initialization (`sessions.id`, `sessions.group_id`, `sessions.owner_member_id`, `sessions.title`, `sessions.pi_session_path`, `sessions.status`, `sessions.last_turn_id`, `sessions.last_event_seq`, `sessions.created_at_ms`, `sessions.updated_at_ms`; `turns.id`, `turns.session_id`, `turns.client_message_id`, `turns.source`, `turns.status`, `turns.error_code`, `turns.edited_paths_json`, `turns.started_at_ms`, `turns.finished_at_ms`; `session_events.session_id`, `session_events.seq`, `session_events.turn_id`, `session_events.event_type`, `session_events.payload_json`, `session_events.created_at_ms`; `telegram_routes.chat_id`, `telegram_routes.message_id`, `telegram_routes.session_id`, `telegram_routes.group_id`, `telegram_routes.created_at_ms`; `telegram_dedupe.update_key`, `telegram_dedupe.disposition`, `telegram_dedupe.session_id`, `telegram_dedupe.at_ms`; `service_state.group_id`, `service_state.paused`, `service_state.updated_by`, `service_state.updated_at_ms` per `specs/019-shared-household-agent/data-model.md`) in `apps/household-agent/src/store.ts`
- [X] T012 [P] Implement Unix domain socket peer client (`verify_peer`, `health`) in `apps/household-agent/src/peer-client.ts` and privacy-safe Ed25519 signed-header verifier (60-second window, canonical string, live `.household.json` check per `specs/019-shared-household-agent/contracts/agent-streaming-api.md`) in `apps/household-agent/src/auth.ts`
- [X] T013 Implement 1-to-1 `pi --mode rpc` subprocess pool with strict LF-only JSONL framing, `--session`/`--session-dir` persistence, idle shutdown/transparent resume, `prompt`/`abort` commands, and structured event forwarding in `apps/household-agent/src/pi-manager.ts`
- [X] T014 [P] Write foundational Node tests for Ed25519 request authentication/revocation and strict-LF Pi RPC subprocess management in `apps/household-agent/test/auth.test.ts` and `apps/household-agent/test/pi-manager.test.ts`

**Checkpoint**: Foundation ready — `notes-peer`, `notes-kind2` control socket, `household-agent` store/auth/Pi RPC pool, and updated `NotesPeer` bindings all pass tests. User story implementation can proceed.

---

## Phase 3: User Story 1 - Multi-Session Streaming Agent Tab in Spiti+ (Priority: P1) 🎯 MVP

**Goal**: Any enrolled household member can open the top-level **Agent** tab in Spiti+ (iPhone, iPad, Mac), browse their sessions for the active household group, start a new session or resume any past session, watch live streamed replies and tappable note-activity links, stop an in-flight turn, and gracefully handle offline states.

**Independent Test**: Start `apps/household-agent` against a disposable workspace, open Spiti+ on compact iPhone simulator and Mac/iPad sidebar, open **Agent**, create two separate sessions, stream live replies and note links, stop a running turn, switch between sessions with full history preserved, and verify clean offline readability.

### Server Streaming API for User Story 1

- [X] T015 [US1] Implement HTTPS REST endpoints (`/healthz`, `/v1/groups/:groupId/status`, session list/create/get/patch/delete, idempotent `/messages`, `/stop`) and SSE `/stream` with `Last-Event-ID` catch-up and 15s keepalives (per `specs/019-shared-household-agent/contracts/agent-streaming-api.md`, enforcing `sessions.*`, `turns.*`, and `session_events.*` state transitions from `specs/019-shared-household-agent/data-model.md`) in `apps/household-agent/src/api.ts`
- [X] T016 [US1] Wire server lifecycle CLI (`run`, `status`) and privacy-safe structured logging (omitting prompts, replies, note contents, and signatures per FR-015) in `apps/household-agent/src/main.ts`
- [X] T017 [P] [US1] Add REST + SSE streaming, `Last-Event-ID` reconnect replay, idempotent `client_message_id` retry, `/stop` abort, and diagnostic log privacy tests in `apps/household-agent/test/api-stream.test.ts`

### Spiti+ iOS & macOS App for User Story 1

- [X] T018 [P] [US1] Create Swift client models (`AgentSessionSummary.id`, `AgentSessionSummary.groupID`, `AgentSessionSummary.title`, `AgentSessionSummary.status`, `AgentSessionSummary.lastMessagePreview`, `AgentSessionSummary.sourceChannels`, `AgentSessionSummary.updatedAt`, `AgentSessionSummary.createdAt`; `AgentTranscriptItem.id`, `AgentTranscriptItem.turnID`, `AgentTranscriptItem.role`, `AgentTranscriptItem.text`, `AgentTranscriptItem.activities`, `AgentTranscriptItem.editedPaths`, `AgentTranscriptItem.status`, `AgentTranscriptItem.timestamp`; `AgentActivityItem.id`, `AgentActivityItem.kind`, `AgentActivityItem.label`, `AgentActivityItem.notePath`, `AgentActivityItem.state` per `specs/019-shared-household-agent/data-model.md`) in `apps/ios/Spiti/AgentModels.swift`
- [X] T019 [US1] Implement Ed25519-signed HTTPS client and `URLSession.bytes(for:)` SSE stream consumer with `Last-Event-ID` reconnect and cancellation in `apps/ios/Spiti/AgentClient.swift`
- [X] T020 [US1] Implement per-group `@MainActor` `AgentStore` managing session list loading, lazy new-session creation (preventing empty untitled rows on back-out), live streaming state, stop/retry, and offline local cache (`agent-cache.json` per `specs/019-shared-household-agent/data-model.md`) in `apps/ios/Spiti/AgentStore.swift`
- [X] T021 [P] [US1] Build native `.insetGrouped` multi-session list screen (`AgentSessionsView` with title, running/idle status badge, timestamp, pull-to-refresh, swipe Rename/Delete, `[+]` New Session, and clear empty/offline/unconfigured states) in `apps/ios/Spiti/AgentSessionsView.swift`
- [X] T022 [P] [US1] Build native streaming conversation screen (`AgentChatView` with Markdown rendering, live streaming assistant text, compact inline activity rows, tappable note-link chips navigating into Spiti+ notes, keyboard-safe composer bar, Send/Stop toggle, draft preservation on send error, and VoiceOver announcements) in `apps/ios/Spiti/AgentChatView.swift`
- [X] T023 [US1] Integrate **Agent** into top-level navigation across compact iPhone (`WorkspaceTab.agent` in `apps/ios/Spiti/WorkspaceViews.swift`), iPad/Mac sidebar (`WorkspaceSidebarSelection.agent` in `apps/ios/Spiti/WorkspaceSplitView.swift` and `apps/ios/Spiti/WorkspaceSidebarOutlineView.swift`), Go menu shortcuts (`⌘1`–`⌘6` in `apps/ios/Spiti/SpitiCommands.swift`), and app lifecycle wiring in `apps/ios/Spiti/SpitiApp.swift`
- [X] T024 [US1] Register all new Swift source and test files in `apps/ios/project.yml` and regenerate `apps/ios/Spiti.xcodeproj` via `xcodegen generate --spec apps/ios/project.yml`
- [X] T025 [P] [US1] Add Swift unit tests for Ed25519 canonical signing, SSE parsing + `Last-Event-ID` resume, draft preservation, and offline cache fallback in `apps/ios/SpitiTests/AgentClientTests.swift`
- [X] T026 [US1] Add synthetic `agent-showcase` UIReview scenario in `apps/ios/Spiti/SpitiApp.swift` and simulator UI + accessibility tests (`Light/Standard` and `Dark/Accessibility-XXXL`, verifying compact iPhone tab bar fit and Mac/iPad sidebar) in `apps/ios/SpitiUIReviewTests/AgentWorkflowTests.swift`

**Checkpoint**: User Story 1 (MVP) is independently functional and verifiable across `apps/household-agent` and `apps/ios`.

---

## Phase 4: User Story 2 - Live Collaborative Document Editing via `spiti edit` (Priority: P1)

**Goal**: Agent sessions edit unlocked Spiti+ documents through a safe-merge `spiti edit` CLI backed by `notes-kind2`, enforcing `lock: true` and `.household.json` protection, broadcasting live collaborator presence, moving cursor, and incremental typing updates into open notes, and recording agent + session attribution in Spiti+'s **Changes** history with one-tap restore.

**Independent Test**: Open an unlocked note in Spiti+, run `spiti edit --json` from an agent session, observe live collaborator presence (`Agent · <session>`), moving cursor, and incremental text edits arrive in real time, verify `Changes` displays agent + session attribution with working one-tap restore, and confirm `lock: true` notes, `.household.json`, and overlapping concurrent edits are safely protected.

- [X] T027 [US2] Implement `live_edit` engine (per-path serialization lock, YAML frontmatter `lock: true` check, `.household.json`/workspace-root path guard, 3-way line merge returning `applied`/`merged`/`conflict`, paced incremental Loro text bursts with `agent-session:<session_uuid>:<sanitized_title>` commit messages, and RAII-guarded live `Presence::edit` setting `PeerPresence.name`, `PeerPresence.editing`, `PeerPresence.selection_start`, `PeerPresence.selection_end` per `specs/019-shared-household-agent/data-model.md` and `specs/019-shared-household-agent/contracts/spiti-edit-cli.md`) in `apps/backend/src/live_edit.rs`
- [X] T028 [US2] Wire the `edit` RPC handler into `apps/backend/src/control_socket.rs` and add atomic on-disk Markdown projection update (recording expected Blake3 hash so `reconcile_files` avoids duplicate commits) in `apps/backend/src/workspace_peer.rs`
- [X] T029 [US2] Extend the existing `spiti` CLI binary (`spiti group create|invite|serve`) in `apps/backend/src/bin/spiti.rs` with `spiti list`, `spiti read <path> --json`, `spiti edit --json` (stdin versioned batch contract), and shorthand flags (`--replace-file`, `--append`, `--create`), reading `SPITI_PEER_SOCKET`, `SPITI_SESSION_ID`, and `SPITI_SESSION_TITLE` per `specs/019-shared-household-agent/contracts/spiti-edit-cli.md`
- [X] T030 [US2] Inject `SPITI_PEER_SOCKET`, `SPITI_SESSION_ID`, `SPITI_SESSION_TITLE`, and `--append-system-prompt` guidance instructing Pi sessions to use `spiti edit` for document modifications (and emit `note_link` SSE events for edited paths) in `apps/household-agent/src/pi-manager.ts`
- [X] T031 [P] [US2] Update `NoteChangeEntry` (`NoteChangeEntry.agentSessionID`, `NoteChangeEntry.agentSessionTitle` per `specs/019-shared-household-agent/data-model.md`) in `apps/ios/Spiti/NoteChangesModel.swift` and render `"Agent · <session>"` with a distinct `sparkles` badge in `apps/ios/Spiti/NoteChangesView.swift`
- [X] T032 [P] [US2] Polish collaborator presence badge/caret styling for `"Agent · ..."` presence entries in `apps/ios/Spiti/LiveCollaboration.swift`
- [X] T033 [P] [US2] Add Rust integration tests for `spiti edit` (clean apply, non-overlapping 3-way merge, overlapping conflict preserving human work, `lock: true` refusal, `.household.json` & path-traversal refusal, live presence emission/clear, and session-attributed `Changes` restore) in `apps/backend/tests/live_edit.rs`
- [X] T034 [P] [US2] Extend Swift unit tests in `apps/ios/SpitiTests/NoteChangesTests.swift` to verify agent + session attribution formatting and non-coalesced distinct-session history rows

**Checkpoint**: User Story 2 is independently verifiable end-to-end across `spiti` CLI, `notes-kind2`, live Spiti+ presence/cursor rendering, and `Changes` attribution/undo.

---

## Phase 5: User Story 3 - Unified Telegram Access into Spiti+ Documents (Priority: P1)

**Goal**: Authorized household members reach real Pi sessions via Telegram text and voice notes (transcribed locally on `kind2`), continuing sessions by replying or starting new ones via fresh invocations/`/new`, writing all tasks and research directly to Spiti+ docs via `spiti edit` (zero writes to any isolated `tasks.md`), keeping ordinary group chat silent, and surfacing Telegram sessions in the member's Spiti+ **Agent** tab.

**Independent Test**: Exercise authenticated synthetic Telegram webhooks (DM text, group `@mention`, reply-to-session continuation, `/new`, Brain dump text, voice note STT, ordinary group chat, unauthorized user, and duplicate delivery) and verify direct Spiti+ document updates, cross-surface visibility in the App session list, temp audio cleanup, and zero isolated `tasks.md` writes.

- [X] T035 [P] [US3] Port local `ffmpeg` + `whisper.cpp` voice transcription with max-duration checks and guaranteed `finally`-block temporary file cleanup (migrated from `apps/household-telegram/src/transcribe.ts`) into `apps/household-agent/src/transcribe.ts`
- [X] T036 [US3] Implement unified Telegram webhook handler (`POST /telegram/webhook`, constant-time `X-Telegram-Bot-Api-Secret-Token` auth, pre-download sender/chat allowlist, quiet ordinary group chat guard, DM/mention/reply-to-session/`/new`/`/stop`/Brain-dump routing, `telegram_routes.*` & `telegram_dedupe.*` persistence per `specs/019-shared-household-agent/data-model.md` and `specs/019-shared-household-agent/contracts/telegram-bridge.md`, zero writes to legacy `tasks.md`) in `apps/household-agent/src/telegram.ts`
- [X] T037 [US3] Wire Telegram webhook route into the `apps/household-agent` HTTP server in `apps/household-agent/src/api.ts` and `apps/household-agent/src/main.ts` so Telegram-created sessions carry `source_channels: ["telegram"]` and immediately appear in the owning member's Spiti+ `GET /v1/groups/:groupId/sessions`
- [X] T038 [US3] Format Telegram replies to include concise outcome summaries and affected Spiti+ document paths (never writing to `/var/lib/household-telegram/tasks.md`) in `apps/household-agent/src/telegram.ts`
- [X] T039 [P] [US3] Add comprehensive Telegram bridge contract & integration tests (DM, `@mention`, reply continuation, `/new`, `/stop`, Brain dump, voice note STT + temp-file cleanup, ordinary group silence, unauthorized drop, duplicate webhook idempotency, cross-surface App session visibility, and assertion of zero isolated `tasks.md` writes) in `apps/household-agent/test/telegram-bridge.test.ts`
- [X] T040 [US3] Add migration/deprecation notice in `apps/household-telegram/README.md` (or service runbook) documenting retirement of `household-telegram.service` and read-only archival of `/var/lib/household-telegram/tasks.md` upon cutover to `household-agent.service`

**Checkpoint**: User Story 3 is independently verified; Telegram and Spiti+ share one Pi session registry and one Spiti+ Markdown source of truth.

---

## Phase 6: User Story 4 - Household Access Control, Pause Control & Multi-Group Isolation (Priority: P2)

**Goal**: Enforce strict multi-household group isolation (Spec 018), immediate access revocation when a device is unlinked from `.household.json`, operator pause/resume halting both Telegram and App turns cleanly, and graceful unavailable states when a group has no connected agent host (including Mac local-folder-only mode).

**Independent Test**: Switch between two household groups in Spiti+ and confirm strict session isolation; unlink/revoke a device and confirm immediate `403` denial; pause via `/pause` or CLI and confirm both App and Telegram turns refuse cleanly until `/resume`; open a local-folder-only Mac workspace and confirm clean non-blocking unavailability.

- [X] T041 [US4] Implement per-group pause/resume enforcement (`service_state.group_id`, `service_state.paused`, `service_state.updated_by`, `service_state.updated_at_ms` per `specs/019-shared-household-agent/data-model.md`) across HTTP `/messages` (`423 agent_paused`), Telegram operator commands (`/pause`, `/resume`, `/status`), and server CLI (`pause`, `resume`) in `apps/household-agent/src/api.ts`, `apps/household-agent/src/telegram.ts`, and `apps/household-agent/src/main.ts`
- [X] T042 [US4] Enforce strict per-group scoping when switching household groups in `apps/ios/Spiti/AgentStore.swift` and `apps/ios/Spiti/SpitiApp.swift` (clearing/swapping active SSE streams, loading the newly active group's cached sessions, and handling Mac local-folder-only mode cleanly)
- [X] T043 [P] [US4] Add optional per-group Agent endpoint display/override and paused/connected status inside Group Settings in `apps/ios/Spiti/SettingsView.swift`
- [X] T044 [P] [US4] Add automated tests covering cross-group session isolation (`404`), immediate post-unlink revocation (`403`), pause/resume blocking across both App and Telegram, and backgrounded/reconnected long-running turn catch-up in `apps/household-agent/test/api-stream.test.ts` and `apps/household-agent/test/telegram-bridge.test.ts`
- [X] T045 [P] [US4] Add Swift unit tests verifying multi-group `AgentStore` switching, local-folder-only unavailability state, and `423 agent_paused` UI state handling in `apps/ios/SpitiTests/AgentClientTests.swift`

**Checkpoint**: All 4 user stories are independently functional, isolated across groups, revocable, pausable, and verified.

---

## Phase 7: Polish & Cross-Cutting Concerns

**Purpose**: Documentation, full cross-platform test & visual accessibility review, disposable end-to-end live collaboration drill, and `kind2` rollout readiness.

- [X] T046 [P] Update `apps/ios/DESIGN.md` to document the **Agent** tab/sidebar pattern, live agent collaborator presence, and session-attributed **Changes** rows
- [X] T047 Run full Rust, Node/TypeScript, and Swift automated verification suites (`cargo test -p notes-peer -p notes-kind2`, `npm run typecheck && npm test` in `apps/household-agent`, and `xcodebuildmcp simulator test --scheme SpitiUIReview`)
- [X] T048 Capture and visually inspect real simulator screenshots on compact iPhone (Light/Standard and Dark/Accessibility-XXXL, confirming 5-tab vs. 6-tab Liquid Glass fit per `specs/019-shared-household-agent/research.md`) and iPad/Mac Catalyst sidebar, resolving any layout, contrast, touch-target, or VoiceOver audit issues
- [ ] T049 Execute the disposable end-to-end live collaboration drill in `specs/019-shared-household-agent/quickstart.md` (live `notes-kind2` + `household-agent` + Spiti+ app: live cursor/typing edits, `Changes` session attribution + one-tap restore, locked-note rejection, and synthetic Telegram voice note landing in Spiti+)
- [ ] T050 Prepare `kind2` production deployment & cutover execution (enroll production `spiti.service` per `SPITI-RELEASE.md`, install `/usr/local/bin/spiti`, deploy `household-agent.service` + Caddy `agent.f7z.io` + updated `household-bot.f7z.io`, stop/disable legacy `household-telegram.service`, and archive `/var/lib/household-telegram/tasks.md` read-only)

---

## Dependencies & Execution Order

### Phase Dependencies

- **Phase 1 (Setup)**: No dependencies — can start immediately.
- **Phase 2 (Foundational)**: Depends on Phase 1 — **BLOCKS** all user story phases (`US1`–`US4`).
- **Phase 3 (`US1` — Spiti+ Streaming Agent Tab)**: Depends on Phase 2. Independently testable MVP!
- **Phase 4 (`US2` — Live `spiti edit` & Attribution)**: Depends on Phase 2. Can run in parallel with `US1` (integrates `note_link` + `Changes` UI smoothly once both land).
- **Phase 5 (`US3` — Unified Telegram Bridge)**: Depends on Phase 2 (and uses `spiti edit` from `US2` for real document writes during end-to-end verification).
- **Phase 6 (`US4` — Access Control, Pause & Multi-Group Isolation)**: Depends on `US1` and `US3` for cross-surface pause/group integration.
- **Phase 7 (Polish & Rollout)**: Depends on all desired user stories being complete.

### Parallel Opportunities

- **Phase 1**: `T002`, `T003`, `T004` run in parallel alongside `T001`.
- **Phase 2**: Rust (`T005`, `T006`, `T007`) and Node/TS (`T010`, `T011`, `T012`) run in parallel; `T008` (XCFramework rebuild) follows `T005`+`T006`, `T009` follows `T005`+`T006`, and `T013`+`T014` follow `T010`–`T012`.
- **Phase 3 (`US1`)**: Server (`T015`–`T017`) and Swift client models/views (`T018`, `T021`, `T022`) can run in parallel once contracts are fixed; `T019`–`T020` and `T023`–`T026` wire and verify the iOS/macOS app.
- **Phase 4 (`US2`)**: Rust `live_edit` + `spiti` CLI (`T027`–`T029`, `T033`) and Swift `Changes`/`LiveCollaboration` UI (`T031`, `T032`, `T034`) run in parallel.
- **Phase 5 (`US3`)**: `T035` (`transcribe.ts`) runs in parallel with `T036` (`telegram.ts`) before integration in `T037`–`T039`.
- **Phase 6 (`US4`)**: `T043` (`SettingsView.swift`) and test tasks (`T044`, `T045`) run in parallel after `T041`–`T042`.

### Parallel Example: User Story 2

```bash
# Run Rust live-edit engine and Swift Changes/Presence UI in parallel:
Task T027: "Implement live_edit engine in apps/backend/src/live_edit.rs"
Task T031: "Update NoteChangesModel.swift and NoteChangesView.swift for Agent · <session> display"
Task T032: "Polish LiveCollaboration.swift agent collaborator presence badge/caret styling"
```

---

## Implementation Strategy

### MVP First (User Story 1 + User Story 2)
1. Complete **Phase 1 (Setup)** + **Phase 2 (Foundational)**.
2. Deliver **Phase 3 (`US1`)** — multi-session streaming **Agent** tab in Spiti+ talking to real `pi --mode rpc` sessions on `kind2`.
3. Deliver **Phase 4 (`US2`)** — `spiti edit` CLI with live presence, moving cursor, incremental typing, `lock: true` protection, and session-attributed `Changes` undo.
4. **Validate checkpoint**: Verify end-to-end research + live collaborative editing on a disposable workspace.

### Full Unified Delivery
5. Deliver **Phase 5 (`US3`)** — unify Telegram text + voice onto `apps/household-agent` writing directly to Spiti+ docs and retiring isolated `tasks.md`.
6. Deliver **Phase 6 (`US4`)** — multi-group isolation, immediate unlink revocation, and operator pause/resume.
7. Execute **Phase 7 (Polish & `kind2` cutover)** — full accessibility/visual review, disposable live drill, and production `kind2` rollout.
