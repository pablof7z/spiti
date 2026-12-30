use std::{
    collections::{BTreeSet, HashMap, HashSet, VecDeque},
    path::Path,
    sync::{Arc, Mutex},
};

use anyhow::{Context, Result, ensure};
use iroh::EndpointId;
use loro::{ExportMode, LoroDoc, LoroValue, VersionVector};
use rusqlite::{
    Connection, OpenFlags, OptionalExtension, Transaction, TransactionBehavior, params,
};
use tokio::sync::watch;

use crate::{
    group::PEOPLE_ROOM,
    logical_path::{LogicalPath, PathResolver},
    search_index,
    workspace::CATALOG_ROOM,
    workspace_path::WorkspacePath,
};

#[path = "command_files.rs"]
pub mod command_files;
#[path = "command_pins.rs"]
pub mod command_pins;

const MAX_CHANGE_LOG: usize = 256;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum RingDelta<T> {
    Entries { next_seq: u64, entries: Vec<T> },
    Overflow { next_seq: u64 },
}

struct RingBuffer<T> {
    seq: u64,
    entries: VecDeque<(u64, T)>,
}

impl<T> Default for RingBuffer<T> {
    fn default() -> Self {
        Self {
            seq: 0,
            entries: VecDeque::new(),
        }
    }
}

pub struct BoundedRing<T> {
    capacity: usize,
    state: Mutex<RingBuffer<T>>,
    notify: watch::Sender<u64>,
}

impl<T> Default for BoundedRing<T> {
    fn default() -> Self {
        Self::new(MAX_CHANGE_LOG)
    }
}

impl<T> BoundedRing<T> {
    pub fn new(capacity: usize) -> Self {
        Self {
            capacity: capacity.max(1),
            state: Mutex::default(),
            notify: watch::Sender::new(0),
        }
    }

    pub fn current_seq(&self) -> u64 {
        self.state.lock().map(|state| state.seq).unwrap_or(0)
    }

    pub fn record(&self, item: T) -> Option<u64> {
        let Ok(mut state) = self.state.lock() else {
            return None;
        };
        state.seq = state.seq.wrapping_add(1);
        let seq = state.seq;
        if state.entries.len() == self.capacity {
            state.entries.pop_front();
        }
        state.entries.push_back((seq, item));
        self.notify.send_replace(seq);
        Some(seq)
    }

    pub fn subscribe(&self) -> watch::Receiver<u64> {
        self.notify.subscribe()
    }

    pub fn since(&self, after_seq: u64) -> RingDelta<T>
    where
        T: Clone,
    {
        let Ok(state) = self.state.lock() else {
            return RingDelta::Overflow {
                next_seq: after_seq,
            };
        };
        let next_seq = state.seq;
        let delta = next_seq.wrapping_sub(after_seq);
        if delta == 0 {
            return RingDelta::Entries {
                next_seq,
                entries: Vec::new(),
            };
        }
        if delta > state.entries.len() as u64 {
            return RingDelta::Overflow { next_seq };
        }
        let skip = state.entries.len() - delta as usize;
        let entries = state
            .entries
            .iter()
            .skip(skip)
            .map(|(_, item)| item.clone())
            .collect();
        RingDelta::Entries { next_seq, entries }
    }

