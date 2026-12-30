use std::{
    collections::{BTreeMap, BTreeSet, HashSet},
    sync::atomic::{AtomicUsize, Ordering},
};

use anyhow::{Context, Result, bail, ensure};
use loro::{LoroDoc, LoroMap, LoroValue, ValueOrContainer, VersionVector};
use serde_json::{Map as JsonMap, Value as JsonValue};
use uuid::Uuid;

use crate::{
    checkpoint::CheckpointStore,
    group::{PeerAuthor, People},
    workspace_path::{AssetPath, SettingsPath, WorkspacePath},
};

pub const NOTE_CONTENT_TEXT: &str = "content";

/// Reads the canonical Markdown text from a Loro note room document.
pub fn read_note_content(doc: &LoroDoc) -> String {
    doc.get_text(NOTE_CONTENT_TEXT).to_string()
}

/// Updates the canonical Markdown text in a Loro note room document and commits if changed.
pub fn write_note_content(doc: &LoroDoc, markdown: &str) -> Result<bool> {
    let text = doc.get_text(NOTE_CONTENT_TEXT);
    if text.to_string() == markdown {
        return Ok(false);
    }
    text.update(markdown, Default::default())
        .context("update note content")?;
    doc.commit();
    Ok(true)
}

/// Saves text in the version the writer saw, retaining concurrent operations
/// already in the current document. Returns the version the writer produced,
/// which a file projection uses to identify the Markdown it originally saw.
pub(crate) fn apply_note_edit_at_version(
    store: &mut CheckpointStore,
    current: &LoroDoc,
    base: &VersionVector,
    expected: Option<&str>,
    markdown: &str,
    now_ms: i64,
) -> Result<VersionVector> {
    let latest = current.oplog_vv();
    ensure!(latest.includes_vv(base), "note edit base is unavailable");
    let branch = if base == &latest {
        None
    } else {
        let branch = current.fork_at(&current.vv_to_frontiers(base))?;
        let author = current.peer_id();
        if latest.get(&author) == base.get(&author) {
            branch.set_peer_id(author)?;
        }
        branch.set_record_timestamp(true);
        branch.set_change_merge_interval(30);
        Some(branch)
    };
    let edited = branch.as_ref().unwrap_or(current);
    let text = edited.get_text(NOTE_CONTENT_TEXT);
    if let Some(expected) = expected {
        ensure!(
            text.to_string() == expected,
            "note source does not match edit base"
        );
        if expected == markdown {
            return Ok(latest);
        }
    }
    text.update(markdown, Default::default())
        .context("update note Markdown")?;
    edited.get_map("note").insert("updated_at_ms", now_ms)?;
    edited.commit();

    let written_version = edited.oplog_vv();
    if let Some(branch) = branch {
        current.import(&branch.export(loro::ExportMode::updates(base))?)?;
        let fork_author = branch.peer_id();
        if fork_author != current.peer_id() {
            store.record_local_fork_author(fork_author)?;
            let _ = crate::group::register_fork_author(store, fork_author);
        }
    }
    Ok(written_version)
}

#[doc(hidden)]
pub mod perf_counters {
    use super::*;

    static CATALOG_LOADS: AtomicUsize = AtomicUsize::new(0);
    static ASSETS_CATALOG_LOADS: AtomicUsize = AtomicUsize::new(0);
    static SETTINGS_CATALOG_LOADS: AtomicUsize = AtomicUsize::new(0);
    static HAS_DOCUMENT_QUERIES: AtomicUsize = AtomicUsize::new(0);

    pub(super) fn inc_catalog_loads() {
        CATALOG_LOADS.fetch_add(1, Ordering::Relaxed);
    }

    pub(super) fn inc_assets_catalog_loads() {
        ASSETS_CATALOG_LOADS.fetch_add(1, Ordering::Relaxed);
    }

    pub(super) fn inc_settings_catalog_loads() {
        SETTINGS_CATALOG_LOADS.fetch_add(1, Ordering::Relaxed);
    }

    pub(crate) fn inc_has_document_queries() {
        HAS_DOCUMENT_QUERIES.fetch_add(1, Ordering::Relaxed);
    }

    pub fn has_document_queries() -> usize {
        HAS_DOCUMENT_QUERIES.load(Ordering::Relaxed)
    }

    pub fn reset_has_document_queries() {
        HAS_DOCUMENT_QUERIES.store(0, Ordering::Relaxed);
    }

    #[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
    pub struct CatalogLoadCounts {
        pub notes: usize,
        pub assets: usize,
        pub settings: usize,
    }

    pub fn snapshot() -> CatalogLoadCounts {
        CatalogLoadCounts {
            notes: CATALOG_LOADS.load(Ordering::Relaxed),
            assets: ASSETS_CATALOG_LOADS.load(Ordering::Relaxed),
            settings: SETTINGS_CATALOG_LOADS.load(Ordering::Relaxed),
        }
    }

