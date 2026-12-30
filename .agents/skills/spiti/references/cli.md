# Spiti CLI reference

Set `group` to a name or slug from `spiti group list --json`. Use `--help` on any command for flags supported by the installed version.

## Read and edit notes

These examples assume `note.md` contains a Markdown body with `Old text`.

```sh
spiti read /notes/example --json -g "$group"
spiti edit /notes/example --content-file note.md -g "$group"
spiti edit /notes/example --content "# Title\n\nBody text\n" -g "$group"
spiti edit /notes/example --replace "Old text" "New text" --replace "second passage" "new wording" -g "$group"
spiti edit /notes/example --replace "Old text" "New text" --if-match "<sha256>" -g "$group"
spiti edit /notes/example --delete --if-match "<sha256>" -g "$group"
```

`spiti read --json` returns the note path, resolved `"properties"`, Markdown body, `"sha256"`, and timestamps.

`spiti edit` accepts `--content` (inline Markdown), `--content-file` (file path or `-` for stdin), repeatable `--replace OLD NEW`, property flags, or `--delete`. It creates a missing note when writing content or properties, or replaces the body of an existing note. Pass Markdown body only and pass properties separately. Pass `--if-match SHA256` from `spiti read --json` to abort if the note changed before your edit or delete.

## Update properties

```sh
spiti edit /notes/example --prop category=reference --prop-json priority=1 -g "$group"
spiti edit /notes/example --unset-prop category -g "$group"
```

Use `--prop key=value` for string values, `--prop-json key=value` for typed JSON scalars (or lists for template vars), and `--unset-prop key` to remove a property.

## Apply a batch

Save a JSON array of `{path, ...}` entries or a path-keyed JSON object as `patches.json`. Each patch supports `content`, `replace` (`[{"old": "...", "new": "..."}]`), `properties`, `unset_properties`, `delete`, and `if_match`. Unknown fields are rejected.

```json
{
  "/notes/packing/route": {
    "content": "# Check the route\n",
    "properties": { "category": "trip" }
  },
  "/notes/packing": {
    "replace": [{ "old": "- [ ] Route", "new": "- [ ] [Check the route](packing/route)" }],
    "if_match": "<sha256>"
  }
}
```

```sh
spiti apply patches.json -g "$group"
spiti apply -g "$group" < patches.json
```

`apply` reads stdin when `FILE` is omitted or `-`. It applies the batch atomically, so any invalid patch or `if_match` mismatch aborts the entire batch without committing partial changes.

## Attach an image

```sh
spiti attach /notes/example photo.jpg --alt "Short description of important details" -g "$group"
spiti attachments /notes/example --kind image --materialize --json -g "$group"
```

`spiti attach` attaches a JPEG, PNG, WebP, or HEIC file (or `-` for stdin, up to 3 MiB) to an existing note. See `spiti attach --help` and `spiti attachments --help` for details.

## Move or archive a note

```sh
spiti read /notes/example -g "$group"
spiti mv /notes/example /notes/renamed -g "$group"
spiti edit /notes/renamed --prop-json archived=true -g "$group"
```

A move relocates the note, its companion subtree, and its assets while rewriting incoming links in the group. Archiving retains the note and its links. Default Views exclude archived notes and their descendants. Use `--unset-prop archived` to clear the note's own archive property.

## Search and evaluate Views

For example, save `{"viewAs":"notes","where":{"all":[["property:category","=","reference"]]}}` as `query.json`.

```sh
spiti search --view query.json -g "$group"
spiti search --view /views/reference-notes -g "$group"
spiti search --text "packing" --view /views/reference-notes -g "$group"
```

`--view` takes a query file, `-` for stdin, or a View's logical path. Use `--text` for free-text search or combine it with `--view` to narrow the results. `spiti search --help` shows query options. To store a query as a View, use a note with `type: view` in its properties and put the query JSON in a `spiti-view` fenced block in the body.

For a Kanban View, the search response includes `kanbanBoard.columns` in board order. Each column includes its title, color, initial fold state, and ordered cards. A card contains its logical path, title, and grouped child notes. Use the same View path with `spiti open` to see the board in the app.

## Open or watch a path

```sh
spiti open /notes/example --print-url -g "$group"
spiti watch /notes/example --timeout 60 --json -g "$group"
```

On Mac, omit `--print-url` to open the path in Spiti+. `watch` returns once on a change at the path or below it. It ignores agent-attributed edits by default and exits with code 124 on timeout.

To discover available app or plugin commands, use `spiti run --list`.