    #[cfg(test)]
    pub(crate) fn set_seq_for_test(&self, seq: u64) {
        if let Ok(mut state) = self.state.lock() {
            state.seq = seq;
            state.entries.clear();
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PluginChange {
    pub note_id: uuid::Uuid,
    pub local_origin: Option<u64>,
}

#[derive(Clone, Debug)]
struct RoomChange {
    rooms: Vec<String>,
    source: Option<EndpointId>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum RoomDelta {
    Rooms { next_seq: u64, rooms: Vec<String> },
    FullSync { next_seq: u64 },
}

#[derive(Default)]
pub struct RoomChangeLog {
    ring: BoundedRing<RoomChange>,
}

impl RoomChangeLog {
    pub fn current_seq(&self) -> u64 {
        self.ring.current_seq()
    }

    pub fn subscribe(&self) -> watch::Receiver<u64> {
        self.ring.subscribe()
    }

    pub(crate) fn record(&self, rooms: Vec<String>, source: Option<EndpointId>) {
        if !rooms.is_empty() {
            self.ring.record(RoomChange { rooms, source });
        }
    }

    pub fn since(&self, after_seq: u64, exclude_source: Option<EndpointId>) -> RoomDelta {
        match self.ring.since(after_seq) {
            RingDelta::Overflow { next_seq } => RoomDelta::FullSync { next_seq },
            RingDelta::Entries { next_seq, entries } => {
                let mut unique = BTreeSet::new();
                for entry in entries {
                    if exclude_source.is_some() && entry.source == exclude_source {
                        continue;
                    }
                    for room in entry.rooms {
                        unique.insert(room);
                    }
                }
                let mut rooms: Vec<String> = unique.into_iter().collect();
                rooms.sort_by_key(|room| (room_sync_order(room), room.clone()));
                RoomDelta::Rooms { next_seq, rooms }
            }
        }
    }

    /// Returns true if any recorded change after `after_seq` touching `room`
    /// originated from a remote peer (`source.is_some()`), or if the change log
    /// wrapped around so provenance is unknown.
    pub fn has_remote_change_since(&self, after_seq: u64, room: &str) -> bool {
        match self.ring.since(after_seq) {
            RingDelta::Overflow { .. } => true,
            RingDelta::Entries { entries, .. } => entries
                .iter()
                .any(|entry| entry.source.is_some() && entry.rooms.iter().any(|r| r == room)),
        }
    }
}

fn room_sync_order(room: &str) -> u8 {
    match room {
        PEOPLE_ROOM => 0,
        CATALOG_ROOM => 1,
        crate::workspace::ASSETS_ROOM => 2,
        r if r.starts_with("note/") => 3,
        _ => 4,
    }
}

fn load_room_with_version_from_conn(
    db: &Connection,
    author: u64,
    room: &str,
) -> Result<(RoomCheckpoint, Option<Vec<u8>>)> {
    let record = db
        .prepare_cached(
            "SELECT snapshot, pending, applied_version, confirmed_coverage
             FROM room_checkpoint WHERE room = ?",
        )?
        .query_row([room], |row| {
            Ok((
                row.get::<_, Vec<u8>>(0)?,
                row.get::<_, Option<Vec<u8>>>(1)?,
                row.get::<_, Vec<u8>>(2)?,
                row.get::<_, Option<Vec<u8>>>(3)?,
            ))
        })
        .optional()?;
    let document = LoroDoc::new();
    document.set_peer_id(author)?;
    document.set_record_timestamp(true);
    document.set_change_merge_interval(30);
    let (confirmed_coverage, applied_bytes) =
        if let Some((snapshot, pending, applied_version, coverage)) = record {
            document.import(&snapshot)?;
            ensure!(
                document.oplog_vv() == VersionVector::decode(&applied_version)?,
                "checkpoint version does not match snapshot"
            );
            if let Some(pending) = pending {
                document.import(&pending)?;
            }
            let cov = coverage
                .map(|bytes| VersionVector::decode(&bytes))
                .transpose()?;
            (cov, Some(applied_version))
        } else {
            (None, None)
        };
    Ok((
        RoomCheckpoint {
            document,
            confirmed_coverage,
        },
        applied_bytes,
    ))
}

fn load_room_from_conn(db: &Connection, author: u64, room: &str) -> Result<RoomCheckpoint> {
    Ok(load_room_with_version_from_conn(db, author, room)?.0)
}

fn search_catalog_entries_from_conn(db: &Connection) -> Result<Vec<(String, String)>> {
    let mut statement = db.prepare_cached(
        "SELECT room, path FROM search_catalog WHERE is_draft = 0 ORDER BY room ASC",
    )?;
    let rows = statement.query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?;
    rows.collect::<std::result::Result<Vec<_>, _>>()
        .map_err(Into::into)
}

/// Canonical lookup and active discovery over the same file catalog observation.
/// An archived file remains available to exact lookups but is absent from discovery.
pub struct FileCatalog {
    resolver: PathResolver,
    paths: Vec<WorkspacePath>,
    notes: Vec<CatalogNote>,
    by_path: HashMap<String, usize>,
    drafts_by_id: HashMap<uuid::Uuid, usize>,
    archived_roots: HashMap<String, WorkspacePath>,
    winners: HashMap<String, crate::workspace::CatalogEntry>,
    claim_paths: HashMap<uuid::Uuid, String>,
}

pub struct CatalogNote {
    pub room: String,
    pub path: WorkspacePath,
    pub is_draft: bool,
    pub timestamps: Option<(i64, i64)>,
}

impl FileCatalog {
    fn capture(db: &Connection, author: u64) -> Result<Self> {
        let mut stmt = db.prepare_cached(
            "SELECT sc.room, sc.path, sc.is_draft, rc.room IS NOT NULL, sn.is_directly_archived,
                    sn.created_at_ms, sn.updated_at_ms
             FROM search_catalog sc
             LEFT JOIN room_checkpoint rc ON rc.room = sc.room
             LEFT JOIN search_note sn ON sn.room = sc.room
             ORDER BY sc.is_draft ASC, sc.room ASC",
        )?;
        let rows = stmt.query_map([], |row| {
            Ok((
                row.get::<_, String>(0)?,
                row.get::<_, String>(1)?,
                row.get::<_, bool>(2)?,
                row.get::<_, bool>(3)?,
                row.get::<_, Option<bool>>(4)?,
                row.get::<_, Option<i64>>(5)?
                    .zip(row.get::<_, Option<i64>>(6)?)
                    .filter(|(created, _)| *created > 0),
            ))
        })?;

        let mut paths = Vec::new();
        let mut notes = Vec::new();
        let mut seen_note_keys = std::collections::HashSet::new();
        let mut direct_archives = Vec::new();
        let mut winners = HashMap::new();
        let mut claim_paths = HashMap::new();
        let mut drafts_by_id = HashMap::new();
        for row in rows {
            let (room, raw_path, is_draft, exists, directly_archived, timestamps) = row?;
            let path = WorkspacePath::parse(&raw_path)?;
            let room_id = room
                .strip_prefix("note/")
                .context("invalid note room in file catalog")?;
            let document = uuid::Uuid::parse_str(room_id)?;
            let key = path.comparison_key();
            if !is_draft {
                claim_paths.insert(document, key.clone());
                if winners.contains_key(&key) {
                    continue;
                }
                winners.insert(
                    key.clone(),
                    crate::workspace::CatalogEntry {
                        document,
                        path: path.clone(),
                    },
                );
                paths.push(path.clone());
                seen_note_keys.insert(key);
                if exists {
                    let directly_archived = match directly_archived {
                        Some(value) => value,
                        None => {
                            let checkpoint = load_room_from_conn(db, author, &room)?;
                            let markdown = checkpoint.document.get_text("content").to_string();
                            search_index::note_is_directly_archived(&markdown)
                        }
                    };
                    if directly_archived {
                        direct_archives.push(path.clone());
                    }
                    notes.push(CatalogNote {
                        room,
                        path,
                        is_draft: false,
                        timestamps,
                    });
                }
            } else if exists && seen_note_keys.insert(key) {
                let draft_index = notes.len();
                notes.push(CatalogNote {
                    room,
                    path,
                    is_draft: true,
                    timestamps,
                });
                drafts_by_id.insert(document, draft_index);
            }
        }

        let resolver = PathResolver::new(&paths);
        let archive_roots = direct_archives
            .into_iter()
            .filter_map(|path| {
                let logical = resolver.logical_for_storage(&path);
                logical.parent().map(|_| (logical.comparison_key(), path))
            })
            .collect();
        let by_path = notes
            .iter()
            .enumerate()
            .filter(|(_, note)| !note.is_draft)
            .map(|(index, note)| (note.path.comparison_key(), index))
            .collect();
        Ok(Self {
            resolver,
            paths,
            notes,
            by_path,
            drafts_by_id,
            archived_roots: archive_roots,
            winners,
            claim_paths,
        })
    }

    pub fn editor_notes(&self) -> impl Iterator<Item = &CatalogNote> {
        self.notes.iter()
    }

    pub fn active_paths(&self) -> impl Iterator<Item = &WorkspacePath> {
        self.paths.iter().filter(|path| !self.is_archived(path))
    }

    pub fn resolver(&self) -> &PathResolver {
        &self.resolver
    }

    pub fn winning_claim_at(
        &self,
        path: &WorkspacePath,
    ) -> Option<&crate::workspace::CatalogEntry> {
        self.winners.get(&path.comparison_key())
    }

    /// Returns the winning claim at a document's path, including when that document lost.
    pub fn winning_claim_for(
        &self,
        document: uuid::Uuid,
    ) -> Option<&crate::workspace::CatalogEntry> {
        self.winners.get(self.claim_paths.get(&document)?)
    }

    pub fn draft_for(&self, document: uuid::Uuid) -> Option<&CatalogNote> {
        self.drafts_by_id
            .get(&document)
            .map(|index| &self.notes[*index])
    }

    pub fn winning_claims(&self) -> impl Iterator<Item = &crate::workspace::CatalogEntry> {
        self.winners.values()
    }

    /// Archived claims participate only when the caller supplied their exact logical path.
    pub fn discoverable_claims<'a>(
        &'a self,
        exact: Option<&'a LogicalPath>,
    ) -> impl Iterator<Item = &'a crate::workspace::CatalogEntry> + 'a {
        let exact_key = exact.map(LogicalPath::comparison_key);
        self.winning_claims().filter(move |entry| {
            let logical = self.resolver.logical_for_storage(&entry.path);
            exact_key
                .as_ref()
                .is_some_and(|key| *key == logical.comparison_key())
                || !self.is_logical_path_archived(&logical)
        })
    }

    pub fn exact(&self, path: &WorkspacePath) -> Option<&CatalogNote> {
        self.by_path
            .get(&path.comparison_key())
            .map(|index| &self.notes[*index])
    }

    pub fn is_archived(&self, path: &WorkspacePath) -> bool {
        self.is_archived_with_previous_content(path, None)
    }

    pub fn archive_ancestor(&self, path: &WorkspacePath) -> Option<&WorkspacePath> {
        self.logical_archive_ancestor(&self.resolver.logical_for_storage(path))
    }

    pub fn logical_archive_ancestor(&self, path: &LogicalPath) -> Option<&WorkspacePath> {
        let mut ancestor = path.parent();
        let mut archived = None;
        while let Some(candidate) = ancestor {
            if let Some(path) = self.archived_roots.get(&candidate.comparison_key()) {
                archived = Some(path);
            }
            ancestor = candidate.parent();
        }
        archived
    }

    pub fn archive_ancestors(&self) -> HashMap<String, String> {
        self.paths
            .iter()
            .filter_map(|path| {
                self.archive_ancestor(path)
                    .map(|ancestor| (path.as_str().to_owned(), ancestor.as_str().to_owned()))
            })
            .collect()
    }

    pub fn is_archived_with_previous_content(
        &self,
        path: &WorkspacePath,
        previous: Option<&str>,
    ) -> bool {
        let logical = self.resolver.logical_for_storage(path);
        if logical.parent().is_some()
            && previous.is_some_and(|markdown| search_index::note_is_directly_archived(markdown))
        {
            return true;
        }
        self.is_logical_path_archived(&logical)
    }

    fn is_logical_path_archived(&self, logical: &LogicalPath) -> bool {
        let mut ancestor = Some(logical.clone());
        while let Some(candidate) = ancestor {
            if self
                .archived_roots
                .contains_key(&candidate.comparison_key())
            {
                return true;
            }
            ancestor = candidate.parent();
        }
        false
    }

    pub fn active(&self) -> impl Iterator<Item = &CatalogNote> {
        self.notes
            .iter()
            .filter(|note| !note.is_draft && !self.is_archived(&note.path))
    }
}

/// Active SQLite WAL read transaction on a `CheckpointReader`, guaranteeing
/// all queries within the transaction observe one atomic committed snapshot.
pub struct CheckpointReadTx<'a> {
    tx: &'a Transaction<'a>,
    author: u64,
}

impl<'a> CheckpointReadTx<'a> {
    pub fn contains(&self, room: &str) -> Result<bool> {
        Ok(self
            .tx
            .prepare_cached("SELECT EXISTS(SELECT 1 FROM room_checkpoint WHERE room = ?)")?
            .query_row([room], |row| row.get(0))?)
    }

    pub fn load(&self, room: &str) -> Result<RoomCheckpoint> {
        load_room_from_conn(self.tx, self.author, room)
    }

    pub fn load_with_version(&self, room: &str) -> Result<(RoomCheckpoint, Option<Vec<u8>>)> {
        load_room_with_version_from_conn(self.tx, self.author, room)
    }

    pub fn applied_version(&self, room: &str) -> Result<Option<Vec<u8>>> {
        self.tx
            .query_row(
                "SELECT applied_version FROM room_checkpoint WHERE room = ?",
                [room],
                |row| row.get(0),
            )
            .optional()
            .map_err(Into::into)
    }

    /// Returns `(room, path)` for all active catalog entries in deterministic
    /// lowest-UUID order (`ORDER BY room ASC`), matching `Catalog::claims()`.
    pub fn search_catalog_entries(&self) -> Result<Vec<(String, String)>> {
        search_catalog_entries_from_conn(self.tx)
    }

    pub fn file_catalog(&self) -> Result<FileCatalog> {
        FileCatalog::capture(self.tx, self.author)
    }

    /// Returns `(room, path, Option<(created_at_ms, updated_at_ms)>, Option<created_by>)` for all
    /// live catalog notes that have a local checkpoint in deterministic lowest-UUID order.
    pub fn list_indexed_notes_with_creator(
        &self,
    ) -> Result<Vec<(String, String, Option<(i64, i64)>, Option<String>)>> {
        let mut stmt = self.tx.prepare_cached(
            "SELECT sc.room, sc.path, sn.created_at_ms, sn.updated_at_ms, sn.created_by
             FROM search_catalog sc
             JOIN room_checkpoint rc ON rc.room = sc.room
             LEFT JOIN search_note sn ON sn.room = sc.room
             WHERE sc.is_draft = 0
             ORDER BY sc.room ASC",
        )?;
        let rows = stmt.query_map([], |row| {
            let created_at_ms = row.get::<_, Option<i64>>(2)?;
            let updated_at_ms = row.get::<_, Option<i64>>(3)?;
            let created_by = row
                .get::<_, Option<String>>(4)?
                .filter(|s| !s.trim().is_empty());
            let timestamps = match (created_at_ms, updated_at_ms) {
                (Some(c), Some(u)) if c > 0 => Some((c, u)),
                _ => None,
            };
            Ok((
                row.get::<_, String>(0)?,
                row.get::<_, String>(1)?,
                timestamps,
                created_by,
            ))
        })?;
        rows.collect::<std::result::Result<Vec<_>, _>>()
            .map_err(Into::into)
    }

    pub fn load_session_baseline_with_ts(
        &self,
        session_id: &str,
        path_key: &str,
    ) -> Result<Option<(String, i64)>> {
        Ok(self
            .tx
            .prepare_cached(
                "SELECT content_sha256, updated_at_ms FROM session_read_baseline
                 WHERE session_id = ?1 AND path = ?2",
            )?
            .query_row(params![session_id, path_key], |row| {
                Ok((row.get::<_, String>(0)?, row.get::<_, i64>(1)?))
            })
            .optional()?)
    }
}

/// Concurrent read-only SQLite WAL reader for a `CheckpointStore` database.
///
/// Reads committed snapshots without contending on the writer's `Mutex<CheckpointStore>`
/// during background folder reconciliation or P2P sync.
pub struct CheckpointReader {
    db: Connection,
    author: u64,
}

impl CheckpointReader {
    pub fn open(path: &Path) -> Result<Self> {
        let db = Connection::open_with_flags(
            path,
            OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
        )?;
        db.busy_timeout(std::time::Duration::from_secs(5))?;
        db.execute_batch("PRAGMA query_only = ON;")?;
        let bytes: Vec<u8> = db.query_row(
            "SELECT peer_id FROM local_author WHERE singleton = 1",
            [],
            |row| row.get(0),
        )?;
        let author = u64::from_be_bytes(
            bytes
                .try_into()
                .ok()
                .context("invalid local Loro peer ID")?,
        ) & i64::MAX as u64;
        Ok(Self { db, author })
    }

    /// Runs `work` inside a single `BEGIN DEFERRED` SQLite WAL read transaction so
    /// all queries see a consistent committed snapshot without torn reads.
    pub fn with_read_transaction<T>(
        &mut self,
        work: impl FnOnce(&CheckpointReadTx<'_>) -> Result<T>,
    ) -> Result<T> {
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Deferred)?;
        let read_tx = CheckpointReadTx {
            tx: &tx,
            author: self.author,
        };
        let result = work(&read_tx);
        drop(tx);
        result
    }

    pub fn contains(&self, room: &str) -> Result<bool> {
        Ok(self
            .db
            .prepare_cached("SELECT EXISTS(SELECT 1 FROM room_checkpoint WHERE room = ?)")?
            .query_row([room], |row| row.get(0))?)
    }

    pub fn load(&self, room: &str) -> Result<RoomCheckpoint> {
        load_room_from_conn(&self.db, self.author, room)
    }

    /// Returns `(room, path)` for all active catalog entries in deterministic
    /// lowest-UUID order (`ORDER BY room ASC`).
    pub fn search_catalog_entries(&self) -> Result<Vec<(String, String)>> {
        search_catalog_entries_from_conn(&self.db)
    }
}

/// Dedicated WAL connection for recording ephemeral `session_read_baseline` rows
/// without contending on `Mutex<CheckpointStore>` during folder reconciliation.
pub struct SessionBaselineWriter {
    db: Connection,
}

impl SessionBaselineWriter {
    pub fn open(path: &Path) -> Result<Self> {
        let db = Connection::open_with_flags(
            path,
            OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
        )?;
        db.busy_timeout(std::time::Duration::from_secs(5))?;
        // Ephemeral per-session edit-guard baselines in WAL mode do not need F_FULLFSYNC.
        db.execute_batch("PRAGMA synchronous = NORMAL;")?;
        Ok(Self { db })
    }

    /// Records a read baseline only if `room` is still active in `search_catalog`
    /// and its `applied_version` in `room_checkpoint` still matches `expected_applied_version`.
    /// Prevents a slow concurrent `Read` from regressing a newer `TreeEdit` baseline
    /// or resurrecting a baseline after a concurrent delete.
    pub fn record_if_room_version_matches(
        &mut self,
        session_id: &str,
        path_key: &str,
        room: &str,
        expected_applied_version: &[u8],
        content_sha256: &str,
        updated_at_ms: i64,
    ) -> Result<bool> {
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        let active: bool = tx
            .prepare_cached("SELECT EXISTS(SELECT 1 FROM search_catalog WHERE room = ?1)")?
            .query_row([room], |row| row.get(0))?;
        if !active {
            return Ok(false);
        }
        let current_version: Option<Vec<u8>> = tx
            .prepare_cached("SELECT applied_version FROM room_checkpoint WHERE room = ?1")?
            .query_row([room], |row| row.get(0))
            .optional()?;
        if current_version.as_deref() != Some(expected_applied_version) {
            return Ok(false);
        }
        let existing: Option<(String, i64)> = tx
            .prepare_cached(
                "SELECT content_sha256, updated_at_ms FROM session_read_baseline
                 WHERE session_id = ?1 AND path = ?2",
            )?
            .query_row(params![session_id, path_key], |row| {
                Ok((row.get::<_, String>(0)?, row.get::<_, i64>(1)?))
            })
            .optional()?;
        if existing
            .as_ref()
            .is_some_and(|(h, ts)| h == content_sha256 && *ts == updated_at_ms)
        {
            return Ok(false);
        }
        tx.prepare_cached(
            "INSERT INTO session_read_baseline (session_id, path, content_sha256, updated_at_ms)
             VALUES (?1, ?2, ?3, ?4)
             ON CONFLICT(session_id, path) DO UPDATE SET
                 content_sha256 = excluded.content_sha256,
                 updated_at_ms = excluded.updated_at_ms",
        )?
        .execute(params![session_id, path_key, content_sha256, updated_at_ms])?;
        tx.commit()?;
        Ok(true)
    }
}

pub struct CheckpointStore {
    db: Connection,
    author: u64,
    incarnation: uuid::Uuid,
    pub(crate) running_note_actions: std::collections::HashSet<String>,
    access: watch::Sender<()>,
    review_access: watch::Sender<u64>,
    review_changes: Arc<RoomChangeLog>,
    changes: Arc<RoomChangeLog>,
    plugin_changes: Arc<BoundedRing<PluginChange>>,
    blobs: crate::blobs::LocalBlobStore,
    #[cfg(test)]
    plugin_registry: Option<Arc<crate::plugins::PluginRegistry>>,
}

pub(crate) struct NoteActionReceiptWrite<'a> {
    pub document: uuid::Uuid,
    pub identity: &'a str,
    pub envelope: &'a [u8],
}

pub struct RoomCheckpoint {
    pub document: LoroDoc,
    pub confirmed_coverage: Option<VersionVector>,
}

fn read_peer_setting(db: &Connection, name: &str) -> Result<Option<Vec<u8>>> {
    Ok(db
        .query_row(
            "SELECT value FROM peer_setting WHERE name = ?",
            [name],
            |row| row.get(0),
        )
        .optional()?)
}

/// The room reads used to project a committed note, whether read through the
/// store lock or through a consistent WAL read transaction.
pub trait CheckpointRead {
    fn contains(&self, room: &str) -> Result<bool>;
    fn load(&self, room: &str) -> Result<RoomCheckpoint>;
    fn author(&self) -> u64;
    fn setting(&self, name: &str) -> Result<Option<Vec<u8>>>;
    fn read_indexed_plugin_properties_for_rooms(
        &self,
        rooms: &[&str],
        published_only: bool,
    ) -> Result<Vec<search_index::IndexedPluginProperty>>;
    fn read_all_indexed_plugin_properties(
        &self,
        include_drafts: bool,
    ) -> Result<Vec<search_index::IndexedPluginProperty>>;
}

impl CheckpointRead for CheckpointReadTx<'_> {
    fn contains(&self, room: &str) -> Result<bool> {
        Self::contains(self, room)
    }

