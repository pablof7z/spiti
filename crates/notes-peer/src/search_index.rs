use std::collections::{BTreeSet, HashMap, HashSet};

use anyhow::Result;
use loro::{LoroDoc, LoroValue};
use rusqlite::{Connection, OptionalExtension, Transaction, params};

use crate::{
    link_rewrite::inside_fenced_code, linked_checklist::parse_link_only_checklist_line,
    logical_path::LogicalPath, property_schema::normalize_property_key_str,
    workspace_path::WorkspacePath,
};

pub const SEARCH_INDEX_VERSION: &[u8] = b"9";
pub const SEARCH_INDEX_VERSION_KEY: &str = "search-index-version";

pub(crate) fn create_tables(db: &Connection) -> Result<()> {
    db.execute_batch(
        "CREATE TABLE IF NOT EXISTS search_catalog (
             room TEXT PRIMARY KEY NOT NULL,
             path TEXT NOT NULL,
             path_lower TEXT NOT NULL
         ) STRICT;
         CREATE INDEX IF NOT EXISTS idx_search_catalog_path_lower
             ON search_catalog (path_lower);
         CREATE TABLE IF NOT EXISTS search_note (
             room TEXT PRIMARY KEY NOT NULL,
             path TEXT NOT NULL,
             path_lower TEXT NOT NULL,
             has_document INTEGER NOT NULL CHECK (has_document IN (0, 1)),
             is_directly_archived INTEGER NOT NULL CHECK (is_directly_archived IN (0, 1)),
             is_contact INTEGER NOT NULL CHECK (is_contact IN (0, 1)),
             is_view INTEGER NOT NULL CHECK (is_view IN (0, 1)),
             has_todo INTEGER NOT NULL CHECK (has_todo IN (0, 1)),
             has_open_todo INTEGER NOT NULL CHECK (has_open_todo IN (0, 1)),
             has_done_todo INTEGER NOT NULL CHECK (has_done_todo IN (0, 1)),
             created_at_ms INTEGER NOT NULL DEFAULT 0,
             updated_at_ms INTEGER NOT NULL,
             created_by TEXT NOT NULL DEFAULT ''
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
             PRIMARY KEY (key_lower, value_lower, room, source)
         ) WITHOUT ROWID;
         CREATE INDEX IF NOT EXISTS idx_search_property_room ON search_property (room);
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
    let has_inherited_archive: bool = db
        .prepare("PRAGMA table_info(search_note)")?
        .query_map([], |row| row.get::<_, String>(1))?
        .collect::<std::result::Result<Vec<_>, _>>()?
        .iter()
        .any(|col| col == "is_archived");
    if has_inherited_archive {
        db.execute_batch(
            "DROP INDEX IF EXISTS idx_search_note_active;
             ALTER TABLE search_note DROP COLUMN is_archived;",
        )?;
    }
    let has_created_at_ms: bool = db
        .prepare("PRAGMA table_info(search_note)")?
        .query_map([], |row| row.get::<_, String>(1))?
        .collect::<std::result::Result<Vec<_>, _>>()?
        .iter()
        .any(|col| col == "created_at_ms");
    if !has_created_at_ms {
        db.execute(
            "ALTER TABLE search_note ADD COLUMN created_at_ms INTEGER NOT NULL DEFAULT 0",
            [],
        )?;
        db.execute("DELETE FROM search_note", [])?;
    }
    let has_created_by: bool = db
        .prepare("PRAGMA table_info(search_note)")?
        .query_map([], |row| row.get::<_, String>(1))?
        .collect::<std::result::Result<Vec<_>, _>>()?
        .iter()
        .any(|col| col == "created_by");
    if !has_created_by {
        db.execute(
            "ALTER TABLE search_note ADD COLUMN created_by TEXT NOT NULL DEFAULT ''",
            [],
        )?;
        db.execute("DELETE FROM search_note", [])?;
    }
    let has_property_source: bool = db
        .prepare("PRAGMA table_info(search_property)")?
        .query_map([], |row| row.get::<_, String>(1))?
        .collect::<std::result::Result<Vec<_>, _>>()?
        .iter()
        .any(|col| col == "source");
    if !has_property_source {
        db.execute_batch(
            "DROP TABLE IF EXISTS search_property;
             CREATE TABLE search_property (
                 key_lower TEXT NOT NULL,
                 value_lower TEXT NOT NULL,
                 room TEXT NOT NULL,
                 source TEXT NOT NULL DEFAULT 'frontmatter',
                 PRIMARY KEY (key_lower, value_lower, room, source)
             ) WITHOUT ROWID;
             CREATE INDEX IF NOT EXISTS idx_search_property_room ON search_property (room);",
        )?;
    }
    Ok(())
}

