use std::path::Path;

use anyhow::{Context, Result, ensure};
use loro::{ExportMode, LoroDoc, VersionVector};
use rusqlite::{Connection, OptionalExtension, params};
use tokio::sync::watch;

use crate::{group::PEOPLE_ROOM, workspace::CATALOG_ROOM};

pub struct CheckpointStore {
    db: Connection,
    author: u64,
    access: watch::Sender<()>,
}

pub struct RoomCheckpoint {
    pub document: LoroDoc,
    pub confirmed_coverage: Option<VersionVector>,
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
        db.execute_batch(
            "PRAGMA journal_mode = WAL;
             PRAGMA synchronous = FULL;
             CREATE TABLE IF NOT EXISTS local_author (
                 singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
                 peer_id BLOB NOT NULL CHECK (length(peer_id) = 8)
             ) STRICT;
             INSERT OR IGNORE INTO local_author VALUES (1, randomblob(8));
             CREATE TABLE IF NOT EXISTS peer_setting (
                 name TEXT PRIMARY KEY NOT NULL,
                 value BLOB NOT NULL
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
             ) STRICT;",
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
        Ok(Self {
            db,
            author,
            access: watch::Sender::new(()),
        })
    }

    pub fn author(&self) -> u64 {
        self.author
    }

    pub(crate) fn access_changes(&self) -> watch::Receiver<()> {
        self.access.subscribe()
    }

    pub fn contains(&self, room: &str) -> Result<bool> {
        Ok(self.db.query_row(
            "SELECT EXISTS(SELECT 1 FROM room_checkpoint WHERE room = ?)",
            [room],
            |row| row.get(0),
        )?)
    }

    pub(crate) fn has_document(&self, room: &str) -> Result<bool> {
        Ok(self
            .db
            .prepare_cached(
                "SELECT EXISTS(SELECT 1 FROM room_checkpoint WHERE room = ? AND applied_version != ?)",
            )?
            .query_row(params![room, VersionVector::default().encode()], |row| row.get(0))?)
    }

    pub fn setting(&self, name: &str) -> Result<Option<Vec<u8>>> {
        Ok(self
            .db
            .query_row(
                "SELECT value FROM peer_setting WHERE name = ?",
                [name],
                |row| row.get(0),
            )
            .optional()?)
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

    pub fn load(&self, room: &str) -> Result<RoomCheckpoint> {
        let record = self
            .db
            .query_row(
                "SELECT snapshot, pending, applied_version, confirmed_coverage
                 FROM room_checkpoint WHERE room = ?",
                [room],
                |row| {
                    Ok((
                        row.get::<_, Vec<u8>>(0)?,
                        row.get::<_, Option<Vec<u8>>>(1)?,
                        row.get::<_, Vec<u8>>(2)?,
                        row.get::<_, Option<Vec<u8>>>(3)?,
                    ))
                },
            )
            .optional()?;
        let document = LoroDoc::new();
        document.set_peer_id(self.author)?;
        document.set_record_timestamp(true);
        document.set_change_merge_interval(30);
        let confirmed_coverage =
            if let Some((snapshot, pending, applied_version, coverage)) = record {
                document.import(&snapshot)?;
                ensure!(
                    document.oplog_vv() == VersionVector::decode(&applied_version)?,
                    "checkpoint version does not match snapshot"
                );
                if let Some(pending) = pending {
                    document.import(&pending)?;
                }
                coverage
                    .map(|bytes| VersionVector::decode(&bytes))
                    .transpose()?
            } else {
                None
            };
        Ok(RoomCheckpoint {
            document,
            confirmed_coverage,
        })
    }

    pub fn save(&mut self, room: &str, checkpoint: &RoomCheckpoint) -> Result<()> {
        self.save_all(&[(room, checkpoint)])
    }

    pub fn save_all(&mut self, checkpoints: &[(&str, &RoomCheckpoint)]) -> Result<()> {
        self.save_with_projection(checkpoints, None)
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
        self.commit(checkpoints, projection, &[])
    }

    pub(crate) fn save_with_settings(
        &mut self,
        checkpoints: &[(&str, &RoomCheckpoint)],
        settings: &[(&str, &[u8])],
    ) -> Result<()> {
        self.commit(checkpoints, None, settings)
    }

    fn commit(
        &mut self,
        checkpoints: &[(&str, &RoomCheckpoint)],
        projection: Option<&FileProjection>,
        settings: &[(&str, &[u8])],
    ) -> Result<()> {
        let transaction = self.db.transaction()?;
        for (name, value) in settings {
            transaction.execute(
                "INSERT INTO peer_setting VALUES (?1, ?2)
                 ON CONFLICT(name) DO UPDATE SET value = excluded.value",
                params![name, value],
            )?;
        }
        for (room, checkpoint) in checkpoints {
            let document = &checkpoint.document;
            let snapshot = document.export(ExportMode::Snapshot)?;
            let pending = document.export_pending_updates()?;
            let applied = document.oplog_vv();
            if let Some(coverage) = &checkpoint.confirmed_coverage {
                ensure!(
                    applied.includes_vv(coverage),
                    "confirmed coverage exceeds the local checkpoint"
                );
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
                    applied.encode(),
                    checkpoint.confirmed_coverage.as_ref().map(VersionVector::encode)
                ],
            )?;
        }
        if let Some(projection) = projection {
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
        transaction.commit()?;
        if checkpoints
            .iter()
            .any(|(room, _)| matches!(*room, PEOPLE_ROOM | CATALOG_ROOM))
        {
            self.access.send_replace(());
        }
        Ok(())
    }
}
