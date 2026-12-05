# Contracts: Filesystem + Loro Workspace Sync & Block Editor UI

**Feature**: `specs/006-markdown-workspace-and-block-editor`  
**Date**: 2026-12-06

## 1. HTTP Workspace Sync Contract (`/v2/workspace/sync`)

All endpoints require the existing `Authorization: Bearer <43-char-token>` header validated against SQLite `installation`.

### `POST /v2/workspace/sync`

Exchanges Loro version vectors and incremental updates for all workspace `.md` files in one round-trip (replaces `/v1/sync` for workspace clients; legacy `/v1/sync` may be retired or kept only while needed during transition, per clean cutover).

**Request JSON**:
```json
{
  "files": [
    {
      "path": "README.md",
      "version": "<base64 Loro VersionVector bytes>",
      "update": "<optional base64 Loro update/snapshot bytes from client>"
    }
  ]
}
```
- `files` lists every `.md` file the client knows about (plus any newly created local files with `update` containing their initial Loro snapshot and empty `version`).
- Server scans disk (reconciling any external edits first via `LoroText.update()`), imports any non-empty client `update` into each file's `LoroDoc`, writes modified files atomically to disk, and returns:

**Response JSON (`200 OK`)**:
```json
{
  "files": [
    {
      "path": "README.md",
      "version": "<base64 server Loro VersionVector>",
      "update": "<optional base64 Loro snapshot or delta bytes missing from client>"
    }
  ],
  "deletedPaths": ["old-removed.md"],
  "roster": { "currentMemberID": "...", "members": [...] }
}
```
- For any file the client did not include in its request (e.g., created externally on disk or by another household device), `update` contains the full Loro snapshot.
- For files already in sync (matching version vectors), `update` is omitted (`null`).
- `deletedPaths` lists paths removed from disk externally that the client had reported.

## 2. Live WebSocket Contract (`/v2/live`)

Authenticated via `Authorization: Bearer <token>` on upgrade.

- **Client → Server**:
  - `{ "type": "subscribe", "path": "README.md", "name": "Pablo" }` — joins live presence & real-time Loro delta stream for `path`.
  - `{ "type": "loro", "path": "README.md", "update": "<base64 Loro update>" }` — broadcasts incremental Loro delta to other subscribers on `path` and persists atomically to disk + sidecar.
  - `{ "type": "presence", "path": "README.md", "editing": true, "range": { "start": 10, "end": 18 }, "activity": 4 }` — lightweight peer caret/selection & typing indicator.
- **Server → Client**:
  - `{ "type": "subscribed", "path": "README.md", "peerID": "...", "snapshot": "<optional base64>" }`
  - `{ "type": "loro", "path": "README.md", "update": "<base64 Loro update>", "author": "Marina" }` (sent on both mobile edits AND external disk edits caught by the file watcher!)
  - `{ "type": "peer", "peerID": "...", "name": "Marina", "editing": true, "range": { "start": 10, "end": 18 }, "typingMS": 4200, "leaseMS": 15000 }`
  - `{ "type": "departed", "peerID": "..." }`
  - `{ "type": "workspace_changed" }` — lightweight hint when a new file appears or is removed on disk so connected apps refresh unlinked-files appendices immediately!

## 3. Block Editor & Navigation Interaction Contract

| Block Type | Tap Checkbox | Tap Row / Label | Swipe Right (Leading) | Swipe Left (Trailing) |
|------------|-------------|-----------------|----------------------|----------------------|
| **Unlinked Bullet** (`* project1`) | — | Focus inline text editing | — | **Open note** (lazy push to `project1.md`) |
| **Linked Bullet** (`* [project1](project1.md)`) | — | Push `project1.md` onto `NavigationStack` | — | **Edit** (focus label inline) |
| **Unlinked Checklist** (`- [ ] Shampoo`) | Toggle done/undone + haptic | Toggle done/undone (when not editing text) or focus edit | **Done / Undo** (toggle) | **Open note** (lazy push to `shampoo.md`) |
| **Linked Checklist** (`- [ ] [Flight ticket](flight-ticket.md)`) | Toggle done/undone + haptic | Push `flight-ticket.md` onto `NavigationStack` | **Done / Undo** (toggle) | **Edit** (focus label inline) |
| **Unlinked File Entry** (below `README.md`) | — | Push file onto `NavigationStack` | — | — |
| **Heading / Paragraph** | — | Focus inline text editing | — | — |

- **Accessibility**: Every swipe action is also registered as a `UIAccessibilityCustomAction` on its cell so VoiceOver users can toggle, drill in, or edit labels without swiping.
- **Keyboard bar**: `[B, Bullets, Checklist, @]` grouped on the left with active-format states + rightmost `keyboard.chevron.compact.down` dismiss button (no top-bar `"Done"`).
- **Navigation bar**: Root `/` shows Settings (leading), `"Notes"` (or root README title), Search + New Note (trailing). Pushed notes show `<` back button, tappable note title, collaborator avatars (when present), and Properties icon.
