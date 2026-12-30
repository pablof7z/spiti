use std::{
    collections::{BTreeMap, BTreeSet},
    time::{SystemTime, UNIX_EPOCH},
};

use anyhow::{Result, bail, ensure};
use loro::VersionVector;
use uuid::Uuid;

use crate::{
    checkpoint::{CheckpointStore, FileProjection, RoomCheckpoint, RoomStore},
    group::{PEOPLE_ROOM, People, PeopleFile},
    markdown::{MarkdownRoot, ProjectionOutcome},
    workspace::{
        ASSETS_ROOM, AssetEntry, AssetsCatalog, CATALOG_ROOM, Catalog, CatalogEntry, SETTINGS_ROOM,
        SettingsCatalog, SettingsEntry, apply_settings_json, merge_settings_json,
        read_settings_json,
    },
    workspace_path::{AssetPath, SettingsPath, WorkspacePath},
};

pub(crate) struct PrefetchedDiskNote {
    path: WorkspacePath,
    hash: Option<String>,
}

pub(crate) struct PrefetchedDiskAsset {
    path: AssetPath,
    fingerprint: Option<(blake3::Hash, u64)>,
}

pub(crate) struct PrefetchedDiskSettings {
    path: SettingsPath,
    hash: Option<String>,
}

fn prefetch_disk_notes(files: &MarkdownRoot, paths: &[String]) -> Result<Vec<PrefetchedDiskNote>> {
    let mut out = Vec::with_capacity(paths.len());
    for raw in paths {
        let path = WorkspacePath::parse(raw)?;
        let hash = files
            .read(&path)
            .ok()
            .flatten()
            .map(|text| blake3::hash(text.as_bytes()).to_hex().to_string());
        out.push(PrefetchedDiskNote { path, hash });
    }
    Ok(out)
}

fn prefetch_disk_assets(files: &MarkdownRoot, paths: &[String]) -> Vec<PrefetchedDiskAsset> {
    let mut out = Vec::with_capacity(paths.len());
    for raw in paths {
        let Ok(path) = AssetPath::parse(raw) else {
            continue;
        };
        let fingerprint = files.fingerprint_asset(&path).ok().flatten();
        out.push(PrefetchedDiskAsset { path, fingerprint });
    }
    out
}

fn prefetch_disk_settings(files: &MarkdownRoot, paths: &[String]) -> Vec<PrefetchedDiskSettings> {
    let mut out = Vec::with_capacity(paths.len());
    for raw in paths {
        let Ok(path) = SettingsPath::parse(raw) else {
            continue;
        };
        let hash = files
            .read_settings(&path)
            .ok()
            .flatten()
            .map(|text| blake3::hash(text.as_bytes()).to_hex().to_string());
        out.push(PrefetchedDiskSettings { path, hash });
    }
    out
}

struct CatalogCache {
    doc: RoomCheckpoint,
    catalog: Catalog,
    claims: BTreeMap<String, Vec<CatalogEntry>>,
}

impl CatalogCache {
    fn load(store: &CheckpointStore) -> Result<Self> {
        let doc = store.load(CATALOG_ROOM)?;
        let catalog = Catalog::load(&doc.document)?;
        let claims = catalog.claims();
        Ok(Self {
            doc,
            catalog,
            claims,
        })
    }

    fn record_insert(&mut self, id: Uuid, path: WorkspacePath) {
        let key = path.comparison_key();
        self.catalog.record_insert(id, path.clone());
        self.claims
            .entry(key)
            .or_default()
            .push(CatalogEntry { document: id, path });
    }

    fn record_move(&mut self, id: Uuid, old_path: &WorkspacePath, new_path: WorkspacePath) {
        let old_key = old_path.comparison_key();
        if let Some(group) = self.claims.get_mut(&old_key) {
            group.retain(|entry| entry.document != id);
            if group.is_empty() {
                self.claims.remove(&old_key);
            }
        }
        let new_key = new_path.comparison_key();
        self.catalog.record_move(id, new_path.clone());
        self.claims.entry(new_key).or_default().push(CatalogEntry {
            document: id,
            path: new_path,
        });
    }

    fn record_delete(&mut self, id: Uuid, path: &WorkspacePath) {
        let key = path.comparison_key();
        self.catalog.record_delete(id);
        if let Some(group) = self.claims.get_mut(&key) {
            group.retain(|entry| entry.document != id);
            if group.is_empty() {
                self.claims.remove(&key);
            }
        }
    }
}

/// Asset catalog update prepared for the caller's SQLite transaction.
/// Binary bytes live strictly on disk in `LocalBlobStore` (never in Loro).
pub struct PreparedAsset {
    pub id: Uuid,
    pub blake3_hash: [u8; 32],
    pub byte_len: u64,
    catalog: RoomCheckpoint,
}

impl PreparedAsset {
    pub fn checkpoints(&self) -> [(&str, &RoomCheckpoint); 1] {
        [(ASSETS_ROOM, &self.catalog)]
    }
}

/// Prepare a metadata-only asset catalog entry (reusing an existing identical
/// `(path, blake3_hash)` entry or tombstoning any replaced entry at that path).
pub fn prepare_blob_asset(
    store: &CheckpointStore,
    path: &AssetPath,
    blake3_hash: [u8; 32],
    byte_len: u64,
) -> Result<PreparedAsset> {
    let catalog_doc = store.load(ASSETS_ROOM)?;
    let catalog = AssetsCatalog::load(&catalog_doc.document)?;
    let claims = catalog.claims();
    let matches = claims
        .get(&path.comparison_key())
        .map(Vec::as_slice)
        .unwrap_or_default();
    if matches.len() > 1 {
        for duplicate in &matches[1..] {
            catalog.tombstone(&catalog_doc.document, duplicate.document)?;
        }
    }
    let id = if let Some(entry) = matches.first() {
        if entry.path == *path && entry.blake3_hash == blake3_hash && entry.byte_len == byte_len {
            entry.document
        } else {
            catalog.tombstone(&catalog_doc.document, entry.document)?;
            let id = Uuid::new_v4();
            AssetsCatalog::load(&catalog_doc.document)?.insert(
                &catalog_doc.document,
                id,
                path,
                blake3_hash,
                byte_len,
            )?;
            id
        }
    } else {
        let id = Uuid::new_v4();
        catalog.insert(&catalog_doc.document, id, path, blake3_hash, byte_len)?;
        id
    };
    Ok(PreparedAsset {
        id,
        blake3_hash,
        byte_len,
        catalog: catalog_doc,
    })
}

pub(crate) fn store_has_unrestricted_scope(store: &CheckpointStore) -> Result<bool> {
    let Some(bytes) = store.setting("endpoint_key")? else {
        return Ok(true);
    };
    let arr: [u8; 32] = bytes
        .try_into()
        .map_err(|_| anyhow::anyhow!("invalid endpoint key"))?;
    let own = iroh::SecretKey::from_bytes(&arr).public();
    Ok(crate::group_mobile::read_own_scope_locked(store, Some(own))?.is_unrestricted())
}

fn ensure_unrestricted_folder_scope(store: &CheckpointStore) -> Result<()> {
    ensure!(
        store_has_unrestricted_scope(store)?,
        "folder reconciliation is not supported for path-scoped peers"
    );
    Ok(())
}

pub struct FolderProjection<'a> {
    store: &'a mut CheckpointStore,
    files: &'a MarkdownRoot,
}

impl<'a> FolderProjection<'a> {
    pub fn new(store: &'a mut CheckpointStore, files: &'a MarkdownRoot) -> Self {
        Self { store, files }
    }

    /// Ensures `file_projection` belongs to the currently opened folder.
    /// If the folder identity changed (or was never recorded), clears stale
    /// projections so existing CRDT notes/assets are projected into the new
    /// folder instead of being tombstoned as missing.
    pub fn ensure_folder_identity(&mut self) -> Result<bool> {
        let current = self.files.folder_identity()?;
        let stored = self.store.setting("projected-folder-id")?;
        if stored.as_deref() != Some(current.as_bytes()) {
            self.store.reset_folder_projections(current.as_bytes())?;
            return Ok(true);
        }
        Ok(false)
    }

    /// Reconciles all Markdown notes between disk and CRDT storage.
    /// Returns `true` if any CRDT room or disk file changed, `false` if already in sync.
    pub fn reconcile_notes(&mut self) -> Result<bool> {
        ensure_unrestricted_folder_scope(self.store)?;
        let local_unlinked = self.files.uses_ignore_rules() && !self.store.contains(PEOPLE_ROOM)?;
        let (mut changed, paths, mut catalog_vv) = self.prepare_reconcile_notes()?;
        let mut pending_checked = Vec::new();
        changed |= self.reconcile_note_batch(&paths, &mut catalog_vv, &mut pending_checked)?;
        changed |= self.flush_pending_checked_sync(&pending_checked)?;
        if !local_unlinked {
            changed |= self.reconcile_assets()?;
            changed |= self.reconcile_settings()?;
        } else {
            let disk_settings = self.files.list_settings()?;
            if !disk_settings.is_empty() {
                let (settings_changed, settings_paths, mut settings_vv) =
                    self.prepare_reconcile_existing_settings_only(disk_settings)?;
                changed |= settings_changed;
                changed |= self.reconcile_settings_batch(&settings_paths, &mut settings_vv)?;
            }
        }
        Ok(changed)
    }

