---------------------------- MODULE NotesDrafts ----------------------------
EXTENDS FiniteSets, TLC

\* Formal model of Spiti+ Loro-backed new-note drafts, publish/discard,
\* two-peer CRDT sync + conflict resolution, and local folder projection.
\*
\* Mirrors:
\*   - crates/notes-peer/src/workspace.rs
\*       Catalog::evict_colliding_drafts, Catalog::all_claims
\*   - crates/notes-peer/src/ffi.rs
\*       LocalNotes::create_draft, publish_draft, discard_draft, save_note
\*   - crates/notes-peer/src/folder.rs
\*       FolderProjection::reconcile_notes, resolve_catalog_conflicts_in_doc
\*   - crates/spiti-host/src/write_tx.rs
\*       commit_staged_writes

CONSTANTS
    Peers,         \* e.g. {"p1", "p2"}
    Ids,           \* e.g. {"u1", "u2"} (one note UUID per peer)
    RegularPaths,  \* e.g. {"a.md", "b.md"}
    ConflictPath,  \* e.g. "conflict.md" (disambiguated/evicted path)
    NONE           \* sentinel value

AllPaths == RegularPaths \cup {ConflictPath}

VARIABLES
    exists,         \* [Peers -> [Ids -> BOOLEAN]]
    path,           \* [Peers -> [Ids -> AllPaths \cup {NONE}]]
    isDraft,        \* [Peers -> [Ids -> BOOLEAN]]
    tombstone,      \* [Peers -> [Ids -> BOOLEAN]]
    disk,           \* [Peers -> [AllPaths -> Ids \cup {NONE}]]
    everTombstoned, \* [Peers -> [Ids -> BOOLEAN]]
    everPublished   \* [Ids -> BOOLEAN] (ghost history: whether id was ever published on any peer)

vars == <<exists, path, isDraft, tombstone, disk, everTombstoned, everPublished>>

\* Helper predicates matching crates/notes-peer/src/workspace.rs
IsLive(p, id) == exists[p][id] /\ ~tombstone[p][id]
IsLiveDraft(p, id) == IsLive(p, id) /\ isDraft[p][id]
IsLivePublished(p, id) == IsLive(p, id) /\ ~isDraft[p][id]

PublishedIdsAt(p, k) == { id \in Ids : IsLivePublished(p, id) /\ path[p][id] = k }
DraftIdsAt(p, k) == { id \in Ids : IsLiveDraft(p, id) /\ path[p][id] = k }

\* Deterministic peer-to-UUID ownership so each peer allocates a fresh UUID.
OwnsId(p, id) ==
    (p = "p1" /\ id = "u1") \/ (p = "p2" /\ id = "u2")

Init ==
    /\ exists = [p \in Peers |-> [id \in Ids |-> FALSE]]
    /\ path = [p \in Peers |-> [id \in Ids |-> NONE]]
    /\ isDraft = [p \in Peers |-> [id \in Ids |-> FALSE]]
    /\ tombstone = [p \in Peers |-> [id \in Ids |-> FALSE]]
    /\ disk = [p \in Peers |-> [k \in AllPaths |-> NONE]]
    /\ everTombstoned = [p \in Peers |-> [id \in Ids |-> FALSE]]
    /\ everPublished = [id \in Ids |-> FALSE]

\* LocalNotes::create_draft (crates/notes-peer/src/ffi.rs)
\* Creates a Loro-backed draft on a path not currently claimed by any live note
\* on peer p. Does not write to disk.
CreateDraft(p, id, k) ==
    /\ OwnsId(p, id)
    /\ ~exists[p][id]
    /\ k \in RegularPaths
    /\ PublishedIdsAt(p, k) = {}
    /\ DraftIdsAt(p, k) = {}
    /\ exists' = [exists EXCEPT ![p][id] = TRUE]
    /\ path' = [path EXCEPT ![p][id] = k]
    /\ isDraft' = [isDraft EXCEPT ![p][id] = TRUE]
    /\ tombstone' = tombstone
    /\ disk' = disk
    /\ everTombstoned' = everTombstoned
    /\ everPublished' = everPublished

