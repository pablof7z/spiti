# Contract: Logical Paths, `--force`, and `--force-help`

## 1. CLI Path Outputs (Canonical)

Every CLI command emits `/`-prefixed logical paths computed via `PathResolver::logical_for_storage`:
- `spiti list [PREFIX]`: outputs `/`, `/path1`, `/path1/path2`, and (when both `path1.md` and `path1/README.md` exist) `/path1` and `/path1/README`.
- `spiti read <PATH> [--json]`: `path` field in JSON and error messages uses `/path1`.
- `spiti edit <PATH> ...` / `spiti edit --json`: keys and receipts use `/path1`.
- `spiti properties <list|get|set|unset> <PATH>`: `path` field uses `/path1`.
- `spiti search ...`: `matchingNotePaths`, `entries[].path`, `todoGroups[].path`, `calendarItems[].path` all use `/path1`.
- `spiti hooks test` / `spiti hooks log`: `path` uses `/path1`.

## 2. CLI Path Inputs

- Leading `/` is optional on input (`path1` and `/path1` both normalize to `/path1`; `/` and `///` normalize to `/`).
- Trailing `/` is stripped (`path1/` -> `/path1`).
- `.md` is **never** stripped as an extension alias:
  - **Read / Properties / Search / Hooks**: If `/projects/plan.md` does not exist (no `projects/plan.md.md`), check `PathResolver::suggest_hint_for_missing`. If `/projects/plan` exists, fail with:
    `note not found: /projects/plan.md (did you mean /projects/plan? Spiti paths omit .md)`
    Similarly for `/projects/README.md` when `/projects` exists:
    `note not found: /projects/README.md (did you mean /projects? Spiti paths omit .md)`
  - **Create (`edit` targeting a non-existent path ending in `.md`)**:
    - Without `accept-md-extension`: fail/block with:
      `path "/projects/workout.md" ends in ".md"; omit ".md" to target "/projects/workout", or pass --force accept-md-extension (or JSON "force": ["accept-md-extension"]) to create a note literally named "workout.md" (stored as "projects/workout.md.md"). Run "spiti --force-help" for all force options.`
    - With `accept-md-extension`: create `projects/workout.md.md` and report logical path `/projects/workout.md`.
  - **Existing note whose literal name ends in `.md`** (`projects/workout.md.md` already exists):
    - Reading or editing `/projects/workout.md` succeeds without needing `accept-md-extension` (the guard is at creation time).

## 3. `--force` and `--force-help` Contract

- **Bare `--force` is REMOVED.** Passing `--force` with no value, or `--force` followed by another flag (`--force --dry-run`), exits non-zero with:
  `--force requires an explicit option name (e.g. --force skip-read-check). Run "spiti --force-help" to list all force options.`
- **Supported syntax:**
  - `--force <option>` (repeatable)
  - `--force=<option>`
  - `--force <opt1>,<opt2>`
  - In `edit --json` per-patch object:
    ```json
    {
      "/projects/workout.md": {
        "title": "Workout",
        "force": ["accept-md-extension"]
      }
    }
    ```
  - CLI `--force` flags and per-patch JSON `"force"` arrays are unioned.
- **Unknown force option:** Exits non-zero with:
  `unknown --force option "<val>". Run "spiti --force-help" to list all valid options.`
- **`--force-help`:** Recognized globally (`spiti --force-help`) and on any subcommand (`spiti edit --force-help`, `spiti hooks test --force-help`). Prints:
  ```text
  Available --force options (pass as --force <option>, repeatable or comma-separated, or JSON "force": ["<option>"]):

    accept-md-extension   Allow creating a note whose logical path ends in .md
                          (stored on disk as <path>.md, e.g. /projects/workout.md -> projects/workout.md.md).
    skip-read-check       Allow whole-note overwrite or delete without a prior `spiti read` in this session.
    ignore-hook-filter    Run `spiti hooks test` even when the hook's filter does not match.
  ```

## 4. Control Socket RPC Contract

`ControlRequest::TreeEdit`:
```rust
TreeEdit {
    group: Option<String>,
    patches: OrderedPatches,
    dry_run: bool,
    #[serde(default)]
    force: Vec<ForceOption>,
    #[serde(default)]
    session: Option<SessionAttribution>,
    #[serde(default)]
    baseline_session_id: Option<String>,
}
```
`NodePatch`:
```rust
#[serde(default)]
pub force: Vec<ForceOption>,
```