    /// Reconciles all Markdown notes, assets, and settings between disk and CRDT storage
    /// in bounded chunks, releasing and yielding the store mutex between chunks so concurrent
    /// readers and sync tasks are not starved during large folder passes.
    pub fn reconcile_notes_chunked(
        store: &std::sync::Mutex<CheckpointStore>,
        files: &MarkdownRoot,
    ) -> Result<bool> {
        const RECONCILE_CHUNK_SIZE: usize = 64;
        let lock_err = || anyhow::anyhow!("could not open folder checkpoints");
        let local_unlinked = {
            let guard = store.lock().map_err(|_| lock_err())?;
            ensure_unrestricted_folder_scope(&guard)?;
            files.uses_ignore_rules() && !guard.contains(PEOPLE_ROOM)?
        };
        // Walk the filesystem once *outside* `store.lock()` so concurrent CLI reads
        // and P2P sync tasks are never blocked behind directory traversal.
        let disk = files.list_all_with_options(!local_unlinked)?;
        let (mut changed, paths, mut catalog_vv) = {
            let mut guard = store.lock().map_err(|_| lock_err())?;
            FolderProjection::new(&mut guard, files)
                .prepare_reconcile_notes_with_disk_paths(disk.notes)?
        };
        let mut pending_checked = Vec::new();
        for chunk in paths.chunks(RECONCILE_CHUNK_SIZE) {
            // Read and hash unchanged files *outside* `store.lock()` so concurrent
            // presence/sync/CLI readers are not blocked behind disk I/O or blake3.
            let prefetched = prefetch_disk_notes(files, chunk)?;
            std::thread::yield_now();
            let mut guard = store.lock().map_err(|_| lock_err())?;
            changed |= FolderProjection::new(&mut guard, files).reconcile_prefetched_note_batch(
                &prefetched,
                &mut catalog_vv,
                &mut pending_checked,
            )?;
        }
        if !pending_checked.is_empty() {
            std::thread::yield_now();
            let mut guard = store.lock().map_err(|_| lock_err())?;
            changed |= FolderProjection::new(&mut guard, files)
                .flush_pending_checked_sync(&pending_checked)?;
        }
        if !local_unlinked {
            let (assets_changed, asset_paths, mut assets_vv) = {
                std::thread::yield_now();
                let mut guard = store.lock().map_err(|_| lock_err())?;
                FolderProjection::new(&mut guard, files)
                    .prepare_reconcile_assets_with_disk_paths(disk.assets)?
            };
            changed |= assets_changed;
            for chunk in asset_paths.chunks(RECONCILE_CHUNK_SIZE) {
                let prefetched = prefetch_disk_assets(files, chunk);
                std::thread::yield_now();
                let mut guard = store.lock().map_err(|_| lock_err())?;
                changed |= FolderProjection::new(&mut guard, files)
                    .reconcile_prefetched_asset_batch(&prefetched, &mut assets_vv)?;
            }
            let (settings_changed, settings_paths, mut settings_vv) = {
                std::thread::yield_now();
                let mut guard = store.lock().map_err(|_| lock_err())?;
                FolderProjection::new(&mut guard, files)
                    .prepare_reconcile_settings_with_disk_paths(disk.settings)?
            };
            changed |= settings_changed;
            for chunk in settings_paths.chunks(RECONCILE_CHUNK_SIZE) {
                let prefetched = prefetch_disk_settings(files, chunk);
                std::thread::yield_now();
                let mut guard = store.lock().map_err(|_| lock_err())?;
                changed |= FolderProjection::new(&mut guard, files)
                    .reconcile_prefetched_settings_batch(&prefetched, &mut settings_vv)?;
            }
        } else if !disk.settings.is_empty() {
            let (settings_changed, settings_paths, mut settings_vv) = {
                std::thread::yield_now();
                let mut guard = store.lock().map_err(|_| lock_err())?;
                FolderProjection::new(&mut guard, files)
                    .prepare_reconcile_existing_settings_only(disk.settings)?
            };
            changed |= settings_changed;
            for chunk in settings_paths.chunks(RECONCILE_CHUNK_SIZE) {
                let prefetched = prefetch_disk_settings(files, chunk);
                std::thread::yield_now();
                let mut guard = store.lock().map_err(|_| lock_err())?;
                changed |= FolderProjection::new(&mut guard, files)
                    .reconcile_prefetched_settings_batch(&prefetched, &mut settings_vv)?;
            }
        }
        Ok(changed)
    }

    fn cleanup_tombstoned_notes(&mut self) -> Result<bool> {
        let mut changed = false;
        let catalog = Catalog::load(&self.store.load(CATALOG_ROOM)?.document)?;
        let active_claims = catalog.claims();
        for entry in catalog.tombstoned_entries() {
            let room = format!("note/{}", entry.document);
            let Some(mut job) = self.store.projection(&room)? else {
                continue;
            };
            let Some(expected_hex) = job.expected.as_deref() else {
                continue;
            };
            let key = entry.path.comparison_key();
            let active_owns_disk = active_claims.get(&key).is_some_and(|claims| {
                claims.iter().any(|active| {
                    self.store
                        .projection(&format!("note/{}", active.document))
                        .ok()
                        .flatten()
                        .and_then(|j| j.expected)
                        .is_some()
                })
            });
            if active_owns_disk {
                job.expected = None;
                job.pending = false;
                self.store.save_with_projection(&[], Some(&job))?;
                continue;
            }
            let expected = blake3::Hash::from_hex(expected_hex)?;
            match self.files.remove_if_unmodified(&entry.path, expected) {
                Ok(true) => {
                    job.expected = None;
                    job.pending = false;
                    self.store.save_with_projection(&[], Some(&job))?;
                    changed = true;
                }
                Ok(false) => {
                    if active_claims.contains_key(&key) {
                        job.expected = None;
                        job.pending = false;
                        self.store.save_with_projection(&[], Some(&job))?;
                    }
                }
                Err(_) => {
                    eprintln!("Deferred tombstoned note cleanup");
                }
            }
        }
        Ok(changed)
    }

    /// Reconciles active catalog entries whose path changed in place (remote or conflict moves)
    /// against `file_projection` BEFORE `reconcile_note_batch` runs, so moved notes are never
    /// tombstoned as missing disk files or duplicated at their old path.
    ///
    /// Runs in two phases (unlink all old paths first, then project all new paths) so A<->B
    /// swaps and A->B->C rename chains never collide on disk.
    fn reconcile_remote_moves(&mut self) -> Result<bool> {
        let mut changed = false;
        let catalog = Catalog::load(&self.store.load(CATALOG_ROOM)?.document)?;
        let entries: Vec<_> = catalog.entries().collect();

        // Track which disk paths are already owned by another active note's current projection
        // so we never merge or unlink a sibling active note's file.
        let mut active_disk_owners: BTreeMap<String, String> = BTreeMap::new();
        for entry in &entries {
            let room = format!("note/{}", entry.document);
            if let Some(job) = self.store.projection(&room)?
                && job.path == entry.path.as_str()
                && job.expected.is_some()
            {
                active_disk_owners.insert(entry.path.comparison_key(), room);
            }
        }

        let mut staged_moves: Vec<(FileProjection, RoomCheckpoint)> = Vec::new();
        for entry in entries {
            let room = format!("note/{}", entry.document);
            let Some(mut job) = self.store.projection(&room)? else {
                continue;
            };
            if job.path == entry.path.as_str() {
                continue;
            }
            let Ok(old_path) = WorkspacePath::parse(&job.path) else {
                continue;
            };
            let checkpoint = self.store.load(&room)?;
            let old_key = old_path.comparison_key();
            let owned_by_other_active = active_disk_owners
                .get(&old_key)
                .is_some_and(|owner| owner != &room);
            if job.expected.is_some() && !owned_by_other_active {
                let old_disk = self.files.read(&old_path)?;
                if let Some(disk_text) = old_disk.as_deref() {
                    let observed_hash = blake3::hash(disk_text.as_bytes());
                    let observed = observed_hash.to_hex().to_string();
                    if job.expected.as_deref() != Some(observed.as_str()) {
                        // Preserve any local external edit made at the old path before moving it.
                        let base = VersionVector::decode(&job.expected_version).unwrap_or_default();
                        let _ = crate::workspace::apply_note_edit_at_version(
                            self.store,
                            &checkpoint.document,
                            &base,
                            None,
                            disk_text,
                            unix_timestamp_ms(),
                        )?;
                        self.store.save(&room, &checkpoint)?;
                    }
                    // Unlink old path first (required on case-insensitive APFS for case-only
                    // renames where RENAME_SWAP preserves old casing and RENAME_EXCL fails).
                    match self.files.remove_if_unmodified(&old_path, observed_hash) {
                        Ok(true) => {}
                        Ok(false) | Err(_) => {
                            // File changed concurrently between read and unlink; defer to next pass.
                            continue;
                        }
                    }
                }
            }
            job.path = entry.path.as_str().to_owned();
            job.expected = None;
            job.expected_version = checkpoint.document.oplog_vv().encode();
            job.pending = true;
            self.store.save_with_projection(&[], Some(&job))?;
            staged_moves.push((job, checkpoint));
            changed = true;
        }

        for (job, checkpoint) in staged_moves {
            self.finish_projection(job, &checkpoint)?;
        }
        Ok(changed)
    }

    pub(crate) fn prepare_reconcile_notes(&mut self) -> Result<(bool, Vec<String>, Vec<u8>)> {
        let disk_paths = self.files.list()?;
        self.prepare_reconcile_notes_with_disk_paths(disk_paths)
    }

    pub(crate) fn prepare_reconcile_notes_with_disk_paths(
        &mut self,
        disk_paths: BTreeSet<String>,
    ) -> Result<(bool, Vec<String>, Vec<u8>)> {
        ensure_unrestricted_folder_scope(self.store)?;
        let mut changed = false;
        let current_folder = self.files.folder_identity()?;
        match self.store.setting("projected-folder-id")? {
            Some(stored) if stored != current_folder.as_bytes() => {
                self.store
                    .reset_folder_projections(current_folder.as_bytes())?;
            }
            None => {
                self.store
                    .set_setting("projected-folder-id", current_folder.as_bytes())?;
            }
            Some(_) => {}
        }

        changed |= self.resolve_catalog_conflicts()?;
        changed |= self.cleanup_tombstoned_notes()?;
        changed |= self.reconcile_remote_moves()?;

        let catalog_doc = self.store.load(CATALOG_ROOM)?;
        let mut catalog = Catalog::load(&catalog_doc.document)?;
        let mut disk_keys = BTreeSet::new();
        for path in &disk_paths {
            if let Ok(parsed) = WorkspacePath::parse(path) {
                disk_keys.insert(parsed.comparison_key());
            }
        }
        changed |=
            self.reconcile_disk_renames(&catalog_doc, &mut catalog, &disk_paths, &disk_keys)?;
        let catalog_vv = catalog_doc.document.oplog_vv().encode();
        let mut paths = disk_paths;
        for entry in catalog.entries() {
            if !disk_keys.contains(&entry.path.comparison_key()) {
                paths.insert(entry.path.as_str().to_owned());
            }
        }
        Ok((changed, paths.into_iter().collect(), catalog_vv))
    }

