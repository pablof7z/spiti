use std::{
    collections::{BTreeSet, HashMap, HashSet},
    sync::Arc,
    time::{Duration, SystemTime, UNIX_EPOCH},
};

use anyhow::{Result, bail};
use iroh::EndpointId;
use loro::{LoroDoc, VersionVector};
use notes_peer::{
    checkpoint::{CheckpointStore, FileCatalog, RoomChangeLog, RoomDelta},
    group::{PEOPLE_ROOM, People},
    history::{extract_note_changes_with_limit, parse_agent_session_message},
    logical_path::LogicalPath,
    plugins::note_data::parse_plugin_data_room,
    workspace::CATALOG_ROOM,
};
use serde::{Deserialize, Serialize};
use tokio::sync::watch;
use uuid::Uuid;

use crate::{
    daemon::RunningGroup,
    hooks::{has_non_agent_change_since, parse_note_room_uuid},
    write_tx::sha256_hex,
};

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum WatchEventKind {
    Created,
    Updated,
    Deleted,
    PluginUpdated,
}

impl WatchEventKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Created => "created",
            Self::Updated => "updated",
            Self::Deleted => "deleted",
            Self::PluginUpdated => "plugin_updated",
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
    last_version: VersionVector,
}

struct WatcherState {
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
            known_notes.insert(
                *uuid,
                WatchedNoteState {
                    logical_path: logical_path.clone(),
                    content_sha256: sha256_hex(&text),
                    last_version: doc.oplog_vv(),
                },
            );
        }

        let state = Self {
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
        let (catalog_changed, catalog_remote, is_full_sync, note_rooms, plugin_rooms) = match delta
        {
            RoomDelta::Rooms { rooms, .. } => {
                let mut catalog_changed = false;
                let mut catalog_remote = false;
                let mut note_rooms: HashMap<Uuid, bool> = HashMap::new();
                let mut plugin_rooms: HashMap<Uuid, bool> = HashMap::new();
                for room in rooms {
                    if room == CATALOG_ROOM {
                        catalog_changed = true;
                        catalog_remote |=
                            change_log.has_remote_change_since(prev_cursor, CATALOG_ROOM);
                    } else if let Some(uuid) = parse_note_room_uuid(&room) {
                        let saw_remote = change_log.has_remote_change_since(prev_cursor, &room);
                        note_rooms
                            .entry(uuid)
                            .and_modify(|r| *r |= saw_remote)
                            .or_insert(saw_remote);
                    } else if let Some(uuid) = parse_plugin_data_room(&room) {
                        let saw_remote = change_log.has_remote_change_since(prev_cursor, &room);
                        plugin_rooms
                            .entry(uuid)
                            .and_modify(|r| *r |= saw_remote)
                            .or_insert(saw_remote);
                    }
                }
                (
                    catalog_changed,
                    catalog_remote,
                    false,
                    note_rooms,
                    plugin_rooms,
                )
            }
            RoomDelta::FullSync { .. } => (true, true, true, HashMap::new(), HashMap::new()),
        };

        if !catalog_changed && note_rooms.is_empty() && plugin_rooms.is_empty() {
            return Ok(None);
        }

        let files = store.file_catalog()?;
        let visible = visible_documents(&files, &self.watch_path);
        let previous_visibility = std::mem::replace(&mut self.known_visible, visible);
        let note_room_ids: HashSet<Uuid> = note_rooms.keys().copied().collect();
        let mut candidate_notes: HashMap<Uuid, bool> = note_rooms;
        let mut moved_into_watch: HashSet<Uuid> = HashSet::new();
        let mut deleted_candidates: Vec<(Uuid, LogicalPath)> = Vec::new();
        let mut new_catalog_version = self.catalog_version.clone();
        let mut catalog_agent_session: Option<String> = None;

        if catalog_changed {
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
                    Some(_) if is_full_sync => {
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

        let people = if store.contains(PEOPLE_ROOM)? {
            People::load(&store.load(PEOPLE_ROOM)?.document).ok()
        } else {
            None
        };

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

            let prev = self.known_notes.get(&uuid);
            if let Some(prev) = prev
                && prev.content_sha256 == new_sha
                && prev.logical_path == logical_path
                && prev.last_version == current_version
            {
                continue;
            }

            let kind = if prev.is_some() {
                WatchEventKind::Updated
            } else {
                WatchEventKind::Created
            };
            let prev_version = prev.map(|p| &p.last_version);

            let note_version_unchanged = prev.is_some_and(|p| p.last_version == current_version);
            let catalog_only_move_in = prev.is_none()
                && !is_full_sync
                && moved_into_watch.contains(&uuid)
                && !note_room_ids.contains(&uuid);
            let is_catalog_only = note_version_unchanged || catalog_only_move_in;

            let (timestamp_ms, author_id, author_name, agent_session_id, is_local_device) =
                if is_catalog_only {
                    (
                        now_epoch_ms(),
                        None,
                        None,
                        catalog_agent_session.clone(),
                        !catalog_remote,
                    )
                } else {
                    let latest = extract_note_changes_with_limit(
                        &doc,
                        store.author(),
                        self.local_endpoint,
                        people.as_ref(),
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

                    // If any commit since our last seen version came from a human, do not let
                    // a trailing agent edit in the same batch suppress the human edit.
                    if sid.is_some() && has_non_agent_change_since(&doc, prev_version) {
                        sid = None;
                    }
                    (ts, aid, aname, sid, is_local)
                };

            self.known_notes.insert(
                uuid,
                WatchedNoteState {
                    logical_path: logical_path.clone(),
                    content_sha256: new_sha.clone(),
                    last_version: current_version,
                },
            );

            if self.ignore_agent_edits && agent_session_id.is_some() {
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
            if !previous_visibility.contains(&uuid) || files.is_logical_path_archived(&old_path) {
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

        // Check plugin sidecar updates on notes in the watched subtree.
        let mut ordered_plugins: Vec<(String, Uuid, bool)> = plugin_rooms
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
        ordered_plugins.sort_by(|a, b| a.0.cmp(&b.0).then_with(|| a.1.cmp(&b.1)));

        if let Some((path, _, saw_remote)) = ordered_plugins.into_iter().next() {
            return Ok(Some(WatchEvent {
                group_id: self.group_id.clone(),
                group_name: self.group_name.clone(),
                watch_path: self.watch_path.as_str().to_owned(),
                path,
                event: WatchEventKind::PluginUpdated,
                timestamp_ms: now_epoch_ms(),
                content_sha256: None,
                author_id: None,
                author_name: None,
                agent_session_id: None,
                is_local_device: !saw_remote,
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
        let group_id = group_id.clone();
        let group_name = group_name.clone();
        let watch_path = watch_path.clone();
        tokio::task::spawn_blocking(move || {
            workspace.with_checkpoint(|store, _| {
                WatcherState::snapshot_initial(
                    store,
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
            "g1".into(),
            None,
            test_endpoint_id(),
            LogicalPath::parse("/project").unwrap(),
            false,
        )
        .unwrap();
        let (mut exact, _, _rx, _) = WatcherState::snapshot_initial(
            &mut store,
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
    fn agent_catalog_only_rename_of_human_edited_note_is_ignored() {
        let tmp = tempfile::TempDir::new().unwrap();
        let mut store = CheckpointStore::open(&tmp.path().join("state.db")).unwrap();
        let id = create_note_in_store(&mut store, "projects/plan/draft.md", "# Draft\n", None);

        let (mut state, change_log, _rx, prev_cursor) = WatcherState::snapshot_initial(
            &mut store,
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
}
