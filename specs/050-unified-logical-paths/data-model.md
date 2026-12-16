# Data Model: Unified Logical Paths & Scoped `--force` Options

## 1. `LogicalPath` (`crates/notes-peer/src/logical_path.rs`)

Canonical extensionless slash-prefixed address of a note.

| Field / Method | Type | Semantics |
| --- | --- | --- |
| `0` | `String` | Always starts with `/`; never ends with `/` unless equal to `"/"`. NFC normalized. |
| `parse(raw: &str)` | `Result<LogicalPath>` | Trims whitespace, collapses leading/trailing `/` (`""`, `"/"`, `"///"` -> `"/"`), validates portable Unicode segments (no `..`, no control chars, no `\0`, no `.household.json` / `.settings.json` dotfiles). Does **not** strip `.md` or `README.md`. |
| `is_root(&self)` | `bool` | `self.0 == "/"` |
| `ends_with_md_extension(&self)` | `bool` | Last segment ends with `.md` (ASCII case-insensitive). |
| `parent(&self)` | `Option<LogicalPath>` | `None` for `/`; `Some("/")` for `/a`; `Some("/a")` for `/a/b`. |
| `leaf(&self)` | `Option<&str>` | `None` for `/`; `Some("a")` for `/a`; `Some("workout.md")` for `/projects/workout.md`. |
| `storage_path_for_create(&self)` | `Result<WorkspacePath>` | `/` -> `README.md`; `/a/b` -> `a/b.md`; `/projects/workout.md` -> `projects/workout.md.md`. |
| `comparison_key(&self)` | `String` | Unicode case-fold + NFC of `self.0`. |

## 2. `PathResolver` (`crates/notes-peer/src/logical_path.rs`)

Single-source-of-truth bidirectional mapper constructed from the catalog's existing `WorkspacePath`s.

| Method | Signature | Semantics |
| --- | --- | --- |
| `new(existing: &[WorkspacePath])` | `Self` | Builds case-folded NFC lookup maps for existing storage paths. |
| `logical_for_storage(&self, storage: &WorkspacePath)` | `LogicalPath` | `README.md` -> `/`; `<dir>/README.md` -> `/<dir>` iff `<dir>.md` absent, else `/<dir>/<leaf_stem>`; `<p>.md` -> `/<p>`. |
| `resolve_existing(&self, logical: &LogicalPath)` | `Option<WorkspacePath>` | `/` -> existing root `README.md`; `/<p>` -> existing `<p>.md`, else existing `<p>/README.md`, else `None`. |
| `resolve_for_write(&self, logical: &LogicalPath, exact_case: bool)` | `Result<ResolvedWrite>` | Returns `Existing(WorkspacePath)` if `resolve_existing` matches (respecting `exact_case`), or `Create(WorkspacePath)` using `logical.storage_path_for_create()`. |
| `suggest_hint_for_missing(&self, logical: &LogicalPath)` | `Option<LogicalPath>` | If `logical` ends with `.md` (or `/README.md` / `README.md`), checks whether stripping `.md` (or `/README.md`) resolves to an existing note and returns its canonical `LogicalPath`. |
| `companion_dir_for_storage(&self, storage: &WorkspacePath)` | `String` | `README.md` -> `""`; `<dir>/README.md` -> `<dir>` iff `<dir>.md` absent, else `<dir>/README`; `<p>.md` -> `<p>`. |
| `matches_prefix(&self, storage: &WorkspacePath, prefix: &LogicalPath)` | `bool` | True if `prefix` is `/`, or `logical == prefix`, or `logical` starts with `"{prefix}/"` (case-insensitive NFC). |

## 3. `ForceOption` & `ForceFlags` (`apps/backend/src/force.rs` or `notes_peer`)

| Variant | CLI / JSON name | Scope | Help Microcopy |
| --- | --- | --- | --- |
| `AcceptMdExtension` | `accept-md-extension` | `edit` (create/write) | `Allow creating a note whose logical path ends in .md (stored on disk as <path>.md, e.g. /projects/workout.md -> projects/workout.md.md).` |
| `SkipReadCheck` | `skip-read-check` | `edit` (overwrite/delete) | `Allow whole-note overwrite or delete without a prior 'spiti read' in this session.` |
| `IgnoreHookFilter` | `ignore-hook-filter` | `hooks test` | `Run the hook even when its group, path, or search filter does not match.` |

## 4. UniFFI Surface (`crates/notes-peer/src/ffi.rs`)

Pure functions exposed to Swift (and Kotlin):
- `logical_path_for_storage(storage_path: String, existing_storage_paths: Vec<String>) -> Option<String>`
- `logical_path_map(existing_storage_paths: Vec<String>) -> Vec<LogicalPathMapping>` (batch O(N) mapping `{ storage_path, logical_path, companion_dir }` so iOS sidebar/Quick Open never calls O(N²) per-item FFI!)
- `resolve_logical_note_path(logical_path: String, existing_storage_paths: Vec<String>) -> Option<String>`
- `resolve_markdown_link(raw_target: String, from_storage_path: String, existing_storage_paths: Vec<String>) -> Option<String>` (handles both relative `.md` links and logical `/path1` links!)