    /// Detects on-disk note renames/moves (e.g. Finder or shell `mv`) where a previously
    /// projected note vanished from its old path and a new disk file appeared with the exact
    /// same content hash, updating `Catalog` in place so note UUID, edit history, `created_by`,
    /// and sibling `plugin/<note_uuid>` sidecar data survive without copying or orphaning.
    fn reconcile_disk_renames(
        &mut self,
        catalog_doc: &RoomCheckpoint,
        catalog: &mut Catalog,
        disk_paths: &BTreeSet<String>,
        disk_keys: &BTreeSet<String>,
    ) -> Result<bool> {
        let claims = catalog.claims();
        let mut missing_by_hash: BTreeMap<
            String,
            std::collections::VecDeque<(Uuid, WorkspacePath, FileProjection)>,
        > = BTreeMap::new();
        for group in claims.values() {
            if group.len() != 1 {
                continue;
            }
            let entry = &group[0];
            if disk_keys.contains(&entry.path.comparison_key()) {
                continue;
            }
            let room = format!("note/{}", entry.document);
            let Some(job) = self.store.projection(&room)? else {
                continue;
            };
            if job.pending || job.path != entry.path.as_str() {
                continue;
            }
            let Some(expected_hash) = job.expected.clone() else {
                continue;
            };
            missing_by_hash
                .entry(expected_hash)
                .or_default()
                .push_back((entry.document, entry.path.clone(), job));
        }
        if missing_by_hash.is_empty() {
            return Ok(false);
        }

        let mut new_disk_paths: Vec<WorkspacePath> = Vec::new();
        for raw_path in disk_paths {
            let Ok(parsed) = WorkspacePath::parse(raw_path) else {
                continue;
            };
            if !claims.contains_key(&parsed.comparison_key()) {
                new_disk_paths.push(parsed);
            }
        }
        if new_disk_paths.is_empty() {
            return Ok(false);
        }

        let mut claimed_new_keys: std::collections::HashSet<String> =
            std::collections::HashSet::new();
        let mut planned_moves: Vec<(Uuid, WorkspacePath, FileProjection)> = Vec::new();
        for new_path in new_disk_paths {
            let Some(text) = self.files.read(&new_path)? else {
                continue;
            };
            let disk_hash = blake3::hash(text.as_bytes()).to_hex().to_string();
            let Some(candidates) = missing_by_hash.get_mut(&disk_hash) else {
                continue;
            };
            while let Some((doc_id, old_path, mut job)) = candidates.pop_front() {
                if self.files.read(&old_path)?.is_some() {
                    continue;
                }
                claimed_new_keys.insert(new_path.comparison_key());
                job.path = new_path.as_str().to_owned();
                job.job = Uuid::new_v4();
                job.expected = Some(disk_hash);
                job.pending = false;
                planned_moves.push((doc_id, new_path, job));
                break;
            }
        }
        if planned_moves.is_empty() {
            return Ok(false);
        }

        let _ = catalog.evict_colliding_drafts(&catalog_doc.document, &claimed_new_keys, None)?;
        let mut moved_projections: Vec<FileProjection> = Vec::with_capacity(planned_moves.len());
        for (doc_id, new_path, job) in planned_moves {
            catalog.move_path(&catalog_doc.document, doc_id, &new_path, None)?;
            catalog.record_move(doc_id, new_path);
            moved_projections.push(job);
        }
        self.store
            .save_with_projections(&[(CATALOG_ROOM, catalog_doc)], &moved_projections)?;
        Ok(true)
    }

    pub(crate) fn reconcile_prefetched_note_batch(
        &mut self,
        items: &[PrefetchedDiskNote],
        catalog_vv: &mut Vec<u8>,
        pending_checked: &mut Vec<(WorkspacePath, Option<String>, String)>,
    ) -> Result<bool> {
        ensure_unrestricted_folder_scope(self.store)?;
        let mut changed = false;
        let current_vv = self.store.load(CATALOG_ROOM)?.document.oplog_vv().encode();
        if current_vv != *catalog_vv {
            changed |= self.resolve_catalog_conflicts()?;
            changed |= self.cleanup_tombstoned_notes()?;
            changed |= self.reconcile_remote_moves()?;
        }
        let mut cache: Option<CatalogCache> = None;
        for item in items {
            if let Some(observed_hash) = item.hash.as_deref() {
                if cache.is_none() {
                    cache = Some(CatalogCache::load(self.store)?);
                }
                let loaded = cache.as_ref().expect("catalog cache loaded");
                let claims = loaded
                    .claims
                    .get(&item.path.comparison_key())
                    .map(Vec::as_slice)
                    .unwrap_or_default();
                if claims.len() == 1 && claims[0].path == item.path {
                    let room = format!("note/{}", claims[0].document);
                    if let Some(previous) = self.store.projection(&room)?
                        && !previous.pending
                        && previous.expected.as_deref() == Some(observed_hash)
                        && let Some((applied_version, false)) =
                            self.store.applied_version_and_pending(&room)?
                        && previous.expected_version == applied_version
                    {
                        continue;
                    }
                }
            }
            match self.reconcile_external_with_cache(&item.path, &mut cache, pending_checked) {
                Ok(did_change) => changed |= did_change,
                Err(_) => {
                    cache = None;
                    eprintln!("Markdown reconciliation deferred");
                }
            }
        }
        *catalog_vv = match cache {
            Some(cache) => cache.doc.document.oplog_vv().encode(),
            None => self.store.load(CATALOG_ROOM)?.document.oplog_vv().encode(),
        };
        Ok(changed)
    }

    pub(crate) fn reconcile_note_batch(
        &mut self,
        paths: &[String],
        catalog_vv: &mut Vec<u8>,
        pending_checked: &mut Vec<(WorkspacePath, Option<String>, String)>,
    ) -> Result<bool> {
        ensure_unrestricted_folder_scope(self.store)?;
        let mut changed = false;
        let current_vv = self.store.load(CATALOG_ROOM)?.document.oplog_vv().encode();
        if current_vv != *catalog_vv {
            changed |= self.resolve_catalog_conflicts()?;
            changed |= self.cleanup_tombstoned_notes()?;
            changed |= self.reconcile_remote_moves()?;
        }
        let mut cache: Option<CatalogCache> = None;
        for path in paths {
            let parsed = WorkspacePath::parse(path)?;
            match self.reconcile_external_with_cache(&parsed, &mut cache, pending_checked) {
                Ok(did_change) => changed |= did_change,
                Err(_) => {
                    cache = None;
                    eprintln!("Markdown reconciliation deferred");
                }
            }
        }
        *catalog_vv = match cache {
            Some(cache) => cache.doc.document.oplog_vv().encode(),
            None => self.store.load(CATALOG_ROOM)?.document.oplog_vv().encode(),
        };
        Ok(changed)
    }

    fn flush_pending_checked_sync(
        &mut self,
        pending_checked: &[(WorkspacePath, Option<String>, String)],
    ) -> Result<bool> {
        if pending_checked.is_empty() {
            return Ok(false);
        }
        let planned = crate::workspace_ops::plan_checked_sync_updates(
            self.store,
            pending_checked,
            &std::collections::BTreeMap::new(),
        )?;
        if planned.is_empty() {
            return Ok(false);
        }
        let applied = crate::workspace_ops::apply_checked_sync_updates(
            self.store,
            Some(self.files),
            &planned,
        )?;
        Ok(!applied.is_empty())
    }

    /// Deterministically resolves concurrent catalog conflicts (multiple active
    /// UUIDs claiming the same case-folded path) by keeping the lowest UUID at
    /// the original path and moving each losing note to a deterministic
    /// non-colliding conflict path once its document is available locally.
    pub fn resolve_catalog_conflicts(&mut self) -> Result<bool> {
        resolve_catalog_conflicts(self.store)
    }

    /// Reconciles all non-Markdown workspace files between disk and `ASSETS_ROOM`.
    pub fn reconcile_assets(&mut self) -> Result<bool> {
        ensure_unrestricted_folder_scope(self.store)?;
        let (mut changed, paths, mut assets_vv) = self.prepare_reconcile_assets()?;
        changed |= self.reconcile_asset_batch(&paths, &mut assets_vv)?;
        Ok(changed)
    }

    fn cleanup_and_dedup_assets(&mut self) -> Result<bool> {
        let mut changed = false;
        let catalog_doc = self.store.load(ASSETS_ROOM)?;
        let catalog = AssetsCatalog::load(&catalog_doc.document)?;
        let active_claims = catalog.claims();

        for entry in catalog.tombstoned_entries() {
            let proj_key = format!("blob/{}", entry.document);
            let Some(mut job) = self.store.projection(&proj_key)? else {
                continue;
            };
            let Some(expected_hex) = job.expected.as_deref() else {
                continue;
            };
            let key = entry.path.comparison_key();
            let active_owns_disk = active_claims.get(&key).is_some_and(|claims| {
                claims.iter().any(|active| {
                    self.store
                        .projection(&format!("blob/{}", active.document))
                        .ok()
                        .flatten()
                        .and_then(|j| j.expected)
                        .is_some()
                })
            });
            if active_owns_disk {
                job.expected = None;
                job.pending = false;
                self.store.save_with_projection(&[], Some(&job))?;
                continue;
            }
            let expected = blake3::Hash::from_hex(expected_hex)?;
            match self.files.remove_asset_if_unmodified(&entry.path, expected) {
                Ok(true) => {
                    job.expected = None;
                    job.pending = false;
                    self.store.save_with_projection(&[], Some(&job))?;
                    changed = true;
                }
                Ok(false) => {
                    if active_claims.contains_key(&key) {
                        job.expected = None;
                        job.pending = false;
                        self.store.save_with_projection(&[], Some(&job))?;
                    }
                }
                Err(_) => {
                    eprintln!("Deferred tombstoned asset cleanup");
                }
            }
        }

        // Deterministically deduplicate concurrent active asset claims for the same path.
        let blobs = self.store.blob_store().clone();
        for group in active_claims.values() {
            if group.len() <= 1 {
                continue;
            }
            let Some(winner) = group.iter().min_by_key(|entry| entry.document) else {
                continue;
            };
            if !blobs.has_blob(&winner.blake3_hash) {
                continue;
            }
            let current_catalog = AssetsCatalog::load(&catalog_doc.document)?;
            for entry in group {
                if entry.document == winner.document {
                    continue;
                }
                current_catalog.tombstone(&catalog_doc.document, entry.document)?;
                let proj_key = format!("blob/{}", entry.document);
                let cleared = self.store.projection(&proj_key)?.map(|mut job| {
                    job.expected = None;
                    job.pending = false;
                    job
                });
                self.store
                    .save_with_projection(&[(ASSETS_ROOM, &catalog_doc)], cleared.as_ref())?;
                changed = true;
            }
        }
        Ok(changed)
    }

    pub(crate) fn prepare_reconcile_assets(&mut self) -> Result<(bool, Vec<String>, Vec<u8>)> {
        let disk_paths = self.files.list_assets()?;
        self.prepare_reconcile_assets_with_disk_paths(disk_paths)
    }

    pub(crate) fn prepare_reconcile_assets_with_disk_paths(
        &mut self,
        disk_paths: BTreeSet<String>,
    ) -> Result<(bool, Vec<String>, Vec<u8>)> {
        ensure_unrestricted_folder_scope(self.store)?;
        let changed = self.cleanup_and_dedup_assets()?;
        let catalog_doc = self.store.load(ASSETS_ROOM)?;
        let assets_vv = catalog_doc.document.oplog_vv().encode();
        let catalog = AssetsCatalog::load(&catalog_doc.document)?;
        let mut disk_keys = BTreeSet::new();
        for path in &disk_paths {
            if let Ok(parsed) = AssetPath::parse(path) {
                disk_keys.insert(parsed.comparison_key());
            }
        }
        let mut paths = disk_paths;
        for entry in catalog.entries() {
            if !disk_keys.contains(&entry.path.comparison_key()) {
                paths.insert(entry.path.as_str().to_owned());
            }
        }
        Ok((changed, paths.into_iter().collect(), assets_vv))
    }

