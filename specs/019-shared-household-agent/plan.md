# Implementation Plan: Shared Household Agent (Spiti+ Agent Tab, Telegram & Live Document Editing)

**Branch**: `019-shared-household-agent` (developed on `master` per repo convention) | **Date**: 2026-12-09 | **Spec**: [spec.md](spec.md)

**Input**: Feature specification from `specs/019-shared-household-agent/spec.md` and Phase 0 research from `specs/019-shared-household-agent/research.md`.

## Summary

Deliver a unified household agent running real, operator-configured **Pi sessions** (`pi --mode rpc`) on `kind2` with unrestricted read access to the synced Spiti+ workspace, reachable from both a new multi-session **Agent** tab in Spiti+ (iPhone, iPad, Mac Catalyst) and a unified **Telegram** bridge (retiring the legacy isolated `tasks.md` file completely). Document edits run through a new **`spiti edit` CLI** talking over a local Unix socket to the live `notes-kind2` peer, enforcing `lock: true` and `.household.json` write protection, performing `opensidian edit`-style 3-way conflict-safe merges, streaming live collaborator presence + moving cursor + incremental text edits into open Spiti+ notes, and recording agent + session attribution in Spiti+'s **Changes** history with one-tap undo.

## Technical Context

**Language/Version**: Rust (workspace toolchain in `rust-toolchain.toml`, `notes-peer` + `notes-kind2` + `spiti` CLI), Node.js 24.x + TypeScript 5.9 (`apps/household-agent`), Swift 5.9+ / SwiftUI (`apps/ios`, iOS 17+ & Mac Catalyst).  
**Primary Dependencies**:
- Rust: `loro`, `loro-protocol`, `iroh`, `uniffi`, `tokio`, `serde`/`serde_json`, `sha2`/`blake3`, `diffy` (or line-level 3-way merge helper)
- Server (`apps/household-agent`): Node 24 built-in `node:http`, `node:sqlite`, `node:crypto` (Ed25519 verify), `node:net` (Unix socket client), `@earendil-works/pi-coding-agent` (`pi --mode rpc` subprocess manager), `ffmpeg` + `whisper.cpp` (existing local voice STT on `kind2`)
- Apple App (`apps/ios`): SwiftUI, `Foundation.URLSession` (HTTPS + SSE streaming via `URLSession.bytes(for:)`), existing `NotesPeer` UniFFI XCFramework

**Storage**:
- Authoritative household notes & history: Loro CRDT checkpoints + projected plain Markdown files managed by `notes-kind2` (`/var/lib/spiti/peer` & `/var/lib/spiti/markdown`)
- Authoritative agent conversation transcripts: Pi native JSONL session files (`/var/lib/household-agent/sessions/<group_id>/`)
- Server operational metadata (ownership, Telegram routes, dedupe, pause state, SSE replay buffer): SQLite (`/var/lib/household-agent/agent.sqlite`)
- Spiti+ offline readable session cache: per-group JSON cache in App Support (`agent-cache.json`)

**Testing**: `cargo test -p notes-peer -p notes-kind2`, `node --test` + `tsc --noEmit` in `apps/household-agent`, `xcodebuildmcp simulator test --scheme SpitiUIReview` (unit tests + UI review screenshots & accessibility audits in Light/Standard and Dark/Accessibility-XXXL).  
**Target Platform**: Debian 12 x86_64 (`kind2` server via systemd + Caddy), iOS 17+ (iPhone/iPad), Mac Catalyst (macOS).  
**Project Type**: Multi-component workspace (Rust core library + peer daemon + CLI, Node/TS streaming & Telegram daemon, native SwiftUI iOS/macOS app).  
**Performance Goals**:
- First streamed SSE token rendered in Spiti+ within `<2s` of Pi model output start
- Live presence, cursor movement, and incremental edit visibility on open Spiti+ notes within `<2s` (paced bursts capped at `<=1.5s` total per edited file)
- Zero UI jank or main-thread blocking during streaming or live peer sync

**Constraints**:
- Offline-first Spiti+ note/calendar/todo/contact editing MUST remain 100% unaffected when `kind2` or internet is unreachable
- Hard enforcement of `lock: true` frontmatter and `.household.json` write prohibition at the `notes-kind2` boundary
- Zero extra user passwords: authenticate Spiti+ devices with existing enrolled Iroh Ed25519 keys verified live against `.household.json`
- Diagnostic logs MUST omit prompt bodies, assistant replies, note contents, voice audio, and credentials by default
- Strict multi-household group isolation (Spec 018)

**Scale/Scope**: Private household (2–10 enrolled members/devices, 1–5 household groups, dozens to hundreds of Pi sessions, hundreds to low thousands of Markdown notes).

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-checked after Phase 1 design.*

