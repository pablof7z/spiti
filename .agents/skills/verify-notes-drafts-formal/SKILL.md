---
name: verify-notes-drafts-formal
description: "Formally verify Spiti+ Loro-backed new-note drafts, publish/discard, two-peer CRDT sync conflict resolution, and local folder projection with TLA+ and TLC. Use when changing draft creation, publishing, discarding, catalog conflict resolution, or folder projection."
---

# Verify Loro Drafts, Sync, and Folder Projection (TLA+ / TLC)

Exhaustively model-checks all concurrent interleavings of draft creation, publishing, discarding, two-peer Loro CRDT sync with catalog conflict resolution, and local folder projection.

## Why TLA+ and TLC

The hardest bugs in Spiti+ drafts are interleavings across two peers and disk projection (for example, a draft colliding with a published note during P2P sync, or a stale draft leaking into the local folder). Unit tests cover the sequences someone thought to write; TLC checks every reachable ordering within the model's bounds in ~1 second using Java (`tla2tools.jar`).

## Covered Code and Sync Record

Last confirmed true to the code on branch `fix/loro-drafts-interrogate` (base `4aa2ea93`, updated with the Loro drafts interrogate fixes). Move this sync reference forward only after confirming the TLA+ actions still match the code below.

| File | Functions / Logic | Modeled Action |
| --- | --- | --- |
| `crates/notes-peer/src/ffi.rs` | `LocalNotes::create_draft` | `CreateDraft` |
| `crates/notes-peer/src/ffi.rs` | `LocalNotes::publish_draft` (strict `is_draft` guard + `evict_colliding_drafts`) | `PublishDraft` |
| `crates/notes-peer/src/ffi.rs` | `LocalNotes::discard_draft` (draft-only tombstone) | `DiscardDraft` |
| `crates/notes-peer/src/ffi.rs`, `crates/spiti-host/src/write_tx.rs` | `LocalNotes::save_note`, `commit_staged_writes` (`evict_colliding_drafts`) | `SavePublished` |
| `crates/notes-peer/src/workspace.rs`, `crates/notes-peer/src/folder.rs` | `Catalog::all_claims`, `Catalog::evict_colliding_drafts`, `resolve_catalog_conflicts_in_doc` | `SyncMerge` |
| `crates/notes-peer/src/folder.rs` | `FolderProjection::reconcile_notes` | `ReconcileFolder` |

If your diff touches any of those files or functions, run this check before landing.

## Properties Verified

1. **`NoDraftOnDisk`** — An unpublished draft is never projected to the local synced folder on disk.
   *Harm prevented:* Half-typed drafts polluting the user's folder or overwriting real Markdown files.
2. **`NoPublishedDraftPathCollision`** — No peer ever leaves a live published note and a live draft claiming the same path.
   *Harm prevented:* `PathResolver`, `FileCatalog::exact`, or `publish_draft` hijacking a published note or hiding a draft.
3. **`UniquePublishedPaths`** — No peer ever holds two distinct live published notes at the same path after conflict resolution.
   *Harm prevented:* Ambiguous path lookup and non-deterministic disk projection.
4. **`TombstonesMonotonic`** — Once a note UUID is tombstoned on a peer, it never resurrects.
   *Harm prevented:* Discarded drafts or deleted notes coming back after P2P sync.
5. **`NoConflictRenameFromDraft`** — A published note is never moved to a conflict path because of an unpublished draft (only another published note can cause a published conflict copy).
   *Harm prevented:* A draft on another device silently renaming a real published note to `*-conflict-*.md`.

## Bounds and What Is Left Out

- **Bounds:** 2 peers (`p1`, `p2`), 2 note UUIDs (`u1`, `u2`, one owned per peer), 2 regular paths (`a.md`, `b.md`), 1 disambiguated conflict path (`conflict.md`). Checks 10,177 distinct states (54,618 generated, max depth 13) in ~1 second.
- **Left out:** Body text CRDT merging inside `note/<uuid>`, attachment assets, archive ancestry, case-folding edge cases, and multi-hop 3+ peer sync topologies. Those remain covered by Rust unit/integration tests.

## How to Run

1. Run the model checker:

```sh
formal/notes-drafts/check.sh
```

2. Read every result (both counterexamples and passing state graphs) using the `/statechart` skill against `formal/notes-drafts/NotesDrafts.tla`, `formal/notes-drafts/NotesDrafts.cfg`, and `formal/notes-drafts/view.mjs`.

## Reading Failures: Real Bug vs. Model Drift

- **If TLC reports an invariant violation:** Replay the shortest counterexample step-by-step against the real Rust code (write a Rust test mirroring the exact sequence of actions).
  - If the Rust code reproduces the broken invariant, you found a **real bug** — fix the code, never weaken the invariant.
  - If the Rust code prevents one of the model's transitions (for example, an extra guard was added in Rust that is missing in `NotesDrafts.tla`), update `NotesDrafts.tla` to match the real atomic step and re-run `formal/notes-drafts/check.sh`.
- **When you intentionally change draft/sync/projection behavior:** Update the matching action in `formal/notes-drafts/NotesDrafts.tla`, verify `formal/notes-drafts/check.sh` passes, prove the invariants still catch a scratch break, and update the sync record above.
