# Feature Specification: Unified Logical Paths & Scoped `--force` Options

**Feature Branch**: `050-unified-logical-paths`  
**Created**: 2026-12-16  
**Status**: Draft  
**Input**: User direction — eliminate path ambivalence across Spiti+ by making logical slash paths (`/`, `/path1`, `/path1/path2`) the single addressing model across CLI, daemon, hooks, and apps, backed by one shared disambiguation module, and replace bare `--force` with explicit named `--force` options plus `--force-help`.

## User Scenarios & Testing *(mandatory)*

### User Story 1 — Deterministic Logical Path Addressing Across All Surfaces (Priority: P1)

As a household member or AI agent interacting with Spiti+ via the CLI, hooks, or apps, I want every note to have a single canonical extensionless logical address (`/`, `/path1`, `/path1/path2`) regardless of whether it is stored on disk as `path1.md` or `path1/README.md`, so that I never have to guess file extensions, hit `ambiguous` errors, or see raw storage filenames leak into outputs.

**Why this priority**: Eliminating path ambivalence is the core problem; every read, write, list, search, hook, and UI navigation depends on one unambiguous addressing model.

**Independent Test**: Create a workspace containing `README.md`, `alpha.md`, `beta/README.md`, and both `gamma.md` and `gamma/README.md`. Query logical addresses, list notes, read each note, and create child notes under `/alpha` and `/beta`; verify every surface resolves identically with zero `ambiguous` errors and zero `.md` or hidden `README.md` paths in outputs.

**Acceptance Scenarios**:

1. **Given** an empty workspace, **When** a user creates `/path1` and `/path1/path2`, **Then** Spiti+ stores them at `path1.md` and `path1/path2.md` (never `path1/README.md`, even if `path1/` already exists), and displays them as `/path1` and `/path1/path2`.
2. **Given** a workspace where `path1/README.md` exists and `path1.md` does not, **When** a user reads, edits, or lists `/path1`, **Then** `/path1` resolves to `path1/README.md` and displays as `/path1`.
3. **Given** a workspace where both `path1.md` and `path1/README.md` exist, **When** a user lists, searches, or reads notes, **Then** `/path1` resolves to `path1.md` and `/path1/README` resolves to `path1/README.md` as an ordinary child note (never an `ambiguous` error).
4. **Given** a workspace where `path1/README.md` existed first and `path1.md` is subsequently introduced (e.g. via external folder sync), **When** the catalog refreshes, **Then** `/path1` deterministically maps to `path1.md` and `path1/README.md` becomes `/path1/README` without data loss or error.
5. **Given** the workspace root `README.md`, **When** a user addresses `/`, **Then** it resolves to `README.md` and displays as `/`.

---

### User Story 2 — Literal `.md` Names Guarded by Named `--force` Options & `--force-help` (Priority: P1)

As an operator managing AI agents using the `spiti` CLI, I want `.md` suffixes on logical paths to be treated literally (never silently stripped as a file extension) while refusing accidental `.md` creation unless explicitly overridden with `--force accept-md-extension`, and I want bare `--force` removed in favor of explicit named `--force` options documented via `--force-help`.

**Why this priority**: Removing bare `--force` and guarding `.md` creation prevents agents from accidentally creating `foo.md.md` files or silently bypassing safety checks.

**Independent Test**: Run `spiti edit /projects/workout.md --title "Workout"` without `--force` and confirm it is rejected with a clear hint; re-run with `--force accept-md-extension` (and via JSON `"force": ["accept-md-extension"]`) and confirm it creates storage file `projects/workout.md.md` with logical path `/projects/workout.md`; run `spiti edit ... --force` (bare) and confirm it is rejected with usage/help pointing to `--force-help`; run `spiti --force-help` and confirm every named force option and its effect is listed.

**Acceptance Scenarios**:

1. **Given** `projects/plan.md` exists (logical path `/projects/plan`), **When** an agent runs `spiti read /projects/plan.md` or `spiti read projects/plan.md`, **Then** the command fails as not found with a self-correcting hint (`did you mean /projects/plan? Spiti paths omit .md`).
2. **Given** `projects/README.md` exists (logical path `/projects`), **When** an agent runs `spiti read projects/README.md`, **Then** the command fails as not found with a self-correcting hint (`did you mean /projects?`).
3. **Given** `/projects/workout.md` does not exist, **When** an agent attempts to create `/projects/workout.md` without `accept-md-extension`, **Then** creation is rejected with an error explaining to omit `.md` or pass `--force accept-md-extension` (or JSON `"force": ["accept-md-extension"]`).
4. **Given** `/projects/workout.md` does not exist, **When** an agent creates `/projects/workout.md` with `--force accept-md-extension` (or JSON `"force": ["accept-md-extension"]`), **Then** Spiti+ creates storage file `projects/workout.md.md` and addresses it as `/projects/workout.md`.
5. **Given** any `spiti` command supporting `--force`, **When** a caller passes bare `--force` with no option name, **Then** the CLI rejects it and points to `--force-help`.
6. **Given** a caller runs `spiti --force-help` (or `spiti <subcommand> --force-help`), **Then** the CLI prints all valid `--force` option names and plain-language descriptions of what each option permits.

---

### User Story 3 — Consistent Path Resolution in Mobile & Desktop Apps + Portable On-Disk Links (Priority: P2)

As a household member using Spiti+ on iPhone, iPad, or Mac while also syncing Markdown files to disk, I want the apps to use the exact same logical-path resolution rules as the CLI (showing both `/path1` and `/path1/README` when both files exist) while continuing to write storage-valid relative `.md` links inside Markdown files on disk.

**Why this priority**: Keeping one shared disambiguation implementation prevents drift between CLI and apps, and keeping on-disk Markdown links portable preserves compatibility with GitHub, Obsidian, and plain editors.

**Independent Test**: In a workspace containing both `path1.md` and `path1/README.md`, open the workspace in iOS/Mac unit tests and verify sidebar tree, Quick Open, and navigation trail display both `/path1` and `/path1/README` without colliding; verify creating a link from one note to another still writes a storage-valid relative `.md` link on disk and resolves both `.md` and extensionless logical links on read.

**Acceptance Scenarios**:

1. **Given** both `path1.md` and `path1/README.md` exist in a workspace, **When** the app builds the sidebar tree and Quick Open list, **Then** `path1.md` represents `/path1` and `path1/README.md` appears as a normal child note `/path1/README` under `/path1`.
2. **Given** a note containing either `[Target](path1/path2.md)` or `[Target](/path1/path2)`, **When** a user follows the link in Spiti+, **Then** both resolve to the same target note.
3. **Given** a user creates a child note or rewrites links during a move in Spiti+, **When** the Markdown file is written to disk, **Then** relative links remain valid `.md` paths for external Markdown tools.

---

### Edge Cases

- **Case-insensitive `README.md`:** `path1/readme.md` or `path1/Readme.md` follows the exact same rule as `path1/README.md` (maps to `/path1` if no `path1.md` exists case-insensitively; otherwise maps to `/path1/README` or preserves case `/path1/readme`).
- **Leading and trailing slashes:** `path1`, `/path1`, and `/path1/` normalize to `/path1`. `/` and `///` normalize to `/`.
- **Nested `README` under a `README`:** If `path1.md`, `path1/README.md`, and `path1/README/child.md` all exist, `/path1/README` is an ordinary note whose children live in `path1/README/`.
- **Creating `/path1/README` when only `path1/README.md` exists (no `path1.md`):** `/path1/README` does not create a duplicate `path1/README.md`; wait — if a user explicitly targets `/path1/README` when `path1.md` does not exist, `path1/README.md` already maps to `/path1`, so `/path1/README` resolves to `path1/README.md` (existing) or creates `path1/README.md` if absent. (Creating `/path1` when `path1/README.md` exists edits `path1/README.md`, never silently creating `path1.md`.)
- **JSON patch `"force"` field:** `edit --json` accepts `"force": ["accept-md-extension", "skip-read-check"]` at the patch-object level or CLI `--force <option>` flags (combining both); unknown force option names fail loudly and suggest `--force-help`.
- **Multiple `--force` flags:** Repeatable (`--force skip-read-check --force accept-md-extension`) and comma-separated (`--force skip-read-check,accept-md-extension`) both work.

## Requirements *(mandatory)*

### Functional Requirements