pub fn canonical_property_key(raw: &str) -> String {
    normalize_property_key_str(raw)
}

fn has_sibling_note_for_dir_in_tx(tx: &Transaction<'_>, dir: &str) -> Result<bool> {
    let Ok(logical) = LogicalPath::parse(dir) else {
        return Ok(false);
    };
    let Ok(sibling) = logical.storage_path_for_create() else {
        return Ok(false);
    };
    let key = sibling.comparison_key();
    Ok(tx
        .prepare_cached("SELECT 1 FROM search_catalog WHERE path_lower = ?1 LIMIT 1")?
        .query_row([&key], |_| Ok(()))
        .optional()?
        .is_some())
}

fn companion_dir_for_storage_in_tx(tx: &Transaction<'_>, wp: &WorkspacePath) -> Result<String> {
    if wp.is_readme() && !wp.parent_dir().is_empty() {
        let parent_dir = wp.parent_dir();
        if has_sibling_note_for_dir_in_tx(tx, parent_dir)? {
            return Ok(format!("{parent_dir}/README"));
        }
    }
    Ok(wp.companion_dir().to_owned())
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
    is_contact: bool,
    is_view: bool,
    has_todo: bool,
    has_open_todo: bool,
    has_done_todo: bool,
}

fn is_hashtag_trailing_punct(c: char) -> bool {
    matches!(c, '.' | ',' | ';' | ':' | '!' | '?')
}

fn excluded_hashtag_ranges(chars: &[char]) -> Vec<(usize, usize)> {
    let len = chars.len();
    let mut ranges = Vec::new();

    // Inline code spans: `[^`\r\n]+`
    let mut i = 0;
    while i < len {
        if chars[i] == '`' {
            let mut j = i + 1;
            while j < len && chars[j] != '`' && chars[j] != '\r' && chars[j] != '\n' {
                j += 1;
            }
            if j < len && chars[j] == '`' && j > i + 1 {
                ranges.push((i, j + 1));
                i = j + 1;
                continue;
            }
        }
        i += 1;
    }

    // Markdown link destinations: ]([^)\r\n]+)
    let mut i = 0;
    while i + 2 < len {
        if chars[i] == ']' && chars[i + 1] == '(' {
            let mut j = i + 2;
            while j < len && chars[j] != ')' && chars[j] != '\r' && chars[j] != '\n' {
                j += 1;
            }
            if j < len && chars[j] == ')' && j > i + 2 {
                ranges.push((i, j + 1));
                i = j + 1;
                continue;
            }
        }
        i += 1;
    }

    // Bare URLs: https?://\S+ (ASCII case-insensitive)
    let mut i = 0;
    while i + 7 < len {
        let prefix_len = if chars[i..].len() >= 8
            && chars[i].eq_ignore_ascii_case(&'h')
            && chars[i + 1].eq_ignore_ascii_case(&'t')
            && chars[i + 2].eq_ignore_ascii_case(&'t')
            && chars[i + 3].eq_ignore_ascii_case(&'p')
            && chars[i + 4].eq_ignore_ascii_case(&'s')
            && chars[i + 5] == ':'
            && chars[i + 6] == '/'
            && chars[i + 7] == '/'
        {
            Some(8)
        } else if chars[i].eq_ignore_ascii_case(&'h')
            && chars[i + 1].eq_ignore_ascii_case(&'t')
            && chars[i + 2].eq_ignore_ascii_case(&'t')
            && chars[i + 3].eq_ignore_ascii_case(&'p')
            && chars[i + 4] == ':'
            && chars[i + 5] == '/'
            && chars[i + 6] == '/'
        {
            Some(7)
        } else {
            None
        };
        if let Some(plen) = prefix_len {
            let mut j = i + plen;
            while j < len && !chars[j].is_whitespace() {
                j += 1;
            }
            if j > i + plen {
                ranges.push((i, j));
                i = j;
                continue;
            }
        }
        i += 1;
    }

    ranges
}

