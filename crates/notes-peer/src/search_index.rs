use std::collections::{BTreeSet, HashMap, HashSet};

use anyhow::Result;
use loro::{LoroDoc, LoroValue};
use rusqlite::{Connection, OptionalExtension, Transaction, TransactionBehavior, params};
use serde_json::Value as JsonValue;

use crate::{
    logical_path::LogicalPath,
    property_schema::{
        is_plugin_computed_property_key_str, normalize_property_key_str,
        parse_property_yaml_scalar_str,
    },
    workspace_path::WorkspacePath,
};

pub const SEARCH_INDEX_VERSION: &[u8] = b"6";
pub const SEARCH_INDEX_VERSION_KEY: &str = "search-index-version";

pub(crate) fn create_tables(db: &Connection) -> Result<()> {
    let tx = Transaction::new_unchecked(db, TransactionBehavior::Immediate)?;
    let note_columns = tx
        .prepare("PRAGMA table_info(search_note)")?
        .query_map([], |row| row.get::<_, String>(1))?
        .collect::<std::result::Result<Vec<_>, _>>()?;
    if !note_columns.is_empty() && !note_columns.iter().any(|column| column == "document_kind") {
        // Derived rows are repopulated from checkpoints by the versioned index rebuild.
        tx.execute("DROP TABLE search_note", [])?;
        tx.execute(
            "DELETE FROM peer_setting WHERE name = ?1",
            [SEARCH_INDEX_VERSION_KEY],
        )?;
    }
    tx.execute_batch(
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
             is_archived INTEGER NOT NULL CHECK (is_archived IN (0, 1)),
             document_kind TEXT NOT NULL,
             has_todo INTEGER NOT NULL CHECK (has_todo IN (0, 1)),
             has_open_todo INTEGER NOT NULL CHECK (has_open_todo IN (0, 1)),
             has_done_todo INTEGER NOT NULL CHECK (has_done_todo IN (0, 1)),
             created_at_ms INTEGER NOT NULL DEFAULT 0,
             updated_at_ms INTEGER NOT NULL
         ) STRICT;
         CREATE INDEX IF NOT EXISTS idx_search_note_active
             ON search_note (has_document, is_archived);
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
         DROP TABLE IF EXISTS search_person;",
    )?;
    let has_property_source: bool = tx
        .prepare("PRAGMA table_info(search_property)")?
        .query_map([], |row| row.get::<_, String>(1))?
        .collect::<std::result::Result<Vec<_>, _>>()?
        .iter()
        .any(|col| col == "source");
    if !has_property_source {
        tx.execute_batch(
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

fn companion_dir_prefix_key_in_tx(
    tx: &Transaction<'_>,
    path: &WorkspacePath,
) -> Result<Option<String>> {
    let dir = companion_dir_for_storage_in_tx(tx, path)?;
    if dir.is_empty() {
        return Ok(None);
    }
    Ok(LogicalPath::parse(&dir)
        .ok()
        .map(|logical| logical.comparison_key()))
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

pub fn normalize_path_prefix_query(raw: &str) -> String {
    let Ok(logical) = LogicalPath::parse(raw) else {
        return String::new();
    };
    if logical.is_root() {
        String::new()
    } else {
        logical.comparison_key()
    }
}

#[derive(Debug, Default, PartialEq, Eq)]
enum DocumentKind {
    #[default]
    Note,
    Contact,
    View,
    Template,
}

impl DocumentKind {
    fn from_type(value: &str) -> Self {
        Self::from_token(&value.trim().to_ascii_lowercase()).unwrap_or_default()
    }

    fn from_token(token: &str) -> Option<Self> {
        match token {
            "note" => Some(Self::Note),
            "contact" => Some(Self::Contact),
            "view" => Some(Self::View),
            "template" => Some(Self::Template),
            _ => None,
        }
    }

    fn as_str(&self) -> &'static str {
        match self {
            Self::Note => "note",
            Self::Contact => "contact",
            Self::View => "view",
            Self::Template => "template",
        }
    }
}

#[derive(Debug, Default)]
struct ExtractedMetadata {
    properties: HashMap<String, String>,
    tags: BTreeSet<String>,
    is_directly_archived: bool,
    document_kind: DocumentKind,
    has_todo: bool,
    has_open_todo: bool,
    has_done_todo: bool,
}

impl ExtractedMetadata {
    fn is_non_content_doc(&self) -> bool {
        matches!(
            self.document_kind,
            DocumentKind::View | DocumentKind::Template
        )
    }
}

fn strip_yaml_inline_comment(raw: &str) -> &str {
    let bytes = raw.as_bytes();
    let mut in_single = false;
    let mut in_double = false;
    let mut i = 0;
    while i < bytes.len() {
        let b = bytes[i];
        if in_double {
            if b == b'\\' && i + 1 < bytes.len() {
                i += 2;
                continue;
            }
            if b == b'"' {
                in_double = false;
            }
        } else if in_single {
            if b == b'\'' {
                if i + 1 < bytes.len() && bytes[i + 1] == b'\'' {
                    i += 2;
                    continue;
                }
                in_single = false;
            }
        } else if b == b'"' {
            in_double = true;
        } else if b == b'\'' {
            in_single = true;
        } else if b == b'#' && (i == 0 || bytes[i - 1] == b' ' || bytes[i - 1] == b'\t') {
            return &raw[..i];
        }
        i += 1;
    }
    raw
}

fn is_yaml_block_scalar_indicator(val: &str) -> bool {
    let mut chars = val.chars();
    let Some(first) = chars.next() else {
        return false;
    };
    if first != '|' && first != '>' {
        return false;
    }
    chars.all(|c| matches!(c, '-' | '+' | '1'..='9'))
}

#[derive(Default)]
struct FlowCollection {
    closing: Vec<u8>,
    quote: Option<u8>,
    escaped: bool,
}

impl FlowCollection {
    fn consume(&mut self, line: &str) -> bool {
        let mut previous = b' ';
        for byte in line.bytes() {
            if let Some(quote) = self.quote {
                if self.escaped {
                    self.escaped = false;
                } else if quote == b'"' && byte == b'\\' {
                    self.escaped = true;
                } else if byte == quote {
                    self.quote = None;
                }
            } else {
                match byte {
                    b'#' if previous.is_ascii_whitespace() => break,
                    b'"' | b'\'' => self.quote = Some(byte),
                    b'[' => self.closing.push(b']'),
                    b'{' => self.closing.push(b'}'),
                    b']' | b'}' if self.closing.last() == Some(&byte) => {
                        self.closing.pop();
                    }
                    _ => {}
                }
            }
            previous = byte;
        }
        self.escaped = false;
        self.closing.is_empty() && self.quote.is_none()
    }
}

fn unquote_scalar(raw: &str) -> Option<String> {
    let stripped = strip_yaml_inline_comment(raw);
    let decoded = parse_property_yaml_scalar_str(stripped)?;
    let clean = decoded.trim();
    if clean.is_empty() {
        None
    } else {
        Some(clean.to_owned())
    }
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

fn extract_metadata(path: &str, markdown: &str) -> ExtractedMetadata {
    let mut meta = ExtractedMetadata::default();
    let body = if let Some(rest) = markdown
        .strip_prefix("---\n")
        .or_else(|| markdown.strip_prefix("---\r\n"))
    {
        let mut cursor = 0usize;
        let mut closed_at = None;
        let mut raw_rows: Vec<(String, String)> = Vec::new();
        let mut valid_header = true;
        let mut in_multiline_block = false;
        let mut flow: Option<FlowCollection> = None;
        for line in rest.split_inclusive('\n') {
            let trimmed = line.trim_end_matches(&['\r', '\n'][..]);
            if trimmed == "---" {
                closed_at = Some(cursor + line.len());
                break;
            }
            if trimmed.trim().is_empty() || trimmed.trim_start().starts_with('#') {
                cursor += line.len();
                continue;
            }
            if let Some(collection) = &mut flow {
                if collection.consume(trimmed) {
                    flow = None;
                }
                cursor += line.len();
                continue;
            }
            if in_multiline_block
                && (trimmed.starts_with(' ')
                    || trimmed.starts_with('\t')
                    || trimmed.starts_with('-'))
            {
                cursor += line.len();
                continue;
            }
            in_multiline_block = false;
            if trimmed.starts_with(' ') || trimmed.starts_with('\t') || trimmed.starts_with('-') {
                // Unexpected leading indentation / sequence without a preceding key: treat as opaque header.
                valid_header = false;
                break;
            }
            if let Some((raw_k, raw_v)) = trimmed.split_once(':') {
                let k = raw_k.trim().trim_matches('"').trim();
                if k.is_empty() {
                    valid_header = false;
                    break;
                }
                let value = strip_yaml_inline_comment(raw_v).trim();
                if value.starts_with(['[', '{']) {
                    let mut collection = FlowCollection::default();
                    if !collection.consume(raw_v) {
                        flow = Some(collection);
                    }
                } else if value.is_empty() || is_yaml_block_scalar_indicator(value) {
                    in_multiline_block = true;
                } else {
                    raw_rows.push((k.to_owned(), raw_v.to_owned()));
                }
            } else {
                valid_header = false;
                break;
            }
            cursor += line.len();
        }
        if valid_header && flow.is_none() && let Some(body_start) = closed_at {
            for (k, raw_v) in raw_rows {
                let canon = canonical_property_key(&k);
                if let Some(val) = unquote_scalar(&raw_v) {
                    if canon == "archived" && val.eq_ignore_ascii_case("true") {
                        meta.is_directly_archived = !WorkspacePath::parse_normalized(path)
                            .is_ok_and(|wp| wp.is_readme() && wp.parent_dir().is_empty());
                    }
                    if canon == "type" {
                        meta.document_kind = DocumentKind::from_type(&val);
                    }
                    meta.properties.insert(canon, val);
                }
            }
            &rest[body_start..]
        } else {
            markdown
        }
    } else {
        markdown
    };

    if !meta.is_non_content_doc() {
        extract_hashtags(body, &mut meta.tags);
    }

    if !meta.is_non_content_doc() {
        let mut in_fence = false;
        for line in body.lines() {
            let trimmed = line.trim_start();
            if trimmed.starts_with("```") || trimmed.starts_with("~~~") {
                in_fence = !in_fence;
                continue;
            }
            if in_fence {
                continue;
            }
            if let Some(rest) = trimmed
                .strip_prefix("- [")
                .or_else(|| trimmed.strip_prefix("* ["))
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
            }
        }
    }

    meta
}

fn has_archived_ancestor(tx: &Transaction<'_>, path: &WorkspacePath) -> Result<bool> {
    let parent_dir = path.parent_dir();
    if parent_dir.is_empty() {
        return Ok(false);
    }
    let Ok(mut current) = LogicalPath::parse(parent_dir) else {
        return Ok(false);
    };
    let self_key = path.comparison_key();
    let mut stmt = tx.prepare_cached(
        "SELECT 1 FROM search_note WHERE path_lower = ?1 AND is_directly_archived = 1 LIMIT 1",
    )?;
    while !current.is_root() {
        let sibling_exists = has_sibling_note_for_dir_in_tx(tx, current.inner())?;
        if let Ok(sibling) = current.storage_path_for_create() {
            let key = sibling.comparison_key();
            if key != self_key && stmt.query_row([&key], |_| Ok(())).optional()?.is_some() {
                return Ok(true);
            }
        }
        if !sibling_exists && let Ok(readme) = WorkspacePath::readme_for_dir(current.inner()) {
            let key = readme.comparison_key();
            if key != self_key && stmt.query_row([&key], |_| Ok(())).optional()?.is_some() {
                return Ok(true);
            }
        }
        let Some(parent) = current.parent() else {
            break;
        };
        current = parent;
    }
    Ok(false)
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
            upsert_cat.execute(params![room, path.as_str(), path_key])?;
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
    let prev_direct_archive: Option<bool> = tx
        .prepare_cached("SELECT is_directly_archived FROM search_note WHERE room = ?1")?
        .query_row([room], |row| row.get::<_, i64>(0).map(|v| v != 0))
        .optional()?;

    let markdown = if has_document {
        document.get_text("content").to_string()
    } else {
        String::new()
    };
    let meta = extract_metadata(wp.as_str(), &markdown);
    let inherited_archived = if meta.is_directly_archived {
        true
    } else {
        has_archived_ancestor(tx, &wp)?
    };
    let created_at_ms = crate::history::note_created_at_ms(document);
    let updated_at_ms = crate::history::note_updated_at_ms(document);

    tx.prepare_cached(
        "INSERT INTO search_note (
             room, path, path_lower, has_document, is_directly_archived, is_archived,
             document_kind, has_todo, has_open_todo, has_done_todo,
             created_at_ms, updated_at_ms
         ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)
         ON CONFLICT(room) DO UPDATE SET
             path = excluded.path,
             path_lower = excluded.path_lower,
             has_document = excluded.has_document,
             is_directly_archived = excluded.is_directly_archived,
             is_archived = excluded.is_archived,
             document_kind = excluded.document_kind,
             has_todo = excluded.has_todo,
             has_open_todo = excluded.has_open_todo,
             has_done_todo = excluded.has_done_todo,
             created_at_ms = excluded.created_at_ms,
             updated_at_ms = excluded.updated_at_ms",
    )?
    .execute(params![
        room,
        wp.as_str(),
        wp.comparison_key(),
        i64::from(has_document),
        i64::from(meta.is_directly_archived),
        i64::from(inherited_archived),
        meta.document_kind.as_str(),
        i64::from(meta.has_todo),
        i64::from(meta.has_open_todo),
        i64::from(meta.has_done_todo),
        created_at_ms,
        updated_at_ms,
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

    // If direct archive status flipped on a folder/companion note, propagate to descendants.
    if prev_direct_archive.unwrap_or(false) != meta.is_directly_archived
        && let Some(prefix) = companion_dir_prefix_key_in_tx(tx, &wp)?
    {
        let mut stmt = tx.prepare_cached(
            "SELECT sn.room, sn.path, sn.is_directly_archived
             FROM search_path_prefix sp
             JOIN search_note sn ON sn.room = sp.room
             WHERE sp.prefix_lower = ?1 AND sn.room != ?2",
        )?;
        let descendants: Vec<(String, String, bool)> = stmt
            .query_map(params![prefix, room], |row| {
                Ok((
                    row.get::<_, String>(0)?,
                    row.get::<_, String>(1)?,
                    row.get::<_, i64>(2)? != 0,
                ))
            })?
            .collect::<std::result::Result<_, _>>()?;
        drop(stmt);
        let mut upd =
            tx.prepare_cached("UPDATE search_note SET is_archived = ?1 WHERE room = ?2")?;
        for (desc_room, desc_path, desc_direct) in descendants {
            let next_archived = if desc_direct {
                true
            } else if let Ok(desc_wp) = WorkspacePath::parse(&desc_path) {
                has_archived_ancestor(tx, &desc_wp)?
            } else {
                false
            };
            upd.execute(params![i64::from(next_archived), desc_room])?;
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

fn constrain_property_key(
    key: String,
    missing: bool,
    sql_wheres: &mut Vec<String>,
    bind_values: &mut Vec<String>,
) {
    let parameter = bind_values.len() + 1;
    let predicate = if missing { "NOT EXISTS" } else { "EXISTS" };
    sql_wheres.push(format!(
        "{predicate} (SELECT 1 FROM search_property WHERE room = sn.room AND key_lower = ?{parameter})"
    ));
    bind_values.push(key);
}

/// Conservative SQLite candidate planner for structured `spiti-view` / CLI search JSON.
/// Returns `Ok(Some(rooms))` with a guaranteed superset of matching rooms (plus directly-archived
/// ancestors so `spiti-search-engine` computes exact `isArchived` / `displayTitle`), or `Ok(None)`
/// if the query cannot be safely narrowed (caller falls back to loading all notes).
pub fn query_candidate_rooms(
    db: &Connection,
    view_json: &JsonValue,
    _member_id: Option<&str>,
) -> Result<Option<Vec<String>>> {
    let view_as = view_json
        .get("viewAs")
        .and_then(JsonValue::as_str)
        .unwrap_or("notes");
    if !matches!(view_as, "notes" | "contacts" | "kanban") {
        return Ok(None);
    }

    let clauses = extract_top_level_and_clauses(view_json.get("where"));
    if clauses.is_empty() {
        return Ok(None);
    }

    let archived_raw = view_json
        .get("archived")
        .and_then(JsonValue::as_str)
        .unwrap_or("exclude");
    let queries_archived_prop = clauses.iter().any(|c| c.field == "property:archived");
    let effective_archived = if archived_raw == "exclude" && queries_archived_prop {
        "include"
    } else {
        archived_raw
    };

    let mut sql_joins: Vec<String> = Vec::new();
    let mut sql_wheres: Vec<String> = vec!["sn.has_document = 1".to_owned()];
    let mut bind_values: Vec<String> = Vec::new();
    let mut narrowed_by_index = false;

    match effective_archived {
        "exclude" => sql_wheres.push("sn.is_archived = 0".to_owned()),
        "only" => sql_wheres.push("sn.is_archived = 1".to_owned()),
        _ => {}
    }
    if view_as == "contacts" {
        sql_wheres.push(format!("sn.document_kind = ?{}", bind_values.len() + 1));
        bind_values.push(DocumentKind::Contact.as_str().to_owned());
        narrowed_by_index = true;
    }

    let mut join_idx = 0usize;
    for clause in &clauses {
        match clause.field.as_str() {
            "path"
                if matches!(
                    clause.op.as_str(),
                    "under" | "startsWith" | "in" | "inList" | "=" | "equals"
                ) =>
            {
                if clause
                    .values
                    .iter()
                    .any(|v| LogicalPath::parse(v).is_ok_and(|l| l.is_root()))
                {
                    continue;
                }
                let prefixes: Vec<String> = clause
                    .values
                    .iter()
                    .map(|v| normalize_path_prefix_query(v))
                    .filter(|v| !v.is_empty())
                    .collect();
                if prefixes.is_empty() {
                    continue;
                }
                join_idx += 1;
                let alias = format!("sp{join_idx}");
                let placeholders = make_placeholders(bind_values.len() + 1, prefixes.len());
                sql_joins.push(format!(
                    "JOIN search_path_prefix {alias} ON {alias}.room = sn.room AND {alias}.prefix_lower IN ({placeholders})"
                ));
                bind_values.extend(prefixes);
                narrowed_by_index = true;
            }
            "tags"
                if matches!(
                    clause.op.as_str(),
                    "in" | "inList" | "=" | "equals" | "contains"
                ) =>
            {
                let tags: Vec<String> = clause
                    .values
                    .iter()
                    .map(|v| v.trim().trim_start_matches('#').to_lowercase())
                    .filter(|v| !v.is_empty())
                    .collect();
                if tags.is_empty() {
                    continue;
                }
                join_idx += 1;
                let alias = format!("st{join_idx}");
                let placeholders = make_placeholders(bind_values.len() + 1, tags.len());
                sql_joins.push(format!(
                    "JOIN search_tag {alias} ON {alias}.room = sn.room AND {alias}.tag_lower IN ({placeholders})"
                ));
                bind_values.extend(tags);
                narrowed_by_index = true;
            }
            "type" if matches!(clause.op.as_str(), "=" | "equals" | "in" | "inList") => {
                if clause.values.len() == 1 {
                    let val = clause.values[0].trim().to_lowercase();
                    let token = val.strip_suffix('s').unwrap_or(&val);
                    if let Some(kind) = DocumentKind::from_token(token) {
                        sql_wheres.push(format!("sn.document_kind = ?{}", bind_values.len() + 1));
                        bind_values.push(kind.as_str().to_owned());
                        narrowed_by_index = true;
                        continue;
                    }
                    match val.as_str() {
                        "todo" | "todos" => {
                            sql_wheres.push("sn.has_todo = 1".to_owned());
                            narrowed_by_index = true;
                        }
                        other
                            if !other.is_empty()
                                && !matches!(other, "calendar" | "event" | "events") =>
                        {
                            constrain_property_key(
                                "type".to_owned(),
                                false,
                                &mut sql_wheres,
                                &mut bind_values,
                            );
                            narrowed_by_index = true;
                        }
                        _ => {}
                    }
                }
            }
            "status"
                if matches!(
                    clause.op.as_str(),
                    "!=" | "notEquals" | "not in" | "notInList"
                ) =>
            {
                // `FilterField.status` is strictly checklist/todo completion state (`open`/`done`).
                // Only exclude notes whose checklist todos are all done (never touch frontmatter `status:`).
                let vals: Vec<String> = clause
                    .values
                    .iter()
                    .map(|v| v.trim().to_lowercase())
                    .filter(|v| !v.is_empty())
                    .collect();
                if vals.len() == 1 && vals[0] == "done" {
                    sql_wheres.push("NOT (sn.has_todo = 1 AND sn.has_open_todo = 0)".to_owned());
                    narrowed_by_index = true;
                }
            }
            f if f.starts_with("property:") => {
                let key = canonical_property_key(&f["property:".len()..]);
                if key.is_empty() || is_plugin_computed_property_key_str(&key) {
                    continue;
                }
                let is_plugin_owned = crate::plugins::PluginRegistry::compiled()
                    .property_owner(&key)
                    .is_some();
                match clause.op.as_str() {
                    "exists" | "isEmpty" | "empty" => {
                        let missing = matches!(clause.op.as_str(), "isEmpty" | "empty");
                        // When a plugin is disabled for a group, its persisted `plugin:<id>`
                        // index rows are still present; skip SQLite narrowing for `empty` on
                        // plugin-owned keys so disabled-plugin notes are never falsely excluded.
                        if missing && is_plugin_owned {
                            continue;
                        }
                        constrain_property_key(key, missing, &mut sql_wheres, &mut bind_values);
                        narrowed_by_index = true;
                    }
                    "=" | "equals" | "in" | "inList" | "contains" | "startsWith" | "<" | "<="
                    | ">" | ">=" | "lessThan" | "lessThanOrEqual" | "greaterThan"
                    | "greaterThanOrEqual"
                        if clause.values.iter().any(|value| !value.trim().is_empty()) =>
                    {
                        // The evaluator owns typed value equality and current-member tokens.
                        constrain_property_key(key, false, &mut sql_wheres, &mut bind_values);
                        narrowed_by_index = true;
                    }
                    _ => {}
                }
            }
            _ => {}
        }
    }

    if !narrowed_by_index {
        return Ok(None);
    }

    let sql = format!(
        "SELECT DISTINCT sn.room FROM search_note sn {} WHERE {}",
        sql_joins.join(" "),
        sql_wheres.join(" AND ")
    );
    let mut stmt = db.prepare(&sql)?;
    let refs: Vec<&dyn rusqlite::ToSql> = bind_values
        .iter()
        .map(|s| s as &dyn rusqlite::ToSql)
        .collect();
    let mut rooms: BTreeSet<String> = stmt
        .query_map(refs.as_slice(), |row| row.get::<_, String>(0))?
        .collect::<std::result::Result<_, _>>()?;

    // Also include directly-archived ancestor notes if archived notes can appear,
    // so `spiti-search-engine` computes exact `archivedAncestorPath` and `" (Archived)"` titles.
    if effective_archived != "exclude" && !rooms.is_empty() {
        let mut anc_stmt = db.prepare_cached(
            "SELECT room FROM search_note WHERE is_directly_archived = 1 AND has_document = 1",
        )?;
        let anc_rooms: Vec<String> = anc_stmt
            .query_map([], |row| row.get::<_, String>(0))?
            .collect::<std::result::Result<_, _>>()?;
        rooms.extend(anc_rooms);
    }

    Ok(Some(rooms.into_iter().collect()))
}

fn make_placeholders(start: usize, count: usize) -> String {
    (start..start + count)
        .map(|i| format!("?{i}"))
        .collect::<Vec<_>>()
        .join(", ")
}

struct SimpleClause {
    field: String,
    op: String,
    values: Vec<String>,
}

fn extract_top_level_and_clauses(where_clause: Option<&JsonValue>) -> Vec<SimpleClause> {
    let mut out = Vec::new();
    if let Some(w) = where_clause {
        collect_shorthand_and(w, &mut out);
    }
    out
}

fn collect_shorthand_and(node: &JsonValue, out: &mut Vec<SimpleClause>) {
    if let Some(arr) = node.as_array() {
        if arr.len() >= 2
            && let (Some(field), Some(op)) = (arr[0].as_str(), arr[1].as_str())
        {
            let values = match arr.get(2) {
                Some(JsonValue::String(s)) => vec![s.clone()],
                Some(JsonValue::Array(items)) => items
                    .iter()
                    .filter_map(JsonValue::as_str)
                    .map(ToOwned::to_owned)
                    .collect(),
                _ => Vec::new(),
            };
            out.push(SimpleClause {
                field: normalize_field_name(field),
                op: op.to_owned(),
                values,
            });
        }
    } else if let Some(obj) = node.as_object()
        && let Some(all) = obj.get("all").and_then(JsonValue::as_array)
    {
        for item in all {
            collect_shorthand_and(item, out);
        }
    }
}

fn normalize_field_name(raw: &str) -> String {
    let lower = raw.trim().to_ascii_lowercase();
    match lower.as_str() {
        "type" | "status" | "mentions" | "path" | "tags" | "created_at" | "updated_at"
        | "created_by" | "updated_by" | "text" => lower,
        _ if lower.starts_with("property:") => lower,
        _ => format!("property:{lower}"),
    }
}

#[cfg(test)]
mod tests {
    use rusqlite::{Connection, params};
    use serde_json::json;
    use tempfile::tempdir;

    use super::{DocumentKind, SEARCH_INDEX_VERSION_KEY, extract_metadata};
    use crate::LocalNotes;

    #[test]
    fn sqlite_metadata_index_narrows_scoped_structured_query_and_propagates_archive() {
        let dir = tempdir().unwrap();
        let db_path = dir.path().join("state.sqlite");
        let notes = LocalNotes::open(db_path.to_string_lossy().into_owned()).unwrap();

        notes
            .save_note(
                "projects/app/bug-open.md".into(),
                "---\ntype: 'bug'\nstatus: in-progress\npriority: 1\n---\n# Open Bug\n#tag1\nhello world\n"
                    .into(),
            )
            .unwrap();
        notes
            .save_note(
                "projects/app/bug-done.md".into(),
                "---\ntype: bug\nstatus: done\n---\n# Done Bug\n#tag1\nhello world\n".into(),
            )
            .unwrap();
        notes
            .save_note(
                "projects/app/feature.md".into(),
                "---\ntype: feature\nstatus: in-progress\n---\n# Feature\n#tag1\nhello world\n"
                    .into(),
            )
            .unwrap();
        notes
            .save_note(
                "notes/other.md".into(),
                "---\ntype: bug\nstatus: in-progress\n---\n# Outside\n#tag1\nhello world\n".into(),
            )
            .unwrap();

        notes
            .save_note(
                "projects/app/unmarked.md".into(),
                "---\ntype: bug\nstatus: Straße\n---\n# Unmarked\n".into(),
            )
            .unwrap();

        notes
            .set_property_type("status".into(), Some("string".into()))
            .unwrap();
        let query = json!({
            "viewAs": "notes",
            "where": {
                "all": [
                    ["path", "under", "/projects"],
                    ["tags", "in", ["#tag1"]],
                    ["property:status", "!=", "done"],
                    ["type", "=", "bug"]
                ]
            }
        });

        let narrowed = notes
            .notes_for_search_view(Some(&query), None)
            .unwrap()
            .notes;
        let paths: Vec<&str> = narrowed.iter().map(|n| n.path.as_str()).collect();
        // Path and tag constraints narrow candidates. Swift applies exact custom type
        // and registered string comparisons after the SQL candidate pass.
        assert_eq!(
            paths.into_iter().collect::<std::collections::BTreeSet<_>>(),
            [
                "projects/app/bug-done.md",
                "projects/app/bug-open.md",
                "projects/app/feature.md",
            ]
            .into_iter()
            .collect()
        );

        let folded_status = json!({"where": ["property:status", "=", "STRASSE"]});
        let registered_string_candidates = notes
            .notes_for_search_view(Some(&folded_status), None)
            .unwrap()
            .notes;
        assert!(
            registered_string_candidates
                .iter()
                .any(|note| note.path == "projects/app/unmarked.md")
        );

        // Typed entity:member property queries narrow by key existence (never dropping member UUID matches)
        notes
            .save_note(
                "projects/app/review.md".into(),
                "---\nReviewer: \"[@Pablo](household-member:11111111-2222-3333-4444-555555555555)\"\n---\n# Review\n"
                    .into(),
            )
            .unwrap();
        let member_query = json!({
            "viewAs": "notes",
            "where": {
                "all": [
                    ["property:Reviewer", "=", "11111111-2222-3333-4444-555555555555"]
                ]
            }
        });
        let member_candidates = notes
            .notes_for_search_view(Some(&member_query), None)
            .unwrap()
            .notes;
        assert_eq!(
            member_candidates
                .iter()
                .map(|n| n.path.as_str())
                .collect::<Vec<_>>(),
            vec!["projects/app/review.md"]
        );

        // Archiving projects/app/README.md propagates is_archived to descendants!
        notes
            .save_note(
                "projects/app/README.md".into(),
                "---\narchived: true\n---\n# App\n".into(),
            )
            .unwrap();
        let after_archive = notes
            .notes_for_search_view(Some(&query), None)
            .unwrap()
            .notes;
        assert!(after_archive.is_empty());

        // Unarchiving restores visibility
        notes
            .save_note(
                "projects/app/README.md".into(),
                "---\narchived: false\n---\n# App\n".into(),
            )
            .unwrap();
        let after_unarchive = notes
            .notes_for_search_view(Some(&query), None)
            .unwrap()
            .notes;
        assert_eq!(after_unarchive.len(), 3);
        assert!(
            after_unarchive
                .iter()
                .any(|note| note.path == "projects/app/bug-open.md")
        );
    }

    #[test]
    fn search_projects_the_same_catalog_winner_with_and_without_pruning() -> anyhow::Result<()> {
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
        let retained = json!({"where": ["tags", "in", ["#retained"]]});
        for query in [None, Some(&retained)] {
            let snapshot = notes.notes_for_search_view(query, None)?;
            assert_eq!(snapshot.catalog_paths, ["Straße.md"]);
            assert_eq!(snapshot.notes.len(), 1);
            assert_eq!(snapshot.notes[0].path, "Straße.md");
            assert_eq!(snapshot.notes[0].markdown, "# Winner\n\n#retained");
            assert_eq!(snapshot.notes[0].created_at_ms, metadata.created_at_ms);
            assert_eq!(snapshot.notes[0].updated_at_ms, metadata.updated_at_ms);
        }
        let discarded = json!({"where": ["tags", "in", ["#discarded"]]});
        let snapshot = notes.notes_for_search_view(Some(&discarded), None)?;
        assert_eq!(snapshot.catalog_paths, ["Straße.md"]);
        assert!(snapshot.notes.is_empty());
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
        let meta = super::extract_metadata("projects/spiti/work/epic/README.md", md);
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
        let scalar_meta = super::extract_metadata("page.md", scalar_md);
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
        let bs = super::extract_metadata("projects/app/task.md", block_scalar_md);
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
        let ck = super::extract_metadata("projects/host.md", commented_key_md);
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
        let fm = super::extract_metadata("projects/flow.md", flow_md);
        assert_eq!(
            fm.properties.get("status").map(String::as_str),
            Some("in-progress")
        );

        // Quoted scalar with trailing inline comment
        let quoted_comment_md = "---\nstatus: \"in-progress\" # active\n---\n# Quoted\n";
        let qc = super::extract_metadata("projects/quoted.md", quoted_comment_md);
        assert_eq!(
            qc.properties.get("status").map(String::as_str),
            Some("in-progress")
        );

        // Invalid header with unindented non-KV line must be treated as opaque
        let invalid_md = "---\nthis is not valid yaml at all\nstatus: in-progress\n#bodytag\n---\n";
        let inv = super::extract_metadata("notes/invalid.md", invalid_md);
        assert!(inv.properties.is_empty());
        assert!(inv.tags.contains("bodytag"));
    }

    #[test]
    fn literal_md_logical_path_storage_path_and_unicode_prefix_queries() {
        assert_eq!(
            super::normalize_path_prefix_query("/projects/workout.md"),
            "/projects/workout.md"
        );
        assert_eq!(
            super::normalize_path_prefix_query("Cafe\u{0301}/Plan"),
            "/caf\u{00e9}/plan"
        );
        assert_eq!(super::normalize_path_prefix_query("/"), "");

        let dir = tempdir().unwrap();
        let db_path = dir.path().join("state.sqlite");
        let notes = LocalNotes::open(db_path.to_string_lossy().into_owned()).unwrap();

        notes
            .save_note("projects/workout.md.md".into(), "# Workout.md\n".into())
            .unwrap();
        notes
            .save_note(
                "projects/workout.md/plan.md".into(),
                "# Workout Plan\n".into(),
            )
            .unwrap();
        notes
            .save_note("projects/other.md".into(), "# Other\n".into())
            .unwrap();
        notes
            .save_note("Caf\u{00e9}/Menu.md".into(), "# Menu\n".into())
            .unwrap();

        // Literal `.md` logical path query matches both the note and its child.
        let workout_query = json!({
            "viewAs": "notes",
            "where": ["path", "under", "/projects/workout.md"]
        });
        let matched = notes
            .notes_for_search_view(Some(&workout_query), None)
            .unwrap()
            .notes;
        let mut matched_paths: Vec<&str> = matched.iter().map(|n| n.path.as_str()).collect();
        matched_paths.sort();
        assert_eq!(
            matched_paths,
            vec!["projects/workout.md.md", "projects/workout.md/plan.md"]
        );

        // Coexisting `projects/workout.md` (logical `/projects/workout`) must NOT falsely match `/projects/workout.md`.
        notes
            .save_note("projects/workout.md".into(), "# Workout\n".into())
            .unwrap();
        let workout_after = notes
            .notes_for_search_view(Some(&workout_query), None)
            .unwrap()
            .notes;
        let mut workout_after_paths: Vec<&str> =
            workout_after.iter().map(|n| n.path.as_str()).collect();
        workout_after_paths.sort();
        assert_eq!(
            workout_after_paths,
            vec!["projects/workout.md.md", "projects/workout.md/plan.md"]
        );

        // Coexisting `projects/foo.md` + `projects/foo/README.md`: README is leaf `/projects/foo/README`
        // and archiving it must NOT archive `projects/foo/child.md`.
        notes
            .save_note("projects/foo.md".into(), "# Foo\n".into())
            .unwrap();
        notes
            .save_note(
                "projects/foo/README.md".into(),
                "---\narchived: true\n---\n# Foo README\n".into(),
            )
            .unwrap();
        notes
            .save_note("projects/foo/child.md".into(), "# Foo Child\n".into())
            .unwrap();
        let readme_query = json!({
            "viewAs": "notes",
            "archived": "include",
            "where": ["path", "under", "/projects/foo/README"]
        });
        let readme_snapshot = notes
            .notes_for_search_view(Some(&readme_query), None)
            .unwrap();
        assert!(
            readme_snapshot
                .catalog_paths
                .iter()
                .any(|path| path == "projects/foo.md")
        );
        assert_eq!(
            readme_snapshot
                .notes
                .iter()
                .map(|n| n.path.as_str())
                .collect::<Vec<_>>(),
            vec!["projects/foo/README.md"]
        );
        let foo_query = json!({
            "viewAs": "notes",
            "where": ["path", "under", "/projects/foo"]
        });
        let mut foo_paths: Vec<String> = notes
            .notes_for_search_view(Some(&foo_query), None)
            .unwrap()
            .notes
            .into_iter()
            .map(|n| n.path)
            .collect();
        foo_paths.sort();
        assert_eq!(foo_paths, vec!["projects/foo.md", "projects/foo/child.md"]);

        // `path in ["/", "/projects/workout.md"]` must NOT drop "/" and narrow away other notes.
        let root_in_query = json!({
            "viewAs": "notes",
            "where": ["path", "in", ["/", "/projects/workout.md"]]
        });
        let root_in_paths: std::collections::HashSet<String> = notes
            .notes_for_search_view(Some(&root_in_query), None)
            .unwrap()
            .notes
            .into_iter()
            .map(|n| n.path)
            .collect();
        assert!(root_in_paths.contains("projects/other.md"));
        assert!(root_in_paths.contains("projects/workout.md.md"));

        // Unicode NFD + case-folded query matches NFC storage path.
        let unicode_query = json!({
            "viewAs": "notes",
            "where": ["path", "under", "/CAFE\u{0301}"]
        });
        let unicode_matched = notes
            .notes_for_search_view(Some(&unicode_query), None)
            .unwrap()
            .notes;
        assert_eq!(
            unicode_matched
                .iter()
                .map(|n| n.path.as_str())
                .collect::<Vec<_>>(),
            vec!["Caf\u{00e9}/Menu.md"]
        );

        // Archiving literal `.md` parent propagates to child, and unarchiving restores both.
        notes
            .save_note(
                "projects/workout.md.md".into(),
                "---\narchived: true\n---\n# Workout.md\n".into(),
            )
            .unwrap();
        assert!(
            notes
                .notes_for_search_view(Some(&workout_query), None)
                .unwrap()
                .notes
                .is_empty()
        );
        notes
            .save_note(
                "projects/workout.md.md".into(),
                "---\narchived: false\n---\n# Workout.md\n".into(),
            )
            .unwrap();
        let restored = notes
            .notes_for_search_view(Some(&workout_query), None)
            .unwrap()
            .notes;
        let mut restored_paths: Vec<&str> = restored.iter().map(|n| n.path.as_str()).collect();
        restored_paths.sort();
        assert_eq!(
            restored_paths,
            vec!["projects/workout.md.md", "projects/workout.md/plan.md"]
        );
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

    #[test]
    fn plugin_computed_property_filter_does_not_prune_sqlite_candidates() {
        let dir = tempdir().unwrap();
        let notes =
            crate::LocalNotes::open(dir.path().join("notes.db").to_string_lossy().into_owned())
                .unwrap();
        notes.set_plugin_enabled("mosaico".into(), true).unwrap();
        notes
            .save_note("projects/spiti/work/alpha.md".into(), "# Alpha\n".into())
            .unwrap();
        notes
            .invoke_plugin_note_action(
                "/projects/spiti/work/alpha".into(),
                "mosaico".into(),
                "set_agent".into(),
                r#"{"agent":"flint-138-agy"}"#.into(),
                "pablo".into(),
                "human".into(),
            )
            .unwrap();
        notes
            .save_note("projects/spiti/work/beta.md".into(), "# Beta\n".into())
            .unwrap();

        let query = json!({
            "where": {
                "all": [
                    ["property:mosaico:unanswered-questions", "=", "true"]
                ]
            }
        });
        let matched = notes
            .notes_for_search_view(Some(&query), None)
            .unwrap()
            .notes;
        let mut paths: Vec<&str> = matched.iter().map(|n| n.path.as_str()).collect();
        paths.sort();
        assert_eq!(
            paths,
            vec![
                "projects/spiti/work/alpha.md",
                "projects/spiti/work/beta.md"
            ]
        );

        let combined_query = json!({
            "where": {
                "all": [
                    ["property:mosaico-agent", "=", "flint-138-agy"],
                    ["property:mosaico:unanswered-questions", "=", "true"]
                ]
            }
        });
        let combined_matched = notes
            .notes_for_search_view(Some(&combined_query), None)
            .unwrap()
            .notes;
        assert_eq!(
            combined_matched
                .iter()
                .map(|n| n.path.as_str())
                .collect::<Vec<_>>(),
            vec!["projects/spiti/work/alpha.md"]
        );
    }

    #[test]
    fn plugin_owned_properties_index_add_clear_and_ignore_yaml_shadows() {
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

        let eq_query = json!({
            "where": { "all": [["property:mosaico", "=", "true"]] }
        });
        let empty_query = json!({
            "where": { "all": [["property:mosaico-agent", "empty"]] }
        });

        // Warm index: neither note has plugin-owned mosaico enabled yet (YAML shadow ignored).
        assert!(
            notes
                .notes_for_search_view(Some(&eq_query), None)
                .unwrap()
                .notes
                .is_empty()
        );
        let initial_empty = notes
            .notes_for_search_view(Some(&empty_query), None)
            .unwrap()
            .notes;
        assert_eq!(initial_empty.len(), 2);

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
        let after_add = notes
            .notes_for_search_view(Some(&eq_query), None)
            .unwrap()
            .notes;
        assert_eq!(after_add.len(), 1);
        assert_eq!(after_add[0].path, "projects/spiti/work/alpha.md");
        assert_eq!(after_add[0].markdown, raw_md);
        assert_eq!(
            after_add[0]
                .plugin_properties
                .get("mosaico")
                .map(String::as_str),
            Some("true")
        );
        assert_eq!(
            after_add[0]
                .plugin_properties
                .get("mosaico-agent")
                .map(String::as_str),
            Some("vale-700-agy")
        );

        let after_add_empty = notes
            .notes_for_search_view(Some(&empty_query), None)
            .unwrap()
            .notes;
        // `empty` on plugin-owned keys stays a conservative superset so disabled plugins never
        // falsely exclude notes; exact evaluation filters alpha out via `plugin_properties`.
        assert!(
            after_add_empty
                .iter()
                .any(|n| n.path == "projects/spiti/work/beta.md"
                    && !n.plugin_properties.contains_key("mosaico-agent"))
        );
        assert!(
            after_add_empty
                .iter()
                .any(|n| n.path == "projects/spiti/work/alpha.md"
                    && n.plugin_properties.get("mosaico-agent").map(String::as_str)
                        == Some("vale-700-agy"))
        );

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

        assert!(
            notes
                .notes_for_search_view(Some(&eq_query), None)
                .unwrap()
                .notes
                .is_empty()
        );
        let after_clear_empty = notes
            .notes_for_search_view(Some(&empty_query), None)
            .unwrap()
            .notes;
        assert_eq!(after_clear_empty.len(), 2);
    }

    #[test]
    fn template_kind_follows_multiline_flow_yaml_with_brackets_in_quoted_values() {
        let meta = extract_metadata(
            "template.md",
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
        assert_eq!(meta.document_kind, DocumentKind::Template);
        assert!(!meta.has_todo);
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
        for (kind, path) in [("template", "template.md"), ("note", "note.md")] {
            let query = json!({"where": {"all": [["type", "=", kind]]}});
            let result = notes.notes_for_search_view(Some(&query), None).unwrap();
            assert_eq!(result.notes.len(), 1);
            assert_eq!(result.notes[0].path, path);
        }
    }

    #[test]
    fn template_notes_are_indexed_as_non_content_and_match_type_template() {
        let dir = tempdir().unwrap();
        let notes =
            crate::LocalNotes::open(dir.path().join("notes.db").to_string_lossy().into_owned())
                .unwrap();
        notes
            .save_note(
                "templates/meeting.md".into(),
                "---\ntype: template\nvars:\n  - topic\n  - name: owner\n    label: Owner\n---\n# {{topic}}\n- [ ] Placeholder todo #placeholder\n".into(),
            )
            .unwrap();
        notes
            .save_note(
                "notes/real.md".into(),
                "# Real Note\n- [ ] Real todo #placeholder\n".into(),
            )
            .unwrap();

        let template_query = json!({ "where": { "all": [["type", "=", "template"]] } });
        let templates = notes
            .notes_for_search_view(Some(&template_query), None)
            .unwrap();
        assert_eq!(
            templates
                .notes
                .iter()
                .map(|n| n.path.as_str())
                .collect::<Vec<_>>(),
            vec!["templates/meeting.md"]
        );

        let note_query = json!({ "where": { "all": [["type", "=", "note"]] } });
        let plain_notes = notes
            .notes_for_search_view(Some(&note_query), None)
            .unwrap();
        assert_eq!(
            plain_notes
                .notes
                .iter()
                .map(|n| n.path.as_str())
                .collect::<Vec<_>>(),
            vec!["notes/real.md"]
        );

        let todo_query = json!({ "where": { "all": [["type", "=", "todo"]] } });
        let todos = notes
            .notes_for_search_view(Some(&todo_query), None)
            .unwrap();
        assert_eq!(
            todos
                .notes
                .iter()
                .map(|n| n.path.as_str())
                .collect::<Vec<_>>(),
            vec!["notes/real.md"]
        );

        let tag_query = json!({ "where": { "all": [["tags", "in", ["#placeholder"]]] } });
        let tagged = notes.notes_for_search_view(Some(&tag_query), None).unwrap();
        assert_eq!(
            tagged
                .notes
                .iter()
                .map(|n| n.path.as_str())
                .collect::<Vec<_>>(),
            vec!["notes/real.md"]
        );
    }
}
