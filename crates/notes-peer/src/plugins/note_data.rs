//! Per-note plugin CRDT sidecar storage (`plugin/<note_uuid>`) and Unicode-safe
//! Loro `TextAnchor` creation & resolution.
//!
//! Each note with plugin sidecar data gets a sibling Loro room `plugin/<note_uuid>`
//! registered in `PLUGIN_DATA_ROOM` (`"plugin_data"`), mirroring `SETTINGS_ROOM` +
//! `settings/<uuid>`. Prose history, unread/unseen badges, and `.md` disk projection
//! remain structurally isolated from plugin writes, while property-changing writes
//! feed unified `note.updated` change detection alongside `note/<note_uuid>`.

use std::collections::BTreeSet;
use std::sync::Mutex;

use anyhow::{Context, Result};
use loro::{
    LoroDoc, LoroMap, LoroValue, ValueOrContainer,
    cursor::{Cursor, PosType, Side},
};
use spiti_plugin_api::{
    PluginError, PluginNoteEntry, PluginNotePatch, PluginNoteSnapshot, PluginNoteStore,
    PrepareNotePatch, ResolvedAnchorStatus, ResolvedTextAnchor, TextAnchor,
};
use uuid::Uuid;

use crate::{
    checkpoint::{CheckpointStore, NoteActionReceiptWrite},
    workspace::{NOTE_CONTENT_TEXT, read_note_content},
};

/// Catalog room listing active `note_uuid`s that have a `plugin/<note_uuid>` room.
pub const PLUGIN_DATA_ROOM: &str = "plugin_data";
pub const PLUGIN_DATA_ROOM_PREFIX: &str = "plugin/";

const PLUGIN_CATALOG_MAP: &str = "notes";
const CONTEXT_CHARS: usize = 32;

pub fn plugin_data_room(note_id: Uuid) -> String {
    format!("{PLUGIN_DATA_ROOM_PREFIX}{note_id}")
}

pub fn parse_plugin_data_room(room: &str) -> Option<Uuid> {
    let id = room
        .strip_prefix(PLUGIN_DATA_ROOM_PREFIX)
        .and_then(|raw| Uuid::parse_str(raw).ok())?;
    (room == plugin_data_room(id)).then_some(id)
}

/// Atomically moves a note's sibling `plugin/<old_note_id>` CRDT room to `plugin/<new_note_id>`
/// when a note changes catalog document UUID, updating `PLUGIN_DATA_ROOM` (adding `new_note_id`
/// and removing `old_note_id`), deleting the orphaned `plugin/<old_note_id>` checkpoint, and
/// keeping the SQLite search index in sync in one transaction.
pub fn copy_plugin_data_on_move(
    store: &mut CheckpointStore,
    old_note_id: Uuid,
    new_note_id: Uuid,
) -> Result<bool> {
    if old_note_id == new_note_id {
        return Ok(false);
    }
    let old_room = plugin_data_room(old_note_id);
    if !store.contains(&old_room)? {
        return Ok(false);
    }
    let old_cp = store.load(&old_room)?;
    let snapshot = old_cp
        .document
        .export(loro::ExportMode::Snapshot)
        .context("export plugin data snapshot for move")?;
    let new_room = plugin_data_room(new_note_id);
    let new_cp = store.load(&new_room)?;
    new_cp
        .document
        .import(&snapshot)
        .context("import plugin data snapshot for moved note")?;

    let catalog_doc = store.load(PLUGIN_DATA_ROOM)?;
    let added = PluginDataCatalog::mark_active(&catalog_doc.document, new_note_id)?;
    let removed = PluginDataCatalog::remove(&catalog_doc.document, old_note_id)?;
    if added || removed {
        store.save_and_delete_rooms(
            &[
                (PLUGIN_DATA_ROOM, &catalog_doc),
                (new_room.as_str(), &new_cp),
            ],
            &[old_room.as_str()],
        )?;
    } else {
        store.save_and_delete_rooms(&[(new_room.as_str(), &new_cp)], &[old_room.as_str()])?;
    }
    Ok(true)
}

/// Tiny Loro catalog of note UUIDs that have a sibling `plugin/<note_uuid>` room.
pub struct PluginDataCatalog;

impl PluginDataCatalog {
    pub fn active_note_ids(doc: &LoroDoc) -> Vec<Uuid> {
        let map = doc.get_map(PLUGIN_CATALOG_MAP);
        let mut ids = Vec::new();
        map.for_each(|key, val| {
            let active = matches!(val, ValueOrContainer::Value(LoroValue::Bool(true)));
            if active && let Ok(id) = Uuid::parse_str(key) {
                ids.push(id);
            }
        });
        ids.sort();
        ids
    }

    pub fn contains(doc: &LoroDoc, note_id: Uuid) -> bool {
        let map = doc.get_map(PLUGIN_CATALOG_MAP);
        matches!(
            map.get(&note_id.to_string()),
            Some(ValueOrContainer::Value(LoroValue::Bool(true)))
        )
    }

    pub fn mark_active(doc: &LoroDoc, note_id: Uuid) -> Result<bool> {
        if Self::contains(doc, note_id) {
            return Ok(false);
        }
        let map = doc.get_map(PLUGIN_CATALOG_MAP);
        map.insert(&note_id.to_string(), true)
            .context("mark plugin data room active")?;
        doc.commit();
        Ok(true)
    }

    pub fn remove(doc: &LoroDoc, note_id: Uuid) -> Result<bool> {
        if !Self::contains(doc, note_id) {
            return Ok(false);
        }
        let map = doc.get_map(PLUGIN_CATALOG_MAP);
        map.delete(&note_id.to_string())
            .context("remove plugin data room from catalog")?;
        doc.commit();
        Ok(true)
    }
}

/// Validates a plugin ID or entry key before using it as a Loro container/map key.
fn validate_key(label: &str, value: &str) -> Result<(), PluginError> {
    if value.is_empty() || value.len() > 128 || value.contains('/') || value.contains('\0') {
        return Err(PluginError::InvalidAction(format!(
            "invalid {label}: {value:?}"
        )));
    }
    Ok(())
}