fn extract_hashtags_in_text(body: &str) -> Vec<String> {
    let chars: Vec<char> = body.chars().collect();
    let len = chars.len();
    let excluded = excluded_hashtag_ranges(&chars);
    let mut seen = HashSet::new();
    let mut ordered = Vec::new();
    let mut i = 0;
    while i < len {
        if chars[i] == '#' {
            let valid_before = i == 0
                || chars[i - 1].is_whitespace()
                || matches!(chars[i - 1], '(' | '[' | '{' | ',' | ':' | ';');
            if valid_before && i + 1 < len && chars[i + 1].is_alphanumeric() {
                let mut end = i + 1;
                while end < len && !chars[end].is_whitespace() {
                    end += 1;
                }
                let mut tag_end = end;
                while tag_end > i + 1 && is_hashtag_trailing_punct(chars[tag_end - 1]) {
                    tag_end -= 1;
                }
                if i > 0 {
                    let close = match chars[i - 1] {
                        '(' => Some(')'),
                        '[' => Some(']'),
                        '{' => Some('}'),
                        _ => None,
                    };
                    if let Some(c) = close
                        && tag_end > i + 1
                        && chars[tag_end - 1] == c
                    {
                        tag_end -= 1;
                        while tag_end > i + 1 && is_hashtag_trailing_punct(chars[tag_end - 1]) {
                            tag_end -= 1;
                        }
                    }
                }
                if tag_end > i + 1
                    && chars[i + 1..tag_end].iter().any(|c| c.is_alphabetic())
                    && !excluded.iter().any(|&(s, e)| s < tag_end && i < e)
                {
                    let tag: String = chars[i + 1..tag_end]
                        .iter()
                        .collect::<String>()
                        .to_lowercase();
                    if seen.insert(tag.clone()) {
                        ordered.push(tag);
                    }
                }
                i = end;
                continue;
            }
        }
        i += 1;
    }
    ordered
}

fn extract_hashtags(body: &str, out: &mut BTreeSet<String>) {
    let mut in_fence = false;
    let mut prose = String::with_capacity(body.len());
    for line in body.split_inclusive('\n') {
        let trimmed = line.trim_start();
        if trimmed.starts_with("```") || trimmed.starts_with("~~~") {
            in_fence = !in_fence;
            continue;
        }
        if !in_fence {
            prose.push_str(line);
        }
    }
    for tag in extract_hashtags_in_text(&prose) {
        out.insert(tag);
    }
}