| Principle | Pre-Research Status | Post-Design Verification |
| --- | --- | --- |
| **I. Household Control** | PASS | Enrolled device Ed25519 signature verified live against `.household.json`; Telegram actor/chat allowlist keeps ordinary group chat silent; operator `/pause`/`/resume` halts both Telegram and App turns; in-app **Stop** aborts active Pi turns cleanly. |
| **II. Privacy by Default** | PASS | Pablo explicitly authorized operator-configured Pi sessions on `kind2` with unrestricted workspace read access (2026-12-09). Server/app diagnostic logs omit message bodies, note contents, voice audio, and secrets by default; temporary voice audio/transcripts are deleted in `finally` blocks. |
| **III. Clear App Ownership** | PASS | Retires legacy isolated `/var/lib/household-telegram/tasks.md`; Spiti+ Markdown documents are the sole source of truth. Session attribution lives in Loro commit metadata rather than polluting Markdown text. |
| **IV. Reliable and Reversible Changes** | PASS | All agent writes go through `spiti edit` → `notes-kind2` peer boundary: validates safe paths, hard-blocks `lock: true` and `.household.json`, performs 3-way conflict-safe merges preserving concurrent human edits, deduplicates retries, and stamps `agent-session:<id>:<title>` into Loro history for one-tap **Restore This Version** in `Changes`. |
| **V. Verification on Real Workflows** | PASS | Repeatable unit, integration, synthetic Telegram webhook + voice, live Unix-socket `spiti edit` collaboration, and iOS/macOS `SpitiUIReview` simulator checks using disposable workspaces and identities before enabling production household access (see [quickstart.md](quickstart.md)). |

**Gate Result**: **PASS** — zero unjustified violations.

## Project Structure

### Documentation (this feature)

```text
specs/019-shared-household-agent/
├── spec.md                              # Feature specification
├── plan.md                              # This file ($speckit-plan output)
├── research.md                          # Phase 0 technical research & decisions
├── data-model.md                        # Phase 1 entities, schemas & state transitions
├── quickstart.md                        # Phase 1 verification & kind2 cutover guide
├── checklists/
│   └── requirements.md                  # Spec quality checklist
└── contracts/
    ├── spiti-edit-cli.md                # spiti CLI & notes-kind2 Unix socket contract
    ├── agent-streaming-api.md           # HTTPS + SSE streaming API & Ed25519 auth contract
    └── telegram-bridge.md               # Unified Telegram webhook & multi-session contract
```

### Source Code (repository root)