    pub(crate) fn reconcile_prefetched_asset_batch(
        &mut self,
        items: &[PrefetchedDiskAsset],
        assets_vv: &mut Vec<u8>,
    ) -> Result<bool> {
        ensure_unrestricted_folder_scope(self.store)?;
        let mut changed = false;
        let current_vv = self.store.load(ASSETS_ROOM)?.document.oplog_vv().encode();
        if current_vv != *assets_vv {
            changed |= self.cleanup_and_dedup_assets()?;
        }
        let catalog_doc = self.store.load(ASSETS_ROOM)?;
        let catalog = AssetsCatalog::load(&catalog_doc.document)?;
        let claims = catalog.claims();
        let blobs = self.store.blob_store().clone();
        let mut slow_paths = Vec::new();
        for item in items {
            if let Some((disk_hash, _)) = item.fingerprint
                && let Some(entry) = claims
                    .get(&item.path.comparison_key())
                    .and_then(|group| group.first())
                && disk_hash == blake3::Hash::from_bytes(entry.blake3_hash)
                && blobs.has_blob(&entry.blake3_hash)
                && let Some(existing_job) =
                    self.store.projection(&format!("blob/{}", entry.document))?
                && existing_job
                    .expected
                    .as_deref()
                    .and_then(|hex| blake3::Hash::from_hex(hex).ok())
                    == Some(disk_hash)
            {
                continue;
            }
            slow_paths.push(item.path.as_str().to_owned());
        }
        if !slow_paths.is_empty() {
            changed |= self.reconcile_asset_batch(&slow_paths, assets_vv)?;
        } else {
            *assets_vv = current_vv;
        }
        Ok(changed)
    }

    pub(crate) fn reconcile_asset_batch(
        &mut self,
        paths: &[String],
        assets_vv: &mut Vec<u8>,
    ) -> Result<bool> {
        ensure_unrestricted_folder_scope(self.store)?;
        let mut changed = false;
        let current_vv = self.store.load(ASSETS_ROOM)?.document.oplog_vv().encode();
        if current_vv != *assets_vv {
            changed |= self.cleanup_and_dedup_assets()?;
        }
        let catalog_doc = self.store.load(ASSETS_ROOM)?;
        let mut catalog = AssetsCatalog::load(&catalog_doc.document)?;
        let mut claims = catalog.claims();

        let blobs = self.store.blob_store().clone();
        for raw_path in paths {
            let Ok(path) = AssetPath::parse(raw_path) else {
                continue;
            };
            let disk = match self.files.fingerprint_asset(&path) {
                Ok(fp) => fp,
                Err(_) => continue,
            };
            let key = path.comparison_key();
            let existing = claims.get(&key).and_then(|group| group.first()).cloned();

            match (disk, existing) {
                (Some((disk_hash, disk_len)), None) => {
                    let Some(mut reader) = self.files.open_asset(&path)? else {
                        continue;
                    };
                    let (ingested_hash, ingested_len) = blobs.ingest_reader(&mut reader)?;
                    let id = Uuid::new_v4();
                    catalog.insert(
                        &catalog_doc.document,
                        id,
                        &path,
                        ingested_hash,
                        ingested_len,
                    )?;
                    let proj_key = format!("blob/{id}");
                    let job = FileProjection {
                        room: proj_key,
                        path: path.as_str().to_owned(),
                        job: Uuid::new_v4(),
                        expected: Some(
                            blake3::Hash::from_bytes(ingested_hash).to_hex().to_string(),
                        ),
                        expected_version: Vec::new(),
                        pending: false,
                    };
                    self.store
                        .save_with_projection(&[(ASSETS_ROOM, &catalog_doc)], Some(&job))?;
                    catalog.record_insert(id, path.clone(), ingested_hash, ingested_len);
                    claims.entry(key).or_default().push(AssetEntry {
                        document: id,
                        path,
                        blake3_hash: ingested_hash,
                        byte_len: ingested_len,
                    });
                    let _ = (disk_hash, disk_len);
                    changed = true;
                }
                (Some((disk_hash, _disk_len)), Some(entry)) => {
                    let proj_key = format!("blob/{}", entry.document);
                    let entry_hash = blake3::Hash::from_bytes(entry.blake3_hash);
                    let existing_job = self.store.projection(&proj_key)?;
                    let expected_hash = existing_job
                        .as_ref()
                        .and_then(|j| j.expected.as_deref())
                        .and_then(|hex| blake3::Hash::from_hex(hex).ok());

                    if disk_hash == entry_hash {
                        if !blobs.has_blob(&entry.blake3_hash) {
                            if let Some(mut reader) = self.files.open_asset(&path)? {
                                let _ = blobs.ingest_reader(&mut reader);
                            }
                        }
                        if expected_hash != Some(disk_hash) {
                            let job = FileProjection {
                                room: proj_key,
                                path: entry.path.as_str().to_owned(),
                                job: existing_job.map(|j| j.job).unwrap_or_else(Uuid::new_v4),
                                expected: Some(disk_hash.to_hex().to_string()),
                                expected_version: Vec::new(),
                                pending: false,
                            };
                            self.store.save_with_projection(&[], Some(&job))?;
                        }
                        continue;
                    }

                    if expected_hash == Some(disk_hash) {
                        // Disk matches last projection, so catalog changed remotely -> project blob to disk.
                        if blobs.has_blob(&entry.blake3_hash) {
                            let blob_file = blobs.blob_path(&entry.blake3_hash);
                            let job_id = existing_job.map(|j| j.job).unwrap_or_else(Uuid::new_v4);
                            if matches!(
                                self.files.project_asset_from_file(
                                    job_id,
                                    &entry.path,
                                    expected_hash,
                                    &blob_file,
                                    entry_hash,
                                )?,
                                ProjectionOutcome::Complete
                            ) {
                                let job = FileProjection {
                                    room: proj_key,
                                    path: entry.path.as_str().to_owned(),
                                    job: job_id,
                                    expected: Some(entry_hash.to_hex().to_string()),
                                    expected_version: Vec::new(),
                                    pending: false,
                                };
                                self.store.save_with_projection(&[], Some(&job))?;
                                changed = true;
                            }
                        }
                    } else {
                        // Disk changed locally -> ingest new bytes into blob store, tombstone old entry, insert new entry.
                        let Some(mut reader) = self.files.open_asset(&path)? else {
                            continue;
                        };
                        let (ingested_hash, ingested_len) = blobs.ingest_reader(&mut reader)?;
                        catalog.tombstone(&catalog_doc.document, entry.document)?;
                        catalog.record_tombstone(entry.document);
                        let new_id = Uuid::new_v4();
                        catalog.insert(
                            &catalog_doc.document,
                            new_id,
                            &entry.path,
                            ingested_hash,
                            ingested_len,
                        )?;
                        catalog.record_insert(
                            new_id,
                            entry.path.clone(),
                            ingested_hash,
                            ingested_len,
                        );
                        let cleared_old = existing_job.map(|mut j| {
                            j.expected = None;
                            j.pending = false;
                            j
                        });
                        let new_job = FileProjection {
                            room: format!("blob/{new_id}"),
                            path: entry.path.as_str().to_owned(),
                            job: Uuid::new_v4(),
                            expected: Some(
                                blake3::Hash::from_bytes(ingested_hash).to_hex().to_string(),
                            ),
                            expected_version: Vec::new(),
                            pending: false,
                        };
                        self.store
                            .save_with_projection(&[(ASSETS_ROOM, &catalog_doc)], Some(&new_job))?;
                        if let Some(old) = cleared_old {
                            self.store.save_with_projection(&[], Some(&old))?;
                        }
                        if let Some(group) = claims.get_mut(&key) {
                            group.retain(|e| e.document != entry.document);
                            group.push(AssetEntry {
                                document: new_id,
                                path: entry.path.clone(),
                                blake3_hash: ingested_hash,
                                byte_len: ingested_len,
                            });
                        }
                        changed = true;
                    }
                }
                (None, Some(entry)) => {
                    let proj_key = format!("blob/{}", entry.document);
                    let entry_hash = blake3::Hash::from_bytes(entry.blake3_hash);
                    let existing_job = self.store.projection(&proj_key)?;
                    let expected_hash = existing_job
                        .as_ref()
                        .and_then(|j| j.expected.as_deref())
                        .and_then(|hex| blake3::Hash::from_hex(hex).ok());

                    if expected_hash == Some(entry_hash) {
                        // Previously projected to disk, now deleted on disk -> tombstone all active claims.
                        let matching: Vec<_> = claims.get(&key).cloned().unwrap_or_default();
                        for item in matching {
                            catalog.tombstone(&catalog_doc.document, item.document)?;
                            let item_key = format!("blob/{}", item.document);
                            let item_job = FileProjection {
                                room: item_key.clone(),
                                path: item.path.as_str().to_owned(),
                                job: self
                                    .store
                                    .projection(&item_key)?
                                    .map(|j| j.job)
                                    .unwrap_or_else(Uuid::new_v4),
                                expected: None,
                                expected_version: Vec::new(),
                                pending: false,
                            };
                            self.store.save_with_projection(
                                &[(ASSETS_ROOM, &catalog_doc)],
                                Some(&item_job),
                            )?;
                            catalog.record_tombstone(item.document);
                        }
                        claims.remove(&key);
                        changed = true;
                    } else if blobs.has_blob(&entry.blake3_hash) {
                        // Remote blob is available locally and not yet projected to disk -> project.
                        let blob_file = blobs.blob_path(&entry.blake3_hash);
                        let job_id = existing_job.map(|j| j.job).unwrap_or_else(Uuid::new_v4);
                        if matches!(
                            self.files.project_asset_from_file(
                                job_id,
                                &entry.path,
                                None,
                                &blob_file,
                                entry_hash,
                            )?,
                            ProjectionOutcome::Complete
                        ) {
                            let job = FileProjection {
                                room: proj_key,
                                path: entry.path.as_str().to_owned(),
                                job: job_id,
                                expected: Some(entry_hash.to_hex().to_string()),
                                expected_version: Vec::new(),
                                pending: false,
                            };
                            self.store.save_with_projection(&[], Some(&job))?;
                            changed = true;
                        }
                    }
                }
                (None, None) => {}
            }
        }
        *assets_vv = catalog_doc.document.oplog_vv().encode();

        Ok(changed)
    }

    /// Projects an in-app disk-backed blob immediately to the workspace folder mirror
    /// and updates its `file_projection` entry.
    pub fn project_blob_asset(
        &mut self,
        id: Uuid,
        path: &AssetPath,
        blake3_hash: [u8; 32],
    ) -> Result<()> {
        let proj_key = format!("blob/{id}");
        let blob_file = self.store.blob_store().blob_path(&blake3_hash);
        let desired = blake3::Hash::from_bytes(blake3_hash);
        let previous = self.store.projection(&proj_key)?;
        let expected_hash = previous
            .as_ref()
            .and_then(|j| j.expected.as_deref())
            .and_then(|hex| blake3::Hash::from_hex(hex).ok());
        let job_id = previous.map(|j| j.job).unwrap_or_else(Uuid::new_v4);
        let outcome =
            self.files
                .project_asset_from_file(job_id, path, expected_hash, &blob_file, desired)?;
        let final_job_id = match outcome {
            ProjectionOutcome::Complete => job_id,
            ProjectionOutcome::ExternalEdit | ProjectionOutcome::DisplacedExternalEdit { .. } => {
                let current_hash = self.files.fingerprint_asset(path)?.map(|(h, _)| h);
                let retry_id = Uuid::new_v4();
                ensure!(
                    matches!(
                        self.files.project_asset_from_file(
                            retry_id,
                            path,
                            current_hash,
                            &blob_file,
                            desired,
                        )?,
                        ProjectionOutcome::Complete
                    ),
                    "asset changed concurrently during projection"
                );
                retry_id
            }
        };
        let job = FileProjection {
            room: proj_key,
            path: path.as_str().to_owned(),
            job: final_job_id,
            expected: Some(desired.to_hex().to_string()),
            expected_version: Vec::new(),
            pending: false,
        };
        self.store.save_with_projection(&[], Some(&job))
    }