    impl CatalogLoadCounts {
        pub fn since(self, earlier: Self) -> Self {
            Self {
                notes: self.notes.saturating_sub(earlier.notes),
                assets: self.assets.saturating_sub(earlier.assets),
                settings: self.settings.saturating_sub(earlier.settings),
            }
        }
    }
}

pub fn remote_version_token(
    vv: &VersionVector,
    local_author: u64,
    local_fork_authors: &HashSet<u64>,
    current_member_id: Option<Uuid>,
    people: Option<&People>,
) -> String {
    remote_version_token_with_npub(
        vv,
        local_author,
        local_fork_authors,
        current_member_id,
        None,
        people,
    )
}

pub fn remote_version_token_with_npub(
    vv: &VersionVector,
    local_author: u64,
    local_fork_authors: &HashSet<u64>,
    current_member_id: Option<Uuid>,
    current_npub: Option<&str>,
    people: Option<&People>,
) -> String {
    let mut entries: Vec<(u64, i32)> = vv
        .iter()
        .filter_map(|(&peer_id, &counter)| {
            if counter <= 0 || peer_id == local_author || local_fork_authors.contains(&peer_id) {
                return None;
            }
            if let Some(people) = people {
                match people.author_for_peer_id(peer_id) {
                    Some(PeerAuthor::Nostr(member))
                        if current_npub.is_some_and(|npub| member.npub == npub) =>
                    {
                        return None;
                    }
                    Some(PeerAuthor::Person(person))
                        if current_member_id.is_some_and(|id| person.id == id) =>
                    {
                        return None;
                    }
                    _ => {}
                }
            }
            Some((peer_id, counter))
        })
        .collect();
    entries.sort_unstable_by_key(|(peer_id, _)| *peer_id);
    entries
        .into_iter()
        .map(|(peer_id, counter)| format!("{peer_id}:{counter}"))
        .collect::<Vec<_>>()
        .join(",")
}

pub const CATALOG_ROOM: &str = "catalog";
pub const ASSETS_ROOM: &str = "assets";
pub const SETTINGS_ROOM: &str = "settings";
pub const NOTE_ROOM_PREFIX: &str = "note/";
const SETTINGS_ROOT_MAP: &str = "settings";

pub fn note_room(note_id: Uuid) -> String {
    format!("{NOTE_ROOM_PREFIX}{note_id}")
}

pub fn parse_note_room_uuid(room: &str) -> Option<Uuid> {
    let id = room
        .strip_prefix(NOTE_ROOM_PREFIX)
        .and_then(|raw| Uuid::parse_str(raw).ok())?;
    (room == note_room(id)).then_some(id)
}
const PATHS: &str = "paths";
const HASHES: &str = "hashes";
const SIZES: &str = "sizes";
const TOMBSTONES: &str = "tombstones";
const DRAFTS: &str = "drafts";

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct CatalogEntry {
    pub document: Uuid,
    pub path: WorkspacePath,
}

pub struct Catalog {
    paths: BTreeMap<Uuid, WorkspacePath>,
    tombstones: BTreeSet<Uuid>,
    drafts: BTreeSet<Uuid>,
}

impl Catalog {
    pub fn contains_active(document: &LoroDoc, id: Uuid) -> bool {
        contains_active_id(document, id)
    }

    pub(crate) fn active_ids(document: &LoroDoc) -> Result<HashSet<Uuid>> {
        let LoroValue::Map(paths) = document.get_map(PATHS).get_deep_value() else {
            bail!("invalid workspace catalog");
        };
        let LoroValue::Map(tombstones) = document.get_map(TOMBSTONES).get_deep_value() else {
            bail!("invalid workspace tombstones");
        };
        let mut active = HashSet::with_capacity(paths.len());
        for (key, value) in paths.iter() {
            if !matches!(value, LoroValue::String(_)) {
                continue;
            }
            if matches!(tombstones.get(key), Some(LoroValue::Bool(true))) {
                continue;
            }
            if let Ok(id) = canonical_id(key) {
                active.insert(id);
            }
        }
        Ok(active)
    }

