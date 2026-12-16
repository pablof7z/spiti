# Research: Unified Logical Paths & Scoped `--force` Options

## Decision 1: Single Disambiguation Module in `crates/notes-peer`

- **Decision**: Implement `LogicalPath` and `PathResolver` in `crates/notes-peer/src/logical_path.rs` (re-exported from `notes_peer`), and expose the minimal functions over UniFFI in `crates/notes-peer/src/ffi.rs` (`resolve_logical_path`, `logical_path_for_storage`, `logical_paths_for_catalog`, `companion_dir_for_storage`).
- **Rationale**: `crates/notes-peer` is already the single shared core compiled into the Rust daemon/CLI (`apps/backend`), iOS/Mac (`NotesPeer` XCFramework via `build-notes-peer.sh`), and Android (`libnotes_peer.so`). Putting disambiguation in `notes-peer` eliminates drift between `apps/backend/src/cli_path.rs` and `apps/ios/Spiti/WorkspacePath.swift`, `WorkspaceSidebarTree.swift`, `QuickOpenModel.swift`, and `LayeredSettings.swift`.
- **Alternatives considered**:
  - Keeping separate Rust and Swift implementations: Rejected because Pablo explicitly requires ALL code to compute disambiguation in a single place.
  - Exposing stateful catalog handles across UniFFI: Unnecessary overhead; passing `&[String]` / `Vec<String>` (or a single batch call `logical_paths_for_catalog(storage_paths) -> Vec<LogicalPathEntry>`) is pure, fast, and trivially testable.

## Decision 2: Total Bijection Between Storage and Logical Paths

- **Decision**:
  - Root `README.md` (case-insensitive) <-> `/`.
  - Any non-root `X.md` where leaf != `README.md` (case-insensitive) -> `/X`.
  - Any non-root `D/README.md` (case-insensitive):
    - If `D.md` does NOT exist in the catalog (case-insensitive NFC comparison key) -> `/D`.
    - If `D.md` DOES exist in the catalog -> `/D/README` (preserving the file's actual leaf stem, e.g. `README` or `readme`, treated as an ordinary child note of `/D`).
  - Reverse lookup for `/P`:
    - If `P` is empty (`/`) -> existing root `README.md` (or `"README.md"` on create).
    - Otherwise check `P.md` first (case-insensitive match in catalog; exact-case preserved on create/guarded edit).
    - If `P.md` does not exist, check `P/README.md` (case-insensitive match in catalog).
    - If neither exists, creation target is ALWAYS `P.md` (never `P/README.md`, even if `P/` has children).
- **Rationale**: Total, deterministic, zero `ambiguous` errors, and KISS: if `path1.md` is later added externally next to `path1/README.md`, `/path1` deterministically becomes `path1.md` and `path1/README.md` surfaces as `/path1/README`.
- **Edge case checked**: What if `path1/README.md` exists (no `path1.md`) and someone addresses `/path1/README`?
  - Reverse lookup checks `path1/README.md` first — it exists! So `/path1/README` resolves to `path1/README.md` (does not create a broken duplicate), while its canonical display path remains `/path1` unless `path1.md` also exists.
  - Wait: what if `path1/README.md` does NOT exist and someone creates `/path1/README`? That creates `path1/README.md` (since `P = "path1/README"` -> `P.md = "path1/README.md"`). That's completely consistent because `P + ".md"` IS `path1/README.md`!

## Decision 3: Literal `.md` Paths & Scoped `--force` Options (No Bare `--force`)

- **Decision**:
  - Never strip `.md` as an extension alias in `LogicalPath::parse`. If a caller passes `/projects/workout.md`, the logical path is literally `/projects/workout.md`, whose storage path is `projects/workout.md.md`.
  - Creating a new note whose logical path ends in `.md` (case-insensitive) requires force option `accept-md-extension`.
  - Reading/editing a non-existent `.md`-ending path checks if stripping `.md` (or stripping `/README.md` / `README.md`) matches an existing logical path and returns a self-correcting error (`did you mean /projects/plan? Spiti paths omit .md`).
  - Remove bare `--force` completely. `--force` MUST take an explicit option value (`--force <opt>`, `--force=<opt>`, comma-separated `--force a,b`, or repeated `--force a --force b`).
  - In `edit --json`, accept `"force": ["accept-md-extension", ...]` both as a top-level field on a per-patch object (or envelope) AND via CLI `--force <opt>` flags; merge them.
  - Named force options:
    - `accept-md-extension`: Allow creating a note whose logical path ends in `.md` (stored on disk as `<path>.md`, e.g., `/projects/workout.md` → `projects/workout.md.md`).
    - `skip-read-check`: Allow whole-note overwrite or delete without a prior `spiti read` in this session.
    - `ignore-hook-filter`: Execute `spiti hooks test` even when the hook's filter does not match.
  - Provide `--force-help` both globally (`spiti --force-help`) and on any subcommand (`spiti edit --force-help`, `spiti hooks test --force-help`).
- **Rationale**: Prevents accidental `foo.md.md` creation and eliminates the blunt boolean `--force` hammer.

## Decision 4: Control Socket & JSON Patch Wire Compatibility

- **Decision**:
  - Update `ControlRequest::TreeEdit` from `force: bool` to `force: Vec<ForceOption>` (or `ForceFlags` serialized as array of kebab-case strings, with `#[serde(default)]`).
  - Update `NodePatch` to accept optional `force: Vec<ForceOption>` so `spiti edit --json` callers can specify `{"/projects/workout.md": {"title": "Workout", "force": ["accept-md-extension"]}}` directly in JSON as Pablo requested (`force: ["accept-md-extension"]`).
  - Reject bare `--force` in CLI arg parsing (e.g., if `--force` is at end of args or followed by another `--flag` or unknown option name) with an error pointing to `--force-help`.
- **Rationale**: Both CLI and daemon live in the same binary (`spiti` / `spitid`) and are deployed together on Mac and Kind2.

## Decision 5: iOS / Mac Integration Scope

- **Decision**:
  - Keep internal iOS storage paths (`WorkspaceStore`, `WorkspaceIndex`, CRDT rooms) as storage `WorkspacePath` strings (so CRDT rooms, file sync, and on-disk Markdown links remain 100% compatible), while routing **all** logical-path / `README.md` disambiguation in `WorkspacePath.swift`, `WorkspaceSidebarTree.swift`, `QuickOpenModel.swift`, `LayeredSettings.swift`, and `WorkspaceScope.swift` through the UniFFI functions from `crates/notes-peer/src/ffi.rs`.
  - Rebuild `NotesPeer` UniFFI Swift bindings + XCFramework via `apps/ios/scripts/build-notes-peer.sh` (or verify how `build-notes-peer.sh` works for simulator + Mac Catalyst + iOS device) so Swift compiles against the new FFI functions.
- **Rationale**: Minimizes blast radius on CRDT/disk sync while achieving 100% single-source-of-truth disambiguation across Rust and Swift.
