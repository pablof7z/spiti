# Mosaico Reply Hook Recipe for Spiti+

## Start a new agent with `#mosaico` or `mosaico: "true"`

Install [dispatch-mosaico.py](../../apps/backend/deploy/hooks/dispatch-mosaico.py)
and [notify-mosaico.sh](../../apps/backend/deploy/hooks/notify-mosaico.sh)
in the daemon configuration directory (`~/.spiti/daemon/`). Put the standalone dispatch identity in
`mosaico-dispatch.nsec` beside the script with mode `0600`. Set the command to the
script's absolute path. It reads the note through Spiti, dispatches the configured
Mosaico agent, and records the agent handle in the note's `mosaico-agent` property.
A note queued with the hashtag also gets `mosaico: "true"` when the handle is recorded
so the same board and follow-up hook recognize it.
Keeping `mosaico: "true"` (spec) separate from `mosaico-agent: <handle>` (runtime binding)
lets Kanban boards filter and group subpages by `mosaico = "true"` while `mosaico-reply`
routes follow-up human edits to `mosaico-agent`.

```json
[
  {
    "id": "mosaico-dispatch",
    "enabled": true,
    "group": "personal",
    "events": ["note.created", "note.saved", "note.updated"],
    "where": {
      "all": [
        ["property:mosaico-agent", "empty"],
        {
          "any": [
            ["property:mosaico", "=", "true"],
            ["tags", "in", ["#mosaico"]]
          ]
        }
      ]
    },
    "ignore_local": false,
    "ignore_agent_edits": true,
    "debounce_secs": 180,
    "timeout_secs": 120,
    "command": ["/absolute/path/to/dispatch-mosaico.py"]
  },
  {
    "id": "mosaico-reply",
    "enabled": true,
    "group": "personal",
    "events": ["note.created", "note.saved", "note.updated"],
    "frontmatter": { "mosaico": "true", "mosaico-agent": "*" },
    "ignore_local": true,
    "ignore_agent_edits": true,
    "include_diff": true,
    "debounce_secs": 180,
    "timeout_secs": 30,
    "command": ["/absolute/path/to/notify-mosaico.sh"]
  }
]
```

Restart the Spiti daemon after changing its hook configuration. Create a fresh
synthetic Personal note tagged `#mosaico` and give the agent a small task.
Check the hook log, the assigned handle, and the result in the note.

## Send later changes to the assigned agent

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

# Extract optional unified diff from stdin JSON (present when include_diff=true).
diff_text="$(printf '%s' "$payload" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("diff") or "", end="")' 2>/dev/null || true)"

header="$author updated Spiti+ note ($group): $note_path"
hint="Run \`spiti --group $group read $note_path\` to read the full note."
max_chars=600

if [ -n "$diff_text" ]; then
  inline_msg="$(printf '%s\n\n```diff\n%s\n```' "$header" "$diff_text")"
  if [ "${#inline_msg}" -le "$max_chars" ]; then
    msg="$inline_msg"
    if [ -n "${MOSAICO_CHANNEL:-}" ]; then
      exec mosaico channel send "$MOSAICO_CHANNEL" "$target $msg"
    fi
    exec mosaico session send --nsec "${MOSAICO_NSEC:-}" "$target" "$msg"
  fi

  diff_file="$(mktemp /tmp/spiti-hook-diff.XXXXXX.patch)"
  printf '%s\n' "$diff_text" > "$diff_file"

  if [ -n "${MOSAICO_CHANNEL:-}" ]; then
    trap 'rm -f "$diff_file"' EXIT
    mosaico channel send "$MOSAICO_CHANNEL" --attach "diff.patch=$diff_file" "$target $header ($hint)"
    exit 0
  fi

  # For direct session sends, keep message <= 600 chars with a truncated preview + local patch path.
  prefix="$(printf '%s\nDiff saved to %s (%s)\n\n```diff\n' "$header" "$diff_file" "$hint")"
  suffix="$(printf '\n```')"
  budget=$((max_chars - ${#prefix} - ${#suffix} - 4))
  if [ "$budget" -gt 0 ]; then
    preview="$(printf '%s' "$diff_text" | cut -c1-"$budget")"
    msg="${prefix}${preview}...${suffix}"
  else
    msg="$header. Diff saved to $diff_file. $hint"
  fi
  exec mosaico session send --nsec "${MOSAICO_NSEC:-}" "$target" "$msg"
fi

msg="$header. $hint"
if [ -n "${MOSAICO_CHANNEL:-}" ]; then
  exec mosaico channel send "$MOSAICO_CHANNEL" "$target $msg"
fi
exec mosaico session send --nsec "${MOSAICO_NSEC:-}" "$target" "$msg"
```

> **Note**: By default both `include_body` and `include_diff` are `false`, so private note content is never sent to stdin or written to `hooks.log.jsonl`. Setting `"include_diff": true` opts in to sending only the unified line diff in stdin JSON (still never written to `hooks.log.jsonl`).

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
    "include_diff": true,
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