    /// Reconciles per-directory `.settings.json` files between disk and `SETTINGS_ROOM`.
    pub fn reconcile_settings(&mut self) -> Result<bool> {
        ensure_unrestricted_folder_scope(self.store)?;
        let (mut changed, paths, mut settings_vv) = self.prepare_reconcile_settings()?;
        changed |= self.reconcile_settings_batch(&paths, &mut settings_vv)?;
        Ok(changed)
    }

    fn cleanup_and_dedup_settings(&mut self) -> Result<bool> {
        let mut changed = false;
        let catalog_doc = self.store.load(SETTINGS_ROOM)?;
        let catalog = SettingsCatalog::load(&catalog_doc.document)?;
        let active_claims = catalog.claims();

        // 1. Remove tombstoned `.settings.json` files on disk if unmodified.
        for entry in catalog.tombstoned_entries() {
            let room = format!("settings/{}", entry.document);
            let Some(mut job) = self.store.projection(&room)? else {
                continue;
            };
            let Some(expected_hex) = job.expected.as_deref() else {
                continue;
            };
            let key = entry.path.comparison_key();
            let active_owns_disk = active_claims.get(&key).is_some_and(|claims| {
                claims.iter().any(|active| {
                    self.store
                        .projection(&format!("settings/{}", active.document))
                        .ok()
                        .flatten()
                        .and_then(|j| j.expected)
                        .is_some()
                })
            });
            if active_owns_disk {
                job.expected = None;
                job.pending = false;
                self.store.save_with_projection(&[], Some(&job))?;
                continue;
            }
            let expected = blake3::Hash::from_hex(expected_hex)?;
            match self
                .files
                .remove_settings_if_unmodified(&entry.path, expected)
            {
                Ok(true) => {
                    job.expected = None;
                    job.pending = false;
                    self.store.save_with_projection(&[], Some(&job))?;
                    changed = true;
                }
                Ok(false) => {
                    if active_claims.contains_key(&key) {
                        job.expected = None;
                        job.pending = false;
                        self.store.save_with_projection(&[], Some(&job))?;
                    }
                }
                Err(_) => {
                    eprintln!("Deferred tombstoned settings cleanup");
                }
            }
        }

        // 2. Deterministically deduplicate concurrent active claims by merging
        // losing rooms' keys into `min(uuid)` BEFORE tombstoning losing entries.
        for group in active_claims.values() {
            if group.len() <= 1 {
                continue;
            }
            let Some(winner_id) = group.iter().map(|entry| entry.document).min() else {
                continue;
            };
            let winner_room = format!("settings/{winner_id}");
            if !self.store.contains(&winner_room)? {
                continue;
            }
            let winner_doc = self.store.load(&winner_room)?;
            let mut merged_any = false;
            for entry in group {
                if entry.document == winner_id {
                    continue;
                }
                let loser_room = format!("settings/{}", entry.document);
                if !self.store.contains(&loser_room)? {
                    // Wait until losing room is downloaded so we never drop disjoint keys.
                    continue;
                }
                let loser_doc = self.store.load(&loser_room)?;
                merged_any |= merge_settings_json(&winner_doc.document, &loser_doc.document)?;
                let current_catalog = SettingsCatalog::load(&catalog_doc.document)?;
                current_catalog.tombstone(&catalog_doc.document, entry.document)?;
                let cleared = self.store.projection(&loser_room)?.map(|mut job| {
                    job.expected = None;
                    job.pending = false;
                    job
                });
                let saves: Vec<(&str, &RoomCheckpoint)> = if merged_any {
                    vec![
                        (winner_room.as_str(), &winner_doc),
                        (SETTINGS_ROOM, &catalog_doc),
                    ]
                } else {
                    vec![(SETTINGS_ROOM, &catalog_doc)]
                };
                self.store.save_with_projection(&saves, cleared.as_ref())?;
                merged_any = false;
                changed = true;
            }
        }

        Ok(changed)
    }

    pub(crate) fn prepare_reconcile_settings(&mut self) -> Result<(bool, Vec<String>, Vec<u8>)> {
        let disk_paths = self.files.list_settings()?;
        self.prepare_reconcile_settings_with_disk_paths(disk_paths)
    }

    pub(crate) fn prepare_reconcile_existing_settings_only(
        &mut self,
        disk_paths: BTreeSet<String>,
    ) -> Result<(bool, Vec<String>, Vec<u8>)> {
        ensure_unrestricted_folder_scope(self.store)?;
        let changed = self.cleanup_and_dedup_settings()?;
        let catalog_doc = self.store.load(SETTINGS_ROOM)?;
        let settings_vv = catalog_doc.document.oplog_vv().encode();
        Ok((changed, disk_paths.into_iter().collect(), settings_vv))
    }

    pub(crate) fn prepare_reconcile_settings_with_disk_paths(
        &mut self,
        disk_paths: BTreeSet<String>,
    ) -> Result<(bool, Vec<String>, Vec<u8>)> {
        ensure_unrestricted_folder_scope(self.store)?;
        let changed = self.cleanup_and_dedup_settings()?;
        let catalog_doc = self.store.load(SETTINGS_ROOM)?;
        let settings_vv = catalog_doc.document.oplog_vv().encode();
        let catalog = SettingsCatalog::load(&catalog_doc.document)?;
        let mut disk_keys = BTreeSet::new();
        for path in &disk_paths {
            if let Ok(parsed) = SettingsPath::parse(path) {
                disk_keys.insert(parsed.comparison_key());
            }
        }
        let mut paths = disk_paths;
        for entry in catalog.entries() {
            if !disk_keys.contains(&entry.path.comparison_key()) {
                paths.insert(entry.path.as_str().to_owned());
            }
        }
        Ok((changed, paths.into_iter().collect(), settings_vv))
    }

    pub(crate) fn reconcile_prefetched_settings_batch(
        &mut self,
        items: &[PrefetchedDiskSettings],
        settings_vv: &mut Vec<u8>,
    ) -> Result<bool> {
        ensure_unrestricted_folder_scope(self.store)?;
        let mut changed = false;
        let current_vv = self.store.load(SETTINGS_ROOM)?.document.oplog_vv().encode();
        if current_vv != *settings_vv {
            changed |= self.cleanup_and_dedup_settings()?;
        }
        let catalog_doc = self.store.load(SETTINGS_ROOM)?;
        let catalog = SettingsCatalog::load(&catalog_doc.document)?;
        let settings_claims = catalog.claims();
        let mut slow_paths = Vec::new();
        for item in items {
            if let Some(disk_hex) = item.hash.as_deref()
                && let Some(entry) = settings_claims
                    .get(&item.path.comparison_key())
                    .and_then(|group| group.iter().min_by_key(|entry| entry.document))
            {
                let room = format!("settings/{}", entry.document);
                if let Some(projection) = self.store.projection(&room)?
                    && projection.expected.as_deref() == Some(disk_hex)
                    && !projection.expected_version.is_empty()
                    && let Some((applied_version, false)) =
                        self.store.applied_version_and_pending(&room)?
                    && projection.expected_version == applied_version
                {
                    continue;
                }
            }
            slow_paths.push(item.path.as_str().to_owned());
        }
        if !slow_paths.is_empty() {
            changed |= self.reconcile_settings_batch(&slow_paths, settings_vv)?;
        } else {
            *settings_vv = current_vv;
        }
        Ok(changed)
    }

