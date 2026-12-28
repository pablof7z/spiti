use std::{
    collections::{HashMap, HashSet},
    path::PathBuf,
    sync::Arc,
    time::{Duration, Instant},
};

use iroh::EndpointId;
use notes_peer::{
    LocalNotes,
    checkpoint::RoomDelta,
    history::{latest_commit_attribution, note_last_saved_ms},
    workspace::{CATALOG_ROOM, SETTINGS_ROOM, parse_note_room_uuid},
};
use tokio::{
    sync::{RwLock, Semaphore, watch},
    task::JoinHandle,
};
use uuid::Uuid;

use crate::{
    change_attribution::{has_non_agent_change_since, load_plugin_room_doc, now_epoch_ms},
    config::{HookConfig, HookEvent},
    hook_store::ActiveHookSnapshot,
    mac_ipc::{UiCommandBridgeSlot, new_ui_command_bridge_slot},
    plugin_prop_delta::{read_all_indexed_plugin_props_by_uuid, resolve_current_plugin_version},
    workspace_peer::FolderWorkspace,
};

use super::{
    journal::{
        HookErrorStore, HookLogEntry, MAX_ERROR_SNIPPET_BYTES, append_hook_log,
        hook_errors_path_for_log, record_hook_error_outcome, truncate_utf8,
    },
    matcher::{HookPayload, evaluate_hook},
    plugin_subscribers::{
        PendingPluginSubscriber, dispatch_newly_published_plugin_subscribers,
        dispatch_plugin_hook_subscribers, enqueue_plugin_subscriber,
    },
    runner::execute_hook,
    search::{HookSearchCatalog, evaluate_search_query, evaluate_search_query_with_engine},
    state_diff::{
        KnownNoteState, PendingNote, diff_known_plugin_props_for_uuid, last_saved_advanced,
        process_ready_note, schedule_attachment_diff, schedule_catalog_diff, snapshot_known_notes,
    },
};

/// Spawns a background watcher for one `RunningGroup` that listens to
/// `CheckpointStore::change_log()`, debounces bursts per `(note, hook)`, suppresses loops
/// and duplicate content hashes, and runs matching hooks with bounded concurrency.
#[allow(clippy::too_many_arguments)]
pub fn spawn_group_hook_watcher(
    group_id: Uuid,
    group_name: Arc<RwLock<Option<String>>>,
    markdown_dir: PathBuf,
    workspace: Arc<FolderWorkspace>,
    peer: Arc<LocalNotes>,
    hooks: Vec<HookConfig>,
    hooks_log_path: PathBuf,
    semaphore: Arc<Semaphore>,
    stop_rx: watch::Receiver<bool>,
) -> JoinHandle<()> {
    let error_store = Arc::new(HookErrorStore::new(hook_errors_path_for_log(
        &hooks_log_path,
    )));
    spawn_group_hook_watcher_with_error_store(
        group_id,
        group_name,
        markdown_dir,
        workspace,
        peer,
        hooks,
        hooks_log_path,
        error_store,
        semaphore,
        stop_rx,
    )
}

#[allow(clippy::too_many_arguments)]
pub fn spawn_group_hook_watcher_with_error_store(
    group_id: Uuid,
    group_name: Arc<RwLock<Option<String>>>,
    markdown_dir: PathBuf,
    workspace: Arc<FolderWorkspace>,
    peer: Arc<LocalNotes>,
    hooks: Vec<HookConfig>,
    hooks_log_path: PathBuf,
    error_store: Arc<HookErrorStore>,
    semaphore: Arc<Semaphore>,
    stop_rx: watch::Receiver<bool>,
) -> JoinHandle<()> {
    let (_tx, rx) = watch::channel(Arc::new(ActiveHookSnapshot {
        revision: String::new(),
        hooks_enabled: true,
        hooks,
        sources: HashMap::new(),
    }));
    spawn_group_hook_watcher_with_engine(
        group_id,
        group_name,
        markdown_dir,
        workspace,
        peer,
        rx,
        hooks_log_path,
        error_store,
        semaphore,
        new_ui_command_bridge_slot(),
        stop_rx,
        None,
    )
}

