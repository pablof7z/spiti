# Mosaico Reply Hook Recipe for Spiti+

Wake up a Mosaico agent automatically whenever you edit or reply to a plan/review note in Spiti+ (on iPhone, iPad, or Mac) that carries `mosaico` frontmatter.

## 1. Create the helper script

Save this executable script at `~/.spiti/daemon/hooks/notify-mosaico.sh` and `chmod +x ~/.spiti/daemon/hooks/notify-mosaico.sh`:

```sh
#!/bin/sh
set -eu

# Read JSON payload from stdin so the hook drains cleanly.
payload="$(cat)"

target="${SPITI_FM_MOSAICO:-}"
if [ -z "$target" ]; then
  exit 0
fi

group="${SPITI_GROUP:-personal}"
note_path="${SPITI_NOTE_PATH:-}"
author="${SPITI_AUTHOR:-Pablo}"

msg="$author updated Spiti+ note ($group): $note_path. Run \`spiti --group $group read $note_path\` to read the latest changes."

exec mosaico session send "$target" "$msg"
```

> **Note**: By default `include_body` is `false`, so the note's private body is never sent to stdin or written to `hooks.log.jsonl`. The agent reads the note directly via `spiti --group <group> read <path>`.

## 2. Configure `~/.spiti/daemon/hooks.json`

`spiti daemon` automatically loads `~/.spiti/daemon/hooks.json` alongside `~/.spiti/daemon/config.json`. Use the same Saved View `where` expression syntax as `spiti search` (`specs/039-spiti-cli-search/contracts/search.md`) — or point `view_path` at a Saved View `.md` note in the same group:

```json
[
  {
    "id": "mosaico-reply",
    "enabled": true,
    "group": "personal",
    "events": ["note.updated"],
    "where": {
      "all": [
        ["path", "under", "projects"],
        ["property:mosaico", "exists"]
      ]
    },
    "ignore_local": true,
    "ignore_agent_edits": true,
    "debounce_secs": 3,
    "timeout_secs": 30,
    "include_body": false,
    "command": ["/bin/sh", "-c", "exec \"$HOME/.spiti/daemon/hooks/notify-mosaico.sh\""]
  }
]
```

To reuse a Saved View note directly instead of inlining `where`:

```json
{
  "id": "work-board-changes",
  "group": "personal",
  "events": ["note.created", "note.updated"],
  "view_path": "views/work-board.md",
  "command": ["/Users/<you>/.spiti/daemon/hooks/notify-mosaico.sh"]
}
```

Optional query modifiers:
- `view_as`: `"notes"` (default), `"todos"`, `"calendar"`, `"contacts"`, or `"kanban"`.
- `time_zone`: IANA time zone (e.g. `"Europe/Athens"`) for relative date rules like `["due", "<=", [7, "days", "in the future"]]`.
- `as_member`: member UUID for `"me"` resolution (defaults to the daemon peer's current member ID).
- `paths` and `frontmatter` remain supported as optional fast pre-filters evaluated before `spiti-search-engine`.

Or invoke the script directly without `/bin/sh -c` using an absolute path:

```json
"command": ["/Users/<you>/.spiti/daemon/hooks/notify-mosaico.sh"]
```

### Loop Prevention
- `ignore_local: true` (default) skips edits made locally on the daemon (e.g. via `spiti edit`).
- `ignore_agent_edits: true` (default) skips commits tagged with an `agent_session_id`.
- `debounce_secs: 3` (default) coalesces typing bursts into a single notification after 3 seconds of quiet time.
- To pause all hooks globally without editing `hooks.json`, set `"hooks_enabled": false` in `~/.spiti/daemon/config.json` and restart `spiti daemon`.

## 3. Verify via CLI

```sh
# List configured hooks and global enabled state
spiti hooks list

# Dry-run evaluation against a note (shows match decision + exact JSON payload)
spiti hooks test mosaico-reply \
  --group personal \
  --path projects/spiti/ideas/hooks.md \
  --dry-run

# Live-test the hook command
spiti hooks test mosaico-reply \
  --group personal \
  --path projects/spiti/ideas/hooks.md

# Inspect recent privacy-safe execution logs
spiti hooks log --limit 20
```
