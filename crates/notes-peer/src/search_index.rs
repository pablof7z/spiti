use std::collections::{BTreeSet, HashMap, HashSet};

use anyhow::Result;
use loro::{LoroDoc, LoroValue};
use rusqlite::{Connection, OptionalExtension, Transaction, TransactionBehavior, params};

use crate::{
    link_rewrite::inside_fenced_code,
    linked_checklist::parse_link_only_checklist_line,
    logical_path::LogicalPath,
    markdown::{DocumentKind, frontmatter_metadata},
    property_schema::normalize_property_key_str,
    search_types::excludes_from_content,
    workspace_path::WorkspacePath,
};

pub const SEARCH_INDEX_VERSION: &[u8] = b"13";
pub const SEARCH_INDEX_VERSION_KEY: &str = "search-index-version";
const UNCLASSIFIED_DOCUMENT_KIND: &str = "uncertain";

/// Persisted note content and metadata projected from SQLite `search_note`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct IndexedNoteContent {
    pub room: String,
    pub path: String,
    pub has_document: bool,
    pub markdown: String,
    pub created_at_ms: i64,
    pub updated_at_ms: i64,
    pub created_by: String,
}

/// Persisted plugin-owned property projected from SQLite `search_property` + `search_catalog`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct IndexedPluginProperty {
    pub room: String,
    pub storage_path: String,
    pub plugin_id: String,
    pub key: String,
    pub value: String,
}

pub(crate) fn has_current_version(db: &Connection) -> Result<bool> {
    let version: Option<Vec<u8>> = db
        .query_row(
            "SELECT value FROM peer_setting WHERE name = ?1",
            [SEARCH_INDEX_VERSION_KEY],
            |row| row.get(0),
        )
        .optional()?;
    Ok(version.as_deref() == Some(SEARCH_INDEX_VERSION))
}

pub(crate) fn create_tables(db: &Connection) -> Result<()> {
    let tx = Transaction::new_unchecked(db, TransactionBehavior::Immediate)?;
    if !has_current_version(&tx)? {
        // These tables are projections. The checkpoints remain the source for rebuilding them.
        tx.execute_batch(
            "DROP TABLE IF EXISTS search_catalog;
             DROP TABLE IF EXISTS search_note;
             DROP TABLE IF EXISTS search_tag;
             DROP TABLE IF EXISTS search_property;
             DROP TABLE IF EXISTS search_plugin_indexed;
             DROP TABLE IF EXISTS search_path_prefix;
             DROP TABLE IF EXISTS search_checklist_link;
             DROP TABLE IF EXISTS search_person;",
        )?;
    }
    tx.execute_batch(
        "CREATE TABLE IF NOT EXISTS search_catalog (
             room TEXT PRIMARY KEY NOT NULL,
             path TEXT NOT NULL,
             path_lower TEXT NOT NULL,
             is_draft INTEGER NOT NULL DEFAULT 0 CHECK (is_draft IN (0, 1))
         ) STRICT;
         CREATE INDEX IF NOT EXISTS idx_search_catalog_claims
             ON search_catalog (path_lower, is_draft, room);
         CREATE TABLE IF NOT EXISTS search_note (
             room TEXT PRIMARY KEY NOT NULL,
             path TEXT NOT NULL,
             path_lower TEXT NOT NULL,
             has_document INTEGER NOT NULL CHECK (has_document IN (0, 1)),
             is_directly_archived INTEGER NOT NULL CHECK (is_directly_archived IN (0, 1)),
             document_kind TEXT NOT NULL,
             has_todo INTEGER NOT NULL CHECK (has_todo IN (0, 1)),
             has_open_todo INTEGER NOT NULL CHECK (has_open_todo IN (0, 1)),
             has_done_todo INTEGER NOT NULL CHECK (has_done_todo IN (0, 1)),
             created_at_ms INTEGER NOT NULL DEFAULT 0,
             updated_at_ms INTEGER NOT NULL,
             created_by TEXT NOT NULL DEFAULT '',
             markdown TEXT NOT NULL DEFAULT ''
         ) STRICT;
         CREATE INDEX IF NOT EXISTS idx_search_note_document
             ON search_note (has_document);
         CREATE INDEX IF NOT EXISTS idx_search_note_direct_archive
             ON search_note (is_directly_archived) WHERE is_directly_archived = 1;
         CREATE TABLE IF NOT EXISTS search_tag (
             tag_lower TEXT NOT NULL,
             room TEXT NOT NULL,
             PRIMARY KEY (tag_lower, room)
         ) WITHOUT ROWID;
         CREATE INDEX IF NOT EXISTS idx_search_tag_room ON search_tag (room);
         CREATE TABLE IF NOT EXISTS search_property (
             key_lower TEXT NOT NULL,
             value_lower TEXT NOT NULL,
             room TEXT NOT NULL,
             source TEXT NOT NULL DEFAULT 'frontmatter',
             value TEXT NOT NULL,
             ordinal INTEGER NOT NULL DEFAULT 0,
             PRIMARY KEY (key_lower, value_lower, room, source)
         ) WITHOUT ROWID;
         CREATE INDEX IF NOT EXISTS idx_search_property_room ON search_property (room);
         CREATE TABLE IF NOT EXISTS search_plugin_indexed (
             room TEXT PRIMARY KEY NOT NULL
         ) STRICT;
         CREATE TABLE IF NOT EXISTS search_path_prefix (
             prefix_lower TEXT NOT NULL,
             room TEXT NOT NULL,
             PRIMARY KEY (prefix_lower, room)
         ) WITHOUT ROWID;
         CREATE INDEX IF NOT EXISTS idx_search_path_prefix_room ON search_path_prefix (room);
         CREATE TABLE IF NOT EXISTS search_checklist_link (
             room TEXT NOT NULL,
             raw_target TEXT NOT NULL,
             PRIMARY KEY (room, raw_target)
         ) WITHOUT ROWID;
         DROP TABLE IF EXISTS search_person;",
    )?;
    tx.commit()?;
    Ok(())
}

pub fn canonical_property_key(raw: &str) -> String {
    normalize_property_key_str(raw)
}

fn companion_dir_for_storage_in_tx(_tx: &Transaction<'_>, wp: &WorkspacePath) -> Result<String> {
    Ok(wp.companion_dir())
}

fn path_prefix_keys_for_companion(companion: &str) -> Vec<String> {
    let mut keys = Vec::new();
    let mut seen = HashSet::new();
    if !companion.is_empty()
        && let Ok(mut current) = LogicalPath::parse(companion)
    {
        while !current.is_root() {
            let k = current.comparison_key();
            if !k.is_empty() && seen.insert(k.clone()) {
                keys.push(k);
            }
            let Some(parent) = current.parent() else {
                break;
            };
            current = parent;
        }
    }
    keys
}

pub fn path_prefix_keys(path: &str) -> Vec<String> {
    let Ok(wp) = WorkspacePath::parse_normalized(path) else {
        return Vec::new();
    };
    path_prefix_keys_for_companion(&wp.companion_dir())
}

fn path_prefix_keys_in_tx(tx: &Transaction<'_>, wp: &WorkspacePath) -> Result<Vec<String>> {
    let companion = companion_dir_for_storage_in_tx(tx, wp)?;
    Ok(path_prefix_keys_for_companion(&companion))
}

#[derive(Debug, Default)]
struct ExtractedMetadata {
    properties: HashMap<String, String>,
    tags: BTreeSet<String>,
    checklist_links: BTreeSet<String>,
    is_directly_archived: bool,
    document_kind: Option<DocumentKind>,
    has_todo: bool,
    has_open_todo: bool,
    has_done_todo: bool,
}

fn extract_metadata(markdown: &str) -> ExtractedMetadata {
    let mut meta = ExtractedMetadata::default();
    let frontmatter = frontmatter_metadata(markdown);
    let body = frontmatter.body;
    meta.document_kind = frontmatter.kind;
    meta.properties = frontmatter.properties.into_iter().collect();
    meta.is_directly_archived = frontmatter.is_archived;
    if meta.document_kind.is_some_and(excludes_from_content) {
        return meta;
    }

    meta.tags = crate::markdown::hashtag_spans(body)
        .into_iter()
        .map(|span| span.tag)
        .collect();

    let mut open_fence = None;
    for line in body.lines() {
        if inside_fenced_code(line, &mut open_fence) {
            continue;
        }
        let trimmed = line.trim_start();
        if let Some(rest) = trimmed
            .strip_prefix("- [")
            .or_else(|| trimmed.strip_prefix("* ["))
            .or_else(|| trimmed.strip_prefix("+ ["))
        {
            if rest.starts_with(" ] ") || rest == " ]" {
                meta.has_todo = true;
                meta.has_open_todo = true;
            } else if rest.starts_with("x] ")
                || rest.starts_with("X] ")
                || rest == "x]"
                || rest == "X]"
            {
                meta.has_todo = true;
                meta.has_done_todo = true;
            }
            if let Some(link) = parse_link_only_checklist_line(line) {
                meta.checklist_links.insert(link.target.to_owned());
            }
        }
    }

    meta
}