    fn load(&self, room: &str) -> Result<RoomCheckpoint> {
        Self::load(self, room)
    }

    fn author(&self) -> u64 {
        self.author
    }

    fn setting(&self, name: &str) -> Result<Option<Vec<u8>>> {
        read_peer_setting(&self.tx, name)
    }

    fn read_indexed_plugin_properties_for_rooms(
        &self,
        rooms: &[&str],
        published_only: bool,
    ) -> Result<Vec<search_index::IndexedPluginProperty>> {
        search_index::read_indexed_plugin_properties_for_rooms(&self.tx, rooms, published_only)
    }

    fn read_all_indexed_plugin_properties(
        &self,
        include_drafts: bool,
    ) -> Result<Vec<search_index::IndexedPluginProperty>> {
        search_index::read_all_indexed_plugin_properties(&self.tx, include_drafts)
    }
}

impl CheckpointRead for CheckpointStore {
    fn contains(&self, room: &str) -> Result<bool> {
        Self::contains(self, room)
    }

    fn load(&self, room: &str) -> Result<RoomCheckpoint> {
        Self::load(self, room)
    }

    fn author(&self) -> u64 {
        Self::author(self)
    }

    fn setting(&self, name: &str) -> Result<Option<Vec<u8>>> {
        Self::setting(self, name)
    }

    fn read_indexed_plugin_properties_for_rooms(
        &self,
        rooms: &[&str],
        published_only: bool,
    ) -> Result<Vec<search_index::IndexedPluginProperty>> {
        search_index::read_indexed_plugin_properties_for_rooms(&self.db, rooms, published_only)
    }

    fn read_all_indexed_plugin_properties(
        &self,
        include_drafts: bool,
    ) -> Result<Vec<search_index::IndexedPluginProperty>> {
        search_index::read_all_indexed_plugin_properties(&self.db, include_drafts)
    }
}

impl CheckpointRead for std::sync::MutexGuard<'_, CheckpointStore> {
    fn contains(&self, room: &str) -> Result<bool> {
        CheckpointStore::contains(self, room)
    }

    fn load(&self, room: &str) -> Result<RoomCheckpoint> {
        CheckpointStore::load(self, room)
    }

    fn author(&self) -> u64 {
        CheckpointStore::author(self)
    }

    fn setting(&self, name: &str) -> Result<Option<Vec<u8>>> {
        CheckpointStore::setting(self, name)
    }

    fn read_indexed_plugin_properties_for_rooms(
        &self,
        rooms: &[&str],
        published_only: bool,
    ) -> Result<Vec<search_index::IndexedPluginProperty>> {
        search_index::read_indexed_plugin_properties_for_rooms(&self.db, rooms, published_only)
    }

    fn read_all_indexed_plugin_properties(
        &self,
        include_drafts: bool,
    ) -> Result<Vec<search_index::IndexedPluginProperty>> {
        search_index::read_all_indexed_plugin_properties(&self.db, include_drafts)
    }
}

pub trait RoomStore {
    fn load_room(&mut self, room: &str) -> Result<RoomCheckpoint>;
    fn persist_room(&mut self, room: &str, checkpoint: &RoomCheckpoint) -> Result<()>;
}

impl RoomStore for CheckpointStore {
    fn load_room(&mut self, room: &str) -> Result<RoomCheckpoint> {
        self.load(room)
    }

    fn persist_room(&mut self, room: &str, checkpoint: &RoomCheckpoint) -> Result<()> {
        self.save(room, checkpoint)
    }
}

#[derive(Clone, Debug)]
pub struct FileProjection {
    pub room: String,
    pub path: String,
    pub job: uuid::Uuid,
    pub expected: Option<String>,
    pub expected_version: Vec<u8>,
    pub pending: bool,
}

