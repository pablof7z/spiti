use std::collections::HashMap;

use anyhow::Result;
use notes_peer::{
    LocalNotes,
    checkpoint::CheckpointStore,
    workspace::{CATALOG_ROOM, Catalog},
};

use crate::{
    outline::canonical_tree_path,
    write_tx::{EditSession, ExpandedStagedWrite, NoteEdit, edit_target, editor_body},
};

use super::{PlanResult, TreeEditResult, patch::current_content_message};

pub(super) struct PendingPreview {
    pub intent: EditIntent,
    pub lease: notes_peer::presence::EditPreview,
}

pub(super) struct EditIntent {
    pub path: String,
    pub room: String,
    pub original: String,
    pub targets: Vec<GuardedTarget>,
    pub replacement_path: Option<String>,
}

pub(super) struct GuardedTarget {
    pub range: notes_peer::presence::EditTarget,
    pub first: Option<loro::cursor::Cursor>,
    pub last: Option<loro::ID>,
    pub removed: String,
    pub inserted: String,
}

impl GuardedTarget {
    fn same_passage(&self, other: &Self) -> bool {
        self.first.as_ref().and_then(|c| c.id) == other.first.as_ref().and_then(|c| c.id)
            && self.last == other.last
            && self.removed == other.removed
            && self.inserted == other.inserted
    }
}

/// Resolve the exact occurrences selected in the first planning pass against the
/// current checkpoint. A duplicate typed elsewhere cannot retarget the batch.
pub(super) fn recheck_replacement_positions(
    store: &CheckpointStore,
    pending: &[PendingPreview],
) -> Result<HashMap<String, Vec<Option<usize>>>> {
    use loro::cursor::PosType;
    let mut positions = HashMap::new();
    for preview in pending {
        let Some(path) = &preview.intent.replacement_path else {
            continue;
        };
        let checkpoint = store.load(&preview.intent.room)?;
        let doc = &checkpoint.document;
        let text = doc.get_text("content");
        let starts = preview
            .intent
            .targets
            .iter()
            .map(|target| {
                let cursor = target.first.as_ref()?;
                let pos = doc.get_cursor_pos(cursor).ok()?.current.pos;
                text.convert_pos(pos, PosType::Unicode, PosType::Bytes)
            })
            .collect();
        positions.insert(path.clone(), starts);
    }
    Ok(positions)
}

pub(super) fn check_edit_previews(
    store: &CheckpointStore,
    peer: &LocalNotes,
    agent: &EditSession,
    writes: &[ExpandedStagedWrite],
    pending: &[PendingPreview],
) -> Result<Option<PlanResult>> {
    let intents = edit_intents(store, writes)?;
    if pending.is_empty() {
        let actor = agent.display_actor();
        let mut previews: Vec<PendingPreview> = Vec::new();
        for intent in intents {
            let lease = match peer.announce_edit(
                intent.room.clone(),
                actor.system.clone(),
                actor.id.clone(),
                actor.handle.clone(),
                intent.targets.iter().map(|t| t.range.clone()).collect(),
            ) {
                Ok(lease) => lease,
                Err(error) => {
                    for preview in previews {
                        peer.finish_edit_preview(&preview.lease);
                    }
                    return Err(error);
                }
            };
            previews.push(PendingPreview { intent, lease });
        }
        if previews.iter().any(|p| p.lease.observed) {
            return Ok(Some(PlanResult::Preview(previews)));
        }
        for preview in previews {
            peer.finish_edit_preview(&preview.lease);
        }
    } else {
        for preview in pending {
            let current = intents.iter().find(|i| i.room == preview.intent.room);
            let reason = match current {
                Some(i)
                    if i.targets.len() == preview.intent.targets.len()
                        && intents.len() == pending.len() =>
                {
                    if let Some(index) = i
                        .targets
                        .iter()
                        .zip(&preview.intent.targets)
                        .position(|(now, before)| !now.same_passage(before))
                    {
                        format!("Replacement {} changed during the edit preview.", index + 1)
                    } else if peer.edit_preview_ready(&preview.lease, &i.original) {
                        continue;
                    } else {
                        "An editor has not confirmed that its current text is saved.".into()
                    }
                }
                _ => "The selected passage changed during the edit preview.".into(),
            };
            let latest = store
                .load(&preview.intent.room)?
                .document
                .get_text("content")
                .to_string();
            return Ok(Some(PlanResult::Blocked(vec![TreeEditResult {
                path: preview.intent.path.clone(),
                status: "conflict".into(),
                change_id: None,
                message: Some(current_content_message(&reason, &latest)),
                candidates: None,
            }])));
        }
    }
    Ok(None)
}