pub(crate) fn note_is_directly_archived(markdown: &str) -> bool {
    extract_metadata(markdown).is_directly_archived
}

fn delete_room_index(tx: &Transaction<'_>, room: &str) -> Result<()> {
    tx.prepare_cached("DELETE FROM search_note WHERE room = ?1")?
        .execute([room])?;
    tx.prepare_cached("DELETE FROM search_tag WHERE room = ?1")?
        .execute([room])?;
    tx.prepare_cached("DELETE FROM search_property WHERE room = ?1")?
        .execute([room])?;
    tx.prepare_cached("DELETE FROM search_plugin_indexed WHERE room = ?1")?
        .execute([room])?;
    tx.prepare_cached("DELETE FROM search_path_prefix WHERE room = ?1")?
        .execute([room])?;
    tx.prepare_cached("DELETE FROM search_checklist_link WHERE room = ?1")?
        .execute([room])?;
    Ok(())
}

pub(crate) fn sync_catalog_in_tx(tx: &Transaction<'_>, catalog_doc: &LoroDoc) -> Result<()> {
    let LoroValue::Map(paths) = catalog_doc.get_map("paths").get_deep_value() else {
        return Ok(());
    };
    let LoroValue::Map(tombstones) = catalog_doc.get_map("tombstones").get_deep_value() else {
        return Ok(());
    };
    let drafts = match catalog_doc.get_map("drafts").get_deep_value() {
        LoroValue::Map(map) => Some(map),
        _ => None,
    };

    let mut active: HashMap<String, (WorkspacePath, bool)> = HashMap::with_capacity(paths.len());
    for (id, value) in paths.iter() {
        if matches!(tombstones.get(id), Some(LoroValue::Bool(true))) {
            continue;
        }
        let LoroValue::String(raw_path) = value else {
            continue;
        };
        let is_draft = drafts
            .as_ref()
            .is_some_and(|map| matches!(map.get(id), Some(LoroValue::Bool(true))));
        if let Ok(parsed) = WorkspacePath::parse(raw_path.as_ref()) {
            active.insert(format!("note/{id}"), (parsed, is_draft));
        }
    }

    let mut existing: HashMap<String, (String, String, bool)> = HashMap::new();
    {
        let mut stmt =
            tx.prepare_cached("SELECT room, path, path_lower, is_draft FROM search_catalog")?;
        let rows = stmt.query_map([], |row| {
            Ok((
                row.get::<_, String>(0)?,
                row.get::<_, String>(1)?,
                row.get::<_, String>(2)?,
                row.get::<_, bool>(3)?,
            ))
        })?;
        for row in rows {
            let (room, path, path_lower, is_draft) = row?;
            existing.insert(room, (path, path_lower, is_draft));
        }
    }

    for room in existing.keys() {
        if !active.contains_key(room) {
            tx.prepare_cached("DELETE FROM search_catalog WHERE room = ?1")?
                .execute([room])?;
            delete_room_index(tx, room)?;
        }
    }

    let mut upsert_cat = tx.prepare_cached(
        "INSERT INTO search_catalog (room, path, path_lower, is_draft) VALUES (?1, ?2, ?3, ?4)
         ON CONFLICT(room) DO UPDATE SET path = excluded.path, path_lower = excluded.path_lower, is_draft = excluded.is_draft",
    )?;
    for (room, (path, is_draft)) in active {
        let path_key = path.comparison_key();
        let previous = existing.get(&room);
        let unchanged = previous.is_some_and(|(old_path, old_key, old_draft)| {
            old_path == path.as_str() && old_key == &path_key && *old_draft == is_draft
        });
        if !unchanged {
            let path_changed = previous.is_some_and(|(old_path, old_key, _)| {
                old_path != path.as_str() || old_key != &path_key
            });
            upsert_cat.execute(params![room, path.as_str(), path_key, i64::from(is_draft)])?;
            if path_changed {
                // In-place move/rename: drop stale note/tag/prefix/frontmatter rows so
                // commit_with_source backfills `search_note` at the new path in the same SQLite
                // transaction, while preserving plugin-owned `search_property` rows.
                tx.prepare_cached("DELETE FROM search_note WHERE room = ?1")?
                    .execute([&room])?;
                tx.prepare_cached("DELETE FROM search_tag WHERE room = ?1")?
                    .execute([&room])?;
                tx.prepare_cached("DELETE FROM search_path_prefix WHERE room = ?1")?
                    .execute([&room])?;
                tx.prepare_cached(
                    "DELETE FROM search_property WHERE room = ?1 AND source = 'frontmatter'",
                )?
                .execute([&room])?;
            }
        }
    }
    Ok(())
}

pub(crate) fn index_note_in_tx(
    tx: &Transaction<'_>,
    registry: &crate::plugins::PluginRegistry,
    room: &str,
    document: &LoroDoc,
    has_document: bool,
) -> Result<()> {
    let Some(path): Option<String> = tx
        .prepare_cached("SELECT path FROM search_catalog WHERE room = ?1")?
        .query_row([room], |row| row.get(0))
        .optional()?
    else {
        return Ok(());
    };

    let Ok(wp) = WorkspacePath::parse(&path) else {
        return Ok(());
    };
    let markdown = if has_document {
        document.get_text("content").to_string()
    } else {
        String::new()
    };
    let meta = extract_metadata(&markdown);
    let created_at_ms = crate::history::note_created_at_ms(document);
    let updated_at_ms = crate::history::note_updated_at_ms(document);
    let created_by = match document.get_map("note").get("created_by") {
        Some(loro::ValueOrContainer::Value(LoroValue::String(s))) => s.trim().to_owned(),
        _ => String::new(),
    };

    tx.prepare_cached(
        "INSERT INTO search_note (
             room, path, path_lower, has_document, is_directly_archived,
             document_kind, has_todo, has_open_todo, has_done_todo,
             created_at_ms, updated_at_ms, created_by, markdown
         ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13)
         ON CONFLICT(room) DO UPDATE SET
             path = excluded.path,
             path_lower = excluded.path_lower,
             has_document = excluded.has_document,
             is_directly_archived = excluded.is_directly_archived,
             document_kind = excluded.document_kind,
             has_todo = excluded.has_todo,
             has_open_todo = excluded.has_open_todo,
             has_done_todo = excluded.has_done_todo,
             created_at_ms = excluded.created_at_ms,
             updated_at_ms = excluded.updated_at_ms,
             created_by = excluded.created_by,
             markdown = excluded.markdown",
    )?
    .execute(params![
        room,
        wp.as_str(),
        wp.comparison_key(),
        i64::from(has_document),
        i64::from(meta.is_directly_archived),
        meta.document_kind
            .as_ref()
            .map_or(UNCLASSIFIED_DOCUMENT_KIND, DocumentKind::as_str),
        i64::from(meta.has_todo),
        i64::from(meta.has_open_todo),
        i64::from(meta.has_done_todo),
        created_at_ms,
        updated_at_ms,
        created_by,
        markdown,
    ])?;

    tx.prepare_cached("DELETE FROM search_tag WHERE room = ?1")?
        .execute([room])?;
    if !meta.tags.is_empty() {
        let mut ins = tx
            .prepare_cached("INSERT OR IGNORE INTO search_tag (tag_lower, room) VALUES (?1, ?2)")?;
        for tag in &meta.tags {
            ins.execute(params![tag, room])?;
        }
    }

    tx.prepare_cached("DELETE FROM search_property WHERE room = ?1 AND source = 'frontmatter'")?
        .execute([room])?;
    if !meta.properties.is_empty() {
        let mut ins = tx.prepare_cached(
            "INSERT OR IGNORE INTO search_property (key_lower, value_lower, room, source, value, ordinal) VALUES (?1, ?2, ?3, 'frontmatter', ?4, ?5)",
        )?;
        for (ordinal, (k, v)) in meta.properties.iter().enumerate() {
            if registry.property_owner(k).is_some() {
                continue;
            }
            ins.execute(params![k, v.to_lowercase(), room, v, ordinal as i64])?;
        }
    }

    tx.prepare_cached("DELETE FROM search_path_prefix WHERE room = ?1")?
        .execute([room])?;
    let prefixes = path_prefix_keys_in_tx(tx, &wp)?;
    if !prefixes.is_empty() {
        let mut ins = tx.prepare_cached(
            "INSERT OR IGNORE INTO search_path_prefix (prefix_lower, room) VALUES (?1, ?2)",
        )?;
        for prefix in &prefixes {
            ins.execute(params![prefix, room])?;
        }
    }

    tx.prepare_cached("DELETE FROM search_checklist_link WHERE room = ?1")?
        .execute([room])?;
    if !meta.checklist_links.is_empty() {
        let mut ins = tx.prepare_cached(
            "INSERT OR IGNORE INTO search_checklist_link (room, raw_target) VALUES (?1, ?2)",
        )?;
        for raw_target in &meta.checklist_links {
            ins.execute(params![room, raw_target])?;
        }
    }

    Ok(())
}

