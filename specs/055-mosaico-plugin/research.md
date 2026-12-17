# Phase 0 Research: Mosaico Compiled Plugin (`055-mosaico-plugin`)

## 1. Real Mosaico Daemon Protocol (`~/.mosaico/daemon.sock`)

Audited directly against `/Users/pablofernandez/Work/mosaico` (`src/daemon/protocol.rs`, `src/daemon/server/`):
- **Socket path**: `$MOSAICO_HOME/daemon.sock` (or `$HOME/.mosaico/daemon.sock`, respecting `MOSAICO=<instance>` → `$HOME/.mosaico-instances/<name>/daemon.sock`).
- **Framing**: NDJSON over `UnixStream`. Mandatory handshake: client sends `{"protocol": 72, "client_version": "spiti-mosaico-0.1.0"}\n`, server replies `{"protocol": <n>, "daemon_version": "..."}\n`.
  - **Version-skew safety**: Never send a `PleaseExit` frame on mismatch (which would shut down the running daemon); return `PluginError::ProviderFailure` cleanly if incompatible.
- **Standalone RPCs (no session `CallerAnchor` required)**:
  - `channel_list` (`{"workspace": "..."}` or `{"recursive": true}`) → hierarchical `sections[].channels[]` tree.
  - `channel_search` (`{"channels": ["#household/android"], "limit": 50}`) → `channels[].messages[]` + `next_cursor`.
  - `tail` (`{"channel": "#household/android", "backfill": 0, "since": <ts>}`) → streaming `TailEvent` (`msg`, `turn`, `status`, `join`, `leave`). Setting socket `set_read_timeout(Some(timeout))` makes `poll_delta` cleanly timeout-bounded without leaking threads.
  - `operator_sessions` (`{}` / `{"running_only": true}`) → full session list (`handle`, `agent`, `title`, `activity`, `state`, `running`, `workspaces`, `last_seen`).
  - `agent_inventory` (`{}`) → durable/native/configured agents (`slug`, `harness`, `use_criteria`, `source`).
  - `session_send` (`{"target": "<handle>", "nsec": "<key>", "message": "<text>"}`) → sends a human-signed reply to a session's primary channel.
  - `dispatch` (`{"target": "<agent>", "workspace": "<ws>", "channels": [...], "message": "<text>", "nsec": "<key>"}`) → dispatches a fresh agent session.

## 2. Key Architectural Decisions

### Decision 1: Direct Unix Socket Client in `plugins/mosaico/rust` (No Subprocess Spawning)
- **Decision**: Implement a small, self-contained `MosaicoSocketClient` in `plugins/mosaico/rust/src/client.rs` using `std::os::unix::net::UnixStream` + `serde_json`.
- **Rationale**: Zero subprocess overhead, deterministic unit tests using a `TempDir` mock `UnixListener`, clean `set_read_timeout` support for `poll_delta`, and full control over secret hygiene (never passes `nsec` on command-line `argv`).

### Decision 2: Typed JSON Payloads Over `ArtifactPayload` + `ProviderAction`
- **Decision**: `MosaicoPathProvider` returns compact JSON snapshots (`content_type: "application/json"`) for `mosaico.channel`, `mosaico.session`, and `mosaico.roster` (`read` at mount root or `roster` virtual node), and accepts `send_to_session` / `dispatch_agent` via `invoke`.
- **Rationale**: Reuses the exact generic `054-plugin-architecture` UniFFI surface (`list_virtual_children`, `read_virtual_resource`, `poll_virtual_delta`, `invoke_virtual_action`) with **zero** Mosaico-specific UniFFI methods in `crates/notes-peer`.

### Decision 3: Local-Only Signing Key Resolution Inside Rust
- **Decision**: `plugins/mosaico/rust/src/signer.rs` resolves the operator's signing key locally when `invoke` executes `send_to_session` or `dispatch_agent`: `MOSAICO_NSEC` env → `~/.spiti/daemon/mosaico-dispatch.nsec` → `~/.mosaico/config.json` (`userNsec`, fallback `mosaicoPrivateKey`). If none is found, returns `PluginError::CapabilityDenied("No local Mosaico signing key configured")`.
- **Rationale**: Matches existing `notify-mosaico.sh`, keeps secrets strictly out of `.settings.json`, UniFFI, Swift memory, and logs.

### Decision 4: Channel Reply UX Constraint
- **Decision**: Because Mosaico's `channel_send` requires a session `CallerAnchor` while `session_send` works standalone with `nsec`, the `MosaicoChannelView` composer lets the user pick or `@`-tag a target agent in that channel (defaulting to the most recently active agent in the channel) and sends via `session_send`.
- **Rationale**: Works with the real Mosaico daemon today with zero hacks or impersonation.