fn store_failure(error: impl std::fmt::Display) -> PluginError {
    PluginError::ProviderFailure(error.to_string())
}

struct NoteActionSnapshot {
    note_id: Uuid,
    note: LoroDoc,
    entries: Vec<PluginNoteEntry>,
    note_version: Vec<u8>,
    text_revision: Vec<u8>,
    sidecar_version: Option<Vec<u8>>,
}

impl PluginNoteSnapshot for NoteActionSnapshot {
    fn document_id(&self) -> Option<String> {
        Some(self.note_id.to_string())
    }

    fn markdown(&self) -> Option<String> {
        Some(read_note_content(&self.note))
    }

    fn text_revision(&self) -> Option<&[u8]> {
        Some(&self.text_revision)
    }

    fn entries(&self) -> &[PluginNoteEntry] {
        &self.entries
    }

    fn create_text_anchor(&self, start: u32, end: u32) -> Result<TextAnchor, PluginError> {
        create_anchor_in_doc(&self.note, start, end)
    }

    fn resolve_text_anchors(
        &self,
        anchors: &[TextAnchor],
    ) -> Result<Vec<ResolvedTextAnchor>, PluginError> {
        Ok(anchors
            .iter()
            .map(|anchor| resolve_anchor_in_doc(&self.note, anchor))
            .collect())
    }
}

type CheckActionAdmission<'a> =
    dyn Fn(&mut CheckpointStore) -> Result<(), PluginError> + Send + Sync + 'a;

/// The host compares the parsed JSON payload together with the registered action.
pub(crate) struct NoteActionAttempt {
    pub incarnation: Uuid,
    pub identity: String,
    pub request: serde_json::Value,
}

#[derive(serde::Serialize, serde::Deserialize)]
struct StoredNoteActionReceipt {
    request: serde_json::Value,
    result: serde_json::Value,
}

/// Owns the execution fence independently of the caller awaiting the response.
struct RunningNoteAction<'a> {
    store: &'a Mutex<CheckpointStore>,
    key: String,
}

impl Drop for RunningNoteAction<'_> {
    fn drop(&mut self) {
        if let Ok(mut store) = self.store.lock() {
            store.running_note_actions.remove(&self.key);
        }
    }
}

/// Host implementation of `spiti_plugin_api::PluginNoteStore` backed by
/// `CheckpointStore`'s sibling `plugin/<note_uuid>` room and `note/<note_uuid>`.
pub struct LoroPluginNoteStore<'a> {
    store: &'a Mutex<CheckpointStore>,
    note_id: Uuid,
    logical_path: String,
    commit_message: Option<String>,
    local_origin: Option<u64>,
    mutated: std::sync::atomic::AtomicBool,
    attempt: Option<NoteActionAttempt>,
    admission: Option<(&'a str, Box<CheckActionAdmission<'a>>)>,
}

impl<'a> LoroPluginNoteStore<'a> {
    pub fn new(store: &'a Mutex<CheckpointStore>, note_id: Uuid, logical_path: String) -> Self {
        Self {
            store,
            note_id,
            logical_path,
            commit_message: None,
            local_origin: None,
            mutated: std::sync::atomic::AtomicBool::new(false),
            attempt: None,
            admission: None,
        }
    }

    pub fn with_commit_message(mut self, commit_message: Option<String>) -> Self {
        self.commit_message = commit_message;
        self
    }

    pub fn with_journal_publication(mut self, enabled: bool) -> Self {
        if enabled {
            self.local_origin = None;
        }
        self
    }

    pub fn with_local_origin(mut self, origin_id: u64) -> Self {
        self.local_origin = Some(origin_id);
        self
    }

    pub(crate) fn with_action_admission(
        mut self,
        plugin_id: &'a str,
        check: impl Fn(&mut CheckpointStore) -> Result<(), PluginError> + Send + Sync + 'a,
    ) -> Self {
        self.admission = Some((plugin_id, Box::new(check)));
        self
    }

    pub(crate) fn with_attempt(mut self, attempt: Option<NoteActionAttempt>) -> Self {
        self.attempt = attempt;
        self
    }

    pub fn did_mutate(&self) -> bool {
        self.mutated.load(std::sync::atomic::Ordering::Relaxed)
    }

    pub(crate) fn revalidate_action_admission(&self) -> Result<(), PluginError> {
        let (_, admit) = self
            .admission
            .as_ref()
            .ok_or_else(|| PluginError::CapabilityDenied("the note is unavailable".into()))?;
        let mut store = self.store.lock().map_err(store_failure)?;
        admit(&mut store)
    }

    fn plugin_map(doc: &LoroDoc, plugin_id: &str) -> LoroMap {
        doc.get_map(format!("plugin:{plugin_id}"))
    }

    fn entries(doc: &LoroDoc, plugin_id: &str) -> Vec<PluginNoteEntry> {
        let map = Self::plugin_map(doc, plugin_id);
        let mut entries = Vec::new();
        map.for_each(|key, val| {
            if let ValueOrContainer::Value(LoroValue::String(s)) = val {
                entries.push(PluginNoteEntry {
                    key: key.to_string(),
                    value_json: s.to_string(),
                });
            }
        });
        entries.sort_by(|a, b| a.key.cmp(&b.key));
        entries
    }

    fn version(store: &CheckpointStore, room: &str) -> Result<Option<Vec<u8>>, PluginError> {
        store.applied_version_header(room).map_err(store_failure)
    }

    fn validate_patch(plugin_id: &str, patch: &PluginNotePatch) -> Result<(), PluginError> {
        validate_key("plugin_id", plugin_id)?;
        let mut keys = BTreeSet::new();
        for key in patch
            .upserts
            .iter()
            .map(|entry| &entry.key)
            .chain(&patch.deletes)
        {
            validate_key("entry key", key)?;
            if !keys.insert(key) {
                return Err(PluginError::InvalidAction(format!(
                    "duplicate entry key: {key:?}"
                )));
            }
        }
        Ok(())
    }

