# Data Model: Shared Household Agent (Spec 019)

**Feature**: `019-shared-household-agent`  
**Date**: 2026-12-09

---

## 1. Server Operational Store (`apps/household-agent` SQLite)

Metadata-only SQLite database (`/var/lib/household-agent/agent.sqlite`, `PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON;`). Authoritative conversation transcripts live in Pi's native JSONL session files (`pi_session_path`); SQLite tracks ownership, group isolation, Telegram routing, pause state, idempotency, and event-stream sequence numbers for SSE resume.

### `groups` (from runtime config, validated against `.household.json`)
| Field | Type | Validation / Notes |
|---|---|---|
| `group_id` | UUID string (PK) | Must match `People.group.id` in the group's live `notes-kind2` peer |
| `peer_socket` | absolute path | Local Unix socket of `notes-kind2` for this group (mode `0660`, verified realpath) |
| `markdown_dir` | absolute path | Synced Markdown directory used as `cwd` for Pi sessions |
| `sessions_dir` | absolute path | Directory holding Pi JSONL session files for this group |

### `sessions`
| Field | Type | Validation / Notes |
|---|---|---|
| `id` | UUID string (PK) | Stable Spiti+ Agent Session ID, passed as `SPITI_SESSION_ID` to Pi |
| `group_id` | UUID string (indexed) | Strict multi-group boundary; every API query filters by `(group_id, owner_member_id)` |
| `owner_member_id` | UUID string (indexed) | Matches `GroupPerson.id` in `.household.json` |
| `title` | TEXT | Auto-derived from first user message (max 80 chars, sanitized); user-editable |
| `pi_session_path` | TEXT (UNIQUE) | Path to the 1-to-1 Pi JSONL session file inside `sessions_dir` |
| `status` | ENUM | `idle` \| `running` \| `error` \| `archived` |
| `last_turn_id` | TEXT (nullable) | ID of latest `turns` row |
| `last_event_seq` | INTEGER | Monotonic sequence number for SSE `Last-Event-ID` catch-up |
| `created_at_ms` | INTEGER | Epoch milliseconds |
| `updated_at_ms` | INTEGER (indexed) | Updated on every turn start/completion/rename |

**State transitions (`sessions.status`)**:
- `idle` → `running` (prompt accepted and dispatched to Pi RPC)
- `running` → `idle` (turn completed or cleanly stopped via `abort`)
- `running` → `error` (Pi process crash / unrecoverable turn error)
- `error` → `running` (member retries or sends next prompt)
- `idle` / `error` → `archived` (member deletes/archives session; Pi process stopped, workspace docs untouched)

### `turns`
| Field | Type | Validation / Notes |
|---|---|---|
| `id` | UUID string (PK) | Unique turn ID |
| `session_id` | UUID string (FK → `sessions.id`) | Owning session |
| `client_message_id` | TEXT | Idempotency key; UNIQUE across `(session_id, client_message_id)` |
| `source` | ENUM | `app` \| `telegram_text` \| `telegram_voice` |
| `status` | ENUM | `queued` \| `streaming` \| `completed` \| `stopped` \| `failed` |
| `error_code` | TEXT (nullable) | Sanitized error class (never raw message bodies or secrets) |
| `edited_paths_json` | TEXT | JSON array of normalized workspace paths touched via `spiti edit` during this turn |
| `started_at_ms` | INTEGER | Epoch milliseconds |
| `finished_at_ms` | INTEGER (nullable) | Epoch milliseconds |

### `session_events` (ephemeral ring buffer for SSE reconnect catch-up)
| Field | Type | Validation / Notes |
|---|---|---|
| `session_id` | UUID string (FK) | Owning session |
| `seq` | INTEGER | Monotonic per-session event ID (PK: `session_id, seq`) |
| `turn_id` | UUID string | Originating turn |
| `event_type` | ENUM | `turn_started` \| `text_delta` \| `activity` \| `note_link` \| `turn_completed` \| `turn_stopped` \| `turn_failed` |
| `payload_json` | TEXT | Serialized SSE event data (retained only for recent active catch-up window, pruned after completion since Pi JSONL holds durable transcript) |
| `created_at_ms` | INTEGER | Epoch milliseconds |

### `telegram_routes`
| Field | Type | Validation / Notes |
|---|---|---|
| `chat_id` | INTEGER | Telegram chat ID (DM, Household Mgmt, or Brain dump) |
| `message_id` | INTEGER | Outgoing bot message ID or incoming trigger message ID (PK: `chat_id, message_id`) |
| `session_id` | UUID string (FK → `sessions.id`) | Target Pi session for reply-to-message continuation |
| `group_id` | UUID string | Mapped household group |
| `created_at_ms` | INTEGER | Epoch milliseconds |

