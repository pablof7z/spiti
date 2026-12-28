//! Per-note plugin CRDT sidecar storage (`plugin/<note_uuid>`) and Unicode-safe
//! Loro `TextAnchor` creation & resolution.
//!
//! Each note with plugin sidecar data gets a sibling Loro room `plugin/<note_uuid>`
//! registered in `PLUGIN_DATA_ROOM` (`"plugin_data"`), mirroring `SETTINGS_ROOM` +
//! `settings/<uuid>`. Prose history, unread/unseen badges, and `.md` disk projection
//! remain structurally isolated from plugin writes, while property-changing writes
//! feed unified `note.updated` change detection alongside `note/<note_uuid>`.

use std::sync::Mutex;

use anyhow::{Context, Result};
use loro::{
    LoroDoc, LoroMap, LoroValue, ValueOrContainer,
    cursor::{Cursor, PosType, Side},
};
use spiti_plugin_api::{
    PluginError, PluginNoteEntry, PluginNoteStore, ResolvedAnchorStatus, ResolvedTextAnchor,
    TextAnchor,
};
use uuid::Uuid;

use crate::{
    checkpoint::CheckpointStore,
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

/// Host implementation of `spiti_plugin_api::PluginNoteStore` backed by
/// `CheckpointStore`'s sibling `plugin/<note_uuid>` room and `note/<note_uuid>`.
pub struct LoroPluginNoteStore<'a> {
    store: &'a Mutex<CheckpointStore>,
    note_id: Uuid,
    logical_path: String,
    commit_message: Option<String>,
    local_origin: Option<u64>,
    mutated: std::sync::atomic::AtomicBool,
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
        }
    }

    pub fn with_commit_message(mut self, commit_message: Option<String>) -> Self {
        self.commit_message = commit_message;
        self
    }

    pub fn with_local_origin(mut self, origin_id: u64) -> Self {
        self.local_origin = Some(origin_id);
        self
    }

    pub fn did_mutate(&self) -> bool {
        self.mutated.load(std::sync::atomic::Ordering::Relaxed)
    }

    fn plugin_map(doc: &LoroDoc, plugin_id: &str) -> LoroMap {
        doc.get_map(format!("plugin:{plugin_id}"))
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
        let map = Self::plugin_map(&checkpoint.document, plugin_id);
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
        Ok(entries)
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

    fn upsert_entry(
        &self,
        plugin_id: &str,
        key: &str,
        value_json: &str,
    ) -> Result<(), PluginError> {
        validate_key("plugin_id", plugin_id)?;
        validate_key("entry key", key)?;
        let room = plugin_data_room(self.note_id);
        let mut guard = self
            .store
            .lock()
            .map_err(|_| PluginError::ProviderFailure("checkpoint store lock poisoned".into()))?;
        let checkpoint = guard
            .load(&room)
            .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
        let map = Self::plugin_map(&checkpoint.document, plugin_id);
        if matches!(
            map.get(key),
            Some(ValueOrContainer::Value(LoroValue::String(existing)))
                if existing.as_ref() == value_json
        ) {
            let catalog_doc = guard
                .load(PLUGIN_DATA_ROOM)
                .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
            if !PluginDataCatalog::contains(&catalog_doc.document, self.note_id) {
                PluginDataCatalog::mark_active(&catalog_doc.document, self.note_id)
                    .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
                guard
                    .save(PLUGIN_DATA_ROOM, &catalog_doc)
                    .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
            }
            return Ok(());
        }
        map.insert(key, value_json)
            .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
        if let Some(msg) = &self.commit_message {
            checkpoint.document.set_next_commit_message(msg);
        }
        checkpoint.document.commit();

        let catalog_doc = guard
            .load(PLUGIN_DATA_ROOM)
            .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
        let catalog_changed = PluginDataCatalog::mark_active(&catalog_doc.document, self.note_id)
            .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;

        if catalog_changed {
            guard
                .save_all_with_local_origin(
                    &[
                        (PLUGIN_DATA_ROOM, &catalog_doc),
                        (room.as_str(), &checkpoint),
                    ],
                    self.local_origin,
                )
                .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
        } else {
            guard
                .save_with_local_origin(&room, &checkpoint, self.local_origin)
                .map_err(|e| PluginError::ProviderFailure(e.to_string()))?;
        }
        self.mutated
            .store(true, std::sync::atomic::Ordering::Relaxed);
        Ok(())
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
    let is_point = anchor.exact.is_empty();

    let resolved_start = decode_cursor_utf16(doc, &text, &anchor.start_cursor);
    let resolved_end = decode_cursor_utf16(doc, &text, &anchor.end_cursor);

    if is_point {
        if let Some(pos) = resolved_start.or(resolved_end) {
            return ResolvedTextAnchor {
                status: ResolvedAnchorStatus::Resolved,
                utf16_start: Some(pos),
                utf16_end: Some(pos),
                exact: String::new(),
            };
        }
        // Fallback for point anchor using prefix/suffix context
        if let Some(pos) = find_point_by_context(
            &content,
            &anchor.prefix,
            &anchor.suffix,
            anchor.hint_utf16_start,
        ) {
            return ResolvedTextAnchor {
                status: ResolvedAnchorStatus::Fallback,
                utf16_start: Some(pos),
                utf16_end: Some(pos),
                exact: String::new(),
            };
        }
        return ResolvedTextAnchor {
            status: ResolvedAnchorStatus::Orphaned,
            utf16_start: None,
            utf16_end: None,
            exact: String::new(),
        };
    }

    // Range anchor: accept Loro cursor resolution if non-collapsed and text overlaps meaningfully
    if let (Some(s), Some(e)) = (resolved_start, resolved_end)
        && s < e
    {
        let s_byte = utf16_to_byte_offset(&content, s as usize);
        let e_byte = utf16_to_byte_offset(&content, e as usize);
        let live_slice = &content[s_byte..e_byte];
        if !live_slice.trim().is_empty() {
            return ResolvedTextAnchor {
                status: ResolvedAnchorStatus::Resolved,
                utf16_start: Some(s),
                utf16_end: Some(e),
                exact: anchor.exact.clone(),
            };
        }
    }

    // Fallback: deterministic TextQuoteSelector disambiguated by prefix/suffix + hint_utf16_start
    if let Some((s, e)) = find_quote_in_content(
        &content,
        &anchor.exact,
        &anchor.prefix,
        &anchor.suffix,
        anchor.hint_utf16_start,
    ) {
        return ResolvedTextAnchor {
            status: ResolvedAnchorStatus::Fallback,
            utf16_start: Some(s),
            utf16_end: Some(e),
            exact: anchor.exact.clone(),
        };
    }

    ResolvedTextAnchor {
        status: ResolvedAnchorStatus::Orphaned,
        utf16_start: None,
        utf16_end: None,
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

fn byte_to_utf16_offset(s: &str, target_byte: usize) -> u32 {
    s[..target_byte.min(s.len())]
        .chars()
        .map(char::len_utf16)
        .sum::<usize>() as u32
}

fn take_last_chars(s: &str, max_chars: usize) -> String {
    let chars: Vec<char> = s.chars().collect();
    let start = chars.len().saturating_sub(max_chars);
    chars[start..].iter().collect()
}

fn take_first_chars(s: &str, max_chars: usize) -> String {
    s.chars().take(max_chars).collect()
}

fn find_quote_in_content(
    content: &str,
    exact: &str,
    prefix: &str,
    suffix: &str,
    hint_utf16_start: u32,
) -> Option<(u32, u32)> {
    if exact.is_empty() {
        return None;
    }
    let mut best: Option<(usize, u32, u32, u32)> = None; // (score, distance, start_u16, end_u16)
    let mut search_from = 0usize;
    while let Some(rel_idx) = content[search_from..].find(exact) {
        let start_byte = search_from + rel_idx;
        let end_byte = start_byte + exact.len();
        let before = take_last_chars(&content[..start_byte], CONTEXT_CHARS);
        let after = take_first_chars(&content[end_byte..], CONTEXT_CHARS);
        let prefix_score = common_suffix_len(&before, prefix);
        let suffix_score = common_prefix_len(&after, suffix);
        let score = prefix_score + suffix_score;
        let start_u16 = byte_to_utf16_offset(content, start_byte);
        let end_u16 = byte_to_utf16_offset(content, end_byte);
        let distance = start_u16.abs_diff(hint_utf16_start);

        let is_better = match best {
            None => true,
            Some((best_score, best_dist, _, _)) => {
                score > best_score || (score == best_score && distance < best_dist)
            }
        };
        if is_better {
            best = Some((score, distance, start_u16, end_u16));
        }

        // Advance by one char to find overlapping matches safely
        if let Some(ch) = content[start_byte..].chars().next() {
            search_from = start_byte + ch.len_utf8();
        } else {
            break;
        }
    }
    best.map(|(_, _, s, e)| (s, e))
}

fn find_point_by_context(
    content: &str,
    prefix: &str,
    suffix: &str,
    hint_utf16_start: u32,
) -> Option<u32> {
    if !prefix.is_empty() && !suffix.is_empty() {
        let joined = format!("{prefix}{suffix}");
        let mut best: Option<(u32, u32)> = None;
        let mut search_from = 0usize;
        while let Some(rel) = content[search_from..].find(&joined) {
            let start_byte = search_from + rel;
            let point_u16 = byte_to_utf16_offset(content, start_byte + prefix.len());
            let dist = point_u16.abs_diff(hint_utf16_start);
            if best.is_none_or(|(_, best_dist)| dist < best_dist) {
                best = Some((point_u16, dist));
            }
            if let Some(ch) = content[start_byte..].chars().next() {
                search_from = start_byte + ch.len_utf8();
            } else {
                break;
            }
        }
        if let Some((pos, _)) = best {
            return Some(pos);
        }
    }
    if !prefix.is_empty()
        && let Some((_, end_u16)) =
            find_quote_in_content(content, prefix, "", suffix, hint_utf16_start)
    {
        return Some(end_u16);
    }
    if !suffix.is_empty()
        && let Some((start_u16, _)) =
            find_quote_in_content(content, suffix, prefix, "", hint_utf16_start)
    {
        return Some(start_u16);
    }
    None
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
