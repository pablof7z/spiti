use std::collections::{BTreeMap, HashSet};

use anyhow::{Result, ensure};
use notes_peer::{
    checkpoint::CheckpointStore,
    markdown::MarkdownRoot,
    workspace::{CATALOG_ROOM, Catalog},
    workspace_path::WorkspacePath,
};

use super::{MAX_NOTE_BYTES, splice::NoteEdit};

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