impl CheckpointStore {
    pub fn open(path: &Path) -> Result<Self> {
        let db = Connection::open(path)?;
        db.busy_timeout(std::time::Duration::from_secs(5))?;
        db.execute_batch(
            "PRAGMA journal_mode = WAL;
             PRAGMA synchronous = FULL;
             CREATE TABLE IF NOT EXISTS local_author (
                 singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                 peer_id BLOB NOT NULL CHECK (length(peer_id) = 8)
             ) STRICT;
             INSERT OR IGNORE INTO local_author VALUES (1, randomblob(8));
             CREATE TABLE IF NOT EXISTS agent_loro_author (
                 npub TEXT PRIMARY KEY NOT NULL,
                 peer_id BLOB NOT NULL CHECK (length(peer_id) = 8)
             ) STRICT;
             CREATE TABLE IF NOT EXISTS peer_setting (
                 name TEXT PRIMARY KEY NOT NULL,
                 value BLOB NOT NULL
             ) STRICT;
             CREATE TABLE IF NOT EXISTS note_action_receipt (
                 document TEXT NOT NULL,
                 identity TEXT NOT NULL,
                 envelope BLOB NOT NULL,
                 PRIMARY KEY (document, identity)
             ) STRICT;
             CREATE TABLE IF NOT EXISTS command_file (
                 path TEXT PRIMARY KEY NOT NULL,
                 operation TEXT UNIQUE NOT NULL,
                 initial_body TEXT NOT NULL,
                 claim TEXT NOT NULL,
                 revision TEXT NOT NULL,
                 body TEXT
             ) STRICT;
             CREATE TABLE IF NOT EXISTS command_copy_receipt (
                 operation TEXT PRIMARY KEY NOT NULL,
                 source TEXT NOT NULL,
                 path TEXT NOT NULL REFERENCES command_file(path)
             ) STRICT;
             CREATE TABLE IF NOT EXISTS command_pin_cell (
                 settings_key TEXT NOT NULL,
                 child_key TEXT NOT NULL,
                 revision TEXT NOT NULL,
                 ids TEXT,
                 PRIMARY KEY (settings_key, child_key)
             ) STRICT;
             CREATE TABLE IF NOT EXISTS room_checkpoint (
                 room TEXT PRIMARY KEY NOT NULL,
                 snapshot BLOB NOT NULL,
                 pending BLOB,
                 applied_version BLOB NOT NULL,
                 confirmed_coverage BLOB
             ) STRICT;
             CREATE TABLE IF NOT EXISTS file_projection (
                 room TEXT PRIMARY KEY NOT NULL,
                 path TEXT NOT NULL,
                 job TEXT NOT NULL,
                 expected TEXT,
                 expected_version BLOB NOT NULL,
                 pending INTEGER NOT NULL CHECK (pending IN (0, 1))
             ) STRICT;
             CREATE TABLE IF NOT EXISTS session_read_baseline (
                 session_id TEXT NOT NULL,
                 path TEXT NOT NULL,
                 content_sha256 TEXT NOT NULL,
                 updated_at_ms INTEGER NOT NULL,
                 PRIMARY KEY (session_id, path)
             ) STRICT;",
        )?;
        search_index::create_tables(&db)?;
        db.execute(
            "INSERT OR IGNORE INTO peer_setting (name, value)
             SELECT 'has-group-roster', X'01' FROM room_checkpoint WHERE room = ?1",
            [PEOPLE_ROOM],
        )?;
        let bytes: Vec<u8> = db.query_row(
            "SELECT peer_id FROM local_author WHERE singleton = 1",
            [],
            |row| row.get(0),
        )?;
        let author = u64::from_be_bytes(
            bytes
                .try_into()
                .ok()
                .context("invalid local Loro peer ID")?,
        ) & i64::MAX as u64;
        let blobs = crate::blobs::LocalBlobStore::for_state_path(path);
        let store = Self {
            db,
            author,
            incarnation: uuid::Uuid::new_v4(),
            running_note_actions: Default::default(),
            access: watch::Sender::new(()),
            review_access: watch::Sender::new(0),
            review_changes: Arc::new(RoomChangeLog::default()),
            changes: Arc::new(RoomChangeLog::default()),
            plugin_changes: Arc::new(BoundedRing::default()),
            blobs,
            #[cfg(test)]
            plugin_registry: None,
        };
        Ok(store)
    }

    #[allow(dead_code)]
    pub(crate) fn registry(&self) -> &crate::plugins::PluginRegistry {
        #[cfg(test)]
        if let Some(reg) = &self.plugin_registry {
            return reg.as_ref();
        }
        crate::plugins::PluginRegistry::compiled()
    }

    #[cfg(test)]
    pub(crate) fn set_plugin_registry(
        &mut self,
        registry: Arc<crate::plugins::PluginRegistry>,
    ) -> Result<()> {
        self.plugin_registry = Some(registry);
        self.rebuild_search_index()
    }

    pub fn read_indexed_plugin_properties_for_rooms(
        &mut self,
        rooms: &[&str],
        published_only: bool,
    ) -> Result<Vec<search_index::IndexedPluginProperty>> {
        self.ensure_search_index_populated()?;
        search_index::read_indexed_plugin_properties_for_rooms(&self.db, rooms, published_only)
    }

    pub fn read_all_indexed_plugin_properties(
        &mut self,
        include_drafts: bool,
    ) -> Result<Vec<search_index::IndexedPluginProperty>> {
        self.ensure_search_index_populated()?;
        search_index::read_all_indexed_plugin_properties(&self.db, include_drafts)
    }

    pub fn blob_store(&self) -> &crate::blobs::LocalBlobStore {
        &self.blobs
    }

    pub fn author(&self) -> u64 {
        self.author
    }

    /// Returns a persisted, random `u64` Loro `peer_id` scoped to `(this DB, agent_npub)`.
    /// Never derived by hashing `npub` so an agent running on multiple hosts cannot collide on `UsedOpID`.
    pub fn agent_loro_peer_id(&self, agent_npub: &str) -> Result<u64> {
        let canonical =
            crate::nostr_identity::normalize_npub(agent_npub).context("invalid agent npub")?;
        self.db.execute(
            "INSERT OR IGNORE INTO agent_loro_author (npub, peer_id) VALUES (?1, randomblob(8))",
            [&canonical],
        )?;
        let bytes: Vec<u8> = self.db.query_row(
            "SELECT peer_id FROM agent_loro_author WHERE npub = ?1",
            [&canonical],
            |row| row.get(0),
        )?;
        Ok(u64::from_be_bytes(
            bytes
                .try_into()
                .ok()
                .context("invalid agent Loro peer ID")?,
        ) & i64::MAX as u64)
    }

    /// Loads a room checkpoint configured with an explicit Loro `peer_id` and change-merge
    /// interval (used for per-agent attribution on a shared `spiti-host` store).
    pub fn load_with_author(
        &self,
        room: &str,
        author: u64,
        merge_interval_secs: i64,
    ) -> Result<RoomCheckpoint> {
        let cp = self.load(room)?;
        cp.document.set_peer_id(author)?;
        cp.document.set_change_merge_interval(merge_interval_secs);
        Ok(cp)
    }

    pub(crate) fn access_changes(&self) -> watch::Receiver<()> {
        self.access.subscribe()
    }

    pub(crate) fn review_access_changes(&self) -> watch::Receiver<u64> {
        self.review_access.subscribe()
    }

    pub fn change_log(&self) -> Arc<RoomChangeLog> {
        self.changes.clone()
    }

    pub(crate) fn review_change_log(&self) -> Arc<RoomChangeLog> {
        self.review_changes.clone()
    }

    pub fn plugin_change_log(&self) -> Arc<BoundedRing<PluginChange>> {
        self.plugin_changes.clone()
    }

    pub(crate) fn record_unsuppressed_plugin_change(&self, note_id: uuid::Uuid) {
        self.plugin_changes.record(PluginChange {
            note_id,
            local_origin: None,
        });
    }

    pub fn contains(&self, room: &str) -> Result<bool> {
        Ok(self.db.query_row(
            "SELECT EXISTS(SELECT 1 FROM room_checkpoint WHERE room = ?)",
            [room],
            |row| row.get(0),
        )?)
    }

    pub(crate) fn has_document(&self, room: &str) -> Result<bool> {
        crate::workspace::perf_counters::inc_has_document_queries();
        Ok(self
            .db
            .prepare_cached(
                "SELECT EXISTS(SELECT 1 FROM room_checkpoint WHERE room = ? AND (applied_version != ? OR confirmed_coverage IS NOT NULL))",
            )?
            .query_row(params![room, VersionVector::default().encode()], |row| row.get(0))?)
    }

    /// Returns all `note/*` rooms that have a non-empty applied version or confirmed sync coverage in a single SQL query.
    pub(crate) fn present_note_rooms(&self) -> Result<std::collections::HashSet<String>> {
        let empty = VersionVector::default().encode();
        let mut stmt = self.db.prepare_cached(
            "SELECT room FROM room_checkpoint WHERE room LIKE 'note/%' AND (applied_version != ? OR confirmed_coverage IS NOT NULL)",
        )?;
        let rows = stmt.query_map(params![empty], |row| row.get::<_, String>(0))?;
        let mut out = std::collections::HashSet::new();
        for row in rows {
            out.insert(row?);
        }
        Ok(out)
    }

