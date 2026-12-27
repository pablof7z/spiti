use std::collections::{BTreeMap, HashMap, HashSet};
use std::time::{SystemTime, UNIX_EPOCH};

use anyhow::{Result, ensure};
use loro::{LoroValue, VersionVector};
use notes_peer::{
    checkpoint::{CheckpointStore, FileProjection, RoomCheckpoint, RoomStore},
    folder::{FolderProjection, prepare_blob_asset},
    history::{AgentCommitAttribution, CommitActor, format_commit_attribution},
    markdown::MarkdownRoot,
    workspace::{CATALOG_ROOM, Catalog},
    workspace_path::{AssetPath, WorkspacePath},
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use uuid::Uuid;

pub const MAX_NOTE_BYTES: usize = 8 * 1024 * 1024;

#[derive(Clone, Debug, Eq, PartialEq, Deserialize, Serialize)]
pub struct EditSession {
    pub id: String,
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub agent_proof: Option<notes_peer::nostr_identity::SignedAgentProof>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub actor: Option<CommitActor>,
}

impl EditSession {
    pub fn display_actor(&self) -> CommitActor {
        if let Some(actor) = &self.actor {
            return actor.clone();
        }
        let id = self
            .agent_proof
            .as_ref()
            .map(|p| &p.npub)
            .unwrap_or(&self.id);
        let name = self
            .title
            .as_deref()
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(&self.id);
        CommitActor {
            system: "agent".into(),
            id: id.chars().filter(|c| !c.is_control()).take(128).collect(),
            handle: name.chars().filter(|c| !c.is_control()).take(60).collect(),
        }
    }

    pub fn to_commit_attribution(&self) -> AgentCommitAttribution {
        AgentCommitAttribution {
            session_id: self.id.clone(),
            session_title: self.title.clone(),
            actor: Some(self.display_actor()),
        }
    }

    pub fn commit_message(&self) -> String {
        format_commit_attribution(&self.to_commit_attribution())
    }
}

pub fn sha256_hex(text: &str) -> String {
    let digest = Sha256::digest(text.as_bytes());
    let mut out = String::with_capacity(64);
    for byte in digest {
        use std::fmt::Write;
        let _ = write!(&mut out, "{byte:02x}");
    }
    out
}

#[derive(Debug)]
pub(crate) struct ProjectionChanged;

impl std::fmt::Display for ProjectionChanged {
    fn fmt(&self, out: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        out.write_str("the managed Markdown file changed before projection")
    }
}

impl std::error::Error for ProjectionChanged {}

/// The changed part of one exact Markdown replacement. Offsets are UTF-8 bytes.
#[derive(Clone, Debug)]
pub(crate) struct NoteSplice {
    start: usize,
    remove: usize,
    insert: String,
}

impl NoteSplice {
    pub(crate) fn for_replacement(start: usize, old: &str, new: &str) -> Vec<Self> {
        if let Some(after) = new.strip_prefix(old) {
            return vec![Self {
                start: start + old.len(),
                remove: 0,
                insert: after.into(),
            }];
        }
        if let Some(before) = new.strip_suffix(old) {
            return vec![Self {
                start,
                remove: 0,
                insert: before.into(),
            }];
        }
        let mut matches = new.match_indices(old);
        if let Some((offset, _)) = matches.next()
            && matches.next().is_none()
        {
            return vec![
                Self {
                    start: start + old.len(),
                    remove: 0,
                    insert: new[offset + old.len()..].into(),
                },
                Self {
                    start,
                    remove: 0,
                    insert: new[..offset].into(),
                },
            ];
        }

        // Preserve the matched suffix first for a replacement with no intact anchor. With `--replace anchor 'new anchor'`,
        // all of the original anchor remains old text even if it shares a prefix
        // with the insertion. A concurrent delete can then remove the anchor
        // without deleting part of the insertion.
        let suffix: usize = old
            .chars()
            .rev()
            .zip(new.chars().rev())
            .take_while(|(a, b)| a == b)
            .map(|(ch, _)| ch.len_utf8())
            .sum();
        let old = &old[..old.len() - suffix];
        let new = &new[..new.len() - suffix];
        let prefix: usize = old
            .chars()
            .zip(new.chars())
            .take_while(|(a, b)| a == b)
            .map(|(ch, _)| ch.len_utf8())
            .sum();
        vec![Self {
            start: start + prefix,
            remove: old.len() - prefix,
            insert: new[prefix..].into(),
        }]
    }

    fn apply(&self, text: &loro::LoroText) -> Result<()> {
        if self.remove != 0 {
            text.delete_utf8(self.start, self.remove)?;
        }
        if !self.insert.is_empty() {
            text.insert_utf8(self.start, &self.insert)?;
        }
        Ok(())
    }
}

/// A caller-specified target in the unmodified Markdown, in UTF-8 bytes.
#[derive(Clone, Debug)]
pub(crate) struct LocatedReplacement {
    pub start: usize,
    pub old: String,
    pub new: String,
}

impl LocatedReplacement {
    pub fn end(&self) -> usize {
        self.start + self.old.len()
    }

    pub fn right_to_left(batch: &[Self]) -> Vec<&Self> {
        let mut ordered: Vec<_> = batch.iter().collect();
        ordered.sort_unstable_by_key(|r| std::cmp::Reverse(r.start));
        ordered
    }
}

#[derive(Clone, Debug)]
pub(crate) enum NoteEdit {
    Markdown(String),
    Header(Vec<NoteSplice>),
    Replacements(Vec<LocatedReplacement>),
}

impl NoteEdit {
    pub fn from_markdown_change(before: &str, after: &str) -> Self {
        let body = editor_body(before);
        if editor_body(after) == body {
            let old = &before[..before.len() - body.len()];
            let new = &after[..after.len() - body.len()];
            return Self::Header(NoteSplice::for_replacement(0, old, new));
        }
        Self::Markdown(after.into())
    }

    pub fn body_replacements(edits: &[Self]) -> Option<&[LocatedReplacement]> {
        match edits {
            [Self::Replacements(batch), rest @ ..]
                if rest.iter().all(|edit| matches!(edit, Self::Header(_))) =>
            {
                Some(batch)
            }
            _ => None,
        }
    }
}

pub(crate) fn editor_body(markdown: &str) -> String {
    match notes_peer::markdown::editor_frontmatter(markdown.into()) {
        notes_peer::markdown::EditorFrontmatter::Parsed { body, .. }
        | notes_peer::markdown::EditorFrontmatter::Absent { body, .. } => body,
        _ => markdown.into(),
    }
}

pub(crate) fn edit_target(
    start: usize,
    old: &str,
    new: &str,
    body: &str,
) -> notes_peer::presence::EditTarget {
    let start = body[..start].encode_utf16().count() as u32;
    notes_peer::presence::EditTarget {
        start,
        end: start + old.encode_utf16().count() as u32,
        inserted: new.encode_utf16().count() as u32,
    }
}

pub(crate) struct StagedWrite<'a> {
    pub path: &'a WorkspacePath,
    pub original: Option<&'a str>,
    pub current: Option<&'a str>,
    pub edits: &'a [NoteEdit],
}

