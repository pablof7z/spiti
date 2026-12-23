# Data Model: Hashless Path-Addressed `spiti` Tree Read & Edit API

**Feature**: `040-spiti-tree-edit` | **Date**: 2026-12-14

## 1. `TreePath`

A normalized, slash-separated address into the workspace tree (never includes `.md` in canonical form; leading `/` and trailing `.md` on note-only paths are stripped on input).

- **Segments**: `Vec<String>` (non-empty, forbids `.`, `..`, `.household.json`, control chars).
- **Resolution Algorithm** (left-to-right from workspace root):
  1. Match longest existing workspace directory / `.md` note prefix (`groceries` → `groceries.md`; `groceries/buy-olive-oil` → `groceries/buy-olive-oil.md`).
  2. When remaining segments exist inside a resolved note:
     - Parse the note into a `DocumentOutline`.
     - Match next segment against section slugs (`steps` → `## Steps`) or, if the note has an untitled top-level list (`root`), match an item slug directly (also accepting explicit `root` segment).
     - Match the following segment against item slugs within that section (`identify-distributors`).
     - If the matched item links to an Option A child note and more segments remain, descend into that child note and repeat step 2.
  3. **Ambiguity rule**: If any segment matches more than one candidate (e.g., both a subfolder/note AND a section heading, or duplicate item slugs without disambiguation suffix), fail with `status: "ambiguous"` and return the candidate paths. Never guess.
  4. **Creation rule**: If no existing note matches and the patch creates a new note (e.g. `"groceries": { "title": "Groceries", "content": [...] }`), resolve to `<path>.md` (creating parent folders as needed).

## 2. `NodePatch` (JSON Input Value per Path)

A flat JSON object keyed by `TreePath` in `spiti edit --json`:

| Field | Type | Meaning |
| --- | --- | --- |
| `title` | `string` (optional) | Note H1 title or item display text/title. |
| `checked` | `bool` (optional) | Sets `- [ ]` (`false`) or `- [x]` (`true`) on a checklist item. |
| `content` | `string \| ContentBlock[]` (optional) | Plain Markdown string OR array mixing Markdown strings and `{ "checkboxes" \| "bullets": "<Title>", "items": [ItemSpec] }`. |
| `add` | `ItemSpec[]` (optional) | Appends items (plain strings or `NodePatch` objects) to the targeted section/list (creates `## <Title>` if targeting a new section with `title`). |
| `replace` | One `{ "old": string, "new": string }` object or an ordered array of these objects (optional) | Each nonempty `old` must occur exactly once in the original body. Overlapping targets or a missing match block the entire edit. Repeated matches are ambiguous. |
| `delete` | `bool` (optional) | When `true`, deletes the targeted item (including its indented branch/continuation lines, and removes its companion file if unreferenced elsewhere) or deletes the targeted note. |
| `<other key>` | `string \| number \| bool \| null` | Maps 1:1 to single-line YAML frontmatter on the target note/item. `null` unsets the key. Arrays/nested objects are rejected with a clear validation error to preserve iOS `NoteDocument` compatibility (tags belong as body `#tags`). |

### `ItemSpec` (inside `items` or `add`)
- **Shorthand string**: `"Buy milk"` → `{ "title": "Buy milk", "checked": false }` (stored inline as `- [ ] Buy milk`).
- **Object**: `NodePatch` with `title` required.

### Storage-Transparent Materialization Rules
1. **Inline Leaf**: Item has only `title` (and optional `checked`) → stored inline in parent (`- [ ] Buy milk` / `- [x] Buy milk`).
2. **Option A Child Note**: Item has `content` OR any frontmatter property key → stored as `<parent-companion-dir>/<slug>.md` (diacritic-folded, collision-safe `-2.md`, matching iOS `WorkspacePath.proposeChildPath`) with:
   - Optional single-line scalar YAML frontmatter (`--- ... ---`),
   - `# <title>` H1 heading,
   - Rendered `content` body,
   - Linked in parent via title-less relative file link: `- [ ] [<rel-path>]` (or `- [x] [<rel-path>]`).
3. **Transparent Promotion**: Patching an existing inline item with `content` or any frontmatter key atomically creates the Option A child file, preserves its `title` as `# <title>`, and rewrites the parent line to `- [ ] [<rel-path>]` (preserving `checked` state).

## 3. `DocumentOutline` (Parsed Markdown & `spiti read --json` Output)

- **NoteNode**:
  - `path: String` (canonical tree path without `.md`, e.g. `"groceries"`)
  - `title: Option<String>` (from H1 heading or filename fallback)
  - `locked: bool` (from YAML `lock: true`)
  - `properties: Map<String, JsonScalar>` (typed JSON scalars decoded from YAML frontmatter)
  - `content: Vec<ReadBlock>`
- **ReadBlock**:
  - Plain string (`"Looking for cold-pressed Kalamata oil... #pantry"`) for prose paragraphs/headings without lists.
  - Structured list object:
    ```json
    {
      "checkboxes": "Things to buy",
      "id": "things-to-buy",
      "items": [ ... ]
    }
    ```
    (or `"bullets": "<Title>"` for unordered bullet lists; `"id": "root"` when no heading precedes the list).
- **ReadItem**:
  - `id: String` (deterministic slug derived from item title or linked file stem; `-2`, `-3` on duplicates)
  - `title: String` (inline text, or linked child note's `# Title`)
  - `checked: Option<bool>` (present on checkboxes)
  - `<frontmatter keys>` (shallow child frontmatter properties merged onto linked items)
  - `content: Option<Vec<ReadBlock>>` (omitted by default; populated up to `--depth N`)
  - `children: Option<Vec<ReadItem>>` (indented nested checklist/bullet sub-items, preserving continuation prose ownership)

## 4. `SessionBaseline` (Internal SQLite Table — Never Exposed to Callers)

Stored in `workspace.sqlite` alongside existing `room_checkpoint` / `file_projection` tables:

```sql
CREATE TABLE IF NOT EXISTS session_read_baseline (
    session_id TEXT NOT NULL,
    path TEXT NOT NULL,
    content_sha256 TEXT NOT NULL,
    updated_at_ms INTEGER NOT NULL,
    PRIMARY KEY (session_id, path)
);
```

- **Written on**: `ControlRequest::Read` (after acquiring `path_locks`) when `session_id` is present.
- **Advanced on**: successful write by the same `session_id` (so sequential edits in one session never self-conflict).
- **Checked on**: whole-note `content` replacement or whole-note `delete: true` on an existing note. If the current note's internal hash differs from the session's recorded baseline (or no baseline exists and `--force` is not set), return `status: "conflict"` with a plain-language message instructing the caller to `spiti read` first.
- **Not required for**: AST-level item ops (`checked`, `add`, `delete` on an unambiguous item, single-key frontmatter patches, or exact `replace` where `old` uniquely matches).
