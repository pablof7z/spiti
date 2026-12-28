use std::collections::{BTreeMap, HashMap, HashSet};
use std::time::{SystemTime, UNIX_EPOCH};

use anyhow::{Result, ensure};
use loro::{LoroValue, VersionVector};
use notes_peer::{
    checkpoint::{CheckpointStore, FileProjection, RoomCheckpoint, RoomStore},
    folder::{FolderProjection, PreparedAsset, prepare_blob_asset},
    markdown::MarkdownRoot,
    workspace::{CATALOG_ROOM, Catalog, CatalogEntry},
    workspace_path::{AssetPath, WorkspacePath},
};
use uuid::Uuid;

use super::{
    CommitOptions, sha256_hex,
    splice::{LocatedReplacement, NoteEdit, NoteSplice, edit_target, editor_body},
    validate::{CommittedWrite, StagedWrite, validate_agent_membership},
};

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

struct ResolvedCommitActor {
    loro_peer_id: Option<u64>,
    default_creator_npub: Option<String>,
}

struct MoveMatchMaps {
    moved_old_keys: HashSet<String>,
    moved_doc_by_new_key: HashMap<String, Uuid>,
    implicit_doc_by_new_key: HashMap<String, Uuid>,
    implicit_new_path_by_doc: HashMap<Uuid, WorkspacePath>,
}

struct CommitCollector {
    owned_checkpoints: Vec<(String, RoomCheckpoint)>,
    projections: Vec<FileProjection>,
    results: Vec<CommittedWrite>,
    disk_deletes: Vec<(WorkspacePath, Option<blake3::Hash>)>,
    tombstoned_docs: HashSet<Uuid>,
}

impl CommitCollector {
    fn new() -> Self {
        Self {
            owned_checkpoints: Vec::new(),
            projections: Vec::new(),
            results: Vec::new(),
            disk_deletes: Vec::new(),
            tombstoned_docs: HashSet::new(),
        }
    }
}

