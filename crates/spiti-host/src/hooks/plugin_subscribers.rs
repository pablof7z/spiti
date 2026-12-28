use std::{
    collections::{BTreeMap, HashMap, HashSet},
    sync::Arc,
    time::Duration,
};

use notes_peer::{LocalNotes, workspace::parse_note_room_uuid};
use tokio::sync::Semaphore;
use uuid::Uuid;

use crate::{change_attribution::hook_frontmatter, workspace_peer::FolderWorkspace};

pub(super) const PLUGIN_SUBSCRIBER_DEBOUNCE: Duration = Duration::from_millis(250);
pub(super) const PLUGIN_SUBSCRIBER_MAX_WAIT: Duration = Duration::from_millis(1000);

#[derive(Clone, Debug)]
pub(super) struct PendingPluginSubscriber {
    pub(super) first_seen: tokio::time::Instant,
    pub(super) deadline: tokio::time::Instant,
    pub(super) saw_remote: bool,
}

pub(super) fn enqueue_plugin_subscriber(
    pending_plugin_subscribers: &mut HashMap<Uuid, PendingPluginSubscriber>,
    uuid: Uuid,
    now: tokio::time::Instant,
    saw_remote: bool,
) {
    pending_plugin_subscribers
        .entry(uuid)
        .and_modify(|entry| {
            let capped = entry.first_seen + PLUGIN_SUBSCRIBER_MAX_WAIT;
            entry.deadline = std::cmp::min(capped, now + PLUGIN_SUBSCRIBER_DEBOUNCE);
            entry.saw_remote |= saw_remote;
        })
        .or_insert_with(|| PendingPluginSubscriber {
            first_seen: now,
            deadline: now + PLUGIN_SUBSCRIBER_DEBOUNCE,
            saw_remote,
        });
}

/// Delivers a note event to every compiled `PluginHookSubscriber` with
/// per-subscriber panic containment so one panicking or failing subscriber
/// never blocks delivery to healthy subscribers.
pub(super) fn deliver_plugin_hook_event(
    subscribers: &[(
        String,
        Arc<dyn notes_peer::spiti_plugin_api::PluginHookSubscriber>,
    )],
    ctx: &notes_peer::spiti_plugin_api::PluginHookContext,
) -> Vec<(String, notes_peer::spiti_plugin_api::PluginError)> {
    let mut failures = Vec::new();
    for (plugin_id, sub) in subscribers {
        let result = notes_peer::plugins::guard::call_plugin(
            plugin_id,
            "hook_subscriber.on_note_event",
            || sub.on_note_event(ctx),
        );
        if let Err(err) = result {
            eprintln!(
                "spiti daemon: plugin hook subscriber `{plugin_id}` failed for {}: {err}",
                ctx.logical_path
            );
            failures.push((plugin_id.clone(), err));
        }
    }
    failures
}

pub(super) fn dispatch_newly_published_plugin_subscribers(
    workspace: &Arc<FolderWorkspace>,
    known_published_uuids: &mut HashSet<Uuid>,
    known_plugin_props: &mut HashMap<Uuid, BTreeMap<String, String>>,
    pending_plugin_subscribers: &mut HashMap<Uuid, PendingPluginSubscriber>,
    has_plugin_subscribers: bool,
    now: tokio::time::Instant,
    saw_remote: bool,
) {
    let _ = workspace.with_checkpoint(|store, _| {
        let files = store.file_catalog()?;
        let current_published: HashSet<Uuid> =
            files.winning_claims().map(|entry| entry.document).collect();
        // Prune removed, tombstoned, or demoted UUIDs without touching
        // already-published surviving entries before `parse_plugin_data_room` diffs them.
        known_plugin_props.retain(|uuid, _| current_published.contains(uuid));
        let newly_published: Vec<Uuid> = current_published
            .iter()
            .copied()
            .filter(|uuid| !known_published_uuids.contains(uuid))
            .collect();
        if !newly_published.is_empty() {
            let new_rooms: Vec<String> = newly_published
                .iter()
                .map(|uuid| notes_peer::workspace::note_room(*uuid))
                .collect();
            let room_refs: Vec<&str> = new_rooms.iter().map(String::as_str).collect();
            for prop in store.read_indexed_plugin_properties_for_rooms(&room_refs, true)? {
                let Some(uuid) = parse_note_room_uuid(&prop.room) else {
                    continue;
                };
                known_plugin_props
                    .entry(uuid)
                    .or_default()
                    .entry(prop.key)
                    .or_insert(prop.value);
            }
            if has_plugin_subscribers {
                for uuid in newly_published {
                    enqueue_plugin_subscriber(pending_plugin_subscribers, uuid, now, saw_remote);
                }
            }
        }
        *known_published_uuids = current_published;
        Ok(())
    });
}

pub(super) fn dispatch_plugin_hook_subscribers(
    group_id: Uuid,
    peer: &Arc<LocalNotes>,
    workspace: &Arc<FolderWorkspace>,
    note_uuid: Uuid,
    saw_remote: bool,
    subscribers: &[(
        String,
        Arc<dyn notes_peer::spiti_plugin_api::PluginHookSubscriber>,
    )],
    semaphore: &Arc<Semaphore>,
) {
    let peer = Arc::clone(peer);
    let workspace = Arc::clone(workspace);
    let subscribers: Vec<_> = subscribers
        .iter()
        .map(|(id, sub)| (id.clone(), Arc::clone(sub)))
        .collect();
    let sem = Arc::clone(semaphore);

    tokio::spawn(async move {
        let Ok(_permit) = sem.acquire_owned().await else {
            return;
        };
        let _ = tokio::task::spawn_blocking(move || {
            let resolved = workspace
                .with_checkpoint(|store, _| {
                    let files = store.file_catalog()?;
                    let Some(entry) = files.winning_claim_for(note_uuid) else {
                        return Ok(None);
                    };
                    if entry.document != note_uuid || files.is_archived(&entry.path) {
                        return Ok(None);
                    }
                    let logical_path = files
                        .resolver()
                        .logical_for_storage(&entry.path)
                        .as_str()
                        .to_owned();
                    let note_room = format!("note/{note_uuid}");
                    if !store.contains(&note_room)? {
                        return Ok(None);
                    }
                    let document = store.load(&note_room)?.document;
                    let text = document.get_text("content").to_string();
                    let projection = peer.property_read_context(store)?;
                    let (observed, _) = peer.project_note_properties(
                        store,
                        &projection,
                        &note_room,
                        &text,
                        &document,
                    )?;
                    let properties_json =
                        serde_json::to_string(&hook_frontmatter(&observed.values))?;
                    Ok(Some((logical_path, properties_json)))
                })
                .ok()
                .flatten();
            let Some((logical_path, properties_json)) = resolved else {
                return;
            };
            let ctx = notes_peer::spiti_plugin_api::PluginHookContext {
                group_id: group_id.to_string(),
                event: "note.updated".to_string(),
                logical_path,
                properties_json,
                is_local_edit: !saw_remote,
                is_agent_edit: false,
            };
            let _ = deliver_plugin_hook_event(&subscribers, &ctx);
        })
        .await;
    });
}
