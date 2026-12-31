#[cfg(test)]
use std::sync::Arc;
use std::{
    collections::{HashMap, HashSet},
    path::Path,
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
    workspace::{CATALOG_ROOM, SETTINGS_ROOM},
    workspace_path::WorkspacePath,
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct StoreMeta {
    pub commit_seq: u64,
    pub catalog_seq: u64,
    pub metadata_seq: u64,
}

/// Waits on `commit_tx` without acquiring the store mutex until `metadata_seq`
/// advances past `*last_metadata_seq`. Returns `false` if the store closed.
pub async fn wait_for_metadata_change(
    rx: &mut watch::Receiver<StoreMeta>,
    last_metadata_seq: &mut u64,
) -> bool {
    let current = rx.borrow_and_update().metadata_seq;
    if current != *last_metadata_seq {
        *last_metadata_seq = current;
        return true;
    }
    loop {
        if rx.changed().await.is_err() {
            return false;
        }
        let current = rx.borrow_and_update().metadata_seq;
        if current != *last_metadata_seq {
            *last_metadata_seq = current;
            return true;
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
    if room.starts_with("note/") {
        crate::workspace::perf_counters::inc_note_room_loads();
    }
    let record = db
        .prepare_cached(
            "SELECT snapshot, pending, applied_version
             FROM room_checkpoint WHERE room = ?",
        )?
        .query_row([room], |row| {
            Ok((
                row.get::<_, Vec<u8>>(0)?,
                row.get::<_, Option<Vec<u8>>>(1)?,
                row.get::<_, Vec<u8>>(2)?,
            ))
        })
        .optional()?;
    let document = LoroDoc::new();
    document.set_peer_id(author)?;
    document.set_record_timestamp(true);
    document.set_change_merge_interval(30);
    let applied_bytes = if let Some((snapshot, pending, applied_version)) = record {
        document.import(&snapshot)?;
        ensure!(
            document.oplog_vv() == VersionVector::decode(&applied_version)?,
            "checkpoint version does not match snapshot"
        );
        if let Some(pending) = pending {
            document.import(&pending)?;
        }
        Some(applied_version)
    } else {
        None
    };
    Ok((RoomCheckpoint { document }, applied_bytes))
}

fn load_room_from_conn(db: &Connection, author: u64, room: &str) -> Result<RoomCheckpoint> {
    Ok(load_room_with_version_from_conn(db, author, room)?.0)
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LocalDraft {
    pub path: String,
    pub markdown: String,
    pub updated_at_ms: i64,
}

fn search_catalog_entries_from_conn(db: &Connection) -> Result<Vec<(String, String)>> {
    let mut statement =
        db.prepare_cached("SELECT room, path FROM search_catalog ORDER BY room ASC")?;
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
    archived_roots: HashMap<String, WorkspacePath>,
    winners: HashMap<String, crate::workspace::CatalogEntry>,
    claim_paths: HashMap<uuid::Uuid, String>,
}

pub struct CatalogNote {
    pub room: String,
    pub path: WorkspacePath,
    pub timestamps: Option<(i64, i64)>,
}

impl FileCatalog {
    fn capture(db: &Connection, author: u64) -> Result<Self> {
        let mut stmt = db.prepare_cached(
            "SELECT sc.room, sc.path, rc.room IS NOT NULL, sn.is_directly_archived,
                    sn.created_at_ms, sn.updated_at_ms
             FROM search_catalog sc
             LEFT JOIN room_checkpoint rc ON rc.room = sc.room
             LEFT JOIN search_note sn ON sn.room = sc.room
             ORDER BY sc.room ASC",
        )?;
        let rows = stmt.query_map([], |row| {
            Ok((
                row.get::<_, String>(0)?,
                row.get::<_, String>(1)?,
                row.get::<_, bool>(2)?,
                row.get::<_, Option<bool>>(3)?,
                row.get::<_, Option<i64>>(4)?
                    .zip(row.get::<_, Option<i64>>(5)?)
                    .filter(|(created, _)| *created > 0),
            ))
        })?;

        let mut paths = Vec::new();
        let mut notes = Vec::new();
        let mut direct_archives = Vec::new();
        let mut winners = HashMap::new();
        let mut claim_paths = HashMap::new();
        for row in rows {
            let (room, raw_path, exists, directly_archived, timestamps) = row?;
            let path = WorkspacePath::parse(&raw_path)?;
            let room_id = room
                .strip_prefix("note/")
                .context("invalid note room in file catalog")?;
            let document = uuid::Uuid::parse_str(room_id)?;
            let key = path.comparison_key();
            claim_paths.insert(document, key.clone());
            if winners.contains_key(&key) {
                continue;
            }
            winners.insert(
                key,
                crate::workspace::CatalogEntry {
                    document,
                    path: path.clone(),
                },
            );
            paths.push(path.clone());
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
                    timestamps,
                });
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
            .map(|(index, note)| (note.path.comparison_key(), index))
            .collect();
        Ok(Self {
            resolver,
            paths,
            notes,
            by_path,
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
            .filter(|note| !self.is_archived(&note.path))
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

    pub fn read_indexed_note_content(
        &self,
        room: &str,
    ) -> Result<Option<search_index::IndexedNoteContent>> {
        search_index::read_indexed_note_content(self.tx, room)
    }

    pub fn read_note_markdown(&self, room: &str) -> Result<Option<String>> {
        if let Some(markdown) = search_index::read_note_markdown(self.tx, room)? {
            return Ok(Some(markdown));
        }
        if !self.contains(room)? {
            return Ok(None);
        }
        let cp = self.load(room)?;
        Ok(Some(crate::workspace::read_note_content(&cp.document)))
    }

    pub fn read_notes_markdown_for_rooms(
        &self,
        rooms: &[&str],
    ) -> Result<HashMap<String, search_index::IndexedNoteContent>> {
        search_index::read_notes_markdown_for_rooms(self.tx, rooms)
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

pub struct CheckpointStore {
    db: Connection,
    author: u64,
    incarnation: uuid::Uuid,
    pub(crate) running_note_actions: std::collections::HashSet<String>,
    commit_tx: watch::Sender<StoreMeta>,
    blobs: crate::blobs::LocalBlobStore,
    scoped_local_origin: Option<u64>,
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
        winners_only: bool,
    ) -> Result<Vec<search_index::IndexedPluginProperty>>;
    fn read_all_indexed_plugin_properties(
        &self,
    ) -> Result<Vec<search_index::IndexedPluginProperty>>;
    fn read_indexed_note_content(
        &self,
        room: &str,
    ) -> Result<Option<search_index::IndexedNoteContent>>;
    fn read_note_markdown(&self, room: &str) -> Result<Option<String>>;
    fn read_notes_markdown_for_rooms(
        &self,
        rooms: &[&str],
    ) -> Result<HashMap<String, search_index::IndexedNoteContent>>;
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
        winners_only: bool,
    ) -> Result<Vec<search_index::IndexedPluginProperty>> {
        search_index::read_indexed_plugin_properties_for_rooms(&self.tx, rooms, winners_only)
    }

    fn read_all_indexed_plugin_properties(
        &self,
    ) -> Result<Vec<search_index::IndexedPluginProperty>> {
        search_index::read_all_indexed_plugin_properties(&self.tx)
    }

    fn read_indexed_note_content(
        &self,
        room: &str,
    ) -> Result<Option<search_index::IndexedNoteContent>> {
        Self::read_indexed_note_content(self, room)
    }

    fn read_note_markdown(&self, room: &str) -> Result<Option<String>> {
        Self::read_note_markdown(self, room)
    }

    fn read_notes_markdown_for_rooms(
        &self,
        rooms: &[&str],
    ) -> Result<HashMap<String, search_index::IndexedNoteContent>> {
        Self::read_notes_markdown_for_rooms(self, rooms)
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
        winners_only: bool,
    ) -> Result<Vec<search_index::IndexedPluginProperty>> {
        search_index::read_indexed_plugin_properties_for_rooms(&self.db, rooms, winners_only)
    }

    fn read_all_indexed_plugin_properties(
        &self,
    ) -> Result<Vec<search_index::IndexedPluginProperty>> {
        search_index::read_all_indexed_plugin_properties(&self.db)
    }

    fn read_indexed_note_content(
        &self,
        room: &str,
    ) -> Result<Option<search_index::IndexedNoteContent>> {
        Self::read_indexed_note_content(self, room)
    }

    fn read_note_markdown(&self, room: &str) -> Result<Option<String>> {
        Self::read_note_markdown(self, room)
    }

    fn read_notes_markdown_for_rooms(
        &self,
        rooms: &[&str],
    ) -> Result<HashMap<String, search_index::IndexedNoteContent>> {
        Self::read_notes_markdown_for_rooms(self, rooms)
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
        winners_only: bool,
    ) -> Result<Vec<search_index::IndexedPluginProperty>> {
        search_index::read_indexed_plugin_properties_for_rooms(&self.db, rooms, winners_only)
    }

    fn read_all_indexed_plugin_properties(
        &self,
    ) -> Result<Vec<search_index::IndexedPluginProperty>> {
        search_index::read_all_indexed_plugin_properties(&self.db)
    }

    fn read_indexed_note_content(
        &self,
        room: &str,
    ) -> Result<Option<search_index::IndexedNoteContent>> {
        CheckpointStore::read_indexed_note_content(self, room)
    }

    fn read_note_markdown(&self, room: &str) -> Result<Option<String>> {
        CheckpointStore::read_note_markdown(self, room)
    }

    fn read_notes_markdown_for_rooms(
        &self,
        rooms: &[&str],
    ) -> Result<HashMap<String, search_index::IndexedNoteContent>> {
        CheckpointStore::read_notes_markdown_for_rooms(self, rooms)
    }
}

pub trait RoomStore {
    fn load_room(&mut self, room: &str) -> Result<RoomCheckpoint>;
    fn persist_room(&mut self, room: &str, checkpoint: &RoomCheckpoint) -> Result<()>;
    fn room_exists(&self, room: &str) -> Result<bool>;
}

impl RoomStore for CheckpointStore {
    fn load_room(&mut self, room: &str) -> Result<RoomCheckpoint> {
        self.load(room)
    }

    fn persist_room(&mut self, room: &str, checkpoint: &RoomCheckpoint) -> Result<()> {
        self.save(room, checkpoint)
    }

    fn room_exists(&self, room: &str) -> Result<bool> {
        self.contains(room)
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
             PRAGMA synchronous = NORMAL;
             CREATE TABLE IF NOT EXISTS store_meta (
                 singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                 commit_seq INTEGER NOT NULL DEFAULT 0,
                 catalog_seq INTEGER NOT NULL DEFAULT 0,
                 metadata_seq INTEGER NOT NULL DEFAULT 0
             ) STRICT;
             INSERT OR IGNORE INTO store_meta (singleton, commit_seq, catalog_seq, metadata_seq)
                 VALUES (1, 0, 0, 0);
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
             CREATE TABLE IF NOT EXISTS room_checkpoint (
                 room TEXT PRIMARY KEY NOT NULL,
                 snapshot BLOB NOT NULL,
                 pending BLOB,
                 applied_version BLOB NOT NULL,
                 confirmed_coverage BLOB,
                 updated_seq INTEGER NOT NULL DEFAULT 0,
                 last_remote_seq INTEGER NOT NULL DEFAULT 0,
                 last_peer TEXT,
                 last_origin INTEGER
             ) STRICT;
             CREATE TABLE IF NOT EXISTS room_deleted (
                 room TEXT PRIMARY KEY NOT NULL,
                 deleted_seq INTEGER NOT NULL
             ) STRICT;
             CREATE INDEX IF NOT EXISTS idx_room_deleted_seq ON room_deleted (deleted_seq);
             CREATE TABLE IF NOT EXISTS room_commit_log (
                 seq INTEGER NOT NULL,
                 room TEXT NOT NULL,
                 peer TEXT,
                 origin INTEGER,
                 PRIMARY KEY (seq, room)
             ) STRICT;
             CREATE INDEX IF NOT EXISTS idx_room_commit_log_room_seq
                 ON room_commit_log (room, seq);
             CREATE TABLE IF NOT EXISTS file_projection (
                 room TEXT PRIMARY KEY NOT NULL,
                 path TEXT NOT NULL,
                 job TEXT NOT NULL,
                 expected TEXT,
                 expected_version BLOB NOT NULL,
                 pending INTEGER NOT NULL CHECK (pending IN (0, 1))
             ) STRICT;
             CREATE TABLE IF NOT EXISTS local_drafts (
                 path TEXT PRIMARY KEY NOT NULL,
                 path_lower TEXT NOT NULL,
                 markdown TEXT NOT NULL,
                 updated_at_ms INTEGER NOT NULL
             ) STRICT;
             CREATE INDEX IF NOT EXISTS idx_local_drafts_path_lower
                 ON local_drafts (path_lower);",
        )?;
        migrate_room_checkpoint_columns(&db)?;
        db.execute_batch(
            "CREATE INDEX IF NOT EXISTS idx_room_checkpoint_updated_seq
                 ON room_checkpoint (updated_seq);",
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
        let (initial_commit_seq, initial_catalog_seq, initial_metadata_seq): (i64, i64, i64) = db
            .query_row(
            "SELECT commit_seq, catalog_seq, metadata_seq FROM store_meta WHERE singleton = 1",
            [],
            |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
        )?;
        let initial_meta = StoreMeta {
            commit_seq: initial_commit_seq.max(0) as u64,
            catalog_seq: initial_catalog_seq.max(0) as u64,
            metadata_seq: initial_metadata_seq.max(0) as u64,
        };
        let blobs = crate::blobs::LocalBlobStore::for_state_path(path);
        let store = Self {
            db,
            author,
            incarnation: uuid::Uuid::new_v4(),
            running_note_actions: Default::default(),
            commit_tx: watch::Sender::new(initial_meta),
            blobs,
            scoped_local_origin: None,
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
        winners_only: bool,
    ) -> Result<Vec<search_index::IndexedPluginProperty>> {
        self.ensure_search_index_populated()?;
        search_index::read_indexed_plugin_properties_for_rooms(&self.db, rooms, winners_only)
    }

    pub fn read_all_indexed_plugin_properties(
        &mut self,
    ) -> Result<Vec<search_index::IndexedPluginProperty>> {
        self.ensure_search_index_populated()?;
        search_index::read_all_indexed_plugin_properties(&self.db)
    }

    pub fn save_draft(
        &self,
        path: &WorkspacePath,
        markdown: &str,
        updated_at_ms: i64,
    ) -> Result<LocalDraft> {
        let path_lower = path.comparison_key();
        self.db.execute(
            "DELETE FROM local_drafts WHERE path_lower = ?1 AND path != ?2",
            params![&path_lower, path.as_str()],
        )?;
        self.db.execute(
            "INSERT INTO local_drafts (path, path_lower, markdown, updated_at_ms)
             VALUES (?1, ?2, ?3, ?4)
             ON CONFLICT(path) DO UPDATE SET
                 path_lower = excluded.path_lower,
                 markdown = excluded.markdown,
                 updated_at_ms = excluded.updated_at_ms",
            params![path.as_str(), &path_lower, markdown, updated_at_ms],
        )?;
        Ok(LocalDraft {
            path: path.as_str().to_owned(),
            markdown: markdown.to_owned(),
            updated_at_ms,
        })
    }

    pub fn read_draft(&self, path: &WorkspacePath) -> Result<Option<LocalDraft>> {
        let path_lower = path.comparison_key();
        self.db
            .prepare_cached(
                "SELECT path, markdown, updated_at_ms
                 FROM local_drafts
                 WHERE path_lower = ?1
                 ORDER BY path ASC
                 LIMIT 1",
            )?
            .query_row([&path_lower], |row| {
                Ok(LocalDraft {
                    path: row.get(0)?,
                    markdown: row.get(1)?,
                    updated_at_ms: row.get(2)?,
                })
            })
            .optional()
            .map_err(Into::into)
    }

    pub fn list_drafts(&self) -> Result<Vec<LocalDraft>> {
        let mut stmt = self.db.prepare_cached(
            "SELECT path, markdown, updated_at_ms
             FROM local_drafts
             ORDER BY path_lower ASC, path ASC",
        )?;
        let rows = stmt.query_map([], |row| {
            Ok(LocalDraft {
                path: row.get(0)?,
                markdown: row.get(1)?,
                updated_at_ms: row.get(2)?,
            })
        })?;
        rows.collect::<std::result::Result<Vec<_>, _>>()
            .map_err(Into::into)
    }

    pub fn discard_draft(&self, path: &WorkspacePath) -> Result<bool> {
        let deleted = self.db.execute(
            "DELETE FROM local_drafts WHERE path_lower = ?1",
            [path.comparison_key()],
        )?;
        Ok(deleted > 0)
    }

    /// Moves any local-only drafts whose `path_lower` collides with `claimed_keys`
    /// to non-colliding paths in the same directory so published writes/moves never
    /// shadow or vanish in-progress local drafts.
    pub fn evict_colliding_local_drafts(&self, claimed_keys: &HashSet<String>) -> Result<bool> {
        if claimed_keys.is_empty() {
            return Ok(false);
        }
        let drafts = self.list_drafts()?;
        let colliding: Vec<LocalDraft> = drafts
            .iter()
            .filter(|draft| {
                WorkspacePath::parse(&draft.path)
                    .ok()
                    .is_some_and(|wp| claimed_keys.contains(&wp.comparison_key()))
            })
            .cloned()
            .collect();
        if colliding.is_empty() {
            return Ok(false);
        }
        let mut used: HashSet<String> = claimed_keys.clone();
        for draft in &drafts {
            if let Ok(wp) = WorkspacePath::parse(&draft.path) {
                used.insert(wp.comparison_key());
            }
        }
        for (_, published_path) in search_catalog_entries_from_conn(&self.db)? {
            if let Ok(wp) = WorkspacePath::parse(&published_path) {
                used.insert(wp.comparison_key());
            }
        }
        for draft in colliding {
            let old_wp = WorkspacePath::parse(&draft.path)?;
            let dir = old_wp.parent_dir();
            let stem = old_wp
                .as_str()
                .rsplit('/')
                .next()
                .unwrap_or("note")
                .strip_suffix(".md")
                .unwrap_or("note");
            let moved = WorkspacePath::parse_normalized(
                &crate::workspace_path::select_note_storage_path(dir, stem, &used),
            )?;
            used.insert(moved.comparison_key());
            self.db.execute(
                "UPDATE local_drafts SET path = ?1, path_lower = ?2 WHERE path = ?3",
                params![moved.as_str(), moved.comparison_key(), &draft.path],
            )?;
        }
        Ok(true)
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

    pub fn subscribe_commits(&self) -> watch::Receiver<StoreMeta> {
        self.commit_tx.subscribe()
    }

    pub(crate) fn connection(&self) -> &Connection {
        &self.db
    }

    pub fn commit_seq(&self) -> u64 {
        self.commit_tx.borrow().commit_seq
    }

    pub fn store_meta(&self) -> Result<StoreMeta> {
        let (commit_seq, catalog_seq, metadata_seq): (i64, i64, i64) = self
            .db
            .prepare_cached(
                "SELECT commit_seq, catalog_seq, metadata_seq FROM store_meta WHERE singleton = 1",
            )?
            .query_row([], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)))?;
        Ok(StoreMeta {
            commit_seq: commit_seq.max(0) as u64,
            catalog_seq: catalog_seq.max(0) as u64,
            metadata_seq: metadata_seq.max(0) as u64,
        })
    }

    pub fn changed_rooms_since(
        &self,
        after_seq: u64,
        exclude_peer: Option<EndpointId>,
    ) -> Result<(u64, Vec<String>)> {
        let current_seq = self.commit_seq();
        if current_seq <= after_seq {
            return Ok((current_seq, Vec::new()));
        }
        let exclude = exclude_peer.map(|peer| peer.to_string());
        let mut stmt = self.db.prepare_cached(
            "SELECT DISTINCT room FROM room_commit_log
             WHERE seq > ?1
               AND (?2 IS NULL OR peer IS NULL OR peer != ?2)",
        )?;
        let rows = stmt.query_map(params![after_seq as i64, exclude.as_deref()], |row| {
            row.get::<_, String>(0)
        })?;
        let mut rooms: Vec<String> = rows.collect::<std::result::Result<Vec<_>, _>>()?;
        rooms.sort_by_key(|room| (room_sync_order(room), room.clone()));
        Ok((current_seq, rooms))
    }

    pub fn has_remote_change_since(&self, after_seq: u64, room: &str) -> Result<bool> {
        Ok(self
            .db
            .prepare_cached(
                "SELECT EXISTS(
                    SELECT 1 FROM room_checkpoint WHERE room = ?1 AND last_remote_seq > ?2
                 )",
            )?
            .query_row(params![room, after_seq as i64], |row| row.get(0))?)
    }

    pub fn changed_plugin_notes_since(
        &self,
        after_seq: u64,
        exclude_origin: Option<u64>,
    ) -> Result<(u64, Vec<uuid::Uuid>)> {
        let current_seq = self.commit_seq();
        if current_seq <= after_seq {
            return Ok((current_seq, Vec::new()));
        }
        let origin_i64 = exclude_origin.map(|v| v as i64);
        let mut stmt = self.db.prepare_cached(
            "SELECT DISTINCT room FROM room_commit_log
             WHERE seq > ?1
               AND room LIKE 'plugin/%'
               AND (?2 IS NULL OR origin IS NULL OR origin != ?2)",
        )?;
        let rows = stmt.query_map(params![after_seq as i64, origin_i64], |row| {
            row.get::<_, String>(0)
        })?;
        let mut notes = Vec::new();
        for row in rows {
            let room = row?;
            if let Some(note_id) = crate::plugins::note_data::parse_plugin_data_room(&room) {
                notes.push(note_id);
            }
        }
        Ok((current_seq, notes))
    }

    pub fn has_external_workspace_commit_since(
        &self,
        after_seq: u64,
        exclude_origin: u64,
    ) -> Result<bool> {
        if self.commit_seq() <= after_seq {
            return Ok(false);
        }
        let plugin_prefix_like = format!("{}%", crate::plugins::note_data::PLUGIN_DATA_ROOM_PREFIX);
        Ok(self
            .db
            .prepare_cached(
                "SELECT EXISTS(
                    SELECT 1 FROM room_commit_log
                    WHERE seq > ?1
                      AND room NOT LIKE ?2
                      AND room != ?3
                      AND (origin IS NULL OR origin != ?4)
                 )",
            )?
            .query_row(
                params![
                    after_seq as i64,
                    plugin_prefix_like,
                    crate::plugins::note_data::PLUGIN_DATA_ROOM,
                    exclude_origin as i64,
                ],
                |row| row.get(0),
            )?)
    }

    /// Returns `(changed_note_uuids, affected_path_lower_buckets)` for any `note/<uuid>`
    /// room written or deleted after `after_seq`.
    pub(crate) fn changed_note_rooms_and_buckets_since(
        &self,
        after_seq: u64,
    ) -> Result<(HashSet<uuid::Uuid>, HashSet<String>)> {
        let mut stmt = self.db.prepare_cached(
            "SELECT r.room, sc.path_lower
             FROM (
                 SELECT room FROM room_checkpoint
                 WHERE room LIKE 'note/%' AND updated_seq > ?1
                 UNION
                 SELECT room FROM room_deleted
                 WHERE room LIKE 'note/%' AND deleted_seq > ?1
             ) r
             LEFT JOIN search_catalog sc ON sc.room = r.room",
        )?;
        let rows = stmt.query_map([after_seq as i64], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, Option<String>>(1)?))
        })?;
        let mut changed = HashSet::new();
        let mut buckets = HashSet::new();
        for row in rows {
            let (room, bucket) = row?;
            if let Some(id) = crate::workspace::parse_note_room_uuid(&room) {
                changed.insert(id);
            }
            if let Some(bucket) = bucket {
                buckets.insert(bucket);
            }
        }
        Ok((changed, buckets))
    }

    pub(crate) fn record_unsuppressed_plugin_change(&mut self, note_id: uuid::Uuid) -> Result<()> {
        let room = crate::plugins::note_data::plugin_data_room(note_id);
        let tx = self.db.transaction()?;
        let (current_seq, current_catalog_seq, current_metadata_seq): (i64, i64, i64) = tx
            .query_row(
                "SELECT commit_seq, catalog_seq, metadata_seq FROM store_meta WHERE singleton = 1",
                [],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )?;
        let next_seq = current_seq.max(0) as u64 + 1;
        let next_seq_i64 = next_seq as i64;
        tx.execute(
            "UPDATE room_checkpoint SET updated_seq = ?1, last_origin = NULL WHERE room = ?2",
            params![next_seq_i64, &room],
        )?;
        tx.execute(
            "INSERT INTO room_commit_log (seq, room, peer, origin)
             VALUES (?1, ?2, NULL, NULL)
             ON CONFLICT(seq, room) DO UPDATE SET
                 peer = NULL,
                 origin = NULL",
            params![next_seq_i64, &room],
        )?;
        tx.execute(
            "UPDATE store_meta SET commit_seq = ?1 WHERE singleton = 1",
            [next_seq_i64],
        )?;
        tx.commit()?;
        self.commit_tx.send_replace(StoreMeta {
            commit_seq: next_seq,
            catalog_seq: current_catalog_seq.max(0) as u64,
            metadata_seq: current_metadata_seq.max(0) as u64,
        });
        Ok(())
    }

    pub fn record_blob_arrival(&mut self) -> Result<u64> {
        let tx = self.db.transaction()?;
        let (current_seq, current_catalog_seq, current_metadata_seq): (i64, i64, i64) = tx
            .query_row(
                "SELECT commit_seq, catalog_seq, metadata_seq FROM store_meta WHERE singleton = 1",
                [],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )?;
        let next_seq = current_seq.max(0) as u64 + 1;
        let next_seq_i64 = next_seq as i64;
        tx.execute(
            "INSERT INTO room_commit_log (seq, room, peer, origin)
             VALUES (?1, ?2, NULL, NULL)
             ON CONFLICT(seq, room) DO UPDATE SET
                 peer = NULL,
                 origin = NULL",
            params![next_seq_i64, crate::workspace::ASSETS_ROOM],
        )?;
        tx.execute(
            "UPDATE store_meta SET commit_seq = ?1 WHERE singleton = 1",
            [next_seq_i64],
        )?;
        tx.commit()?;
        self.commit_tx.send_replace(StoreMeta {
            commit_seq: next_seq,
            catalog_seq: current_catalog_seq.max(0) as u64,
            metadata_seq: current_metadata_seq.max(0) as u64,
        });
        Ok(next_seq)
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
            .prepare_cached("SELECT EXISTS(SELECT 1 FROM room_checkpoint WHERE room = ?)")?
            .query_row([room], |row| row.get(0))?)
    }

    /// Returns all `note/*` rooms that have a persisted checkpoint in a single SQL query.
    pub(crate) fn present_note_rooms(&self) -> Result<std::collections::HashSet<String>> {
        let mut stmt = self
            .db
            .prepare_cached("SELECT room FROM room_checkpoint WHERE room LIKE 'note/%'")?;
        let rows = stmt.query_map([], |row| row.get::<_, String>(0))?;
        let mut out = std::collections::HashSet::new();
        for row in rows {
            out.insert(row?);
        }
        Ok(out)
    }

    /// Computes `(received, total)` note download counts via `search_catalog` when the
    /// search index is populated at the current schema version (0 `Catalog::load` decodes).
    pub(crate) fn note_download_counts_indexed(&self) -> Result<Option<(u64, u64)>> {
        if !search_index::has_current_version(&self.db)? {
            return Ok(None);
        }
        let (total, received): (i64, i64) = self
            .db
            .prepare_cached(
                "SELECT COUNT(sc.room),
                        COALESCE(SUM(CASE WHEN rc.room IS NOT NULL THEN 1 ELSE 0 END), 0)
                 FROM search_catalog sc
                 LEFT JOIN room_checkpoint rc ON rc.room = sc.room",
            )?
            .query_row([], |row| Ok((row.get(0)?, row.get(1)?)))?;
        Ok(Some((received.max(0) as u64, total.max(0) as u64)))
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

    pub(crate) fn open_reader(&self) -> Result<CheckpointReader> {
        let path = self.db.path().context("missing checkpoint database path")?;
        CheckpointReader::open(Path::new(path))
    }

    pub fn load(&self, room: &str) -> Result<RoomCheckpoint> {
        load_room_from_conn(&self.db, self.author, room)
    }

    pub(crate) fn with_local_origin<T>(
        &mut self,
        origin: Option<u64>,
        f: impl FnOnce(&mut Self) -> T,
    ) -> T {
        struct Guard<'a> {
            store: &'a mut CheckpointStore,
            previous: Option<u64>,
        }
        impl Drop for Guard<'_> {
            fn drop(&mut self) {
                self.store.scoped_local_origin = self.previous;
            }
        }
        let previous = std::mem::replace(&mut self.scoped_local_origin, origin);
        let guard = Guard {
            store: self,
            previous,
        };
        f(guard.store)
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
        self.commit_with_source(checkpoints, &[], &[], &[], None, None, local_origin, true)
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
            None,
            Some(source),
            None,
            broadcast_change,
        )
    }

    pub fn save_all(&mut self, checkpoints: &[(&str, &RoomCheckpoint)]) -> Result<()> {
        self.save_with_projection(checkpoints, None)
    }

    /// Atomically saves `checkpoints` and deletes the local draft at `draft_path`
    /// in a single SQLite transaction.
    pub fn save_all_and_delete_draft(
        &mut self,
        checkpoints: &[(&str, &RoomCheckpoint)],
        draft_path: &WorkspacePath,
    ) -> Result<()> {
        self.save_with_projection_and_delete_draft(checkpoints, None, draft_path)
    }

    /// Atomically saves `checkpoints` and deletes `deleted_rooms` in a single SQLite transaction.
    pub fn save_and_delete_rooms(
        &mut self,
        checkpoints: &[(&str, &RoomCheckpoint)],
        deleted_rooms: &[&str],
    ) -> Result<()> {
        self.commit_with_source(checkpoints, &[], &[], deleted_rooms, None, None, None, true)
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

    pub fn save_with_projection(
        &mut self,
        checkpoints: &[(&str, &RoomCheckpoint)],
        projection: Option<&FileProjection>,
    ) -> Result<()> {
        let slice = projection.map(std::slice::from_ref).unwrap_or(&[]);
        self.commit_with_source(checkpoints, slice, &[], &[], None, None, None, true)
    }

    /// Atomically saves `checkpoints`, updates `projection`, and deletes the local
    /// draft at `draft_path` in a single SQLite transaction.
    pub fn save_with_projection_and_delete_draft(
        &mut self,
        checkpoints: &[(&str, &RoomCheckpoint)],
        projection: Option<&FileProjection>,
        draft_path: &WorkspacePath,
    ) -> Result<()> {
        let slice = projection.map(std::slice::from_ref).unwrap_or(&[]);
        self.commit_with_source(
            checkpoints,
            slice,
            &[],
            &[],
            Some(draft_path),
            None,
            None,
            true,
        )
    }

    pub fn save_with_projections(
        &mut self,
        checkpoints: &[(&str, &RoomCheckpoint)],
        projections: &[FileProjection],
    ) -> Result<()> {
        self.commit_with_source(checkpoints, projections, &[], &[], None, None, None, true)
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
        self.commit_with_source(checkpoints, &[], settings, &[], None, None, None, true)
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
        self.commit_transaction(
            checkpoints,
            &[],
            &[],
            &[],
            None,
            None,
            None,
            true,
            Some(receipt),
        )
    }

    #[allow(clippy::too_many_arguments)]
    fn commit_with_source(
        &mut self,
        checkpoints: &[(&str, &RoomCheckpoint)],
        projections: &[FileProjection],
        settings: &[(&str, &[u8])],
        deleted_rooms: &[&str],
        delete_draft: Option<&WorkspacePath>,
        source: Option<EndpointId>,
        local_origin: Option<u64>,
        broadcast_change: bool,
    ) -> Result<()> {
        self.commit_transaction(
            checkpoints,
            projections,
            settings,
            deleted_rooms,
            delete_draft,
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
        delete_draft: Option<&WorkspacePath>,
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
        let (current_seq, current_catalog_seq, current_metadata_seq): (i64, i64, i64) = transaction
            .query_row(
                "SELECT commit_seq, catalog_seq, metadata_seq FROM store_meta WHERE singleton = 1",
                [],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )?;
        let next_seq = current_seq.max(0) as u64 + 1;
        let next_seq_i64 = next_seq as i64;
        let source_peer = source.map(|s| s.to_string());
        let effective_origin = if source.is_some() {
            None
        } else {
            local_origin.or(self.scoped_local_origin)
        };
        let origin_i64 = effective_origin.map(|v| v as i64);

        if let Some(draft_path) = delete_draft {
            transaction
                .prepare_cached("DELETE FROM local_drafts WHERE path_lower = ?1")?
                .execute([draft_path.comparison_key()])?;
        }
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
        let mut metadata_seq_bump = settings.iter().any(|(name, _)| *name == "has-group-roster");
        let mut catalog_seq_bump = false;
        let mut any_commit_change = metadata_seq_bump;
        for (room, checkpoint) in checkpoints {
            let document = &checkpoint.document;
            let snapshot = document.export(ExportMode::Snapshot)?;
            let pending = document.export_pending_updates()?;
            let applied = document.oplog_vv();
            let applied_bytes = applied.encode();
            if *room == PEOPLE_ROOM {
                transaction.execute(
                    "INSERT OR IGNORE INTO peer_setting (name, value) VALUES ('has-group-roster', X'01')",
                    [],
                )?;
            }
            let previous = transaction
                .prepare_cached("SELECT applied_version FROM room_checkpoint WHERE room = ?1")?
                .query_row([room], |row| row.get::<_, Vec<u8>>(0))
                .optional()?;
            let version_changed = previous.as_deref() != Some(applied_bytes.as_slice());
            if version_changed && *room == CATALOG_ROOM {
                catalog_written = true;
            }
            let stamp_seq = broadcast_change || (version_changed && !applied.is_empty());
            if stamp_seq {
                any_commit_change = true;
                if matches!(*room, CATALOG_ROOM | PEOPLE_ROOM) || room.starts_with("note/") {
                    catalog_seq_bump = true;
                }
                if matches!(
                    *room,
                    SETTINGS_ROOM | PEOPLE_ROOM | CATALOG_ROOM | crate::workspace::ASSETS_ROOM
                ) {
                    metadata_seq_bump = true;
                }
                transaction
                    .prepare_cached(
                        "INSERT INTO room_commit_log (seq, room, peer, origin)
                         VALUES (?1, ?2, ?3, ?4)
                         ON CONFLICT(seq, room) DO UPDATE SET
                             peer = excluded.peer,
                             origin = excluded.origin",
                    )?
                    .execute(params![
                        next_seq_i64,
                        room,
                        source_peer.as_deref(),
                        origin_i64,
                    ])?;
            }
            let row_updated_seq = if stamp_seq { next_seq_i64 } else { 0 };
            let row_remote_seq = if stamp_seq && source.is_some() {
                next_seq_i64
            } else {
                0
            };
            transaction.execute(
                "INSERT INTO room_checkpoint (
                     room, snapshot, pending, applied_version,
                     updated_seq, last_remote_seq, last_peer, last_origin
                 )
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
                 ON CONFLICT(room) DO UPDATE SET
                     snapshot = excluded.snapshot,
                     pending = excluded.pending,
                     applied_version = excluded.applied_version,
                     updated_seq = CASE WHEN ?9 THEN excluded.updated_seq ELSE room_checkpoint.updated_seq END,
                     last_remote_seq = CASE WHEN ?9 AND ?10 THEN excluded.last_remote_seq ELSE room_checkpoint.last_remote_seq END,
                     last_peer = CASE WHEN ?9 THEN excluded.last_peer ELSE room_checkpoint.last_peer END,
                     last_origin = CASE WHEN ?9 THEN excluded.last_origin ELSE room_checkpoint.last_origin END",
                params![
                    room,
                    snapshot,
                    pending,
                    applied_bytes,
                    row_updated_seq,
                    row_remote_seq,
                    source_peer.as_deref(),
                    origin_i64,
                    stamp_seq,
                    source.is_some(),
                ],
            )?;
            transaction
                .prepare_cached("DELETE FROM room_deleted WHERE room = ?1")?
                .execute([room])?;
        }
        for room in deleted_rooms {
            let removed = transaction
                .prepare_cached("DELETE FROM room_checkpoint WHERE room = ?1")?
                .execute([room])?;
            if removed != 0 {
                any_commit_change = true;
                transaction
                    .prepare_cached(
                        "INSERT INTO room_deleted (room, deleted_seq)
                         VALUES (?1, ?2)
                         ON CONFLICT(room) DO UPDATE SET deleted_seq = excluded.deleted_seq",
                    )?
                    .execute(params![room, next_seq_i64])?;
                transaction
                    .prepare_cached(
                        "INSERT INTO room_commit_log (seq, room, peer, origin)
                         VALUES (?1, ?2, NULL, ?3)
                         ON CONFLICT(seq, room) DO UPDATE SET
                             peer = NULL,
                             origin = excluded.origin",
                    )?
                    .execute(params![next_seq_i64, room, origin_i64])?;
                if matches!(*room, CATALOG_ROOM | PEOPLE_ROOM) || room.starts_with("note/") {
                    catalog_seq_bump = true;
                }
                if matches!(
                    *room,
                    SETTINGS_ROOM | PEOPLE_ROOM | CATALOG_ROOM | crate::workspace::ASSETS_ROOM
                ) {
                    metadata_seq_bump = true;
                }
            }
            if let Some(note_id) = crate::plugins::note_data::parse_plugin_data_room(room) {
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
        if catalog_written {
            for (room, checkpoint) in checkpoints {
                if *room == CATALOG_ROOM {
                    search_index::sync_catalog_in_tx(&transaction, &checkpoint.document)?;
                    evict_colliding_local_drafts_in_tx(&transaction)?;
                    if prune_tombstoned_plugin_data_in_tx(
                        &transaction,
                        self.author,
                        &checkpoint.document,
                        source.is_none(),
                        next_seq_i64,
                        source_peer.as_deref(),
                    )? {
                        any_commit_change = true;
                    }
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
        let next_meta = if any_commit_change {
            let next_catalog_seq = if catalog_seq_bump {
                next_seq
            } else {
                current_catalog_seq.max(0) as u64
            };
            let next_metadata_seq = if metadata_seq_bump {
                next_seq
            } else {
                current_metadata_seq.max(0) as u64
            };
            transaction.execute(
                "UPDATE store_meta
                 SET commit_seq = ?1,
                     catalog_seq = CASE WHEN ?2 THEN ?1 ELSE catalog_seq END,
                     metadata_seq = CASE WHEN ?3 THEN ?1 ELSE metadata_seq END
                 WHERE singleton = 1",
                params![next_seq_i64, catalog_seq_bump, metadata_seq_bump],
            )?;
            Some(StoreMeta {
                commit_seq: next_seq,
                catalog_seq: next_catalog_seq,
                metadata_seq: next_metadata_seq,
            })
        } else {
            None
        };
        transaction.commit()?;
        if let Some(meta) = next_meta {
            self.commit_tx.send_replace(meta);
        }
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
                "SELECT room FROM search_catalog
                 WHERE path_lower = ?1
                 ORDER BY room ASC LIMIT 1",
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

    pub fn read_indexed_note_content(
        &self,
        room: &str,
    ) -> Result<Option<search_index::IndexedNoteContent>> {
        search_index::read_indexed_note_content(&self.db, room)
    }

    pub fn read_note_markdown(&self, room: &str) -> Result<Option<String>> {
        if let Some(markdown) = search_index::read_note_markdown(&self.db, room)? {
            return Ok(Some(markdown));
        }
        if !self.contains(room)? {
            return Ok(None);
        }
        let cp = self.load(room)?;
        Ok(Some(crate::workspace::read_note_content(&cp.document)))
    }

    pub fn read_notes_markdown_for_rooms(
        &self,
        rooms: &[&str],
    ) -> Result<HashMap<String, search_index::IndexedNoteContent>> {
        search_index::read_notes_markdown_for_rooms(&self.db, rooms)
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
        let text = self.read_note_markdown(&entry.room)?.unwrap_or_default();
        let directory = catalog
            .resolver()
            .logical_for_storage(&entry.path)
            .parent()
            .unwrap_or_else(LogicalPath::root);
        Ok(Some(ViewDefinition {
            path: entry.path.as_str().to_owned(),
            requested_path: raw.trim().to_owned(),
            directory: directory.as_str().to_owned(),
            text,
        }))
    }

    /// Returns the winning room and storage path for each published canonical path.
    pub fn search_catalog_winners(&mut self) -> Result<Vec<(String, String)>> {
        self.ensure_search_index_populated()?;
        let mut statement = self.db.prepare_cached(
            "SELECT room, path FROM (
                 SELECT room, path,
                        ROW_NUMBER() OVER (PARTITION BY path_lower ORDER BY room ASC) AS rn
                 FROM search_catalog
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

fn migrate_room_checkpoint_columns(db: &Connection) -> Result<()> {
    let existing: HashSet<String> = {
        let mut stmt = db.prepare("PRAGMA table_info(room_checkpoint)")?;
        let rows = stmt.query_map([], |row| row.get::<_, String>(1))?;
        rows.collect::<std::result::Result<HashSet<_>, _>>()?
    };
    let migrations = [
        (
            "updated_seq",
            "ALTER TABLE room_checkpoint ADD COLUMN updated_seq INTEGER NOT NULL DEFAULT 0",
        ),
        (
            "last_remote_seq",
            "ALTER TABLE room_checkpoint ADD COLUMN last_remote_seq INTEGER NOT NULL DEFAULT 0",
        ),
        (
            "last_peer",
            "ALTER TABLE room_checkpoint ADD COLUMN last_peer TEXT",
        ),
        (
            "last_origin",
            "ALTER TABLE room_checkpoint ADD COLUMN last_origin INTEGER",
        ),
    ];
    for (column, ddl) in migrations {
        if !existing.contains(column) {
            db.execute_batch(ddl)?;
        }
    }
    Ok(())
}

/// Removes `plugin/<note_id>` checkpoints and (for local catalog writes) `PLUGIN_DATA_ROOM`
/// entries belonging to permanently tombstoned notes inside the same SQLite transaction.
/// Returns `true` if `PLUGIN_DATA_ROOM` was modified or any `plugin/<note_id>` row was deleted.
fn prune_tombstoned_plugin_data_in_tx(
    tx: &Transaction<'_>,
    author: u64,
    catalog_doc: &LoroDoc,
    prune_plugin_catalog: bool,
    next_seq_i64: i64,
    source_peer: Option<&str>,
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
                let remote_seq = if source_peer.is_some() {
                    next_seq_i64
                } else {
                    0
                };
                tx.execute(
                    "INSERT INTO room_checkpoint (
                         room, snapshot, pending, applied_version,
                         updated_seq, last_remote_seq, last_peer, last_origin
                     )
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, NULL)
                     ON CONFLICT(room) DO UPDATE SET
                         snapshot = excluded.snapshot,
                         pending = excluded.pending,
                         applied_version = excluded.applied_version,
                         updated_seq = excluded.updated_seq,
                         last_remote_seq = CASE WHEN ?8 THEN excluded.last_remote_seq ELSE room_checkpoint.last_remote_seq END,
                         last_peer = excluded.last_peer,
                         last_origin = NULL",
                    params![
                        PLUGIN_DATA_ROOM,
                        snapshot,
                        pending,
                        applied_bytes,
                        next_seq_i64,
                        remote_seq,
                        source_peer,
                        source_peer.is_some(),
                    ],
                )?;
                tx.prepare_cached("DELETE FROM room_deleted WHERE room = ?1")?
                    .execute([PLUGIN_DATA_ROOM])?;
                tx.prepare_cached(
                    "INSERT INTO room_commit_log (seq, room, peer, origin)
                     VALUES (?1, ?2, ?3, NULL)
                     ON CONFLICT(seq, room) DO UPDATE SET
                         peer = excluded.peer,
                         origin = NULL",
                )?
                .execute(params![next_seq_i64, PLUGIN_DATA_ROOM, source_peer])?;
            }
        }
    }

    let mut any_deleted = false;
    if !dead_ids.is_empty() {
        let mut del_room = tx.prepare_cached("DELETE FROM room_checkpoint WHERE room = ?1")?;
        let mut record_deleted = tx.prepare_cached(
            "INSERT INTO room_deleted (room, deleted_seq)
             VALUES (?1, ?2)
             ON CONFLICT(room) DO UPDATE SET deleted_seq = excluded.deleted_seq",
        )?;
        let mut record_commit_log = tx.prepare_cached(
            "INSERT INTO room_commit_log (seq, room, peer, origin)
             VALUES (?1, ?2, NULL, NULL)
             ON CONFLICT(seq, room) DO UPDATE SET
                 peer = NULL,
                 origin = NULL",
        )?;
        let mut del_prop = tx.prepare_cached(
            "DELETE FROM search_property WHERE room = ?1 AND source != 'frontmatter'",
        )?;
        let mut del_indexed =
            tx.prepare_cached("DELETE FROM search_plugin_indexed WHERE room = ?1")?;
        for note_id in dead_ids {
            let note_room = crate::workspace::note_room(note_id);
            let plugin_room = plugin_data_room(note_id);
            if del_room.execute([&plugin_room])? != 0 {
                any_deleted = true;
                record_deleted.execute(params![&plugin_room, next_seq_i64])?;
                record_commit_log.execute(params![next_seq_i64, &plugin_room])?;
            }
            tx.prepare_cached("DELETE FROM note_action_receipt WHERE document = ?1")?
                .execute([note_id.to_string()])?;
            del_prop.execute([&note_room])?;
            del_indexed.execute([&note_room])?;
        }
    }

    Ok(plugin_catalog_changed || any_deleted)
}

/// Atomically renames any `local_drafts` row whose `path_lower` now collides
/// with an active `search_catalog` entry inside the same SQLite transaction.
fn evict_colliding_local_drafts_in_tx(tx: &Transaction<'_>) -> Result<bool> {
    let drafts: Vec<(String, String)> = {
        let mut stmt = tx.prepare_cached(
            "SELECT path, path_lower
             FROM local_drafts
             ORDER BY path_lower ASC, path ASC",
        )?;
        let rows = stmt.query_map([], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
        })?;
        rows.collect::<std::result::Result<Vec<_>, _>>()?
    };
    if drafts.is_empty() {
        return Ok(false);
    }
    let claimed_keys: HashSet<String> = {
        let mut stmt = tx.prepare_cached("SELECT path_lower FROM search_catalog")?;
        let rows = stmt.query_map([], |row| row.get::<_, String>(0))?;
        rows.collect::<std::result::Result<HashSet<_>, _>>()?
    };
    let colliding: Vec<String> = drafts
        .iter()
        .filter(|(_, path_lower)| claimed_keys.contains(path_lower))
        .map(|(path, _)| path.clone())
        .collect();
    if colliding.is_empty() {
        return Ok(false);
    }
    let mut used = claimed_keys;
    for (_, path_lower) in &drafts {
        used.insert(path_lower.clone());
    }
    let mut update_stmt =
        tx.prepare_cached("UPDATE local_drafts SET path = ?1, path_lower = ?2 WHERE path = ?3")?;
    for old_path in colliding {
        let old_wp = WorkspacePath::parse(&old_path)?;
        let dir = old_wp.parent_dir();
        let stem = old_wp
            .as_str()
            .rsplit('/')
            .next()
            .unwrap_or("note")
            .strip_suffix(".md")
            .unwrap_or("note");
        let moved = WorkspacePath::parse_normalized(
            &crate::workspace_path::select_note_storage_path(dir, stem, &used),
        )?;
        used.insert(moved.comparison_key());
        update_stmt.execute(params![moved.as_str(), moved.comparison_key(), &old_path])?;
    }
    Ok(true)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn live_claim_path_matches_catalog_for_case_collisions() {
        let temp = tempfile::tempdir().unwrap();
        let mut store = CheckpointStore::open(&temp.path().join("claims.sqlite")).unwrap();
        store.ensure_search_index_populated().unwrap();
        let winner = uuid::Uuid::from_u128(1);
        let loser = uuid::Uuid::from_u128(2);
        let winner_room = crate::workspace::note_room(winner);
        let loser_room = crate::workspace::note_room(loser);
        let winner_path = WorkspacePath::parse("Notes/Plan.md").unwrap();
        let loser_path = WorkspacePath::parse("notes/PLAN.md").unwrap();
        let loser_cp = store.load(&loser_room).unwrap();
        crate::workspace::write_note_content(&loser_cp.document, "Loser").unwrap();
        store.save(&loser_room, &loser_cp).unwrap();
        for (room, path) in [(&winner_room, &winner_path), (&loser_room, &loser_path)] {
            store
                .db
                .execute(
                    "INSERT INTO search_catalog (room, path, path_lower)
                 VALUES (?1, ?2, ?3)",
                    params![room, path.as_str(), path.comparison_key()],
                )
                .unwrap();
        }

        let catalog = FileCatalog::capture(&store.db, store.author).unwrap();
        assert_eq!(
            catalog.winning_claim_at(&loser_path).unwrap().document,
            winner
        );
        // Winner has no checkpoint yet -> neither is a live claim.
        assert!(store.live_claim_path(winner).unwrap().is_none());
        assert!(store.live_claim_path(loser).unwrap().is_none());

        let winner_cp = store.load(&winner_room).unwrap();
        crate::workspace::write_note_content(&winner_cp.document, "Winner").unwrap();
        store.save(&winner_room, &winner_cp).unwrap();
        assert_eq!(store.live_claim_path(winner).unwrap(), Some(winner_path));
        assert!(store.live_claim_path(loser).unwrap().is_none());
    }

    #[test]
    fn local_drafts_table_supports_crud_and_collision_eviction() {
        let temp = tempfile::tempdir().unwrap();
        let store = CheckpointStore::open(&temp.path().join("drafts.sqlite")).unwrap();
        let path = WorkspacePath::parse("inbox/plan.md").unwrap();
        let saved = store.save_draft(&path, "# Draft\n", 1000).unwrap();
        assert_eq!(saved.path, "inbox/plan.md");
        assert_eq!(saved.markdown, "# Draft\n");
        assert_eq!(saved.updated_at_ms, 1000);
        assert_eq!(store.read_draft(&path).unwrap(), Some(saved.clone()));
        assert_eq!(store.list_drafts().unwrap(), vec![saved]);

        let updated = store.save_draft(&path, "# Draft v2\n", 2000).unwrap();
        assert_eq!(updated.markdown, "# Draft v2\n");
        assert_eq!(store.read_draft(&path).unwrap(), Some(updated));

        let claimed = HashSet::from([path.comparison_key()]);
        assert!(store.evict_colliding_local_drafts(&claimed).unwrap());
        assert!(store.read_draft(&path).unwrap().is_none());
        let listed = store.list_drafts().unwrap();
        assert_eq!(listed.len(), 1);
        assert_ne!(listed[0].path, "inbox/plan.md");
        assert_eq!(listed[0].markdown, "# Draft v2\n");

        let moved_path = WorkspacePath::parse(&listed[0].path).unwrap();
        assert!(store.discard_draft(&moved_path).unwrap());
        assert!(store.list_drafts().unwrap().is_empty());
    }

    #[test]
    fn sqlite_commit_seq_tracks_rooms_remote_provenance_plugin_origins_and_persists_across_reopen()
    {
        let temp = tempfile::tempdir().unwrap();
        let db_path = temp.path().join("seq.sqlite");
        let peer_a = iroh::SecretKey::from_bytes(&[3u8; 32]).public();
        let peer_b = iroh::SecretKey::from_bytes(&[4u8; 32]).public();
        let note_id = uuid::Uuid::new_v4();
        let plugin_room = crate::plugins::note_data::plugin_data_room(note_id);
        let note_room = crate::workspace::note_room(note_id);

        let mut store = CheckpointStore::open(&db_path).unwrap();
        let mut rx = store.subscribe_commits();
        assert_eq!(store.commit_seq(), 0);
        assert_eq!(
            store.store_meta().unwrap(),
            StoreMeta {
                commit_seq: 0,
                catalog_seq: 0,
                metadata_seq: 0,
            }
        );

        // Local save on a note bumps commit_seq and catalog_seq, not metadata_seq.
        let note_cp = store.load(&note_room).unwrap();
        crate::workspace::write_note_content(&note_cp.document, "Hello").unwrap();
        store.save(&note_room, &note_cp).unwrap();
        assert!(rx.has_changed().unwrap());
        assert_eq!(rx.borrow_and_update().commit_seq, 1);
        assert_eq!(
            store.store_meta().unwrap(),
            StoreMeta {
                commit_seq: 1,
                catalog_seq: 1,
                metadata_seq: 0,
            }
        );
        assert!(!store.has_remote_change_since(0, &note_room).unwrap());

        // Remote save from peer_a stamps last_remote_seq and excludes peer_a.
        let remote_cp = store.load(SETTINGS_ROOM).unwrap();
        remote_cp
            .document
            .get_map("paths")
            .insert("k", "v")
            .unwrap();
        remote_cp.document.commit();
        store
            .save_from_peer(SETTINGS_ROOM, &remote_cp, peer_a, true)
            .unwrap();
        assert_eq!(store.store_meta().unwrap().metadata_seq, 2);
        assert!(store.has_remote_change_since(1, SETTINGS_ROOM).unwrap());
        assert_eq!(
            store.changed_rooms_since(1, Some(peer_a)).unwrap(),
            (2, vec![])
        );
        assert_eq!(
            store.changed_rooms_since(1, Some(peer_b)).unwrap(),
            (2, vec![SETTINGS_ROOM.to_string()])
        );

        // Plugin write with origin 42 is excluded for origin 42, visible to origin 99,
        // and unsuppressed after record_unsuppressed_plugin_change.
        let plugin_cp = store.load(&plugin_room).unwrap();
        plugin_cp
            .document
            .get_map("plugin:pad")
            .insert("k", "1")
            .unwrap();
        plugin_cp.document.commit();
        store
            .save_with_local_origin(&plugin_room, &plugin_cp, Some(42))
            .unwrap();
        let seq_after_plugin = store.commit_seq();
        assert_eq!(
            store.changed_plugin_notes_since(2, Some(42)).unwrap(),
            (seq_after_plugin, vec![])
        );
        assert_eq!(
            store.changed_plugin_notes_since(2, Some(99)).unwrap(),
            (seq_after_plugin, vec![note_id])
        );
        store.record_unsuppressed_plugin_change(note_id).unwrap();
        assert_eq!(
            store
                .changed_plugin_notes_since(seq_after_plugin, Some(42))
                .unwrap()
                .1,
            vec![note_id]
        );

        // >256 unrelated saves never drop earlier room changes.
        let cursor_before_burst = store.commit_seq();
        let burst_room = crate::workspace::note_room(uuid::Uuid::new_v4());
        for i in 0..270 {
            let cp = store.load(&burst_room).unwrap();
            crate::workspace::write_note_content(&cp.document, &format!("Burst {i}")).unwrap();
            store.save(&burst_room, &cp).unwrap();
        }
        let (after_burst, rooms) = store.changed_rooms_since(0, None).unwrap();
        assert!(after_burst >= cursor_before_burst + 270);
        assert!(rooms.contains(&note_room));
        assert!(rooms.contains(&SETTINGS_ROOM.to_string()));
        assert!(rooms.contains(&plugin_room));
        assert!(rooms.contains(&burst_room));

        // Deleting a plugin room records it in room_deleted so changed_plugin_notes_since sees it.
        store.save_and_delete_rooms(&[], &[&plugin_room]).unwrap();
        assert_eq!(
            store
                .changed_plugin_notes_since(after_burst, Some(42))
                .unwrap()
                .1,
            vec![note_id]
        );

        // Reopening restores commit_seq from store_meta.
        let expected_seq = store.commit_seq();
        drop(store);
        let reopened = CheckpointStore::open(&db_path).unwrap();
        assert_eq!(reopened.commit_seq(), expected_seq);
    }

    #[test]
    fn open_migrates_existing_room_checkpoint_table_without_seq_columns() {
        let temp = tempfile::tempdir().unwrap();
        let db_path = temp.path().join("prior_schema.sqlite");
        {
            let db = Connection::open(&db_path).unwrap();
            db.execute_batch(
                "CREATE TABLE room_checkpoint (
                     room TEXT PRIMARY KEY NOT NULL,
                     snapshot BLOB NOT NULL,
                     pending BLOB,
                     applied_version BLOB NOT NULL,
                     confirmed_coverage BLOB
                 ) STRICT;",
            )
            .unwrap();
        }
        let mut store = CheckpointStore::open(&db_path).unwrap();
        let room = crate::workspace::note_room(uuid::Uuid::new_v4());
        let cp = store.load(&room).unwrap();
        crate::workspace::write_note_content(&cp.document, "Migrated").unwrap();
        store.save(&room, &cp).unwrap();
        assert_eq!(store.changed_rooms_since(0, None).unwrap(), (1, vec![room]));
    }

    #[test]
    fn commit_log_preserves_foreign_plugin_update_across_subsequent_local_origin_write() {
        let temp = tempfile::tempdir().unwrap();
        let mut store = CheckpointStore::open(&temp.path().join("bug4.sqlite")).unwrap();
        let peer_remote = iroh::SecretKey::from_bytes(&[7u8; 32]).public();
        let note_id = uuid::Uuid::new_v4();
        let plugin_room = crate::plugins::note_data::plugin_data_room(note_id);
        let local_origin = 42u64;

        // Seq N: remote/foreign plugin update arrives (origin = None).
        let cp1 = store.load(&plugin_room).unwrap();
        cp1.document
            .get_map("plugin:pad")
            .insert("remote", "1")
            .unwrap();
        cp1.document.commit();
        store
            .save_from_peer(&plugin_room, &cp1, peer_remote, true)
            .unwrap();
        let seq_before_remote = store.commit_seq() - 1;

        // Seq N+1: local-origin UI write lands on the same plugin room.
        let cp2 = store.load(&plugin_room).unwrap();
        cp2.document
            .get_map("plugin:pad")
            .insert("local", "2")
            .unwrap();
        cp2.document.commit();
        store
            .save_with_local_origin(&plugin_room, &cp2, Some(local_origin))
            .unwrap();

        // Observer excluding `local_origin` since `seq_before_remote` MUST still see `note_id`
        // from the earlier foreign commit at seq N.
        let (_, notes) = store
            .changed_plugin_notes_since(seq_before_remote, Some(local_origin))
            .unwrap();
        assert_eq!(notes, vec![note_id]);
    }

    #[test]
    fn commit_log_preserves_local_or_peer_c_write_across_subsequent_peer_b_save() {
        let temp = tempfile::tempdir().unwrap();
        let mut store = CheckpointStore::open(&temp.path().join("bug5.sqlite")).unwrap();
        let peer_b = iroh::SecretKey::from_bytes(&[8u8; 32]).public();
        let peer_c = iroh::SecretKey::from_bytes(&[9u8; 32]).public();
        let note_room = crate::workspace::note_room(uuid::Uuid::new_v4());

        // Seq N: peer_c (or local) writes note_room.
        let cp1 = store.load(&note_room).unwrap();
        crate::workspace::write_note_content(&cp1.document, "From C").unwrap();
        store
            .save_from_peer(&note_room, &cp1, peer_c, true)
            .unwrap();
        let seq_before_c = store.commit_seq() - 1;

        // Seq N+1: peer_b writes the same room.
        let cp2 = store.load(&note_room).unwrap();
        crate::workspace::write_note_content(&cp2.document, "From B").unwrap();
        store
            .save_from_peer(&note_room, &cp2, peer_b, true)
            .unwrap();

        // Sync loop for peer_b querying since `seq_before_c` with exclude_peer = Some(peer_b)
        // MUST still see `note_room` because seq N came from peer_c.
        let (_, rooms) = store
            .changed_rooms_since(seq_before_c, Some(peer_b))
            .unwrap();
        assert_eq!(rooms, vec![note_room]);
    }

    #[test]
    fn catalog_commit_atomically_deletes_published_draft_and_evicts_colliding_draft() {
        let temp = tempfile::tempdir().unwrap();
        let mut store = CheckpointStore::open(&temp.path().join("atomic_drafts.sqlite")).unwrap();

        let published_draft_path = WorkspacePath::parse("inbox/publish-me.md").unwrap();
        let colliding_draft_path = WorkspacePath::parse("inbox/collide.md").unwrap();
        store
            .save_draft(&published_draft_path, "# Publish\n", 100)
            .unwrap();
        store
            .save_draft(&colliding_draft_path, "# Collide\n", 200)
            .unwrap();

        let catalog_doc = store.load(CATALOG_ROOM).unwrap();
        let catalog = crate::workspace::Catalog::load(&catalog_doc.document).unwrap();
        let id1 = uuid::Uuid::new_v4();
        let id2 = uuid::Uuid::new_v4();
        catalog
            .insert(&catalog_doc.document, id1, &published_draft_path)
            .unwrap();
        catalog
            .insert(&catalog_doc.document, id2, &colliding_draft_path)
            .unwrap();

        store
            .save_all_and_delete_draft(&[(CATALOG_ROOM, &catalog_doc)], &published_draft_path)
            .unwrap();

        // Published draft was deleted atomically; colliding draft was evicted to a non-colliding path.
        assert!(store.read_draft(&published_draft_path).unwrap().is_none());
        assert!(store.read_draft(&colliding_draft_path).unwrap().is_none());
        let remaining = store.list_drafts().unwrap();
        assert_eq!(remaining.len(), 1);
        assert_ne!(remaining[0].path, "inbox/collide.md");
        assert_eq!(remaining[0].markdown, "# Collide\n");
    }

    #[test]
    fn save_from_peer_with_broadcast_false_does_not_stamp_commit_log() {
        let temp = tempfile::tempdir().unwrap();
        let mut store = CheckpointStore::open(&temp.path().join("no_broadcast.sqlite")).unwrap();
        let peer_a = iroh::SecretKey::from_bytes(&[10u8; 32]).public();
        let empty_room = crate::workspace::note_room(uuid::Uuid::new_v4());
        let empty_cp = store.load(&empty_room).unwrap();

        store
            .save_from_peer(&empty_room, &empty_cp, peer_a, false)
            .unwrap();
        assert_eq!(store.commit_seq(), 0);
        assert_eq!(store.changed_rooms_since(0, None).unwrap(), (0, vec![]));
    }

    #[test]
    fn has_external_workspace_commit_since_filters_origin_and_plugin_rooms() {
        let temp = tempfile::tempdir().unwrap();
        let mut store =
            CheckpointStore::open(&temp.path().join("external_workspace_commit.sqlite")).unwrap();
        let ui_origin = 11u64;
        let other_origin = 22u64;

        let seq0 = store.commit_seq();
        // 1. Plugin sidecar and plugin catalog writes never count as external workspace commits.
        let note_id = uuid::Uuid::new_v4();
        let plugin_room = crate::plugins::note_data::plugin_data_room(note_id);
        let plugin_cp = store.load(&plugin_room).unwrap();
        plugin_cp.document.get_map("p").insert("k", "v").unwrap();
        plugin_cp.document.commit();
        store.save(&plugin_room, &plugin_cp).unwrap();

        let plugin_catalog_cp = store
            .load(crate::plugins::note_data::PLUGIN_DATA_ROOM)
            .unwrap();
        plugin_catalog_cp
            .document
            .get_map("notes")
            .insert(&note_id.to_string(), true)
            .unwrap();
        plugin_catalog_cp.document.commit();
        store
            .save(
                crate::plugins::note_data::PLUGIN_DATA_ROOM,
                &plugin_catalog_cp,
            )
            .unwrap();

        assert!(
            !store
                .has_external_workspace_commit_since(seq0, ui_origin)
                .unwrap()
        );

        // 2. Scoped write with the same origin does not count as external.
        let seq1 = store.commit_seq();
        let note_room = crate::workspace::note_room(note_id);
        store
            .with_local_origin(Some(ui_origin), |store| {
                let cp = store.load(&note_room)?;
                cp.document.get_text("content").insert(0, "# Local")?;
                cp.document.commit();
                store.save(&note_room, &cp)
            })
            .unwrap();
        assert!(
            !store
                .has_external_workspace_commit_since(seq1, ui_origin)
                .unwrap()
        );
        // Same write IS visible to a different origin.
        assert!(
            store
                .has_external_workspace_commit_since(seq1, other_origin)
                .unwrap()
        );

        // 3. Interleaved external (origin=None) write followed by local write still counts as external since seq2.
        let seq2 = store.commit_seq();
        let remote_cp = store.load(&note_room).unwrap();
        remote_cp
            .document
            .get_text("content")
            .insert(0, "Remote ")
            .unwrap();
        remote_cp.document.commit();
        let peer = iroh::SecretKey::from_bytes(&[7u8; 32]).public();
        store
            .save_from_peer(&note_room, &remote_cp, peer, true)
            .unwrap();

        store
            .with_local_origin(Some(ui_origin), |store| {
                let cp = store.load(&note_room)?;
                cp.document.get_text("content").insert(0, "Local ")?;
                cp.document.commit();
                store.save(&note_room, &cp)
            })
            .unwrap();
        assert!(
            store
                .has_external_workspace_commit_since(seq2, ui_origin)
                .unwrap()
        );
    }
}
