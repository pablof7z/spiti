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

struct CommitTx<'a> {
    store: &'a mut CheckpointStore,
    files: &'a MarkdownRoot,
    writes: &'a [StagedWrite<'a>],
    options: &'a CommitOptions<'a>,
    actor: ResolvedCommitActor,
    ts: i64,
    catalog_doc: RoomCheckpoint,
    catalog: Catalog,
    claims: BTreeMap<String, Vec<CatalogEntry>>,
    prepared_asset: Option<PreparedAsset>,
    owned_checkpoints: Vec<(String, RoomCheckpoint)>,
    projections: Vec<FileProjection>,
    results: Vec<CommittedWrite>,
    disk_deletes: Vec<(WorkspacePath, Option<blake3::Hash>)>,
    tombstoned_docs: HashSet<Uuid>,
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

    let mut tx = CommitTx {
        store,
        files,
        writes,
        options,
        actor,
        ts,
        catalog_doc,
        catalog,
        claims,
        prepared_asset,
        owned_checkpoints: Vec::new(),
        projections: Vec::new(),
        results: Vec::new(),
        disk_deletes: Vec::new(),
        tombstoned_docs: HashSet::new(),
    };

    let moves = tx.plan_and_stage_moves()?;
    tx.apply_deletes(&moves)?;
    tx.apply_upserts(&moves)?;
    tx.persist_and_project()?;

    Ok(tx.results)
}

