use std::path::Path;

use anyhow::{Result, bail, ensure};
use loro::{ExportMode, VersionVector};
use notes_peer::{
    checkpoint::{CheckpointStore, FileProjection, RoomCheckpoint, RoomStore},
    workspace::{CATALOG_ROOM, Catalog},
    workspace_path::WorkspacePath,
};
use uuid::Uuid;

use crate::markdown::{MarkdownRoot, ProjectionOutcome};

/// Stores peer checkpoints and projects accepted notes to the editable directory.
pub struct Kind2Workspace {
    store: CheckpointStore,
    files: MarkdownRoot,
}

impl Kind2Workspace {
    pub fn open(state: &Path, notes: &Path) -> Result<Self> {
        Ok(Self {
            store: CheckpointStore::open(state)?,
            files: MarkdownRoot::open(notes)?,
        })
    }

    pub fn serves(&self, room: &str) -> Result<bool> {
        if room == CATALOG_ROOM {
            return Ok(true);
        }
        self.note_path(room).map(|path| path.is_some())
    }

    pub fn reconcile_files(&mut self) -> Result<()> {
        let mut paths = self.files.list()?;
        let catalog = Catalog::load(&self.store.load(CATALOG_ROOM)?.document)?;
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

    pub fn people_file(&self) -> Result<Option<String>> {
        self.files.people_file()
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
            // Absence on a peer that has yet to materialize the note is normal.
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

impl RoomStore for Kind2Workspace {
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