\* LocalNotes::save_note / commit_staged_writes (ffi.rs, write_tx.rs)
\* Writes a live published note at k and calls Catalog::evict_colliding_drafts,
\* which moves any colliding draft to ConflictPath (never tombstoning it).
SavePublished(p, id, k) ==
    /\ OwnsId(p, id)
    /\ ~exists[p][id]
    /\ k \in RegularPaths
    /\ PublishedIdsAt(p, k) = {}
    /\ LET evicted == DraftIdsAt(p, k)
       IN /\ exists' = [exists EXCEPT ![p][id] = TRUE]
          /\ path' = [path EXCEPT ![p] =
                [j \in Ids |->
                    IF j = id THEN k
                    ELSE IF j \in evicted THEN ConflictPath
                    ELSE path[p][j]]]
          /\ isDraft' = [isDraft EXCEPT ![p][id] = FALSE]
          /\ tombstone' = tombstone
          /\ everTombstoned' = everTombstoned
          /\ everPublished' = [everPublished EXCEPT ![id] = TRUE]
          /\ disk' = disk

\* LocalNotes::publish_draft (crates/notes-peer/src/ffi.rs)
\* Strictly requires IsLiveDraft(p, id). Clears isDraft, optionally renames to target
\* (when target is free of live published notes), and moves any other colliding draft
\* via evict_colliding_drafts.
PublishDraft(p, id, target) ==
    /\ IsLiveDraft(p, id)
    /\ target \in RegularPaths
    /\ PublishedIdsAt(p, target) = {}
    /\ LET evicted == { j \in DraftIdsAt(p, target) : j # id }
       IN /\ exists' = exists
          /\ path' = [path EXCEPT ![p] =
                [j \in Ids |->
                    IF j = id THEN target
                    ELSE IF j \in evicted THEN ConflictPath
                    ELSE path[p][j]]]
          /\ isDraft' = [isDraft EXCEPT ![p][id] = FALSE]
          /\ tombstone' = tombstone
          /\ everTombstoned' = everTombstoned
          /\ everPublished' = [everPublished EXCEPT ![id] = TRUE]
          /\ disk' = disk

\* LocalNotes::discard_draft (crates/notes-peer/src/ffi.rs)
\* Strictly tombstones draft id only; never touches any published note.
DiscardDraft(p, id) ==
    /\ IsLiveDraft(p, id)
    /\ exists' = exists
    /\ path' = path
    /\ isDraft' = isDraft
    /\ tombstone' = [tombstone EXCEPT ![p][id] = TRUE]
    /\ everTombstoned' = [everTombstoned EXCEPT ![p][id] = TRUE]
    /\ everPublished' = everPublished
    /\ disk' = disk

\* P2P Loro CRDT sync + resolve_catalog_conflicts_in_doc (folder.rs)
\* Merges src into dst:
\*   - exists: union
\*   - tombstone: monotonic OR (tombstone wins)
\*   - isDraft: published wins once published on either peer
\*   - path: prefer published peer's path if one published, else src if newly learned
\* Then runs resolve_catalog_conflicts_in_doc using Catalog::all_claims order
\* (published notes sort before drafts; within the same class, u1 sorts before u2):
\*   - Losing entry is moved to ConflictPath (never tombstoned).
SyncMerge(src, dst) ==
    /\ src # dst
    /\ LET mExists == [id \in Ids |-> exists[dst][id] \/ exists[src][id]]
           mTomb   == [id \in Ids |-> tombstone[dst][id] \/ tombstone[src][id]]
           mDraft  == [id \in Ids |->
                        IF ~exists[dst][id] THEN isDraft[src][id]
                        ELSE IF ~exists[src][id] THEN isDraft[dst][id]
                        ELSE isDraft[dst][id] /\ isDraft[src][id]]
           mPath0  == [id \in Ids |->
                        IF ~exists[dst][id] THEN path[src][id]
                        ELSE IF ~exists[src][id] THEN path[dst][id]
                        ELSE IF ~isDraft[src][id] /\ isDraft[dst][id] THEN path[src][id]
                        ELSE path[dst][id]]
           live(id)    == mExists[id] /\ ~mTomb[id]
           livePub(id) == live(id) /\ ~mDraft[id]
           liveDrf(id) == live(id) /\ mDraft[id]
           samePath    == live("u1") /\ live("u2") /\ mPath0["u1"] = mPath0["u2"]
           \* Published-before-draft priority from Catalog::all_claims; u1 < u2 tie-break.
           loser ==
                IF ~samePath THEN NONE
                ELSE IF livePub("u1") /\ liveDrf("u2") THEN "u2"
                ELSE IF livePub("u2") /\ liveDrf("u1") THEN "u1"
                ELSE "u2"
           mPath == [id \in Ids |->
                        IF id = loser THEN ConflictPath ELSE mPath0[id]]
       IN /\ exists' = [exists EXCEPT ![dst] = mExists]
          /\ path' = [path EXCEPT ![dst] = mPath]
          /\ isDraft' = [isDraft EXCEPT ![dst] = mDraft]
          /\ tombstone' = [tombstone EXCEPT ![dst] = mTomb]
          /\ everTombstoned' = [everTombstoned EXCEPT ![dst] =
                [id \in Ids |-> everTombstoned[dst][id] \/ mTomb[id]]]
          /\ everPublished' = everPublished
          /\ disk' = disk

