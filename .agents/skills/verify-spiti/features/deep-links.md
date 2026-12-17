# Deep links and spiti open

`spiti://` deep-link routing and the `spiti open` CLI command let a user or external tool (such as Apple Calendar mirrored events or terminal workflows) open any Spiti+ note directly in the running Mac Catalyst `Spiti+.app` (current window, tab, or new window) without spawning duplicate app instances.

## Sub-features

- `spiti-url-parsing` parses `spiti://note?...` URLs (group + logical note path + optional window/tab disposition) cleanly in `SpitiApp.swift` and `AppleCalendarMirror.swift`.
- `single-instance-mac-routing` routes `spiti open` CLI invocations (`apps/backend/src/bin/spiti_commands/open.rs`) directly to the installed `~/Applications/Spiti+.app` bundle so macOS delivers the URL to the existing running app instead of launching a second instance.
- `window-and-tab-dispatch` opens targeted notes in the matching group session (`WorkspacePool` / `WorkspaceLayoutController`), supporting focused-window navigation and detached new-window opening (`openDeepLinkInNewWindow`).

## How to get to it (user POV)

- Click any `spiti://note?...` link (e.g., from an Apple Calendar mirrored event or another app) to jump straight to that note in Spiti+.
- Run `spiti open <path> [-g <group>]` from the terminal on macOS to focus `Spiti+.app` and open that note.

## Driving it with verify-spiti.sh

Preconditions:

- `.agents/skills/verify-spiti/scripts/verify-spiti.sh doctor` passes with exit code `0`.
- `build/notes-peer/NotesPeer/Package.swift` is present.

- **Run deep-link and Apple Calendar URL routing suite.** Run `.agents/skills/verify-spiti/scripts/verify-spiti.sh drive deep-links --platform mac --config Debug` (or `--platform ios --config Debug`). All `AppleCalendarMirrorTests` cases pass (`tests_failed: 0`, `guardrails_exit_code: 0`).
- **Inspect proof artifacts and clean up.** Read `/tmp/verify-spiti-evidence/<timestamp>-deep-links/summary.json`, run `.agents/skills/verify-spiti/scripts/verify-spiti.sh cleanup`, and verify the evidence directory still exists.

## Gotchas

- `spiti open` targets `~/Applications/Spiti+.app` explicitly so macOS LaunchServices does not accidentally launch a stale DerivedData/build copy of `Spiti.app`.
- Always pass logical paths without `.md` (or canonical paths accepted by `spiti open`); check `apps/backend/src/bin/spiti_commands/open.rs` for CLI flags.