/// Commits all staged note creates/updates/deletes atomically in a single SQLite transaction,
/// projects them to disk, and advances per-session read baselines.
pub(crate) fn commit_staged_writes(
    store: &mut CheckpointStore,
    files: &MarkdownRoot,
    writes: &[StagedWrite<'_>],
    options: &CommitOptions<'_>,
) -> Result<Vec<CommittedWrite>> {
    if writes.is_empty() && options.attachment.is_none() {
        return Ok(Vec::new());
    }

    let prepared_asset = prepare_attachment(store, files, options.attachment)?;
    let actor = resolve_commit_actor(store, options.actor_npub)?;
    let ts = now_ms();

    let catalog_doc = store.load(CATALOG_ROOM)?;
    let mut catalog = Catalog::load(&catalog_doc.document)?;
    evict_colliding_drafts(&mut catalog, &catalog_doc, writes, options)?;
    let claims = catalog.claims();

    let mut collector = CommitCollector::new();
    let moves = plan_and_stage_moves(
        store,
        &mut catalog,
        &catalog_doc,
        &claims,
        writes,
        options,
        &mut collector,
    )?;

    apply_deletes(
        store,
        &mut catalog,
        &catalog_doc,
        &claims,
        writes,
        &moves,
        options.commit_message,
        &mut collector,
    )?;

    apply_upserts(
        store,
        &mut catalog,
        &catalog_doc,
        &claims,
        writes,
        &moves,
        &actor,
        ts,
        options.commit_message,
        &mut collector,
    )?;

    persist_and_project(
        store,
        files,
        &catalog_doc,
        &prepared_asset,
        options.attachment,
        writes,
        options.session_id,
        ts,
        &collector,
    )?;

    Ok(collector.results)
}

fn prepare_attachment(
    store: &mut CheckpointStore,
    files: &MarkdownRoot,
    attachment: Option<(&AssetPath, &[u8])>,
) -> Result<Option<PreparedAsset>> {
    attachment
        .map(|(path, bytes)| {
            files.validate_writable_asset_path(path)?;
            let expected_hash = blake3::hash(bytes);
            ensure!(
                files
                    .fingerprint_asset(path)?
                    .is_none_or(|(existing, _)| existing == expected_hash),
                "asset path is occupied by a different file"
            );
            let mut cursor = std::io::Cursor::new(bytes);
            let (hash, byte_len) = store.blob_store().ingest_reader(&mut cursor)?;
            prepare_blob_asset(store, path, hash, byte_len)
        })
        .transpose()
}

fn resolve_commit_actor(
    store: &mut CheckpointStore,
    actor_npub: Option<&str>,
) -> Result<ResolvedCommitActor> {
    let canonical_actor_npub = actor_npub
        .map(|raw| {
            notes_peer::nostr_identity::normalize_npub(raw)
                .ok_or_else(|| anyhow::anyhow!("invalid agent npub"))
        })
        .transpose()?;
    let loro_peer_id = if let Some(ref npub) = canonical_actor_npub {
        validate_agent_membership(store, npub)?;
        let peer_id = store.agent_loro_peer_id(npub)?;
        let _ = notes_peer::group::register_loro_peer_for_npub(store, peer_id, npub)?;
        Some(peer_id)
    } else {
        None
    };
    let default_creator_npub = if canonical_actor_npub.is_some() {
        canonical_actor_npub
    } else {
        store
            .setting("nostr_nsec")?
            .and_then(|bytes| std::str::from_utf8(&bytes).ok().map(str::to_owned))
            .and_then(|s| notes_peer::nostr_identity::NostrKeypair::from_nsec(&s).ok())
            .map(|kp| kp.npub())
    };
    Ok(ResolvedCommitActor {
        loro_peer_id,
        default_creator_npub,
    })
}

fn evict_colliding_drafts(
    catalog: &mut Catalog,
    catalog_doc: &RoomCheckpoint,
    writes: &[StagedWrite<'_>],
    options: &CommitOptions<'_>,
) -> Result<()> {
    let mut claimed_keys: HashSet<String> = writes
        .iter()
        .filter(|w| w.current.is_some())
        .map(|w| w.path.comparison_key())
        .collect();
    for (_, new_p) in options.moved_pairs {
        claimed_keys.insert(new_p.comparison_key());
    }
    let _ = catalog.evict_colliding_drafts(
        &catalog_doc.document,
        &claimed_keys,
        options.commit_message,
    )?;
    Ok(())
}

fn plan_and_stage_moves(
    store: &CheckpointStore,
    catalog: &mut Catalog,
    catalog_doc: &RoomCheckpoint,
    claims: &BTreeMap<String, Vec<CatalogEntry>>,
    writes: &[StagedWrite<'_>],
    options: &CommitOptions<'_>,
    collector: &mut CommitCollector,
) -> Result<MoveMatchMaps> {
    let mut moved_old_keys = HashSet::new();
    let mut moved_doc_by_new_key = HashMap::new();
    for (old_p, new_p) in options.moved_pairs {
        let old_key = old_p.comparison_key();
        if let Some(doc_id) = claims
            .get(&old_key)
            .and_then(|entries| entries.first())
            .map(|e| e.document)
        {
            catalog.move_path(&catalog_doc.document, doc_id, new_p, options.commit_message)?;
            moved_old_keys.insert(old_key);
            moved_doc_by_new_key.insert(new_p.comparison_key(), doc_id);
            let old_room = format!("note/{doc_id}");
            let old_expected = store
                .projection(&old_room)?
                .and_then(|p| p.expected)
                .and_then(|hex| blake3::Hash::from_hex(&hex).ok());
            collector.disk_deletes.push((old_p.clone(), old_expected));
        }
    }

    // Pair non-explicit deletes with newly created writes in the same atomic batch using
    // `notes-peer`'s shared move matcher so `Catalog::move_path` preserves UUID, edit history,
    // `created_at_ms`, `created_by`, and sibling `plugin/<note_uuid>` sidecar data in place.
    let mut non_moved_delete_keys = HashSet::new();
    let mut delete_candidates = Vec::new();
    for write in writes.iter().filter(|w| w.current.is_none()) {
        let key = write.path.comparison_key();
        if moved_old_keys.contains(&key) {
            continue;
        }
        if let Some(entry) = claims.get(&key).and_then(|entries| entries.first()) {
            non_moved_delete_keys.insert(key);
            let room = format!("note/{}", entry.document);
            let content_hash = store
                .load(&room)
                .ok()
                .map(|cp| sha256_hex(&cp.document.get_text("content").to_string()))
                .unwrap_or_default();
            delete_candidates.push(notes_peer::workspace_ops::DeletedNoteMoveCandidate {
                document: entry.document,
                path: entry.path.clone(),
                content_hash,
            });
        }
    }

    let mut implicit_doc_by_new_key = HashMap::new();
    let mut implicit_new_path_by_doc = HashMap::new();
    if !delete_candidates.is_empty() {
        let mut seen_new_keys = HashSet::new();
        let mut new_writes = Vec::new();
        for write in writes.iter().filter(|w| w.current.is_some()) {
            let key = write.path.comparison_key();
            let is_new_target = !moved_doc_by_new_key.contains_key(&key)
                && (!claims.contains_key(&key) || non_moved_delete_keys.contains(&key));
            if is_new_target && seen_new_keys.insert(key) {
                let text = write.current.expect("filtered to Some");
                new_writes.push((write.path.clone(), sha256_hex(text)));
            }
        }
        let matched =
            notes_peer::workspace_ops::match_implicit_note_moves(&delete_candidates, &new_writes);
        for (new_path, _) in new_writes {
            let new_key = new_path.comparison_key();
            if let Some(cand) = matched.get(&new_key) {
                implicit_doc_by_new_key.insert(new_key, cand.document);
                implicit_new_path_by_doc.insert(cand.document, new_path);
            }
        }
    }

    Ok(MoveMatchMaps {
        moved_old_keys,
        moved_doc_by_new_key,
        implicit_doc_by_new_key,
        implicit_new_path_by_doc,
    })
}

#[allow(clippy::too_many_arguments)]
fn apply_deletes(
    store: &CheckpointStore,
    catalog: &mut Catalog,
    catalog_doc: &RoomCheckpoint,
    claims: &BTreeMap<String, Vec<CatalogEntry>>,
    writes: &[StagedWrite<'_>],
    moves: &MoveMatchMaps,
    commit_message: Option<&str>,
    collector: &mut CommitCollector,
) -> Result<()> {
    // Process deletes before creates/updates. Implicitly paired renames move in place via
    // `Catalog::move_path` while true deletes tombstone the document (and `notes-peer`
    // atomically cleans up `PLUGIN_DATA_ROOM` and `plugin/<doc_id>` when `CATALOG_ROOM` saves).
    for write in writes.iter().filter(|w| w.current.is_none()) {
        let key = write.path.comparison_key();
        if moves.moved_old_keys.contains(&key) {
            continue;
        }
        let existing_doc_id = claims
            .get(&key)
            .and_then(|entries| entries.first())
            .map(|e| e.document);
        if let Some(doc_id) = existing_doc_id {
            let room = format!("note/{doc_id}");
            let prev_expected = store
                .projection(&room)?
                .and_then(|p| p.expected)
                .and_then(|hex| blake3::Hash::from_hex(&hex).ok());
            if let Some(new_wp) = moves.implicit_new_path_by_doc.get(&doc_id) {
                if *new_wp != *write.path {
                    catalog.move_path(&catalog_doc.document, doc_id, new_wp, commit_message)?;
                }
                collector
                    .disk_deletes
                    .push((write.path.clone(), prev_expected));
                collector.results.push(CommittedWrite {
                    path: write.path.clone(),
                    status: "deleted",
                    change_id: None,
                });
                continue;
            }
            catalog.delete_with_message(&catalog_doc.document, doc_id, commit_message)?;
            collector.tombstoned_docs.insert(doc_id);
            collector.projections.push(FileProjection {
                room,
                path: write.path.as_str().to_owned(),
                job: Uuid::new_v4(),
                expected: None,
                expected_version: Vec::new(),
                pending: false,
            });
            collector
                .disk_deletes
                .push((write.path.clone(), prev_expected));
            collector.results.push(CommittedWrite {
                path: write.path.clone(),
                status: "deleted",
                change_id: None,
            });
        }
    }
    Ok(())
}

#[allow(clippy::too_many_arguments)]
fn apply_upserts(
    store: &CheckpointStore,
    catalog: &mut Catalog,
    catalog_doc: &RoomCheckpoint,
    claims: &BTreeMap<String, Vec<CatalogEntry>>,
    writes: &[StagedWrite<'_>],
    moves: &MoveMatchMaps,
    actor: &ResolvedCommitActor,
    ts: i64,
    commit_message: Option<&str>,
    collector: &mut CommitCollector,
) -> Result<()> {
    for write in writes.iter().filter(|w| w.current.is_some()) {
        let new_text = write.current.expect("filtered to Some");
        let key = write.path.comparison_key();
        let existing_entry = claims
            .get(&key)
            .and_then(|entries| entries.first())
            .filter(|e| !collector.tombstoned_docs.contains(&e.document));

        let (doc_id, is_create, path_changed) =
            if let Some(&moved_id) = moves.moved_doc_by_new_key.get(&key) {
                (moved_id, false, true)
            } else if let Some(&moved_id) = moves.implicit_doc_by_new_key.get(&key) {
                (moved_id, true, true)
            } else {
                match existing_entry {
                    Some(entry) if entry.path == *write.path => (entry.document, false, false),
                    Some(entry) => {
                        // Case-only path change without an explicit delete entry: update path in place
                        // so UUID, history, created_by, and plugin data stay attached.
                        let old_room = format!("note/{}", entry.document);
                        catalog.move_path(
                            &catalog_doc.document,
                            entry.document,
                            write.path,
                            commit_message,
                        )?;
                        let old_expected = store
                            .projection(&old_room)?
                            .and_then(|p| p.expected)
                            .and_then(|hex| blake3::Hash::from_hex(&hex).ok());
                        collector
                            .disk_deletes
                            .push((entry.path.clone(), old_expected));
                        (entry.document, false, true)
                    }
                    None => {
                        let id = Uuid::new_v4();
                        catalog.insert_with_message(
                            &catalog_doc.document,
                            id,
                            write.path,
                            commit_message,
                        )?;
                        (id, true, false)
                    }
                }
            };

        let room = format!("note/{doc_id}");
        let previous = store.projection(&room)?;
        ensure!(
            previous.as_ref().is_none_or(|job| !job.pending),
            "earlier Markdown projection must recover before accepting another write"
        );
        let note_cp = if let Some(peer_id) = actor.loro_peer_id {
            store.load_with_author(&room, peer_id, 0)?
        } else {
            store.load(&room)?
        };
        let is_empty_doc = note_cp.document.oplog_vv().is_empty();
        let text_container = note_cp.document.get_text("content");
        let existing_text = text_container.to_string();
        let pure_move = !is_empty_doc && path_changed && existing_text == new_text;

        if existing_text != new_text {
            apply_note_text_edits(&text_container, &existing_text, new_text, write, is_create)?;
        }

        if !pure_move {
            record_note_metadata_and_commit(
                &note_cp,
                is_empty_doc,
                &existing_text,
                write.edits,
                &actor.default_creator_npub,
                ts,
                commit_message,
            )?;
        }

        let change_id = note_cp
            .document
            .oplog_frontiers()
            .iter()
            .next()
            .map(|id| format!("{}:{}", id.peer, id.counter));

        collector.projections.push(FileProjection {
            room: room.clone(),
            path: write.path.as_str().to_owned(),
            job: Uuid::new_v4(),
            expected_version: previous.as_ref().map_or_else(
                || VersionVector::default().encode(),
                |job| job.expected_version.clone(),
            ),
            expected: if path_changed {
                None
            } else {
                previous.and_then(|job| job.expected)
            },
            pending: true,
        });
        collector.owned_checkpoints.push((room, note_cp));
        collector.results.push(CommittedWrite {
            path: write.path.clone(),
            status: if is_create { "created" } else { "applied" },
            change_id,
        });
    }
    Ok(())
}

fn apply_note_text_edits(
    text_container: &loro::LoroText,
    existing_text: &str,
    new_text: &str,
    write: &StagedWrite<'_>,
    is_create: bool,
) -> Result<()> {
    if write.edits.is_empty() || is_create {
        text_container.update(new_text, Default::default())?;
        return Ok(());
    }
    ensure!(
        write.original == Some(existing_text),
        "replacement source changed before commit"
    );
    for edit in write.edits {
        match edit {
            NoteEdit::Markdown(markdown) => {
                text_container.update(markdown, Default::default())?;
            }
            NoteEdit::Header(splices) => {
                for splice in splices {
                    splice.apply(text_container)?;
                }
            }
            NoteEdit::Replacements(batch) => {
                for r in LocatedReplacement::right_to_left(batch) {
                    for splice in NoteSplice::for_replacement(r.start, &r.old, &r.new) {
                        splice.apply(text_container)?;
                    }
                }
            }
        }
    }
    ensure!(
        text_container.to_string() == new_text,
        "replacement does not match staged Markdown"
    );
    Ok(())
}

fn record_note_metadata_and_commit(
    note_cp: &RoomCheckpoint,
    is_empty_doc: bool,
    existing_text: &str,
    edits: &[NoteEdit],
    default_creator_npub: &Option<String>,
    ts: i64,
    commit_message: Option<&str>,
) -> Result<()> {
    let meta = note_cp.document.get_map("note");
    if is_empty_doc {
        meta.insert("created", true)?;
        meta.insert("created_at_ms", LoroValue::I64(ts))?;
        if let Some(creator) = default_creator_npub {
            meta.insert("created_by", creator.clone())?;
        }
    }
    meta.insert("updated_at_ms", LoroValue::I64(ts))?;
    if let Some(msg) = commit_message {
        let attributed;
        let msg = if let Some(batch) = NoteEdit::body_replacements(edits) {
            let body = editor_body(existing_text);
            let base = existing_text.len() - body.len();
            let targets: Vec<_> = batch
                .iter()
                .filter(|r| r.start >= base)
                .map(|r| edit_target(r.start - base, &r.old, &r.new, &body))
                .collect();
            attributed = notes_peer::history::format_commit_with_targets(msg, &targets);
            &attributed
        } else {
            msg
        };
        note_cp.document.set_next_commit_message(msg);
    }
    note_cp.document.commit();
    Ok(())
}

#[allow(clippy::too_many_arguments)]
fn persist_and_project(
    store: &mut CheckpointStore,
    files: &MarkdownRoot,
    catalog_doc: &RoomCheckpoint,
    prepared_asset: &Option<PreparedAsset>,
    attachment: Option<(&AssetPath, &[u8])>,
    writes: &[StagedWrite<'_>],
    session_id: Option<&str>,
    ts: i64,
    collector: &CommitCollector,
) -> Result<()> {
    let mut cp_refs: Vec<(&str, &RoomCheckpoint)> =
        Vec::with_capacity(collector.owned_checkpoints.len() + 1);
    cp_refs.push((CATALOG_ROOM, catalog_doc));
    for (room, cp) in &collector.owned_checkpoints {
        cp_refs.push((room.as_str(), cp));
    }
    if let Some(asset) = prepared_asset {
        cp_refs.extend(asset.checkpoints());
    }
    store.save_with_projections(&cp_refs, &collector.projections)?;

    if let (Some(asset), Some((path, _))) = (prepared_asset, attachment) {
        // The SQLite transaction is authoritative. Reconciliation repairs failed disk projection.
        let _ = FolderProjection::new(store, files).project_blob_asset(
            asset.id,
            path,
            asset.blake3_hash,
        );
    }

    // Always project deletes before writes so case-only renames on case-insensitive filesystems
    // (macOS APFS) unlink the old casing before writing the new casing.
    for (path, prev_expected) in &collector.disk_deletes {
        if let Some(expected) = prev_expected {
            let _ = files.remove_if_unmodified(path, *expected);
        }
    }
    let mut folder = FolderProjection::new(store, files);
    for (room, _) in &collector.owned_checkpoints {
        // A failed disk write leaves a pending job for the normal folder reconciler.
        let _ = folder.load_room(room);
    }

    if let Some(sid) = session_id {
        for write in writes.iter().filter(|w| w.current.is_none()) {
            let _ = store.delete_session_baseline(sid, &write.path.comparison_key());
        }
        for write in writes.iter().filter(|w| w.current.is_some()) {
            let text = write.current.expect("filtered to Some");
            let _ = store.record_session_baseline(
                sid,
                &write.path.comparison_key(),
                &sha256_hex(text),
                ts,
            );
        }
    }
    Ok(())
}