impl CommitTx<'_> {
    fn plan_and_stage_moves(&mut self) -> Result<MoveMatchMaps> {
        let mut moved_old_keys = HashSet::new();
        let mut moved_doc_by_new_key = HashMap::new();
        for (old_p, new_p) in self.options.moved_pairs {
            let old_key = old_p.comparison_key();
            if let Some(doc_id) = self
                .claims
                .get(&old_key)
                .and_then(|entries| entries.first())
                .map(|e| e.document)
            {
                self.catalog.move_path(
                    &self.catalog_doc.document,
                    doc_id,
                    new_p,
                    self.options.commit_message,
                )?;
                moved_old_keys.insert(old_key);
                moved_doc_by_new_key.insert(new_p.comparison_key(), doc_id);
                let old_room = format!("note/{doc_id}");
                let old_expected = self
                    .store
                    .projection(&old_room)?
                    .and_then(|p| p.expected)
                    .and_then(|hex| blake3::Hash::from_hex(&hex).ok());
                self.disk_deletes.push((old_p.clone(), old_expected));
            }
        }

        // Pair non-explicit deletes with newly created writes in the same atomic batch using
        // `notes-peer`'s shared move matcher so `Catalog::move_path` preserves UUID, edit history,
        // `created_at_ms`, `created_by`, and sibling `plugin/<note_uuid>` sidecar data in place.
        let mut non_moved_delete_keys = HashSet::new();
        let mut delete_candidates = Vec::new();
        for write in self.writes.iter().filter(|w| w.current.is_none()) {
            let key = write.path.comparison_key();
            if moved_old_keys.contains(&key) {
                continue;
            }
            if let Some(entry) = self.claims.get(&key).and_then(|entries| entries.first()) {
                non_moved_delete_keys.insert(key);
                let room = format!("note/{}", entry.document);
                let content_hash = self
                    .store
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
            for write in self.writes.iter().filter(|w| w.current.is_some()) {
                let key = write.path.comparison_key();
                let is_new_target = !moved_doc_by_new_key.contains_key(&key)
                    && (!self.claims.contains_key(&key) || non_moved_delete_keys.contains(&key));
                if is_new_target && seen_new_keys.insert(key) {
                    let text = write.current.expect("filtered to Some");
                    new_writes.push((write.path.clone(), sha256_hex(text)));
                }
            }
            let matched = notes_peer::workspace_ops::match_implicit_note_moves(
                &delete_candidates,
                &new_writes,
            );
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

    fn apply_deletes(&mut self, moves: &MoveMatchMaps) -> Result<()> {
        for write in self.writes.iter().filter(|w| w.current.is_none()) {
            let key = write.path.comparison_key();
            if moves.moved_old_keys.contains(&key) {
                continue;
            }
            let Some(doc_id) = self
                .claims
                .get(&key)
                .and_then(|entries| entries.first())
                .map(|e| e.document)
            else {
                continue;
            };
            let room = format!("note/{doc_id}");
            let prev_expected = self
                .store
                .projection(&room)?
                .and_then(|p| p.expected)
                .and_then(|hex| blake3::Hash::from_hex(&hex).ok());
            if let Some(new_wp) = moves.implicit_new_path_by_doc.get(&doc_id) {
                if *new_wp != *write.path {
                    self.catalog.move_path(
                        &self.catalog_doc.document,
                        doc_id,
                        new_wp,
                        self.options.commit_message,
                    )?;
                }
                self.disk_deletes.push((write.path.clone(), prev_expected));
                self.results.push(CommittedWrite {
                    path: write.path.clone(),
                    status: "deleted",
                    change_id: None,
                });
                continue;
            }
            self.catalog.delete_with_message(
                &self.catalog_doc.document,
                doc_id,
                self.options.commit_message,
            )?;
            self.tombstoned_docs.insert(doc_id);
            self.projections.push(FileProjection {
                room,
                path: write.path.as_str().to_owned(),
                job: Uuid::new_v4(),
                expected: None,
                expected_version: Vec::new(),
                pending: false,
            });
            self.disk_deletes.push((write.path.clone(), prev_expected));
            self.results.push(CommittedWrite {
                path: write.path.clone(),
                status: "deleted",
                change_id: None,
            });
        }
        Ok(())
    }

    fn apply_upserts(&mut self, moves: &MoveMatchMaps) -> Result<()> {
        for write in self.writes.iter().filter(|w| w.current.is_some()) {
            let new_text = write.current.expect("filtered to Some");
            let key = write.path.comparison_key();
            let existing_entry = self
                .claims
                .get(&key)
                .and_then(|entries| entries.first())
                .filter(|e| !self.tombstoned_docs.contains(&e.document));

            let (doc_id, is_create, path_changed) =
                if let Some(&moved_id) = moves.moved_doc_by_new_key.get(&key) {
                    (moved_id, false, true)
                } else if let Some(&moved_id) = moves.implicit_doc_by_new_key.get(&key) {
                    (moved_id, true, true)
                } else {
                    match existing_entry {
                        Some(entry) if entry.path == *write.path => (entry.document, false, false),
                        Some(entry) => {
                            let old_room = format!("note/{}", entry.document);
                            self.catalog.move_path(
                                &self.catalog_doc.document,
                                entry.document,
                                write.path,
                                self.options.commit_message,
                            )?;
                            let old_expected = self
                                .store
                                .projection(&old_room)?
                                .and_then(|p| p.expected)
                                .and_then(|hex| blake3::Hash::from_hex(&hex).ok());
                            self.disk_deletes.push((entry.path.clone(), old_expected));
                            (entry.document, false, true)
                        }
                        None => {
                            let id = Uuid::new_v4();
                            self.catalog.insert_with_message(
                                &self.catalog_doc.document,
                                id,
                                write.path,
                                self.options.commit_message,
                            )?;
                            (id, true, false)
                        }
                    }
                };

            let room = format!("note/{doc_id}");
            let previous = self.store.projection(&room)?;
            ensure!(
                previous.as_ref().is_none_or(|job| !job.pending),
                "earlier Markdown projection must recover before accepting another write"
            );
            let note_cp = if let Some(peer_id) = self.actor.loro_peer_id {
                self.store.load_with_author(&room, peer_id, 0)?
            } else {
                self.store.load(&room)?
            };
            let is_empty_doc = note_cp.document.oplog_vv().is_empty();
            let text_container = note_cp.document.get_text("content");
            let existing_text = text_container.to_string();
            let pure_move = !is_empty_doc && path_changed && existing_text == new_text;

            if existing_text != new_text {
                apply_note_text_edits(&text_container, &existing_text, new_text, write, is_create)?;
            }

            if !pure_move {
                self.record_note_metadata_and_commit(
                    &note_cp,
                    is_empty_doc,
                    &existing_text,
                    write.edits,
                )?;
            }

            let change_id = note_cp
                .document
                .oplog_frontiers()
                .iter()
                .next()
                .map(|id| format!("{}:{}", id.peer, id.counter));

            self.projections.push(FileProjection {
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
            self.owned_checkpoints.push((room, note_cp));
            self.results.push(CommittedWrite {
                path: write.path.clone(),
                status: if is_create { "created" } else { "applied" },
                change_id,
            });
        }
        Ok(())
    }

    fn record_note_metadata_and_commit(
        &self,
        note_cp: &RoomCheckpoint,
        is_empty_doc: bool,
        existing_text: &str,
        edits: &[NoteEdit],
    ) -> Result<()> {
        let meta = note_cp.document.get_map("note");
        if is_empty_doc {
            meta.insert("created", true)?;
            meta.insert("created_at_ms", LoroValue::I64(self.ts))?;
            if let Some(creator) = &self.actor.default_creator_npub {
                meta.insert("created_by", creator.clone())?;
            }
        }
        meta.insert("updated_at_ms", LoroValue::I64(self.ts))?;
        if let Some(msg) = self.options.commit_message {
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

    fn persist_and_project(&mut self) -> Result<()> {
        let mut cp_refs: Vec<(&str, &RoomCheckpoint)> =
            Vec::with_capacity(self.owned_checkpoints.len() + 1);
        cp_refs.push((CATALOG_ROOM, &self.catalog_doc));
        for (room, cp) in &self.owned_checkpoints {
            cp_refs.push((room.as_str(), cp));
        }
        if let Some(asset) = &self.prepared_asset {
            cp_refs.extend(asset.checkpoints());
        }
        self.store
            .save_with_projections(&cp_refs, &self.projections)?;

        if let (Some(asset), Some((path, _))) = (&self.prepared_asset, self.options.attachment) {
            let _ = FolderProjection::new(self.store, self.files).project_blob_asset(
                asset.id,
                path,
                asset.blake3_hash,
            );
        }

        // Always project deletes before writes so case-only renames on case-insensitive filesystems
        // (macOS APFS) unlink the old casing before writing the new casing.
        for (path, prev_expected) in &self.disk_deletes {
            if let Some(expected) = prev_expected {
                let _ = self.files.remove_if_unmodified(path, *expected);
            }
        }
        let mut folder = FolderProjection::new(self.store, self.files);
        for (room, _) in &self.owned_checkpoints {
            let _ = folder.load_room(room);
        }

        if let Some(sid) = self.options.session_id {
            for write in self.writes.iter().filter(|w| w.current.is_none()) {
                let _ = self
                    .store
                    .delete_session_baseline(sid, &write.path.comparison_key());
            }
            for write in self.writes.iter().filter(|w| w.current.is_some()) {
                let text = write.current.expect("filtered to Some");
                let _ = self.store.record_session_baseline(
                    sid,
                    &write.path.comparison_key(),
                    &sha256_hex(text),
                    self.ts,
                );
            }
        }
        Ok(())
    }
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
