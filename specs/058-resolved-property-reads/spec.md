# Feature Specification: Resolved property reads and note selection

**Feature Branch**: `feat/resolved-property-reads`

**Status**: Approved intent, implementation in progress

## User scenarios

### US1. Discover active files and open known archived paths

A user searching, listing, navigating, or filtering a workspace sees only active files. Archiving a parent removes its descendants from discovery. A direct read of an exact known path can still open that note, including an archived descendant. Discovery must exclude archived candidates before counts, ordering, limits, and recursive result expansion. A restricted query cannot reopen an archived note.

### US2. Query the same properties across entry points

A user sees the same resolved typed value for a note in property reads, Views, sorting, and hooks. History supplies read-only creator/updater and timestamps, the Markdown owner supplies authored properties, and enabled plugins and live producers supply declared properties. Equal member names do not identify the same person. A missing creator stays missing. An unavailable required source produces an explicit outcome rather than a misleading match. Invalid saved Views fail at execution and never trigger a hook. A Notes query tests each returned file’s own properties. Todo rows can use properties from a linked active note as part of the row projection.

### US3. Read the newest matching note

The user can select “newest note I created in Personal” with concise CLI flags or express the same Notes query with a full View. Paths are ordered and limited after filtering. A body returned for a selection belongs to the revision selected in the same snapshot. A rename or path reuse cannot substitute a different note.

## Requirements

- **FR-001** The workspace file-reading boundary owns active discovery and exact-path access. Effective archive includes inherited state. Spec 046's collection Include/Only behavior is superseded.
- **FR-002** Discovery excludes archived paths even for prefix and recursive reads, sort-only lists, named or inline Views, and hook candidates. A named View is only a definition read.
- **FR-003** Resolve typed property reads once per snapshot with source ownership and existing precedence. Compare memberships by bound identity. Preserve source-specific mutation routes and revision checks.
- **FR-004** Query input adapters compose existing View filters, sorts, limits and relative evaluation context. A named View must parse strictly and honor inherited settings before overrides.
- **FR-005** A single-result body read returns the selected immutable revision. Empty and ambiguous results are distinguishable.
- **FR-006** Archived file contents, sync and direct access remain intact. Verification uses disposable workspaces.

## Success criteria

- One fixture exercises an archived folder and descendants through bare and queried list, native discovery, Views, hooks, and exact read.
- One shared fixture exercises distinct members with the same name, an attributed and unattributed creator, conflict with authored data, and unavailable providers.
- Equivalent flag, named View and JSON queries produce the same ordered active matches with the same context.
- A malformed View yields an error, a derived View preserves its inherited order and limit, and a selected body survives a synthetic rename and old-path reuse.