### `telegram_dedupe`
| Field | Type | Validation / Notes |
|---|---|---|
| `update_key` | TEXT (PK) | `<bot_id>:<chat_id>:<message_id>` for idempotent Telegram webhook retries |
| `disposition` | TEXT | `processed` \| `ignored` \| `blocked` \| `paused` \| `failed` |
| `session_id` | TEXT (nullable) | Session ID if processed |
| `at_ms` | INTEGER | Epoch milliseconds |

### `service_state`
| Field | Type | Validation / Notes |
|---|---|---|
| `group_id` | UUID string (PK) | Per-group pause control |
| `paused` | INTEGER (0/1) | When `1`, rejects new app and Telegram turns with `agent_paused` |
| `updated_by` | TEXT | Operator identifier |
| `updated_at_ms` | INTEGER | Epoch milliseconds |

---

## 2. Loro & `notes-peer` Extensions (`crates/notes-peer`)

### Commit Message Convention (Agent + Session Attribution)
Stored in Loro's native commit message (`LoroDoc::set_next_commit_message`) without altering document text or Markdown:
- Format: `agent-session:<session_uuid>:<sanitized_title>`
  - `session_uuid`: canonical UUID string (36 chars)
  - `sanitized_title`: single-line UTF-8, control characters stripped, max 60 chars
- Existing `"restore"` commit message remains unchanged.

### Extended `NoteChange` / `PeerNoteChange` (UniFFI Record)
Existing fields preserved (`id`, `timestamp_ms`, `author_id`, `author_name`, `is_local_device`, `is_folder_sync`, `is_restore`, `markdown`, `previous_markdown`, `added_lines`, `removed_lines`), plus:
| Field | Type | Notes |
|---|---|---|
| `agent_session_id` | `Option<String>` | Parsed from `agent-session:` commit message when present |
| `agent_session_title` | `Option<String>` | Parsed session display title for `Changes` UI |

**Coalescing rule update (`crates/notes-peer/src/history.rs`)**:
Two consecutive Loro commits coalesce into one change entry ONLY when `last.peer_id == meta.id.peer` **and** `last.agent_session_id == meta_agent_session_id` (and neither is a restore, within existing 30s gap / 300s burst limits).

### Collaborator Presence (`crates/notes-peer/src/presence.rs`)
Reuses existing `Activity` / `PeerPresence` record with zero wire-format breakage:
- `name`: `"Agent · <session_title>"` (truncated to 60 chars; falls back to `"Agent"` when title empty)
- `editing`: `true` while `spiti edit` is actively streaming edits into that room
- `selection_start` / `selection_end`: UTF-16 offsets tracking the active edit position in the note as incremental chunks are applied
- Cleared (`Presence::edit(None, ...)`) immediately when the edit completes or aborts.

### Device Authentication Helper (`LocalNotes` UniFFI)
- `endpoint_id(&self) -> Result<String, WorkspaceError>`: hex/z32 string of this device's enrolled `iroh::EndpointId`.
- `sign_agent_auth(&self, payload: Vec<u8>) -> Result<Vec<u8>, WorkspaceError>`: 64-byte Ed25519 signature over `payload` using this device's stored `iroh::SecretKey`.

---

## 3. Spiti+ Client Models (`apps/ios/Spiti`)

### `AgentSessionSummary` (Codable, Identifiable, Hashable)
- `id: UUID`, `groupID: UUID`, `title: String`, `status: AgentSessionStatus` (`idle`, `running`, `error`), `lastMessagePreview: String?`, `sourceChannels: [String]`, `updatedAt: Date`, `createdAt: Date`

### `AgentTranscriptItem` (Identifiable, Equatable)
- `id: String`, `turnID: String`, `role: Role` (`user`, `assistant`), `text: String`, `activities: [AgentActivityItem]`, `editedPaths: [String]`, `status: TurnStatus`, `timestamp: Date`

### `AgentActivityItem` (Identifiable, Equatable)
- `id: String`, `kind: Kind` (`thinking`, `webSearch`, `readingNote`, `editingNote`, `tool`), `label: String`, `notePath: String?`, `state: State` (`running`, `done`, `error`)

### `NoteChangeEntry` (extended in `NoteChangesModel.swift`)
- Adds `agentSessionID: String?` and `agentSessionTitle: String?`
- Display label renders `"Agent · \(sessionTitle)"` (or `"\(authorName) · \(sessionTitle)"`) when `agentSessionTitle` is present, with a distinct `sparkles` indicator badge.

### Client Local Cache (Offline Readability)
- Per-group cached session list + last loaded transcripts stored in the group's local app support directory (`agent-cache.json`) so offline members can still read prior conversations while clearly seeing offline state.