    fn save_patch(
        &self,
        guard: &mut CheckpointStore,
        room: &str,
        plugin_id: &str,
        patch: &PluginNotePatch,
        receipt: Option<NoteActionReceiptWrite<'_>>,
    ) -> Result<(), PluginError> {
        let checkpoint = guard.load(room).map_err(store_failure)?;
        let map = Self::plugin_map(&checkpoint.document, plugin_id);
        let mut changed = false;
        for entry in &patch.upserts {
            if matches!(
                map.get(&entry.key),
                Some(ValueOrContainer::Value(LoroValue::String(existing)))
                    if existing.as_ref() == entry.value_json
            ) {
                continue;
            }
            map.insert(&entry.key, entry.value_json.as_str())
                .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
            changed = true;
        }

        for key in &patch.deletes {
            if map.get(key).is_some() {
                map.delete(key).map_err(store_failure)?;
                changed = true;
            }
        }
        if !changed && patch.upserts.is_empty() {
            return Ok(());
        }
        let catalog_doc = guard.load(PLUGIN_DATA_ROOM).map_err(store_failure)?;
        let catalog_changed = PluginDataCatalog::mark_active(&catalog_doc.document, self.note_id)
            .map_err(store_failure)?;
        if !changed {
            if catalog_changed {
                guard
                    .save(PLUGIN_DATA_ROOM, &catalog_doc)
                    .map_err(store_failure)?;
            }
            return Ok(());
        }

        if let Some(msg) = &self.commit_message {
            checkpoint.document.set_next_commit_message(msg);
        }
        checkpoint.document.commit();

        if let Some(receipt) = receipt {
            let checkpoints = [(PLUGIN_DATA_ROOM, &catalog_doc), (room, &checkpoint)];
            let checkpoints = if catalog_changed {
                &checkpoints[..]
            } else {
                &checkpoints[1..]
            };
            guard
                .save_with_note_action_receipt(checkpoints, receipt)
                .map_err(store_failure)?;
        } else if catalog_changed {
            guard
                .save_all_with_local_origin(
                    &[(PLUGIN_DATA_ROOM, &catalog_doc), (room, &checkpoint)],
                    self.local_origin,
                )
                .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
        } else {
            guard
                .save_with_local_origin(room, &checkpoint, self.local_origin)
                .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
        }
        self.mutated
            .store(true, std::sync::atomic::Ordering::Relaxed);
        Ok(())
    }
}