    pub(crate) fn note_download_counts(
        document: &LoroDoc,
        store: &CheckpointStore,
        scope: &crate::path_scope::PathScope,
    ) -> Result<(u64, u64)> {
        let LoroValue::Map(paths) = document.get_map(PATHS).get_deep_value() else {
            bail!("invalid workspace catalog");
        };
        let LoroValue::Map(tombstones) = document.get_map(TOMBSTONES).get_deep_value() else {
            bail!("invalid workspace tombstones");
        };
        let drafts = match document.get_map(DRAFTS).get_deep_value() {
            LoroValue::Map(map) => map,
            _ => bail!("invalid workspace drafts"),
        };
        let present = store.present_note_rooms()?;
        if scope.is_unrestricted() {
            let mut received = 0u64;
            let mut total = 0u64;
            for (key, value) in paths.iter() {
                let _ = canonical_id(key)?;
                let LoroValue::String(_) = value else {
                    bail!("invalid catalog entry");
                };
                if let Some(tombstone) = tombstones.get(key) {
                    ensure!(
                        matches!(tombstone, LoroValue::Bool(true)),
                        "invalid tombstone"
                    );
                    continue;
                }
                if matches!(drafts.get(key), Some(LoroValue::Bool(true))) {
                    continue;
                }
                total += 1;
                if present.contains(&format!("note/{key}")) {
                    received += 1;
                }
            }
            return Ok((received, total));
        }

        let mut active: Vec<(String, WorkspacePath)> = Vec::new();
        for (key, value) in paths.iter() {
            let _ = canonical_id(key)?;
            let LoroValue::String(raw_path) = value else {
                bail!("invalid catalog entry");
            };
            if let Some(tombstone) = tombstones.get(key) {
                ensure!(
                    matches!(tombstone, LoroValue::Bool(true)),
                    "invalid tombstone"
                );
                continue;
            }
            if matches!(drafts.get(key), Some(LoroValue::Bool(true))) {
                continue;
            }
            active.push((key.clone(), WorkspacePath::parse(raw_path)?));
        }
        let all_paths: Vec<&WorkspacePath> = active.iter().map(|(_, wp)| wp).collect();
        let resolver = crate::logical_path::PathResolver::new(all_paths);
        let mut received = 0u64;
        let mut total = 0u64;
        for (key, wp) in &active {
            if scope.matches_workspace_path(wp, &resolver) {
                total += 1;
                if present.contains(&format!("note/{key}")) {
                    received += 1;
                }
            }
        }
        Ok((received, total))
    }

    pub(crate) fn record_insert(&mut self, id: Uuid, path: WorkspacePath) {
        self.paths.insert(id, path);
    }

    pub(crate) fn record_move(&mut self, id: Uuid, new_path: WorkspacePath) {
        self.paths.insert(id, new_path);
    }

    pub(crate) fn record_delete(&mut self, id: Uuid) {
        self.tombstones.insert(id);
        self.drafts.remove(&id);
    }

    pub fn is_draft(&self, id: Uuid) -> bool {
        self.drafts.contains(&id)
    }

    pub fn load(document: &LoroDoc) -> Result<Self> {
        perf_counters::inc_catalog_loads();
        let LoroValue::Map(paths) = document.get_map(PATHS).get_deep_value() else {
            bail!("invalid workspace catalog");
        };
        let LoroValue::Map(tombstones) = document.get_map(TOMBSTONES).get_deep_value() else {
            bail!("invalid workspace tombstones");
        };
        let drafts_map = match document.get_map(DRAFTS).get_deep_value() {
            LoroValue::Map(map) => map,
            _ => bail!("invalid workspace drafts"),
        };
        let paths = paths
            .iter()
            .map(|(key, value)| {
                let id = canonical_id(key)?;
                let LoroValue::String(path) = value else {
                    bail!("invalid catalog entry");
                };
                Ok((id, WorkspacePath::parse(path)?))
            })
            .collect::<Result<BTreeMap<_, _>>>()?;
        let tombstones = tombstones
            .iter()
            .map(|(key, value)| {
                let id = canonical_id(key)?;
                ensure!(matches!(value, LoroValue::Bool(true)), "invalid tombstone");
                Ok(id)
            })
            .collect::<Result<BTreeSet<_>>>()?;
        let mut drafts = BTreeSet::new();
        for (key, value) in drafts_map.iter() {
            let id = canonical_id(key)?;
            match value {
                LoroValue::Bool(true) => {
                    drafts.insert(id);
                }
                LoroValue::Bool(false) => {}
                _ => bail!("invalid draft flag"),
            }
        }
        Ok(Self {
            paths,
            tombstones,
            drafts,
        })
    }

    /// Reject changes that erase a tombstone. In-place path updates (`Catalog::move_path`)
    /// are allowed so moves and renames preserve note UUID, edit history, and `created_by`.
    pub fn validate_successor(&self, candidate: &Self) -> Result<()> {
        ensure!(
            self.tombstones.is_subset(&candidate.tombstones),
            "catalog removed a tombstone"
        );
        Ok(())
    }

    /// Updates an active document's mounted path in place without changing its UUID.
    pub fn move_path(
        &self,
        document: &LoroDoc,
        id: Uuid,
        new_path: &WorkspacePath,
        commit_message: Option<&str>,
    ) -> Result<()> {
        ensure!(
            self.paths.contains_key(&id) && !self.tombstones.contains(&id),
            "cannot move unknown or tombstoned workspace document"
        );
        document
            .get_map(PATHS)
            .insert(&id.to_string(), new_path.as_str())?;
        if let Some(msg) = commit_message {
            document.set_next_commit_message(msg);
        }
        document.commit();
        Ok(())
    }