#[derive(Clone, Debug)]
pub(crate) struct ExpandedStagedWrite {
    pub path: WorkspacePath,
    pub original: Option<String>,
    pub current: Option<String>,
    pub edits: Vec<NoteEdit>,
}

impl ExpandedStagedWrite {
    pub(crate) fn as_staged_write(&self) -> StagedWrite<'_> {
        StagedWrite {
            path: &self.path,
            original: self.original.as_deref(),
            current: self.current.as_deref(),
            edits: &self.edits,
        }
    }
}

/// Expands a batch of staged writes with bidirectional linked-checklist `checked` sync updates
/// before `validate_staged_writes`, `--dry-run`, or `commit_staged_writes`.
/// Any staged note whose `current` is rewritten clears its `edits` slice so `commit_staged_writes`
/// commits the rewritten Markdown cleanly without splice mismatches.
pub(crate) fn expand_staged_writes_with_checked_sync(
    store: &mut CheckpointStore,
    writes: &[StagedWrite<'_>],
    forced_targets: &[(WorkspacePath, bool)],
) -> Result<Vec<ExpandedStagedWrite>> {
    let mut expanded: BTreeMap<String, ExpandedStagedWrite> = BTreeMap::new();
    let mut edited_notes: Vec<(WorkspacePath, Option<String>, String)> = Vec::new();
    let mut staged_overrides: BTreeMap<WorkspacePath, Option<String>> = BTreeMap::new();

    for w in writes {
        staged_overrides.insert(w.path.clone(), w.current.map(str::to_owned));
        if let Some(cur) = w.current {
            edited_notes.push((
                w.path.clone(),
                w.original.map(str::to_owned),
                cur.to_owned(),
            ));
        }
        expanded.insert(
            w.path.comparison_key(),
            ExpandedStagedWrite {
                path: w.path.clone(),
                original: w.original.map(str::to_owned),
                current: w.current.map(str::to_owned),
                edits: w.edits.to_vec(),
            },
        );
    }

    let propagated = notes_peer::workspace_ops::plan_checked_sync_updates(
        store,
        &edited_notes,
        forced_targets,
        &staged_overrides,
    )?;

    if !propagated.is_empty() {
        let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
        let claims = catalog.claims();
        for (path, new_md) in propagated {
            let key = path.comparison_key();
            if let Some(existing) = expanded.get_mut(&key) {
                if existing.current.as_deref() != Some(new_md.as_str()) {
                    existing.current = Some(new_md);
                    existing.edits.clear();
                }
            } else {
                let original = claims
                    .get(&key)
                    .and_then(|g| g.first())
                    .and_then(|entry| store.load(&format!("note/{}", entry.document)).ok())
                    .map(|cp| notes_peer::workspace::read_note_content(&cp.document));
                if original.as_deref() != Some(new_md.as_str()) {
                    expanded.insert(
                        key,
                        ExpandedStagedWrite {
                            path,
                            original,
                            current: Some(new_md),
                            edits: Vec::new(),
                        },
                    );
                }
            }
        }
    }

    let mut out: Vec<ExpandedStagedWrite> = expanded.into_values().collect();
    out.sort_by(|a, b| a.path.as_str().cmp(b.path.as_str()));
    Ok(out)
}

pub(crate) struct WriteViolation {
    pub path: WorkspacePath,
    pub is_existing: bool,
    pub message: String,
}

pub(crate) struct CommittedWrite {
    pub path: WorkspacePath,
    pub status: &'static str,
    pub change_id: Option<String>,
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

/// Validates note size limits and disk projection freshness across a staged batch, loading the
/// catalog at most once so validation stays O(N) in batch size.
pub(crate) fn validate_staged_writes(
    store: &CheckpointStore,
    files: &MarkdownRoot,
    writes: &[StagedWrite<'_>],
) -> Result<Option<WriteViolation>> {
    let deleted_keys: HashSet<String> = writes
        .iter()
        .filter(|w| w.current.is_none())
        .map(|w| w.path.comparison_key())
        .collect();

    for write in writes {
        if let Some(text) = write.current
            && text.len() > MAX_NOTE_BYTES
        {
            return Ok(Some(WriteViolation {
                path: write.path.clone(),
                is_existing: write.original.is_some(),
                message: "note exceeds 8 MiB size limit".into(),
            }));
        }
        if write.original.is_none()
            && write.current.is_some()
            && !deleted_keys.contains(&write.path.comparison_key())
            && files.read(write.path)?.is_some()
        {
            return Ok(Some(WriteViolation {
                path: write.path.clone(),
                is_existing: false,
                message: "an unreconciled Markdown file already exists on disk at this path".into(),
            }));
        }
    }

    let has_existing = writes.iter().any(|w| w.original.is_some());
    if !has_existing || !store.contains(CATALOG_ROOM)? {
        return Ok(None);
    }

    let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
    let claims = catalog.claims();

    for write in writes {
        if write.original.is_none() {
            continue;
        }
        let Some(entries) = claims.get(&write.path.comparison_key()) else {
            continue;
        };
        let room = format!("note/{}", entries[0].document);
        let Some(proj) = store.projection(&room)? else {
            continue;
        };
        let Some(expected_hex) = proj.expected.as_deref() else {
            continue;
        };
        match files.read(write.path)? {
            Some(disk_text) => {
                let actual_hex = blake3::hash(disk_text.as_bytes()).to_hex().to_string();
                if actual_hex != expected_hex {
                    return Ok(Some(WriteViolation {
                        path: write.path.clone(),
                        is_existing: true,
                        message: "the managed Markdown file changed on disk before reconciliation"
                            .into(),
                    }));
                }
            }
            None => {
                return Ok(Some(WriteViolation {
                    path: write.path.clone(),
                    is_existing: true,
                    message: "the managed Markdown file was removed on disk before reconciliation"
                        .into(),
                }));
            }
        }
    }

    Ok(None)
}

pub(crate) fn validate_agent_membership(store: &CheckpointStore, npub: &str) -> Result<()> {
    if store.contains(notes_peer::group::PEOPLE_ROOM)? {
        let roster =
            notes_peer::group::People::load(&store.load(notes_peer::group::PEOPLE_ROOM)?.document)?;
        if roster.is_nostr_group() {
            ensure!(
                roster.is_active_npub(npub),
                "agent npub is not an active member of this group"
            );
        }
    }
    Ok(())
}

/// Commits all staged note creates/updates/deletes atomically in a single SQLite transaction,
/// projects them to disk, and advances per-session read baselines.
pub(crate) fn commit_staged_writes(
    store: &mut CheckpointStore,
    files: &MarkdownRoot,
    writes: &[StagedWrite<'_>],
    commit_message: Option<&str>,
    session_id: Option<&str>,
    attachment: Option<(&AssetPath, &[u8])>,
    moved_pairs: &[(WorkspacePath, WorkspacePath)],
    actor_npub: Option<&str>,
) -> Result<Vec<CommittedWrite>> {
    if writes.is_empty() && attachment.is_none() {
        return Ok(Vec::new());
    }
    let prepared_asset = attachment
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
        .transpose()?;
    let canonical_actor_npub = actor_npub
        .map(|raw| {
            notes_peer::nostr_identity::normalize_npub(raw)
                .ok_or_else(|| anyhow::anyhow!("invalid agent npub"))
        })
        .transpose()?;
    let actor_loro_peer_id = if let Some(ref npub) = canonical_actor_npub {
        validate_agent_membership(store, npub)?;
        let peer_id = store.agent_loro_peer_id(npub)?;
        let _ = notes_peer::group::register_loro_peer_for_npub(store, peer_id, npub)?;
        Some(peer_id)
    } else {
        None
    };
    let default_creator_npub = if canonical_actor_npub.is_some() {
        canonical_actor_npub.clone()
    } else {
        store
            .setting("nostr_nsec")?
            .and_then(|bytes| std::str::from_utf8(&bytes).ok().map(str::to_owned))
            .and_then(|s| notes_peer::nostr_identity::NostrKeypair::from_nsec(&s).ok())
            .map(|kp| kp.npub())
    };
    let ts = now_ms();
    let catalog_doc = store.load(CATALOG_ROOM)?;
    let mut catalog = Catalog::load(&catalog_doc.document)?;
    let mut claimed_keys: HashSet<String> = writes
        .iter()
        .filter(|w| w.current.is_some())
        .map(|w| w.path.comparison_key())
        .collect();
    for (_, new_p) in moved_pairs {
        claimed_keys.insert(new_p.comparison_key());
    }
    let _ = catalog.evict_colliding_drafts(&catalog_doc.document, &claimed_keys, commit_message)?;
    let claims = catalog.claims();

    let mut owned_checkpoints: Vec<(String, RoomCheckpoint)> = Vec::new();
    let mut projections: Vec<FileProjection> = Vec::new();
    let mut results: Vec<CommittedWrite> = Vec::new();
    let mut disk_deletes: Vec<(WorkspacePath, Option<blake3::Hash>)> = Vec::new();
    let mut tombstoned_docs: HashSet<Uuid> = HashSet::new();
    let mut moved_old_keys: HashSet<String> = HashSet::new();
    let mut moved_doc_by_new_key: HashMap<String, Uuid> = HashMap::new();
    for (old_p, new_p) in moved_pairs {
        let old_key = old_p.comparison_key();
        if let Some(doc_id) = claims
            .get(&old_key)
            .and_then(|entries| entries.first())
            .map(|e| e.document)
        {
            catalog.move_path(&catalog_doc.document, doc_id, new_p, commit_message)?;
            moved_old_keys.insert(old_key);
            moved_doc_by_new_key.insert(new_p.comparison_key(), doc_id);
            let old_room = format!("note/{doc_id}");
            let old_expected = store
                .projection(&old_room)?
                .and_then(|p| p.expected)
                .and_then(|hex| blake3::Hash::from_hex(&hex).ok());
            disk_deletes.push((old_p.clone(), old_expected));
        }
    }
    // Pair non-explicit deletes with newly created writes in the same atomic batch using
    // `notes-peer`'s shared move matcher so `Catalog::move_path` preserves UUID, edit history,
    // `created_at_ms`, `created_by`, and sibling `plugin/<note_uuid>` sidecar data in place.
    let mut non_moved_delete_keys: HashSet<String> = HashSet::new();
    let mut delete_candidates: Vec<notes_peer::workspace_ops::DeletedNoteMoveCandidate> =
        Vec::new();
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
    let mut implicit_moved_doc_by_new_key: HashMap<String, Uuid> = HashMap::new();
    let mut implicit_moved_new_path_by_doc: HashMap<Uuid, WorkspacePath> = HashMap::new();
    if !delete_candidates.is_empty() {
        let mut seen_new_keys: HashSet<String> = HashSet::new();
        let mut new_writes: Vec<(WorkspacePath, String)> = Vec::new();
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
                implicit_moved_doc_by_new_key.insert(new_key, cand.document);
                implicit_moved_new_path_by_doc.insert(cand.document, new_path);
            }
        }
    }

    // Process deletes before creates/updates. Implicitly paired renames move in place via
    // `Catalog::move_path` while true deletes tombstone the document (and `notes-peer`
    // atomically cleans up `PLUGIN_DATA_ROOM` and `plugin/<doc_id>` when `CATALOG_ROOM` saves).
    for write in writes.iter().filter(|w| w.current.is_none()) {
        let key = write.path.comparison_key();
        if moved_old_keys.contains(&key) {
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
            if let Some(new_wp) = implicit_moved_new_path_by_doc.get(&doc_id) {
                if *new_wp != *write.path {
                    catalog.move_path(&catalog_doc.document, doc_id, new_wp, commit_message)?;
                }
                disk_deletes.push((write.path.clone(), prev_expected));
                results.push(CommittedWrite {
                    path: write.path.clone(),
                    status: "deleted",
                    change_id: None,
                });
                continue;
            }
            catalog.delete_with_message(&catalog_doc.document, doc_id, commit_message)?;
            tombstoned_docs.insert(doc_id);
            let job_id = Uuid::new_v4();
            projections.push(FileProjection {
                room,
                path: write.path.as_str().to_owned(),
                job: job_id,
                expected: None,
                expected_version: Vec::new(),
                pending: false,
            });
            disk_deletes.push((write.path.clone(), prev_expected));
            results.push(CommittedWrite {
                path: write.path.clone(),
                status: "deleted",
                change_id: None,
            });
        }
    }

    for write in writes.iter().filter(|w| w.current.is_some()) {
        let new_text = write.current.expect("filtered to Some");
        let key = write.path.comparison_key();
        let existing_entry = claims
            .get(&key)
            .and_then(|entries| entries.first())
            .filter(|e| !tombstoned_docs.contains(&e.document));

        let (doc_id, is_create, path_changed) =
            if let Some(&moved_id) = moved_doc_by_new_key.get(&key) {
                (moved_id, false, true)
            } else if let Some(&moved_id) = implicit_moved_doc_by_new_key.get(&key) {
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
                        disk_deletes.push((entry.path.clone(), old_expected));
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
        let note_cp = if let Some(peer_id) = actor_loro_peer_id {
            store.load_with_author(&room, peer_id, 0)?
        } else {
            store.load(&room)?
        };
        let is_empty_doc = note_cp.document.oplog_vv().is_empty();
        let text_container = note_cp.document.get_text("content");
        let existing_text = text_container.to_string();
        let pure_move = !is_empty_doc && path_changed && existing_text == new_text;
        if existing_text != new_text {
            if write.edits.is_empty() || is_create {
                text_container.update(new_text, Default::default())?;
            } else {
                ensure!(
                    write.original == Some(existing_text.as_str()),
                    "replacement source changed before commit"
                );
                for edit in write.edits {
                    match edit {
                        NoteEdit::Markdown(markdown) => {
                            text_container.update(markdown, Default::default())?
                        }
                        NoteEdit::Header(splices) => {
                            for splice in splices {
                                splice.apply(&text_container)?;
                            }
                        }
                        NoteEdit::Replacements(batch) => {
                            for r in LocatedReplacement::right_to_left(batch) {
                                for splice in NoteSplice::for_replacement(r.start, &r.old, &r.new) {
                                    splice.apply(&text_container)?;
                                }
                            }
                        }
                    }
                }
                ensure!(
                    text_container.to_string() == new_text,
                    "replacement does not match staged Markdown"
                );
            }
        }
        if !pure_move {
            let meta = note_cp.document.get_map("note");
            if is_empty_doc {
                meta.insert("created", true)?;
                meta.insert("created_at_ms", LoroValue::I64(ts))?;
                if let Some(ref creator) = default_creator_npub {
                    meta.insert("created_by", creator.clone())?;
                }
            }
            meta.insert("updated_at_ms", LoroValue::I64(ts))?;
            if let Some(msg) = commit_message {
                let attributed;
                let msg = if let Some(batch) = NoteEdit::body_replacements(write.edits) {
                    let body = editor_body(&existing_text);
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
        }
        let change_id = note_cp
            .document
            .oplog_frontiers()
            .iter()
            .next()
            .map(|id| format!("{}:{}", id.peer, id.counter));

        projections.push(FileProjection {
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
        owned_checkpoints.push((room, note_cp));
        results.push(CommittedWrite {
            path: write.path.clone(),
            status: if is_create { "created" } else { "applied" },
            change_id,
        });
    }

    let mut cp_refs: Vec<(&str, &RoomCheckpoint)> = Vec::with_capacity(owned_checkpoints.len() + 1);
    cp_refs.push((CATALOG_ROOM, &catalog_doc));
    for (room, cp) in &owned_checkpoints {
        cp_refs.push((room.as_str(), cp));
    }
    if let Some(asset) = &prepared_asset {
        cp_refs.extend(asset.checkpoints());
    }
    store.save_with_projections(&cp_refs, &projections)?;
    if let (Some(asset), Some((path, _))) = (&prepared_asset, attachment) {
        // The SQLite transaction is authoritative. Reconciliation repairs failed disk projection.
        let _ = FolderProjection::new(store, files).project_blob_asset(
            asset.id,
            path,
            asset.blake3_hash,
        );
    }

    // Always project deletes before writes so case-only renames on case-insensitive filesystems
    // (macOS APFS) unlink the old casing before writing the new casing.
    for (path, prev_expected) in &disk_deletes {
        if let Some(expected) = prev_expected {
            let _ = files.remove_if_unmodified(path, *expected);
        }
    }
    let mut folder = FolderProjection::new(store, files);
    for (room, _) in &owned_checkpoints {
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

    Ok(results)
}

pub fn write_live_note_to_store(
    store: &mut CheckpointStore,
    files: &MarkdownRoot,
    path: &WorkspacePath,
    markdown: &str,
    commit_message: Option<&str>,
) -> Result<String> {
    save_live_note(store, files, path, markdown, commit_message, false)
}

pub(crate) fn save_live_note(
    store: &mut CheckpointStore,
    files: &MarkdownRoot,
    path: &WorkspacePath,
    markdown: &str,
    commit_message: Option<&str>,
    require_projection: bool,
) -> Result<String> {
    let original = {
        let catalog_doc = store.load(CATALOG_ROOM)?;
        let catalog = Catalog::load(&catalog_doc.document)?;
        let claims = catalog.claims();
        let matches = claims
            .get(&path.comparison_key())
            .map(Vec::as_slice)
            .unwrap_or_default();
        ensure!(matches.len() <= 1, "conflicting note paths");
        if let Some(entry) = matches.first() {
            ensure!(
                entry.path == *path,
                "note path differs from the active claim"
            );
            let room = format!("note/{}", entry.document);
            let cp = store.load(&room)?;
            Some(notes_peer::workspace::read_note_content(&cp.document))
        } else {
            None
        }
    };

    let initial = [StagedWrite {
        path,
        original: original.as_deref(),
        current: Some(markdown),
        edits: &[],
    }];
    let expanded = expand_staged_writes_with_checked_sync(store, &initial, &[])?;
    let staged_refs: Vec<StagedWrite<'_>> = expanded
        .iter()
        .map(ExpandedStagedWrite::as_staged_write)
        .collect();

    if require_projection && validate_staged_writes(store, files, &staged_refs)?.is_some() {
        return Err(ProjectionChanged.into());
    }

    let committed = commit_staged_writes(
        store,
        files,
        &staged_refs,
        None,
        commit_message,
        None,
        &[],
        None,
    )?;
    let tip = committed
        .into_iter()
        .find(|c| c.path.comparison_key() == path.comparison_key())
        .and_then(|c| c.change_id)
        .unwrap_or_else(|| "0:0".into());
    Ok(tip)
}

#[cfg(test)]
mod tests {
    use super::*;
    use loro::{ExportMode, LoroDoc};

    #[test]
    fn exact_replacement_keeps_inserted_punctuation_when_a_peer_deletes_the_anchor() -> Result<()> {
        for (replacement, surviving) in [
            ("[burst 03] [cli anchor]", "[burst 03] "),
            ("[cli anchor] [burst 03]", " [burst 03]"),
            ("[before] [cli anchor] [after]", "[before]  [after]"),
        ] {
            let doc = LoroDoc::new();
            let original = "🌱 [cli anchor] tail";
            let text = doc.get_text("content");
            text.insert(0, original)?;
            doc.commit();
            let base = doc.oplog_vv();
            let clear = doc.fork();
            for splice in NoteSplice::for_replacement("🌱 ".len(), "[cli anchor]", replacement) {
                splice.apply(&text)?;
            }
            doc.commit();
            assert_eq!(text.to_string(), format!("🌱 {replacement} tail"));

            clear.get_text("content").delete_utf8(0, original.len())?;
            clear.commit();
            doc.import(&clear.export(ExportMode::updates(&base))?)?;
            assert_eq!(text.to_string(), surviving);
        }
        Ok(())
    }
}