- **FR-001**: System MUST compute all logical-to-storage and storage-to-logical path disambiguation in a single shared module used by CLI, daemon, hooks, search, and mobile/desktop apps.
- **FR-002**: Canonical logical addresses MUST use a leading `/` and omit the `.md` storage extension (`/` for root `README.md`, `/path1` for `path1.md` or solo `path1/README.md`, `/path1/path2` for `path1/path2.md`).
- **FR-003**: Creating a new note at logical address `/path1` MUST store it at `path1.md` (and `/path1/path2` at `path1/path2.md`), never at `path1/README.md`, even if a `path1/` directory already contains descendants.
- **FR-004**: When `path1/README.md` exists and `path1.md` does not, logical address `/path1` MUST resolve to `path1/README.md` and `path1/README.md` MUST display as `/path1`.
- **FR-005**: When both `path1.md` and `path1/README.md` exist, `/path1` MUST resolve to `path1.md` and `path1/README.md` MUST be addressed and displayed as `/path1/README` as an ordinary child note (never failing as `ambiguous`).
- **FR-006**: Logical path addressing MUST NOT strip `.md` as an extension alias. A logical path ending in `.md` (e.g., `/projects/workout.md`) maps to storage path `projects/workout.md.md`.
- **FR-007**: Creating a note whose logical path ends in `.md` MUST be rejected unless the caller explicitly passes force option `accept-md-extension`.
- **FR-008**: Reading or modifying a non-existent `.md`-suffixed logical path (or `.../README.md`) when the extensionless logical path exists MUST fail with an actionable hint suggesting the canonical logical address.
- **FR-009**: Bare `--force` (without an explicit option name) MUST be removed across the `spiti` CLI and rejected with a message pointing to `--force-help`.
- **FR-010**: The CLI MUST support explicit named `--force <option>` flags (repeatable or comma-separated) and JSON `"force": [...]` arrays, with at minimum `accept-md-extension`, `skip-read-check`, and `ignore-hook-filter`.
- **FR-011**: The CLI MUST provide `--force-help` (globally and on subcommands) listing all valid `--force` option names and clear explanations of what each option permits.
- **FR-012**: On-disk Markdown links written by Spiti+ MUST remain storage-valid relative `.md` paths for external editors, while link resolution in Spiti+ MUST accept both storage-valid `.md` links and logical extensionless links.

### Key Entities

- **LogicalPath**: Canonical extensionless slash-prefixed note address (`/`, `/path1`, `/path1/path2`, `/projects/workout.md`). Never strips `.md` as an extension; treats trailing `.md` as part of the literal note name.
- **StoragePath (`WorkspacePath`)**: Portable NFC `.md` relative file path used in CRDT catalog and on-disk Markdown mirror (`README.md`, `path1.md`, `path1/README.md`, `projects/workout.md.md`).
- **PathResolver / CatalogPathIndex**: Single shared resolver mapping between `LogicalPath` and `WorkspacePath` given the workspace's existing storage paths.
- **ForceOption / ForceSet**: Typed set of explicit safety overrides (`accept-md-extension`, `skip-read-check`, `ignore-hook-filter`), with built-in help metadata for `--force-help`.

## Success Criteria *(mandatory)*

### Measurable Outcomes

- **SC-001**: 100% of storage-to-logical and logical-to-storage disambiguation runs through one shared module, with zero duplicated `isReadme` / `ambiguous` resolution branches in CLI or app layers.
- **SC-002**: Zero `ambiguous` path errors occur when both `path1.md` and `path1/README.md` exist; both `/path1` and `/path1/README` are independently readable, editable, searchable, and visible in CLI and app UI.
- **SC-003**: 100% of CLI outputs (`list`, `read`, `edit`, `properties`, `search`, `hooks`) emit canonical `/`-prefixed logical paths with zero leaked `.md` extensions or hidden `README.md` paths.
- **SC-004**: 100% of accidental `.md` creations without `accept-md-extension` and 100% of bare `--force` invocations are rejected with actionable error messages referencing canonical paths or `--force-help`.
- **SC-005**: All host Rust tests (`tools/bazelw test //...`), formatting checks, iOS guardrails, and iOS/Mac unit tests pass with zero regressions.
