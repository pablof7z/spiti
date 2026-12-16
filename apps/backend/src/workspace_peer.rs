use std::{
    path::Path,
    sync::{Arc, Mutex},
};

use anyhow::Result;
use notes_peer::{
    LocalNotes,
    checkpoint::{CheckpointStore, RoomCheckpoint, RoomStore},
    folder::FolderProjection,
    group::{PEOPLE_ROOM, People},
    markdown::MarkdownRoot,
    workspace::{CATALOG_ROOM, Catalog},
    workspace_path::WorkspacePath,
};

/// The editable folder for an ordinary notes peer.
pub struct FolderWorkspace {
    store: Arc<Mutex<CheckpointStore>>,
    files: MarkdownRoot,
    reconcile_lock: Mutex<()>,
}

impl FolderWorkspace {
    pub fn open(state: &Path, notes: &Path) -> Result<Self> {
        Ok(Self {
            store: Arc::new(Mutex::new(CheckpointStore::open(state)?)),
            files: MarkdownRoot::open(notes)?,
            reconcile_lock: Mutex::new(()),
        })
    }

    pub fn peer(&self) -> Result<LocalNotes> {
        LocalNotes::from_store(self.store.clone())
    }

    fn with_projection<T>(
        &self,
        work: impl FnOnce(&mut FolderProjection<'_>) -> Result<T>,
    ) -> Result<T> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not open folder checkpoints"))?;
        let mut projection = FolderProjection::new(&mut store, &self.files);
        work(&mut projection)
    }

    pub(crate) fn with_checkpoint<T>(
        &self,
        work: impl FnOnce(&mut CheckpointStore, &MarkdownRoot) -> Result<T>,
    ) -> Result<T> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not open folder checkpoints"))?;
        work(&mut store, &self.files)
    }

    pub fn reconcile_files(&self) -> Result<()> {
        let _reconcile_guard = self
            .reconcile_lock
            .lock()
            .map_err(|_| anyhow::anyhow!("could not serialize folder reconciliation"))?;
        let notes = FolderProjection::reconcile_notes_chunked(&self.store, &self.files).map(|_| ());
        std::thread::yield_now();
        let people = self.with_projection(|projection| projection.reconcile_people());
        notes.and(people)
    }

    pub fn reconcile_external(&self, path: &WorkspacePath) -> Result<()> {
        self.with_projection(|projection| projection.reconcile_external(path).map(|_| ()))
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
        if !roster.is_active_peer(&parsed) {
            return Ok(None);
        }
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
            Some(
                People::load(&store.load(PEOPLE_ROOM)?.document)?
                    .group
                    .id
                    .to_string(),
            )
        } else {
            None
        };
        if !store.contains(CATALOG_ROOM)? {
            return Ok((group_id, Vec::new()));
        }
        let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
        let entries: Vec<_> = catalog.entries().collect();
        let all_paths: Vec<WorkspacePath> = entries.iter().map(|e| e.path.clone()).collect();
        let resolver = notes_peer::logical_path::PathResolver::new(&all_paths);
        let parsed_prefix = match prefix.map(str::trim).filter(|p| !p.is_empty()) {
            Some(raw) => Some(notes_peer::logical_path::LogicalPath::parse(raw)?),
            None => None,
        };
        let mut items = Vec::new();
        for entry in entries {
            if let Some(ref pfx) = parsed_prefix
                && !resolver.matches_prefix(&entry.path, pfx)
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
                path: resolver
                    .logical_for_storage(&entry.path)
                    .as_str()
                    .to_owned(),
                locked: crate::live_edit::has_frontmatter_lock(&text),
                updated_at_ms,
            });
        }
        items.sort_by(|a, b| a.path.cmp(&b.path));
        Ok((group_id, items))
    }

    pub fn load_path_resolver(&self) -> Result<notes_peer::logical_path::PathResolver> {
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not open folder checkpoints"))?;
        crate::cli_path::load_path_resolver(&store)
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
        crate::live_edit::write_live_note_to_store(
            &mut store,
            &self.files,
            path,
            markdown,
            commit_message,
        )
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
                        let _ = self.files.remove_if_unmodified(&entry.path, expected);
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

impl RoomStore for FolderWorkspace {
    fn load_room(&mut self, room: &str) -> Result<RoomCheckpoint> {
        self.with_projection(|projection| projection.load_room(room))
    }

    fn persist_room(&mut self, room: &str, checkpoint: &RoomCheckpoint) -> Result<()> {
        self.with_projection(|projection| projection.persist_room(room, checkpoint))
    }
}