fn extract_metadata(markdown: &str) -> ExtractedMetadata {
    let mut meta = ExtractedMetadata::default();
    let (body, scalars) = crate::markdown::read_scalar_frontmatter(markdown);
    for property in scalars {
        let canon = canonical_property_key(&property.key);
        let value = property.value;
        if canon == "archived" && value.eq_ignore_ascii_case("true") {
            meta.is_directly_archived = true;
        }
        if canon == "type" {
            meta.is_contact = value.eq_ignore_ascii_case("contact");
            meta.is_view = value.eq_ignore_ascii_case("view");
        }
        meta.properties.insert(canon, value);
    }

    if !meta.is_view {
        extract_hashtags(body, &mut meta.tags);
    }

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

    let mut active: HashMap<String, WorkspacePath> = HashMap::with_capacity(paths.len());
    for (id, value) in paths.iter() {
        if matches!(tombstones.get(id), Some(LoroValue::Bool(true))) {
            continue;
        }
        let LoroValue::String(raw_path) = value else {
            continue;
        };
        if let Ok(parsed) = WorkspacePath::parse(raw_path.as_ref()) {
            active.insert(format!("note/{id}"), parsed);
        }
    }

    let mut existing: HashMap<String, (String, String)> = HashMap::new();
    {
        let mut stmt = tx.prepare_cached("SELECT room, path, path_lower FROM search_catalog")?;
        let rows = stmt.query_map([], |row| {
            Ok((
                row.get::<_, String>(0)?,
                row.get::<_, String>(1)?,
                row.get::<_, String>(2)?,
            ))
        })?;
        for row in rows {
            let (room, path, path_lower) = row?;
            existing.insert(room, (path, path_lower));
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
        "INSERT INTO search_catalog (room, path, path_lower) VALUES (?1, ?2, ?3)
         ON CONFLICT(room) DO UPDATE SET path = excluded.path, path_lower = excluded.path_lower",
    )?;
    for (room, path) in active {
        let path_key = path.comparison_key();
        let unchanged = existing
            .get(&room)
            .is_some_and(|(old_path, old_key)| old_path == path.as_str() && old_key == &path_key);
        if !unchanged {
            let was_existing = existing.contains_key(&room);
            upsert_cat.execute(params![room, path.as_str(), path_key])?;
            if was_existing {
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
             is_contact, is_view, has_todo, has_open_todo, has_done_todo,
             created_at_ms, updated_at_ms, created_by
         ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13)
         ON CONFLICT(room) DO UPDATE SET
             path = excluded.path,
             path_lower = excluded.path_lower,
             has_document = excluded.has_document,
             is_directly_archived = excluded.is_directly_archived,
             is_contact = excluded.is_contact,
             is_view = excluded.is_view,
             has_todo = excluded.has_todo,
             has_open_todo = excluded.has_open_todo,
             has_done_todo = excluded.has_done_todo,
             created_at_ms = excluded.created_at_ms,
             updated_at_ms = excluded.updated_at_ms,
             created_by = excluded.created_by",
    )?
    .execute(params![
        room,
        wp.as_str(),
        wp.comparison_key(),
        i64::from(has_document),
        i64::from(meta.is_directly_archived),
        i64::from(meta.is_contact),
        i64::from(meta.is_view),
        i64::from(meta.has_todo),
        i64::from(meta.has_open_todo),
        i64::from(meta.has_done_todo),
        created_at_ms,
        updated_at_ms,
        created_by,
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
        let registry = crate::plugins::PluginRegistry::compiled();
        let mut ins = tx.prepare_cached(
            "INSERT OR IGNORE INTO search_property (key_lower, value_lower, room, source) VALUES (?1, ?2, ?3, 'frontmatter')",
        )?;
        for (k, v) in &meta.properties {
            if registry.property_owner(k).is_some() {
                continue;
            }
            ins.execute(params![k, v.to_lowercase(), room])?;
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
    note_id: uuid::Uuid,
    plugin_doc: &LoroDoc,
) -> Result<()> {
    let note_room = format!("note/{note_id}");
    tx.prepare_cached("DELETE FROM search_property WHERE room = ?1 AND source != 'frontmatter'")?
        .execute([&note_room])?;
    let registry = crate::plugins::PluginRegistry::compiled();
    let extracted = registry.extract_note_properties_from_doc(plugin_doc, None);
    if !extracted.is_empty() {
        let mut ins = tx.prepare_cached(
            "INSERT OR IGNORE INTO search_property (key_lower, value_lower, room, source) VALUES (?1, ?2, ?3, ?4)",
        )?;
        for prop in extracted {
            let source = format!("plugin:{}", prop.plugin_id);
            ins.execute(params![
                prop.key,
                prop.value.to_lowercase(),
                &note_room,
                source
            ])?;
        }
    }
    Ok(())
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

#[cfg(test)]
mod tests {
    use tempfile::tempdir;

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

        // Archiving projects/app/README.md propagates is_archived to descendants!
        notes
            .save_note(
                "projects/app/README.md".into(),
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
            .save_note("projects/app/README.md".into(), "# App\n".into())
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
            store.save(
                &format!("note/{claim}"),
                &RoomCheckpoint {
                    document,
                    confirmed_coverage: None,
                },
            )?;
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
        use super::{extract_hashtags, extract_hashtags_in_text};
        use std::collections::BTreeSet;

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
            assert_eq!(
                extract_hashtags_in_text(text),
                expected,
                "spanCase mismatch: {name}"
            );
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
                extract_hashtags_in_text(body),
                expected_all,
                "fenced inline mismatch: {name}"
            );
            let expected_no_code: BTreeSet<String> = case["expectedAllPageTagsExcludingCode"]
                .as_array()
                .unwrap()
                .iter()
                .map(|v| v.as_str().unwrap().to_owned())
                .collect();
            let mut actual_no_code = BTreeSet::new();
            extract_hashtags(body, &mut actual_no_code);
            assert_eq!(
                actual_no_code, expected_no_code,
                "fenced block-filtered mismatch: {name}"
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
        notes.set_plugin_enabled("mosaico".into(), true).unwrap();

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
            )
            .unwrap();

        let after_clear = capture_primary();
        assert!(!after_clear.properties.contains_key("mosaico"));
        assert!(!after_clear.properties.contains_key("mosaico-agent"));
    }
}
