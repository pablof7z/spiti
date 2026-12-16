# Contract: Cross-Platform Workspace File Formats & Links

**Feature**: `036-android-app` | **Reference**: `apps/ios/Spiti/` | **Enforced by**: `:core:domain` Golden Fixture Tests

Every Android write to a Loro note, asset, or settings room MUST conform to the formats below so iOS, macOS, and `notes-kind2` interpret them identically.

---

## 1. Markdown & YAML Frontmatter

- **Delimiter**: Leading `---\n` ... `\n---\n` block at start of file.
- **Line preservation**: Updating, adding, or removing one frontmatter key MUST preserve the exact text, quoting, and order of all other frontmatter lines (including unknown custom keys).
- **Reserved keys**:
  - `Created by`, `Assigned to`: MUST write roster reference `[@Display Name](household-member:<member-uuid>)` (with `[@Name (Detail)](household-member:<uuid>)` disambiguation when two active members share a display name) whenever `roster.currentMember` / member UUID is known; on read, match `household-member:<uuid>` first and fall back to plain display name only when no link exists (plain display names fail iOS `current_user` Saved View filters).
  - `due`: strict 10-char `YYYY-MM-DD` only (iOS `NoteDocument.isValidISODate` rejects `YYYY-MM-DD HH:mm` and drops timed `due` values from Calendar/Todos).
  - `date`: `YYYY-MM-DD` (all-day; iOS strips any time suffix on `date:` and treats it as `isAllDay = true`). Use `date-range:` for timed events.
  - `date-range`: `YYYY-MM-DD..YYYY-MM-DD` or timed `YYYY-MM-DD HH:mm..YYYY-MM-DD HH:mm` (parser also accepts `to`, `/`, `–`).
  - `created_at`: ISO-8601 timestamp
  - `icon`: single emoji grapheme
  - `pinned`: `true` / `false`
  - `lock`: `true` / `false`
  - `locked_by`: MUST write `[@Display Name](household-member:<member-uuid>)` when joined (matching `WorkspaceStore.swift`; parser also reads legacy `locked by` and falls back to plain display name only when no `household-member:` link exists). Unlock authorization compares member UUIDs first so renames and duplicate display names stay safe.
  - Contact keys: `type: contact`, `role`, `phone`, `email`, `address`
- **Inline links & syntax**:
  - Wikilinks: `[[target]]` or `[[target|label]]`
  - Bare relative note links: `[label](path/to/note.md)`
  - Household mentions: `[@Display Name](household-member:<member-uuid>)`
  - Images: directory-relative path from the note's parent directory to `assets/yyyyMMdd-<8hex>.jpg` (e.g., `![Photo](assets/yyyyMMdd-<8hex>.jpg)` for root notes like `README.md` or `foo.md`, and `![Photo](../assets/yyyyMMdd-<8hex>.jpg)` for notes one folder deep; `../assets/...` from a root note fails `WorkspacePath.resolveAssetLink`).
- **Hashtags** (MUST match `WorkspaceHashtags.spans(in:)`):
  - Regex: `(^|[\s(\[{,:;])(#([\p{L}\p{N}][^\s]*))`
  - Strip matching trailing closing delimiters `)` / `]` / `}`
  - Exclude matches inside inline code spans (`` `...` ``), Markdown link destinations (`](...)`), and `http://` / `https://` URLs. Note: `WorkspaceHashtags.spans(in:)` (used by `WorkspaceIndex` for `entry.tags`, `allTags`, and `.notes` Saved Views) does **not** exclude fenced code blocks; only `MarkdownBlocks` / `WorkspacePageFilterMetadata` exclude `.codeBlock` for Todos/Calendar views and prose rendering.
  - Normalize tag lookup to lowercase

## 2. Paths, Companion Directories & Media

- **Root home note**: `README.md`
- **Path normalization**: Always delegate to `notes-peer`'s `normalizeNotePath` / `normalizeAssetPath`.
- **Companion directory (Option A)**: Child sub-notes of `folder/note.md` live at `folder/note/<slug>.md`.
- **Assets**:
  - Supported image extensions: `jpg`, `jpeg`, `png`, `webp`, `heic`
  - Photo upload format: JPEG, max dimension `1600px`, target max `900_000` bytes (hard protocol limit `6 MiB`), filename `assets/yyyyMMdd-<8hex>.jpg`
  - Avatar upload format: square JPEG, `256px`, target max `120_000` bytes (hard protocol limit `128 KiB`)