impl PluginNoteStore for LoroPluginNoteStore<'_> {
    fn note_logical_path(&self) -> &str {
        &self.logical_path
    }

    fn read_entries(&self, plugin_id: &str) -> Result<Vec<PluginNoteEntry>, PluginError> {
        validate_key("plugin_id", plugin_id)?;
        let room = plugin_data_room(self.note_id);
        let guard = self
            .store
            .lock()
            .map_err(|_| PluginError::ProviderFailure("checkpoint store lock poisoned".into()))?;
        if !guard
            .contains(&room)
            .map_err(|e| PluginError::ProviderFailure(e.to_string()))?
        {
            return Ok(Vec::new());
        }
        let checkpoint = guard
            .load(&room)
            .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
        Ok(Self::entries(&checkpoint.document, plugin_id))
    }

    fn read_entry(&self, plugin_id: &str, key: &str) -> Result<Option<String>, PluginError> {
        validate_key("plugin_id", plugin_id)?;
        validate_key("entry key", key)?;
        let room = plugin_data_room(self.note_id);
        let guard = self
            .store
            .lock()
            .map_err(|_| PluginError::ProviderFailure("checkpoint store lock poisoned".into()))?;
        if !guard
            .contains(&room)
            .map_err(|e| PluginError::ProviderFailure(e.to_string()))?
        {
            return Ok(None);
        }
        let checkpoint = guard
            .load(&room)
            .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
        let map = Self::plugin_map(&checkpoint.document, plugin_id);
        Ok(match map.get(key) {
            Some(ValueOrContainer::Value(LoroValue::String(s))) => Some(s.to_string()),
            _ => None,
        })
    }

    fn upsert_entries(
        &self,
        plugin_id: &str,
        entries: &[PluginNoteEntry],
    ) -> Result<(), PluginError> {
        let patch = PluginNotePatch {
            upserts: entries.to_vec(),
            deletes: Vec::new(),
        };
        Self::validate_patch(plugin_id, &patch)?;
        if entries.is_empty() {
            return Ok(());
        }
        let room = plugin_data_room(self.note_id);
        let mut guard = self.store.lock().map_err(store_failure)?;
        self.save_patch(&mut guard, &room, plugin_id, &patch, None)
    }

    fn apply_conditional_patch(
        &self,
        plugin_id: &str,
        prepare: &PrepareNotePatch<'_>,
    ) -> Result<serde_json::Value, PluginError> {
        let (namespace, admit) = self.admission.as_ref().ok_or_else(|| {
            PluginError::CapabilityDenied("conditional note writes require admission".into())
        })?;
        if *namespace != plugin_id {
            return Err(PluginError::CapabilityDenied(
                "foreign plugin namespace".into(),
            ));
        }
        validate_key("plugin_id", plugin_id)?;
        let room = plugin_data_room(self.note_id);
        let note_room = crate::workspace::note_room(self.note_id);
        // Acquire the execution slot only after an admitted exact receipt lookup.
        // Keep it through preparation and all stale-snapshot retries.
        let mut execution = None;
        for _ in 0..8 {
            let snapshot = {
                let mut guard = self.store.lock().map_err(store_failure)?;
                admit(&mut guard)?;
                if let Some(attempt) = &self.attempt {
                    if let Some(bytes) = guard
                        .note_action_receipt(self.note_id, &attempt.identity)
                        .map_err(store_failure)?
                    {
                        let receipt: StoredNoteActionReceipt =
                            serde_json::from_slice(&bytes).map_err(store_failure)?;
                        if receipt.request != attempt.request {
                            return Err(store_failure(
                                "The original review submission must be used.",
                            ));
                        }
                        return Ok(receipt.result);
                    }
                    if execution.is_none() {
                        if guard.incarnation() != attempt.incarnation {
                            return Err(store_failure("The original review store is unavailable."));
                        }
                        let key = format!("{}/{}", self.note_id, attempt.identity);
                        if !guard.running_note_actions.insert(key.clone()) {
                            return Err(store_failure(
                                "The original review submission is still running.",
                            ));
                        }
                        execution = Some(RunningNoteAction {
                            store: self.store,
                            key,
                        });
                    }
                }
                let note_version = Self::version(&guard, &note_room)?
                    .ok_or_else(|| PluginError::NotFound("the note is unavailable".into()))?;
                let note = guard.load(&note_room).map_err(store_failure)?.document;
                let sidecar_version = Self::version(&guard, &room)?;
                let entries = if sidecar_version.is_some() {
                    let sidecar = guard.load(&room).map_err(store_failure)?;
                    Self::entries(&sidecar.document, plugin_id)
                } else {
                    Vec::new()
                };
                let mut text_revision = guard.incarnation().as_bytes().to_vec();
                text_revision.extend_from_slice(&note_version);
                NoteActionSnapshot {
                    text_revision,
                    note_id: self.note_id,
                    note,
                    entries,
                    note_version,
                    sidecar_version,
                }
            };

            let prepared = prepare(&snapshot);
            let mut guard = self.store.lock().map_err(store_failure)?;
            admit(&mut guard)?;
            if Self::version(&guard, &note_room)?.as_ref() != Some(&snapshot.note_version)
                || Self::version(&guard, &room)? != snapshot.sidecar_version
            {
                continue;
            }

            let (patch, result) = prepared?;
            Self::validate_patch(plugin_id, &patch)?;
            if !patch.upserts.is_empty() || !patch.deletes.is_empty() {
                let envelope = self
                    .attempt
                    .as_ref()
                    .map(|attempt| {
                        serde_json::to_vec(&StoredNoteActionReceipt {
                            request: attempt.request.clone(),
                            result: result.clone(),
                        })
                    })
                    .transpose()
                    .map_err(store_failure)?;
                let receipt =
                    self.attempt
                        .as_ref()
                        .zip(envelope.as_deref())
                        .map(|(attempt, envelope)| NoteActionReceiptWrite {
                            document: self.note_id,
                            identity: &attempt.identity,
                            envelope,
                        });
                self.save_patch(&mut guard, &room, plugin_id, &patch, receipt)
                    .map_err(|error| {
                        PluginError::InvalidAction(format!("Could not save the review: {error}"))
                    })?;
            }
            return Ok(result);
        }
        Err(PluginError::ProviderFailure(
            "the note kept changing while saving; retry the action".into(),
        ))
    }

    fn delete_entry(&self, plugin_id: &str, key: &str) -> Result<bool, PluginError> {
        validate_key("plugin_id", plugin_id)?;
        validate_key("entry key", key)?;
        let room = plugin_data_room(self.note_id);
        let mut guard = self
            .store
            .lock()
            .map_err(|_| PluginError::ProviderFailure("checkpoint store lock poisoned".into()))?;
        if !guard
            .contains(&room)
            .map_err(|e| PluginError::ProviderFailure(e.to_string()))?
        {
            return Ok(false);
        }
        let checkpoint = guard
            .load(&room)
            .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
        let map = Self::plugin_map(&checkpoint.document, plugin_id);
        if map.get(key).is_none() {
            return Ok(false);
        }
        map.delete(key)
            .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
        if let Some(msg) = &self.commit_message {
            checkpoint.document.set_next_commit_message(msg);
        }
        checkpoint.document.commit();
        guard
            .save_with_local_origin(&room, &checkpoint, self.local_origin)
            .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
        self.mutated
            .store(true, std::sync::atomic::Ordering::Relaxed);
        Ok(true)
    }

    fn create_text_anchor(
        &self,
        utf16_start: u32,
        utf16_end: u32,
    ) -> Result<TextAnchor, PluginError> {
        let note_room = format!("note/{}", self.note_id);
        let guard = self
            .store
            .lock()
            .map_err(|_| PluginError::ProviderFailure("checkpoint store lock poisoned".into()))?;
        let checkpoint = guard
            .load(&note_room)
            .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
        create_anchor_in_doc(&checkpoint.document, utf16_start, utf16_end)
    }

    fn resolve_text_anchors(
        &self,
        anchors: &[TextAnchor],
    ) -> Result<Vec<ResolvedTextAnchor>, PluginError> {
        if anchors.is_empty() {
            return Ok(Vec::new());
        }
        let note_room = format!("note/{}", self.note_id);
        let guard = self
            .store
            .lock()
            .map_err(|_| PluginError::ProviderFailure("checkpoint store lock poisoned".into()))?;
        let checkpoint = guard
            .load(&note_room)
            .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
        Ok(anchors
            .iter()
            .map(|anchor| resolve_anchor_in_doc(&checkpoint.document, anchor))
            .collect())
    }
}

/// Creates a Unicode-safe `TextAnchor` (point or range) against a note's `LoroDoc`.
///
/// Explicitly converts Swift/JS UTF-16 offsets to Loro Unicode scalar offsets via
/// `LoroText::convert_pos`, preventing silent drift on emoji / non-BMP text.
pub fn create_anchor_in_doc(
    doc: &LoroDoc,
    utf16_start: u32,
    utf16_end: u32,
) -> Result<TextAnchor, PluginError> {
    let text = doc.get_text(NOTE_CONTENT_TEXT);
    let content = read_note_content(doc);
    let max_utf16 = text.len_utf16();

    let start_u16 = (utf16_start.min(utf16_end) as usize).min(max_utf16);
    let end_u16 = (utf16_start.max(utf16_end) as usize).min(max_utf16);

    let start_unicode = utf16_to_unicode(&text, start_u16);
    let end_unicode = utf16_to_unicode(&text, end_u16);

    let start_cursor = text
        .get_cursor(start_unicode, Side::Right)
        .map(|c| c.encode())
        .unwrap_or_default();
    let end_cursor = text
        .get_cursor(end_unicode, Side::Left)
        .map(|c| c.encode())
        .unwrap_or_default();

    let start_byte = utf16_to_byte_offset(&content, start_u16);
    let end_byte = utf16_to_byte_offset(&content, end_u16);
    let exact = content[start_byte..end_byte].to_string();
    let prefix = take_last_chars(&content[..start_byte], CONTEXT_CHARS);
    let suffix = take_first_chars(&content[end_byte..], CONTEXT_CHARS);

    Ok(TextAnchor {
        start_cursor,
        end_cursor,
        exact,
        prefix,
        suffix,
        hint_utf16_start: start_u16 as u32,
    })
}