#[allow(clippy::too_many_arguments)]
pub fn spawn_group_hook_watcher_live(
    group_id: Uuid,
    group_name: Arc<RwLock<Option<String>>>,
    markdown_dir: PathBuf,
    workspace: Arc<FolderWorkspace>,
    peer: Arc<LocalNotes>,
    active_rx: watch::Receiver<Arc<ActiveHookSnapshot>>,
    hooks_log_path: PathBuf,
    error_store: Arc<HookErrorStore>,
    semaphore: Arc<Semaphore>,
    ui_command_bridge: UiCommandBridgeSlot,
    stop_rx: watch::Receiver<bool>,
) -> JoinHandle<()> {
    spawn_group_hook_watcher_with_engine(
        group_id,
        group_name,
        markdown_dir,
        workspace,
        peer,
        active_rx,
        hooks_log_path,
        error_store,
        semaphore,
        ui_command_bridge,
        stop_rx,
        None,
    )
}

#[allow(clippy::too_many_arguments)]
pub(super) fn spawn_group_hook_watcher_with_engine(
    group_id: Uuid,
    group_name: Arc<RwLock<Option<String>>>,
    markdown_dir: PathBuf,
    workspace: Arc<FolderWorkspace>,
    peer: Arc<LocalNotes>,
    active_rx: watch::Receiver<Arc<ActiveHookSnapshot>>,
    hooks_log_path: PathBuf,
    error_store: Arc<HookErrorStore>,
    semaphore: Arc<Semaphore>,
    ui_command_bridge: UiCommandBridgeSlot,
    stop_rx: watch::Receiver<bool>,
    engine_override: Option<PathBuf>,
) -> JoinHandle<()> {
    spawn_group_hook_watcher_inner(
        group_id,
        group_name,
        markdown_dir,
        workspace,
        peer,
        active_rx,
        hooks_log_path,
        error_store,
        semaphore,
        ui_command_bridge,
        stop_rx,
        engine_override,
        None,
    )
}

