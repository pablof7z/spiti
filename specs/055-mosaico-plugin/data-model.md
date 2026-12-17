# Data Model: Mosaico Compiled Plugin (`055-mosaico-plugin`)

## 1. Mount Options Schema (stored inside `.settings.json` `plugins.mounts[].options`)

```json
{
  "workspace": "household",
  "include_stopped_sessions": false
}
```
- `workspace` (`Option<String>`): When set (e.g., `"household"`), scopes `channels/` and `sessions/` to that Mosaico workspace. When omitted, lists all workspaces.
- `include_stopped_sessions` (`bool`, default `false`): When `false`, `sessions/` lists running (`working`/`idle`) sessions only.

## 2. Virtual Mount Path Tree (`rel_path` relative to mount root)

| `rel_path` | `resource_kind` | `is_container` | Backed by Mosaico RPC |
| --- | --- | --- | --- |
| `""` (mount root) | `mosaico.roster` | `true` | Lists `channels` + `sessions` containers; `read("")` returns `MosaicoRosterPayload` (active sessions + permanent agents from `operator_sessions` + `agent_inventory`). |
| `"channels"` | `mosaico.channels_index` | `true` | `channel_list` (`workspace` or `recursive: true`); rendered via `MosaicoIndexListView` backed by `list_children`. |
| `"channels/<channel-slug>"` (e.g. `"channels/household"`, `"channels/household/android"`) | `mosaico.channel` | `false` (or `true` if subchannels exist) | `channel_search` filtered to exact `ref == "#<channel-slug>"` (`read`), `tail` with backfill + cursor dedup (`poll_delta`), `session_send` (`invoke`). |
| `"sessions"` | `mosaico.sessions_index` | `true` | `operator_sessions` (`running_only: !include_stopped_sessions`); rendered via `MosaicoIndexListView` backed by `list_children`. |
| `"sessions/<handle>"` (bare handle without `@`, e.g. `"sessions/quill-964-agy"`) | `mosaico.session` | `false` | `operator_sessions` + `channel_search` filtered to session's `#`-prefixed channels (`read`), `tail` with backfill + cursor dedup (`poll_delta`), `session_send` (`invoke`). |

*(All paths are mount-relative strings owned by `MosaicoPathProvider`; `NamespaceRouter` validates containment and joins them with the mount root into canonical `LogicalPath`. Handle segments are always bare handles without `@`, e.g., `sessions/quill-964-agy`, displayed with `@` prefix in UI.)*

## 3. JSON Payload Shapes (`ArtifactPayload.bytes`, `content_type = "application/json"`)

### `MosaicoChannelPayload` (`mosaico.channel`)
```json
{
  "channel": "#household/android",
  "about": "Coordinate Spiti+ Android app architecture...",
  "online_agents": [{ "handle": "meadow-codex", "state": "working", "title": "..." }],
  "messages": [
    { "id": "abc123", "from": "meadow-codex", "recipients": ["pablo"], "body": "...", "created_at": 1797541200 }
  ]
}
```

### `MosaicoSessionPayload` (`mosaico.session`)
```json
{
  "handle": "quill-964-agy",
  "agent": "agy",
  "state": "working",
  "title": "Architect LogicalPath & selection target cleanup",
  "activity": "",
  "host": "mosaico-local-e2e",
  "channels": ["#household"],
  "messages": [ /* recent messages involving this handle */ ]
}
```

### `MosaicoRosterPayload` (`mosaico.roster`)
```json
{
  "workspace": "household",
  "sessions": [ /* active + idle MosaicoSessionSummary */ ],
  "permanent_agents": [ { "slug": "work-organizer-pi", "harness": "pi", "use_criteria": "..." } ]
}
```

## 4. Write-Back Actions (`ProviderAction`)

| `action_id` | `payload_json` | Mosaico RPC |
| --- | --- | --- |
| `"send_to_session"` | `{"target": "<handle>", "message": "<text>"}` | `session_send` (operator key resolved locally in Rust `signer.rs`; NEVER `mosaicoPrivateKey`) |
| `"dispatch_agent"` | `{"target": "<agent>", "workspace": "<ws>", "channels": ["#..."], "message": "<text>"}` | `dispatch` (operator key resolved locally in Rust `signer.rs`) |