/// Resolves a `TextAnchor` against the current note `LoroDoc`, returning UTF-16 offsets.
pub fn resolve_anchor_in_doc(doc: &LoroDoc, anchor: &TextAnchor) -> ResolvedTextAnchor {
    let text = doc.get_text(NOTE_CONTENT_TEXT);
    let content = read_note_content(doc);
    let resolved_start = decode_cursor_utf16(doc, &text, &anchor.start_cursor);
    let resolved_end = decode_cursor_utf16(doc, &text, &anchor.end_cursor);
    let cursor_range = if anchor.exact.is_empty() {
        resolved_start.or(resolved_end).map(|pos| (pos, pos))
    } else {
        resolved_start.zip(resolved_end).filter(|&(start, end)| {
            start < end
                && !content[utf16_to_byte_offset(&content, start as usize)
                    ..utf16_to_byte_offset(&content, end as usize)]
                    .trim()
                    .is_empty()
        })
    };
    let (status, range) = if let Some(range) = cursor_range {
        (ResolvedAnchorStatus::Resolved, Some(range))
    } else if let Some(range) = find_fallback(&content, anchor) {
        (ResolvedAnchorStatus::Fallback, Some(range))
    } else {
        (ResolvedAnchorStatus::Orphaned, None)
    };
    ResolvedTextAnchor {
        status,
        utf16_start: range.map(|(start, _)| start),
        utf16_end: range.map(|(_, end)| end),
        exact: anchor.exact.clone(),
    }
}

fn utf16_to_unicode(text: &loro::LoroText, utf16_pos: usize) -> usize {
    if utf16_pos >= text.len_utf16() {
        return text.len_unicode();
    }
    if let Some(pos) = text.convert_pos(utf16_pos, PosType::Utf16, PosType::Unicode) {
        return pos;
    }
    if utf16_pos > 0
        && let Some(pos) = text.convert_pos(utf16_pos - 1, PosType::Utf16, PosType::Unicode)
    {
        return pos;
    }
    text.len_unicode()
}

fn decode_cursor_utf16(doc: &LoroDoc, text: &loro::LoroText, bytes: &[u8]) -> Option<u32> {
    if bytes.is_empty() {
        return None;
    }
    let cursor = Cursor::decode(bytes).ok()?;
    let result = doc.get_cursor_pos(&cursor).ok()?;
    let unicode_pos = result.current.pos.min(text.len_unicode());
    let utf16_pos = if unicode_pos >= text.len_unicode() {
        text.len_utf16()
    } else {
        text.convert_pos(unicode_pos, PosType::Unicode, PosType::Utf16)?
    };
    u32::try_from(utf16_pos).ok()
}

fn utf16_to_byte_offset(s: &str, target_utf16: usize) -> usize {
    let mut u16_count = 0usize;
    for (byte_idx, ch) in s.char_indices() {
        if u16_count >= target_utf16 {
            return byte_idx;
        }
        u16_count += ch.len_utf16();
    }
    s.len()
}

fn take_last_chars(s: &str, max_chars: usize) -> String {
    let chars: Vec<char> = s.chars().collect();
    let start = chars.len().saturating_sub(max_chars);
    chars[start..].iter().collect()
}

fn take_first_chars(s: &str, max_chars: usize) -> String {
    s.chars().take(max_chars).collect()
}

fn find_fallback(content: &str, anchor: &TextAnchor) -> Option<(u32, u32)> {
    let point = anchor.exact.is_empty();
    if point && anchor.prefix.is_empty() && anchor.suffix.is_empty() {
        return None;
    }

    let quote_len = anchor.exact.encode_utf16().count() as u32;
    let mut offset = 0u32;
    let mut best = None;
    let mut tied = false;
    for (byte, width) in content
        .char_indices()
        .map(|(byte, ch)| (byte, ch.len_utf16() as u32))
        .chain(std::iter::once((content.len(), 0)))
    {
        let start = offset;
        offset += width;
        let before = &content[..byte];
        let tail = &content[byte..];
        let Some(after) = tail.strip_prefix(&anchor.exact) else {
            continue;
        };
        if point
            && (anchor.prefix.is_empty() || !before.ends_with(&anchor.prefix))
            && (anchor.suffix.is_empty() || !after.starts_with(&anchor.suffix))
        {
            continue;
        }
        let score =
            common_suffix_len(before, &anchor.prefix) + common_prefix_len(after, &anchor.suffix);
        let rank = (
            score,
            std::cmp::Reverse(start.abs_diff(anchor.hint_utf16_start)),
        );
        match best {
            Some((best_rank, _)) if rank < best_rank => {}
            Some((best_rank, _)) if rank == best_rank => tied = true,
            _ => {
                best = Some((rank, start));
                tied = false;
            }
        }
    }
    best.filter(|_| !tied)
        .map(|(_, start)| (start, start + quote_len))
}

fn common_suffix_len(a: &str, b: &str) -> usize {
    a.chars()
        .rev()
        .zip(b.chars().rev())
        .take_while(|(x, y)| x == y)
        .count()
}

