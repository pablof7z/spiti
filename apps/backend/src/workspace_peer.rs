use std::{
    path::Path,
    sync::{Arc, Mutex},
};

use anyhow::{Result, bail, ensure};
use loro::{ExportMode, VersionVector};
use notes_peer::{
    LocalNotes,
    checkpoint::{CheckpointStore, FileProjection, RoomCheckpoint, RoomStore},
    group::{PEOPLE_ROOM, People, PeopleFile},
    workspace::{CATALOG_ROOM, Catalog},
    workspace_path::WorkspacePath,
};
use uuid::Uuid;

use crate::markdown::{MarkdownRoot, ProjectionOutcome};

/// The editable folder for an ordinary notes peer.
pub struct FolderWorkspace {
    store: Arc<Mutex<CheckpointStore>>,
    files: MarkdownRoot,
}

struct Projection<'a> {
    store: &'a mut CheckpointStore,
    files: &'a MarkdownRoot,
}

impl FolderWorkspace {
    pub fn open(state: &Path, notes: &Path) -> Result<Self> {
        Ok(Self {
            store: Arc::new(Mutex::new(CheckpointStore::open(state)?)),
            files: MarkdownRoot::open(notes)?,
        })
    }

    pub fn peer(&self) -> Result<LocalNotes> {
        LocalNotes::from_store(self.store.clone())
    }

    fn with_projection<T>(&self, work: impl FnOnce(&mut Projection<'_>) -> Result<T>) -> Result<T> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not open folder checkpoints"))?;
        work(&mut Projection {
            store: &mut store,
            files: &self.files,
        })
    }

    pub fn reconcile_files(&self) -> Result<()> {
        self.with_projection(|projection| {
            let notes = projection.reconcile_files();
            let people = projection.reconcile_people();
            notes.and(people)
        })
    }

    pub fn reconcile_external(&self, path: &WorkspacePath) -> Result<()> {
        self.with_projection(|projection| projection.reconcile_external(path))
    }

    pub fn verify_enrolled_peer(
        &self,
        endpoint_id: &str,
    ) -> Result<Option<(String, Option<String>, Option<String>)>> {
        let parsed: iroh::EndpointId = match endpoint_id.trim().parse() {
            Ok(id) => id,
            Err(_) => return Ok(None),
        };
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not open folder checkpoints"))?;
        if !store.contains(PEOPLE_ROOM)? {
            return Ok(None);
        }
        let roster = People::load(&store.load(PEOPLE_ROOM)?.document)?;
        let Some(peer) = roster.peers.get(&parsed) else {
            return Ok(None);
        };
        let person = peer.person.and_then(|id| roster.people.get(&id));
        Ok(Some((
            roster.group.id.to_string(),
            person.map(|p| p.id.to_string()),
            person.map(|p| p.name.clone()),
        )))
    }

    pub fn list_live_notes(
        &self,
        prefix: Option<&str>,
    ) -> Result<(Option<String>, Vec<crate::control_socket::NoteListItem>)> {
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not open folder checkpoints"))?;
        let group_id = if store.contains(PEOPLE_ROOM)? {
            Some(People::load(&store.load(PEOPLE_ROOM)?.document)?.group.id.to_string())
        } else {
            None
        };
        if !store.contains(CATALOG_ROOM)? {
            return Ok((group_id, Vec::new()));
        }
        let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
        let normalized_prefix = prefix.map(|p| p.trim_start_matches('/').to_ascii_lowercase());
        let mut items = Vec::new();
        for entry in catalog.entries() {
            let path_str = entry.path.as_str();
            if let Some(ref pref) = normalized_prefix
                && !path_str.to_ascii_lowercase().starts_with(pref)
            {
                continue;
            }
            let room = format!("note/{}", entry.document);
            if !store.contains(&room)? {
                continue;
            }
            let checkpoint = store.load(&room)?;
            let text = checkpoint.document.get_text("content").to_string();
            let updated_at_ms = match checkpoint.document.get_map("note").get("updated_at_ms") {
                Some(loro::ValueOrContainer::Value(loro::LoroValue::I64(ts))) => ts,
                _ => 0,
            };
            items.push(crate::control_socket::NoteListItem {
                path: path_str.to_owned(),
                locked: crate::live_edit::has_frontmatter_lock(&text),
                updated_at_ms,
            });
        }
        items.sort_by(|a, b| a.path.cmp(&b.path));
        Ok((group_id, items))
    }

    pub fn read_live_note(&self, path: &WorkspacePath) -> Result<Option<(i64, String)>> {
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not open folder checkpoints"))?;
        if !store.contains(CATALOG_ROOM)? {
            return Ok(None);
        }
        let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
        let Some(entry) = catalog
            .entries()
            .find(|entry| entry.path.comparison_key() == path.comparison_key())
        else {
            return Ok(None);
        };
        let room = format!("note/{}", entry.document);
        if !store.contains(&room)? {
            return Ok(None);
        }
        let checkpoint = store.load(&room)?;
        let text = checkpoint.document.get_text("content").to_string();
        let updated_at_ms = match checkpoint.document.get_map("note").get("updated_at_ms") {
            Some(loro::ValueOrContainer::Value(loro::LoroValue::I64(ts))) => ts,
            _ => 0,
        };
        Ok(Some((updated_at_ms, text)))
    }

    pub fn write_live_note(
        &self,
        path: &WorkspacePath,
        markdown: &str,
        commit_message: Option<&str>,
    ) -> Result<String> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not open folder checkpoints"))?;
        crate::live_edit::write_live_note_to_store(&mut store, &self.files, path, markdown, commit_message)
    }