    pub fn insert(&self, document: &LoroDoc, id: Uuid, path: &WorkspacePath) -> Result<()> {
        self.insert_with_message(document, id, path, None)
    }

    pub fn insert_with_message(
        &self,
        document: &LoroDoc,
        id: Uuid,
        path: &WorkspacePath,
        commit_message: Option<&str>,
    ) -> Result<()> {
        ensure!(
            !self.paths.contains_key(&id) && !self.tombstones.contains(&id),
            "document ID is already in use"
        );
        document
            .get_map(PATHS)
            .insert(&id.to_string(), path.as_str())?;
        if let Some(msg) = commit_message {
            document.set_next_commit_message(msg);
        }
        document.commit();
        Ok(())
    }

    pub fn insert_draft(
        &self,
        document: &LoroDoc,
        id: Uuid,
        path: &WorkspacePath,
        commit_message: Option<&str>,
    ) -> Result<()> {
        ensure!(
            !self.paths.contains_key(&id) && !self.tombstones.contains(&id),
            "document ID is already in use"
        );
        let key = id.to_string();
        document.get_map(PATHS).insert(&key, path.as_str())?;
        document.get_map(DRAFTS).insert(&key, true)?;
        if let Some(msg) = commit_message {
            document.set_next_commit_message(msg);
        }
        document.commit();
        Ok(())
    }

    pub fn set_draft(
        &self,
        document: &LoroDoc,
        id: Uuid,
        is_draft: bool,
        commit_message: Option<&str>,
    ) -> Result<()> {
        ensure!(
            self.paths.contains_key(&id) && !self.tombstones.contains(&id),
            "cannot update draft state of unknown or tombstoned workspace document"
        );
        let key = id.to_string();
        if is_draft {
            document.get_map(DRAFTS).insert(&key, true)?;
        } else {
            document.get_map(DRAFTS).delete(&key)?;
        }
        if let Some(msg) = commit_message {
            document.set_next_commit_message(msg);
        }
        document.commit();
        Ok(())
    }

    pub fn publish_and_optionally_move(
        &self,
        document: &LoroDoc,
        id: Uuid,
        new_path: Option<&WorkspacePath>,
        commit_message: Option<&str>,
    ) -> Result<()> {
        ensure!(
            self.paths.contains_key(&id) && !self.tombstones.contains(&id),
            "cannot publish unknown or tombstoned workspace document"
        );
        let key = id.to_string();
        document.get_map(DRAFTS).delete(&key)?;
        if let Some(path) = new_path {
            document.get_map(PATHS).insert(&key, path.as_str())?;
        }
        if let Some(msg) = commit_message {
            document.set_next_commit_message(msg);
        }
        document.commit();
        Ok(())
    }

    /// Moves any unpublished drafts whose path collides with `claimed_keys` to non-colliding
    /// paths in the same directory so published writes/moves never shadow or vanish drafts.
    pub fn evict_colliding_drafts(
        &mut self,
        document: &LoroDoc,
        claimed_keys: &HashSet<String>,
        commit_message: Option<&str>,
    ) -> Result<bool> {
        if claimed_keys.is_empty() || self.drafts.is_empty() {
            return Ok(false);
        }
        let colliding: Vec<CatalogEntry> = self
            .all_entries()
            .filter(|entry| {
                self.is_draft(entry.document) && claimed_keys.contains(&entry.path.comparison_key())
            })
            .collect();
        if colliding.is_empty() {
            return Ok(false);
        }
        let mut used: HashSet<String> = self
            .all_entries()
            .map(|entry| entry.path.comparison_key())
            .collect();
        used.extend(claimed_keys.iter().cloned());
        for draft_entry in colliding {
            let dir = draft_entry.path.parent_dir();
            let stem = draft_entry
                .path
                .as_str()
                .rsplit('/')
                .next()
                .unwrap_or("note")
                .strip_suffix(".md")
                .unwrap_or("note");
            let moved = WorkspacePath::parse_normalized(
                &crate::workspace_path::select_note_storage_path(dir, stem, &used),
            )?;
            used.insert(moved.comparison_key());
            self.move_path(document, draft_entry.document, &moved, commit_message)?;
            self.record_move(draft_entry.document, moved);
        }
        Ok(true)
    }

    pub fn delete(&self, document: &LoroDoc, id: Uuid) -> Result<()> {
        self.delete_with_message(document, id, None)
    }

    pub fn delete_with_message(
        &self,
        document: &LoroDoc,
        id: Uuid,
        commit_message: Option<&str>,
    ) -> Result<()> {
        self.paths.get(&id).context("unknown workspace document")?;
        document.get_map(TOMBSTONES).insert(&id.to_string(), true)?;
        if let Some(msg) = commit_message {
            document.set_next_commit_message(msg);
        }
        document.commit();
        Ok(())
    }

