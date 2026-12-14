# Contract: `spiti` Tree Read, Edit & Properties CLI

**Feature**: `040-spiti-tree-edit` | **Date**: 2026-12-14

Zero SHA-256 hashes appear in any CLI flag, stdin JSON, or stdout JSON.

---

## 1. Global Flag Placement

Global flags (`--config PATH`, `--state-dir PATH`, `--socket PATH`, `--group NAME_OR_UUID`) are parsed **strictly before** the subcommand (`list`, `read`, `edit`, `search`, `daemon`, `join`, `groups`, `leave`, `group`). Anything after the subcommand belongs to that subcommand and is never stripped as a global option.

---

## 2. `spiti read <path> [--json] [--depth N]`

- Reads the note at `<path>` (leading `/` and trailing `.md` optional).
- Acquires `path_locks` on the daemon before reading; passes `SPITI_SESSION_ID` (if set) so the daemon records an internal `SessionBaseline` in SQLite.
- Without `--json`: prints raw Markdown body.
- With `--json`: prints structured `NoteNode` (shallow on linked children by default; `--depth 1` includes 1 level of child `content`).

**Example (`spiti read groceries --json`)**:
```json
{
  "ok": true,
  "path": "groceries",
  "title": "Groceries",
  "locked": false,
  "content": [
    {
      "checkboxes": "Things to buy",
      "id": "things-to-buy",
      "items": [
        { "id": "buy-milk", "title": "Buy milk", "checked": false },
        { "id": "buy-cheese", "title": "Buy cheese", "checked": false, "assigned-to": "eleni" },
        {
          "id": "buy-olive-oil",
          "title": "Buy olive oil",
          "checked": false,
          "short-description": "Bulk order from Greece"
        }
      ]
    }
  ]
}
```

---

## 3. `spiti edit --json [--dry-run] [--force]` (stdin JSON)

Reads a JSON object mapping `TreePath -> NodePatch` (up to 4 MiB). Automatically attaches `SPITI_SESSION_ID` / `SPITI_SESSION_TITLE` from the environment for live presence and `Changes` attribution.

### Example A: Create a 3-level hierarchy in one atomic call
```json
{
  "groceries": {
    "title": "Groceries",
    "content": [
      {
        "checkboxes": "Things to buy",
        "items": [
          "Buy milk",
          { "title": "Buy cheese", "assigned-to": "eleni" },
          {
            "title": "Buy olive oil",
            "short-description": "Bulk order from Greece",
            "content": [
              "Looking for cold-pressed Kalamata oil, ~20L for the year. #pantry",
              {
                "checkboxes": "Steps",
                "items": [
                  "Research olive oil",
                  "Identify distributors",
                  "Contact sellers",
                  "Place purchase order"
                ]
              }
            ]
          }
        ]
      }
    ]
  }
}
```

### Example B: Promote an inline grandchild item to a note + check off + set properties
```json
{
  "groceries/buy-olive-oil/steps/identify-distributors": {
    "checked": true,
    "short-description": "Shortlist of 3 Kalamata farms",
    "content": "## Candidates\n- Farm A (ships to EU)\n- Farm B (minimum 10L)"
  }
}
```

### Example C: Check off, delete, add, and replace prose across notes
```json
{
  "groceries/things-to-buy/buy-milk": { "checked": true },
  "groceries/things-to-buy/buy-cheese": { "delete": true },
  "groceries/things-to-buy": { "add": ["Buy diapers"] },
  "groceries/buy-olive-oil": {
    "replace": { "old": "~20L for the year", "new": "~25L for the year" }
  }
}
```

---

## 4. CLI Shorthand: `spiti edit <tree-path> [FLAGS...]`

Fixed-arity flags compiling to a single-entry `TreePath -> NodePatch` map:

```bash
spiti edit groceries/things-to-buy --add "Buy diapers" --add "Buy eggs"
spiti edit groceries/things-to-buy/buy-milk --check
spiti edit groceries/things-to-buy/buy-milk --uncheck
spiti edit groceries/things-to-buy/buy-cheese --delete
spiti edit groceries/buy-olive-oil/steps/identify-distributors \
  --check \
  --prop short-description="Shortlist of 3 Kalamata farms"
spiti edit groceries/buy-olive-oil --unset-prop short-description
spiti edit groceries/buy-olive-oil --replace "~20L for the year" "~25L for the year"
```

- Every flag takes a fixed number of arguments (`--add <text>`, `--prop <k=v>`, `--unset-prop <k>`, `--title <text>`, `--replace <old> <new>`, `--check`, `--uncheck`, `--delete`, `--dry-run`, `--force`), so leading-`-` text (`"- [ ] Buy milk"`, `"--group"`) is accepted verbatim.
- `--prop k=v` writes a clean YAML scalar (no unexpected JSON coercion for strings; explicit `--prop-bool` or JSON stdin for booleans/numbers if needed, or clean scalar parsing consistent with iOS `NoteDocument`).

---

## 5. Unified Response Schema (stdout JSON)

```json
{
  "ok": true,
  "results": [
    { "path": "groceries.md", "status": "applied", "change_id": "8183742340056226345:142" },
    { "path": "groceries/buy-olive-oil/identify-distributors.md", "status": "created", "change_id": "8183742340056226345:143" }
  ]
}
```

- **Success statuses**: `created`, `applied`, `deleted`, `would_create`, `would_apply`, `would_delete` (`--dry-run`).
- **Blocked/error statuses** (exits with code `3` when any entry is blocked; atomic rollback ensures zero partial writes):
  - `locked`: target note (or any note in the atomic tree) has `lock: true`.
  - `forbidden_path`: `.household.json`, `..`, or invalid path.
  - `not_found`: path, section, or item does not exist.
  - `ambiguous`: duplicate item slug or folder/section collision (`candidates: [...]` included).
  - `conflict`: `replace.old` did not match uniquely, unreconciled disk edit (`ProjectionChanged`), or whole-note overwrite/delete failed `SessionBaseline` check (`message` explains why).

---

## 6. Control Socket Wire Additions (`ControlRequest`)

- `ControlRequest::Read { group: Option<String>, path: String, depth: Option<u32>, session_id: Option<String> }`
- `ControlRequest::TreeEdit { group: Option<String>, patches: IndexMap<String, NodePatch>, dry_run: bool, force: bool, session: Option<EditSession>, pace_ms: Option<u64> }`
- Legacy `ControlRequest::Edit` (`version: 1` hash-based) and `ControlRequest::Guarded` (`--manifest` hash-based) are removed in the same wave once all callers and tests migrate.
