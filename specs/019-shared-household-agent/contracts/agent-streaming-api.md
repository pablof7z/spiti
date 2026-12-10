# Contract: Household Agent Streaming HTTP/SSE API (`agent.f7z.io`)

**Feature**: `019-shared-household-agent`  
**Transport**: HTTPS (TLS terminated by Caddy -> `127.0.0.1:3420`) + Server-Sent Events (`text/event-stream`)

---

## 1. Authentication (Enrolled Spiti+ Device Identity — Zero Passwords)

Every `/v1/...` request from Spiti+ carries four headers signed by the device's existing Iroh Ed25519 `SecretKey` (via `LocalNotes.sign_agent_auth`):
- `X-Spiti-Group`: `<group_uuid>`
- `X-Spiti-Endpoint`: `<device_iroh_endpoint_id>`
- `X-Spiti-Timestamp`: `<unix_epoch_seconds>` (must be within ±60s of server clock)
- `X-Spiti-Signature`: `<base64url Ed25519 signature over canonical string>`

Canonical signing string (UTF-8, LF-separated):
```text
spiti-agent-v1
<METHOD>
<PATH_AND_QUERY>
<X-Spiti-Group>
<X-Spiti-Timestamp>
<HEX_SHA256_OF_RAW_BODY>
```

**Server verification**:
1. Reject if `X-Spiti-Group` is not configured on this host (`404 group_not_configured`).
2. Reject if timestamp skew > 60s (`401 signature_expired`).
3. Query the group's `notes-kind2` control socket (`verify_peer`) to confirm `X-Spiti-Endpoint` is currently present in `.household.json` `People.peers` and resolve its `person_id` (`owner_member_id`). If absent/revoked → `403 peer_not_authorized`.
4. Verify Ed25519 signature against `EndpointId` public key → `401 invalid_signature` on failure.

---

## 2. Endpoints

### `GET /healthz` (unauthenticated)
Returns `200 OK` (`{"ok":true}`) with zero household or session details.

### `GET /v1/groups/:groupId/status`
Returns agent availability and pause status for the active group.
```json
{
  "group_id": "...",
  "available": true,
  "paused": false,
  "member_id": "...",
  "member_name": "Pablo"
}
```

### `GET /v1/groups/:groupId/sessions`
Lists non-archived sessions owned by the authenticated member in `:groupId`, ordered by `updated_at_ms DESC`.
```json
{
  "sessions": [
    {
      "id": "7f9c2b10-...",
      "group_id": "...",
      "title": "Kitchen tile research",
      "status": "idle",
      "last_message_preview": "Updated projects/kitchen.md with 3 porcelain options.",
      "source_channels": ["app", "telegram"],
      "created_at_ms": 1765280000000,
      "updated_at_ms": 1765280900000
    }
  ]
}
```

### `POST /v1/groups/:groupId/sessions`
Creates a new persistent Pi session record owned by the authenticated member (no empty session created until the user sends their first prompt, or client calls this on first message send).
- Request: `{ "title": "Optional initial title" }`
- Response (`201 Created`): `SessionSummary`

### `GET /v1/groups/:groupId/sessions/:sessionId`
Returns session summary + ordered conversation turns reconstructed from the Pi session JSONL file + `last_event_seq`.
- Returns `404` if session does not exist in `:groupId` or is not owned by the authenticated member.

### `PATCH /v1/groups/:groupId/sessions/:sessionId`
Renames a session (`{ "title": "..." }`) or updates archive state.

### `DELETE /v1/groups/:groupId/sessions/:sessionId`
Stops any active Pi process for this session and archives/removes it from the member's list. Never deletes workspace Markdown documents.

### `POST /v1/groups/:groupId/sessions/:sessionId/messages`
Sends a user prompt to the Pi session (idempotent via `client_message_id`).
- Request:
  ```json
  {
    "client_message_id": "uuid-from-client",
    "text": "Research the best dehumidifiers under €300 and add a comparison to projects/house.md",
    "streaming_behavior": "followUp"
  }
  ```
- Responses:
  - `202 Accepted`: `{ "turn_id": "...", "status": "streaming", "session_id": "...", "deduplicated": false }`
  - `200 OK` (duplicate `client_message_id`): `{ "turn_id": "...", "status": "...", "deduplicated": true }`
  - `423 Locked`: `{ "error": "agent_paused", "message": "Household agent is paused." }`

### `POST /v1/groups/:groupId/sessions/:sessionId/stop`
Sends Pi RPC `abort` to the active turn.
- Response (`200 OK`): `{ "turn_id": "...", "status": "stopped" }`

### `GET /v1/groups/:groupId/sessions/:sessionId/stream`
Server-Sent Events (`Content-Type: text/event-stream; charset=utf-8`, `Cache-Control: no-store`, `X-Accel-Buffering: no`).
- Supports `Last-Event-ID: <seq>` header (or `?after=<seq>` query) to replay missed events seamlessly after mobile network drops.
- Sends periodic `: keepalive\n\n` comments every 15s.

**Event types**:
- `event: turn_started` — `{"turn_id":"...","session_id":"..."}`
- `event: text_delta` — `{"turn_id":"...","delta":"..."}`
- `event: activity` — `{"turn_id":"...","activity_id":"...","kind":"editingNote","label":"Editing projects/kitchen.md","note_path":"projects/kitchen.md","state":"running"}`
- `event: note_link` — `{"turn_id":"...","path":"projects/kitchen.md","action":"edited","change_id":"..."}`
- `event: turn_completed` — `{"turn_id":"...","title":"Kitchen tile research","edited_paths":["projects/kitchen.md"]}`
- `event: turn_stopped` — `{"turn_id":"..."}`
- `event: turn_failed` — `{"turn_id":"...","error_code":"...","message":"..."}`

---

## 3. Diagnostic Privacy Rules

Server logs record structured fields (`request_id`, `group_id`, `member_id`, `session_id`, `turn_id`, `status_code`, `latency_ms`, `error_code`) and **NEVER** log prompt text, assistant deltas, note contents, voice transcripts, or Ed25519 signatures.