    /// Computes `(received, total)` note download counts via `search_catalog` when the
    /// search index is populated at the current schema version (0 `Catalog::load` decodes).
    /// Unrestricted scopes run a single SQLite `COUNT`/`SUM` aggregate; restricted scopes
    /// filter `search_catalog` rows through `PathResolver` in Rust.
    pub(crate) fn note_download_counts_indexed(
        &self,
        scope: &crate::path_scope::PathScope,
    ) -> Result<Option<(u64, u64)>> {
        if !search_index::has_current_version(&self.db)? {
            return Ok(None);
        }
        let empty = VersionVector::default().encode();
        if scope.is_unrestricted() {
            let (total, received): (i64, i64) = self
                .db
                .prepare_cached(
                    "SELECT COUNT(sc.room),
                            COALESCE(SUM(CASE WHEN rc.applied_version IS NOT NULL AND (rc.applied_version != ?1 OR rc.confirmed_coverage IS NOT NULL) THEN 1 ELSE 0 END), 0)
                     FROM search_catalog sc
                     LEFT JOIN room_checkpoint rc ON rc.room = sc.room
                     WHERE sc.is_draft = 0",
                )?
                .query_row(params![empty], |row| Ok((row.get(0)?, row.get(1)?)))?;
            return Ok(Some((received.max(0) as u64, total.max(0) as u64)));
        }
        let mut stmt = self.db.prepare_cached(
            "SELECT sc.path,
                    (rc.applied_version IS NOT NULL AND (rc.applied_version != ?1 OR rc.confirmed_coverage IS NOT NULL)) AS has_doc
             FROM search_catalog sc
             LEFT JOIN room_checkpoint rc ON rc.room = sc.room
             WHERE sc.is_draft = 0",
        )?;
        let rows = stmt
            .query_map(params![empty], |row| {
                Ok((row.get::<_, String>(0)?, row.get::<_, bool>(1)?))
            })?
            .collect::<std::result::Result<Vec<_>, _>>()?;
        let parsed: Vec<(crate::workspace_path::WorkspacePath, bool)> = rows
            .into_iter()
            .filter_map(|(path, has_doc)| {
                crate::workspace_path::WorkspacePath::parse(&path)
                    .ok()
                    .map(|wp| (wp, has_doc))
            })
            .collect();
        let all_paths: Vec<&crate::workspace_path::WorkspacePath> =
            parsed.iter().map(|(wp, _)| wp).collect();
        let resolver = crate::logical_path::PathResolver::new(all_paths);
        let mut received = 0u64;
        let mut total = 0u64;
        for (wp, has_doc) in &parsed {
            if scope.matches_workspace_path(wp, &resolver) {
                total += 1;
                if *has_doc {
                    received += 1;
                }
            }
        }
        Ok(Some((received, total)))
    }

    pub fn setting(&self, name: &str) -> Result<Option<Vec<u8>>> {
        read_peer_setting(&self.db, name)
    }

    pub(crate) fn insert_setting(&self, name: &str, value: &[u8]) -> Result<Vec<u8>> {
        self.db.execute(
            "INSERT OR IGNORE INTO peer_setting VALUES (?, ?)",
            params![name, value],
        )?;
        self.setting(name)?.context("missing local setting")
    }

    pub fn set_setting(&self, name: &str, value: &[u8]) -> Result<()> {
        self.db.execute(
            "INSERT INTO peer_setting VALUES (?1, ?2)
             ON CONFLICT(name) DO UPDATE SET value = excluded.value",
            params![name, value],
        )?;
        Ok(())
    }

    pub fn local_fork_authors(&self) -> Result<HashSet<u64>> {
        let Some(bytes) = self.setting("local-fork-authors")? else {
            return Ok(HashSet::new());
        };
        let ids: Vec<String> = serde_json::from_slice(&bytes).unwrap_or_default();
        Ok(ids
            .into_iter()
            .filter_map(|raw| raw.parse::<u64>().ok())
            .collect())
    }

    pub fn record_local_fork_author(&self, peer_id: u64) -> Result<()> {
        let mut authors = self.local_fork_authors()?;
        if !authors.insert(peer_id) {
            return Ok(());
        }
        let mut sorted: Vec<u64> = authors.into_iter().collect();
        sorted.sort_unstable();
        let encoded: Vec<String> = sorted.into_iter().map(|id| id.to_string()).collect();
        self.set_setting("local-fork-authors", &serde_json::to_vec(&encoded)?)
    }

    /// Returns `(applied_version, has_pending_updates)` for `room` without
    /// fetching or deserializing the Loro snapshot blob.
    pub fn applied_version_and_pending(&self, room: &str) -> Result<Option<(Vec<u8>, bool)>> {
        self.db
            .query_row(
                "SELECT applied_version, pending IS NOT NULL
                 FROM room_checkpoint WHERE room = ?",
                [room],
                |row| Ok((row.get::<_, Vec<u8>>(0)?, row.get::<_, bool>(1)?)),
            )
            .optional()
            .map_err(Into::into)
    }

    /// Returns whether `room` has local edits not yet confirmed by a peer,
    /// avoiding full Loro snapshot deserialization when `pending` is empty.
    pub fn room_is_pending(&self, room: &str) -> Result<Option<bool>> {
        let record = self
            .db
            .query_row(
                "SELECT applied_version, confirmed_coverage, pending IS NOT NULL
                 FROM room_checkpoint WHERE room = ?",
                [room],
                |row| {
                    Ok((
                        row.get::<_, Vec<u8>>(0)?,
                        row.get::<_, Option<Vec<u8>>>(1)?,
                        row.get::<_, bool>(2)?,
                    ))
                },
            )
            .optional()?;
        let Some((applied_bytes, coverage_bytes, has_pending_blob)) = record else {
            return Ok(None);
        };
        if has_pending_blob {
            let checkpoint = self.load(room)?;
            let vv = checkpoint.document.oplog_vv();
            return Ok(Some(
                checkpoint
                    .confirmed_coverage
                    .as_ref()
                    .is_none_or(|version| !version.includes_vv(&vv)),
            ));
        }
        if applied_bytes == VersionVector::default().encode() {
            return Ok(None);
        }
        let Some(coverage_bytes) = coverage_bytes else {
            return Ok(Some(true));
        };
        let applied = VersionVector::decode(&applied_bytes)?;
        let coverage = VersionVector::decode(&coverage_bytes)?;
        Ok(Some(!coverage.includes_vv(&applied)))
    }

    pub(crate) fn open_reader(&self) -> Result<CheckpointReader> {
        let path = self.db.path().context("missing checkpoint database path")?;
        CheckpointReader::open(Path::new(path))
    }

    pub fn load(&self, room: &str) -> Result<RoomCheckpoint> {
        load_room_from_conn(&self.db, self.author, room)
    }

    pub fn save(&mut self, room: &str, checkpoint: &RoomCheckpoint) -> Result<()> {
        self.save_all(&[(room, checkpoint)])
    }

    pub(crate) fn save_with_local_origin(
        &mut self,
        room: &str,
        checkpoint: &RoomCheckpoint,
        local_origin: Option<u64>,
    ) -> Result<()> {
        self.save_all_with_local_origin(&[(room, checkpoint)], local_origin)
    }

    pub(crate) fn save_all_with_local_origin(
        &mut self,
        checkpoints: &[(&str, &RoomCheckpoint)],
        local_origin: Option<u64>,
    ) -> Result<()> {
        self.commit_with_source(checkpoints, &[], &[], &[], None, local_origin, true)
    }

    pub fn save_from_peer(
        &mut self,
        room: &str,
        checkpoint: &RoomCheckpoint,
        source: EndpointId,
        broadcast_change: bool,
    ) -> Result<()> {
        self.commit_with_source(
            &[(room, checkpoint)],
            &[],
            &[],
            &[],
            Some(source),
            None,
            broadcast_change,
        )
    }

    pub fn save_all(&mut self, checkpoints: &[(&str, &RoomCheckpoint)]) -> Result<()> {
        self.save_with_projection(checkpoints, None)
    }

    /// Atomically saves `checkpoints` and deletes `deleted_rooms` in a single SQLite transaction.
    pub fn save_and_delete_rooms(
        &mut self,
        checkpoints: &[(&str, &RoomCheckpoint)],
        deleted_rooms: &[&str],
    ) -> Result<()> {
        self.commit_with_source(checkpoints, &[], &[], deleted_rooms, None, None, true)
    }

    pub fn projection(&self, room: &str) -> Result<Option<FileProjection>> {
        let row = self.db.query_row(
            "SELECT path, job, expected, expected_version, pending FROM file_projection WHERE room = ?",
            [room],
            |row| {
                Ok((
                    row.get::<_, String>(0)?,
                    row.get::<_, String>(1)?,
                    row.get::<_, Option<String>>(2)?,
                    row.get::<_, Vec<u8>>(3)?,
                    row.get::<_, bool>(4)?,
                ))
            },
        ).optional()?;
        row.map(|(path, job, expected, expected_version, pending)| {
            Ok(FileProjection {
                room: room.to_owned(),
                path,
                job: uuid::Uuid::parse_str(&job)?,
                expected,
                expected_version,
                pending,
            })
        })
        .transpose()
    }

    pub fn record_session_baseline(
        &self,
        session_id: &str,
        path_key: &str,
        content_sha256: &str,
        updated_at_ms: i64,
    ) -> Result<()> {
        let existing: Option<(String, i64)> = self
            .db
            .prepare_cached(
                "SELECT content_sha256, updated_at_ms FROM session_read_baseline
                 WHERE session_id = ?1 AND path = ?2",
            )?
            .query_row(params![session_id, path_key], |row| {
                Ok((row.get::<_, String>(0)?, row.get::<_, i64>(1)?))
            })
            .optional()?;
        if existing
            .as_ref()
            .is_some_and(|(h, ts)| h == content_sha256 && *ts == updated_at_ms)
        {
            return Ok(());
        }
        self.db.execute(
            "INSERT INTO session_read_baseline (session_id, path, content_sha256, updated_at_ms)
             VALUES (?1, ?2, ?3, ?4)
             ON CONFLICT(session_id, path) DO UPDATE SET
                 content_sha256 = excluded.content_sha256,
                 updated_at_ms = excluded.updated_at_ms",
            params![session_id, path_key, content_sha256, updated_at_ms],
        )?;
        Ok(())
    }

    pub fn load_session_baseline(
        &self,
        session_id: &str,
        path_key: &str,
    ) -> Result<Option<String>> {
        Ok(self
            .db
            .query_row(
                "SELECT content_sha256 FROM session_read_baseline WHERE session_id = ?1 AND path = ?2",
                params![session_id, path_key],
                |row| row.get(0),
            )
            .optional()?)
    }

    pub fn delete_session_baseline(&self, session_id: &str, path_key: &str) -> Result<()> {
        self.db.execute(
            "DELETE FROM session_read_baseline WHERE session_id = ?1 AND path = ?2",
            params![session_id, path_key],
        )?;
        Ok(())
    }

    pub fn save_with_projection(
        &mut self,
        checkpoints: &[(&str, &RoomCheckpoint)],
        projection: Option<&FileProjection>,
    ) -> Result<()> {
        let slice = projection.map(std::slice::from_ref).unwrap_or(&[]);
        self.commit_with_source(checkpoints, slice, &[], &[], None, None, true)
    }

    pub fn save_with_projections(
        &mut self,
        checkpoints: &[(&str, &RoomCheckpoint)],
        projections: &[FileProjection],
    ) -> Result<()> {
        self.commit_with_source(checkpoints, projections, &[], &[], None, None, true)
    }

