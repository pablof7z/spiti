# Contract: `spiti` Workspace CLI & `notes-kind2` Local Control Socket

**Feature**: `019-shared-household-agent`  
**Modeled on**: `opensidian edit --json` (versioned safe-merge JSON contract)

---

## 1. CLI Commands (`spiti`)

Extends the existing `spiti` binary (`apps/backend/src/bin/spiti.rs`, which already provides `spiti group create|invite|serve`) with workspace document commands `spiti list`, `spiti read`, and `spiti edit`. Installed on `kind2` (e.g. `/usr/local/bin/spiti`, symlinked from `/opt/spiti/current/bin/spiti`). Connects to the running `notes-kind2` daemon via `SPITI_PEER_SOCKET` (default `/run/spiti/peer.sock`, or `--socket <path>`). Automatically reads `SPITI_SESSION_ID` and `SPITI_SESSION_TITLE` from the environment (set by `household-agent` for every Pi session) unless overridden by flags.

### `spiti list [prefix] [--json]`
Lists all active workspace Markdown paths (excluding `.household.json` and tombstoned notes).
- JSON output:
  ```json
  {
    "version": 1,
    "group_id": "550e8400-e293-41d4-a716-446655440000",
    "notes": [
      { "path": "README.md", "locked": false, "updated_at_ms": 1765280000000 },
      { "path": "projects/kitchen.md", "locked": false, "updated_at_ms": 1765280123000 }
    ]
  }
  ```

### `spiti read <path> --json`
Reads one workspace Markdown note directly from the live Loro peer with its exact base revision hash and lock state.
- JSON output (existing note):
  ```json
  {
    "version": 1,
    "path": "projects/kitchen.md",
    "exists": true,
    "locked": false,
    "sha256": "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
    "text": "# Kitchen\n\n- [ ] Get quotes\n",
    "updated_at_ms": 1765280123000
  }
  ```
- Errors: `invalid_path` (path traversal, non-`.md`, or `.household.json`), exit code `2`.

### `spiti edit --json` (stdin JSON — primary safe-merge batch interface)
Reads one versioned edit request JSON document from `stdin` (max 4 MiB) and writes one JSON response to `stdout`. Per-file conflicts or locked-note rejections are reported per edit in the response body and do **not** abort unrelated valid edits in the same batch.

**Request schema (`version: 1`)**:
```json
{
  "version": 1,
  "id": "req-019a",
  "session": {
    "id": "7f9c2b10-4c6d-4b2a-9a11-1d2e3f4a5b6c",
    "title": "Kitchen tile research"
  },
  "edits": [
    {
      "id": "e1",
      "path": "projects/kitchen.md",
      "base": {
        "sha256": "<64-char lowercase hex SHA-256 of base.text>",
        "text": "# Kitchen\n\n- [ ] Get quotes\n"
      },
      "after": {
        "text": "# Kitchen\n\n- [ ] Get quotes\n- [ ] Compare porcelain vs ceramic tiles\n"
      }
    }
  ]
}
```
- **Create note**: `base: null`, `after: { "text": "..." }` (fails with `already_exists` if path currently exists).
- **Edit note**: `base: { "sha256": "...", "text": "..." }`, `after: { "text": "..." }`.
- **Delete note**: `base: { "sha256": "...", "text": "..." }`, `after: null`.
- `base: null` and `after: null` together is rejected (`invalid_request`).
- `session` may be omitted in stdin JSON when `SPITI_SESSION_ID` is set in the environment.

**Response schema (`version: 1`)**:
```json
{
  "version": 1,
  "id": "req-019a",
  "results": [
    {
      "id": "e1",
      "path": "projects/kitchen.md",
      "status": "applied",
      "sha256": "<new 64-char sha256>",
      "change_id": "<loro tip id>"
    }
  ]
}
```
Per-edit `status` values:
- `"applied"`: Applied cleanly against matching base.
- `"merged"`: Concurrent human edits existed, 3-way line merge succeeded cleanly without overlap; returns merged `sha256` and `text`.
- `"conflict"`: Overlapping concurrent human edit detected; note was NOT overwritten. Returns `current_sha256`, `current_text`, and `conflict_summary`.
- `"locked"`: Note has YAML frontmatter `lock: true`; refused with zero modifications.
- `"forbidden_path"`: Targets `.household.json`, non-`.md`, or path outside workspace root; refused.
- `"already_exists"` / `"not_found"`: Create/edit/delete precondition mismatch.

### Ergonomic Shorthand (`spiti edit <path> ...`)
Thin wrapper that constructs a `version: 1` `EditRequest` under the hood so Pi can invoke quick edits cleanly:
- `spiti edit <path> --replace-file <tmp.md> [--base-sha256 <hex>]`
- `spiti edit <path> --append <text>`
- `spiti edit <path> --create --content-file <tmp.md>`

---

## 2. Live Collaborative Execution Behavior (`notes-kind2`)

For each valid edit transitioning a note to `applied` or `merged`:
1. Acquire per-path edit lock inside `notes-kind2` (serializing concurrent sessions editing the same note).
2. Re-read live Loro text and re-check `lock: true` frontmatter right before mutating.
3. Publish collaborator presence via `Presence::edit(Some(room), display_name, true, Some(first_offset), Some(first_offset))`, where `display_name` is `"Agent · <session_title>"` (or `"Agent"`).
4. Compute minimal line/block diff hunks between live Loro text and target text.
5. Apply hunks incrementally into the Loro text container in paced bursts (e.g., per line/sentence chunk, ~50ms cadence, capped at ~1.5s total duration per file so large research notes remain fast), updating `Presence::edit(..., Some(cursor), Some(cursor))` and setting Loro commit message `agent-session:<session_id>:<session_title>` on every commit, flushing peer sync immediately so open Spiti+ editors show live cursor + streaming text.
6. Atomically update the on-disk projected Markdown file and record its expected hash in `CheckpointStore` projection metadata so `reconcile_files` does not create a duplicate commit.
7. Always clear presence (`Presence::edit(None, ...)`) in a RAII guard on success, conflict, or error.

---

## 3. Local Control Socket Protocol

- Transport: Unix domain socket (`AF_UNIX`, `SOCK_STREAM`), newline-delimited JSON request/response per connection.
- Permissions: owned by `spiti:spiti-agent`, mode `0660`, parent directory `/run/spiti` mode `0750`.
- Operations: `list`, `read`, `edit`, `health`, `verify_peer` (returns whether a given `EndpointId` belongs to `.household.json` and its `person_id` / `display_name` — used by `household-agent` for live membership verification without duplicating SQLite reads!).