fn common_prefix_len(a: &str, b: &str) -> usize {
    a.chars().zip(b.chars()).take_while(|(x, y)| x == y).count()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::workspace::write_note_content;

    #[test]
    fn emoji_utf16_offsets_roundtrip_without_drift() {
        let doc = LoroDoc::new();
        // "🎉 Hello 🌍 world!"
        // 🎉 = 2 UTF-16 units (1 scalar), " Hello " = 7, 🌍 = 2 UTF-16 units (1 scalar), " world!" = 7
        let md = "🎉 Hello 🌍 world!";
        write_note_content(&doc, md).unwrap();

        // Select "world" — UTF-16 offset: 2 ("🎉") + 7 (" Hello ") + 2 ("🌍") + 1 (" ") = 12..17
        let anchor = create_anchor_in_doc(&doc, 12, 17).unwrap();
        assert_eq!(anchor.exact, "world");
        let resolved = resolve_anchor_in_doc(&doc, &anchor);
        assert_eq!(resolved.status, ResolvedAnchorStatus::Resolved);
        assert_eq!(resolved.utf16_start, Some(12));
        assert_eq!(resolved.utf16_end, Some(17));

        // Prepend another emoji ("🚀 ") — shifts UTF-16 offset by +3 (2 + 1)
        write_note_content(&doc, "🚀 🎉 Hello 🌍 world!").unwrap();
        let shifted = resolve_anchor_in_doc(&doc, &anchor);
        assert_eq!(shifted.status, ResolvedAnchorStatus::Resolved);
        assert_eq!(shifted.utf16_start, Some(15));
        assert_eq!(shifted.utf16_end, Some(20));
    }

    #[test]
    fn point_anchor_survives_edits_before_and_after() {
        let doc = LoroDoc::new();
        write_note_content(&doc, "Alpha Beta Gamma").unwrap();
        // Caret right before "Beta" (offset 6)
        let anchor = create_anchor_in_doc(&doc, 6, 6).unwrap();
        assert!(anchor.exact.is_empty());

        write_note_content(&doc, "Prefix Alpha Beta Gamma Suffix").unwrap();
        let resolved = resolve_anchor_in_doc(&doc, &anchor);
        assert_eq!(resolved.status, ResolvedAnchorStatus::Resolved);
        assert_eq!(resolved.utf16_start, Some(13));
        assert_eq!(resolved.utf16_end, Some(13));
    }

    #[test]
    fn fallback_disambiguates_duplicate_quotes_and_orphans_deleted_text() {
        let doc = LoroDoc::new();
        let md = "First target here.\nSecond target here.\nThird target here.";
        write_note_content(&doc, md).unwrap();
        // Anchor second "target" (starts at UTF-16 offset 26)
        let start = md.find("Second target").unwrap() as u32 + 7;
        let anchor = create_anchor_in_doc(&doc, start, start + 6).unwrap();
        assert_eq!(anchor.exact, "target");

        // Simulate full-text replacement on a fresh doc (invalidating old Loro cursors)
        let fresh_doc = LoroDoc::new();
        write_note_content(&fresh_doc, md).unwrap();
        let fallback = resolve_anchor_in_doc(&fresh_doc, &anchor);
        assert_eq!(fallback.status, ResolvedAnchorStatus::Fallback);
        assert_eq!(fallback.utf16_start, Some(start));
        assert_eq!(fallback.utf16_end, Some(start + 6));

        // Delete the quoted text completely -> Orphaned
        write_note_content(&fresh_doc, "Completely rewritten document.").unwrap();
        let orphaned = resolve_anchor_in_doc(&fresh_doc, &anchor);
        assert_eq!(orphaned.status, ResolvedAnchorStatus::Orphaned);
        assert_eq!(orphaned.utf16_start, None);
        assert_eq!(orphaned.exact, "target");
    }

    #[test]
    fn text_and_point_fallback_require_a_unique_winner() {
        let document = LoroDoc::new();
        write_note_content(&document, "😀 x target yx target y").unwrap();
        for (exact, suffix, midpoint, left) in [("target", " y", 10, 5), ("", "target y", 10, 5)] {
            let mut anchor = TextAnchor {
                start_cursor: Vec::new(),
                end_cursor: Vec::new(),
                exact: exact.into(),
                prefix: "x ".into(),
                suffix: suffix.into(),
                hint_utf16_start: midpoint,
            };
            let ambiguous = resolve_anchor_in_doc(&document, &anchor);
            assert_eq!(ambiguous.status, ResolvedAnchorStatus::Orphaned);
            assert_eq!(ambiguous.utf16_start, None);
            assert_eq!(ambiguous.utf16_end, None);
            assert_eq!(ambiguous.exact, exact);

            anchor.hint_utf16_start = left + 1;
            let resolved = resolve_anchor_in_doc(&document, &anchor);
            assert_eq!(resolved.status, ResolvedAnchorStatus::Fallback);
            assert_eq!(resolved.utf16_start, Some(left));
            assert_eq!(resolved.utf16_end, Some(left + exact.len() as u32));
        }
    }

    #[test]
    fn conditional_patch_rechecks_stale_writes_and_rejections() {
        for originally_rejected in [false, true] {
            let tmp = tempfile::tempdir().unwrap();
            let store = Mutex::new(CheckpointStore::open(&tmp.path().join("db.sqlite")).unwrap());
            let note_id = Uuid::new_v4();
            let note_room = crate::workspace::note_room(note_id);
            {
                let mut guard = store.lock().unwrap();
                let checkpoint = guard.load(&note_room).unwrap();
                write_note_content(&checkpoint.document, "😀 A passage").unwrap();
                guard.save(&note_room, &checkpoint).unwrap();
            }
            let note = LoroPluginNoteStore::new(&store, note_id, "/test".into())
                .with_action_admission("pad", |_| Ok(()));
            let preparations = std::cell::Cell::new(0);
            let result = note.apply_conditional_patch("pad", &|snapshot| {
                preparations.set(preparations.get() + 1);
                let patch = |value: &str| PluginNotePatch {
                    upserts: vec![PluginNoteEntry {
                        key: "t-root:reply".into(),
                        value_json: value.into(),
                    }],
                    deletes: Vec::new(),
                };
                if snapshot.entries().is_empty() {
                    note.upsert_entry("pad", "t-root", r#""concurrent root""#)?;
                    if originally_rejected {
                        return Err(PluginError::NotFound("root missing".into()));
                    }
                    return Ok((patch(r#""stale""#), serde_json::Value::Null));
                }
                Ok((patch(r#""prepared again""#), serde_json::json!("current")))
            });
            assert_eq!(result.unwrap(), serde_json::json!("current"));
            assert_eq!(preparations.get(), 2);
            assert_eq!(
                note.read_entry("pad", "t-root:reply").unwrap().as_deref(),
                Some(r#""prepared again""#)
            );
        }
    }

    #[test]
    fn exact_receipt_settles_after_execution_and_survives_root_deletion() {
        let root = tempfile::tempdir().unwrap();
        let db_path = root.path().join("live.sqlite");
        let store = Mutex::new(CheckpointStore::open(&db_path).unwrap());
        let note_id = Uuid::new_v4();
        let room = crate::workspace::note_room(note_id);
        let incarnation = {
            let mut store = store.lock().unwrap();
            let checkpoint = store.load(&room).unwrap();
            write_note_content(&checkpoint.document, "A passage").unwrap();
            store.save(&room, &checkpoint).unwrap();
            store.incarnation()
        };
        let open = |request| {
            LoroPluginNoteStore::new(&store, note_id, "/test".into())
                .with_action_admission("pad", |_| Ok(()))
                .with_attempt(Some(NoteActionAttempt {
                    incarnation,
                    identity: "attempt".into(),
                    request,
                }))
        };
        let request = serde_json::json!({"body": "frozen"});
        let paused = std::sync::Barrier::new(2);
        let resume = std::sync::Barrier::new(2);
        let committed = serde_json::json!({"root": "t-receipt"});
        let must_not_prepare =
            |_: &dyn PluginNoteSnapshot| panic!("receipt check must not prepare a write");
        std::thread::scope(|scope| {
            let working = scope.spawn(|| {
                open(request.clone()).apply_conditional_patch("pad", &|_| {
                    paused.wait();
                    resume.wait();
                    Ok((
                        PluginNotePatch {
                            upserts: vec![PluginNoteEntry {
                                key: "t-receipt".into(),
                                value_json: "{}".into(),
                            }],
                            deletes: vec![],
                        },
                        committed.clone(),
                    ))
                })
            });
            paused.wait();
            let concurrent =
                open(request.clone()).apply_conditional_patch("pad", &must_not_prepare);
            resume.wait();
            assert!(matches!(concurrent, Err(PluginError::ProviderFailure(_))));
            assert_eq!(working.join().unwrap().unwrap(), committed);
        });
        let root_store = LoroPluginNoteStore::new(&store, note_id, "/test".into());
        assert_eq!(root_store.read_entries("pad").unwrap().len(), 1);
        assert!(root_store.delete_entry("pad", "t-receipt").unwrap());
        let check = open(request);
        assert_eq!(
            check
                .apply_conditional_patch("pad", &must_not_prepare)
                .unwrap(),
            committed
        );
        assert!(!check.did_mutate());
        assert!(
            open(serde_json::json!({"body": "changed"}))
                .apply_conditional_patch("pad", &must_not_prepare)
                .is_err()
        );
    }

    #[test]
    fn missing_receipt_in_a_replaced_store_cannot_start_execution() {
        let root = tempfile::tempdir().unwrap();
        let db_path = root.path().join("state.sqlite");
        let incarnation = CheckpointStore::open(&db_path).unwrap().incarnation();
        let replacement = Mutex::new(CheckpointStore::open(&db_path).unwrap());
        let note = LoroPluginNoteStore::new(&replacement, Uuid::new_v4(), "/test".into())
            .with_action_admission("pad", |_| Ok(()))
            .with_attempt(Some(NoteActionAttempt {
                incarnation,
                identity: "pending".into(),
                request: serde_json::json!({"body": "frozen"}),
            }));
        let result =
            note.apply_conditional_patch("pad", &|_| panic!("a new store cannot retry the write"));
        assert!(matches!(result, Err(PluginError::ProviderFailure(_))));
        assert!(!note.did_mutate());
    }

    #[test]
    fn sidecar_upserts_validate_every_key_before_persisting() {
        let tmp = tempfile::tempdir().unwrap();
        let store = Mutex::new(CheckpointStore::open(&tmp.path().join("db.sqlite")).unwrap());
        let note_id = Uuid::new_v4();
        let note = LoroPluginNoteStore::new(&store, note_id, "/test".into());
        let root = PluginNoteEntry {
            key: "t-root".into(),
            value_json: "{}".into(),
        };
        let details = PluginNoteEntry {
            key: "t-root:question".into(),
            value_json: r#"{"options":[]}"#.into(),
        };
        let invalid = PluginNoteEntry {
            key: "invalid/key".into(),
            value_json: "{}".into(),
        };

        assert!(
            note.upsert_entries("pad", &[root.clone(), invalid])
                .is_err()
        );
        assert!(
            note.upsert_entries("pad", &[root.clone(), root.clone()])
                .is_err()
        );
        assert!(
            !store
                .lock()
                .unwrap()
                .contains(&plugin_data_room(note_id))
                .unwrap()
        );
        assert!(!note.did_mutate());

        note.upsert_entries("pad", &[root.clone(), details.clone()])
            .unwrap();
        assert_eq!(note.read_entries("pad").unwrap(), vec![root, details]);
        assert!(note.did_mutate());
    }

    #[test]
    fn sidecar_upserts_roll_back_catalog_activation_on_checkpoint_failure() {
        let tmp = tempfile::tempdir().unwrap();
        let db_path = tmp.path().join("db.sqlite");
        let store = Mutex::new(CheckpointStore::open(&db_path).unwrap());
        let faults = rusqlite::Connection::open(&db_path).unwrap();
        faults
            .execute_batch(
                "CREATE TRIGGER reject_plugin_checkpoint BEFORE INSERT ON room_checkpoint
             WHEN NEW.room LIKE 'plugin/%'
             BEGIN
                 SELECT RAISE(ABORT, 'injected checkpoint failure');
             END;",
            )
            .unwrap();

        let note_id = Uuid::new_v4();
        let note = LoroPluginNoteStore::new(&store, note_id, "/test".into());
        let entries = [
            PluginNoteEntry {
                key: "t-root".into(),
                value_json: "{}".into(),
            },
            PluginNoteEntry {
                key: "t-root:question".into(),
                value_json: r#"{"options":[]}"#.into(),
            },
        ];
        let before = store.lock().unwrap().plugin_change_log().current_seq();
        assert!(
            note.upsert_entries("pad", &entries)
                .unwrap_err()
                .to_string()
                .contains("injected checkpoint failure")
        );
        assert!(!note.did_mutate());
        assert!(note.read_entries("pad").unwrap().is_empty());
        {
            let store = store.lock().unwrap();
            let catalog = store.load(PLUGIN_DATA_ROOM).unwrap();
            assert!(!PluginDataCatalog::contains(&catalog.document, note_id));
            assert_eq!(store.plugin_change_log().current_seq(), before);
        }
        faults
            .execute_batch("DROP TRIGGER reject_plugin_checkpoint;")
            .unwrap();
        note.upsert_entries("pad", &entries).unwrap();
        assert_eq!(note.read_entries("pad").unwrap(), entries);
        assert_eq!(
            store.lock().unwrap().plugin_change_log().current_seq(),
            before + 1
        );
    }

    #[test]
    fn plugin_note_store_persists_entries_in_sibling_room_and_catalog() {
        let tmp = tempfile::tempdir().unwrap();
        let store = Mutex::new(CheckpointStore::open(&tmp.path().join("db.sqlite")).unwrap());
        let note_id = Uuid::new_v4();
        {
            let mut guard = store.lock().unwrap();
            let note = guard.load(&format!("note/{note_id}")).unwrap();
            write_note_content(&note.document, "# Hello\nBody text").unwrap();
            guard.save(&format!("note/{note_id}"), &note).unwrap();
        }

        let plugin_store = LoroPluginNoteStore::new(&store, note_id, "/hello".to_string());
        plugin_store
            .upsert_entry("pad", "t1", r#"{"status":"open"}"#)
            .unwrap();
        assert_eq!(
            plugin_store.read_entry("pad", "t1").unwrap().as_deref(),
            Some(r#"{"status":"open"}"#)
        );
        assert_eq!(plugin_store.read_entries("pad").unwrap().len(), 1);

        // Sibling room & catalog populated; prose room untouched
        let guard = store.lock().unwrap();
        let cat = guard.load(PLUGIN_DATA_ROOM).unwrap();
        assert!(PluginDataCatalog::contains(&cat.document, note_id));
        let note = guard.load(&format!("note/{note_id}")).unwrap();
        assert_eq!(read_note_content(&note.document), "# Hello\nBody text");
    }

    #[test]
    fn upsert_entry_suppresses_identical_value_without_mutating_loro_or_changelog() {
        let tmp = tempfile::tempdir().unwrap();
        let store = Mutex::new(CheckpointStore::open(&tmp.path().join("db.sqlite")).unwrap());
        let note_id = Uuid::new_v4();
        let plugin_room = plugin_data_room(note_id);

        let first = LoroPluginNoteStore::new(&store, note_id, "/hello".to_string());
        first.upsert_entry("mosaico", "k", r#"{"v":1}"#).unwrap();
        assert!(first.did_mutate());

        let (version_after_first, seq_after_first) = {
            let guard = store.lock().unwrap();
            let (ver, _) = guard
                .applied_version_and_pending(&plugin_room)
                .unwrap()
                .expect("plugin room checkpoint must exist");
            (ver, guard.change_log().current_seq())
        };

        // Identical write must be a strict no-op: no Loro commit, no save, no did_mutate.
        let noop = LoroPluginNoteStore::new(&store, note_id, "/hello".to_string());
        noop.upsert_entry("mosaico", "k", r#"{"v":1}"#).unwrap();
        assert!(!noop.did_mutate());

        let (version_after_noop, seq_after_noop) = {
            let guard = store.lock().unwrap();
            let (ver, _) = guard
                .applied_version_and_pending(&plugin_room)
                .unwrap()
                .expect("plugin room checkpoint must exist");
            (ver, guard.change_log().current_seq())
        };
        assert_eq!(version_after_noop, version_after_first);
        assert_eq!(seq_after_noop, seq_after_first);

        // Changing the value mutates Loro and advances the change log.
        let changed = LoroPluginNoteStore::new(&store, note_id, "/hello".to_string());
        changed.upsert_entry("mosaico", "k", r#"{"v":2}"#).unwrap();
        assert!(changed.did_mutate());

        let (version_after_change, seq_after_change) = {
            let guard = store.lock().unwrap();
            let (ver, _) = guard
                .applied_version_and_pending(&plugin_room)
                .unwrap()
                .expect("plugin room checkpoint must exist");
            (ver, guard.change_log().current_seq())
        };
        assert_ne!(version_after_change, version_after_first);
        assert!(seq_after_change > seq_after_first);
    }

    #[test]
    fn upsert_entry_noop_repairs_missing_plugin_data_catalog_entry_without_rewriting_plugin_room() {
        let tmp = tempfile::tempdir().unwrap();
        let store = Mutex::new(CheckpointStore::open(&tmp.path().join("db.sqlite")).unwrap());
        let note_id = Uuid::new_v4();
        let plugin_room = plugin_data_room(note_id);

        // Simulate receiving `plugin/<uuid>` before `PLUGIN_DATA_ROOM` synced.
        {
            let mut guard = store.lock().unwrap();
            let pdoc = LoroDoc::new();
            pdoc.get_map("plugin:mosaico")
                .insert("enabled", "true")
                .unwrap();
            pdoc.commit();
            guard
                .save(
                    &plugin_room,
                    &crate::checkpoint::RoomCheckpoint {
                        document: pdoc,
                        confirmed_coverage: None,
                    },
                )
                .unwrap();
            assert!(!PluginDataCatalog::contains(
                &guard.load(PLUGIN_DATA_ROOM).unwrap().document,
                note_id
            ));
        }

        let version_before = {
            let guard = store.lock().unwrap();
            guard
                .applied_version_and_pending(&plugin_room)
                .unwrap()
                .expect("plugin room checkpoint must exist")
                .0
        };

        // Matching upsert_entry repairs PLUGIN_DATA_ROOM without rewriting plugin/<uuid>.
        let noop = LoroPluginNoteStore::new(&store, note_id, "/alpha".to_string());
        noop.upsert_entry("mosaico", "enabled", "true").unwrap();
        assert!(!noop.did_mutate());

        let guard = store.lock().unwrap();
        assert!(PluginDataCatalog::contains(
            &guard.load(PLUGIN_DATA_ROOM).unwrap().document,
            note_id
        ));
        let version_after = guard
            .applied_version_and_pending(&plugin_room)
            .unwrap()
            .expect("plugin room checkpoint must exist")
            .0;
        assert_eq!(version_after, version_before);
    }
}