## 3. Synced Settings & Shared Saved Views (`.settings.json`)

Stored via `LocalNotes.pathSettings()` / `setPathSettings(path, json)`. Unknown keys MUST be preserved on read-modify-write.
**Group auto-hide properties** (`auto_hide_properties`, default `["short-description", "description"]`) live in `.household.json` via `LocalNotes.autoHideProperties()` / `setAutoHideProperties(keys)`, NOT in `.settings.json`.

```json
{
  "appearance": {
    "font": "default",
    "heading_font": "body",
    "font_size": "default"
  },
  "saved_views_seeded": true,
  "saved_views": {
    "default-todos": {
      "id": "default-todos",
      "title": "Todos",
      "icon": "checklist",
      "scope": "household",
      "viewAs": "todos",
      "notesLayout": "list",
      "todoLayout": "nested",
      "calendarLayout": "month",
      "isPinned": true,
      "showMatchingCount": true,
      "showUnreadIndicator": false,
      "order": 0,
      "sort": { "field": "updatedAt", "direction": "descending" },
      "filter": {
        "id": "default-todos-root",
        "match": "all",
        "children": [
          { "rule": { "_0": { "id": "default-todos-type", "field": "type", "op": "equals", "value": { "string": { "_0": "todo" } } } } },
          { "rule": { "_0": { "id": "default-todos-status", "field": "status", "op": "notEquals", "value": { "string": { "_0": "done" } } } } }
        ]
      }
    }
  }
}
```

- `saved_views` MUST remain a JSON object keyed by `viewId` (never an array) so Loro CRDT merges concurrent view additions from iOS and Android without clobbering.
- Every `SavedView` and `FilterGroup` MUST use iOS `SavedViewModels.swift`'s exact Codable JSON keys (`title`, `scope: "household"|"personal"`, `viewAs`, `notesLayout`, `todoLayout`, `calendarLayout`, `isPinned`, `showMatchingCount`, `showUnreadIndicator`, `order`, `sort`, and `_0`-wrapped enum values such as `{"rule":{"_0":{...}}}`, `{"group":{"_0":{...}}}`, `{"string":{"_0":"..."}}`, `{"stringList":{"_0":[...]}}`, `{"date":{"_0":{"relativeDays":{"_0":-7}}}}`, `{"date":{"_0":{"preset":{"_0":"next7Days"}}}}`, and property field `{"kind":"property","key":"..."}`).
- Dynamic assignee filter tokens: `"current_user"` and `"unassigned"`.

## 4. Deep Links & QR Payloads

| Flow | Custom Scheme | HTTPS App Link | Payload Encoding |
| --- | --- | --- | --- |
| Group Invite | `spiti://invite#peer.<token>` | `https://notes.f7z.io/invite#peer.<token>` | Base64url (no pad) JSON `GroupInvite` (max 2048 chars) |
| Device Pairing | `spiti://pair#pair.<token>` | `https://notes.f7z.io/pair#pair.<token>` | Base64url (no pad) JSON `PairingInvite` (max 512 chars) |
| Note / Calendar Item | `spiti://note?group=<uuid\|local>&path=<path>&item=<id>` | N/A | URL query params (`item` optional) |

> **Backend prerequisite**: Checked-in `apps/backend/deploy/notes.f7z.io.caddy` currently returns `404` for `/pair` and `/.well-known/assetlinks.json`, and `apps/backend/deploy/invite/invite.js` only handles `#peer.` links. Updating `notes.f7z.io.caddy` and `invite/` is required before HTTPS App Links work on Android (custom `spiti://` links and in-app QR scanning work independently).

## 5. Calendar `.ics` Export

- RFC 5545 `VCALENDAR` with `VEVENT` entries matching `AppleCalendarMirror.swift`:
  - All-day events use `DTSTART;VALUE=DATE:YYYYMMDD` and exclusive `DTEND;VALUE=DATE:YYYYMMDD`.
  - Timed events use local/UTC `DTSTART`/`DTEND` timestamps.
  - `URL` / `DESCRIPTION` carries the `spiti://note?group=...&path=...` deep link.
