use std::{
    collections::HashMap,
    path::Path,
    sync::{Arc, Mutex},
};

use anyhow::Result;
use notes_peer::{
    LocalNotes,
    checkpoint::{
        CheckpointReader, CheckpointStore, RoomCheckpoint, RoomStore, SessionBaselineWriter,
    },
    folder::FolderProjection,
    group::{PEOPLE_ROOM, People},
    logical_path::{LogicalPath, PathResolver},
    markdown::MarkdownRoot,
    workspace::{CATALOG_ROOM, Catalog},
    workspace_path::WorkspacePath,
};

use crate::{
    cli_path::resolve_existing_with_hint,
    outline::{DocumentOutline, canonical_tree_path_with_resolver},
    write_tx::sha256_hex,
};

/// Result of resolving and reading a note by logical path.
pub enum ReadNoteOutcome {
    InvalidPath(String),
    Missing {
        logical: LogicalPath,
        hint: Option<LogicalPath>,
    },
    Found {
        note_id: String,
        display_path: String,
        text: String,
        created_at_ms: i64,
        updated_at_ms: i64,
        structured: Option<serde_json::Map<String, serde_json::Value>>,
    },
}

/// The editable folder for an ordinary notes peer.
pub struct FolderWorkspace {
    store: Arc<Mutex<CheckpointStore>>,
    reader: Mutex<CheckpointReader>,
    baseline_writer: Mutex<SessionBaselineWriter>,
    files: MarkdownRoot,
    reconcile_lock: Mutex<()>,
}

impl FolderWorkspace {
    pub fn open(state: &Path, notes: &Path) -> Result<Self> {
        let mut store = CheckpointStore::open(state)?;
        store.ensure_search_index_populated()?;
        let files = MarkdownRoot::open_for_store(notes, &store)?;
        let reader = CheckpointReader::open(state)?;
        let baseline_writer = SessionBaselineWriter::open(state)?;
        Ok(Self {
            store: Arc::new(Mutex::new(store)),
            reader: Mutex::new(reader),
            baseline_writer: Mutex::new(baseline_writer),
            files,
            reconcile_lock: Mutex::new(()),
        })
    }

    /// Wraps an already-open shared `CheckpointStore` owned by an in-process UI peer
    /// so CLI/host RPCs mutate the exact same store without opening a second writer.
    pub fn from_shared_store(
        store: Arc<Mutex<CheckpointStore>>,
        state: &Path,
        notes: &Path,
    ) -> Result<Self> {
        let files = {
            let mut guard = store
                .lock()
                .map_err(|_| anyhow::anyhow!("shared CheckpointStore mutex poisoned"))?;
            let _ = guard.ensure_search_index_populated();
            MarkdownRoot::open_for_store(notes, &guard)?
        };
        let reader = CheckpointReader::open(state)?;
        let baseline_writer = SessionBaselineWriter::open(state)?;
        Ok(Self {
            store,
            reader: Mutex::new(reader),
            baseline_writer: Mutex::new(baseline_writer),
            files,
            reconcile_lock: Mutex::new(()),
        })
    }

    pub fn peer(&self) -> Result<LocalNotes> {
        LocalNotes::from_store(self.store.clone())
    }

    fn with_projection<T>(
        &self,
        work: impl FnOnce(&mut FolderProjection<'_>) -> Result<T>,
    ) -> Result<T> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not open folder checkpoints"))?;
        let mut projection = FolderProjection::new(&mut store, &self.files);
        work(&mut projection)
    }

