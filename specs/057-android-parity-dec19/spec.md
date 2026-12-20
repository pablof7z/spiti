# Spiti+ Android parity

## User scenarios

### P1. Use the same ordering on every device

A household member opens a View made on another device. Android applies all of its sort clauses and keeps them when the member edits a filter or title. A folder uses its synced sort and still shows the same order after a restart. Members can configure the primary order and tie-breakers from Android.

### P1. Open a path or run a command from the launcher

A household member opens one launcher from the top bar or a keyboard shortcut and can choose Quick Open, Search, or Commands. Search retains its query and scope when switching modes. Built-in and enabled plugin actions run through the same command selection. A plugin that requests input can accept it in the already-open launcher. A keyboard user can save a mode, scope, and query and bind an available chord to it or to a selected target in the active workspace.

### P1. Use an embedded View while reading a note

A household member opens a synced note with an inline Todo View or Kanban column. The block shows current results in the note, supports source checklist updates, and links to the full View or the relevant card. Existing malformed or unavailable blocks remain readable and editable. Inserting a Kanban column uses the current editor insertion point when available.

### P1. Edit Mosaico mount filters across devices

A household member edits a synced mount. Android shows searchable workspace and channel choices from the relay. Existing include and exclude lists remain intact unless changed. Choosing the same item on both sides resolves the conflict the same way as on Apple. Unrecognized options and the rest of the mount survive the edit.

### P1. Keep note sync and presence running together

A household member opens a shared note while sync is active. Android can start presence, observe another member, and continue exchanging notes and attachments without failing at the native runtime boundary.

## Shared contracts

- Keep all `SortSpec` clauses in order in compact View JSON and synced workspace settings. Missing sort values follow populated values. Use the canonical path as the final tie-breaker.
- Keep shared command IDs stable. Shortcut captures and presets belong to the Android device. Resolve paths through the workspace catalog when a shortcut runs.
- Read the same inline block payloads, View inheritance rules, checklist source locations, and board and column identities. Preserve unrelated document content and unknown fields. Concurrent source changes must survive an inline action.
- Reuse the provider's mount option names and catalog. Preserve an existing mount that cannot load its remote catalog. Opening a TTS29 URL follows Android's external URI handling.

## Android experience

Use Material 3 controls on compact and expanded windows. The expanded workspace keeps the navigation and detail panes. The compact workspace keeps one foreground destination. The same semantics, labels, and logical actions are available with touch and keyboard. Selected states, errors, and unavailable options have visible text or symbols for the Daylight display.

## Acceptance

- Record behavior in Android instrumentation for sorting, launcher, inline interactions, and mount edits. Use synthetic workspaces on the M1.
- Compare Android changes to synced View, note, and mount payloads against the Apple or shared-engine representation. Verify preservation after an unrelated edit and when an expected source changes concurrently.
- Inspect running screens at compact phone and expanded tablet widths. Attach screenshots to the delivery note. Install the same Universal APK on an authorized attached Pixel or Daylight and deliver it to Saved Messages.