/// Refreshes plugin-owned property index rows (`source != 'frontmatter'`) for `note/<note_id>`
/// from its sibling `plugin/<note_id>` CRDT document.
pub(crate) fn index_plugin_data_in_tx(
    tx: &Transaction<'_>,
    registry: &crate::plugins::PluginRegistry,
    note_id: uuid::Uuid,
    plugin_doc: &LoroDoc,
) -> Result<()> {
    let note_room = crate::workspace::note_room(note_id);
    tx.prepare_cached("DELETE FROM search_property WHERE room = ?1 AND source != 'frontmatter'")?
        .execute([&note_room])?;
    let in_catalog: bool = tx
        .prepare_cached("SELECT EXISTS(SELECT 1 FROM search_catalog WHERE room = ?1)")?
        .query_row([&note_room], |row| row.get(0))?;
    if !in_catalog {
        return Ok(());
    }
    let extracted = registry.extract_note_properties_from_doc(plugin_doc);
    if !extracted.is_empty() {
        let mut ins = tx.prepare_cached(
            "INSERT OR IGNORE INTO search_property (key_lower, value_lower, room, source, value, ordinal) VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
        )?;
        for (ordinal, prop) in extracted.into_iter().enumerate() {
            let source = format!("plugin:{}", prop.plugin_id);
            ins.execute(params![
                prop.key,
                prop.value.to_lowercase(),
                &note_room,
                source,
                prop.value,
                ordinal as i64,
            ])?;
        }
    }
    tx.prepare_cached("INSERT OR IGNORE INTO search_plugin_indexed (room) VALUES (?1)")?
        .execute([&note_room])?;
    Ok(())
}

fn map_indexed_plugin_property_row(
    row: &rusqlite::Row<'_>,
) -> rusqlite::Result<Option<IndexedPluginProperty>> {
    let room: String = row.get(0)?;
    let storage_path: String = row.get(1)?;
    let source: String = row.get(2)?;
    let key: String = row.get(3)?;
    let value: String = row.get(4)?;
    let Some(plugin_id) = source.strip_prefix("plugin:") else {
        return Ok(None);
    };
    Ok(Some(IndexedPluginProperty {
        room,
        storage_path,
        plugin_id: plugin_id.to_owned(),
        key,
        value,
    }))
}

fn read_indexed_plugin_properties_for_single_room(
    db: &Connection,
    room: &str,
    published_only: bool,
) -> Result<Vec<IndexedPluginProperty>> {
    let sql = if published_only {
        "SELECT sp.room, sc.path, sp.source, sp.key_lower, sp.value
         FROM search_property sp
         JOIN search_catalog sc ON sc.room = sp.room
         WHERE sp.room = ?1
           AND sp.source != 'frontmatter'
           AND sc.is_draft = 0
           AND NOT EXISTS (
               SELECT 1 FROM search_catalog sc2
               WHERE sc2.path_lower = sc.path_lower
                 AND sc2.is_draft = 0
                 AND sc2.room < sc.room
           )
         ORDER BY sp.ordinal ASC"
    } else {
        "SELECT sp.room, sc.path, sp.source, sp.key_lower, sp.value
         FROM search_property sp
         JOIN search_catalog sc ON sc.room = sp.room
         WHERE sp.room = ?1
           AND sp.source != 'frontmatter'
         ORDER BY sp.ordinal ASC"
    };
    let mut stmt = db.prepare_cached(sql)?;
    let rows = stmt.query_map([room], map_indexed_plugin_property_row)?;
    let mut out = Vec::new();
    for row in rows {
        if let Some(item) = row? {
            out.push(item);
        }
    }
    Ok(out)
}

pub(crate) fn read_indexed_plugin_properties_for_rooms(
    db: &Connection,
    rooms: &[&str],
    published_only: bool,
) -> Result<Vec<IndexedPluginProperty>> {
    if rooms.is_empty() {
        return Ok(Vec::new());
    }
    if rooms.len() == 1 {
        return read_indexed_plugin_properties_for_single_room(db, rooms[0], published_only);
    }

    let mut unique_rooms: Vec<&str> = rooms.to_vec();
    unique_rooms.sort_unstable();
    unique_rooms.dedup();

    if unique_rooms.len() == 1 {
        return read_indexed_plugin_properties_for_single_room(db, unique_rooms[0], published_only);
    }

    let mut out = Vec::new();
    for chunk in unique_rooms.chunks(500) {
        let placeholders = (1..=chunk.len())
            .map(|i| format!("?{i}"))
            .collect::<Vec<_>>()
            .join(", ");
        let published_clause = if published_only {
            " AND sc.is_draft = 0
              AND NOT EXISTS (
                  SELECT 1 FROM search_catalog sc2
                  WHERE sc2.path_lower = sc.path_lower
                    AND sc2.is_draft = 0
                    AND sc2.room < sc.room
              )"
        } else {
            ""
        };
        let sql = format!(
            "SELECT sp.room, sc.path, sp.source, sp.key_lower, sp.value
             FROM search_property sp
             JOIN search_catalog sc ON sc.room = sp.room
             WHERE sp.room IN ({placeholders})
               AND sp.source != 'frontmatter'{published_clause}
             ORDER BY sp.room ASC, sp.ordinal ASC"
        );
        let mut stmt = db.prepare(&sql)?;
        let rows = stmt.query_map(
            rusqlite::params_from_iter(chunk.iter().copied()),
            map_indexed_plugin_property_row,
        )?;
        for row in rows {
            if let Some(item) = row? {
                out.push(item);
            }
        }
    }
    Ok(out)
}

pub(crate) fn read_all_indexed_plugin_properties(
    db: &Connection,
    include_drafts: bool,
) -> Result<Vec<IndexedPluginProperty>> {
    let sql = if include_drafts {
        "SELECT sp.room, winners.path, sp.source, sp.key_lower, sp.value
         FROM (
             SELECT sc.room, sc.path,
                    ROW_NUMBER() OVER (PARTITION BY sc.path_lower ORDER BY sc.is_draft ASC, sc.room ASC) AS rn
             FROM search_catalog sc
             WHERE sc.is_draft = 0
                OR EXISTS (SELECT 1 FROM room_checkpoint rc WHERE rc.room = sc.room)
         ) winners
         JOIN search_property sp ON sp.room = winners.room
         WHERE winners.rn = 1
           AND sp.source != 'frontmatter'
         ORDER BY winners.room ASC, sp.ordinal ASC"
    } else {
        "SELECT sp.room, winners.path, sp.source, sp.key_lower, sp.value
         FROM (
             SELECT room, path,
                    ROW_NUMBER() OVER (PARTITION BY path_lower ORDER BY is_draft ASC, room ASC) AS rn
             FROM search_catalog
             WHERE is_draft = 0
         ) winners
         JOIN search_property sp ON sp.room = winners.room
         WHERE winners.rn = 1
           AND sp.source != 'frontmatter'
         ORDER BY winners.room ASC, sp.ordinal ASC"
    };
    let mut stmt = db.prepare_cached(sql)?;
    let rows = stmt.query_map([], map_indexed_plugin_property_row)?;
    let mut out = Vec::new();
    for row in rows {
        if let Some(item) = row? {
            out.push(item);
        }
    }
    Ok(out)
}

