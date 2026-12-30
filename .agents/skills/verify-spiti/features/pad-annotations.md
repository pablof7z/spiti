# Pad annotations

Pad places highlights and discussions directly on the selected text. A comment adds a discussion to an existing highlight and keeps its anchor.

## Sub-features

- `highlight` saves a passage from the selection menu.
- `discussion` opens from highlighted text, a margin card, or the note’s annotation list.
- `review` stages answers at inline questions and replies in Annotations. **Send replies** submits them together.
- The CLI can set and filter annotation metadata, and create questions with ordered options.

## How to get to it (user POV)

- Select prose in a note and choose **Highlight** or **Comment on Selection**.
- Tap highlighted text to add a comment. Open the note’s overflow menu → **Annotations** to browse the note’s highlights and discussions.
- Run `spiti run --list` to discover the Pad CLI commands.

## Driving it with verify-spiti.sh

Preconditions: Generate NotesPeer and use a disposable simulator with synthetic notes.

- Exercise the selection, anchor, and editor presentation. Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive pad-annotations --simulator-id <UUID>`. The tests verify selection actions and the unchanged annotation ID after a reply. Inspect the screenshots of the wide margin and compact annotation.
- Exercise the mixed review with `tools/verify pad-review-ui`. The iPhone fixture captures the open question, the staged question and selected answer beside the focused reply, a pre-dispatch failure with both drafts retained, and the saved decision after retry. While the keyboard is open, it checks that the staged question and answer are below the toolbar and that the reply, error message, and send actions are reachable. The Mac fixture captures the open and saved question alongside a focused margin comment in both appearances. On M3, use the shared simulator lease from the native UI guide for iPhone captures.
- On iPhone, the Pad review drive also captures an in-row option edit with the software keyboard open. It checks that the prompt and active row remain visible, Done restores the pending edited choice, pending choices survive note navigation, and a rejected send can be retried. The drive also checks that tapping Add context restores reply controls with the edited wording still selected, and that a low option in an oversized card is revealed above the keyboard. Run the iPhone drive in light and dark appearance.
- The iPhone drive also stages native marked text, moves focus to **Add context**, and checks that both recovery choices are reachable on the question. It accepts the recovered wording on a second edit and verifies that the reply saves after sending.
- Exercise the CLI. Run `tools/bazelw test //plugins/pad/rust:unit_test //apps/backend:unified_command_discovery`. The tests create a highlight, reply to it, query it by a property, and compare discovered question options with the options returned by create and list.

## Gotchas

- A collapsed selection only offers **Comment Here**.
- Margin previews require a wide viewport and a comment. Tap a standalone highlight to open it.
- The CLI’s `utf16_start` and `utf16_end` refer to the editor’s Markdown body.