    pub(crate) fn reconcile_settings_batch(
        &mut self,
        paths: &[String],
        settings_vv: &mut Vec<u8>,
    ) -> Result<bool> {
        ensure_unrestricted_folder_scope(self.store)?;
        let mut changed = false;
        let current_vv = self.store.load(SETTINGS_ROOM)?.document.oplog_vv().encode();
        if current_vv != *settings_vv {
            changed |= self.cleanup_and_dedup_settings()?;
        }
        let catalog_doc = self.store.load(SETTINGS_ROOM)?;
        let mut catalog = SettingsCatalog::load(&catalog_doc.document)?;
        let mut settings_claims = catalog.claims();

        for raw_path in paths {
            let Ok(path) = SettingsPath::parse(raw_path) else {
                continue;
            };
            let key = path.comparison_key();
            let active_entry = settings_claims
                .get(&key)
                .and_then(|group| group.iter().min_by_key(|entry| entry.document))
                .cloned();
            let disk_text = self.files.read_settings(&path)?;

            match (active_entry, disk_text) {
                (None, Some(text)) => {
                    let Ok(serde_json::Value::Object(map)) = serde_json::from_str(&text) else {
                        continue;
                    };
                    if map.is_empty() {
                        continue;
                    }
                    let id = Uuid::new_v4();
                    let room = format!("settings/{id}");
                    catalog.insert(&catalog_doc.document, id, &path)?;
                    let checkpoint = self.store.load(&room)?;
                    apply_settings_json(&checkpoint.document, &map)?;
                    let job = FileProjection {
                        room: room.clone(),
                        path: path.as_str().to_owned(),
                        job: Uuid::new_v4(),
                        expected: Some(blake3::hash(text.as_bytes()).to_hex().to_string()),
                        expected_version: checkpoint.document.oplog_vv().encode(),
                        pending: false,
                    };
                    self.store.save_with_projection(
                        &[(room.as_str(), &checkpoint), (SETTINGS_ROOM, &catalog_doc)],
                        Some(&job),
                    )?;
                    catalog.record_insert(id, path.clone());
                    settings_claims
                        .entry(key)
                        .or_default()
                        .push(SettingsEntry { document: id, path });
                    changed = true;
                }
                (Some(entry), None) => {
                    let room = format!("settings/{}", entry.document);
                    let projection = self.store.projection(&room)?;
                    if projection
                        .as_ref()
                        .and_then(|job| job.expected.as_deref())
                        .is_some()
                    {
                        // Previously projected to disk, now deleted externally -> tombstone.
                        catalog.tombstone(&catalog_doc.document, entry.document)?;
                        let cleared = projection.map(|mut job| {
                            job.expected = None;
                            job.pending = false;
                            job
                        });
                        self.store.save_with_projection(
                            &[(SETTINGS_ROOM, &catalog_doc)],
                            cleared.as_ref(),
                        )?;
                        catalog.record_tombstone(entry.document);
                        if let Some(group) = settings_claims.get_mut(&key) {
                            group.retain(|item| item.document != entry.document);
                            if group.is_empty() {
                                settings_claims.remove(&key);
                            }
                        }
                        changed = true;
                    } else if self.store.contains(&room)? {
                        // Synced from peer, not yet projected to disk -> write `.settings.json`.
                        let checkpoint = self.store.load(&room)?;
                        let map = read_settings_json(&checkpoint.document)?;
                        if map.is_empty() {
                            continue;
                        }
                        let formatted =
                            serde_json::to_string_pretty(&serde_json::Value::Object(map))?;
                        self.project_settings_room(&room, &entry.path, &formatted)?;
                        changed = true;
                    }
                }
                (Some(entry), Some(text)) => {
                    let room = format!("settings/{}", entry.document);
                    let projection = self.store.projection(&room)?;
                    let expected_hex = projection.as_ref().and_then(|j| j.expected.as_deref());
                    let disk_hex = blake3::hash(text.as_bytes()).to_hex().to_string();
                    if expected_hex != Some(disk_hex.as_str()) {
                        // External edit on disk -> import valid JSON object into CRDT room.
                        let Ok(serde_json::Value::Object(map)) = serde_json::from_str(&text) else {
                            continue;
                        };
                        if map.is_empty() {
                            catalog.tombstone(&catalog_doc.document, entry.document)?;
                            let cleared = projection.map(|mut job| {
                                job.expected = None;
                                job.pending = false;
                                job
                            });
                            self.store.save_with_projection(
                                &[(SETTINGS_ROOM, &catalog_doc)],
                                cleared.as_ref(),
                            )?;
                            catalog.record_tombstone(entry.document);
                            if let Some(group) = settings_claims.get_mut(&key) {
                                group.retain(|item| item.document != entry.document);
                                if group.is_empty() {
                                    settings_claims.remove(&key);
                                }
                            }
                            changed = true;
                        } else {
                            let checkpoint = self.store.load(&room)?;
                            apply_settings_json(&checkpoint.document, &map)?;
                            let job = FileProjection {
                                room: room.clone(),
                                path: entry.path.as_str().to_owned(),
                                job: projection.map(|j| j.job).unwrap_or_else(Uuid::new_v4),
                                expected: Some(disk_hex),
                                expected_version: checkpoint.document.oplog_vv().encode(),
                                pending: false,
                            };
                            self.store.save_with_projection(
                                &[(room.as_str(), &checkpoint)],
                                Some(&job),
                            )?;
                            changed = true;
                        }
                    } else if self.store.contains(&room)? {
                        // Disk unchanged since last projection -> project only if CRDT content changed.
                        let checkpoint = self.store.load(&room)?;
                        let current_version = checkpoint.document.oplog_vv().encode();
                        if projection.as_ref().is_some_and(|j| {
                            !j.expected_version.is_empty() && j.expected_version == current_version
                        }) {
                            continue;
                        }
                        let map = read_settings_json(&checkpoint.document)?;
                        if map.is_empty() {
                            continue;
                        }
                        let formatted =
                            serde_json::to_string_pretty(&serde_json::Value::Object(map))?;
                        let crdt_hex = blake3::hash(formatted.as_bytes()).to_hex().to_string();
                        if crdt_hex != disk_hex {
                            self.project_settings_room(&room, &entry.path, &formatted)?;
                            changed = true;
                        }
                    }
                }
                (None, None) => {}
            }
        }
        *settings_vv = catalog_doc.document.oplog_vv().encode();
        Ok(changed)
    }

    /// Projects an in-app `.settings.json` write immediately to disk and updates its projection.
    pub fn project_settings_room(
        &mut self,
        room: &str,
        path: &SettingsPath,
        text: &str,
    ) -> Result<()> {
        let previous = self.store.projection(room)?;
        let expected_hash = previous
            .as_ref()
            .and_then(|j| j.expected.as_deref())
            .and_then(|hex| blake3::Hash::from_hex(hex).ok());
        let job_id = previous.map(|j| j.job).unwrap_or_else(Uuid::new_v4);
        let outcome = self
            .files
            .project_settings(job_id, path, expected_hash, text)?;
        let final_job_id = match outcome {
            ProjectionOutcome::Complete => job_id,
            ProjectionOutcome::ExternalEdit | ProjectionOutcome::DisplacedExternalEdit { .. } => {
                let current_hash = self
                    .files
                    .read_settings(path)?
                    .map(|existing| blake3::hash(existing.as_bytes()));
                let retry_id = Uuid::new_v4();
                ensure!(
                    matches!(
                        self.files
                            .project_settings(retry_id, path, current_hash, text)?,
                        ProjectionOutcome::Complete
                    ),
                    "settings file changed concurrently during projection"
                );
                retry_id
            }
        };
        let hash = blake3::hash(text.as_bytes()).to_hex().to_string();
        let expected_version = if self.store.contains(room)? {
            self.store.load(room)?.document.oplog_vv().encode()
        } else {
            Vec::new()
        };
        let job = FileProjection {
            room: room.to_owned(),
            path: path.as_str().to_owned(),
            job: final_job_id,
            expected: Some(hash),
            expected_version,
            pending: false,
        };
        self.store.save_with_projection(&[], Some(&job))
    }

    /// Removes a tombstoned `.settings.json` file from disk immediately when pruned in-app.
    pub fn remove_projected_settings_room(
        &mut self,
        room: &str,
        path: &SettingsPath,
    ) -> Result<()> {
        let Some(mut job) = self.store.projection(room)? else {
            return Ok(());
        };
        if let Some(expected_hex) = job.expected.as_deref()
            && let Ok(expected) = blake3::Hash::from_hex(expected_hex)
        {
            let _ = self.files.remove_settings_if_unmodified(path, expected);
        }
        job.expected = None;
        job.pending = false;
        self.store.save_with_projection(&[], Some(&job))
    }

    /// Reconciles `.household.json` with the people CRDT room (used by `spiti daemon`).
    pub fn reconcile_people(&mut self) -> Result<()> {
        if !self.store.contains(PEOPLE_ROOM)? {
            return Ok(());
        }
        let checkpoint = self.store.load(PEOPLE_ROOM)?;
        let current = People::load(&checkpoint.document)?;
        let observed = self.files.people_file()?;
        let previous = self.store.setting("projected-people")?;
        if let Some(text) = &observed
            && let Some(base) = &previous
            && text.as_bytes() != base
        {
            current.apply_file_changes(
                &checkpoint.document,
                serde_json::from_slice::<PeopleFile>(base)?,
                serde_json::from_str::<PeopleFile>(text)?,
            )?;
            self.store.save(PEOPLE_ROOM, &checkpoint)?;
        } else if observed.is_some() && previous.is_none() {
            ensure!(
                serde_json::from_str::<PeopleFile>(observed.as_deref().unwrap())? == current.file(),
                "folder already has a different .household.json"
            );
        }
        let latest = People::load(&checkpoint.document)?;
        let desired = serde_json::to_string_pretty(&latest.file())? + "\n";
        if observed.as_deref() != Some(&desired) {
            let hash = observed.as_ref().map(|text| blake3::hash(text.as_bytes()));
            let outcome = self.files.project_people(Uuid::new_v4(), hash, &desired)?;
            ensure!(
                matches!(outcome, ProjectionOutcome::Complete),
                "people file changed during projection"
            );
        }
        self.store
            .set_setting("projected-people", desired.as_bytes())
    }

    /// Incorporates one observed on-disk path. Editors work against the version
    /// last projected there, so their edits branch from that version.
    /// Returns `true` if any CRDT state or disk file changed.
    pub fn reconcile_external(&mut self, path: &WorkspacePath) -> Result<bool> {
        ensure_unrestricted_folder_scope(self.store)?;
        let mut cache = None;
        let mut pending_checked = Vec::new();
        let mut changed =
            self.reconcile_external_with_cache(path, &mut cache, &mut pending_checked)?;
        drop(cache);
        changed |= self.flush_pending_checked_sync(&pending_checked)?;
        Ok(changed)
    }