    pub fn reset_folder_projections(&mut self, folder_id: &[u8]) -> Result<()> {
        let transaction = self.db.transaction()?;
        transaction.execute("DELETE FROM file_projection", [])?;
        transaction.execute(
            "INSERT INTO peer_setting VALUES (?1, ?2)
             ON CONFLICT(name) DO UPDATE SET value = excluded.value",
            params!["projected-folder-id", folder_id],
        )?;
        transaction.commit()?;
        Ok(())
    }

    pub(crate) fn save_with_settings(
        &mut self,
        checkpoints: &[(&str, &RoomCheckpoint)],
        settings: &[(&str, &[u8])],
    ) -> Result<()> {
        self.commit_with_source(checkpoints, &[], settings, &[], None, None, true)
    }

    pub(crate) fn incarnation(&self) -> uuid::Uuid {
        self.incarnation
    }

    pub(crate) fn note_action_receipt(
        &self,
        document: uuid::Uuid,
        identity: &str,
    ) -> Result<Option<Vec<u8>>> {
        Ok(self
            .db
            .prepare_cached(
                "SELECT envelope FROM note_action_receipt WHERE document = ?1 AND identity = ?2",
            )?
            .query_row(params![document.to_string(), identity], |row| row.get(0))
            .optional()?)
    }

    pub(crate) fn save_with_note_action_receipt(
        &mut self,
        checkpoints: &[(&str, &RoomCheckpoint)],
        receipt: NoteActionReceiptWrite<'_>,
    ) -> Result<()> {
        self.commit_transaction(checkpoints, &[], &[], &[], None, None, true, Some(receipt))
    }

    #[allow(clippy::too_many_arguments)]
    fn commit_with_source(
        &mut self,
        checkpoints: &[(&str, &RoomCheckpoint)],
        projections: &[FileProjection],
        settings: &[(&str, &[u8])],
        deleted_rooms: &[&str],
        source: Option<EndpointId>,
        local_origin: Option<u64>,
        broadcast_change: bool,
    ) -> Result<()> {
        self.commit_transaction(
            checkpoints,
            projections,
            settings,
            deleted_rooms,
            source,
            local_origin,
            broadcast_change,
            None,
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn commit_transaction(
        &mut self,
        checkpoints: &[(&str, &RoomCheckpoint)],
        projections: &[FileProjection],
        settings: &[(&str, &[u8])],
        deleted_rooms: &[&str],
        source: Option<EndpointId>,
        local_origin: Option<u64>,
        broadcast_change: bool,
        receipt: Option<NoteActionReceiptWrite<'_>>,
    ) -> Result<()> {
        #[cfg(test)]
        let custom_registry = self.plugin_registry.clone();
        #[cfg(test)]
        let registry: &crate::plugins::PluginRegistry = custom_registry
            .as_deref()
            .unwrap_or_else(|| crate::plugins::PluginRegistry::compiled());
        #[cfg(not(test))]
        let registry = crate::plugins::PluginRegistry::compiled();
        let transaction = self.db.transaction()?;
        for (name, value) in settings {
            transaction.execute(
                "INSERT INTO peer_setting VALUES (?1, ?2)
                 ON CONFLICT(name) DO UPDATE SET value = excluded.value",
                params![name, value],
            )?;
        }
        if let Some(receipt) = receipt {
            transaction.execute(
                "INSERT INTO note_action_receipt (document, identity, envelope) VALUES (?1, ?2, ?3)",
                params![receipt.document.to_string(), receipt.identity, receipt.envelope],
            )?;
        }
        let mut catalog_written = false;
        let mut review_rooms = Vec::new();
        let mut presence_changes = Vec::new();
        let mut changed_sidecars = BTreeSet::new();
        let mut admission_changed = settings.iter().any(|(name, _)| *name == "has-group-roster");
        for (room, checkpoint) in checkpoints {
            let document = &checkpoint.document;
            let snapshot = document.export(ExportMode::Snapshot)?;
            let pending = document.export_pending_updates()?;
            let applied = document.oplog_vv();
            let applied_bytes = applied.encode();
            if let Some(coverage) = &checkpoint.confirmed_coverage {
                ensure!(
                    applied.includes_vv(coverage),
                    "confirmed coverage exceeds the local checkpoint"
                );
            }
            if *room == PEOPLE_ROOM {
                transaction.execute(
                    "INSERT OR IGNORE INTO peer_setting (name, value) VALUES ('has-group-roster', X'01')",
                    [],
                )?;
            }
            let sidecar = crate::plugins::note_data::parse_plugin_data_room(room);
            if matches!(*room, PEOPLE_ROOM | CATALOG_ROOM)
                || room.starts_with("note/")
                || sidecar.is_some()
            {
                let previous = transaction
                    .prepare_cached("SELECT applied_version FROM room_checkpoint WHERE room = ?1")?
                    .query_row([room], |row| row.get::<_, Vec<u8>>(0))
                    .optional()?;
                if previous.as_deref() != Some(applied_bytes.as_slice()) {
                    if room.starts_with("note/") {
                        review_rooms.push((*room).to_owned());
                        if previous.is_none() {
                            presence_changes.push(*room);
                        }
                    } else if let Some(note_id) = sidecar {
                        changed_sidecars.insert(note_id);
                    } else {
                        catalog_written |= *room == CATALOG_ROOM;
                        admission_changed = true;
                    }
                }
            }
            transaction.execute(
                "INSERT INTO room_checkpoint (room, snapshot, pending, applied_version, confirmed_coverage)
                 VALUES (?1, ?2, ?3, ?4, ?5)
                 ON CONFLICT(room) DO UPDATE SET
                     snapshot = excluded.snapshot,
                     pending = excluded.pending,
                     applied_version = excluded.applied_version,
                     confirmed_coverage = excluded.confirmed_coverage",
                params![
                    room,
                    snapshot,
                    pending,
                    applied_bytes,
                    checkpoint.confirmed_coverage.as_ref().map(VersionVector::encode)
                ],
            )?;
        }
        for room in deleted_rooms {
            let removed = transaction
                .prepare_cached("DELETE FROM room_checkpoint WHERE room = ?1")?
                .execute([room])?;
            if removed != 0 {
                if room.starts_with("note/") {
                    review_rooms.push((*room).to_owned());
                    presence_changes.push(room);
                } else if matches!(*room, PEOPLE_ROOM | CATALOG_ROOM) {
                    admission_changed = true;
                }
            }
            if let Some(note_id) = crate::plugins::note_data::parse_plugin_data_room(room) {
                if removed != 0 {
                    changed_sidecars.insert(note_id);
                }
                let note_room = crate::workspace::note_room(note_id);
                transaction
                    .prepare_cached(
                        "DELETE FROM search_property WHERE room = ?1 AND source != 'frontmatter'",
                    )?
                    .execute([&note_room])?;
                transaction
                    .prepare_cached("DELETE FROM search_plugin_indexed WHERE room = ?1")?
                    .execute([&note_room])?;
            }
        }
        // Keep search index and plugin sidecar storage atomically in sync:
        // process CATALOG_ROOM before note/<uuid> and plugin/<uuid> rooms.
        let mut plugin_data_catalog_pruned = false;
        if catalog_written {
            for (room, checkpoint) in checkpoints {
                if *room == CATALOG_ROOM {
                    search_index::sync_catalog_in_tx(&transaction, &checkpoint.document)?;
                    plugin_data_catalog_pruned |= prune_tombstoned_plugin_data_in_tx(
                        &transaction,
                        self.author,
                        &checkpoint.document,
                        source.is_none(),
                    )?;
                }
            }
            // Backfill `search_note` for any `note/<uuid>` checkpoints that arrived before
            // `CATALOG_ROOM` was saved (e.g. out-of-order P2P sync or separate saves).
            let unindexed_rooms: Vec<String> = {
                let mut stmt = transaction.prepare_cached(
                    "SELECT sc.room
                     FROM search_catalog sc
                     JOIN room_checkpoint rc ON rc.room = sc.room
                     LEFT JOIN search_note sn ON sn.room = sc.room
                     WHERE sn.room IS NULL",
                )?;
                let rows = stmt.query_map([], |row| row.get::<_, String>(0))?;
                rows.collect::<std::result::Result<Vec<_>, _>>()?
            };
            for room in unindexed_rooms {
                if checkpoints.iter().any(|(r, _)| *r == room) {
                    continue;
                }
                let cp = load_room_from_conn(&transaction, self.author, &room)?;
                let has_doc = !cp.document.oplog_vv().is_empty();
                search_index::index_note_in_tx(
                    &transaction,
                    registry,
                    &room,
                    &cp.document,
                    has_doc,
                )?;
            }
            // Independently backfill `plugin/<uuid>` rooms that arrived before `CATALOG_ROOM`
            // activated their note, without requiring `note/<uuid>` first and without
            // re-decoding already-indexed plugin rooms.
            let unindexed_plugin_rooms: Vec<(String, String)> = {
                let mut stmt = transaction.prepare_cached(
                    "SELECT sc.room, rc.room
                     FROM search_catalog sc
                     JOIN room_checkpoint rc ON rc.room = (?1 || substr(sc.room, ?2))
                     LEFT JOIN search_plugin_indexed spi ON spi.room = sc.room
                     WHERE spi.room IS NULL",
                )?;
                let rows = stmt.query_map(
                    params![
                        crate::plugins::note_data::PLUGIN_DATA_ROOM_PREFIX,
                        (crate::workspace::NOTE_ROOM_PREFIX.len() + 1) as i64,
                    ],
                    |row| Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?)),
                )?;
                rows.collect::<std::result::Result<Vec<_>, _>>()?
            };
            for (note_room, plugin_room) in unindexed_plugin_rooms {
                if checkpoints.iter().any(|(r, _)| *r == plugin_room) {
                    continue;
                }
                let Some(note_id) = crate::workspace::parse_note_room_uuid(&note_room) else {
                    continue;
                };
                let plugin_cp = load_room_from_conn(&transaction, self.author, &plugin_room)?;
                search_index::index_plugin_data_in_tx(
                    &transaction,
                    registry,
                    note_id,
                    &plugin_cp.document,
                )?;
            }
        }
        for (room, checkpoint) in checkpoints {
            if room.starts_with(crate::workspace::NOTE_ROOM_PREFIX) {
                let has_doc = !checkpoint.document.oplog_vv().is_empty();
                search_index::index_note_in_tx(
                    &transaction,
                    registry,
                    room,
                    &checkpoint.document,
                    has_doc,
                )?;
            } else if let Some(note_id) = crate::plugins::note_data::parse_plugin_data_room(room) {
                search_index::index_plugin_data_in_tx(
                    &transaction,
                    registry,
                    note_id,
                    &checkpoint.document,
                )?;
            }
        }
        for projection in projections {
            transaction.execute(
                "INSERT INTO file_projection (room, path, job, expected, expected_version, pending)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                 ON CONFLICT(room) DO UPDATE SET
                    path = excluded.path,
                    job = excluded.job,
                    expected = excluded.expected,
                    expected_version = excluded.expected_version,
                    pending = excluded.pending",
                params![
                    projection.room,
                    projection.path,
                    projection.job.to_string(),
                    projection.expected,
                    projection.expected_version,
                    projection.pending,
                ],
            )?;
        }
        for room in presence_changes {
            let bucket = transaction
                .prepare_cached("SELECT path_lower FROM search_catalog WHERE room = ?1")?
                .query_row([room], |row| row.get::<_, String>(0))
                .optional()?;
            if let Some(bucket) = bucket {
                review_rooms.push(format!("claim/{bucket}"));
            }
        }
        transaction.commit()?;
        if broadcast_change && (!checkpoints.is_empty() || plugin_data_catalog_pruned) {
            let mut recorded: Vec<String> = checkpoints
                .iter()
                .map(|(room, _)| (*room).to_owned())
                .collect();
            if plugin_data_catalog_pruned
                && !recorded
                    .iter()
                    .any(|room| room == crate::plugins::note_data::PLUGIN_DATA_ROOM)
            {
                recorded.push(crate::plugins::note_data::PLUGIN_DATA_ROOM.to_owned());
            }
            self.changes.record(recorded, source);
        }
        for note_id in changed_sidecars {
            self.plugin_changes.record(PluginChange {
                note_id,
                local_origin,
            });
        }
        if checkpoints
            .iter()
            .any(|(room, _)| matches!(*room, PEOPLE_ROOM | CATALOG_ROOM))
        {
            self.access.send_replace(());
        }
        if admission_changed {
            self.review_access
                .send_modify(|generation| *generation = generation.wrapping_add(1));
        }
        self.review_changes.record(review_rooms, source);
        Ok(())
    }

