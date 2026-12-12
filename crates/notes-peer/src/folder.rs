use std::time::{SystemTime, UNIX_EPOCH};

use anyhow::{Result, bail, ensure};
use loro::{ExportMode, LoroValue, VersionVector};
use uuid::Uuid;

use crate::{
    checkpoint::{CheckpointStore, FileProjection, RoomCheckpoint, RoomStore},
    group::{PEOPLE_ROOM, People, PeopleFile},
    markdown::{MarkdownRoot, ProjectionOutcome},
    workspace::{ASSETS_ROOM, AssetsCatalog, CATALOG_ROOM, Catalog},
    workspace_path::{AssetPath, WorkspacePath},
};

pub struct FolderProjection<'a> {
    store: &'a mut CheckpointStore,
    files: &'a MarkdownRoot,
}

impl<'a> FolderProjection<'a> {
    pub fn new(store: &'a mut CheckpointStore, files: &'a MarkdownRoot) -> Self {
        Self { store, files }
    }

    /// Reconciles all Markdown notes between disk and CRDT storage.
    /// Returns `true` if any CRDT room or disk file changed, `false` if already in sync.
    pub fn reconcile_notes(&mut self) -> Result<bool> {
        let mut changed = false;
        let catalog = Catalog::load(&self.store.load(CATALOG_ROOM)?.document)?;
        let active_claims = catalog.claims();
        for entry in catalog.tombstoned_entries() {
            if active_claims.contains_key(&entry.path.comparison_key()) {
                continue;
            }
            let room = format!("note/{}", entry.document);
            if let Some(mut job) = self.store.projection(&room)?
                && let Some(expected_hex) = job.expected.as_deref()
            {
                let expected = blake3::Hash::from_hex(expected_hex)?;
                if self.files.remove_if_unmodified(&entry.path, expected)? {
                    job.expected = None;
                    job.pending = false;
                    self.store.save_with_projection(&[], Some(&job))?;
                    changed = true;
                }
            }
        }
        let mut paths = self.files.list()?;
        paths.extend(
            catalog
                .entries()
                .map(|entry| entry.path.as_str().to_owned()),
        );
        for path in paths {
            match self.reconcile_external(&WorkspacePath::parse(&path)?) {
                Ok(did_change) => changed |= did_change,
                Err(_) => {
                    eprintln!("Markdown reconciliation deferred");
                }
            }
        }
        changed |= self.reconcile_assets()?;
        Ok(changed)
    }

