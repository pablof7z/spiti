# Quickstart Validation: Group Auto-Hidden Frontmatter Properties

## 1. Rust Unit & Sync Tests

```sh
cargo test -p notes-peer
cargo test -p notes-backend
```

Expected:
- New groups initialize `auto_hide_properties` to `["short-description", "description"]`.
- Legacy `PEOPLE_ROOM` docs and `.household.json` files without `auto_hide_properties` default to `["short-description", "description"]`.
- Explicitly saving `[]` persists as `[]`.
- Updates sync between peers over `PEOPLE_ROOM`, and non-members receive an error.
- `notes-kind2` `reconcile_people()` projects and reconciles `auto_hide_properties` cleanly.

## 2. Rebuild NotesPeer XCFramework

```sh
./apps/ios/scripts/build-notes-peer.sh
```

Expected: `build/notes-peer/NotesPeer/Sources/NotesPeer/notes_peer.swift` exposes `autoHideProperties()` and `setAutoHideProperties(keys:)`.

## 3. iOS Guardrails & Unit Tests

```sh
python3 apps/ios/scripts/check-ios-guardrails.py
```

And run `SpitiTests` (via `xcodebuild test` on Mac Catalyst or iOS Simulator) to verify `NoteDocumentTests` for default/custom auto-hide filtering, case-insensitive matching, empty-list behavior, and `Locked by` preservation.