    pub fn ensure_search_index_populated(&mut self) -> Result<()> {
        if search_index::has_current_version(&self.db)? {
            return Ok(());
        }
        self.rebuild_search_index()
    }

    fn rebuild_search_index(&mut self) -> Result<()> {
        #[cfg(test)]
        let custom_registry = self.plugin_registry.clone();
        #[cfg(test)]
        let registry: &crate::plugins::PluginRegistry = custom_registry
            .as_deref()
            .unwrap_or_else(|| crate::plugins::PluginRegistry::compiled());
        #[cfg(not(test))]
        let registry = crate::plugins::PluginRegistry::compiled();

        let catalog_cp = self.load(CATALOG_ROOM)?;
        let mut rooms_to_index: Vec<(String, RoomCheckpoint, bool)> = Vec::new();
        {
            let tx = self.db.transaction()?;
            search_index::sync_catalog_in_tx(&tx, &catalog_cp.document)?;
            tx.commit()?;
        }
        let catalog_rooms: Vec<String> = {
            let mut stmt = self.db.prepare("SELECT room FROM search_catalog")?;
            let mapped = stmt
                .query_map([], |row| row.get::<_, String>(0))?
                .collect::<std::result::Result<Vec<_>, _>>()?;
            mapped
        };
        let mut active_note_ids: HashSet<uuid::Uuid> = HashSet::with_capacity(catalog_rooms.len());
        for room in catalog_rooms {
            if let Some(note_id) = crate::workspace::parse_note_room_uuid(&room) {
                active_note_ids.insert(note_id);
            }
            let has_doc = self.has_document(&room)?;
            let cp = self.load(&room)?;
            rooms_to_index.push((room, cp, has_doc));
        }
        let plugin_rooms: Vec<(uuid::Uuid, RoomCheckpoint)> = {
            let mut stmt = self
                .db
                .prepare("SELECT room FROM room_checkpoint WHERE room LIKE 'plugin/%'")?;
            let names: Vec<String> = stmt
                .query_map([], |row| row.get::<_, String>(0))?
                .collect::<std::result::Result<Vec<_>, _>>()?;
            drop(stmt);
            let mut loaded = Vec::new();
            for room in names {
                if let Some(note_id) = crate::plugins::note_data::parse_plugin_data_room(&room)
                    && active_note_ids.contains(&note_id)
                {
                    let cp = self.load(&room)?;
                    loaded.push((note_id, cp));
                }
            }
            loaded
        };
        let tx = self.db.transaction()?;
        tx.execute("DELETE FROM search_plugin_indexed", [])?;
        tx.execute(
            "DELETE FROM search_property WHERE source != 'frontmatter'",
            [],
        )?;
        for (room, cp, has_doc) in &rooms_to_index {
            search_index::index_note_in_tx(&tx, registry, room, &cp.document, *has_doc)?;
        }
        for (note_id, cp) in &plugin_rooms {
            search_index::index_plugin_data_in_tx(&tx, registry, *note_id, &cp.document)?;
        }
        tx.execute(
            "INSERT INTO peer_setting VALUES (?1, ?2)
             ON CONFLICT(name) DO UPDATE SET value = excluded.value",
            params![
                search_index::SEARCH_INDEX_VERSION_KEY,
                search_index::SEARCH_INDEX_VERSION
            ],
        )?;
        tx.commit()?;
        Ok(())
    }

    /// Finds the current admitted claim without looking outside its storage path bucket.
    pub(crate) fn live_claim_path(&self, document: uuid::Uuid) -> Result<Option<WorkspacePath>> {
        let room = crate::workspace::note_room(document);
        let identity: Option<(String, String)> = self
            .db
            .prepare_cached("SELECT path, path_lower FROM search_catalog WHERE room = ?1")?
            .query_row([&room], |row| Ok((row.get(0)?, row.get(1)?)))
            .optional()?;
        let Some((path, bucket)) = identity else {
            return Ok(None);
        };
        if self.claim_winner(&bucket)?.as_ref() != Some(&room) || !self.contains(&room)? {
            return Ok(None);
        }
        Ok(Some(WorkspacePath::parse(&path)?))
    }

    pub(crate) fn claim_winner(&self, bucket: &str) -> Result<Option<String>> {
        Ok(self
            .db
            .prepare_cached(
                "SELECT sc.room FROM search_catalog sc
             WHERE sc.path_lower = ?1
               AND (sc.is_draft = 0 OR EXISTS (
                   SELECT 1 FROM room_checkpoint rc WHERE rc.room = sc.room
               ))
             ORDER BY sc.is_draft, sc.room LIMIT 1",
            )?
            .query_row([bucket], |row| row.get(0))
            .optional()?)
    }

    pub(crate) fn applied_version_header(&self, room: &str) -> Result<Option<Vec<u8>>> {
        Ok(self
            .db
            .prepare_cached("SELECT applied_version FROM room_checkpoint WHERE room = ?1")?
            .query_row([room], |row| row.get(0))
            .optional()?)
    }

    pub fn file_catalog(&mut self) -> Result<FileCatalog> {
        self.ensure_search_index_populated()?;
        FileCatalog::capture(&self.db, self.author)
    }

    pub fn read_view_definition(
        &self,
        catalog: &FileCatalog,
        raw: &str,
    ) -> Result<Option<crate::view_definition::ViewDefinition>> {
        use crate::view_definition::ViewDefinition;
        let root = WorkspacePath::parse("home.md")?;
        let Some(entry) = catalog
            .resolver()
            .resolve_note_link(raw, &root)
            .and_then(|path| catalog.exact(&path))
        else {
            return Ok(None);
        };
        let document = self.load(&entry.room)?.document;
        let directory = catalog
            .resolver()
            .logical_for_storage(&entry.path)
            .parent()
            .unwrap_or_else(LogicalPath::root);
        Ok(Some(ViewDefinition {
            path: entry.path.as_str().to_owned(),
            requested_path: raw.trim().to_owned(),
            directory: directory.as_str().to_owned(),
            text: document.get_text("content").to_string(),
        }))
    }

    /// Returns the winning room and storage path for each published canonical path.
    pub fn search_catalog_winners(&mut self) -> Result<Vec<(String, String)>> {
        self.ensure_search_index_populated()?;
        let mut statement = self.db.prepare_cached(
            "SELECT room, path FROM (
                 SELECT room, path,
                        ROW_NUMBER() OVER (PARTITION BY path_lower ORDER BY is_draft ASC, room ASC) AS rn
                 FROM search_catalog
                 WHERE is_draft = 0
             )
             WHERE rn = 1
             ORDER BY room ASC",
        )?;
        let rows = statement.query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?;
        rows.collect::<std::result::Result<Vec<_>, _>>()
            .map_err(Into::into)
    }
    pub fn checklist_link_candidates(&mut self) -> Result<Vec<(String, String)>> {
        self.ensure_search_index_populated()?;
        search_index::checklist_link_candidates(&self.db)
    }
}

