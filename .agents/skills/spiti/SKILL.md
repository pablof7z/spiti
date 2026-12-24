---
name: spiti
description: Use the Spiti+ CLI to find, read, create, edit, link, move, or archive notes, manage properties, run View queries, and author note-event hooks.
---

# Spiti+

A group is a shared workspace. Identify a note or View by its group and logical path, such as `/notes/example`. Use the paths Spiti returns and omit the storage extension `.md`. A path can have a note and child paths.

## Find and read notes

Run `spiti group list --json` and set `group` to the intended group's name or slug. Pass `-g "$group"` to scope each command. For a CLI connection error, check the selected local Spiti instance and its socket. Inspect `spiti --help` and `spiti <command> --help` for the installed version.

```sh
spiti ls /notes -g "$group"
spiti read /notes/example -g "$group"
spiti search --text "example" -g "$group"
```

`read` returns Markdown by default. Use `read --json` to inspect the structured outline, including section and checklist item IDs. Properties are structured fields on a note. A View applies a query and layout to existing content.

## Make changes

Use `edit` for a single note or outline update, `prop` for a property update that checks the note's revision, and `apply` for a batch. Read existing content before replacing it. Keep the read and edit in the same caller session when Spiti requires a prior read. Inspect the write receipt, then reread the target. If a write is blocked or its outcome is unclear, check the current state before retrying.

See the [CLI reference](references/cli.md) for examples of editing, batch patches, properties, links, moves, archive, View queries, and opening or watching a note.

## Author hooks

Hooks run a script or app command when a note event matches a rule on the Spiti+ host. Use the [hooks reference](references/hooks.md) for configuration, the full stdin JSON and environment contract, app command context and argument bindings, and dry-run and live testing.
