use std::{
    path::Path,
    sync::{Arc, Mutex},
};

use anyhow::{Context, Result, ensure};
use unicode_normalization::UnicodeNormalization;
use uuid::Uuid;

use crate::{
    checkpoint::CheckpointStore,
    mobile::MobilePeer,
    presence::PeerPresence,
    workspace::{CATALOG_ROOM, Catalog},
    workspace_path::WorkspacePath,
};

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum WorkspaceError {
    #[error("Could not open notes storage")]
    Open,
    #[error("Could not load notes")]
    Read,
    #[error("Could not save the note")]
    Save,
    #[error("The invite does not match this workspace")]
    InvalidInvite,
    #[error("Workspace approval is required")]
    ApprovalRequired,
    #[error("The workspace peer is unavailable")]
    Unavailable,
}

#[derive(uniffi::Record)]
pub struct PeerNote {
    pub path: String,
    pub markdown: String,
    pub pending: bool,
}

#[derive(uniffi::Record)]
pub struct PeerPerson {
    pub id: String,
    pub name: String,
    pub detail: Option<String>,
    pub active: bool,
}

#[derive(uniffi::Record)]
pub struct PeerRoster {
    pub current_member_id: Option<String>,
    pub members: Vec<PeerPerson>,
}

#[derive(uniffi::Object)]
pub struct LocalNotes {
    store: Arc<Mutex<CheckpointStore>>,
    peer: MobilePeer,
}

#[uniffi::export]
pub fn normalize_note_path(path: String) -> Option<String> {
    let path: String = path.trim_start_matches('/').nfc().collect();
    WorkspacePath::parse(&path)
        .ok()
        .map(|valid| valid.as_str().to_owned())
}

#[uniffi::export(async_runtime = "tokio")]
impl LocalNotes {
    #[uniffi::constructor]
    pub fn open(path: String) -> Result<Self, WorkspaceError> {
        let store = CheckpointStore::open(Path::new(&path)).map_err(|_| WorkspaceError::Open)?;
        let peer = MobilePeer::new(&store).map_err(|_| WorkspaceError::Open)?;
        Ok(Self {
            store: Arc::new(Mutex::new(store)),
            peer,
        })
    }

    pub fn endpoint_id(&self) -> String {
        self.peer.endpoint_id().to_string()
    }

    pub fn roster(&self) -> Result<Option<PeerRoster>, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        let roster = MobilePeer::roster(&store).map_err(|_| WorkspaceError::Read)?;
        Ok(roster.map(|roster| {
            let current_member_id = roster
                .devices
                .iter()
                .find(|grant| grant.endpoint == self.peer.endpoint_id())
                .and_then(|grant| grant.person)
                .map(|id| id.to_string());
            let members = roster
                .people
                .into_iter()
                .map(|(id, person)| PeerPerson {
                    id: id.to_string(),
                    name: person.display_name,
                    detail: person.detail,
                    active: true,
                })
                .collect();
            PeerRoster {
                current_member_id,
                members,
            }
        }))
    }

    pub fn issue_invite(&self, name: String) -> Result<String, WorkspaceError> {
        let store = self.store.lock().map_err(|_| WorkspaceError::Read)?;
        self.peer
            .issue(&store, name)
            .map_err(|_| WorkspaceError::ApprovalRequired)
    }

    pub async fn enroll(
        &self,
        token: String,
        staging: bool,
        local_fixture: bool,
    ) -> Result<(), WorkspaceError> {
        self.peer
            .enroll(&self.store, &token, staging, local_fixture)
            .await
    }

    pub async fn synchronize(&self) -> Result<(), WorkspaceError> {
        self.peer.synchronize(self.store.clone()).await
    }

    pub async fn pause(&self) {
        self.peer.pause().await;
    }

    pub fn set_open_note(&self, path: Option<String>, name: String, editing: bool) {
        let room = path.and_then(|path| self.note_room(&path).ok().flatten());
        self.peer.presence.edit(room, &name, editing);
    }

    pub fn collaborators(&self) -> Vec<PeerPresence> {
        self.peer.presence.visible()
    }

    pub fn notes(&self) -> Result<Vec<PeerNote>, WorkspaceError> {
        self.read_notes().map_err(|_| WorkspaceError::Read)
    }

    pub fn save_note(&self, path: String, markdown: String) -> Result<(), WorkspaceError> {
        self.save_notes(&[(path, markdown)])
            .map_err(|_| WorkspaceError::Save)
    }

    pub fn save_linked_note(
        &self,
        parent: String,
        parent_markdown: String,
        child: String,
        child_markdown: String,
    ) -> Result<(), WorkspaceError> {
        self.save_notes(&[(child, child_markdown), (parent, parent_markdown)])
            .map_err(|_| WorkspaceError::Save)
    }
}

impl LocalNotes {
    fn note_room(&self, path: &str) -> Result<Option<String>> {
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not read notes"))?;
        let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
        Ok(catalog
            .entries()
            .find(|entry| entry.path.as_str() == path)
            .map(|entry| format!("note/{}", entry.document)))
    }

    fn read_notes(&self) -> Result<Vec<PeerNote>> {
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not read notes"))?;
        let checkpoint = store.load(CATALOG_ROOM)?;
        let catalog = Catalog::load(&checkpoint.document)?;
        let mut available = Vec::new();
        for entry in catalog.entries() {
            let room = format!("note/{}", entry.document);
            if store.contains(&room)? {
                let checkpoint = store.load(&room)?;
                available.push(PeerNote {
                    path: entry.path.as_str().to_owned(),
                    markdown: checkpoint.document.get_text("content").to_string(),
                    pending: checkpoint.kind2_coverage.as_ref().is_none_or(|version| {
                        !version.includes_vv(&checkpoint.document.oplog_vv())
                    }),
                });
            }
        }
        Ok(available)
    }

    fn save_notes(&self, notes: &[(String, String)]) -> Result<()> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not save notes"))?;
        let catalog_doc = store.load(CATALOG_ROOM)?;
        let mut changed = Vec::with_capacity(notes.len());
        for (path, markdown) in notes {
            let path = WorkspacePath::parse(path)?;
            let catalog = Catalog::load(&catalog_doc.document)?;
            let claims = catalog.claims();
            let matches = claims
                .get(&path.comparison_key())
                .map(Vec::as_slice)
                .unwrap_or_default();
            ensure!(matches.len() <= 1, "conflicting note paths");
            let id = if let Some(entry) = matches.first() {
                ensure!(
                    entry.path == path,
                    "note path differs from the active claim"
                );
                entry.document
            } else {
                let id = Uuid::new_v4();
                catalog.insert(&catalog_doc.document, id, &path)?;
                id
            };
            let room = format!("note/{id}");
            let checkpoint = store.load(&room)?;
            if checkpoint.document.oplog_vv().is_empty() {
                // Even an empty note needs a CRDT operation to transfer its existence.
                checkpoint
                    .document
                    .get_map("note")
                    .insert("created", true)?;
            }
            checkpoint
                .document
                .get_text("content")
                .update(markdown, Default::default())
                .context("update Markdown")?;
            checkpoint.document.commit();
            changed.push((room, checkpoint));
        }
        let mut writes: Vec<_> = changed
            .iter()
            .map(|(room, checkpoint)| (room.as_str(), checkpoint))
            .collect();
        writes.push((CATALOG_ROOM, &catalog_doc));
        store.save_all(&writes)
    }
}
