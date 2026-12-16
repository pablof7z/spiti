# Contract: Household Agent HTTP & SSE API

**Feature**: `036-android-app` | **Server**: `apps/household-agent` | **Reference**: `apps/ios/Spiti/AgentClient.swift`

## 1. Base URL & Configuration

- Default base URL: `https://notes.f7z.io/agent` (Note: checked-in `apps/backend/deploy/notes.f7z.io.caddy` must proxy `/agent/*` to `127.0.0.1:3420` with the `/agent` prefix stripped, matching `agent.f7z.io.caddy` -> `apps/household-agent`).
- Overridable per group in local preferences (`spiti-agent-endpoint-<group_uuid_lower>`).
- Per-group enabled toggle stored locally (`spiti-agent-disabled-<group_uuid_lower>`, default enabled unless disabled).

## 2. Ed25519 Request Authentication

Every request under `/v1/groups/{groupId}/...` MUST include these four headers:

| Header | Value |
| --- | --- |
| `X-Spiti-Group` | Lowercase group UUID |
| `X-Spiti-Endpoint` | 64-char hex Ed25519 pubkey from `LocalNotes.endpointId()` |
| `X-Spiti-Timestamp` | Unix epoch seconds (string, within ±60s of server clock) |
| `X-Spiti-Signature` | Base64url (no padding) of 64-byte Ed25519 signature from `LocalNotes.signAgentAuth(payload)` |

**Canonical Signing Payload** (UTF-8, joined by `\n`):

```text
spiti-agent-v1
<HTTP_METHOD>
<pathAndQuery>
<groupId>
<timestamp>
<sha256_hex(rawRequestBody)>
```

- For requests with no body (`GET`, `DELETE`), `<sha256_hex(rawRequestBody)>` is the SHA-256 hex digest of the empty byte array (`e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855`).
- `<pathAndQuery>` MUST be the **route path starting at `/v1/...`** (excluding any base-URL path prefix such as `/agent`, NOT OkHttp's raw `request.url.encodedPath` when a base prefix is present) plus the query string if present (e.g., `/v1/groups/<id>/sessions/<sid>/stream?after=42`). Signing `/agent/v1/...` causes `401 invalid_signature` after the reverse proxy strips `/agent`.

## 3. Endpoints

| Method & Path | Request Body | Success Response | Error / Special Status |
| --- | --- | --- | --- |
| `GET /healthz` | None (unauthenticated) | `200` health status | — |
| `GET /v1/groups/{groupId}/status` | None | `200` `{ group_id, available, paused, member_id, member_name }` | `401`/`403` if unrevoked check fails |
| `GET /v1/groups/{groupId}/sessions` | None | `200` `{ sessions: [...] }` | Scoped to authenticated `member_id` |
| `POST /v1/groups/{groupId}/sessions` | `{ title?: String }` | `201` session summary | — |
| `GET /v1/groups/{groupId}/sessions/{sessionId}` | None | `200` `{ session, transcript, last_event_seq }` | — |
| `PATCH /v1/groups/{groupId}/sessions/{sessionId}` | `{ title: String }` | `200` updated session summary | — |
| `DELETE /v1/groups/{groupId}/sessions/{sessionId}` | None | `204` No Content | Terminates & archives |
| `POST /v1/groups/{groupId}/sessions/{sessionId}/messages` | `{ client_message_id?: String, text: String, streaming_behavior?: "steer" \| "followUp" }` | `202` `{ turn_id, status: "streaming", session_id, deduplicated }` (`200` if deduplicated) | `423` if household agent is paused |
| `POST /v1/groups/{groupId}/sessions/{sessionId}/stop` | None | `200` `{ turn_id, status: "stopped" }` | — |
| `GET /v1/groups/{groupId}/sessions/{sessionId}/stream` | None; supports `Last-Event-ID` header or `?after=<seq>` | `200` `text/event-stream` | 15s `: keepalive` comments |

## 4. SSE Event Types

Android's `AgentSseParser` MUST handle all 7 server event types and persist `last_event_seq` for seamless reconnect:
- `turn_started`
- `text_delta`
- `activity` (inline tool/reading/editing status row)
- `note_link` (tappable chip navigating to the referenced note path in Spiti+)
- `turn_completed`
- `turn_stopped`
- `turn_failed`

## 5. Privacy & Logging Requirement

- HTTP interceptors and crash/diagnostic logs MUST redact `X-Spiti-Signature`, prompt text, transcript bodies, and SSE `text_delta` payloads.
