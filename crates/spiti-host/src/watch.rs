use std::{
    collections::{BTreeMap, BTreeSet, HashMap, HashSet},
    sync::Arc,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use anyhow::{Result, bail};
use iroh::EndpointId;
use loro::{LoroDoc, VersionVector};
use notes_peer::{
    LocalNotes,
    checkpoint::{CheckpointStore, FileCatalog, RoomChangeLog, RoomDelta},
    history::{
        extract_note_changes_with_limit, latest_commit_attribution, parse_agent_session_message,
    },
    logical_path::LogicalPath,
    plugins::note_data::{parse_plugin_data_room, plugin_data_room},
    workspace::{CATALOG_ROOM, SETTINGS_ROOM, parse_note_room_uuid},
};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use tokio::sync::watch;
use uuid::Uuid;

use crate::{
    daemon::RunningGroup,
    hooks::{has_non_agent_change_since, hook_frontmatter, load_plugin_room_doc},
    plugin_prop_delta::{
        diff_indexed_plugin_props, read_all_indexed_plugin_props_by_uuid,
        read_indexed_plugin_props_for_note, resolve_current_plugin_version,
    },
    write_tx::sha256_hex,
};

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WatchEventKind {
    Created,
    Updated,
    Deleted,
}

impl WatchEventKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Created => "created",
            Self::Updated => "updated",
            Self::Deleted => "deleted",
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct WatchEvent {
    pub group_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub group_name: Option<String>,
    pub watch_path: String,
    pub path: String,
    pub event: WatchEventKind,
    pub timestamp_ms: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub content_sha256: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub author_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub author_name: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub agent_session_id: Option<String>,
    pub is_local_device: bool,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(tag = "status", rename_all = "snake_case")]
pub enum WatchOutcome {
    Changed(WatchEvent),
    TimedOut {
        group_id: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        group_name: Option<String>,
        watch_path: String,
    },
}

#[derive(Clone, Debug)]
struct WatchedNoteState {
    logical_path: LogicalPath,
    content_sha256: String,
    resolved_properties: BTreeMap<String, Value>,
    plugin_properties: BTreeMap<String, String>,
    last_version: VersionVector,
    last_plugin_version: Option<VersionVector>,
}

struct WatcherState {
    peer: Arc<LocalNotes>,
    group_id: String,
    group_name: Option<String>,
    local_endpoint: EndpointId,
    watch_path: LogicalPath,
    ignore_agent_edits: bool,
    known_catalog: HashMap<Uuid, LogicalPath>,
    known_visible: HashSet<Uuid>,
    known_notes: HashMap<Uuid, WatchedNoteState>,
    catalog_version: VersionVector,
}

impl WatcherState {
    fn snapshot_initial(
        store: &mut CheckpointStore,
        peer: Arc<LocalNotes>,
        group_id: String,
        group_name: Option<String>,
        local_endpoint: EndpointId,
        watch_path: LogicalPath,
        ignore_agent_edits: bool,
    ) -> Result<(Self, Arc<RoomChangeLog>, watch::Receiver<u64>, u64)> {
        let change_log = store.change_log();
        let change_rx = change_log.subscribe();
        let cursor = change_log.current_seq();

        let files = store.file_catalog()?;
        let visible = visible_documents(&files, &watch_path);
        let catalog = WatchCatalog::load(store, &files, None)?;
        let projection = peer.property_read_context_preloaded(store, false)?;
        let mut all_plugin_props = read_all_indexed_plugin_props_by_uuid(store)?;
        let mut known_notes = HashMap::new();
        for (uuid, logical_path) in &catalog.logical_paths {
            if !visible.contains(uuid) || !logical_path.is_at_or_below(&watch_path) {
                continue;
            }
            let room = format!("note/{uuid}");
            if !store.contains(&room)? {
                continue;
            }
            let doc = store.load(&room)?.document;
            let text = doc.get_text("content").to_string();
            let (properties, _) =
                peer.project_note_properties(store, &projection, &room, &text, &doc)?;
            let resolved_properties = hook_frontmatter(&properties.values);
            let plugin_properties = all_plugin_props.remove(uuid).unwrap_or_default();
            let plugin_room = plugin_data_room(*uuid);
            let last_plugin_version = resolve_current_plugin_version(store, &plugin_room)
                .ok()
                .flatten();
            known_notes.insert(
                *uuid,
                WatchedNoteState {
                    logical_path: logical_path.clone(),
                    content_sha256: sha256_hex(&text),
                    resolved_properties,
                    plugin_properties,
                    last_version: doc.oplog_vv(),
                    last_plugin_version,
                },
            );
        }

        let state = Self {
            peer,
            group_id,
            group_name,
            local_endpoint,
            watch_path,
            ignore_agent_edits,
            known_catalog: catalog.logical_paths,
            known_visible: visible,
            known_notes,
            catalog_version: catalog.version,
        };
        Ok((state, change_log, change_rx, cursor))
    }

    fn process_delta(
        &mut self,
        store: &mut CheckpointStore,
        change_log: &RoomChangeLog,
        prev_cursor: u64,
        delta: RoomDelta,
    ) -> Result<Option<WatchEvent>> {
        let (
            catalog_changed,
            settings_changed,
            catalog_remote,
            is_full_sync,
            mut changed_notes,
            hidden_plugin_notes,
        ) = match delta {
            RoomDelta::Rooms { rooms, .. } => {
                let mut catalog_changed = false;
                let mut settings_changed = false;
                let mut catalog_remote = false;
                let mut changed_notes: HashMap<Uuid, bool> = HashMap::new();
                let mut hidden_plugin_notes: Vec<(Uuid, bool)> = Vec::new();
                for room in rooms {
                    if room == CATALOG_ROOM {
                        catalog_changed = true;
                        catalog_remote |=
                            change_log.has_remote_change_since(prev_cursor, CATALOG_ROOM);
                    } else if room == SETTINGS_ROOM {
                        settings_changed = true;
                        catalog_remote |=
                            change_log.has_remote_change_since(prev_cursor, SETTINGS_ROOM);
                    } else if let Some(uuid) = parse_note_room_uuid(&room) {
                        let saw_remote = change_log.has_remote_change_since(prev_cursor, &room);
                        changed_notes
                            .entry(uuid)
                            .and_modify(|r| *r |= saw_remote)
                            .or_insert(saw_remote);
                    } else if let Some(uuid) = parse_plugin_data_room(&room) {
                        if let Some(watched) = self.known_notes.get_mut(&uuid) {
                            if !diff_indexed_plugin_props(
                                store,
                                uuid,
                                &mut watched.plugin_properties,
                            )? {
                                watched.last_plugin_version =
                                    resolve_current_plugin_version(store, &room)?;
                                continue;
                            }
                        } else if !self.known_visible.contains(&uuid) {
                            let saw_remote = change_log.has_remote_change_since(prev_cursor, &room);
                            hidden_plugin_notes.push((uuid, saw_remote));
                            continue;
                        }
                        let saw_remote = change_log.has_remote_change_since(prev_cursor, &room);
                        changed_notes
                            .entry(uuid)
                            .and_modify(|r| *r |= saw_remote)
                            .or_insert(saw_remote);
                    }
                }
                (
                    catalog_changed,
                    settings_changed,
                    catalog_remote,
                    false,
                    changed_notes,
                    hidden_plugin_notes,
                )
            }
            RoomDelta::FullSync { .. } => (true, false, true, true, HashMap::new(), Vec::new()),
        };

        if !catalog_changed && !settings_changed && changed_notes.is_empty() {
            return Ok(None);
        }

        let files = store.file_catalog()?;
        let visible = visible_documents(&files, &self.watch_path);
        let previous_visibility = std::mem::replace(&mut self.known_visible, visible);
        for (uuid, saw_remote) in hidden_plugin_notes {
            if self.known_visible.contains(&uuid) {
                changed_notes
                    .entry(uuid)
                    .and_modify(|r| *r |= saw_remote)
                    .or_insert(saw_remote);
            }
        }
        let direct_room_ids: HashSet<Uuid> = changed_notes.keys().copied().collect();
        let mut candidate_notes: HashMap<Uuid, bool> = changed_notes;
        let mut moved_into_watch: HashSet<Uuid> = HashSet::new();
        let mut deleted_candidates: Vec<(Uuid, LogicalPath)> = Vec::new();
        let mut new_catalog_version = self.catalog_version.clone();
        let mut catalog_agent_session: Option<String> = None;

        if catalog_changed || settings_changed {
            let catalog = WatchCatalog::load(store, &files, Some(&self.catalog_version))?;
            let current_catalog = catalog.logical_paths;
            catalog_agent_session = catalog.agent_session;
            new_catalog_version = catalog.version;

            for (uuid, new_path) in &current_catalog {
                match self.known_catalog.get(uuid) {
                    None => {
                        if new_path.is_at_or_below(&self.watch_path) {
                            candidate_notes
                                .entry(*uuid)
                                .and_modify(|r| *r |= catalog_remote)
                                .or_insert(catalog_remote);
                        }
                    }
                    Some(old_path) if old_path != new_path => {
                        let old_matched = old_path.is_at_or_below(&self.watch_path);
                        let new_matched = new_path.is_at_or_below(&self.watch_path);
                        if new_matched {
                            if !old_matched {
                                moved_into_watch.insert(*uuid);
                            }
                            candidate_notes
                                .entry(*uuid)
                                .and_modify(|r| *r |= catalog_remote)
                                .or_insert(catalog_remote);
                        } else if old_matched {
                            deleted_candidates.push((*uuid, old_path.clone()));
                        }
                    }
                    Some(_) if is_full_sync || settings_changed => {
                        if new_path.is_at_or_below(&self.watch_path) {
                            candidate_notes
                                .entry(*uuid)
                                .and_modify(|r| *r |= catalog_remote)
                                .or_insert(catalog_remote);
                        }
                    }
                    Some(_) => {}
                }
            }
            for (uuid, old_path) in &self.known_catalog {
                if !current_catalog.contains_key(uuid) && old_path.is_at_or_below(&self.watch_path)
                {
                    deleted_candidates.push((*uuid, old_path.clone()));
                }
            }
            self.known_catalog = current_catalog;
        }
        self.catalog_version = new_catalog_version;

        // Deterministic order across changed notes in the same batch.
        let mut ordered_notes: Vec<(String, Uuid, bool)> = candidate_notes
            .into_iter()
            .filter_map(|(uuid, saw_remote)| {
                let logical = self.known_catalog.get(&uuid)?;
                if !self.known_visible.contains(&uuid) || !logical.is_at_or_below(&self.watch_path)
                {
                    return None;
                }
                Some((logical.as_str().to_owned(), uuid, saw_remote))
            })
            .collect();
        ordered_notes.sort_by(|a, b| a.0.cmp(&b.0).then_with(|| a.1.cmp(&b.1)));

        let projection = self.peer.property_read_context(store)?;

        for (_, uuid, saw_remote) in ordered_notes {
            let Some(logical_path) = self.known_catalog.get(&uuid).cloned() else {
                continue;
            };
            let room = format!("note/{uuid}");
            if !store.contains(&room)? {
                continue;
            }
            let doc = store.load(&room)?.document;
            let text = doc.get_text("content").to_string();
            let new_sha = sha256_hex(&text);
            let current_version = doc.oplog_vv();
            let (properties, _) =
                self.peer
                    .project_note_properties(store, &projection, &room, &text, &doc)?;
            let new_props = hook_frontmatter(&properties.values);
            let new_plugin_props = read_indexed_plugin_props_for_note(store, uuid)?;
            let plugin_room = plugin_data_room(uuid);
            let current_plugin_version = resolve_current_plugin_version(store, &plugin_room)?;

            let (
                kind,
                body_changed,
                path_changed,
                props_changed,
                note_advanced,
                plugin_advanced,
                prev_version,
                prev_plugin_version,
            ) = if let Some(prev) = self.known_notes.get(&uuid) {
                let body_changed = prev.content_sha256 != new_sha;
                let path_changed = prev.logical_path != logical_path;
                let props_changed = prev.resolved_properties != new_props;
                let note_advanced = prev.last_version != current_version;
                let plugin_advanced =
                    props_changed && prev.last_plugin_version != current_plugin_version;
                (
                    WatchEventKind::Updated,
                    body_changed,
                    path_changed,
                    props_changed,
                    note_advanced,
                    plugin_advanced,
                    Some(prev.last_version.clone()),
                    prev.last_plugin_version.clone(),
                )
            } else {
                (
                    WatchEventKind::Created,
                    true,
                    true,
                    true,
                    true,
                    false,
                    None,
                    None,
                )
            };

            if let Some(prev) = self.known_notes.get_mut(&uuid)
                && !body_changed
                && !path_changed
                && !props_changed
            {
                prev.last_version = current_version;
                prev.last_plugin_version = current_plugin_version;
                prev.plugin_properties = new_plugin_props;
                continue;
            }

            let current_plugin_doc = if plugin_advanced {
                load_plugin_room_doc(store, uuid)?
            } else {
                None
            };

            let catalog_only_move_in = kind == WatchEventKind::Created
                && !is_full_sync
                && moved_into_watch.contains(&uuid)
                && !direct_room_ids.contains(&uuid);

            let (
                timestamp_ms,
                author_id,
                author_name,
                agent_session_id,
                is_local_device,
                is_agent_author,
            ) = if !note_advanced && plugin_advanced {
                if let Some(plugin_doc) = current_plugin_doc.as_ref() {
                    let (ts, aid, aname, mut sid, is_local) = if let Some(attr) =
                        latest_commit_attribution(
                            plugin_doc,
                            store.author(),
                            self.local_endpoint,
                            projection.people(),
                        ) {
                        (
                            if attr.timestamp_ms > 0 {
                                attr.timestamp_ms
                            } else {
                                now_epoch_ms()
                            },
                            attr.author_id,
                            attr.author_name,
                            attr.agent_session_id,
                            !saw_remote && attr.is_local_device,
                        )
                    } else {
                        (now_epoch_ms(), None, None, None, !saw_remote)
                    };
                    let mut is_agent_author = projection
                        .people()
                        .zip(aid.as_deref())
                        .is_some_and(|(roster, id)| roster.is_agent_npub(id));
                    if (sid.is_some() || is_agent_author)
                        && has_non_agent_change_since(
                            plugin_doc,
                            prev_plugin_version.as_ref(),
                            projection.people(),
                        )
                    {
                        sid = None;
                        is_agent_author = false;
                    }
                    (ts, aid, aname, sid, is_local, is_agent_author)
                } else {
                    (now_epoch_ms(), None, None, None, !saw_remote, false)
                }
            } else if (!note_advanced && (path_changed || props_changed)) || catalog_only_move_in {
                (
                    now_epoch_ms(),
                    None,
                    None,
                    if path_changed || catalog_only_move_in {
                        catalog_agent_session.clone()
                    } else {
                        None
                    },
                    !catalog_remote,
                    false,
                )
            } else {
                let latest = extract_note_changes_with_limit(
                    &doc,
                    store.author(),
                    self.local_endpoint,
                    projection.people(),
                    1,
                )
                .ok()
                .and_then(|mut list| list.pop());

                let (ts, aid, aname, mut sid, is_local) = if let Some(change) = latest {
                    (
                        if change.timestamp_ms > 0 {
                            change.timestamp_ms
                        } else {
                            now_epoch_ms()
                        },
                        change.author_id,
                        change.author_name,
                        change.agent_session_id,
                        !saw_remote && change.is_local_device,
                    )
                } else {
                    (now_epoch_ms(), None, None, None, !saw_remote)
                };

                // If any commit in either changed room since our last seen version came from
                // a human, do not let a trailing agent edit suppress the human edit.
                let mut is_agent_author = projection
                    .people()
                    .zip(aid.as_deref())
                    .is_some_and(|(roster, id)| roster.is_agent_npub(id));
                let human_in_note =
                    has_non_agent_change_since(&doc, prev_version.as_ref(), projection.people());
                let human_in_plugin = plugin_advanced
                    && current_plugin_doc.as_ref().is_some_and(|pd| {
                        has_non_agent_change_since(
                            pd,
                            prev_plugin_version.as_ref(),
                            projection.people(),
                        )
                    });
                if (sid.is_some() || is_agent_author) && (human_in_note || human_in_plugin) {
                    sid = None;
                    is_agent_author = false;
                }
                (ts, aid, aname, sid, is_local, is_agent_author)
            };

            self.known_notes.insert(
                uuid,
                WatchedNoteState {
                    logical_path: logical_path.clone(),
                    content_sha256: new_sha.clone(),
                    resolved_properties: new_props,
                    plugin_properties: new_plugin_props,
                    last_version: current_version,
                    last_plugin_version: current_plugin_version,
                },
            );

            if self.ignore_agent_edits && (agent_session_id.is_some() || is_agent_author) {
                continue;
            }

            return Ok(Some(WatchEvent {
                group_id: self.group_id.clone(),
                group_name: self.group_name.clone(),
                watch_path: self.watch_path.as_str().to_owned(),
                path: logical_path.as_str().to_owned(),
                event: kind,
                timestamp_ms,
                content_sha256: Some(new_sha),
                author_id,
                author_name,
                agent_session_id,
                is_local_device,
            }));
        }

        // Check deletions / moves out of the watched subtree.
        deleted_candidates.sort_by(|a, b| a.1.as_str().cmp(b.1.as_str()));
        for (uuid, old_path) in deleted_candidates {
            self.known_notes.remove(&uuid);
            if !previous_visibility.contains(&uuid) {
                continue;
            }
            if self.ignore_agent_edits && catalog_agent_session.is_some() {
                continue;
            }
            return Ok(Some(WatchEvent {
                group_id: self.group_id.clone(),
                group_name: self.group_name.clone(),
                watch_path: self.watch_path.as_str().to_owned(),
                path: old_path.as_str().to_owned(),
                event: WatchEventKind::Deleted,
                timestamp_ms: now_epoch_ms(),
                content_sha256: None,
                author_id: None,
                author_name: None,
                agent_session_id: catalog_agent_session.clone(),
                is_local_device: !catalog_remote,
            }));
        }

        Ok(None)
    }
}

/// Blocks until `raw_path` or any descendant changes in `entry`, or until `timeout` elapses,
/// `cancel_rx` fires (client disconnected), or the group stops.
pub async fn watch_path(
    entry: &RunningGroup,
    group_name: Option<String>,
    raw_path: &str,
    ignore_agent_edits: bool,
    timeout: Option<Duration>,
    mut cancel_rx: watch::Receiver<bool>,
) -> Result<WatchOutcome> {
    let watch_path = LogicalPath::parse(raw_path)?;
    let local_endpoint: EndpointId = entry
        .peer
        .endpoint_id()
        .parse()
        .map_err(|err| anyhow::anyhow!("invalid local endpoint id: {err}"))?;
    let group_id = entry.group_id.to_string();

    let (mut state, change_log, mut change_rx, mut cursor) = {
        let workspace = entry.workspace.clone();
        let peer = Arc::clone(&entry.peer);
        let group_id = group_id.clone();
        let group_name = group_name.clone();
        let watch_path = watch_path.clone();
        tokio::task::spawn_blocking(move || {
            workspace.with_checkpoint(|store, _| {
                WatcherState::snapshot_initial(
                    store,
                    peer,
                    group_id,
                    group_name,
                    local_endpoint,
                    watch_path,
                    ignore_agent_edits,
                )
            })
        })
        .await??
    };

    let mut stop_rx = entry.subscribe_stop();
    let deadline = timeout.map(|dur| tokio::time::Instant::now() + dur);

    loop {
        if *cancel_rx.borrow() {
            bail!("watch cancelled by client");
        }
        if *stop_rx.borrow() {
            bail!("group stopped while watching");
        }

        // Drain any changes recorded since `cursor` before waiting.
        let latest_seq = change_log.current_seq();
        if latest_seq != cursor {
            let prev_cursor = cursor;
            let delta = change_log.since(prev_cursor, None);
            cursor = match &delta {
                RoomDelta::Rooms { next_seq, .. } | RoomDelta::FullSync { next_seq } => *next_seq,
            };
            let workspace = entry.workspace.clone();
            let cl = change_log.clone();
            let (next_state, maybe_event) = tokio::task::spawn_blocking(move || {
                let event = workspace.with_checkpoint(|store, _| {
                    state.process_delta(store, &cl, prev_cursor, delta)
                })?;
                Ok::<_, anyhow::Error>((state, event))
            })
            .await??;
            state = next_state;
            if let Some(event) = maybe_event {
                return Ok(WatchOutcome::Changed(event));
            }
            continue;
        }

        tokio::select! {
            res = change_rx.changed() => {
                if res.is_err() {
                    bail!("change feed closed while watching");
                }
            }
            _ = stop_rx.changed() => {
                if *stop_rx.borrow() {
                    bail!("group stopped while watching");
                }
            }
            res = cancel_rx.changed() => {
                if res.is_err() || *cancel_rx.borrow() {
                    bail!("watch cancelled by client");
                }
            }
            _ = async {
                if let Some(dl) = deadline {
                    tokio::time::sleep_until(dl).await;
                }
            }, if deadline.is_some() => {
                return Ok(WatchOutcome::TimedOut {
                    group_id,
                    group_name,
                    watch_path: watch_path.as_str().to_owned(),
                });
            }
        }
    }
}

#[derive(Default)]
struct WatchCatalog {
    logical_paths: HashMap<Uuid, LogicalPath>,
    version: VersionVector,
    agent_session: Option<String>,
}

impl WatchCatalog {
    fn load(
        store: &CheckpointStore,
        files: &FileCatalog,
        changes_since: Option<&VersionVector>,
    ) -> Result<Self> {
        if !store.contains(CATALOG_ROOM)? {
            return Ok(Self::default());
        }
        let document = store.load(CATALOG_ROOM)?.document;
        let logical_paths = files
            .winning_claims()
            .map(|entry| {
                (
                    entry.document,
                    files.resolver().logical_for_storage(&entry.path),
                )
            })
            .collect();
        Ok(Self {
            logical_paths,
            version: document.oplog_vv(),
            agent_session: changes_since
                .and_then(|version| agent_only_session_since(&document, version)),
        })
    }
}

fn visible_documents(files: &FileCatalog, watch_path: &LogicalPath) -> HashSet<Uuid> {
    files
        .discoverable_claims(Some(watch_path))
        .map(|entry| entry.document)
        .collect()
}

/// Returns `Some(session_id)` only if every commit since `prev_version` carries an
/// `agent-session:` attribution (so mixed human+agent bursts are never suppressed).
fn agent_only_session_since(doc: &LoroDoc, prev_version: &VersionVector) -> Option<String> {
    let tips: Vec<loro::ID> = doc.oplog_frontiers().iter().collect();
    if tips.is_empty() {
        return None;
    }
    let mut saw_human = false;
    let mut sessions: BTreeSet<String> = BTreeSet::new();
    let _ = doc.travel_change_ancestors(&tips, &mut |meta| {
        let end_counter = meta.id.counter.saturating_add(meta.len as i32);
        let prev_counter = prev_version.get(&meta.id.peer).copied().unwrap_or(0);
        if end_counter <= prev_counter {
            return std::ops::ControlFlow::Continue(());
        }
        let (agent_id, _) = parse_agent_session_message(Some(meta.message()));
        match agent_id {
            Some(id) => {
                sessions.insert(id);
            }
            None => {
                saw_human = true;
                return std::ops::ControlFlow::Break(());
            }
        }
        std::ops::ControlFlow::Continue(())
    });
    if saw_human {
        None
    } else {
        sessions.into_iter().next()
    }
}

fn now_epoch_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;
    use notes_peer::workspace::Catalog;

    fn test_peer(dir: &std::path::Path) -> Arc<LocalNotes> {
        Arc::new(LocalNotes::open(dir.join("peer.db").to_str().unwrap().to_owned()).unwrap())
    }

    fn test_endpoint_id() -> EndpointId {
        iroh::SecretKey::from_bytes(&[7u8; 32]).public()
    }

    fn create_note_in_store(
        store: &mut CheckpointStore,
        storage_path: &str,
        content: &str,
        commit_message: Option<&str>,
    ) -> Uuid {
        let id = Uuid::new_v4();
        let wp = notes_peer::workspace_path::WorkspacePath::parse(storage_path).unwrap();
        let catalog_doc = store.load(CATALOG_ROOM).unwrap();
        let catalog = Catalog::load(&catalog_doc.document).unwrap();
        catalog
            .insert_with_message(&catalog_doc.document, id, &wp, commit_message)
            .unwrap();
        let room = format!("note/{id}");
        let note_cp = store.load(&room).unwrap();
        note_cp
            .document
            .get_text("content")
            .update(content, Default::default())
            .unwrap();
        if let Some(msg) = commit_message {
            note_cp.document.set_next_commit_message(msg);
        }
        note_cp.document.commit();
        store
            .save_with_projections(&[(CATALOG_ROOM, &catalog_doc), (&room, &note_cp)], &[])
            .unwrap();
        id
    }

    fn catalog_only_rename(
        store: &mut CheckpointStore,
        id: Uuid,
        new_storage_path: &str,
        commit_message: Option<&str>,
    ) {
        let catalog_doc = store.load(CATALOG_ROOM).unwrap();
        catalog_doc
            .document
            .get_map("paths")
            .insert(&id.to_string(), new_storage_path)
            .unwrap();
        if let Some(msg) = commit_message {
            catalog_doc.document.set_next_commit_message(msg);
        }
        catalog_doc.document.commit();
        store.save(CATALOG_ROOM, &catalog_doc).unwrap();
    }

    #[test]
    fn watch_only_reports_an_archived_document_when_its_exact_path_was_requested() {
        let tmp = tempfile::TempDir::new().unwrap();
        let mut store = CheckpointStore::open(&tmp.path().join("state.db")).unwrap();
        create_note_in_store(
            &mut store,
            "project.md",
            "---\narchived: true\n---\n# Archived project\n",
            None,
        );
        let child = create_note_in_store(&mut store, "project/child.md", "# Child\n", None);
        let (mut broad, change_log, _rx, cursor) = WatcherState::snapshot_initial(
            &mut store,
            test_peer(tmp.path()),
            "g1".into(),
            None,
            test_endpoint_id(),
            LogicalPath::parse("/project").unwrap(),
            false,
        )
        .unwrap();
        let (mut exact, _, _rx, _) = WatcherState::snapshot_initial(
            &mut store,
            test_peer(tmp.path()),
            "g1".into(),
            None,
            test_endpoint_id(),
            LogicalPath::parse("/project/child").unwrap(),
            false,
        )
        .unwrap();

        let room = format!("note/{child}");
        let checkpoint = store.load(&room).unwrap();
        checkpoint
            .document
            .get_text("content")
            .update("# Updated archived child\n", Default::default())
            .unwrap();
        checkpoint.document.commit();
        store.save(&room, &checkpoint).unwrap();

        let delta = change_log.since(cursor, None);
        assert!(
            broad
                .process_delta(&mut store, &change_log, cursor, delta)
                .unwrap()
                .is_none()
        );
        let event = exact
            .process_delta(
                &mut store,
                &change_log,
                cursor,
                change_log.since(cursor, None),
            )
            .unwrap()
            .expect("exact archived note watch should report the update");
        assert_eq!(event.event, WatchEventKind::Updated);
        assert_eq!(event.path, "/project/child");
    }

    #[test]
    fn full_sync_detects_in_place_edit_on_existing_watched_note() {
        let tmp = tempfile::TempDir::new().unwrap();
        let mut store = CheckpointStore::open(&tmp.path().join("state.db")).unwrap();
        let watched_id = create_note_in_store(&mut store, "projects/plan.md", "# Plan\n", None);
        let noise_id = create_note_in_store(&mut store, "other/noise.md", "# Noise\n", None);

        let (mut state, change_log, _rx, prev_cursor) = WatcherState::snapshot_initial(
            &mut store,
            test_peer(tmp.path()),
            "g1".into(),
            None,
            test_endpoint_id(),
            LogicalPath::parse("/projects/plan").unwrap(),
            true,
        )
        .unwrap();

        // In-place human edit on the watched note.
        let watched_room = format!("note/{watched_id}");
        let watched_cp = store.load(&watched_room).unwrap();
        watched_cp
            .document
            .get_text("content")
            .update("# Plan\n\nUpdated during burst\n", Default::default())
            .unwrap();
        watched_cp.document.commit();
        store.save(&watched_room, &watched_cp).unwrap();

        // Overflow RoomChangeLog (>256 saves) on an unrelated room so `since` returns FullSync.
        let noise_room = format!("note/{noise_id}");
        for i in 0..270 {
            let noise_cp = store.load(&noise_room).unwrap();
            noise_cp
                .document
                .get_text("content")
                .update(&format!("# Noise {i}\n"), Default::default())
                .unwrap();
            noise_cp.document.commit();
            store.save(&noise_room, &noise_cp).unwrap();
        }

        let delta = change_log.since(prev_cursor, None);
        assert!(
            matches!(delta, RoomDelta::FullSync { .. }),
            "expected FullSync after >256 changes, got {delta:?}"
        );

        let event = state
            .process_delta(&mut store, &change_log, prev_cursor, delta)
            .unwrap()
            .expect("FullSync must detect in-place edit on existing watched note");
        assert_eq!(event.event, WatchEventKind::Updated);
        assert_eq!(event.path, "/projects/plan");
        assert!(event.agent_session_id.is_none());
    }

    #[test]
    fn human_catalog_only_rename_of_agent_edited_note_wakes_ignore_agent_edits() {
        let tmp = tempfile::TempDir::new().unwrap();
        let mut store = CheckpointStore::open(&tmp.path().join("state.db")).unwrap();
        let id = create_note_in_store(
            &mut store,
            "projects/plan/draft.md",
            "# Draft\n",
            Some("agent-session: agent-writer-1"),
        );

        let (mut state, change_log, _rx, prev_cursor) = WatcherState::snapshot_initial(
            &mut store,
            test_peer(tmp.path()),
            "g1".into(),
            None,
            test_endpoint_id(),
            LogicalPath::parse("/projects/plan").unwrap(),
            true,
        )
        .unwrap();

        // Human renames the agent-edited note in catalog only (no note-doc commit).
        catalog_only_rename(&mut store, id, "projects/plan/final.md", None);

        let delta = change_log.since(prev_cursor, None);
        let event = state
            .process_delta(&mut store, &change_log, prev_cursor, delta)
            .unwrap()
            .expect("human catalog-only rename of agent-edited note must wake");
        assert_eq!(event.event, WatchEventKind::Updated);
        assert_eq!(event.path, "/projects/plan/final");
        assert!(event.agent_session_id.is_none());
    }

    #[test]
    fn plugin_property_change_emits_updated_noop_ignored_and_full_sync_detects_clear() {
        use notes_peer::plugins::note_data::LoroPluginNoteStore;
        use notes_peer::spiti_plugin_api::PluginNoteStore;
        use std::sync::Mutex;

        let tmp = tempfile::TempDir::new().unwrap();
        let db_path = tmp.path().join("state.db");
        let store = Mutex::new(CheckpointStore::open(&db_path).unwrap());
        let (id, noise_id, expected_sha) = {
            let mut guard = store.lock().unwrap();
            let body = "# Trigger\n\nBody text\n";
            let id = create_note_in_store(&mut guard, "projects/plan/trigger.md", body, None);
            let noise_id = create_note_in_store(&mut guard, "other/noise.md", "# Noise\n", None);
            (id, noise_id, sha256_hex(body))
        };

        let (mut state, change_log, _rx, mut cursor) = {
            let mut guard = store.lock().unwrap();
            WatcherState::snapshot_initial(
                &mut guard,
                test_peer(tmp.path()),
                "g1".into(),
                None,
                test_endpoint_id(),
                LogicalPath::parse("/projects/plan").unwrap(),
                true,
            )
            .unwrap()
        };

        // 1. Human sets plugin-owned property (`mosaico = true`) with body unchanged.
        let plugin_store = LoroPluginNoteStore::new(&store, id, "/projects/plan/trigger".into());
        plugin_store
            .upsert_entry("mosaico", "enabled", "true")
            .unwrap();

        let delta = change_log.since(cursor, None);
        let next_cursor = match &delta {
            RoomDelta::Rooms { next_seq, .. } | RoomDelta::FullSync { next_seq } => *next_seq,
        };
        let event = {
            let mut guard = store.lock().unwrap();
            state
                .process_delta(&mut guard, &change_log, cursor, delta)
                .unwrap()
                .expect("plugin-owned property change must emit Updated")
        };
        cursor = next_cursor;
        assert_eq!(event.event, WatchEventKind::Updated);
        assert_eq!(event.path, "/projects/plan/trigger");
        assert_eq!(event.content_sha256.as_deref(), Some(expected_sha.as_str()));
        assert!(event.agent_session_id.is_none());

        // 2. Internal sidecar write that does not change resolved properties must no-op.
        plugin_store
            .upsert_entry("pad", "thread-1", r#"{"status":"open"}"#)
            .unwrap();
        let delta = change_log.since(cursor, None);
        let next_cursor = match &delta {
            RoomDelta::Rooms { next_seq, .. } | RoomDelta::FullSync { next_seq } => *next_seq,
        };
        let noop_event = {
            let mut guard = store.lock().unwrap();
            state
                .process_delta(&mut guard, &change_log, cursor, delta)
                .unwrap()
        };
        cursor = next_cursor;
        assert!(
            noop_event.is_none(),
            "internal sidecar write leaving resolved properties equal must not emit watch event"
        );

        // 3. Agent sets `mosaico-agent` with agent attribution; ignore_agent_edits suppresses it.
        let agent_plugin_store =
            LoroPluginNoteStore::new(&store, id, "/projects/plan/trigger".into())
                .with_commit_message(Some(notes_peer::history::format_agent_session_message(
                    "mosaico-hook",
                    None,
                )));
        agent_plugin_store
            .upsert_entry("mosaico", "agent", r#""lumen-815-agy""#)
            .unwrap();
        let delta = change_log.since(cursor, None);
        let next_cursor = match &delta {
            RoomDelta::Rooms { next_seq, .. } | RoomDelta::FullSync { next_seq } => *next_seq,
        };
        let agent_event = {
            let mut guard = store.lock().unwrap();
            state
                .process_delta(&mut guard, &change_log, cursor, delta)
                .unwrap()
        };
        cursor = next_cursor;
        assert!(
            agent_event.is_none(),
            "agent-attributed plugin property write must be ignored when ignore_agent_edits=true"
        );

        // 4. Clear the plugin-owned property and force FullSync to be the first path that sees it.
        plugin_store.delete_entry("mosaico", "enabled").unwrap();
        {
            let mut guard = store.lock().unwrap();
            let noise_room = format!("note/{noise_id}");
            for i in 0..270 {
                let noise_cp = guard.load(&noise_room).unwrap();
                noise_cp
                    .document
                    .get_text("content")
                    .update(&format!("# Noise {i}\n"), Default::default())
                    .unwrap();
                noise_cp.document.commit();
                guard.save(&noise_room, &noise_cp).unwrap();
            }
        }
        let delta = change_log.since(cursor, None);
        assert!(
            matches!(delta, RoomDelta::FullSync { .. }),
            "expected FullSync after >256 changes, got {delta:?}"
        );
        let clear_event = {
            let mut guard = store.lock().unwrap();
            state
                .process_delta(&mut guard, &change_log, cursor, delta)
                .unwrap()
                .expect("FullSync must detect cleared plugin-owned property")
        };
        assert_eq!(clear_event.event, WatchEventKind::Updated);
        assert_eq!(clear_event.path, "/projects/plan/trigger");
        assert!(clear_event.agent_session_id.is_none());
    }

    #[test]
    fn mixed_room_human_property_and_trailing_agent_body_edit_not_suppressed() {
        use notes_peer::plugins::note_data::LoroPluginNoteStore;
        use notes_peer::spiti_plugin_api::PluginNoteStore;
        use std::sync::Mutex;

        let tmp = tempfile::TempDir::new().unwrap();
        let db_path = tmp.path().join("state.db");
        let store = Mutex::new(CheckpointStore::open(&db_path).unwrap());
        let id = {
            let mut guard = store.lock().unwrap();
            create_note_in_store(&mut guard, "projects/plan/mixed.md", "# Mixed\n", None)
        };

        let (mut state, change_log, _rx, cursor) = {
            let mut guard = store.lock().unwrap();
            WatcherState::snapshot_initial(
                &mut guard,
                test_peer(tmp.path()),
                "g1".into(),
                None,
                test_endpoint_id(),
                LogicalPath::parse("/projects/plan").unwrap(),
                true,
            )
            .unwrap()
        };

        // Human changes a plugin-owned property, then an agent edits the body in the same batch.
        let plugin_store = LoroPluginNoteStore::new(&store, id, "/projects/plan/mixed".into());
        plugin_store
            .upsert_entry("mosaico", "enabled", "true")
            .unwrap();
        {
            let mut guard = store.lock().unwrap();
            let note_room = format!("note/{id}");
            let cp = guard.load(&note_room).unwrap();
            cp.document
                .get_text("content")
                .update("# Mixed\n\nAgent line\n", Default::default())
                .unwrap();
            cp.document
                .set_next_commit_message("agent-session: trailing-agent");
            cp.document.commit();
            guard.save(&note_room, &cp).unwrap();
        }

        let delta = change_log.since(cursor, None);
        let event = {
            let mut guard = store.lock().unwrap();
            state
                .process_delta(&mut guard, &change_log, cursor, delta)
                .unwrap()
                .expect("human property edit must not be suppressed by trailing agent body edit")
        };
        assert_eq!(event.event, WatchEventKind::Updated);
        assert!(event.agent_session_id.is_none());
    }

    #[test]
    fn agent_catalog_only_rename_of_human_edited_note_is_ignored() {
        let tmp = tempfile::TempDir::new().unwrap();
        let mut store = CheckpointStore::open(&tmp.path().join("state.db")).unwrap();
        let id = create_note_in_store(&mut store, "projects/plan/draft.md", "# Draft\n", None);

        let (mut state, change_log, _rx, prev_cursor) = WatcherState::snapshot_initial(
            &mut store,
            test_peer(tmp.path()),
            "g1".into(),
            None,
            test_endpoint_id(),
            LogicalPath::parse("/projects/plan").unwrap(),
            true,
        )
        .unwrap();

        // Agent renames the human-edited note in catalog only (no note-doc commit).
        catalog_only_rename(
            &mut store,
            id,
            "projects/plan/renamed.md",
            Some("agent-session: agent-renamer-1"),
        );

        let delta = change_log.since(prev_cursor, None);
        let event = state
            .process_delta(&mut store, &change_log, prev_cursor, delta)
            .unwrap();
        assert!(
            event.is_none(),
            "agent catalog-only rename must be ignored by default, got {event:?}"
        );
    }

    #[test]
    fn catalog_only_move_into_watch_uses_catalog_attribution() {
        let tmp = tempfile::TempDir::new().unwrap();
        let mut store = CheckpointStore::open(&tmp.path().join("state.db")).unwrap();
        let agent_note_id = create_note_in_store(
            &mut store,
            "outside/agent-note.md",
            "# Agent Note\n",
            Some("agent-session: agent-writer-2"),
        );
        let human_note_id =
            create_note_in_store(&mut store, "outside/human-note.md", "# Human Note\n", None);

        let (mut state, change_log, _rx, mut cursor) = WatcherState::snapshot_initial(
            &mut store,
            test_peer(tmp.path()),
            "g1".into(),
            None,
            test_endpoint_id(),
            LogicalPath::parse("/projects/plan").unwrap(),
            true,
        )
        .unwrap();

        // Agent moves human-edited note into watched subtree without touching note doc -> ignored.
        catalog_only_rename(
            &mut store,
            human_note_id,
            "projects/plan/agent-moved.md",
            Some("agent-session: agent-mover-2"),
        );
        let delta = change_log.since(cursor, None);
        let next_cursor = match &delta {
            RoomDelta::Rooms { next_seq, .. } | RoomDelta::FullSync { next_seq } => *next_seq,
        };
        let event = state
            .process_delta(&mut store, &change_log, cursor, delta)
            .unwrap();
        assert!(
            event.is_none(),
            "agent catalog-only move into watch must be ignored, got {event:?}"
        );
        cursor = next_cursor;

        // Human moves agent-edited note into watched subtree without touching note doc -> wakes.
        catalog_only_rename(
            &mut store,
            agent_note_id,
            "projects/plan/human-moved.md",
            None,
        );
        let delta = change_log.since(cursor, None);
        let event = state
            .process_delta(&mut store, &change_log, cursor, delta)
            .unwrap()
            .expect("human catalog-only move into watch must wake");
        assert_eq!(event.event, WatchEventKind::Created);
        assert_eq!(event.path, "/projects/plan/human-moved");
        assert!(event.agent_session_id.is_none());
    }

    #[test]
    fn out_of_subtree_and_non_property_plugin_writes_skip_catalog_and_preserve_ignore_agent_edits()
    {
        use notes_peer::plugins::note_data::LoroPluginNoteStore;
        use notes_peer::spiti_plugin_api::PluginNoteStore;
        use std::sync::Mutex;

        let tmp = tempfile::TempDir::new().unwrap();
        let db_path = tmp.path().join("state.db");
        let store = Mutex::new(CheckpointStore::open(&db_path).unwrap());
        let (watched_id, outside_id) = {
            let mut guard = store.lock().unwrap();
            let watched =
                create_note_in_store(&mut guard, "projects/plan/note.md", "# Note\n", None);
            let outside = create_note_in_store(&mut guard, "other/outside.md", "# Outside\n", None);
            (watched, outside)
        };

        let (mut state, change_log, _rx, mut cursor) = {
            let mut guard = store.lock().unwrap();
            WatcherState::snapshot_initial(
                &mut guard,
                test_peer(tmp.path()),
                "g1".into(),
                None,
                test_endpoint_id(),
                LogicalPath::parse("/projects/plan").unwrap(),
                true,
            )
            .unwrap()
        };

        // Sentinel: clearing `known_visible` lets us prove deterministically (without global
        // counters) that `process_delta` returns early before `store.file_catalog()?` and
        // `visible_documents(...)`.
        let saved_visible = std::mem::take(&mut state.known_visible);

        // 1. Out-of-subtree plugin property write is skipped without calling file_catalog().
        let outside_plugin = LoroPluginNoteStore::new(&store, outside_id, "/other/outside".into());
        outside_plugin
            .upsert_entry("mosaico", "enabled", "true")
            .unwrap();
        let delta = change_log.since(cursor, None);
        let next_cursor = match &delta {
            RoomDelta::Rooms { next_seq, .. } | RoomDelta::FullSync { next_seq } => *next_seq,
        };
        let out_event = {
            let mut guard = store.lock().unwrap();
            state
                .process_delta(&mut guard, &change_log, cursor, delta)
                .unwrap()
        };
        cursor = next_cursor;
        assert!(
            out_event.is_none(),
            "out-of-subtree plugin write must not wake watch"
        );
        assert!(
            state.known_visible.is_empty(),
            "out-of-subtree plugin write must return early before file_catalog()"
        );

        // 2. Human non-property `pad` write on watched note is skipped without calling file_catalog(),
        //    advances `last_plugin_version`, and leaves prose `last_version` untouched.
        let prev_prose_vv = state
            .known_notes
            .get(&watched_id)
            .unwrap()
            .last_version
            .clone();
        let prev_plugin_vv = state
            .known_notes
            .get(&watched_id)
            .unwrap()
            .last_plugin_version
            .clone();
        let watched_plugin =
            LoroPluginNoteStore::new(&store, watched_id, "/projects/plan/note".into());
        watched_plugin
            .upsert_entry("pad", "thread-1", r#"{"status":"open"}"#)
            .unwrap();
        let delta = change_log.since(cursor, None);
        let next_cursor = match &delta {
            RoomDelta::Rooms { next_seq, .. } | RoomDelta::FullSync { next_seq } => *next_seq,
        };
        let pad_event = {
            let mut guard = store.lock().unwrap();
            state
                .process_delta(&mut guard, &change_log, cursor, delta)
                .unwrap()
        };
        cursor = next_cursor;
        assert!(
            pad_event.is_none(),
            "non-property pad write must not wake watch"
        );
        assert!(
            state.known_visible.is_empty(),
            "non-property pad write must return early before file_catalog()"
        );
        assert_eq!(
            state.known_notes.get(&watched_id).unwrap().last_version,
            prev_prose_vv,
            "non-property plugin write must never mutate prose last_version"
        );
        assert_ne!(
            state
                .known_notes
                .get(&watched_id)
                .unwrap()
                .last_plugin_version,
            prev_plugin_vv,
            "non-property plugin write must advance last_plugin_version"
        );

        // Restore visibility before exercising property & prose paths that call file_catalog().
        state.known_visible = saved_visible;

        // 3. Agent-attributed plugin property write after human pad write is still ignored.
        let agent_plugin =
            LoroPluginNoteStore::new(&store, watched_id, "/projects/plan/note".into())
                .with_commit_message(Some(notes_peer::history::format_agent_session_message(
                    "mosaico-hook",
                    None,
                )));
        agent_plugin
            .upsert_entry("mosaico", "agent", r#""lumen-815-agy""#)
            .unwrap();
        let delta = change_log.since(cursor, None);
        let next_cursor = match &delta {
            RoomDelta::Rooms { next_seq, .. } | RoomDelta::FullSync { next_seq } => *next_seq,
        };
        let agent_event = {
            let mut guard = store.lock().unwrap();
            state
                .process_delta(&mut guard, &change_log, cursor, delta)
                .unwrap()
        };
        cursor = next_cursor;
        assert!(
            agent_event.is_none(),
            "agent-attributed plugin property write after human pad write must remain ignored"
        );

        // 4. Prose human edit followed by trailing agent edit in same batch still wakes watch
        //    (proving prose `last_version` was never corrupted by plugin-room skipping).
        {
            let mut guard = store.lock().unwrap();
            let note_room = format!("note/{watched_id}");
            let cp = guard.load(&note_room).unwrap();
            cp.document
                .get_text("content")
                .update("# Note\n\nHuman line\n", Default::default())
                .unwrap();
            cp.document.commit();
            cp.document
                .get_text("content")
                .update("# Note\n\nHuman line\nAgent line\n", Default::default())
                .unwrap();
            cp.document
                .set_next_commit_message("agent-session: trailing-agent");
            cp.document.commit();
            guard.save(&note_room, &cp).unwrap();
        }
        let delta = change_log.since(cursor, None);
        let prose_event = {
            let mut guard = store.lock().unwrap();
            state
                .process_delta(&mut guard, &change_log, cursor, delta)
                .unwrap()
                .expect("human prose edit followed by trailing agent edit must wake watch")
        };
        assert_eq!(prose_event.event, WatchEventKind::Updated);
        assert!(prose_event.agent_session_id.is_none());
    }

    #[test]
    fn plugin_property_update_wakes_watch_after_ancestor_folder_unarchive() {
        use notes_peer::plugins::note_data::LoroPluginNoteStore;
        use notes_peer::spiti_plugin_api::PluginNoteStore;
        use std::sync::Mutex;

        // Case A: ancestor unarchived in batch 1, plugin property written in batch 2.
        {
            let tmp = tempfile::TempDir::new().unwrap();
            let db_path = tmp.path().join("state.db");
            let store = Mutex::new(CheckpointStore::open(&db_path).unwrap());
            let (readme_id, task_id) = {
                let mut guard = store.lock().unwrap();
                let readme = create_note_in_store(
                    &mut guard,
                    "projects/plan/README.md",
                    "---\narchived: true\n---\n# Plan\n",
                    None,
                );
                let task =
                    create_note_in_store(&mut guard, "projects/plan/sub/task.md", "# Task\n", None);
                (readme, task)
            };

            let (mut state, change_log, _rx, mut cursor) = {
                let mut guard = store.lock().unwrap();
                WatcherState::snapshot_initial(
                    &mut guard,
                    test_peer(tmp.path()),
                    "g1".into(),
                    None,
                    test_endpoint_id(),
                    LogicalPath::parse("/projects/plan/sub").unwrap(),
                    true,
                )
                .unwrap()
            };
            assert!(!state.known_notes.contains_key(&task_id));
            assert!(!state.known_visible.contains(&task_id));

            // Unarchive ancestor README outside watched subtree.
            {
                let mut guard = store.lock().unwrap();
                let room = format!("note/{readme_id}");
                let cp = guard.load(&room).unwrap();
                cp.document
                    .get_text("content")
                    .update("---\narchived: false\n---\n# Plan\n", Default::default())
                    .unwrap();
                cp.document.commit();
                guard.save(&room, &cp).unwrap();
            }
            let delta = change_log.since(cursor, None);
            let next_cursor = match &delta {
                RoomDelta::Rooms { next_seq, .. } | RoomDelta::FullSync { next_seq } => *next_seq,
            };
            {
                let mut guard = store.lock().unwrap();
                assert!(
                    state
                        .process_delta(&mut guard, &change_log, cursor, delta)
                        .unwrap()
                        .is_none()
                );
            }
            cursor = next_cursor;
            assert!(
                state.known_visible.contains(&task_id),
                "unarchiving ancestor must expose descendant in known_visible"
            );
            assert!(!state.known_notes.contains_key(&task_id));

            // Now write a plugin property on the newly unarchived descendant.
            let plugin_store =
                LoroPluginNoteStore::new(&store, task_id, "/projects/plan/sub/task".into());
            plugin_store
                .upsert_entry("mosaico", "enabled", "true")
                .unwrap();
            let delta = change_log.since(cursor, None);
            let event = {
                let mut guard = store.lock().unwrap();
                state
                    .process_delta(&mut guard, &change_log, cursor, delta)
                    .unwrap()
                    .expect("plugin property update after ancestor unarchive must wake watch")
            };
            assert_eq!(event.path, "/projects/plan/sub/task");
            assert!(state.known_notes.contains_key(&task_id));
        }

        // Case B: ancestor unarchive and descendant plugin property arrive in the SAME delta batch.
        {
            let tmp = tempfile::TempDir::new().unwrap();
            let db_path = tmp.path().join("state.db");
            let store = Mutex::new(CheckpointStore::open(&db_path).unwrap());
            let (readme_id, task_id) = {
                let mut guard = store.lock().unwrap();
                let readme = create_note_in_store(
                    &mut guard,
                    "projects/plan/README.md",
                    "---\narchived: true\n---\n# Plan\n",
                    None,
                );
                let task =
                    create_note_in_store(&mut guard, "projects/plan/sub/task.md", "# Task\n", None);
                (readme, task)
            };

            let (mut state, change_log, _rx, cursor) = {
                let mut guard = store.lock().unwrap();
                WatcherState::snapshot_initial(
                    &mut guard,
                    test_peer(tmp.path()),
                    "g1".into(),
                    None,
                    test_endpoint_id(),
                    LogicalPath::parse("/projects/plan/sub").unwrap(),
                    true,
                )
                .unwrap()
            };

            {
                let mut guard = store.lock().unwrap();
                let room = format!("note/{readme_id}");
                let cp = guard.load(&room).unwrap();
                cp.document
                    .get_text("content")
                    .update("---\narchived: false\n---\n# Plan\n", Default::default())
                    .unwrap();
                cp.document.commit();
                guard.save(&room, &cp).unwrap();
            }
            let plugin_store =
                LoroPluginNoteStore::new(&store, task_id, "/projects/plan/sub/task".into());
            plugin_store
                .upsert_entry("mosaico", "enabled", "true")
                .unwrap();

            let delta = change_log.since(cursor, None);
            let event = {
                let mut guard = store.lock().unwrap();
                state
                    .process_delta(&mut guard, &change_log, cursor, delta)
                    .unwrap()
                    .expect("same-batch ancestor unarchive + plugin property must wake watch")
            };
            assert_eq!(event.path, "/projects/plan/sub/task");
        }
    }
}
