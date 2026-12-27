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

pub const SEARCH_INDEX_VERSION: &[u8] = b"11";
pub const SEARCH_INDEX_VERSION_KEY: &str = "search-index-version";
const UNCLASSIFIED_DOCUMENT_KIND: &str = "uncertain";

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
         CREATE INDEX IF NOT EXISTS idx_search_catalog_path_lower
             ON search_catalog (path_lower);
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
    tx.commit()?;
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
        .prepare_cached(
            "SELECT 1 FROM search_catalog WHERE path_lower = ?1 AND is_draft = 0 LIMIT 1",
        )?
        .query_row([&key], |_| Ok(()))
        .optional()?
        .is_some())
}

fn companion_dir_for_storage_in_tx(tx: &Transaction<'_>, wp: &WorkspacePath) -> Result<String> {
    if wp.is_subfolder_readme() {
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
             created_at_ms, updated_at_ms, created_by
         ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)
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
             created_by = excluded.created_by",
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
    let in_catalog: bool = tx
        .prepare_cached("SELECT EXISTS(SELECT 1 FROM search_catalog WHERE room = ?1)")?
        .query_row([&note_room], |row| row.get(0))?;
    if !in_catalog {
        return Ok(());
    }
    let registry = crate::plugins::PluginRegistry::compiled();
    let extracted = registry.extract_note_properties_from_doc(plugin_doc);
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
}