/// Removes `plugin/<note_id>` checkpoints and (for local catalog writes) `PLUGIN_DATA_ROOM`
/// entries belonging to permanently tombstoned notes inside the same SQLite transaction.
/// Returns `true` if `PLUGIN_DATA_ROOM` was modified and should be pushed to peers.
fn prune_tombstoned_plugin_data_in_tx(
    tx: &Transaction<'_>,
    author: u64,
    catalog_doc: &LoroDoc,
    prune_plugin_catalog: bool,
) -> Result<bool> {
    use crate::plugins::note_data::{
        PLUGIN_DATA_ROOM, PluginDataCatalog, parse_plugin_data_room, plugin_data_room,
    };

    let has_plugin_state: bool = tx
        .prepare_cached(
            "SELECT EXISTS(
                SELECT 1 FROM room_checkpoint
                WHERE room = ?1 OR room LIKE 'plugin/%'
            )",
        )?
        .query_row([PLUGIN_DATA_ROOM], |row| row.get(0))?;
    if !has_plugin_state {
        return Ok(false);
    }

    let LoroValue::Map(tombstones) = catalog_doc.get_map("tombstones").get_deep_value() else {
        return Ok(false);
    };
    if tombstones.is_empty() {
        return Ok(false);
    }

    let is_tombstoned = |note_id: uuid::Uuid| {
        matches!(
            tombstones.get(&note_id.to_string()),
            Some(LoroValue::Bool(true))
        )
    };

    let mut dead_ids: Vec<uuid::Uuid> = Vec::new();
    {
        let mut stmt =
            tx.prepare_cached("SELECT room FROM room_checkpoint WHERE room LIKE 'plugin/%'")?;
        let rows = stmt.query_map([], |row| row.get::<_, String>(0))?;
        for row in rows {
            let room = row?;
            if let Some(note_id) = parse_plugin_data_room(&room)
                && is_tombstoned(note_id)
            {
                dead_ids.push(note_id);
            }
        }
    }

    let mut plugin_catalog_changed = false;
    if prune_plugin_catalog {
        let has_plugin_catalog: bool = tx
            .prepare_cached("SELECT EXISTS(SELECT 1 FROM room_checkpoint WHERE room = ?1)")?
            .query_row([PLUGIN_DATA_ROOM], |row| row.get(0))?;
        if has_plugin_catalog {
            let plugin_catalog = load_room_from_conn(tx, author, PLUGIN_DATA_ROOM)?;
            for note_id in PluginDataCatalog::active_note_ids(&plugin_catalog.document) {
                if is_tombstoned(note_id) {
                    if PluginDataCatalog::remove(&plugin_catalog.document, note_id)? {
                        plugin_catalog_changed = true;
                    }
                    if !dead_ids.contains(&note_id) {
                        dead_ids.push(note_id);
                    }
                }
            }
            if plugin_catalog_changed {
                let snapshot = plugin_catalog.document.export(ExportMode::Snapshot)?;
                let pending = plugin_catalog.document.export_pending_updates()?;
                let applied = plugin_catalog.document.oplog_vv();
                let applied_bytes = applied.encode();
                tx.execute(
                    "INSERT INTO room_checkpoint (room, snapshot, pending, applied_version, confirmed_coverage)
                     VALUES (?1, ?2, ?3, ?4, ?5)
                     ON CONFLICT(room) DO UPDATE SET
                         snapshot = excluded.snapshot,
                         pending = excluded.pending,
                         applied_version = excluded.applied_version,
                         confirmed_coverage = excluded.confirmed_coverage",
                    params![
                        PLUGIN_DATA_ROOM,
                        snapshot,
                        pending,
                        applied_bytes,
                        plugin_catalog
                            .confirmed_coverage
                            .as_ref()
                            .map(VersionVector::encode)
                    ],
                )?;
            }
        }
    }

    if !dead_ids.is_empty() {
        let mut del_room = tx.prepare_cached("DELETE FROM room_checkpoint WHERE room = ?1")?;
        let mut del_prop = tx.prepare_cached(
            "DELETE FROM search_property WHERE room = ?1 AND source != 'frontmatter'",
        )?;
        let mut del_indexed =
            tx.prepare_cached("DELETE FROM search_plugin_indexed WHERE room = ?1")?;
        for note_id in dead_ids {
            let note_room = crate::workspace::note_room(note_id);
            del_room.execute([plugin_data_room(note_id)])?;
            tx.prepare_cached("DELETE FROM note_action_receipt WHERE document = ?1")?
                .execute([note_id.to_string()])?;
            del_prop.execute([&note_room])?;
            del_indexed.execute([&note_room])?;
        }
    }

    Ok(plugin_catalog_changed)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn live_claim_path_matches_catalog_for_case_collisions_and_empty_checkpoints() {
        let temp = tempfile::tempdir().unwrap();
        let mut store = CheckpointStore::open(&temp.path().join("claims.sqlite")).unwrap();
        store.ensure_search_index_populated().unwrap();
        let first = uuid::Uuid::from_u128(1);
        let second = uuid::Uuid::from_u128(2);
        let committed = uuid::Uuid::from_u128(3);
        let first_room = crate::workspace::note_room(first);
        let second_room = crate::workspace::note_room(second);
        let committed_room = crate::workspace::note_room(committed);
        let first_path = WorkspacePath::parse("Notes/Plan.md").unwrap();
        let second_path = WorkspacePath::parse("notes/PLAN.md").unwrap();
        let second_cp = store.load(&second_room).unwrap();
        crate::workspace::write_note_content(&second_cp.document, "Plan").unwrap();
        store.save(&second_room, &second_cp).unwrap();
        for (room, path) in [(&first_room, &first_path), (&second_room, &second_path)] {
            store
                .db
                .execute(
                    "INSERT INTO search_catalog (room, path, path_lower, is_draft)
                 VALUES (?1, ?2, ?3, 1)",
                    params![room, path.as_str(), path.comparison_key()],
                )
                .unwrap();
        }

        let assert_draft_winner = |store: &CheckpointStore, expected: uuid::Uuid| {
            let catalog = FileCatalog::capture(&store.db, store.author).unwrap();
            for id in [first, second] {
                let scoped = store.live_claim_path(id).unwrap();
                assert_eq!(
                    scoped.as_ref(),
                    catalog.draft_for(id).map(|draft| &draft.path)
                );
                assert_eq!(scoped.is_some(), id == expected);
            }
        };
        assert_draft_winner(&store, second);
        // An empty checkpoint is eligible, just like a checkpoint that contains text.
        let empty_snapshot = LoroDoc::new().export(loro::ExportMode::Snapshot).unwrap();
        store.db.execute(
            "INSERT INTO room_checkpoint (room, snapshot, pending, applied_version, confirmed_coverage)
             VALUES (?1, ?2, NULL, ?3, NULL)",
            params![first_room, empty_snapshot, VersionVector::default().encode()],
        ).unwrap();
        assert_draft_winner(&store, first);
        store
            .db
            .execute("DELETE FROM room_checkpoint WHERE room = ?1", [&first_room])
            .unwrap();
        assert_draft_winner(&store, second);

        store
            .db
            .execute(
                "INSERT INTO search_catalog (room, path, path_lower, is_draft)
             VALUES (?1, ?2, ?3, 0)",
                params![
                    committed_room,
                    first_path.as_str(),
                    first_path.comparison_key()
                ],
            )
            .unwrap();
        let catalog = FileCatalog::capture(&store.db, store.author).unwrap();
        assert_eq!(
            catalog.winning_claim_at(&second_path).unwrap().document,
            committed
        );
        assert!(store.live_claim_path(first).unwrap().is_none());
        assert!(store.live_claim_path(second).unwrap().is_none());
        assert!(store.live_claim_path(committed).unwrap().is_none());
    }

    #[test]
    fn bounded_ring_handles_u64_max_wraparound_and_after_seq_ahead_of_next_seq() {
        let ring = BoundedRing::new(4);

        // Empty ring: after_seq == 0 is empty, after_seq > next_seq overflows.
        assert_eq!(
            ring.since(0),
            RingDelta::Entries {
                next_seq: 0,
                entries: vec![],
            }
        );
        assert_eq!(ring.since(5), RingDelta::Overflow { next_seq: 0 });

        // Normal recording + after_seq ahead of next_seq -> Overflow.
        ring.record("a");
        ring.record("b");
        assert_eq!(
            ring.since(0),
            RingDelta::Entries {
                next_seq: 2,
                entries: vec!["a", "b"],
            }
        );
        assert_eq!(ring.since(3), RingDelta::Overflow { next_seq: 2 });

        // Wraparound across u64::MAX -> 0 -> 1.
        ring.set_seq_for_test(u64::MAX - 1);
        assert_eq!(ring.record("x"), Some(u64::MAX));
        assert_eq!(ring.record("y"), Some(0));
        assert_eq!(ring.record("z"), Some(1));
        assert_eq!(
            ring.since(u64::MAX - 1),
            RingDelta::Entries {
                next_seq: 1,
                entries: vec!["x", "y", "z"],
            }
        );
        assert_eq!(
            ring.since(u64::MAX),
            RingDelta::Entries {
                next_seq: 1,
                entries: vec!["y", "z"],
            }
        );
        assert_eq!(
            ring.since(0),
            RingDelta::Entries {
                next_seq: 1,
                entries: vec!["z"],
            }
        );
        assert_eq!(
            ring.since(1),
            RingDelta::Entries {
                next_seq: 1,
                entries: vec![],
            }
        );
        // Too old across wraparound boundary -> Overflow.
        assert_eq!(
            ring.since(u64::MAX - 2),
            RingDelta::Overflow { next_seq: 1 }
        );
        // Ahead of next_seq after wraparound -> Overflow.
        assert_eq!(ring.since(2), RingDelta::Overflow { next_seq: 1 });
    }

    #[test]
    fn room_change_log_has_remote_change_since_treats_after_seq_ahead_and_wraparound_safely() {
        let log = RoomChangeLog::default();
        let peer = iroh::SecretKey::from_bytes(&[3u8; 32]).public();

        // after_seq > next_seq must report overflow (true), never false.
        assert!(!log.has_remote_change_since(0, "note/a"));
        assert!(log.has_remote_change_since(99, "note/a"));

        // Wraparound across u64::MAX -> 0 -> 1.
        log.ring.set_seq_for_test(u64::MAX - 1);
        log.record(vec!["note/local".to_string()], None);
        log.record(vec!["note/remote".to_string()], Some(peer));
        assert!(!log.has_remote_change_since(u64::MAX - 1, "note/local"));
        assert!(log.has_remote_change_since(u64::MAX - 1, "note/remote"));
        assert!(log.has_remote_change_since(u64::MAX, "note/remote"));
        assert!(!log.has_remote_change_since(0, "note/remote"));
        // Too old or ahead across wraparound -> true (unknown provenance / overflow).
        assert!(log.has_remote_change_since(u64::MAX - 2, "note/local"));
        assert!(log.has_remote_change_since(1, "note/local"));
    }
}