pub(crate) fn checklist_link_candidates(db: &Connection) -> Result<Vec<(String, String)>> {
    let mut stmt =
        db.prepare_cached("SELECT room, raw_target FROM search_checklist_link ORDER BY room ASC")?;
    let rows = stmt.query_map([], |row| {
        Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
    })?;
    rows.collect::<std::result::Result<Vec<_>, _>>()
        .map_err(Into::into)
}

fn map_indexed_note_content_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<IndexedNoteContent> {
    Ok(IndexedNoteContent {
        room: row.get(0)?,
        path: row.get(1)?,
        has_document: row.get(2)?,
        markdown: row.get(3)?,
        created_at_ms: row.get(4)?,
        updated_at_ms: row.get(5)?,
        created_by: row.get(6)?,
    })
}

pub(crate) fn read_indexed_note_content(
    db: &Connection,
    room: &str,
) -> Result<Option<IndexedNoteContent>> {
    let mut stmt = db.prepare_cached(
        "SELECT room, path, has_document, markdown, created_at_ms, updated_at_ms, created_by
         FROM search_note
         WHERE room = ?1",
    )?;
    stmt.query_row([room], map_indexed_note_content_row)
        .optional()
        .map_err(Into::into)
}

pub(crate) fn read_note_markdown(db: &Connection, room: &str) -> Result<Option<String>> {
    let mut stmt =
        db.prepare_cached("SELECT markdown FROM search_note WHERE room = ?1 AND has_document = 1")?;
    stmt.query_row([room], |row| row.get::<_, String>(0))
        .optional()
        .map_err(Into::into)
}

