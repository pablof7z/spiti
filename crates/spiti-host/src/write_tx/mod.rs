mod commit;
mod splice;
mod validate;

use anyhow::{Result, ensure};
use notes_peer::{
    LocalNotes,
    checkpoint::CheckpointStore,
    history::{AgentCommitAttribution, CommitActor, format_commit_attribution},
    markdown::MarkdownRoot,
    presence::PresenceActivity,
    workspace::{CATALOG_ROOM, Catalog},
    workspace_path::{AssetPath, WorkspacePath},
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

pub(crate) use commit::commit_staged_writes;
pub(crate) use splice::{LocatedReplacement, NoteEdit, edit_target, editor_body};
pub(crate) use validate::{
    ExpandedStagedWrite, StagedWrite, expand_staged_writes_with_checked_sync,
    validate_agent_membership, validate_staged_writes,
};

pub const MAX_NOTE_BYTES: usize = 8 * 1024 * 1024;
const CLI_EXTERNAL_PRESENCE_TTL_SECS: u64 = 5;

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

/// Typed options for `commit_staged_writes`, preventing positional argument swaps.
#[derive(Default)]
pub(crate) struct CommitOptions<'a> {
    pub commit_message: Option<&'a str>,
    pub session_id: Option<&'a str>,
    pub attachment: Option<(&'a AssetPath, &'a [u8])>,
    pub moved_pairs: &'a [(WorkspacePath, WorkspacePath)],
    pub actor_npub: Option<&'a str>,
}

pub(crate) fn publish_session_external_presence(
    peer: &LocalNotes,
    path: &str,
    session: Option<&EditSession>,
) {
    let Some(session) = session.filter(|s| s.id != crate::hooks::HOOK_LOOPBACK_SESSION_ID) else {
        return;
    };
    let actor = session.display_actor();
    let _ = peer.publish_external_presence(
        path.to_owned(),
        actor.system,
        actor.id,
        actor.handle,
        PresenceActivity::Editing,
        CLI_EXTERNAL_PRESENCE_TTL_SECS,
    );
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
        &CommitOptions {
            commit_message,
            ..Default::default()
        },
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
    use tempfile::tempdir;

    #[test]
    fn write_live_note_records_commit_message_instead_of_session_baseline() -> Result<()> {
        let dir = tempdir()?;
        let db_path = dir.path().join("workspace.sqlite");
        let md_dir = dir.path().join("markdown");
        std::fs::create_dir_all(&md_dir)?;
        let mut store = CheckpointStore::open(&db_path)?;
        let files = MarkdownRoot::open(&md_dir)?;
        let path = WorkspacePath::parse("hello.md")?;
        let msg = "agent-session:test-123";

        write_live_note_to_store(&mut store, &files, &path, "# Hello\n", Some(msg))?;

        let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
        let entry = catalog
            .entries()
            .into_iter()
            .find(|e| e.path == path)
            .expect("created note in catalog");
        let note_cp = store.load(&format!("note/{}", entry.document))?;
        let has_msg = note_cp.document.oplog_frontiers().iter().any(|id| {
            note_cp
                .document
                .get_change(id)
                .and_then(|meta| meta.message)
                .as_deref()
                == Some(msg)
        });
        assert!(
            has_msg,
            "commit message must be recorded on the Loro commit"
        );
        assert!(
            store
                .load_session_baseline(msg, &path.comparison_key())?
                .is_none(),
            "commit message must not be recorded as a session_id baseline"
        );
        Ok(())
    }
}
