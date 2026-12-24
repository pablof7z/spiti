# Spiti hooks

A hook is a rule on the Spiti+ host that runs an executable or a Spiti+ command when a note is created, updated, explicitly saved, or deleted. The host checks the event, workspace, path, edit origin, and any property or View filters before dispatch. Hooks are local to the host running them. A sync peer with its own matching rule can also act on a change, so run an integration on one intended host or make its side effects idempotent.

## Define a rule

Add a rule to the `hooks` array in the daemon's `config.json` or to the top-level array in its sibling `hooks.json`. The usual directory is `~/.spiti/daemon/`. Use the config for the intended host and instance. `SPITI_DAEMON_CONFIG` or `--config` can select a different location. Preserve other rules and use an ID unique across both files.

| Key | Behavior |
| --- | --- |
| `id`, `enabled` | Give the rule a unique, nonempty ID. A rule is enabled by default. Top-level `hooks_enabled` in `config.json` can pause all automatic runs. |
| `events` | Any of `note.created`, `note.updated`, `note.saved`, `note.deleted`. Default is `["note.updated"]`. `note.updated` covers changes to body, properties, or path. `note.saved` is an explicit save and can run immediately when subscribed, bypassing the debounce for that save. |
| `group`, `paths` | Scope to a workspace name, slug, or ID and to a list of path globs. Omit either for no restriction on that dimension. Use logical paths such as `/inbox/**`. Any one glob can match. `*` stays within one segment, `**` spans zero or more segments, and `?` matches one non-slash character. |
| `frontmatter`, `where`, `view_path` | `frontmatter` maps property keys to string values, with `"*"` meaning the property exists. `where` accepts a View filter such as `["tags", "in", ["#review"]]`. Alternatively, `view_path` uses an existing View in the same workspace. Combine either with property rules to require both. Archived notes and descendants are excluded. |
| `view_as`, `as_member`, `time_zone` | Optional query settings. `view_as` sets the inline query's projection, defaulting to `notes`. Use the stored View's projection with `view_path`. `as_member` accepts an npub or UUID for member-relative queries. `time_zone` sets the query time zone. |
| `ignore_local`, `ignore_agent_edits` | Both default to `true`. Local interactive edits in the co-hosted Mac app can still trigger hooks. To test an ordinary local CLI edit, set both to `false` on a narrowly scoped test rule. Either flag suppresses hook write-backs. |
| `debounce_secs`, `timeout_secs` | Spiti coalesces bursts per note and hook. The debounce defaults to 180 seconds and can be set to 0. The execution timeout defaults to 30 seconds and must be positive. |
| `command`, `app_command` | Supply exactly one action. See the executable and app command examples below. |

After editing the files, reload them in Mac **Settings → Hooks** or restart the headless daemon that owns the rules. Mac Settings can edit and pause loaded rules, show the active revision, and test an unsaved draft with a selected event and origin. The **Test Match** button evaluates the rule without running the action.

## Run an executable

This example shows a complete `hooks.json` for a disposable workspace named `hook-test`. If that file already has rules, append the object to its array. Replace the script path with its absolute path on the host.

```json
[
  {
    "id": "inspect-created-note",
    "group": "hook-test",
    "events": ["note.created"],
    "paths": ["/inbox/**"],
    "ignore_local": false,
    "ignore_agent_edits": false,
    "debounce_secs": 0,
    "include_body": true,
    "command": ["python3", "/absolute/path/inspect-note.py"]
  }
]
```

Spiti starts the executable directly with the remaining array entries as arguments. Use an absolute executable path if the host's PATH is uncertain. The host writes one UTF-8 JSON object to stdin and closes it. It discards stdout. An exit code of 0 records success, and a nonzero exit records failure with a short stderr excerpt. Keep private note content out of stderr.

Save this as `inspect-note.py`. The example validates the payload and has no external side effects.

```python
import json
import os
import sys

event = json.load(sys.stdin)
if event["event"] != "note.created" or event["path"] != os.environ["SPITI_NOTE_PATH"]:
    sys.exit("Unexpected hook event or path")
if "body" not in event:
    sys.exit("Expected the note body")
```

### Executable stdin payload

```json
{
  "hook_id": "inspect-created-note",
  "event": "note.created",
  "group": "hook-test",
  "group_name": "Hook Test",
  "note_id": "1ee5a8e7-b16d-4899-a4ff-ffe958d19167",
  "path": "/inbox/example",
  "file_path": "/state/groups/8cd2e290-6d51-4e31-8642-174b05d6dd80/markdown/inbox/example.md",
  "timestamp_ms": 1798113600000,
  "content_sha256": "f065d8ef7ca93364cee5536baaf927fd6f4c9a56a51b5b725c81109ce0268c8c",
  "author_name": "Example Author",
  "agent_session_id": null,
  "is_local_device": false,
  "added_lines": 1,
  "removed_lines": 0,
  "frontmatter": {"category": "reference"},
  "body": "---\ncategory: reference\n---\n\nhello world\n"
}
```