pub(crate) fn read_notes_markdown_for_rooms(
    db: &Connection,
    rooms: &[&str],
) -> Result<HashMap<String, IndexedNoteContent>> {
    if rooms.is_empty() {
        return Ok(HashMap::new());
    }
    if rooms.len() == 1 {
        let mut out = HashMap::new();
        if let Some(content) = read_indexed_note_content(db, rooms[0])?
            && content.has_document
        {
            out.insert(content.room.clone(), content);
        }
        return Ok(out);
    }

    let mut unique_rooms: Vec<&str> = rooms.to_vec();
    unique_rooms.sort_unstable();
    unique_rooms.dedup();

    let mut out = HashMap::with_capacity(unique_rooms.len());
    for chunk in unique_rooms.chunks(500) {
        let placeholders = (1..=chunk.len())
            .map(|i| format!("?{i}"))
            .collect::<Vec<_>>()
            .join(", ");
        let sql = format!(
            "SELECT room, path, has_document, markdown, created_at_ms, updated_at_ms, created_by
             FROM search_note
             WHERE room IN ({placeholders}) AND has_document = 1"
        );
        let mut stmt = db.prepare(&sql)?;
        let rows = stmt.query_map(
            rusqlite::params_from_iter(chunk.iter().copied()),
            map_indexed_note_content_row,
        )?;
        for row in rows {
            let content = row?;
            out.insert(content.room.clone(), content);
        }
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use rusqlite::{Connection, params};
    use tempfile::tempdir;

    use super::{DocumentKind, SEARCH_INDEX_VERSION_KEY, extract_metadata};
    use crate::LocalNotes;

    #[test]
    fn search_capture_excludes_and_restores_inherited_archives() {
        let dir = tempdir().unwrap();
        let db_path = dir.path().join("state.sqlite");
        let notes = LocalNotes::open(db_path.to_string_lossy().into_owned()).unwrap();
        notes
            .save_note("projects/app/bug-open.md".into(), "# Open Bug\n".into())
            .unwrap();
        notes
            .save_note("notes/other.md".into(), "# Outside\n".into())
            .unwrap();

        // Archiving projects/app.md propagates is_archived to descendants!
        notes
            .save_note(
                "projects/app.md".into(),
                "---\narchived: true\n---\n# App\n".into(),
            )
            .unwrap();
        let after_archive = notes.notes_for_search_request(None).unwrap();
        assert_eq!(
            after_archive
                .notes
                .iter()
                .map(|note| note.path.as_str())
                .collect::<Vec<_>>(),
            ["notes/other.md"]
        );

        notes
            .save_note("projects/app.md".into(), "# App\n".into())
            .unwrap();
        let after_unarchive = notes.notes_for_search_request(None).unwrap();
        assert!(
            after_unarchive
                .notes
                .iter()
                .any(|note| note.path == "projects/app/bug-open.md")
        );
    }

    #[test]
    fn search_captures_the_winning_catalog_note_and_its_metadata() -> anyhow::Result<()> {
        use std::sync::{Arc, Mutex};

        use loro::LoroDoc;
        use uuid::Uuid;

        use crate::{
            checkpoint::{CheckpointStore, RoomCheckpoint},
            history::extract_note_metadata,
            workspace::{CATALOG_ROOM, Catalog},
            workspace_path::WorkspacePath,
        };

        let dir = tempdir()?;
        let mut store = CheckpointStore::open(&dir.path().join("state.sqlite"))?;
        let catalog = store.load(CATALOG_ROOM)?;
        let workspace = Catalog::load(&catalog.document)?;
        let winner = Uuid::from_u128(1);
        let loser = Uuid::from_u128(2);
        workspace.insert(
            &catalog.document,
            loser,
            &WorkspacePath::parse("STRASSE.md")?,
        )?;
        workspace.insert(
            &catalog.document,
            winner,
            &WorkspacePath::parse("Straße.md")?,
        )?;
        let canonical_catalog = Catalog::load(&catalog.document)?.claims();
        assert_eq!(canonical_catalog.len(), 1);
        assert_eq!(
            canonical_catalog.values().next().unwrap()[0].document,
            winner
        );
        store.save(CATALOG_ROOM, &catalog)?;

        let mut winning_metadata = None;
        for (claim, markdown) in [
            (loser, "# Loser\n\n#discarded"),
            (winner, "# Winner\n\n#retained"),
        ] {
            let document = LoroDoc::new();
            document.set_record_timestamp(true);
            document.get_text("content").insert(0, markdown)?;
            document.commit();
            document
                .get_map("note")
                .insert("updated_at_ms", 1_800_000_000_000_i64)?;
            document.commit();
            if claim == winner {
                winning_metadata =
                    Some(extract_note_metadata(&document, store.author(), None, None));
            }
            store.save(&format!("note/{claim}"), &RoomCheckpoint { document })?;
        }
        let notes = LocalNotes::from_store(Arc::new(Mutex::new(store)))?;
        let metadata = winning_metadata.unwrap();
        let snapshot = notes.notes_for_search_request(None)?;
        assert_eq!(snapshot.catalog_mappings.len(), 1);
        assert_eq!(snapshot.catalog_mappings[0].storage_path, "Straße.md");
        assert_eq!(snapshot.notes.len(), 1);
        assert_eq!(snapshot.notes[0].path, "Straße.md");
        assert_eq!(snapshot.notes[0].markdown, "# Winner\n\n#retained");
        assert_eq!(snapshot.notes[0].created_at_ms, metadata.created_at_ms);
        assert_eq!(snapshot.notes[0].updated_at_ms, metadata.updated_at_ms);
        Ok(())
    }

    #[test]
    fn extract_metadata_indexes_properties_alongside_attached_views_block() {
        let md = "\
---
mosaico: \"true\"
status: in-progress
views:
- name: Work Board
  viewAs: kanban
  where:
    all:
    - - path
      - under
      - projects/spiti/work
short-description: Host note with attached views
---

# Work Host
#spiti
";
        let meta = super::extract_metadata(md);
        assert_eq!(
            meta.properties.get("mosaico").map(String::as_str),
            Some("true")
        );
        assert_eq!(
            meta.properties.get("status").map(String::as_str),
            Some("in-progress")
        );
        assert_eq!(
            meta.properties.get("short-description").map(String::as_str),
            Some("Host note with attached views")
        );
        assert!(!meta.properties.contains_key("views"));
        assert!(meta.tags.contains("spiti"));

        // Scalar properties of any key name are indexed without hardcoded skips.
        let scalar_md = "---\nviews: 42\ncustom-key: hello\n---\n# Page\n";
        let scalar_meta = super::extract_metadata(scalar_md);
        assert_eq!(
            scalar_meta.properties.get("views").map(String::as_str),
            Some("42")
        );
        assert_eq!(
            scalar_meta.properties.get("custom-key").map(String::as_str),
            Some("hello")
        );
    }

    #[test]
    fn extract_metadata_handles_block_scalars_inline_comments_flow_arrays_and_invalid_headers() {
        // Block scalar (`|-`) + archived + `#notatag` inside frontmatter
        let block_scalar_md = "\
---
description: |-
  Line one with #notatag
  Line two
status: in-progress
archived: true
---
# Body
#realtag
";
        let bs = super::extract_metadata(block_scalar_md);
        assert_eq!(
            bs.properties.get("status").map(String::as_str),
            Some("in-progress")
        );
        assert!(bs.is_directly_archived);
        assert!(bs.tags.contains("realtag"));
        assert!(!bs.tags.contains("notatag"));

        // Empty key with inline comment (`views: # comment`)
        let commented_key_md = "\
---
views: # attached views
  - name: Board
status: in-progress
---
# Host
";
        let ck = super::extract_metadata(commented_key_md);
        assert_eq!(
            ck.properties.get("status").map(String::as_str),
            Some("in-progress")
        );

        // Multi-line flow sequence
        let flow_md = "\
---
tags: [
  \"alpha\",
  \"beta\"
]
status: in-progress
---
# Flow
";
        let fm = super::extract_metadata(flow_md);
        assert_eq!(
            fm.properties.get("status").map(String::as_str),
            Some("in-progress")
        );

        // Quoted scalar with trailing inline comment
        let quoted_comment_md = "---\nstatus: \"in-progress\" # active\n---\n# Quoted\n";
        let qc = super::extract_metadata(quoted_comment_md);
        assert_eq!(
            qc.properties.get("status").map(String::as_str),
            Some("in-progress")
        );

        // Invalid header with unindented non-KV line must be treated as opaque
        let invalid_md = "---\nthis is not valid yaml at all\nstatus: in-progress\n#bodytag\n---\n";
        let inv = super::extract_metadata(invalid_md);
        assert!(inv.properties.is_empty());
        assert!(inv.tags.contains("bodytag"));
    }

    #[test]
    fn hashtags_fixture_conformance() {
        use crate::markdown::hashtag_spans;
        use std::collections::HashSet;

        let extract = |text| {
            let mut seen = HashSet::new();
            hashtag_spans(text)
                .into_iter()
                .filter_map(|span| seen.insert(span.tag.clone()).then_some(span.tag))
                .collect::<Vec<_>>()
        };

        let fixture_path = std::path::Path::new("tests/fixtures/markdown/hashtags.json");
        let raw = std::fs::read_to_string(fixture_path)
            .unwrap_or_else(|e| panic!("failed to read {}: {e}", fixture_path.display()));
        let doc: serde_json::Value = serde_json::from_str(&raw).unwrap();

        let span_cases = doc["spanCases"].as_array().expect("spanCases array");
        assert!(!span_cases.is_empty());
        for case in span_cases {
            let name = case["name"].as_str().unwrap_or("");
            let text = case["text"].as_str().unwrap();
            let expected: Vec<String> = case["expectedExtracted"]
                .as_array()
                .unwrap()
                .iter()
                .map(|v| v.as_str().unwrap().to_owned())
                .collect();
            assert_eq!(extract(text), expected, "spanCase mismatch: {name}");
        }

        let fenced_cases = doc["fencedCodeComparisonCases"]
            .as_array()
            .expect("fencedCodeComparisonCases array");
        assert!(!fenced_cases.is_empty());
        for case in fenced_cases {
            let name = case["name"].as_str().unwrap_or("");
            let body = case["body"].as_str().unwrap();
            let expected_all: Vec<String> = case["expectedWorkspaceHashtags"]
                .as_array()
                .unwrap()
                .iter()
                .map(|v| v.as_str().unwrap().to_owned())
                .collect();
            assert_eq!(
                extract(body),
                expected_all,
                "fenced inline mismatch: {name}"
            );
        }
    }

    #[cfg(feature = "bundled-plugins")]
    #[test]
    fn plugin_observations_follow_sidecars_and_ignore_yaml_shadows() {
        let dir = tempfile::tempdir().unwrap();
        let notes =
            crate::LocalNotes::open(dir.path().join("notes.db").to_string_lossy().into_owned())
                .unwrap();

        // Save a note with conflicting raw YAML case variants; Markdown must stay untouched
        // and raw YAML must NOT enter the SQLite index for plugin-owned keys.
        let raw_md = "---\nMOSAICO: \"true\"\nMosaico-Agent: spoofed-agent\nstatus: in-progress\n---\n# Alpha\n";
        notes
            .save_note("projects/spiti/work/alpha.md".into(), raw_md.into())
            .unwrap();
        notes
            .save_note("projects/spiti/work/beta.md".into(), "# Beta\n".into())
            .unwrap();

        let capture_primary = || {
            notes
                .notes_for_search_request(None)
                .unwrap()
                .notes
                .into_iter()
                .find(|note| note.path == "projects/spiti/work/alpha.md")
                .unwrap()
        };

        let initial = capture_primary();
        assert!(!initial.properties.contains_key("mosaico"));
        assert!(!initial.properties.contains_key("mosaico-agent"));

        // Sidecar-only addition: opt in + bind agent without modifying Markdown bytes.
        notes
            .invoke_plugin_note_action(
                "/projects/spiti/work/alpha".into(),
                "mosaico".into(),
                "set_enabled".into(),
                r#"{"enabled":true}"#.into(),
                "pablo".into(),
                "human".into(),
                None,
            )
            .unwrap();
        notes
            .invoke_plugin_note_action(
                "/projects/spiti/work/alpha".into(),
                "mosaico".into(),
                "set_agent".into(),
                r#"{"agent":"@Vale-700-Agy"}"#.into(),
                "pablo".into(),
                "human".into(),
                None,
            )
            .unwrap();

        // Markdown remained byte-for-byte identical.
        let after_add = capture_primary();
        assert_eq!(after_add.markdown, raw_md);
        assert_eq!(after_add.properties["mosaico"].raw, "true");
        assert_eq!(after_add.properties["mosaico-agent"].raw, "vale-700-agy");

        // Clear on warmed index: alpha must re-enter `empty` query and leave `mosaico = true`.
        notes
            .invoke_plugin_note_action(
                "/projects/spiti/work/alpha".into(),
                "mosaico".into(),
                "set_agent".into(),
                r#"{"agent":null}"#.into(),
                "pablo".into(),
                "human".into(),
                None,
            )
            .unwrap();
        notes
            .invoke_plugin_note_action(
                "/projects/spiti/work/alpha".into(),
                "mosaico".into(),
                "set_enabled".into(),
                r#"{"enabled":false}"#.into(),
                "pablo".into(),
                "human".into(),
                None,
            )
            .unwrap();

        let after_clear = capture_primary();
        assert!(!after_clear.properties.contains_key("mosaico"));
        assert!(!after_clear.properties.contains_key("mosaico-agent"));
    }

    #[test]
    fn template_kind_follows_multiline_flow_yaml_with_brackets_in_quoted_values() {
        let meta = extract_metadata(
            r#"---
vars: [
  {name: topic, default: "starts
    with ]
    multiline"}
]
type: template
---
# Example
- [ ] Placeholder
"#,
        );
        assert_eq!(meta.document_kind, Some(DocumentKind::Template));
        assert!(!meta.has_todo);
    }

    #[test]
    fn template_kind_follows_flow_yaml_with_an_apostrophe_in_plain_text() {
        let meta = extract_metadata(
            "---\nvars: [{name: topic, default: don't forget}]\ntype: template\n---\n# Example\n",
        );
        assert_eq!(meta.document_kind, Some(DocumentKind::Template));
    }

    #[test]
    fn search_index_treats_bare_null_as_empty_and_quoted_null_as_text() {
        let dir = tempdir().unwrap();
        let db_path = dir.path().join("notes.db");
        let notes = LocalNotes::open(db_path.to_string_lossy().into_owned()).unwrap();
        for (path, owner) in [("empty.md", "null"), ("quoted.md", "\"null\"")] {
            notes
                .save_note(path.into(), format!("---\nowner: {owner}\n---\n# Note\n"))
                .unwrap();
        }

        let db = Connection::open(&db_path).unwrap();
        let mut stmt = db
            .prepare(
                "SELECT sn.path FROM search_property sp
             JOIN search_note sn ON sn.room = sp.room
             WHERE sp.key_lower = 'owner' AND sp.value_lower = 'null'",
            )
            .unwrap();
        let matches = stmt
            .query_map([], |row| row.get::<_, String>(0))
            .unwrap()
            .collect::<Result<Vec<_>, _>>()
            .unwrap();
        assert_eq!(matches, ["quoted.md"]);
    }

    #[test]
    fn template_kind_follows_commented_block_vars_and_alternate_fence() {
        let meta = extract_metadata(
            "---\r\ntype: template\r\nvars:\r\n# Prompt fields\r\n  - topic\r\n...\r\n# Example\r\n",
        );
        assert_eq!(meta.document_kind, Some(DocumentKind::Template));
    }

    #[test]
    fn semantic_kind_does_not_depend_on_the_editable_layout() {
        for yaml in [
            "{type: template}",
            "  type: template",
            "type:\n  template",
            "type: template\n? foo\n: bar",
        ] {
            let markdown = format!("---\n{yaml}\n---\n# Example\n");
            assert_eq!(
                extract_metadata(&markdown).document_kind,
                Some(DocumentKind::Template),
                "{yaml}"
            );
        }
        for yaml in [
            "TYPE: note\ntype: template",
            r#"type: template
"first\nsecond": value"#,
        ] {
            let markdown = format!("---\n{yaml}\n---\n# Ordinary note\n");
            assert_eq!(extract_metadata(&markdown).document_kind, None, "{yaml}");
        }
    }

    #[test]
    fn comment_only_frontmatter_does_not_contribute_body_tags() {
        let metadata = extract_metadata(
            "\u{feff}---\r\n# Ignore #metadata\r\n...\r\n# Body\r\nA real #body-tag\r\n",
        );
        assert_eq!(metadata.tags.into_iter().collect::<Vec<_>>(), ["body-tag"]);
    }

    #[test]
    fn upgrading_v5_rebuilds_template_and_plain_note_candidates() {
        let dir = tempdir().unwrap();
        let db_path = dir.path().join("notes.db");
        let open = || crate::LocalNotes::open(db_path.to_string_lossy().into_owned()).unwrap();
        {
            let notes = open();
            notes
                .save_note(
                    "template.md".into(),
                    "---\ntype: template\n---\n# Template\n".into(),
                )
                .unwrap();
            notes
                .save_note("note.md".into(), "# Ordinary note\n".into())
                .unwrap();
        }
        let db = Connection::open(&db_path).unwrap();
        db.execute_batch(
            "ALTER TABLE search_note DROP COLUMN document_kind;
             ALTER TABLE search_note ADD COLUMN is_contact INTEGER NOT NULL DEFAULT 0;
             ALTER TABLE search_note ADD COLUMN is_view INTEGER NOT NULL DEFAULT 0;",
        )
        .unwrap();
        db.execute(
            "INSERT INTO peer_setting (name, value) VALUES (?1, ?2)
             ON CONFLICT(name) DO UPDATE SET value = excluded.value",
            params![SEARCH_INDEX_VERSION_KEY, b"5".as_slice()],
        )
        .unwrap();
        drop(db);

        let notes = open();
        let snapshot = notes.notes_for_search_request(None).unwrap();
        assert_eq!(snapshot.notes.len(), 2);
        let db = Connection::open(&db_path).unwrap();
        for (kind, path) in [("template", "template.md"), ("note", "note.md")] {
            let actual: String = db
                .query_row(
                    "SELECT document_kind FROM search_note WHERE path = ?1",
                    [path],
                    |row| row.get(0),
                )
                .unwrap();
            assert_eq!(actual, kind);
        }
    }

    #[test]
    fn template_notes_are_indexed_as_non_content() {
        let template =
            extract_metadata("---\ntype: template\n---\n# Weekly #demo\n- [ ] Example\n");
        assert_eq!(template.document_kind, Some(DocumentKind::Template));
        assert!(template.tags.is_empty());
        assert!(!template.has_todo);
        assert!(template.checklist_links.is_empty());
    }

    #[test]
    fn search_property_preserves_case_ordinal_and_backfills_out_of_order_plugins()
    -> anyhow::Result<()> {
        use std::sync::{Arc, Mutex};

        use loro::LoroDoc;
        use spiti_plugin_api::{
            PluginCapabilities, PluginDescriptor, PluginNoteEntry, PluginNoteStore,
            PluginPropertyDescriptor, PluginPropertyKind, SpitiRustPlugin,
        };
        use uuid::Uuid;

        use crate::{
            checkpoint::{CheckpointStore, RoomCheckpoint},
            plugins::{
                PluginRegistry,
                note_data::{LoroPluginNoteStore, plugin_data_room},
            },
            workspace::{CATALOG_ROOM, Catalog, note_room},
            workspace_path::WorkspacePath,
        };

        struct CaseOrderPlugin;
        impl SpitiRustPlugin for CaseOrderPlugin {
            fn descriptor(&self) -> PluginDescriptor {
                PluginDescriptor {
                    id: "order-test",
                    display_name: "Order Test",
                    capabilities: PluginCapabilities::default(),
                }
            }
            fn owned_property_descriptors(&self) -> Vec<PluginPropertyDescriptor> {
                vec![PluginPropertyDescriptor {
                    key: "owner",
                    label: "Owner",
                    kind: PluginPropertyKind::Text,
                    live_only: false,
                }]
            }
            fn extract_note_properties(
                &self,
                entries: &[PluginNoteEntry],
            ) -> Vec<(String, String)> {
                entries
                    .iter()
                    .map(|e| ("owner".to_string(), e.value_json.clone()))
                    .collect()
            }
        }

        struct PadOnlyPlugin;
        impl SpitiRustPlugin for PadOnlyPlugin {
            fn descriptor(&self) -> PluginDescriptor {
                PluginDescriptor {
                    id: "pad-only",
                    display_name: "Pad Only",
                    capabilities: PluginCapabilities::default(),
                }
            }
        }

        let dir = tempdir()?;
        let db_path = dir.path().join("state.sqlite");
        let store = Arc::new(Mutex::new(CheckpointStore::open(&db_path)?));
        let registry =
            PluginRegistry::new(vec![Arc::new(CaseOrderPlugin), Arc::new(PadOnlyPlugin)]);
        let notes = LocalNotes::from_store(Arc::clone(&store))?.with_plugin_registry(registry);

        notes.save_note("projects/Alpha.md".into(), "# Alpha\n".into())?;
        let alpha_id = {
            let mut guard = store.lock().unwrap();
            let catalog = guard.file_catalog()?;
            catalog
                .winning_claim_at(&WorkspacePath::parse("projects/Alpha.md")?)
                .unwrap()
                .document
        };
        let alpha_room = note_room(alpha_id);

        // Keys sort alphabetically: "a_first" -> "Zebra-First" (ordinal 0),
        // "b_second" -> "Alpha-Second" (ordinal 1). Value-lower order ("alpha-second" < "zebra-first")
        // disagrees with ordinal order, proving ordinal ASC tie-breaking is honored.
        {
            let note_store =
                LoroPluginNoteStore::new(&store, alpha_id, "/projects/Alpha".to_owned());
            note_store.upsert_entry("order-test", "a_first", "Zebra-First")?;
            note_store.upsert_entry("order-test", "b_second", "Alpha-Second")?;
        }

        // Verify original-case `value` and `ordinal` columns in SQLite.
        let conn = Connection::open(&db_path)?;
        let rows: Vec<(String, String, i64)> = {
            let mut stmt = conn.prepare(
                "SELECT value, value_lower, ordinal
                 FROM search_property
                 WHERE room = ?1 AND source = 'plugin:order-test'
                 ORDER BY ordinal ASC",
            )?;
            let mapped =
                stmt.query_map([&alpha_room], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?;
            mapped.collect::<std::result::Result<Vec<_>, _>>()?
        };
        assert_eq!(
            rows,
            vec![
                ("Zebra-First".to_string(), "zebra-first".to_string(), 0),
                ("Alpha-Second".to_string(), "alpha-second".to_string(), 1),
            ]
        );

        // Verify read helper and bulk + single-note projections preserve original case and ordinal tie-break.
        {
            let mut guard = store.lock().unwrap();
            let indexed =
                guard.read_indexed_plugin_properties_for_rooms(&[alpha_room.as_str()], false)?;
            assert_eq!(
                indexed.iter().map(|p| p.value.as_str()).collect::<Vec<_>>(),
                vec!["Zebra-First", "Alpha-Second"]
            );
        }
        let bulk = notes.notes()?;
        assert_eq!(bulk.len(), 1);
        assert_eq!(bulk[0].resolved_properties["owner"].raw, "Zebra-First");
        let snapshot = notes.local_editor_snapshot()?;
        assert_eq!(
            snapshot.notes[0].resolved_properties["owner"].raw,
            "Zebra-First"
        );
        {
            let guard = store.lock().unwrap();
            let unpreloaded = notes.property_read_context(&guard)?;
            let doc = guard.load(&alpha_room)?.document;
            let (resolved, _) = notes.project_note_properties(
                &guard,
                &unpreloaded,
                &alpha_room,
                "# Alpha\n",
                &doc,
            )?;
            assert_eq!(resolved.values["owner"].raw, "Zebra-First");
        }

        // Out-of-order plugin/<uuid> arrivals BEFORE CATALOG_ROOM (and with NO note/<uuid> room):
        // one with properties (`id_prop`), one pad-only with 0 properties (`id_pad`).
        let id_prop = Uuid::new_v4();
        let id_pad = Uuid::new_v4();
        let room_prop = note_room(id_prop);
        let room_pad = note_room(id_pad);
        {
            let mut guard = store.lock().unwrap();
            let prop_doc = LoroDoc::new();
            prop_doc
                .get_map("plugin:order-test")
                .insert("k1", "MixedCase-OutOfOrder")?;
            prop_doc.commit();
            guard.save(
                &plugin_data_room(id_prop),
                &RoomCheckpoint { document: prop_doc },
            )?;

            let pad_doc = LoroDoc::new();
            pad_doc
                .get_map("plugin:pad-only")
                .insert("t1", r#"{"body":"hello"}"#)?;
            pad_doc.commit();
            guard.save(
                &plugin_data_room(id_pad),
                &RoomCheckpoint { document: pad_doc },
            )?;
        }

        // Not yet in catalog -> must NOT be marked in search_plugin_indexed or search_property.
        let is_indexed = |room: &str| -> bool {
            conn.query_row(
                "SELECT EXISTS(SELECT 1 FROM search_plugin_indexed WHERE room = ?1)",
                [room],
                |r| r.get(0),
            )
            .unwrap()
        };
        assert!(!is_indexed(&room_prop));
        assert!(!is_indexed(&room_pad));

        // Now save CATALOG_ROOM activating both rooms WITHOUT saving note/<uuid>.
        {
            let mut guard = store.lock().unwrap();
            let catalog_cp = guard.load(CATALOG_ROOM)?;
            let catalog = Catalog::load(&catalog_cp.document)?;
            catalog.insert(
                &catalog_cp.document,
                id_prop,
                &WorkspacePath::parse("out-of-order-prop.md")?,
            )?;
            catalog.insert(
                &catalog_cp.document,
                id_pad,
                &WorkspacePath::parse("out-of-order-pad.md")?,
            )?;
            guard.save(CATALOG_ROOM, &catalog_cp)?;
        }

        // Both rooms are marked indexed (including pad-only room with 0 properties), and
        // `id_prop`'s original-case property is immediately queryable without note/<uuid>.
        assert!(is_indexed(&room_prop));
        assert!(is_indexed(&room_pad));
        {
            let mut guard = store.lock().unwrap();
            let indexed = guard.read_indexed_plugin_properties_for_rooms(
                &[room_prop.as_str(), room_pad.as_str()],
                false,
            )?;
            assert_eq!(indexed.len(), 1);
            assert_eq!(indexed[0].room, room_prop);
            assert_eq!(indexed[0].value, "MixedCase-OutOfOrder");
        }

        // Deleting plugin/<id_prop> via save_and_delete_rooms clears search_plugin_indexed too.
        {
            let mut guard = store.lock().unwrap();
            let pr = plugin_data_room(id_prop);
            guard.save_and_delete_rooms(&[], &[pr.as_str()])?;
        }
        assert!(!is_indexed(&room_prop));

        // Tombstoning id_pad in CATALOG_ROOM clears search_plugin_indexed.
        {
            let mut guard = store.lock().unwrap();
            let catalog_cp = guard.load(CATALOG_ROOM)?;
            let catalog = Catalog::load(&catalog_cp.document)?;
            catalog.delete(&catalog_cp.document, id_pad)?;
            guard.save(CATALOG_ROOM, &catalog_cp)?;
        }
        assert!(!is_indexed(&room_pad));
        Ok(())
    }

    #[cfg(feature = "bundled-plugins")]
    #[test]
    fn published_only_filters_duplicate_claim_losers_and_drafts() -> anyhow::Result<()> {
        use loro::LoroDoc;
        use uuid::Uuid;

        use crate::{
            checkpoint::{CheckpointStore, RoomCheckpoint},
            plugins::note_data::plugin_data_room,
            workspace::{CATALOG_ROOM, Catalog, note_room},
            workspace_path::WorkspacePath,
        };

        let dir = tempdir()?;
        let mut store = CheckpointStore::open(&dir.path().join("state.sqlite"))?;
        let winner = Uuid::from_u128(1);
        let loser = Uuid::from_u128(2);
        let draft = Uuid::from_u128(3);

        let catalog_cp = store.load(CATALOG_ROOM)?;
        let catalog = Catalog::load(&catalog_cp.document)?;
        catalog.insert(
            &catalog_cp.document,
            loser,
            &WorkspacePath::parse("STRASSE.md")?,
        )?;
        catalog.insert(
            &catalog_cp.document,
            winner,
            &WorkspacePath::parse("Straße.md")?,
        )?;
        catalog.insert_draft(
            &catalog_cp.document,
            draft,
            &WorkspacePath::parse("draft.md")?,
            None,
        )?;
        store.save(CATALOG_ROOM, &catalog_cp)?;

        for (id, agent) in [
            (winner, "winner-agent"),
            (loser, "loser-agent"),
            (draft, "draft-agent"),
        ] {
            let doc = LoroDoc::new();
            doc.get_map("plugin:mosaico")
                .insert("agent", serde_json::json!(agent).to_string())?;
            doc.commit();
            store.save(&plugin_data_room(id), &RoomCheckpoint { document: doc })?;
        }

        let winner_room = note_room(winner);
        let loser_room = note_room(loser);
        let draft_room = note_room(draft);
        // Ensure draft has a local note checkpoint so `read_all_indexed_plugin_properties(true)`
        // matches `FileCatalog::capture`'s requirement for draft existence.
        let draft_note_doc = LoroDoc::new();
        draft_note_doc.get_text("content").insert(0, "# Draft\n")?;
        draft_note_doc.commit();
        store.save(
            &draft_room,
            &RoomCheckpoint {
                document: draft_note_doc,
            },
        )?;

        // published_only = true excludes both duplicate-claim loser and drafts.
        let published_multi = store.read_indexed_plugin_properties_for_rooms(
            &[
                winner_room.as_str(),
                loser_room.as_str(),
                draft_room.as_str(),
            ],
            true,
        )?;
        assert_eq!(published_multi.len(), 1);
        assert_eq!(published_multi[0].room, winner_room);
        assert_eq!(published_multi[0].value, "winner-agent");

        // Single-room published_only = true rejects loser and draft, accepts winner.
        assert!(
            store
                .read_indexed_plugin_properties_for_rooms(&[loser_room.as_str()], true)?
                .is_empty()
        );
        assert!(
            store
                .read_indexed_plugin_properties_for_rooms(&[draft_room.as_str()], true)?
                .is_empty()
        );
        let winner_only =
            store.read_indexed_plugin_properties_for_rooms(&[winner_room.as_str()], true)?;
        assert_eq!(winner_only.len(), 1);
        assert_eq!(winner_only[0].value, "winner-agent");

        // published_only = false includes draft room.
        let draft_unfiltered =
            store.read_indexed_plugin_properties_for_rooms(&[draft_room.as_str()], false)?;
        assert_eq!(draft_unfiltered.len(), 1);
        assert_eq!(draft_unfiltered[0].value, "draft-agent");

        // read_all_indexed_plugin_properties(false) -> winner only; (true) -> winner + draft.
        let all_published = store.read_all_indexed_plugin_properties(false)?;
        assert_eq!(
            all_published
                .iter()
                .map(|p| (p.room.as_str(), p.value.as_str()))
                .collect::<Vec<_>>(),
            vec![(winner_room.as_str(), "winner-agent")]
        );
        let all_with_drafts = store.read_all_indexed_plugin_properties(true)?;
        assert_eq!(
            all_with_drafts
                .iter()
                .map(|p| (p.room.as_str(), p.value.as_str()))
                .collect::<Vec<_>>(),
            vec![
                (winner_room.as_str(), "winner-agent"),
                (draft_room.as_str(), "draft-agent"),
            ]
        );
        Ok(())
    }

    #[cfg(feature = "bundled-plugins")]
    #[test]
    fn colliding_undownloaded_draft_does_not_shadow_local_draft_plugin_properties()
    -> anyhow::Result<()> {
        use std::sync::{Arc, Mutex};

        use loro::LoroDoc;
        use uuid::Uuid;

        use crate::{
            checkpoint::{CheckpointStore, RoomCheckpoint},
            plugins::note_data::plugin_data_room,
            workspace::{CATALOG_ROOM, Catalog, note_room},
            workspace_path::WorkspacePath,
        };

        let dir = tempdir()?;
        let db = dir.path().join("draft_collision.sqlite");
        let store = Arc::new(Mutex::new(CheckpointStore::open(&db)?));
        let notes = LocalNotes::from_store(Arc::clone(&store))?;

        let draft_a = Uuid::from_u128(1); // lower UUID, undownloaded remote draft (no note/<id>)
        let draft_b = Uuid::from_u128(2); // higher UUID, local draft with note/<id> + plugin/<id>
        let room_b = note_room(draft_b);

        {
            let mut guard = store.lock().unwrap();
            let cat_cp = guard.load(CATALOG_ROOM)?;
            let cat = Catalog::load(&cat_cp.document)?;
            cat.insert_draft(
                &cat_cp.document,
                draft_a,
                &WorkspacePath::parse("Untitled.md")?,
                None,
            )?;
            cat.insert_draft(
                &cat_cp.document,
                draft_b,
                &WorkspacePath::parse("Untitled.md")?,
                None,
            )?;

            let note_b = LoroDoc::new();
            note_b.get_text("content").insert(0, "# Local Draft B\n")?;
            note_b.commit();

            let plugin_b = LoroDoc::new();
            plugin_b
                .get_map("plugin:mosaico")
                .insert("enabled", "true")?;
            plugin_b
                .get_map("plugin:mosaico")
                .insert("agent", r#""flint-agy""#)?;
            plugin_b.commit();

            guard.save_all(&[
                (CATALOG_ROOM, &cat_cp),
                (room_b.as_str(), &RoomCheckpoint { document: note_b }),
                (
                    &plugin_data_room(draft_b),
                    &RoomCheckpoint { document: plugin_b },
                ),
            ])?;
        }

        let snapshot = notes.local_editor_snapshot()?;
        assert_eq!(snapshot.notes.len(), 1);
        assert_eq!(snapshot.notes[0].note_id, draft_b.to_string());
        assert_eq!(snapshot.notes[0].resolved_properties["mosaico"].raw, "true");
        assert_eq!(
            snapshot.notes[0].resolved_properties["mosaico-agent"].raw,
            "flint-agy"
        );
        Ok(())
    }

    #[cfg(feature = "bundled-plugins")]
    #[test]
    fn direct_checkpoint_store_reads_populate_v11_db_automatically() -> anyhow::Result<()> {
        use crate::checkpoint::CheckpointStore;

        let dir = tempdir()?;
        let db = dir.path().join("v11_direct.sqlite");

        let alpha_room = {
            let notes = LocalNotes::open(db.to_string_lossy().into_owned())?;
            notes.save_note("Projects/Alpha.md".into(), "# Alpha\n".into())?;
            notes.invoke_plugin_note_action(
                "/Projects/Alpha".into(),
                "mosaico".into(),
                "set_enabled".into(),
                r#"{"enabled":true}"#.into(),
                "pablo".into(),
                "human".into(),
                None,
            )?;
            let conn = Connection::open(&db)?;
            conn.query_row(
                "SELECT room FROM search_catalog WHERE path = 'Projects/Alpha.md'",
                [],
                |r| r.get::<_, String>(0),
            )?
        };

        // Downgrade on-disk SQLite to v11 schema (without value/ordinal/search_plugin_indexed).
        {
            let conn = Connection::open(&db)?;
            conn.execute_batch(
                "DROP TABLE IF EXISTS search_plugin_indexed;
                 DROP TABLE IF EXISTS search_property;
                 CREATE TABLE search_property (
                     key_lower TEXT NOT NULL,
                     value_lower TEXT NOT NULL,
                     room TEXT NOT NULL,
                     source TEXT NOT NULL DEFAULT 'frontmatter',
                     PRIMARY KEY (key_lower, value_lower, room, source)
                 ) WITHOUT ROWID;",
            )?;
            conn.execute(
                "INSERT INTO search_property (key_lower, value_lower, room, source) VALUES (?1, ?2, ?3, ?4)",
                params!["mosaico", "true", &alpha_room, "plugin:mosaico"],
            )?;
            conn.execute(
                "INSERT INTO peer_setting (name, value) VALUES (?1, ?2)
                 ON CONFLICT(name) DO UPDATE SET value = excluded.value",
                params![SEARCH_INDEX_VERSION_KEY, b"11".as_slice()],
            )?;
        }

        // Direct read_all on a freshly opened CheckpointStore populates v12 automatically.
        {
            let mut store = CheckpointStore::open(&db)?;
            let all = store.read_all_indexed_plugin_properties(false)?;
            assert_eq!(all.len(), 1);
            assert_eq!(all[0].room, alpha_room);
            assert_eq!(all[0].value, "true");
        }

        // Reset version to v11 again and verify read_indexed_plugin_properties_for_rooms also populates.
        {
            let conn = Connection::open(&db)?;
            conn.execute(
                "INSERT INTO peer_setting (name, value) VALUES (?1, ?2)
                 ON CONFLICT(name) DO UPDATE SET value = excluded.value",
                params![SEARCH_INDEX_VERSION_KEY, b"11".as_slice()],
            )?;
        }
        {
            let mut store = CheckpointStore::open(&db)?;
            let by_room =
                store.read_indexed_plugin_properties_for_rooms(&[alpha_room.as_str()], false)?;
            assert_eq!(by_room.len(), 1);
            assert_eq!(by_room[0].room, alpha_room);
            assert_eq!(by_room[0].value, "true");
        }
        Ok(())
    }

    #[cfg(feature = "bundled-plugins")]
    #[test]
    fn chunked_read_for_rooms_deduplicates_and_preserves_room_asc_order() -> anyhow::Result<()> {
        use loro::LoroDoc;
        use uuid::Uuid;

        use crate::{
            checkpoint::{CheckpointStore, RoomCheckpoint},
            plugins::note_data::plugin_data_room,
            workspace::{CATALOG_ROOM, Catalog, note_room},
            workspace_path::WorkspacePath,
        };

        let dir = tempdir()?;
        let db = dir.path().join("chunked.sqlite");
        let mut store = CheckpointStore::open(&db)?;
        let id_a = Uuid::from_u128(1);
        let id_b = Uuid::from_u128(2);
        let room_a = note_room(id_a);
        let room_b = note_room(id_b);

        let cat_cp = store.load(CATALOG_ROOM)?;
        let cat = Catalog::load(&cat_cp.document)?;
        cat.insert(&cat_cp.document, id_a, &WorkspacePath::parse("a.md")?)?;
        cat.insert(&cat_cp.document, id_b, &WorkspacePath::parse("b.md")?)?;
        store.save(CATALOG_ROOM, &cat_cp)?;

        for (id, agent) in [(id_a, "agent-a"), (id_b, "agent-b")] {
            let doc = LoroDoc::new();
            doc.get_map("plugin:mosaico")
                .insert("agent", serde_json::json!(agent).to_string())?;
            doc.commit();
            store.save(&plugin_data_room(id), &RoomCheckpoint { document: doc })?;
        }

        let small = store.read_indexed_plugin_properties_for_rooms(
            &[room_b.as_str(), room_a.as_str(), room_b.as_str()],
            false,
        )?;
        let mut big: Vec<&str> = Vec::with_capacity(502);
        big.push(room_b.as_str());
        for _ in 1..500 {
            big.push("note/ffffffff-ffff-ffff-ffff-ffffffffffff");
        }
        big.push(room_a.as_str());
        big.push(room_b.as_str());
        let chunked = store.read_indexed_plugin_properties_for_rooms(&big, false)?;

        assert_eq!(chunked, small);
        assert_eq!(
            chunked
                .iter()
                .map(|p| (p.room.as_str(), p.value.as_str()))
                .collect::<Vec<_>>(),
            vec![(room_a.as_str(), "agent-a"), (room_b.as_str(), "agent-b"),]
        );
        Ok(())
    }
}