```text
crates/notes-peer/
└── src/
    ├── ffi.rs                           # Add endpoint_id(), sign_agent_auth(), PeerNoteChange agent_session fields
    ├── group_mobile.rs                  # Expose SecretKey Ed25519 signing helper for enrolled peer auth
    ├── history.rs                       # Parse agent-session:<id>:<title> commit messages; separate session buckets
    ├── presence.rs                      # Reuse live Presence::edit for Agent + session cursor/selection broadcast
    └── tests/                           # History session-attribution & Ed25519 signing tests

apps/backend/
├── Cargo.toml                           # Reuse existing `spiti` CLI binary target alongside `notes-kind2`
├── deploy/
│   ├── spiti.service                    # Update ExecStart with --control-socket /run/spiti/peer.sock
│   └── agent.f7z.io.caddy               # Caddy TLS reverse proxy for household-agent streaming API
├── src/
│   ├── main.rs                          # Add --control-socket listener to `notes-kind2 serve`
│   ├── control_socket.rs                # Unix socket RPC server (list, read, edit, verify_peer, health)
│   ├── live_edit.rs                     # Frontmatter lock check, 3-way merge, paced live cursor + Loro edits
│   ├── workspace_peer.rs                # Atomic disk projection update avoiding duplicate reconcile commits
│   └── bin/
│       └── spiti.rs                     # Extend existing `spiti` CLI (`group create|invite|serve`) with `list|read|edit`
└── tests/
    └── live_edit.rs                     # Integration tests: lock block, conflict merge, presence, attribution

apps/household-agent/                    # New unified Node 24 + TS service (supersedes apps/household-telegram)
├── package.json
├── tsconfig.json
├── deploy/
│   └── household-agent.service          # systemd unit on kind2 (replaces household-telegram.service)
├── src/
│   ├── main.ts                          # CLI entrypoint (`run`, `status`, `pause`, `resume`)
│   ├── config.ts                        # Multi-group config loader + strict path/permission checks
│   ├── store.ts                         # SQLite operational store (sessions, turns, events, telegram_routes, pause)
│   ├── auth.ts                          # Ed25519 signed-header verifier + notes-kind2 `verify_peer` client
│   ├── peer-client.ts                   # Unix socket client to `notes-kind2`
│   ├── pi-manager.ts                    # 1-to-1 `pi --mode rpc` subprocess pool (strict LF JSONL framing)
│   ├── api.ts                           # HTTPS REST + SSE `/stream` server with `Last-Event-ID` replay
│   ├── telegram.ts                      # Unified Telegram webhook, multi-session routing & voice STT reuse
│   └── transcribe.ts                    # Local ffmpeg + whisper.cpp voice transcription with temp cleanup
└── test/
    ├── auth.test.ts
    ├── pi-manager.test.ts
    ├── api-stream.test.ts
    └── telegram-bridge.test.ts

apps/ios/
├── project.yml                          # Register new Agent Swift sources (regenerate Spiti.xcodeproj via xcodegen)
├── DESIGN.md                            # Document Agent tab, live agent presence & Changes session attribution
├── Spiti/
│   ├── AgentModels.swift                # AgentSessionSummary, AgentTranscriptItem, AgentActivityItem
│   ├── AgentClient.swift                # Ed25519 signed HTTPS client + URLSession.bytes SSE stream & reconnect
│   ├── AgentStore.swift                 # Per-group observable store, offline cache, stop/retry, group switching
│   ├── AgentSessionsView.swift          # Native `.insetGrouped` session list, New Session, swipe actions, empty/offline states
│   ├── AgentChatView.swift              # Streaming conversation view, tappable note-activity chips, keyboard composer & Stop
│   ├── WorkspaceViews.swift             # Add `Agent` compact bottom tab (`sparkles`) & note navigation bridge
│   ├── WorkspaceSplitView.swift         # Add `.agent` sidebar destination & Back/Forward history integration
│   ├── WorkspaceSidebarOutlineView.swift# Render `Agent` sidebar row directly under `Home`
│   ├── SpitiCommands.swift              # Update Go menu shortcuts (`⌘1` Home, `⌘2` Agent, `⌘3`–`⌘6` Calendar/Todos/Contacts/Search)
│   ├── NoteChangesModel.swift           # Map `agentSessionID` / `agentSessionTitle` from `PeerNoteChange`
│   ├── NoteChangesView.swift            # Render `"Agent · <session>"` with `sparkles` badge in Changes list & detail
│   ├── LiveCollaboration.swift          # Polish agent collaborator badge/caret styling for `"Agent · ..."` presence
│   ├── SettingsView.swift               # Optional per-group Agent endpoint display/override inside Group settings
│   └── SpitiApp.swift                   # Wire `AgentStore` per active group + `agent-showcase` UIReview scenario
├── SpitiTests/
│   ├── AgentClientTests.swift           # Ed25519 canonical signing, SSE parsing, Last-Event-ID resume, cache
│   └── NoteChangesTests.swift           # Extend tests for agent + session attribution & bucket separation
└── SpitiUIReviewTests/
    └── AgentWorkflowTests.swift         # Synthetic simulator UI + Light/Dark/A11y-XXXL audit for Agent tab
```

**Structure Decision**: Extend the existing 3-tier monorepo cleanly rather than inventing disconnected infrastructure:
1. Keep CRDT, identity signing, live presence, and `spiti edit` inside the existing Rust crates (`crates/notes-peer` + `apps/backend`) so there is only **one** Loro/Iroh peer process per group on `kind2`.
2. Replace `apps/household-telegram` with `apps/household-agent` (Node 24 + TypeScript) so Pi RPC session orchestration, HTTPS/SSE streaming, and Telegram + voice transcription share one operational store and one pause switch with zero legacy `tasks.md` writes.
3. Integrate the **Agent** tab directly into `apps/ios/Spiti` following `apps/ios/DESIGN.md`, `ios-hig-design`, and `ux-heuristics`, keeping `apps/ios/project.yml` as the single source for Xcode project generation.

## Complexity Tracking

> No Constitution Check violations require waivers. One deliberate architectural addition is tracked below for clarity:

| Addition | Why Needed | Simpler Alternative Rejected Because |
| --- | --- | --- |
| Dedicated HTTPS/SSE streaming server (`apps/household-agent`) alongside P2P Iroh sync | Owner explicitly chose Option B (streaming server) for live token-by-token streaming, live tool/research progress, and interactive Stop/multi-session Pi management across both Telegram and Spiti+. | Syncing chat turns solely through Loro/Iroh documents lacked live token streaming and real-time Pi RPC control. Reusing enrolled Iroh Ed25519 keys for HTTP auth eliminates any separate user-auth or password system. |