    fn reconcile_external_with_cache(
        &mut self,
        path: &WorkspacePath,
        cache: &mut Option<CatalogCache>,
        pending_checked: &mut Vec<(WorkspacePath, Option<String>, String)>,
    ) -> Result<bool> {
        let contents = self.files.read(path)?;
        if cache.is_none() {
            *cache = Some(CatalogCache::load(self.store)?);
        }
        let cache = cache.as_mut().expect("catalog cache loaded");
        let claims = cache
            .claims
            .get(&path.comparison_key())
            .map(Vec::as_slice)
            .unwrap_or_default();
        ensure!(claims.len() <= 1, "conflicting workspace paths");
        let Some(entry) = claims.first().cloned() else {
            if let Some(text) = contents {
                // If an unpublished draft currently holds this path, move the draft aside
                // so the external published file claims the path cleanly without merging.
                let claimed = std::collections::HashSet::from([path.comparison_key()]);
                let _ =
                    cache
                        .catalog
                        .evict_colliding_drafts(&cache.doc.document, &claimed, None)?;
                let id = Uuid::new_v4();
                cache.catalog.insert(&cache.doc.document, id, path)?;
                let room = format!("note/{id}");
                let checkpoint = self.store.load(&room)?;
                let now_ms = unix_timestamp_ms();
                let note_map = checkpoint.document.get_map("note");
                note_map.insert("created", true)?;
                note_map.insert("created_at_ms", now_ms)?;
                note_map.insert("updated_at_ms", now_ms)?;
                if let Some(kp) = crate::group_mobile::load_store_nostr_keypair(self.store) {
                    note_map.insert("created_by", kp.npub())?;
                }
                checkpoint.document.get_text("content").insert(0, &text)?;
                checkpoint.document.commit();
                let projection = FileProjection {
                    room: room.clone(),
                    path: path.as_str().to_owned(),
                    job: Uuid::new_v4(),
                    expected: Some(blake3::hash(text.as_bytes()).to_hex().to_string()),
                    expected_version: checkpoint.document.oplog_vv().encode(),
                    pending: false,
                };
                self.store.save_with_projection(
                    &[(CATALOG_ROOM, &cache.doc), (&room, &checkpoint)],
                    Some(&projection),
                )?;
                cache.record_insert(id, path.clone());
                pending_checked.push((path.clone(), None, text));
                return Ok(true);
            }
            return Ok(false);
        };
        let room = format!("note/{}", entry.document);
        let projection = self.store.projection(&room)?;
        // Fast path: unchanged file on disk and unchanged checkpoint version in SQLite.
        // Avoids fetching and deserializing the Loro CRDT snapshot on idle reconciles.
        if entry.path == *path
            && let Some(text) = contents.as_deref()
            && let Some(previous) = projection.as_ref()
            && !previous.pending
        {
            let observed = blake3::hash(text.as_bytes()).to_hex().to_string();
            if previous.expected.as_ref() == Some(&observed)
                && let Some((applied_version, false)) =
                    self.store.applied_version_and_pending(&room)?
                && previous.expected_version == applied_version
            {
                return Ok(false);
            }
        }
        let checkpoint = self.store.load(&room)?;
        if entry.path != *path {
            if let Some(disk_text) = contents {
                // On case-insensitive filesystems (APFS), a stale path from an off-lock
                // directory scan can open a file that was concurrently case-only renamed
                // (e.g. `spiti mv /AlphaNote /alphanote`). Verify the on-disk casing
                // actually matches `path` before treating it as an external rename.
                if !self.files.has_exact_casing(path)? {
                    return Ok(false);
                }
                // Case-only rename on disk (e.g. APFS `Notes.md` -> `notes.md`):
                // update `Catalog::paths[uuid]` in place so UUID, history, and `created_by` survive.
                let observed = blake3::hash(disk_text.as_bytes()).to_hex().to_string();
                let merged_text =
                    if projection.as_ref().and_then(|p| p.expected.as_ref()) == Some(&observed) {
                        checkpoint.document.get_text("content").to_string()
                    } else {
                        let base = projection
                            .as_ref()
                            .map(|job| VersionVector::decode(&job.expected_version))
                            .transpose()?
                            .unwrap_or_default();
                        if checkpoint.document.oplog_vv().includes_vv(&base) {
                            let _ = crate::workspace::apply_note_edit_at_version(
                                self.store,
                                &checkpoint.document,
                                &base,
                                None,
                                &disk_text,
                                unix_timestamp_ms(),
                            )?;
                            checkpoint.document.get_text("content").to_string()
                        } else {
                            disk_text.clone()
                        }
                    };

                cache
                    .catalog
                    .move_path(&cache.doc.document, entry.document, path, None)?;

                let updated_job = FileProjection {
                    room: room.clone(),
                    path: path.as_str().to_owned(),
                    job: Uuid::new_v4(),
                    expected: Some(observed),
                    expected_version: checkpoint.document.oplog_vv().encode(),
                    pending: merged_text != disk_text,
                };
                self.store.save_with_projection(
                    &[(CATALOG_ROOM, &cache.doc), (&room, &checkpoint)],
                    Some(&updated_job),
                )?;
                cache.record_move(entry.document, &entry.path, path.clone());
                if merged_text != disk_text {
                    self.finish_projection(updated_job, &checkpoint)?;
                }
                return Ok(true);
            }
        }
        let Some(mut text) = contents else {
            if let Some(mut job) = projection {
                if job.expected.is_some() && job.path == entry.path.as_str() {
                    cache.catalog.delete(&cache.doc.document, entry.document)?;
                    job.expected = None;
                    job.pending = false;
                    self.store
                        .save_with_projection(&[(CATALOG_ROOM, &cache.doc)], Some(&job))?;
                    cache.record_delete(entry.document, &entry.path);
                    return Ok(true);
                } else if job.pending {
                    self.finish_projection(job, &checkpoint)?;
                    return Ok(true);
                }
            } else if !checkpoint.document.oplog_vv().is_empty() {
                self.persist_note_room(&room, &entry.path, &checkpoint)?;
                return Ok(true);
            }
            return Ok(false);
        };
        let observed = blake3::hash(text.as_bytes()).to_hex().to_string();
        let mut displaced_edit = None;
        if let Some(previous) = projection.as_ref() {
            if previous.expected.as_ref() == Some(&observed) {
                if previous.pending {
                    self.finish_projection(previous.clone(), &checkpoint)?;
                    return Ok(true);
                }
                if previous.expected_version != checkpoint.document.oplog_vv().encode() {
                    self.persist_note_room(&room, &entry.path, &checkpoint)?;
                    return Ok(true);
                }
                return Ok(false);
            }
            if previous.pending {
                if let Some(displaced) = self.files.displaced(path, previous.job)? {
                    let hash = blake3::hash(displaced.as_bytes());
                    let matching_expected = previous
                        .expected
                        .as_ref()
                        .is_some_and(|expected| expected == &hash.to_hex().to_string());
                    if !matching_expected && displaced != text {
                        displaced_edit = Some((previous.job, hash));
                        text = displaced;
                    } else if matching_expected {
                        self.files.remove_displaced(path, previous.job, hash)?;
                        let mut updated = previous.clone();
                        updated.expected = Some(observed);
                        self.finish_projection(updated, &checkpoint)?;
                        return Ok(true);
                    }
                }
                if displaced_edit.is_none()
                    && checkpoint.document.get_text("content").to_string() == text
                {
                    self.finish_projection(previous.clone(), &checkpoint)?;
                    return Ok(true);
                }
            }
        } else if !checkpoint.document.oplog_vv().is_empty()
            && checkpoint.document.get_text("content").to_string() == text
        {
            // File already matches the CRDT content (e.g. first open against an already-synced folder).
            let projection = FileProjection {
                room,
                path: path.as_str().to_owned(),
                job: Uuid::new_v4(),
                expected: Some(observed),
                expected_version: checkpoint.document.oplog_vv().encode(),
                pending: false,
            };
            self.store.save_with_projection(&[], Some(&projection))?;
            return Ok(false);
        }
        let before_markdown = checkpoint.document.get_text("content").to_string();
        let base = projection
            .as_ref()
            .map(|job| VersionVector::decode(&job.expected_version))
            .transpose()?
            .unwrap_or_default();
        let written_version = crate::workspace::apply_note_edit_at_version(
            self.store,
            &checkpoint.document,
            &base,
            None,
            &text,
            unix_timestamp_ms(),
        )?;
        let after_markdown = checkpoint.document.get_text("content").to_string();
        let job = FileProjection {
            room,
            path: path.as_str().to_owned(),
            job: Uuid::new_v4(),
            expected: Some(observed),
            expected_version: written_version.encode(),
            pending: true,
        };
        self.store
            .save_with_projection(&[(&job.room, &checkpoint)], Some(&job))?;
        self.finish_projection(job, &checkpoint)?;
        if let Some((id, hash)) = displaced_edit {
            self.files.remove_displaced(path, id, hash)?;
        }
        if before_markdown != after_markdown {
            pending_checked.push((path.clone(), Some(before_markdown), after_markdown));
        }
        Ok(true)
    }

    /// Projects an already-saved note room to disk, falling back to CRDT
    /// reconciliation if an external edit occurred concurrently on disk.
    pub fn project_or_reconcile_room(
        &mut self,
        room: &str,
        checkpoint: &RoomCheckpoint,
    ) -> Result<()> {
        let Some(path) = self.note_path(room)? else {
            return Ok(());
        };
        self.project_or_reconcile_room_at_path(room, &path, checkpoint)
    }

    /// Projects an already-saved note room whose canonical `path` is already
    /// known, avoiding a redundant `CATALOG_ROOM` load.
    pub(crate) fn project_or_reconcile_room_at_path(
        &mut self,
        room: &str,
        path: &WorkspacePath,
        checkpoint: &RoomCheckpoint,
    ) -> Result<()> {
        let _ = self.project_or_reconcile_room_at_path_no_checked_sync(room, path, checkpoint)?;
        Ok(())
    }

    /// Non-flushing projection used by `save_notes_inner`, `apply_note_edit_inner`, and
    /// `apply_checked_sync_updates`. Never re-enters checked-sync propagation; returns
    /// `Some(merged_markdown)` when an external disk edit was merged during projection.
    pub(crate) fn project_or_reconcile_room_at_path_no_checked_sync(
        &mut self,
        room: &str,
        path: &WorkspacePath,
        checkpoint: &RoomCheckpoint,
    ) -> Result<Option<String>> {
        let previous = self.store.projection(room)?;
        let disk_missing = self.files.read(path)?.is_none();
        if previous.as_ref().is_some_and(|job| job.pending) && !disk_missing {
            let mut cache = None;
            let mut ignored_pending = Vec::new();
            let changed =
                self.reconcile_external_with_cache(path, &mut cache, &mut ignored_pending)?;
            return Ok(changed.then(|| {
                self.store
                    .load(room)
                    .map(|cp| cp.document.get_text("content").to_string())
                    .unwrap_or_default()
            }));
        }
        let expected_str = if disk_missing {
            None
        } else {
            previous.as_ref().and_then(|job| job.expected.clone())
        };
        let expected_hash = expected_str
            .as_deref()
            .map(blake3::Hash::from_hex)
            .transpose()?;
        let mut job = FileProjection {
            room: room.to_owned(),
            path: path.as_str().to_owned(),
            job: Uuid::new_v4(),
            expected_version: previous.as_ref().map_or_else(
                || VersionVector::default().encode(),
                |job| job.expected_version.clone(),
            ),
            expected: expected_str,
            pending: true,
        };
        self.store.save_with_projection(&[], Some(&job))?;
        let text = checkpoint.document.get_text("content").to_string();
        match self.files.project(job.job, path, expected_hash, &text)? {
            ProjectionOutcome::Complete => {
                job.expected = Some(blake3::hash(text.as_bytes()).to_hex().to_string());
                job.expected_version = checkpoint.document.oplog_vv().encode();
                job.pending = false;
                self.store.save_with_projection(&[], Some(&job))?;
                Ok(None)
            }
            ProjectionOutcome::ExternalEdit => {
                if self.files.read(path)?.is_none() {
                    job.expected = None;
                    if matches!(
                        self.files.project(job.job, path, None, &text)?,
                        ProjectionOutcome::Complete
                    ) {
                        job.expected = Some(blake3::hash(text.as_bytes()).to_hex().to_string());
                        job.expected_version = checkpoint.document.oplog_vv().encode();
                        job.pending = false;
                        self.store.save_with_projection(&[], Some(&job))?;
                        return Ok(None);
                    }
                }
                let mut cache = None;
                let mut ignored_pending = Vec::new();
                let changed =
                    self.reconcile_external_with_cache(path, &mut cache, &mut ignored_pending)?;
                Ok(changed.then(|| {
                    self.store
                        .load(room)
                        .map(|cp| cp.document.get_text("content").to_string())
                        .unwrap_or_default()
                }))
            }
            ProjectionOutcome::DisplacedExternalEdit { .. } => {
                let mut cache = None;
                let mut ignored_pending = Vec::new();
                let changed =
                    self.reconcile_external_with_cache(path, &mut cache, &mut ignored_pending)?;
                Ok(changed.then(|| {
                    self.store
                        .load(room)
                        .map(|cp| cp.document.get_text("content").to_string())
                        .unwrap_or_default()
                }))
            }
        }
    }

    /// Removes a deleted note's `.md` file from disk if it has not been modified externally.
    pub fn remove_deleted_note(&mut self, room: &str, path: &WorkspacePath) -> Result<()> {
        if let Some(mut job) = self.store.projection(room)?
            && let Some(expected_hex) = job.expected.as_deref()
        {
            let expected = blake3::Hash::from_hex(expected_hex)?;
            if self.files.remove_if_unmodified(path, expected)? {
                job.expected = None;
                job.pending = false;
                self.store.save_with_projection(&[], Some(&job))?;
            }
        }
        Ok(())
    }