- `group` is the slug when available, otherwise the workspace UUID. Use `group` and the logical `path` for CLI calls such as `spiti read "$SPITI_NOTE_PATH" -g "$SPITI_GROUP"`. `file_path` names the host's Markdown mirror, which can be absent, for example after deletion.
- `group_name`, `content_sha256`, `author_name`, and `agent_session_id` can be JSON `null`. `note_id` is omitted when unavailable. `timestamp_ms` is Unix epoch milliseconds and the line counts are nonnegative integers.
- `frontmatter` is always an object, possibly empty. It contains authored properties as JSON values and plugin-provided properties as strings.
- `body` and `diff` are opt-in via `include_body` and `include_diff`, both defaulting to `false`. `body` is the stored Markdown, including any frontmatter block. `diff` is a unified line diff when a comparison is available. Both keys are omitted when unavailable. A live deletion can carry the last known body and a deletion diff. A CLI dry-run reconstructs the event from stored state and may lack the live event's history.

The child also receives `SPITI_HOOK_ID`, `SPITI_EVENT`, `SPITI_GROUP`, `SPITI_NOTE_PATH`, `SPITI_NOTE_FILE`, `SPITI_AUTHOR`, `SPITI_CONTENT_SHA256`, and `SPITI_HOOK_LOOPBACK=1`. Missing author or hash becomes an empty string. Property keys become `SPITI_FM_*` variables, uppercased with non-ASCII-alphanumeric characters replaced by underscores. Use stdin for typed values and to avoid collisions between normalized environment names.

Preserve `SPITI_HOOK_LOOPBACK` when invoking `spiti` from the script so write-backs are attributed to the hook. If a rule must accept local CLI or hook-attributed changes, narrow its filters and make any write-back idempotent.

## Run an app command

Use `spiti run --list --json` to discover canonical command IDs, argument keys, and availability on the selected instance. For example, on a host with the Pad plugin, this action reads the note's threads.

```json
{
  "id": "inspect-note-threads",
  "group": "hook-test",
  "events": ["note.updated"],
  "paths": ["/inbox/**"],
  "app_command": {
    "command_id": "plugin.pad.list",
    "arguments": {},
    "context": ["path", "event", "diff"],
    "activate": false
  }
}
```

- `arguments` maps command parameter keys to strings. Values can interpolate `{event.path}`, `{event.event}`, `{event.group}`, `{event.author}`, `{event.body}`, `{event.diff}`, and `{event.frontmatter.<key>}`. For a command with a text parameter, an argument value could be `Review {event.path} ({event.frontmatter.category})`. Missing values for supported placeholders become empty strings. Expansion occurs once, so substituted text is used as data.
- `context` selects `path`, `event`, `group`, `author`, `frontmatter`, `body`, or `diff` for the separate invocation context. The serialized context always includes `"kind": "hook_event"` and `hook_id`. With the example above, a matching update supplies `path`, `event`, and, when available, `diff`, `added_lines`, and `removed_lines`. Created events omit diff context. An omitted or empty `context` defaults to path and event, plus any available body or diff opted in with the top-level flags. Argument bindings can pull in fields independently of the context list.
- Compiled headless plugin commands run in-process with the event note as their target. UI commands need a running Spiti+ Mac host and, for window-scoped commands in background mode, an open workspace window. `activate` defaults to `false`. A UI action without a UI host records `unavailable`.

For a one-line body change, the example's invocation context looks like this.

```json
{
  "kind": "hook_event",
  "hook_id": "inspect-note-threads",
  "event": "note.updated",
  "path": "/inbox/example",
  "added_lines": 1,
  "removed_lines": 1,
  "diff": "@@ -3,3 +3,3 @@\n ---\n \n-hello world\n+hello again\n"
}
```

## Test and troubleshoot

With the script example configured and an existing disposable note at `/inbox/example`, preview the rule with a simulated create event.

```sh
spiti hook list --json
spiti hook test inspect-created-note -g hook-test --path /inbox/example --event note.created --dry-run --json
spiti hook log --limit 20 --json
```

Read `matched`, `reason`, and `payload` in the preview. It shows the underlying event JSON, before app command argument expansion or context selection. `hook list` reads the configuration on disk. Check the Mac active revision or reload/restart before testing live dispatch. Omitting `--dry-run` can execute a matching action immediately. CLI execution can run executables and headless plugin commands. Use a live note event on the Mac for UI commands.

For end-to-end verification, reload or start the host, create a fresh synthetic note within the configured workspace and path, allow for the debounce, then find the entry for that ID, event, and path. Confirm `status: "ok"` and verify the intended side effect separately. For a missing run, check active config, pause state, origin filters, and the debounce first. For a failed run, inspect `status`, `exit_code`, and `error` in `hooks.log.jsonl` or `spiti hook log`. If a View filter reports a search-engine error, check that `spiti-search-engine` is available to the host.
