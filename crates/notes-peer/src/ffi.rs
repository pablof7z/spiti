use std::{path::Path, sync::Mutex};

use uuid::Uuid;

use crate::{
    checkpoint::CheckpointStore,
    workspace::{CATALOG_ROOM, Catalog},
    workspace_path::WorkspacePath,
};

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum WorkspaceError {
    #[error("Could not open notes storage")]
    Open,
    #[error("Could not load the note")]
    Read,
    #[error("Could not save the note")]
    Save,
}

#[derive(uniffi::Record)]
pub struct NoteEntry {
    pub id: String,
    pub path: String,
}

#[derive(uniffi::Object)]
pub struct LocalNotes {
    store: Mutex<CheckpointStore>,
}

#[uniffi::export]
impl LocalNotes {
    #[uniffi::constructor]
    pub fn open(path: String) -> Result<Self, WorkspaceError> {
        let store = CheckpointStore::open(Path::new(&path)).map_err(|_| WorkspaceError::Open)?;
        Ok(Self {
            store: Mutex::new(store),
        })
    }

    pub fn notes(&self) -> Result<Vec<NoteEntry>, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        let checkpoint = store.load(CATALOG_ROOM).map_err(|_| WorkspaceError::Read)?;
        let catalog = Catalog::load(&checkpoint.document).map_err(|_| WorkspaceError::Read)?;
        let mut available = Vec::new();
        for entry in catalog.entries() {
            if store
                .contains(&format!("note/{}", entry.document))
                .map_err(|_| WorkspaceError::Read)?
            {
                available.push(NoteEntry {
                    id: entry.document.to_string(),
                    path: entry.path.as_str().to_owned(),
                });
            }
        }
        Ok(available)
    }

    pub fn create_note(
        &self,
        parent: String,
        label: String,
        markdown: String,
    ) -> Result<NoteEntry, WorkspaceError> {
        let parent = WorkspacePath::parse(&parent).map_err(|_| WorkspaceError::Save)?;
        let id = Uuid::new_v4();
        let path = parent.child(&label, id).map_err(|_| WorkspaceError::Save)?;
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        let catalog_doc = store.load(CATALOG_ROOM).map_err(|_| WorkspaceError::Save)?;
        let catalog = Catalog::load(&catalog_doc.document).map_err(|_| WorkspaceError::Save)?;
        catalog
            .insert(&catalog_doc.document, id, &path)
            .map_err(|_| WorkspaceError::Save)?;
        let room = format!("note/{id}");
        let note = store.load(&room).map_err(|_| WorkspaceError::Save)?;
        note.document
            .get_text("content")
            .insert(0, &markdown)
            .map_err(|_| WorkspaceError::Save)?;
        store
            .save_all(&[(CATALOG_ROOM, &catalog_doc), (&room, &note)])
            .map_err(|_| WorkspaceError::Save)?;
        Ok(NoteEntry {
            id: id.to_string(),
            path: path.as_str().to_owned(),
        })
    }

    pub fn load_note(&self, document_id: String) -> Result<String, WorkspaceError> {
        let room = room_id(&document_id).ok_or(WorkspaceError::Read)?;
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        let checkpoint = store.load(&room).map_err(|_| WorkspaceError::Read)?;
        Ok(checkpoint.document.get_text("content").to_string())
    }

    pub fn save_note(&self, document_id: String, markdown: String) -> Result<(), WorkspaceError> {
        let room = room_id(&document_id).ok_or(WorkspaceError::Save)?;
        let mut store = self.store.lock().map_err(|_| WorkspaceError::Save)?;
        if !store.contains(&room).map_err(|_| WorkspaceError::Save)? {
            return Err(WorkspaceError::Save);
        }
        let checkpoint = store.load(&room).map_err(|_| WorkspaceError::Save)?;
        let text = checkpoint.document.get_text("content");
        text.update(&markdown, Default::default())
            .map_err(|_| WorkspaceError::Save)?;
        store
            .save(&room, &checkpoint)
            .map_err(|_| WorkspaceError::Save)?;
        Ok(())
    }
}

fn room_id(value: &str) -> Option<String> {
    let id = Uuid::parse_str(value).ok()?;
    Some(format!("note/{id}"))
}