    fn note_path(&self, room: &str) -> Result<Option<WorkspacePath>> {
        let Some(id) = room.strip_prefix("note/") else {
            return Ok(None);
        };
        let id = Uuid::parse_str(id)?;
        ensure!(room == format!("note/{id}"), "noncanonical note room");
        let checkpoint = self.store.load(CATALOG_ROOM)?;
        let catalog = Catalog::load(&checkpoint.document)?;
        for claims in catalog.claims().into_values() {
            if let Some(entry) = claims.iter().find(|entry| entry.document == id) {
                ensure!(claims.len() == 1, "conflicting workspace paths");
                return Ok(Some(entry.path.clone()));
            }
        }
        Ok(None)
    }

    fn finish_projection(
        &mut self,
        mut job: FileProjection,
        checkpoint: &RoomCheckpoint,
    ) -> Result<()> {
        let path = WorkspacePath::parse(&job.path)?;
        let expected = job
            .expected
            .as_deref()
            .map(blake3::Hash::from_hex)
            .transpose()?;
        let text = checkpoint.document.get_text("content").to_string();
        match self.files.project(job.job, &path, expected, &text)? {
            ProjectionOutcome::Complete => {
                job.expected = Some(blake3::hash(text.as_bytes()).to_hex().to_string());
                job.expected_version = checkpoint.document.oplog_vv().encode();
                job.pending = false;
                self.store.save_with_projection(&[], Some(&job))
            }
            ProjectionOutcome::ExternalEdit | ProjectionOutcome::DisplacedExternalEdit { .. } => {
                bail!("external Markdown needs reconciliation before handoff")
            }
        }
    }
    fn persist_note_room(
        &mut self,
        room: &str,
        path: &WorkspacePath,
        checkpoint: &RoomCheckpoint,
    ) -> Result<()> {
        let job = self.stage_note_projection(room, path, &[(room, checkpoint)])?;
        self.finish_projection(job, checkpoint)
    }

    pub(crate) fn commit_editor_note(
        &mut self,
        room: &str,
        path: &WorkspacePath,
        checkpoint: &RoomCheckpoint,
        writes: &[(&str, &RoomCheckpoint)],
    ) -> Result<()> {
        let job = self.stage_note_projection(room, path, writes)?;
        // The journal and note are durable. Keep the pending job if the file
        // changes or becomes unavailable during this handoff.
        if self.finish_projection(job, checkpoint).is_err()
            && let Err(error) = self.project_or_reconcile_room_at_path(room, path, checkpoint)
        {
            eprintln!("[notes-peer] deferred editor Markdown projection: {error:#}");
        }
        Ok(())
    }

    fn stage_note_projection(
        &mut self,
        room: &str,
        path: &WorkspacePath,
        writes: &[(&str, &RoomCheckpoint)],
    ) -> Result<FileProjection> {
        let previous = self.store.projection(room)?;
        ensure!(
            previous.as_ref().is_none_or(|job| !job.pending),
            "earlier Markdown projection must recover before accepting another write"
        );
        let job = FileProjection {
            room: room.to_owned(),
            path: path.as_str().to_owned(),
            job: Uuid::new_v4(),
            expected_version: previous.as_ref().map_or_else(
                || VersionVector::default().encode(),
                |job| job.expected_version.clone(),
            ),
            expected: previous.and_then(|job| job.expected),
            pending: true,
        };
        self.store.save_with_projection(writes, Some(&job))?;
        Ok(job)
    }
}

impl RoomStore for FolderProjection<'_> {
    fn load_room(&mut self, room: &str) -> Result<RoomCheckpoint> {
        let checkpoint = self.store.load(room)?;
        if let Some(job) = self.store.projection(room)?.filter(|job| job.pending) {
            self.finish_projection(job, &checkpoint)?;
        }
        Ok(checkpoint)
    }

    fn persist_room(&mut self, room: &str, checkpoint: &RoomCheckpoint) -> Result<()> {
        let Some(path) = self.note_path(room)? else {
            return self.store.save(room, checkpoint);
        };
        self.persist_note_room(room, &path, checkpoint)
    }
}

pub(crate) fn resolve_catalog_conflicts(store: &mut CheckpointStore) -> Result<bool> {
    let catalog_doc = store.load(CATALOG_ROOM)?;
    let mut catalog = Catalog::load(&catalog_doc.document)?;
    resolve_catalog_conflicts_in_doc(store, &catalog_doc, &mut catalog)
}

pub(crate) fn resolve_catalog_conflicts_in_doc(
    store: &mut CheckpointStore,
    catalog_doc: &RoomCheckpoint,
    catalog: &mut Catalog,
) -> Result<bool> {
    let claims = catalog.all_claims();
    let mut used_keys: BTreeSet<String> = claims.keys().cloned().collect();
    let mut changed = false;

    for group in claims.values() {
        if group.len() <= 1 {
            continue;
        }
        for loser in &group[1..] {
            let loser_room = format!("note/{}", loser.document);
            if !store.has_document(&loser_room)? {
                continue;
            }
            let disambiguated = disambiguated_note_path(&loser.path, loser.document, &used_keys)?;
            used_keys.insert(disambiguated.comparison_key());

            catalog.move_path(&catalog_doc.document, loser.document, &disambiguated, None)?;
            catalog.record_move(loser.document, disambiguated);

            store.save(CATALOG_ROOM, catalog_doc)?;
            changed = true;
        }
    }
    Ok(changed)
}

fn unix_timestamp_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis() as i64)
        .unwrap_or(0)
}

fn disambiguated_note_path(
    original: &WorkspacePath,
    id: Uuid,
    used_keys: &BTreeSet<String>,
) -> Result<WorkspacePath> {
    let (stem, ext) = original
        .as_str()
        .rsplit_once('.')
        .unwrap_or((original.as_str(), "md"));
    let short = id.simple().to_string();
    let short = &short[..8];
    let first = WorkspacePath::parse(&format!("{stem}-conflict-{short}.{ext}"))?;
    if !used_keys.contains(&first.comparison_key()) {
        return Ok(first);
    }
    for n in 2..=1000 {
        let candidate = WorkspacePath::parse(&format!("{stem}-conflict-{short}-{n}.{ext}"))?;
        if !used_keys.contains(&candidate.comparison_key()) {
            return Ok(candidate);
        }
    }
    bail!("could not find a unique conflict path")
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    #[test]
    fn chunked_reconcile_does_not_resurrect_note_tombstoned_between_chunks() -> Result<()> {
        let dir = tempdir()?;
        let db = dir.path().join("workspace.sqlite");
        let folder = dir.path().join("notes");
        std::fs::create_dir_all(&folder)?;

        for i in 0..70 {
            std::fs::write(
                folder.join(format!("note-{i:04}.md")),
                format!("# Note {i}\nBody {i}\n"),
            )?;
        }

        let mut store = CheckpointStore::open(&db)?;
        let root = MarkdownRoot::open(&folder)?;
        FolderProjection::new(&mut store, &root).reconcile_notes()?;

        let (_, paths, mut catalog_vv) =
            FolderProjection::new(&mut store, &root).prepare_reconcile_notes()?;
        let mut chunks = paths.chunks(64);
        let first_chunk = chunks.next().expect("first chunk");
        let second_chunk = chunks.next().expect("second chunk");

        FolderProjection::new(&mut store, &root).reconcile_note_batch(
            first_chunk,
            &mut catalog_vv,
            &mut Vec::new(),
        )?;

        // Simulate a remote peer tombstoning `note-0069.md` in CATALOG_ROOM between chunks.
        let catalog_doc = store.load(CATALOG_ROOM)?;
        let catalog = Catalog::load(&catalog_doc.document)?;
        let target = catalog
            .entries()
            .find(|e| e.path.as_str() == "note-0069.md")
            .expect("note-0069.md in catalog");
        catalog.delete(&catalog_doc.document, target.document)?;
        store.save(CATALOG_ROOM, &catalog_doc)?;

        FolderProjection::new(&mut store, &root).reconcile_note_batch(
            second_chunk,
            &mut catalog_vv,
            &mut Vec::new(),
        )?;

        let after_catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
        let resurrected: Vec<_> = after_catalog
            .entries()
            .filter(|e| e.path.as_str() == "note-0069.md")
            .collect();
        assert!(
            resurrected.is_empty(),
            "Remotely tombstoned note-0069.md must not be resurrected: {resurrected:?}"
        );
        assert!(
            !folder.join("note-0069.md").exists(),
            "Tombstoned unmodified note-0069.md should be removed from disk"
        );
        Ok(())
    }

    #[test]
    fn prefetched_reconcile_skips_unchanged_and_re_reads_concurrently_edited_note() -> Result<()> {
        let dir = tempdir()?;
        let folder = dir.path().join("notes");
        std::fs::create_dir_all(&folder)?;
        let root = MarkdownRoot::open(&folder)?;
        let store = std::sync::Mutex::new(CheckpointStore::open(&dir.path().join("state.sqlite"))?);

        std::fs::write(folder.join("alpha.md"), "# Alpha\n\ninitial\n")?;
        std::fs::write(folder.join("beta.md"), "# Beta\n\ninitial\n")?;

        // Initial reconcile ingests both notes and records projections.
        assert!(FolderProjection::reconcile_notes_chunked(&store, &root)?);

        // Idle chunked reconcile reports no changes via the off-lock prefetched fast path.
        assert!(!FolderProjection::reconcile_notes_chunked(&store, &root)?);

        // Simulate a stale prefetch followed by an external edit before acquiring store.lock():
        // the prefetched hash matches the old disk state, then alpha.md changes on disk,
        // and beta.md is prefetched with a stale mismatch that must re-read linearizably.
        let mut prefetched = prefetch_disk_notes(&root, &["alpha.md".into(), "beta.md".into()])?;
        // Corrupt beta's prefetched hash to force the slow path and verify it re-reads disk cleanly.
        prefetched[1].hash = Some("stale-hash".into());
        let mut guard = store.lock().unwrap();
        let mut catalog_vv = guard.load(CATALOG_ROOM)?.document.oplog_vv().encode();
        let mut pending_checked = Vec::new();
        let changed = FolderProjection::new(&mut guard, &root).reconcile_prefetched_note_batch(
            &prefetched,
            &mut catalog_vv,
            &mut pending_checked,
        )?;
        assert!(
            !changed,
            "stale prefetched hash must re-read linearizably and see unchanged disk"
        );
        drop(guard);

        // Genuine external edit is picked up on the next chunked reconcile.
        std::fs::write(folder.join("alpha.md"), "# Alpha\n\nupdated\n")?;
        assert!(FolderProjection::reconcile_notes_chunked(&store, &root)?);
        let guard = store.lock().unwrap();
        let catalog = Catalog::load(&guard.load(CATALOG_ROOM)?.document)?;
        let alpha_id = catalog
            .entries()
            .find(|e| e.path.as_str() == "alpha.md")
            .expect("alpha.md in catalog")
            .document;
        let doc = guard.load(&format!("note/{alpha_id}"))?.document;
        assert_eq!(doc.get_text("content").to_string(), "# Alpha\n\nupdated\n");
        Ok(())
    }
}
