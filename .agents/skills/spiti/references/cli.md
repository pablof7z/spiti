# Spiti CLI reference

Set `group` to a name or slug from `spiti group list --json`. Use `--help` on any command for flags supported by the installed version.

## Edit notes and checklists

These examples assume `note.md` contains `Old text` and `/notes/packing` has a checklist section with ID `checklist`.

```sh
spiti edit /notes/example --content-file note.md -g "$group"
spiti edit /notes/example --replace "Old text" "New text" --replace "second passage" "new wording" -g "$group"
spiti read /notes/packing --json --depth 2 -g "$group"
spiti edit /notes/packing/checklist --add "Bring a map" -g "$group"
spiti read /notes/packing --json --depth 2 -g "$group"
spiti edit /notes/packing/checklist/bring-a-map --check -g "$group"
```

Use `--content-file` with a Markdown body. It creates a missing note or replaces the body of an existing note. Pass properties separately. Use the IDs from the structured read to target a section or item. Pass item text to `--add` and let Spiti format the list marker.

Use `spiti edit PATH --add-to TARGET -g "$group"` to add a link to a note from another note or section. Use `--uncheck` to clear a checkbox.

## Read and update properties

```sh
spiti read /notes/example --json -g "$group"
spiti edit /notes/example --prop category=reference --prop-json priority=1 -g "$group"
spiti edit /notes/example --unset-prop category -g "$group"
```

`spiti read --json` returns all resolved note properties under `"properties"`. Use `--prop key=value` for string values, `--prop-json key=value` for typed scalars, and `--unset-prop key` to remove a property.

## Apply a batch

Save a JSON object keyed by logical path as `patches.json`. To create a note
and link to it from an existing checklist, first read the parent with
`spiti read /notes/packing --json -g "$group"` and use the returned section ID.
This example assumes the section ID is `checklist` and the child path is unused.

```json
{
  "/notes/packing/route": {
    "content": "# Check the route\n",
    "add_to": ["/notes/packing/checklist"]
  }
}
```

```sh
spiti apply patches.json --dry-run -g "$group"
spiti apply patches.json -g "$group"
spiti read /notes/packing --json -g "$group"
```

Inspect the preview and each path's receipt. If the result is unclear, reread
the child and the parent checklist before submitting another patch. `apply`
also accepts stdin. A blocked patch aborts the batch.

## Move or archive a note

```sh
spiti read /notes/example -g "$group"
spiti mv /notes/example /notes/renamed --dry-run -g "$group"
spiti mv /notes/example /notes/renamed -g "$group"
spiti edit /notes/renamed --prop-json archived=true -g "$group"
```

A move relocates the note and its subtree and rewrites incoming links in the group. Archiving retains the note and its links. Default Views exclude archived notes and their descendants. Use `--unset-prop archived` to clear the note's own archive property.

## Search and evaluate Views

For example, save `{"viewAs":"notes","where":{"all":[["property:category","=","reference"]]}}` as `query.json`.

```sh
spiti search --view query.json -g "$group"
spiti search --view /views/reference-notes -g "$group"
```

`--view` takes a query file, `-` for stdin, or a View's logical path. Use `--text` for text search or combine it with `--view` to narrow the results. `spiti search --help` shows query syntax. To store a query as a View, use a note with `type: view` in its properties and put the query JSON in a `spiti-view` fenced block in the body.

For a Kanban View, the search response includes `kanbanBoard.columns` in board order. Each column includes its title, color, initial fold state, and ordered cards. A card contains its logical path, title, and grouped child notes. Use the same View path with `spiti open` to see the board in the app.

## Open or watch a path

```sh
spiti open /notes/example --print-url -g "$group"
spiti watch /notes/example --timeout 60 --json -g "$group"
```

On Mac, omit `--print-url` to open the path in Spiti+. `watch` returns once on a change at the path or below it. It ignores agent-attributed edits by default and exits with code 124 on timeout.

For image attachments, see `spiti attach --help`. To discover available app or plugin commands, use `spiti run --list`.