    /// Reconciles all non-Markdown workspace files between disk and `ASSETS_ROOM`.
    pub fn reconcile_assets(&mut self) -> Result<bool> {
        let mut changed = false;
        let mut catalog_doc = self.store.load(ASSETS_ROOM)?;
        let catalog = AssetsCatalog::load(&catalog_doc.document)?;
        let active_claims = catalog.claims();

        for entry in catalog.tombstoned_entries() {
            if active_claims.contains_key(&entry.path.comparison_key()) {
                continue;
            }
            let room = format!("asset/{}", entry.document);
            if let Some(mut job) = self.store.projection(&room)?
                && let Some(expected_hex) = job.expected.as_deref()
            {
                let expected = blake3::Hash::from_hex(expected_hex)?;
                if self.files.remove_asset_if_unmodified(&entry.path, expected)? {
                    job.expected = None;
                    job.pending = false;
                    self.store.save_with_projection(&[], Some(&job))?;
                    changed = true;
                }
            }
        }

        let mut paths = self.files.list_assets()?;
        paths.extend(
            catalog
                .entries()
                .map(|entry| entry.path.as_str().to_owned()),
        );

        for raw_path in paths {
            let Ok(path) = AssetPath::parse(&raw_path) else {
                continue;
            };
            let disk = match self.files.read_bytes(&path) {
                Ok(bytes) => bytes,
                Err(_) => continue,
            };
            let current_catalog = AssetsCatalog::load(&catalog_doc.document)?;
            let existing = current_catalog
                .entries()
                .find(|e| e.path.comparison_key() == path.comparison_key());

            match (disk, existing) {
                (Some(disk_bytes), None) => {
                    if disk_bytes.is_empty() {
                        continue;
                    }
                    let id = Uuid::new_v4();
                    current_catalog.insert(&catalog_doc.document, id, &path)?;
                    let room = format!("asset/{id}");
                    let checkpoint = self.store.load(&room)?;
                    checkpoint
                        .document
                        .get_map("asset")
                        .insert("data", LoroValue::from(disk_bytes.clone()))?;
                    checkpoint.document.commit();
                    let hash = blake3::hash(&disk_bytes).to_hex().to_string();
                    let job = FileProjection {
                        room: room.clone(),
                        path: path.as_str().to_owned(),
                        job: Uuid::new_v4(),
                        expected: Some(hash),
                        expected_version: Vec::new(),
                        pending: false,
                    };
                    self.store.save_with_projection(
                        &[(room.as_str(), &checkpoint), (ASSETS_ROOM, &catalog_doc)],
                        Some(&job),
                    )?;
                    changed = true;
                }
                (Some(disk_bytes), Some(entry)) => {
                    let room = format!("asset/{}", entry.document);
                    let checkpoint = self.store.load(&room)?;
                    let crdt_bytes = match checkpoint.document.get_map("asset").get("data") {
                        Some(loro::ValueOrContainer::Value(LoroValue::Binary(data))) => {
                            Some(data.as_slice().to_vec())
                        }
                        _ => None,
                    };
                    let disk_hash = blake3::hash(&disk_bytes);
                    let existing_job = self.store.projection(&room)?;
                    let expected_hash = existing_job
                        .as_ref()
                        .and_then(|j| j.expected.as_deref())
                        .and_then(|hex| blake3::Hash::from_hex(hex).ok());

                    if crdt_bytes.as_deref() == Some(disk_bytes.as_slice()) {
                        if expected_hash != Some(disk_hash) {
                            let job = FileProjection {
                                room: room.clone(),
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
                        // Disk matches last projection, so CRDT changed remotely -> project CRDT to disk
                        if let Some(remote_bytes) = crdt_bytes {
                            let job_id = existing_job.map(|j| j.job).unwrap_or_else(Uuid::new_v4);
                            if matches!(
                                self.files.project_bytes(
                                    job_id,
                                    &entry.path,
                                    expected_hash,
                                    &remote_bytes,
                                )?,
                                ProjectionOutcome::Complete
                            ) {
                                let remote_hash = blake3::hash(&remote_bytes).to_hex().to_string();
                                let job = FileProjection {
                                    room: room.clone(),
                                    path: entry.path.as_str().to_owned(),
                                    job: job_id,
                                    expected: Some(remote_hash),
                                    expected_version: Vec::new(),
                                    pending: false,
                                };
                                self.store.save_with_projection(&[], Some(&job))?;
                                changed = true;
                            }
                        }
                    } else if !disk_bytes.is_empty() {
                        // Disk changed locally -> save disk bytes to CRDT
                        checkpoint
                            .document
                            .get_map("asset")
                            .insert("data", LoroValue::from(disk_bytes.clone()))?;
                        checkpoint.document.commit();
                        let job = FileProjection {
                            room: room.clone(),
                            path: entry.path.as_str().to_owned(),
                            job: existing_job.map(|j| j.job).unwrap_or_else(Uuid::new_v4),
                            expected: Some(disk_hash.to_hex().to_string()),
                            expected_version: Vec::new(),
                            pending: false,
                        };
                        self.store
                            .save_with_projection(&[(room.as_str(), &checkpoint)], Some(&job))?;
                        changed = true;
                    }
                }
                (None, Some(entry)) => {
                    let room = format!("asset/{}", entry.document);
                    let checkpoint = self.store.load(&room)?;
                    let crdt_bytes = match checkpoint.document.get_map("asset").get("data") {
                        Some(loro::ValueOrContainer::Value(LoroValue::Binary(data))) => {
                            Some(data.as_slice().to_vec())
                        }
                        _ => None,
                    };
                    let existing_job = self.store.projection(&room)?;
                    let expected_hash = existing_job
                        .as_ref()
                        .and_then(|j| j.expected.as_deref())
                        .and_then(|hex| blake3::Hash::from_hex(hex).ok());

                    if let Some(remote_bytes) = crdt_bytes {
                        let remote_hash = blake3::hash(&remote_bytes);
                        if expected_hash == Some(remote_hash) {
                            // Previously projected to disk, now deleted on disk -> tombstone in CRDT
                            current_catalog.tombstone(&catalog_doc.document, entry.document)?;
                            let job = FileProjection {
                                room: room.clone(),
                                path: entry.path.as_str().to_owned(),
                                job: existing_job.map(|j| j.job).unwrap_or_else(Uuid::new_v4),
                                expected: None,
                                expected_version: Vec::new(),
                                pending: false,
                            };
                            self.store.save_with_projection(
                                &[(ASSETS_ROOM, &catalog_doc)],
                                Some(&job),
                            )?;
                            changed = true;
                        } else {
                            // Remote asset not yet on disk -> project to disk
                            let job_id = existing_job.map(|j| j.job).unwrap_or_else(Uuid::new_v4);
                            if matches!(
                                self.files.project_bytes(job_id, &entry.path, None, &remote_bytes)?,
                                ProjectionOutcome::Complete
                            ) {
                                let job = FileProjection {
                                    room: room.clone(),
                                    path: entry.path.as_str().to_owned(),
                                    job: job_id,
                                    expected: Some(remote_hash.to_hex().to_string()),
                                    expected_version: Vec::new(),
                                    pending: false,
                                };
                                self.store.save_with_projection(&[], Some(&job))?;
                                changed = true;
                            }
                        }
                    }
                }
                (None, None) => {}
            }
            catalog_doc = self.store.load(ASSETS_ROOM)?;
        }

        Ok(changed)
    }

    /// Reconciles `.household.json` with the people CRDT room (used by `notes-kind2`).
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
        let contents = self.files.read(path)?;
        let catalog_doc = self.store.load(CATALOG_ROOM)?;
        let catalog = Catalog::load(&catalog_doc.document)?;
        let claims = catalog.claims();
        let claims = claims
            .get(&path.comparison_key())
            .map(Vec::as_slice)
            .unwrap_or_default();
        ensure!(claims.len() <= 1, "conflicting workspace paths");
        let Some(entry) = claims.first() else {
            if let Some(text) = contents {
                let id = Uuid::new_v4();
                catalog.insert(&catalog_doc.document, id, path)?;
                let room = format!("note/{id}");
                let checkpoint = self.store.load(&room)?;
                let note_map = checkpoint.document.get_map("note");
                note_map.insert("created", true)?;
                note_map.insert("updated_at_ms", unix_timestamp_ms())?;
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
                    &[(CATALOG_ROOM, &catalog_doc), (&room, &checkpoint)],
                    Some(&projection),
                )?;
                return Ok(true);
            }
            return Ok(false);
        };
        ensure!(
            entry.path == *path,
            "observed path differs from the active claim"
        );
        let room = format!("note/{}", entry.document);
        let checkpoint = self.store.load(&room)?;
        let projection = self.store.projection(&room)?;
        let Some(mut text) = contents else {
            if let Some(mut job) = projection {
                if job.expected.is_some() {
                    catalog.delete(&catalog_doc.document, entry.document)?;
                    job.expected = None;
                    job.pending = false;
                    self.store
                        .save_with_projection(&[(CATALOG_ROOM, &catalog_doc)], Some(&job))?;
                    return Ok(true);
                } else if job.pending {
                    self.finish_projection(job, &checkpoint)?;
                    return Ok(true);
                }
            } else if !checkpoint.document.oplog_vv().is_empty() {
                self.persist_room(&room, &checkpoint)?;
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
                    self.persist_room(&room, &checkpoint)?;
                    return Ok(true);
                }
                return Ok(false);
            }
            if previous.pending && checkpoint.document.get_text("content").to_string() == text {
                if let Some(displaced) = self.files.displaced(path, previous.job)? {
                    let hash = blake3::hash(displaced.as_bytes());
                    let matching_expected = previous
                        .expected
                        .as_ref()
                        .is_some_and(|expected| expected == &hash.to_hex().to_string());
                    if !matching_expected && displaced != text {
                        displaced_edit = Some((previous.job, hash));
                        text = displaced;
                    }
                }
                if displaced_edit.is_none() {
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
        let base = projection
            .as_ref()
            .map(|job| VersionVector::decode(&job.expected_version))
            .transpose()?
            .unwrap_or_default();
        ensure!(
            checkpoint.document.oplog_vv().includes_vv(&base),
            "file projection version is unavailable"
        );
        let branch = checkpoint
            .document
            .fork_at(&checkpoint.document.vv_to_frontiers(&base))?;
        let author = checkpoint.document.peer_id();
        if checkpoint.document.oplog_vv().get(&author) == base.get(&author) {
            branch.set_peer_id(author)?;
        }
        branch.set_record_timestamp(true);
        branch.set_change_merge_interval(30);
        branch
            .get_map("note")
            .insert("updated_at_ms", unix_timestamp_ms())?;
        branch
            .get_text("content")
            .update(&text, Default::default())?;
        branch.commit();
        checkpoint
            .document
            .import(&branch.export(ExportMode::updates(&base))?)?;
        let job = FileProjection {
            room,
            path: path.as_str().to_owned(),
            job: Uuid::new_v4(),
            expected: Some(observed),
            expected_version: branch.oplog_vv().encode(),
            pending: true,
        };
        self.store
            .save_with_projection(&[(&job.room, &checkpoint)], Some(&job))?;
        self.finish_projection(job, &checkpoint)?;
        if let Some((id, hash)) = displaced_edit {
            self.files.remove_displaced(path, id, hash)?;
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
        let previous = self.store.projection(room)?;
        if previous.as_ref().is_some_and(|job| job.pending) {
            let _ = self.reconcile_external(&path)?;
            return Ok(());
        }
        let expected_str = previous.as_ref().and_then(|job| job.expected.clone());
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
        match self.files.project(job.job, &path, expected_hash, &text)? {
            ProjectionOutcome::Complete => {
                job.expected = Some(blake3::hash(text.as_bytes()).to_hex().to_string());
                job.expected_version = checkpoint.document.oplog_vv().encode();
                job.pending = false;
                self.store.save_with_projection(&[], Some(&job))
            }
            ProjectionOutcome::ExternalEdit | ProjectionOutcome::DisplacedExternalEdit { .. } => {
                let _ = self.reconcile_external(&path)?;
                Ok(())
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
        self.store
            .save_with_projection(&[(room, checkpoint)], Some(&job))?;
        self.finish_projection(job, checkpoint)
    }
}

fn unix_timestamp_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis() as i64)
        .unwrap_or(0)
}