\* FolderProjection::reconcile_notes (crates/notes-peer/src/folder.rs)
\* Projects ONLY live non-draft notes to disk[p].
ReconcileFolder(p) ==
    /\ LET nextDisk == [k \in AllPaths |->
            IF \E id \in Ids : IsLivePublished(p, id) /\ path[p][id] = k
            THEN CHOOSE id \in Ids : IsLivePublished(p, id) /\ path[p][id] = k
            ELSE NONE]
       IN /\ disk[p] # nextDisk
          /\ disk' = [disk EXCEPT ![p] = nextDisk]
          /\ UNCHANGED <<exists, path, isDraft, tombstone, everTombstoned, everPublished>>

\* Explicit stutter action so terminal states do not fail deadlock checks.
Stutter ==
    UNCHANGED vars

Next ==
    \/ \E p \in Peers, id \in Ids, k \in RegularPaths : CreateDraft(p, id, k)
    \/ \E p \in Peers, id \in Ids, k \in RegularPaths : SavePublished(p, id, k)
    \/ \E p \in Peers, id \in Ids, target \in RegularPaths : PublishDraft(p, id, target)
    \/ \E p \in Peers, id \in Ids : DiscardDraft(p, id)
    \/ \E src \in Peers, dst \in Peers : SyncMerge(src, dst)
    \/ \E p \in Peers : ReconcileFolder(p)
    \/ Stutter

Spec == Init /\ [][Next]_vars

\* ---- Invariants ----

\* 1. An unpublished draft is never projected to the local folder on disk.
NoDraftOnDisk ==
    \A p \in Peers, k \in AllPaths :
        disk[p][k] # NONE => ~isDraft[p][disk[p][k]]

\* 2. No peer ever leaves a live published note and a live draft claiming the same path.
NoPublishedDraftPathCollision ==
    \A p \in Peers, k \in AllPaths :
        ~(PublishedIdsAt(p, k) # {} /\ DraftIdsAt(p, k) # {})

\* 3. No peer ever has two distinct live published notes at the same path.
UniquePublishedPaths ==
    \A p \in Peers, i \in Ids, j \in Ids :
        (IsLivePublished(p, i) /\ IsLivePublished(p, j) /\ path[p][i] = path[p][j]) => i = j

\* 4. Tombstones are monotonic: once tombstoned on a peer, a UUID never resurrects.
TombstonesMonotonic ==
    \A p \in Peers, id \in Ids :
        everTombstoned[p][id] => tombstone[p][id]

\* 5. A published note is never moved to ConflictPath because of a draft;
\*    if u2 is published at ConflictPath, u1 must have been published (never still a draft-only note).
NoConflictRenameFromDraft ==
    \A p \in Peers :
        (IsLivePublished(p, "u2") /\ path[p]["u2"] = ConflictPath)
            => everPublished["u1"]

=============================================================================