    pub fn delete_live_note(&self, path: &WorkspacePath) -> Result<()> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not open folder checkpoints"))?;
        let catalog_doc = store.load(CATALOG_ROOM)?;
        let catalog = Catalog::load(&catalog_doc.document)?;
        let claims = catalog.claims();
        if let Some(matches) = claims.get(&path.comparison_key()) {
            for entry in matches {
                catalog.delete(&catalog_doc.document, entry.document)?;
                let room = format!("note/{}", entry.document);
                if let Some(mut job) = store.projection(&room)? {
                    if let Some(expected_hex) = job.expected.as_deref() {
                        let expected = blake3::Hash::from_hex(expected_hex)?;
                        let _ = self.files.remove_if_unmodified(&entry.path, expected)?;
                    }
                    job.expected = None;
                    job.pending = false;
                    store.save_with_projection(&[(CATALOG_ROOM, &catalog_doc)], Some(&job))?;
                } else {
                    store.save(CATALOG_ROOM, &catalog_doc)?;
                }
            }
        }
        Ok(())
    }
}

impl Projection<'_> {
    pub fn reconcile_files(&mut self) -> Result<()> {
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
            if self
                .reconcile_external(&WorkspacePath::parse(&path)?)
                .is_err()
            {
                eprintln!("Markdown reconciliation deferred");
            }
        }
        Ok(())
    }

    fn reconcile_people(&mut self) -> Result<()> {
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
    pub fn reconcile_external(&mut self, path: &WorkspacePath) -> Result<()> {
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
                checkpoint
                    .document
                    .get_map("note")
                    .insert("created", true)?;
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
            }
            return Ok(());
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
                } else if job.pending {
                    self.finish_projection(job, &checkpoint)?;
                }
            } else if !checkpoint.document.oplog_vv().is_empty() {
                self.persist_room(&room, &checkpoint)?;
            }
            return Ok(());
        };
        let observed = blake3::hash(text.as_bytes()).to_hex().to_string();
        let mut displaced_edit = None;
        if let Some(previous) = projection.as_ref() {
            if previous.expected.as_ref() == Some(&observed) {
                if previous.pending {
                    return self.finish_projection(previous.clone(), &checkpoint);
                }
                if previous.expected_version != checkpoint.document.oplog_vv().encode() {
                    return self.persist_room(&room, &checkpoint);
                }
                return Ok(());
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
                    return self.finish_projection(previous.clone(), &checkpoint);
                }
            }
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

impl RoomStore for FolderWorkspace {
    fn load_room(&mut self, room: &str) -> Result<RoomCheckpoint> {
        self.with_projection(|projection| projection.load_room(room))
    }

    fn persist_room(&mut self, room: &str, checkpoint: &RoomCheckpoint) -> Result<()> {
        self.with_projection(|projection| projection.persist_room(room, checkpoint))
    }
}

impl RoomStore for Projection<'_> {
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
