# Pad annotations

Pad places highlights and discussions directly on the selected text. A comment adds a discussion to an existing highlight and keeps its anchor.

## Sub-features

- `highlight` saves a passage from the selection menu.
- `discussion` opens from highlighted text, a margin card, or the note’s annotation list.
- `properties` shows explicit metadata alongside the discussion. The CLI can set and filter by these values.

## How to get to it (user POV)

- Enable Pad for the group in Settings. Select prose in a note and choose **Highlight** or **Comment on Selection**.
- Tap highlighted text to add a comment. Open the note’s overflow menu → **Annotations** to browse the note’s highlights and discussions.
- Run `spiti run --list` to discover the Pad CLI commands.

## Driving it with verify-spiti.sh

Preconditions: Generate NotesPeer and use a disposable simulator with synthetic notes.

- Exercise the selection, anchor, and editor presentation. Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive pad-annotations --simulator-id <UUID>`. The tests verify selection actions and the unchanged annotation ID after a reply. Inspect the screenshots of the wide margin and compact annotation.
- Exercise the CLI. Run `tools/bazelw test //plugins/pad/rust:unit_test //apps/backend:unified_command_discovery`. The tests create a highlight, reply to it, and query it by a property.

## Gotchas

- A collapsed selection only offers **Comment Here**.
- Margin previews require a wide viewport and a comment. Tap a standalone highlight to open it.
- The CLI’s `utf16_start` and `utf16_end` refer to the editor’s Markdown body.