    pub(crate) fn with_checkpoint<T>(
        &self,
        work: impl FnOnce(&mut CheckpointStore, &MarkdownRoot) -> Result<T>,
    ) -> Result<T> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not open folder checkpoints"))?;
        work(&mut store, &self.files)
    }

    pub fn reconcile_files(&self) -> Result<()> {
        let _reconcile_guard = self
            .reconcile_lock
            .lock()
            .map_err(|_| anyhow::anyhow!("could not serialize folder reconciliation"))?;
        let notes = FolderProjection::reconcile_notes_chunked(&self.store, &self.files).map(|_| ());
        std::thread::yield_now();
        let people = self.with_projection(|projection| projection.reconcile_people());
        notes.and(people)
    }

    pub fn reconcile_external(&self, path: &WorkspacePath) -> Result<()> {
        self.with_projection(|projection| projection.reconcile_external(path).map(|_| ()))
    }

    pub fn verify_enrolled_peer(
        &self,
        endpoint_id: &str,
    ) -> Result<Option<(String, Option<String>, Option<String>)>> {
        let parsed: iroh::EndpointId = match endpoint_id.trim().parse() {
            Ok(id) => id,
            Err(_) => return Ok(None),
        };
        let store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not open folder checkpoints"))?;
        if !store.contains(PEOPLE_ROOM)? {
            return Ok(None);
        }
        let roster = People::load(&store.load(PEOPLE_ROOM)?.document)?;
        if !roster.is_active_peer(&parsed) {
            return Ok(None);
        }
        let Some(peer) = roster.peers.get(&parsed) else {
            return Ok(None);
        };
        let person = peer.person.and_then(|id| roster.people.get(&id));
        Ok(Some((
            roster.group.id.to_string(),
            person.map(|p| p.id.to_string()),
            person.map(|p| p.name.clone()),
        )))
    }

    pub fn list_live_notes(
        &self,
        prefix: Option<&str>,
    ) -> Result<(Option<String>, Vec<crate::control_socket::NoteListItem>)> {
        self.list_live_notes_filtered(prefix, None, None, None)
    }

    pub fn list_live_notes_filtered(
        &self,
        prefix: Option<&str>,
        created_by: Option<&str>,
        sort: Option<&str>,
        limit: Option<usize>,
    ) -> Result<(Option<String>, Vec<crate::control_socket::NoteListItem>)> {
        let mut reader = self
            .reader
            .lock()
            .map_err(|_| anyhow::anyhow!("could not open folder reader"))?;
        reader.with_read_transaction(|tx| {
            let people = if tx.contains(PEOPLE_ROOM)? {
                Some(People::load(&tx.load(PEOPLE_ROOM)?.document)?)
            } else {
                None
            };
            let group_id = people.as_ref().map(|p| p.group.id.to_string());
            let resolved_creator_filter: Option<String> = match created_by.map(str::trim).filter(|s| !s.is_empty()) {
                Some(raw) if raw.eq_ignore_ascii_case("me") => {
                    let store = self
                        .store
                        .lock()
                        .map_err(|_| anyhow::anyhow!("could not open folder checkpoints"))?;
                    let local_npub = store
                        .setting("nostr_nsec")?
                        .and_then(|bytes| std::str::from_utf8(&bytes).ok().map(str::to_owned))
                        .and_then(|s| notes_peer::nostr_identity::NostrKeypair::from_nsec(&s).ok())
                        .map(|kp| kp.npub());
                    let resolved = local_npub.or_else(|| {
                        let author = store.author();
                        people.as_ref().and_then(|p| match p.author_for_peer_id(author) {
                            Some(notes_peer::group::PeerAuthor::Nostr(m)) => Some(m.npub.clone()),
                            Some(notes_peer::group::PeerAuthor::Person(person)) => {
                                Some(person.id.to_string())
                            }
                            _ => None,
                        })
                    });
                    if resolved.is_none() {
                        return Ok((group_id, Vec::new()));
                    }
                    resolved
                }
                Some(raw) => Some(
                    notes_peer::nostr_identity::normalize_npub(raw).unwrap_or_else(|| {
                        uuid::Uuid::parse_str(raw)
                            .map(|u| u.to_string())
                            .unwrap_or_else(|_| raw.to_owned())
                    }),
                ),
                None => None,
            };
            // Build PathResolver over ALL active catalog entries (even those without a local
            // checkpoint yet) so advertised logical paths match `read_note_by_logical_path`.
            let catalog_entries = tx.search_catalog_entries()?;
            if catalog_entries.is_empty() {
                return Ok((group_id, Vec::new()));
            }
            let all_paths: Vec<WorkspacePath> = catalog_entries
                .into_iter()
                .filter_map(|(_, raw)| WorkspacePath::parse(&raw).ok())
                .collect();
            let resolver = PathResolver::new(&all_paths);

            let indexed = tx.list_indexed_notes_with_creator()?;
            if indexed.is_empty() {
                return Ok((group_id, Vec::new()));
            }
            let parsed_prefix = match prefix.map(str::trim).filter(|p| !p.is_empty()) {
                Some(raw) => Some(LogicalPath::parse(raw)?),
                None => None,
            };
            let mut items = Vec::with_capacity(indexed.len());
            for (room, raw_path, maybe_timestamps, maybe_created_by) in indexed {
                let Ok(path) = WorkspacePath::parse(&raw_path) else {
                    continue;
                };
                if let Some(ref pfx) = parsed_prefix
                    && !resolver.logical_for_storage(&path).is_at_or_below(pfx)
                {
                    continue;
                }
                let (created_at_ms, updated_at_ms, created_by) = match (maybe_timestamps, maybe_created_by) {
                    (Some((c, u)), Some(creator)) => (c, u, Some(creator)),
                    (Some((c, u)), None) => {
                        let creator = if resolved_creator_filter.is_some() {
                            let cp = tx.load(&room)?;
                            notes_peer::extract_note_metadata(&cp.document, 0, None, people.as_ref())
                                .created_by_id
                        } else {
                            None
                        };
                        (c, u, creator)
                    }
                    (None, existing_creator) => {
                        let cp = tx.load(&room)?;
                        let meta = notes_peer::extract_note_metadata(
                            &cp.document,
                            0,
                            None,
                            people.as_ref(),
                        );
                        (
                            meta.created_at_ms,
                            meta.updated_at_ms,
                            existing_creator.or(meta.created_by_id),
                        )
                    }
                };
                if let Some(ref want) = resolved_creator_filter
                    && created_by.as_deref() != Some(want.as_str())
                {
                    continue;
                }
                items.push(crate::control_socket::NoteListItem {
                    path: resolver.logical_for_storage(&path).as_str().to_owned(),
                    created_at_ms,
                    updated_at_ms,
                    created_by,
                });
            }
            match sort.map(str::trim).unwrap_or("path") {
                "-createdAt" | "-created_at" => items.sort_by(|a, b| {
                    b.created_at_ms
                        .cmp(&a.created_at_ms)
                        .then_with(|| a.path.cmp(&b.path))
                }),
                "createdAt" | "created_at" => items.sort_by(|a, b| {
                    a.created_at_ms
                        .cmp(&b.created_at_ms)
                        .then_with(|| a.path.cmp(&b.path))
                }),
                "-updatedAt" | "-updated_at" => items.sort_by(|a, b| {
                    b.updated_at_ms
                        .cmp(&a.updated_at_ms)
                        .then_with(|| a.path.cmp(&b.path))
                }),
                "updatedAt" | "updated_at" => items.sort_by(|a, b| {
                    a.updated_at_ms
                        .cmp(&b.updated_at_ms)
                        .then_with(|| a.path.cmp(&b.path))
                }),
                "path" => items.sort_by(|a, b| a.path.cmp(&b.path)),
                other => anyhow::bail!(
                    "unsupported --sort value '{other}' (expected path, createdAt, -createdAt, updatedAt, or -updatedAt)"
                ),
            }
            if let Some(max) = limit {
                items.truncate(max);
            }
            Ok((group_id, items))
        })
    }

    pub fn load_path_resolver(&self) -> Result<PathResolver> {
        let reader = self
            .reader
            .lock()
            .map_err(|_| anyhow::anyhow!("could not open folder reader"))?;
        let entries = reader.search_catalog_entries()?;
        let paths: Vec<WorkspacePath> = entries
            .into_iter()
            .filter_map(|(_, p)| WorkspacePath::parse(&p).ok())
            .collect();
        Ok(PathResolver::new(&paths))
    }

    pub fn read_live_note(&self, path: &WorkspacePath) -> Result<Option<(i64, String)>> {
        let mut reader = self
            .reader
            .lock()
            .map_err(|_| anyhow::anyhow!("could not open folder reader"))?;
        reader.with_read_transaction(|tx| {
            let key = path.comparison_key();
            // `search_catalog_entries` is ordered by `room ASC` (lowest UUID first),
            // matching `Catalog::claims()` on concurrent catalog conflicts.
            let entries = tx.search_catalog_entries()?;
            let Some((room, _)) = entries.into_iter().find(|(_, raw)| {
                WorkspacePath::parse(raw)
                    .map(|p| p.comparison_key() == key)
                    .unwrap_or(false)
            }) else {
                return Ok(None);
            };
            if !tx.contains(&room)? {
                return Ok(None);
            }
            let checkpoint = tx.load(&room)?;
            let text = checkpoint.document.get_text("content").to_string();
            let updated_at_ms = match checkpoint.document.get_map("note").get("updated_at_ms") {
                Some(loro::ValueOrContainer::Value(loro::LoroValue::I64(ts))) => ts,
                _ => 0,
            };
            Ok(Some((updated_at_ms, text)))
        })
    }

    /// Resolves and reads a note using a single consistent WAL read transaction,
    /// avoiding catalog Loro deserialization, torn parent/child reads, and writer-mutex contention.
    pub fn read_note_by_logical_path(
        &self,
        raw_path: &str,
        session_id: Option<&str>,
        depth: Option<u32>,
        structured: bool,
    ) -> Result<ReadNoteOutcome> {
        let (outcome, baseline_write) = {
            let mut reader = self
                .reader
                .lock()
                .map_err(|_| anyhow::anyhow!("could not open folder reader"))?;
            reader.with_read_transaction(|tx| {
                // `search_catalog_entries` is ordered by `room ASC` (lowest UUID first).
                let entries = tx.search_catalog_entries()?;
                let mut all_paths = Vec::with_capacity(entries.len());
                let mut room_by_key = HashMap::with_capacity(entries.len());
                for (room, raw) in entries {
                    if let Ok(ws_path) = WorkspacePath::parse(&raw) {
                        // Keep the lowest-UUID winner on concurrent catalog conflicts.
                        room_by_key.entry(ws_path.comparison_key()).or_insert(room);
                        all_paths.push(ws_path);
                    }
                }
                let resolver = PathResolver::new(&all_paths);
                let (logical, existing, hint) =
                    match resolve_existing_with_hint(raw_path, &resolver) {
                        Ok(v) => v,
                        Err(err) => {
                            return Ok((ReadNoteOutcome::InvalidPath(err.to_string()), None));
                        }
                    };
                let Some(parsed) = existing else {
                    return Ok((ReadNoteOutcome::Missing { logical, hint }, None));
                };
                let Some(room) = room_by_key.get(&parsed.comparison_key()).cloned() else {
                    return Ok((ReadNoteOutcome::Missing { logical, hint }, None));
                };
                if !tx.contains(&room)? {
                    return Ok((ReadNoteOutcome::Missing { logical, hint }, None));
                }
                let (checkpoint, applied_version) = tx.load_with_version(&room)?;
                let text = checkpoint.document.get_text("content").to_string();
                let created_at_ms = notes_peer::note_created_at_ms(&checkpoint.document);
                let updated_at_ms = notes_peer::note_updated_at_ms(&checkpoint.document);

                let baseline_write = if let (Some(sid), Some(ver)) = (
                    session_id.map(str::trim).filter(|s| !s.is_empty()),
                    applied_version,
                ) {
                    let hash = sha256_hex(&text);
                    let key = parsed.comparison_key();
                    let unchanged = tx
                        .load_session_baseline_with_ts(sid, &key)?
                        .is_some_and(|(h, ts)| h == hash && ts == updated_at_ms);
                    if unchanged {
                        None
                    } else {
                        Some((sid.to_owned(), key, room.clone(), ver, hash, updated_at_ms))
                    }
                } else {
                    None
                };

                let display_path = canonical_tree_path_with_resolver(&parsed, &resolver);
                let note_id = room.strip_prefix("note/").unwrap_or(&room).to_string();
                let mut structured_map = if structured {
                    DocumentOutline::parse_with_resolver(&parsed, &text, Some(&resolver))
                        .and_then(|outline| {
                            outline.to_read_json(depth.unwrap_or(0), &|child_path| {
                                let Some(child_room) =
                                    room_by_key.get(&child_path.comparison_key())
                                else {
                                    return Ok(None);
                                };
                                if !tx.contains(child_room)? {
                                    return Ok(None);
                                }
                                let cp = tx.load(child_room)?;
                                Ok(Some(cp.document.get_text("content").to_string()))
                            })
                        })
                        .ok()
                        .and_then(|val| match val {
                            serde_json::Value::Object(map) => Some(map),
                            _ => None,
                        })
                } else {
                    None
                };

                if let Some(map) = structured_map.as_mut() {
                    let registry = notes_peer::plugins::PluginRegistry::compiled();
                    // Strip any YAML frontmatter keys that are owned by compiled plugins so
                    // raw YAML can never shadow plugin-owned metadata.
                    map.retain(|k, _| {
                        matches!(k.as_str(), "ok" | "path" | "title" | "content" | "note_id")
                            || registry.property_owner(k).is_none()
                    });
                    // Merge persisted plugin-owned properties from `plugin/<note_uuid>` for enabled plugins.
                    if let Ok(uuid) = uuid::Uuid::parse_str(&note_id) {
                        let plugin_room = notes_peer::plugins::note_data::plugin_data_room(uuid);
                        if tx.contains(&plugin_room)? {
                            let enabled_plugins =
                                notes_peer::plugins::config::enabled_plugins_with(
                                    |r| tx.contains(r),
                                    |r| tx.load(r),
                                )
                                .unwrap_or_default();
                            if !enabled_plugins.is_empty() {
                                let plugin_cp = tx.load(&plugin_room)?;
                                let extracted = registry.extract_note_properties_from_doc(
                                    &plugin_cp.document,
                                    Some(&enabled_plugins),
                                );
                                for prop in extracted {
                                    if !matches!(
                                        prop.key.as_str(),
                                        "ok" | "path" | "title" | "content" | "note_id"
                                    ) {
                                        map.insert(prop.key, serde_json::Value::String(prop.value));
                                    }
                                }
                            }
                        }
                    }
                }

                Ok((
                    ReadNoteOutcome::Found {
                        note_id,
                        display_path,
                        text,
                        created_at_ms,
                        updated_at_ms,
                        structured: structured_map,
                    },
                    baseline_write,
                ))
            })?
        };

        if let Some((sid, key, room, ver, hash, ts)) = baseline_write
            && let Ok(mut writer) = self.baseline_writer.lock()
        {
            let _ = writer.record_if_room_version_matches(&sid, &key, &room, &ver, &hash, ts);
        }

        Ok(outcome)
    }

    pub fn write_live_note(
        &self,
        path: &WorkspacePath,
        markdown: &str,
        commit_message: Option<&str>,
    ) -> Result<String> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not open folder checkpoints"))?;
        crate::write_tx::write_live_note_to_store(
            &mut store,
            &self.files,
            path,
            markdown,
            commit_message,
        )
    }

    pub fn delete_live_note(&self, path: &WorkspacePath) -> Result<()> {
        let mut store = self
            .store
            .lock()
            .map_err(|_| anyhow::anyhow!("could not open folder checkpoints"))?;
        let catalog_doc = store.load(CATALOG_ROOM)?;
        let catalog = Catalog::load(&catalog_doc.document)?;
        let claims = catalog.claims();
        if let Some(matches) = claims.get(&path.comparison_key()) {
            for entry in matches {
                catalog.delete(&catalog_doc.document, entry.document)?;
                let room = format!("note/{}", entry.document);
                if let Some(mut job) = store.projection(&room)? {
                    if let Some(expected_hex) = job.expected.as_deref() {
                        let expected = blake3::Hash::from_hex(expected_hex)?;
                        let _ = self.files.remove_if_unmodified(&entry.path, expected);
                    }
                    job.expected = None;
                    job.pending = false;
                    store.save_with_projection(&[(CATALOG_ROOM, &catalog_doc)], Some(&job))?;
                } else {
                    store.save(CATALOG_ROOM, &catalog_doc)?;
                }
            }
        }
        Ok(())
    }
}

impl RoomStore for FolderWorkspace {
    fn load_room(&mut self, room: &str) -> Result<RoomCheckpoint> {
        self.with_projection(|projection| projection.load_room(room))
    }

    fn persist_room(&mut self, room: &str, checkpoint: &RoomCheckpoint) -> Result<()> {
        self.with_projection(|projection| projection.persist_room(room, checkpoint))
    }
}