    /// Published (non-tombstoned, non-draft) entries in deterministic UUID order.
    pub fn entries(&self) -> impl Iterator<Item = CatalogEntry> + '_ {
        self.paths
            .iter()
            .filter(|(id, _)| !self.tombstones.contains(id) && !self.drafts.contains(id))
            .map(|(id, path)| CatalogEntry {
                document: *id,
                path: path.clone(),
            })
    }

    /// All non-tombstoned entries (published + drafts) in published-first, then UUID order.
    pub fn all_entries(&self) -> impl Iterator<Item = CatalogEntry> + '_ {
        let published = self
            .paths
            .iter()
            .filter(|(id, _)| !self.tombstones.contains(id) && !self.drafts.contains(id));
        let drafts = self
            .paths
            .iter()
            .filter(|(id, _)| !self.tombstones.contains(id) && self.drafts.contains(id));
        published.chain(drafts).map(|(id, path)| CatalogEntry {
            document: *id,
            path: path.clone(),
        })
    }

    pub(crate) fn note_rooms(&self, store: &CheckpointStore) -> Result<Vec<(bool, String)>> {
        let present = store.present_note_rooms()?;
        let start_key = crate::start_page::resolve_store_start_page_storage_path(store)
            .ok()
            .flatten()
            .map(|wp| wp.comparison_key());
        let entries: Vec<_> = self.all_entries().collect();
        // The on-disk checkpoints are the resume cursor. Fetch missing notes
        // first, prioritizing the group's start page, while still exchanging
        // known notes to pick up concurrent edits.
        Ok(crate::start_page::prioritize_note_rooms(
            entries.iter().map(|entry| (entry.document, &entry.path)),
            &present,
            start_key.as_deref(),
        ))
    }

    pub fn tombstoned_entries(&self) -> impl Iterator<Item = CatalogEntry> + '_ {
        self.paths
            .iter()
            .filter(|(id, _)| self.tombstones.contains(id))
            .map(|(id, path)| CatalogEntry {
                document: *id,
                path: path.clone(),
            })
    }

    /// Published-only path claims.
    pub fn claims(&self) -> BTreeMap<String, Vec<CatalogEntry>> {
        let mut claims = BTreeMap::<String, Vec<CatalogEntry>>::new();
        for entry in self.entries() {
            claims
                .entry(entry.path.comparison_key())
                .or_default()
                .push(entry);
        }
        claims
    }

    /// All non-tombstoned path claims (published + drafts), ordered published-first.
    pub fn all_claims(&self) -> BTreeMap<String, Vec<CatalogEntry>> {
        let mut claims = BTreeMap::<String, Vec<CatalogEntry>>::new();
        for entry in self.all_entries() {
            claims
                .entry(entry.path.comparison_key())
                .or_default()
                .push(entry);
        }
        claims
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct AssetEntry {
    pub document: Uuid,
    pub path: AssetPath,
    pub blake3_hash: [u8; 32],
    pub byte_len: u64,
}

impl AssetEntry {
    pub fn blake3_hex(&self) -> String {
        blake3::Hash::from_bytes(self.blake3_hash)
            .to_hex()
            .to_string()
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
struct AssetRecord {
    path: AssetPath,
    blake3_hash: [u8; 32],
    byte_len: u64,
}

pub struct AssetsCatalog {
    records: BTreeMap<Uuid, AssetRecord>,
    tombstones: BTreeSet<Uuid>,
}

impl AssetsCatalog {
    pub fn contains_active(document: &LoroDoc, id: Uuid) -> bool {
        contains_active_id(document, id)
    }

    pub(crate) fn record_insert(
        &mut self,
        id: Uuid,
        path: AssetPath,
        blake3_hash: [u8; 32],
        byte_len: u64,
    ) {
        self.records.insert(
            id,
            AssetRecord {
                path,
                blake3_hash,
                byte_len,
            },
        );
    }

    pub(crate) fn record_tombstone(&mut self, id: Uuid) {
        self.tombstones.insert(id);
    }

    pub fn load(document: &LoroDoc) -> Result<Self> {
        perf_counters::inc_assets_catalog_loads();
        let LoroValue::Map(paths) = document.get_map(PATHS).get_deep_value() else {
            bail!("invalid assets catalog");
        };
        let LoroValue::Map(hashes) = document.get_map(HASHES).get_deep_value() else {
            bail!("invalid assets hashes");
        };
        let LoroValue::Map(sizes) = document.get_map(SIZES).get_deep_value() else {
            bail!("invalid assets sizes");
        };
        let LoroValue::Map(tombstones) = document.get_map(TOMBSTONES).get_deep_value() else {
            bail!("invalid assets tombstones");
        };
        let tombstones = tombstones
            .iter()
            .map(|(key, value)| {
                let id = canonical_id(key)?;
                ensure!(matches!(value, LoroValue::Bool(true)), "invalid tombstone");
                Ok(id)
            })
            .collect::<Result<BTreeSet<_>>>()?;
        let mut records = BTreeMap::new();
        for (key, value) in paths.iter() {
            let id = canonical_id(key)?;
            let LoroValue::String(path) = value else {
                bail!("invalid asset catalog entry");
            };
            let path = AssetPath::parse(path)?;
            let is_tombstoned = tombstones.contains(&id);
            let blake3_hash = match hashes.get(key) {
                Some(LoroValue::String(hex)) => *blake3::Hash::from_hex(hex.as_str())
                    .map_err(|_| anyhow::anyhow!("invalid asset blake3 hash"))?
                    .as_bytes(),
                None if is_tombstoned => [0u8; 32],
                _ => bail!("missing or invalid asset blake3 hash for {id}"),
            };
            let byte_len = match sizes.get(key) {
                Some(LoroValue::I64(len)) if *len >= 0 => *len as u64,
                None if is_tombstoned => 0,
                _ => bail!("missing or invalid asset byte_len for {id}"),
            };
            records.insert(
                id,
                AssetRecord {
                    path,
                    blake3_hash,
                    byte_len,
                },
            );
        }
        Ok(Self {
            records,
            tombstones,
        })
    }

    pub fn validate_successor(&self, candidate: &Self) -> Result<()> {
        ensure!(
            self.tombstones.is_subset(&candidate.tombstones),
            "assets catalog removed a tombstone"
        );
        for (id, rec) in &self.records {
            let next = candidate
                .records
                .get(id)
                .ok_or_else(|| anyhow::anyhow!("assets catalog removed an existing entry"))?;
            ensure!(
                next.path == rec.path,
                "assets catalog changed an existing path"
            );
            if !self.tombstones.contains(id) {
                ensure!(
                    next.blake3_hash == rec.blake3_hash && next.byte_len == rec.byte_len,
                    "assets catalog mutated an existing entry digest"
                );
            }
        }
        Ok(())
    }

    pub fn insert(
        &self,
        document: &LoroDoc,
        id: Uuid,
        path: &AssetPath,
        blake3_hash: [u8; 32],
        byte_len: u64,
    ) -> Result<()> {
        ensure!(
            !self.records.contains_key(&id) && !self.tombstones.contains(&id),
            "asset ID is already in use"
        );
        let key = id.to_string();
        let hex = blake3::Hash::from_bytes(blake3_hash).to_hex().to_string();
        document.get_map(PATHS).insert(&key, path.as_str())?;
        document.get_map(HASHES).insert(&key, hex.as_str())?;
        document.get_map(SIZES).insert(&key, byte_len as i64)?;
        document.commit();
        Ok(())
    }

    pub fn tombstone(&self, document: &LoroDoc, id: Uuid) -> Result<()> {
        ensure!(self.records.contains_key(&id), "unknown asset ID");
        document.get_map(TOMBSTONES).insert(&id.to_string(), true)?;
        document.commit();
        Ok(())
    }

    pub fn entries(&self) -> impl Iterator<Item = AssetEntry> + '_ {
        self.records
            .iter()
            .filter(|(id, _)| !self.tombstones.contains(id))
            .map(|(id, rec)| AssetEntry {
                document: *id,
                path: rec.path.clone(),
                blake3_hash: rec.blake3_hash,
                byte_len: rec.byte_len,
            })
    }

    pub fn tombstoned_entries(&self) -> impl Iterator<Item = AssetEntry> + '_ {
        self.records
            .iter()
            .filter(|(id, _)| self.tombstones.contains(id))
            .map(|(id, rec)| AssetEntry {
                document: *id,
                path: rec.path.clone(),
                blake3_hash: rec.blake3_hash,
                byte_len: rec.byte_len,
            })
    }

    pub fn claims(&self) -> BTreeMap<String, Vec<AssetEntry>> {
        let mut claims = BTreeMap::<String, Vec<AssetEntry>>::new();
        for entry in self.entries() {
            claims
                .entry(entry.path.comparison_key())
                .or_default()
                .push(entry);
        }
        claims
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct SettingsEntry {
    pub document: Uuid,
    pub path: SettingsPath,
}

pub struct SettingsCatalog {
    paths: BTreeMap<Uuid, SettingsPath>,
    tombstones: BTreeSet<Uuid>,
}

impl SettingsCatalog {
    pub fn contains_active(document: &LoroDoc, id: Uuid) -> bool {
        contains_active_id(document, id)
    }

    pub fn active_path(document: &LoroDoc, id: Uuid) -> Result<Option<SettingsPath>> {
        let key = id.to_string();
        if matches!(
            document.get_map(TOMBSTONES).get(&key),
            Some(ValueOrContainer::Value(LoroValue::Bool(true)))
        ) {
            return Ok(None);
        }
        match document.get_map(PATHS).get(&key) {
            Some(ValueOrContainer::Value(LoroValue::String(raw))) => {
                if raw.starts_with(".commands/") {
                    return Ok(None);
                }
                Ok(Some(SettingsPath::parse(&raw)?))
            }
            _ => Ok(None),
        }
    }

    pub(crate) fn record_insert(&mut self, id: Uuid, path: SettingsPath) {
        self.paths.insert(id, path);
    }

    pub(crate) fn record_tombstone(&mut self, id: Uuid) {
        self.tombstones.insert(id);
    }

    pub fn load(document: &LoroDoc) -> Result<Self> {
        perf_counters::inc_settings_catalog_loads();
        let LoroValue::Map(paths) = document.get_map(PATHS).get_deep_value() else {
            bail!("invalid settings catalog");
        };
        let LoroValue::Map(tombstones) = document.get_map(TOMBSTONES).get_deep_value() else {
            bail!("invalid settings tombstones");
        };
        let mut parsed_paths = BTreeMap::new();
        for (key, value) in paths.iter() {
            let id = canonical_id(key)?;
            let LoroValue::String(path) = value else {
                bail!("invalid settings catalog entry");
            };
            // Ignore historical `.commands/` entries that remain in CRDT history after removal.
            if path.starts_with(".commands/") {
                continue;
            }
            parsed_paths.insert(id, SettingsPath::parse(path.as_str())?);
        }
        let paths = parsed_paths;
        let tombstones = tombstones
            .iter()
            .map(|(key, value)| {
                let id = canonical_id(key)?;
                ensure!(matches!(value, LoroValue::Bool(true)), "invalid tombstone");
                Ok(id)
            })
            .collect::<Result<BTreeSet<_>>>()?;
        Ok(Self { paths, tombstones })
    }

    pub fn validate_successor(&self, candidate: &Self) -> Result<()> {
        ensure!(
            self.tombstones.is_subset(&candidate.tombstones),
            "settings catalog removed a tombstone"
        );
        for (id, path) in &self.paths {
            ensure!(
                candidate.paths.get(id) == Some(path),
                "settings catalog changed an existing path"
            );
        }
        Ok(())
    }

    pub fn insert(&self, document: &LoroDoc, id: Uuid, path: &SettingsPath) -> Result<()> {
        ensure!(
            !self.paths.contains_key(&id) && !self.tombstones.contains(&id),
            "settings ID is already in use"
        );
        document
            .get_map(PATHS)
            .insert(&id.to_string(), path.as_str())?;
        document.commit();
        Ok(())
    }

    pub fn tombstone(&self, document: &LoroDoc, id: Uuid) -> Result<()> {
        ensure!(self.paths.contains_key(&id), "unknown settings ID");
        document.get_map(TOMBSTONES).insert(&id.to_string(), true)?;
        document.commit();
        Ok(())
    }

    pub fn entries(&self) -> impl Iterator<Item = SettingsEntry> + '_ {
        self.paths
            .iter()
            .filter(|(id, _)| !self.tombstones.contains(id))
            .map(|(id, path)| SettingsEntry {
                document: *id,
                path: path.clone(),
            })
    }

    pub fn tombstoned_entries(&self) -> impl Iterator<Item = SettingsEntry> + '_ {
        self.paths
            .iter()
            .filter(|(id, _)| self.tombstones.contains(id))
            .map(|(id, path)| SettingsEntry {
                document: *id,
                path: path.clone(),
            })
    }

    pub fn claims(&self) -> BTreeMap<String, Vec<SettingsEntry>> {
        let mut claims = BTreeMap::<String, Vec<SettingsEntry>>::new();
        for entry in self.entries() {
            claims
                .entry(entry.path.comparison_key())
                .or_default()
                .push(entry);
        }
        claims
    }
}

fn contains_active_id(document: &LoroDoc, id: Uuid) -> bool {
    let key = id.to_string();
    let has_path = matches!(
        document.get_map(PATHS).get(&key),
        Some(loro::ValueOrContainer::Value(LoroValue::String(_)))
    );
    if !has_path {
        return false;
    }
    !matches!(
        document.get_map(TOMBSTONES).get(&key),
        Some(loro::ValueOrContainer::Value(LoroValue::Bool(true)))
    )
}

pub fn read_settings_json(document: &LoroDoc) -> Result<JsonMap<String, JsonValue>> {
    let deep = document.get_map(SETTINGS_ROOT_MAP).get_deep_value();
    match loro_value_to_json(&deep) {
        JsonValue::Object(map) => Ok(map),
        _ => bail!("invalid settings map"),
    }
}

pub fn apply_settings_json(document: &LoroDoc, next: &JsonMap<String, JsonValue>) -> Result<()> {
    let root = document.get_map(SETTINGS_ROOT_MAP);
    sync_loro_map(&root, next)?;
    document.commit();
    Ok(())
}

/// Merges keys from `source` into `target` without overwriting existing keys in `target`
/// (recursing into nested JSON objects so disjoint keys in sub-maps are both preserved).
pub fn merge_settings_json(target: &LoroDoc, source: &LoroDoc) -> Result<bool> {
    let src_map = read_settings_json(source)?;
    if src_map.is_empty() {
        return Ok(false);
    }
    let mut dst_map = read_settings_json(target)?;
    let changed = merge_json_objects(&mut dst_map, &src_map);
    if changed {
        apply_settings_json(target, &dst_map)?;
    }
    Ok(changed)
}

fn merge_json_objects(
    target: &mut JsonMap<String, JsonValue>,
    source: &JsonMap<String, JsonValue>,
) -> bool {
    let mut changed = false;
    for (key, src_val) in source {
        match target.get_mut(key) {
            Some(JsonValue::Object(dst_obj)) if src_val.is_object() => {
                if let JsonValue::Object(src_obj) = src_val {
                    changed |= merge_json_objects(dst_obj, src_obj);
                }
            }
            Some(_) => {}
            None => {
                target.insert(key.clone(), src_val.clone());
                changed = true;
            }
        }
    }
    changed
}

fn sync_loro_map(map: &LoroMap, next: &JsonMap<String, JsonValue>) -> Result<()> {
    let existing_keys: Vec<String> = match map.get_deep_value() {
        LoroValue::Map(existing) => existing.keys().cloned().collect(),
        _ => Vec::new(),
    };
    for key in existing_keys {
        if !next.contains_key(&key) {
            map.delete(&key)?;
        }
    }
    for (key, value) in next {
        match value {
            JsonValue::Object(child_obj) => {
                let existing_is_map = matches!(
                    map.get(key),
                    Some(ValueOrContainer::Container(loro::Container::Map(_)))
                );
                if !existing_is_map && map.get(key).is_some() {
                    map.delete(key)?;
                }
                let child_map = map.ensure_mergeable_map(key)?;
                sync_loro_map(&child_map, child_obj)?;
            }
            other => {
                let desired = json_to_loro_value(other);
                let unchanged = map
                    .get(key)
                    .and_then(|v| match v {
                        ValueOrContainer::Value(val) => Some(val == desired),
                        ValueOrContainer::Container(_) => Some(false),
                    })
                    .unwrap_or(false);
                if !unchanged {
                    map.insert(key, desired)?;
                }
            }
        }
    }
    Ok(())
}

fn loro_value_to_json(value: &LoroValue) -> JsonValue {
    match value {
        LoroValue::Null => JsonValue::Null,
        LoroValue::Bool(b) => JsonValue::Bool(*b),
        LoroValue::Double(d) => serde_json::Number::from_f64(*d)
            .map(JsonValue::Number)
            .unwrap_or(JsonValue::Null),
        LoroValue::I64(i) => JsonValue::Number((*i).into()),
        LoroValue::String(s) => JsonValue::String((**s).clone()),
        LoroValue::List(items) => JsonValue::Array(items.iter().map(loro_value_to_json).collect()),
        LoroValue::Map(entries) => {
            let mut out = JsonMap::new();
            for (k, v) in entries.iter() {
                out.insert(k.clone(), loro_value_to_json(v));
            }
            JsonValue::Object(out)
        }
        LoroValue::Binary(_) | LoroValue::Container(_) => JsonValue::Null,
    }
}

fn json_to_loro_value(value: &JsonValue) -> LoroValue {
    match value {
        JsonValue::Null => LoroValue::Null,
        JsonValue::Bool(b) => LoroValue::Bool(*b),
        JsonValue::Number(n) => {
            if let Some(i) = n.as_i64() {
                LoroValue::I64(i)
            } else if let Some(f) = n.as_f64() {
                LoroValue::Double(f)
            } else {
                LoroValue::Null
            }
        }
        JsonValue::String(s) => LoroValue::from(s.as_str()),
        JsonValue::Array(items) => {
            LoroValue::from(items.iter().map(json_to_loro_value).collect::<Vec<_>>())
        }
        JsonValue::Object(entries) => {
            let mut map = std::collections::HashMap::new();
            for (k, v) in entries {
                map.insert(k.clone(), json_to_loro_value(v));
            }
            LoroValue::from(map)
        }
    }
}

fn canonical_id(value: &str) -> Result<Uuid> {
    let id = Uuid::parse_str(value)?;
    ensure!(id.to_string() == value, "noncanonical document ID");
    Ok(id)
}