pub(super) async fn wait_for_observed_previews(peer: &LocalNotes, pending: &[PendingPreview]) {
    if !pending.iter().any(|p| p.lease.observed) {
        return;
    }
    // Give the editor time to receive the selection and flush pending input,
    // then leave it selected for a full second. No write lock spans either wait.
    let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(1);
    loop {
        let ready_rev = peer.preview_ready_revision();
        if pending
            .iter()
            .all(|p| peer.edit_preview_ready(&p.lease, &p.intent.original))
        {
            break;
        }
        if tokio::time::timeout_at(deadline, peer.wait_for_preview_ready_change(ready_rev))
            .await
            .is_err()
        {
            break;
        }
    }
    // timer-allow: ui-delay (leave edit preview highlighted for 1s before applying)
    tokio::time::sleep(std::time::Duration::from_secs(1)).await;
}

fn edit_intents(
    store: &CheckpointStore,
    writes: &[ExpandedStagedWrite],
) -> Result<Vec<EditIntent>> {
    let mut intents = Vec::new();
    if !writes
        .iter()
        .any(|w| w.original.is_some() && w.current.is_some())
    {
        return Ok(intents);
    }
    let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
    let claims = catalog.claims();
    for w in writes {
        let (Some(old), Some(new)) = (&w.original, &w.current) else {
            continue;
        };
        let Some(entry) = claims.get(&w.path.comparison_key()).and_then(|v| v.first()) else {
            continue;
        };
        let before = editor_body(old);
        let after = editor_body(new);
        if before == after {
            continue;
        }
        let room = format!("note/{}", entry.document);
        let checkpoint = store.load(&room)?;
        let text = checkpoint.document.get_text("content");
        let base = old.len() - before.len();
        let target = |offset: usize, removed: &str, inserted: &str| {
            let from = old[..base + offset].chars().count();
            let to = from + removed.chars().count();
            let anchor = |index: usize| text.get_cursor(index, Default::default());
            let (first, last) = if from == to {
                (from.checked_sub(1).and_then(anchor), anchor(from))
            } else {
                (anchor(from), anchor(to - 1))
            };
            GuardedTarget {
                range: edit_target(offset, removed, inserted, &before),
                first,
                last: last.and_then(|c| c.id),
                removed: removed.into(),
                inserted: inserted.into(),
            }
        };
        let batch =
            NoteEdit::body_replacements(&w.edits).filter(|b| b.iter().all(|r| r.start >= base));
        let targets = if let Some(batch) = batch {
            batch
                .iter()
                .map(|r| target(r.start - base, &r.old, &r.new))
                .collect()
        } else {
            let prefix: usize = before
                .chars()
                .zip(after.chars())
                .take_while(|(a, b)| a == b)
                .map(|(c, _)| c.len_utf8())
                .sum();
            let suffix: usize = before[prefix..]
                .chars()
                .rev()
                .zip(after[prefix..].chars().rev())
                .take_while(|(a, b)| a == b)
                .map(|(c, _)| c.len_utf8())
                .sum();
            vec![target(
                prefix,
                &before[prefix..before.len() - suffix],
                &after[prefix..after.len() - suffix],
            )]
        };
        intents.push(EditIntent {
            path: canonical_tree_path(&w.path),
            room,
            original: old.clone(),
            targets,
            replacement_path: batch.map(|_| w.path.comparison_key()),
        });
    }
    Ok(intents)
}