#[allow(clippy::too_many_arguments)]
pub(super) fn spawn_group_hook_watcher_inner(
    group_id: Uuid,
    group_name: Arc<RwLock<Option<String>>>,
    markdown_dir: PathBuf,
    workspace: Arc<FolderWorkspace>,
    peer: Arc<LocalNotes>,
    mut active_rx: watch::Receiver<Arc<ActiveHookSnapshot>>,
    hooks_log_path: PathBuf,
    error_store: Arc<HookErrorStore>,
    semaphore: Arc<Semaphore>,
    ui_command_bridge: UiCommandBridgeSlot,
    mut stop_rx: watch::Receiver<bool>,
    engine_override: Option<PathBuf>,
    plugin_subscribers_override: Option<
        Vec<(
            String,
            Arc<dyn notes_peer::spiti_plugin_api::PluginHookSubscriber>,
        )>,
    >,
) -> JoinHandle<()> {
    tokio::spawn(async move {
        let local_endpoint: EndpointId = match peer.endpoint_id().parse() {
            Ok(ep) => ep,
            Err(err) => {
                eprintln!("Hook watcher disabled for group {group_id}: invalid endpoint id: {err}");
                return;
            }
        };

        let initial_snapshot = active_rx.borrow().clone();
        let initial_needs_attachment_kinds = initial_snapshot
            .hooks
            .iter()
            .any(|h| h.enabled && !h.attachment_kinds.is_empty());
        let init = workspace.with_checkpoint(|store, _| {
            let change_log = store.change_log();
            let cursor = change_log.current_seq();
            let known = snapshot_known_notes(&peer, store, initial_needs_attachment_kinds)?;
            let known_plugin_props = read_all_indexed_plugin_props_by_uuid(store)?;
            Ok((change_log, cursor, known, known_plugin_props))
        });
        let (change_log, mut cursor, initial_known, mut known_plugin_props) = match init {
            Ok(v) => v,
            Err(err) => {
                eprintln!("Hook watcher init failed for group {group_id}: {err:#}");
                return;
            }
        };

        let mut hooks_enabled = initial_snapshot.hooks_enabled;
        let mut hooks = initial_snapshot.hooks.clone();
        let mut known_published_uuids: HashSet<Uuid> = initial_known.keys().copied().collect();
        let mut hook_known: Vec<HashMap<Uuid, KnownNoteState>> = vec![initial_known; hooks.len()];
        let plugin_subscribers = plugin_subscribers_override.unwrap_or_else(|| {
            notes_peer::plugins::PluginRegistry::from_compiled().hook_subscribers()
        });
        let mut change_rx = change_log.subscribe();
        let mut pending: HashMap<(Uuid, usize), PendingNote> = HashMap::new();
        let mut pending_plugin_subscribers: HashMap<Uuid, PendingPluginSubscriber> = HashMap::new();

        loop {
            let next_hook_deadline = pending.values().map(|p| p.deadline).min();
            let next_plugin_deadline = pending_plugin_subscribers
                .values()
                .map(|p| p.deadline)
                .min();
            let next_deadline = match (next_hook_deadline, next_plugin_deadline) {
                (Some(a), Some(b)) => Some(std::cmp::min(a, b)),
                (Some(a), None) | (None, Some(a)) => Some(a),
                (None, None) => None,
            };

            tokio::select! {
                _ = stop_rx.changed() => {
                    if *stop_rx.borrow() {
                        break;
                    }
                }
                Ok(()) = active_rx.changed() => {
                    let next = active_rx.borrow_and_update().clone();
                    let prev_hooks = std::mem::replace(&mut hooks, next.hooks.clone());
                    let prev_hook_ids: Vec<String> =
                        prev_hooks.iter().map(|h| h.id.clone()).collect();
                    let prev_known = std::mem::take(&mut hook_known);
                    let mut prev_by_id: HashMap<String, HashMap<Uuid, KnownNoteState>> = prev_hooks
                        .into_iter()
                        .zip(prev_known)
                        .map(|(h, k)| (h.id, k))
                        .collect();
                    let needs_fallback = hooks.iter().any(|h| !prev_by_id.contains_key(&h.id));
                    let fallback_known = if needs_fallback {
                        let next_needs_attachment_kinds = next
                            .hooks
                            .iter()
                            .any(|h| h.enabled && !h.attachment_kinds.is_empty());
                        workspace
                            .with_checkpoint(|store, _| {
                                snapshot_known_notes(&peer, store, next_needs_attachment_kinds)
                            })
                            .unwrap_or_default()
                    } else {
                        HashMap::new()
                    };
                    hook_known = hooks
                        .iter()
                        .map(|h| {
                            prev_by_id
                                .remove(&h.id)
                                .unwrap_or_else(|| fallback_known.clone())
                        })
                        .collect();
                    hooks_enabled = next.hooks_enabled;
                    let next_idx_by_id: HashMap<&str, usize> = hooks
                        .iter()
                        .enumerate()
                        .filter(|(_, h)| h.enabled)
                        .map(|(idx, h)| (h.id.as_str(), idx))
                        .collect();
                    let prev_pending = std::mem::take(&mut pending);
                    for ((uuid, old_idx), entry) in prev_pending {
                        let Some(hook_id) = prev_hook_ids.get(old_idx) else {
                            continue;
                        };
                        let Some(&new_idx) = next_idx_by_id.get(hook_id.as_str()) else {
                            continue;
                        };
                        match pending.entry((uuid, new_idx)) {
                            std::collections::hash_map::Entry::Occupied(mut occupied) => {
                                let existing = occupied.get_mut();
                                if entry.is_explicit_save && !existing.is_explicit_save {
                                    existing.deadline = entry.deadline;
                                    existing.is_explicit_save = true;
                                } else {
                                    existing.deadline =
                                        std::cmp::min(existing.deadline, entry.deadline);
                                }
                                existing.saw_remote |= entry.saw_remote;
                                if entry.plugin_props_changed {
                                    existing.plugin_props_changed = true;
                                    existing.plugin_props_has_non_agent |=
                                        entry.plugin_props_has_non_agent;
                                    if entry.plugin_props_attribution.is_some() {
                                        existing.plugin_props_attribution =
                                            entry.plugin_props_attribution;
                                        existing.plugin_props_is_agent_author =
                                            entry.plugin_props_is_agent_author;
                                    }
                                }
                            }
                            std::collections::hash_map::Entry::Vacant(vacant) => {
                                vacant.insert(entry);
                            }
                        }
                    }
                }
                res = change_rx.changed() => {
                    if res.is_err() {
                        break;
                    }
                    let prev_cursor = cursor;
                    let delta = change_log.since(prev_cursor, None);
                    let now = tokio::time::Instant::now();
                    match delta {
                        RoomDelta::Rooms { next_seq, rooms } => {
                            cursor = next_seq;
                            let mut catalog_changed = false;
                            let mut settings_changed = false;
                            let mut assets_changed = false;
                            let mut catalog_remote = false;
                            let mut settings_remote = false;
                            let mut assets_remote = false;
                            let mut note_rooms: Vec<(Uuid, String, bool)> = Vec::new();
                            let mut plugin_rooms: Vec<(Uuid, String, bool)> = Vec::new();
                            for room in rooms {
                                if room == CATALOG_ROOM {
                                    catalog_changed = true;
                                    if change_log.has_remote_change_since(prev_cursor, CATALOG_ROOM) {
                                        catalog_remote = true;
                                    }
                                } else if room == SETTINGS_ROOM {
                                    settings_changed = true;
                                    if change_log.has_remote_change_since(prev_cursor, SETTINGS_ROOM)
                                    {
                                        settings_remote = true;
                                    }
                                } else if room == notes_peer::workspace::ASSETS_ROOM {
                                    assets_changed = true;
                                    if change_log.has_remote_change_since(
                                        prev_cursor,
                                        notes_peer::workspace::ASSETS_ROOM,
                                    ) {
                                        assets_remote = true;
                                    }
                                } else if let Some(uuid) = parse_note_room_uuid(&room) {
                                    let saw_remote =
                                        change_log.has_remote_change_since(prev_cursor, &room);
                                    note_rooms.push((uuid, room, saw_remote));
                                } else if let Some(uuid) =
                                    notes_peer::plugins::note_data::parse_plugin_data_room(&room)
                                {
                                    let saw_remote =
                                        change_log.has_remote_change_since(prev_cursor, &room);
                                    plugin_rooms.push((uuid, room, saw_remote));
                                }
                            }
                            if catalog_changed {
                                dispatch_newly_published_plugin_subscribers(
                                    &workspace,
                                    &mut known_published_uuids,
                                    &mut known_plugin_props,
                                    &mut pending_plugin_subscribers,
                                    !plugin_subscribers.is_empty(),
                                    now,
                                    catalog_remote,
                                );
                            }
                            if catalog_changed || settings_changed {
                                schedule_catalog_diff(
                                    &workspace,
                                    &hooks,
                                    &hook_known,
                                    &mut pending,
                                    now,
                                    catalog_remote,
                                    settings_remote,
                                    settings_changed,
                                );
                            }
                            for (uuid, room, saw_remote) in note_rooms {
                                let current_last_saved_ms = workspace
                                    .with_checkpoint(|store, _| {
                                        if !store.contains(&room)? {
                                            return Ok(None);
                                        }
                                        Ok(note_last_saved_ms(&store.load(&room)?.document))
                                    })
                                    .ok()
                                    .flatten();
                                for (hook_idx, hook) in hooks.iter().enumerate() {
                                    if !hook.enabled {
                                        continue;
                                    }
                                    let prev_last_saved_ms = hook_known[hook_idx]
                                        .get(&uuid)
                                        .and_then(|k| k.last_saved_ms);
                                    let fire_saved_immediately =
                                        last_saved_advanced(current_last_saved_ms, prev_last_saved_ms)
                                            && hook.events.contains(&HookEvent::NoteSaved);
                                    let deadline = if fire_saved_immediately {
                                        now
                                    } else {
                                        now + Duration::from_secs(hook.debounce_secs)
                                    };
                                    pending
                                        .entry((uuid, hook_idx))
                                        .and_modify(|p| {
                                            if fire_saved_immediately {
                                                p.deadline = now;
                                                p.is_explicit_save = true;
                                            } else if !p.is_explicit_save {
                                                p.deadline = deadline;
                                            }
                                            p.saw_remote |= saw_remote;
                                        })
                                        .or_insert_with(|| {
                                            PendingNote::new(
                                                deadline,
                                                saw_remote,
                                                fire_saved_immediately,
                                            )
                                        });
                                }
                                if !plugin_subscribers.is_empty() {
                                    enqueue_plugin_subscriber(
                                        &mut pending_plugin_subscribers,
                                        uuid,
                                        now,
                                        saw_remote,
                                    );
                                }
                            }
                            if !plugin_rooms.is_empty() {
                                let _ = workspace.with_checkpoint(|store, _| {
                                    let mut cached_projection = None;
                                    for (uuid, room, saw_remote) in plugin_rooms {
                                        let changed = match diff_known_plugin_props_for_uuid(
                                            store,
                                            uuid,
                                            &mut known_plugin_props,
                                        ) {
                                            Ok(changed) => changed,
                                            Err(_) => continue,
                                        };
                                        if !changed {
                                            let any_known = hook_known
                                                .iter()
                                                .any(|known_map| known_map.contains_key(&uuid));
                                            if any_known
                                                && let Ok(current_plugin_version) =
                                                    resolve_current_plugin_version(store, &room)
                                            {
                                                for known_map in &mut hook_known {
                                                    if let Some(known) = known_map.get_mut(&uuid) {
                                                        known.last_plugin_version =
                                                            current_plugin_version.clone();
                                                    }
                                                }
                                            }
                                            continue;
                                        }
                                        if hooks.iter().any(|h| h.enabled) {
                                            let current_plugin_version =
                                                resolve_current_plugin_version(store, &room)
                                                    .ok()
                                                    .flatten();
                                            let plugin_doc =
                                                load_plugin_room_doc(store, uuid).ok().flatten();
                                            let projection = cached_projection
                                                .get_or_insert_with(|| {
                                                    peer.property_read_context(store).ok()
                                                });
                                            let people =
                                                projection.as_ref().and_then(|p| p.people());
                                            let attr = plugin_doc.as_ref().and_then(|doc| {
                                                latest_commit_attribution(
                                                    doc,
                                                    store.author(),
                                                    local_endpoint,
                                                    people,
                                                )
                                            });
                                            let is_agent_author = people
                                                .zip(
                                                    attr.as_ref()
                                                        .and_then(|a| a.author_id.as_deref()),
                                                )
                                                .is_some_and(|(roster, id)| {
                                                    roster.is_agent_npub(id)
                                                });
                                            for (hook_idx, hook) in hooks.iter().enumerate() {
                                                if !hook.enabled {
                                                    continue;
                                                }
                                                let prev_plugin_version = hook_known[hook_idx]
                                                    .get(&uuid)
                                                    .and_then(|k| k.last_plugin_version.as_ref());
                                                let has_non_agent =
                                                    plugin_doc.as_ref().is_some_and(|doc| {
                                                        has_non_agent_change_since(
                                                            doc,
                                                            prev_plugin_version,
                                                            people,
                                                        )
                                                    });
                                                if let Some(known) =
                                                    hook_known[hook_idx].get_mut(&uuid)
                                                {
                                                    known.last_plugin_version =
                                                        current_plugin_version.clone();
                                                }
                                                let deadline =
                                                    now + Duration::from_secs(hook.debounce_secs);
                                                pending
                                                    .entry((uuid, hook_idx))
                                                    .and_modify(|p| {
                                                        if !p.is_explicit_save {
                                                            p.deadline = deadline;
                                                        }
                                                        p.saw_remote |= saw_remote;
                                                        p.plugin_props_changed = true;
                                                        p.plugin_props_has_non_agent |=
                                                            has_non_agent;
                                                        p.plugin_props_is_agent_author =
                                                            is_agent_author;
                                                        p.plugin_props_attribution = attr.clone();
                                                    })
                                                    .or_insert_with(|| PendingNote {
                                                        deadline,
                                                        saw_remote,
                                                        is_explicit_save: false,
                                                        plugin_props_changed: true,
                                                        plugin_props_has_non_agent: has_non_agent,
                                                        plugin_props_is_agent_author:
                                                            is_agent_author,
                                                        plugin_props_attribution: attr.clone(),
                                                    });
                                            }
                                        }
                                        if !plugin_subscribers.is_empty() {
                                            enqueue_plugin_subscriber(
                                                &mut pending_plugin_subscribers,
                                                uuid,
                                                now,
                                                saw_remote,
                                            );
                                        }
                                    }
                                    Ok(())
                                });
                            }
                            if assets_changed {
                                schedule_attachment_diff(
                                    &workspace,
                                    &hooks,
                                    &hook_known,
                                    &mut pending,
                                    now,
                                    assets_remote,
                                );
                            }
                        }
                        RoomDelta::FullSync { next_seq } => {
                            cursor = next_seq;
                            schedule_catalog_diff(
                                &workspace,
                                &hooks,
                                &hook_known,
                                &mut pending,
                                now,
                                true,
                                true,
                                true,
                            );
                            if let Ok((current_published, new_plugin_props)) =
                                workspace.with_checkpoint(|store, _| {
                                    let current_published: HashSet<Uuid> = store
                                        .file_catalog()?
                                        .winning_claims()
                                        .map(|entry| entry.document)
                                        .collect();
                                    let new_plugin_props =
                                        read_all_indexed_plugin_props_by_uuid(store)?;
                                    Ok((current_published, new_plugin_props))
                                })
                            {
                                if !plugin_subscribers.is_empty() {
                                    for &uuid in &current_published {
                                        if !known_published_uuids.contains(&uuid) {
                                            enqueue_plugin_subscriber(
                                                &mut pending_plugin_subscribers,
                                                uuid,
                                                now,
                                                true,
                                            );
                                            continue;
                                        }
                                        let changed = match (
                                            known_plugin_props.get(&uuid),
                                            new_plugin_props.get(&uuid),
                                        ) {
                                            (None, None) => false,
                                            (Some(a), Some(b)) => a != b,
                                            (Some(a), None) => !a.is_empty(),
                                            (None, Some(b)) => !b.is_empty(),
                                        };
                                        if changed {
                                            enqueue_plugin_subscriber(
                                                &mut pending_plugin_subscribers,
                                                uuid,
                                                now,
                                                true,
                                            );
                                        }
                                    }
                                }
                                known_published_uuids = current_published;
                                known_plugin_props = new_plugin_props;
                            }
                        }
                    }
                }
                _ = async {
                    if let Some(dl) = next_deadline {
                        tokio::time::sleep_until(dl).await;
                    }
                }, if next_deadline.is_some() => {
                    let now = tokio::time::Instant::now();
                    let ready_plugin: Vec<(Uuid, PendingPluginSubscriber)> =
                        pending_plugin_subscribers
                            .iter()
                            .filter(|(_, p)| p.deadline <= now)
                            .map(|(uuid, p)| (*uuid, p.clone()))
                            .collect();
                    for (uuid, _) in &ready_plugin {
                        pending_plugin_subscribers.remove(uuid);
                    }
                    for (uuid, pending_info) in ready_plugin {
                        dispatch_plugin_hook_subscribers(
                            group_id,
                            &peer,
                            &workspace,
                            uuid,
                            pending_info.saw_remote,
                            &plugin_subscribers,
                            &semaphore,
                        );
                    }

                    let ready: Vec<((Uuid, usize), PendingNote)> = pending
                        .iter()
                        .filter(|(_, p)| p.deadline <= now)
                        .map(|(key, p)| (*key, p.clone()))
                        .collect();
                    for (key, _) in &ready {
                        pending.remove(key);
                    }
                    let current_group_name = group_name.read().await.clone();
                    // Reuse the catalog while draining ready hooks, without keeping the
                    // full snapshot resident while the watcher is idle.
                    let mut search_catalog = None;
                    for ((note_uuid, hook_idx), pending_info) in ready {
                        let hook = &hooks[hook_idx];
                        let emit_note_saved = pending_info.is_explicit_save
                            && hook.events.contains(&HookEvent::NoteSaved);
                        let recorded_plugin_props = pending_info.recorded_plugin_props();
                        let prepared = workspace.with_checkpoint(|store, _| {
                            let catalog = HookSearchCatalog::cached(&mut search_catalog, store)?;
                            let compute_attachment_kinds =
                                hook.enabled && !hook.attachment_kinds.is_empty();
                            let Some(ctx) = process_ready_note(
                                &peer,
                                store,
                                catalog,
                                group_id,
                                current_group_name.clone(),
                                &markdown_dir,
                                local_endpoint,
                                note_uuid,
                                pending_info.saw_remote,
                                emit_note_saved,
                                compute_attachment_kinds,
                                recorded_plugin_props.as_ref(),
                                &mut hook_known[hook_idx],
                            )? else {
                                return Ok(None);
                            };
                            if !evaluate_hook(hook, &ctx).matched {
                                return Ok(None);
                            }
                            let scope = hook.has_search_query().then(|| {
                                let scope = HookSearchCatalog::make_search_scope(store, &catalog.files, hook.view_path.as_deref(), false)?;
                                Ok::<_, anyhow::Error>((scope, ctx.search_roster.clone()))
                            });
                            Ok(Some((ctx, scope)))
                        });
                        let Ok(Some((ctx, scope))) = prepared else {
                            continue;
                        };
                        if !hooks_enabled || !hook.enabled {
                            continue;
                        }
                        let payload = HookPayload::from_context(hook, &ctx);
                        let hook_clone = hook.clone();
                        let log_path = hooks_log_path.clone();
                        let err_store = Arc::clone(&error_store);
                        let sem = semaphore.clone();
                        let gate_rx = active_rx.clone();
                        let peer_clone = Arc::clone(&peer);
                        let ui_bridge_clone = ui_command_bridge
                            .read()
                            .ok()
                            .and_then(|guard| guard.clone());
                        if let Some(scope) = scope {
                            let (scope, roster) = match scope {
                                Ok(prepared) => prepared,
                                Err(err) => {
                                    let entry = HookLogEntry {
                                        timestamp_ms: now_epoch_ms(),
                                        hook_id: hook.id.clone(),
                                        event: ctx.event,
                                        group: ctx
                                            .group_slug
                                            .clone()
                                            .unwrap_or_else(|| ctx.group_id.to_string()),
                                        path: ctx.effective_logical_path(),
                                        status: "search_error".to_owned(),
                                        exit_code: None,
                                        duration_ms: 0,
                                        error: Some(truncate_utf8(
                                            &err.to_string(),
                                            MAX_ERROR_SNIPPET_BYTES,
                                        )),
                                    };
                                    if let Err(log_err) = append_hook_log(&log_path, &entry) {
                                        eprintln!(
                                            "Failed to write hook log {}: {log_err:#}",
                                            log_path.display()
                                        );
                                    }
                                    record_hook_error_outcome(&err_store, &entry);
                                    continue;
                                }
                            };
                            let engine_override_clone = engine_override.clone();
                            tokio::spawn(async move {
                                if !gate_rx.borrow().is_hook_effectively_enabled(&hook_clone.id) {
                                    return;
                                }
                                let Ok(_permit) = sem.acquire_owned().await else {
                                    return;
                                };
                                if !gate_rx.borrow().is_hook_effectively_enabled(&hook_clone.id) {
                                    return;
                                }
                                let started = Instant::now();
                                let search_result = match engine_override_clone {
                                    Some(ref engine_path) => {
                                        evaluate_search_query_with_engine(
                                            engine_path,
                                            &hook_clone,
                                            &ctx,
                                            &roster,
                                            scope,
                                        )
                                        .await
                                    }
                                    None => {
                                        evaluate_search_query(
                                            &hook_clone,
                                            &ctx,
                                            &roster,
                                            scope,
                                        )
                                        .await
                                    }
                                };
                                match search_result {
                                    Ok(true) => {
                                        if !gate_rx
                                            .borrow()
                                            .is_hook_effectively_enabled(&hook_clone.id)
                                        {
                                            return;
                                        }
                                        let result = execute_hook(
                                            hook_clone,
                                            payload,
                                            Some(log_path),
                                            Some(peer_clone),
                                            ui_bridge_clone,
                                        )
                                        .await;
                                        record_hook_error_outcome(&err_store, &result.entry);
                                    }
                                    Ok(false) => {}
                                    Err(err) => {
                                        let entry = HookLogEntry {
                                            timestamp_ms: now_epoch_ms(),
                                            hook_id: hook_clone.id.clone(),
                                            event: ctx.event,
                                            group: ctx
                                                .group_slug
                                                .clone()
                                                .unwrap_or_else(|| ctx.group_id.to_string()),
                                            path: ctx.effective_logical_path(),
                                            status: "search_error".to_owned(),
                                            exit_code: None,
                                            duration_ms: started.elapsed().as_millis() as u64,
                                            error: Some(truncate_utf8(
                                                &err.to_string(),
                                                MAX_ERROR_SNIPPET_BYTES,
                                            )),
                                        };
                                        if let Err(log_err) = append_hook_log(&log_path, &entry) {
                                            eprintln!(
                                                "Failed to write hook log {}: {log_err:#}",
                                                log_path.display()
                                            );
                                        }
                                        record_hook_error_outcome(&err_store, &entry);
                                    }
                                }
                            });
                        } else {
                            tokio::spawn(async move {
                                if !gate_rx.borrow().is_hook_effectively_enabled(&hook_clone.id) {
                                    return;
                                }
                                let Ok(_permit) = sem.acquire_owned().await else {
                                    return;
                                };
                                if !gate_rx.borrow().is_hook_effectively_enabled(&hook_clone.id) {
                                    return;
                                }
                                let result = execute_hook(
                                    hook_clone,
                                    payload,
                                    Some(log_path),
                                    Some(peer_clone),
                                    ui_bridge_clone,
                                )
                                .await;
                                record_hook_error_outcome(&err_store, &result.entry);
                            });
                        }
                    }
                }
            }
        }
    })
}
