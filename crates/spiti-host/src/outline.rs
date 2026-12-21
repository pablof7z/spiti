use std::collections::{BTreeMap, HashMap};

use anyhow::{Result, bail, ensure};
use notes_peer::logical_path::PathResolver;
use notes_peer::workspace_path::{WorkspacePath, slugify_label};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use crate::force::ForceOption;
use notes_peer::frontmatter::{Frontmatter, render_frontmatter};

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct ReplaceSpec {
    pub old: String,
    pub new: String,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(untagged)]
pub enum ContentInput {
    Markdown(String),
    Blocks(Vec<ContentBlockInput>),
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(untagged)]
pub enum ContentBlockInput {
    Markdown(String),
    List(ListBlockInput),
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct ListBlockInput {
    #[serde(default)]
    pub checkboxes: Option<String>,
    #[serde(default)]
    pub bullets: Option<String>,
    #[serde(default)]
    pub items: Vec<ItemInput>,
}

impl ListBlockInput {
    pub fn kind_and_title(&self) -> Result<(ListKind, &str)> {
        match (&self.checkboxes, &self.bullets) {
            (Some(title), None) => Ok((ListKind::Checkboxes, title.as_str())),
            (None, Some(title)) => Ok((ListKind::Bullets, title.as_str())),
            _ => bail!("list block must specify exactly one of \"checkboxes\" or \"bullets\""),
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ListKind {
    Checkboxes,
    Bullets,
}

#[derive(Clone, Debug, Default, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct ItemSpec {
    pub title: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub checked: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub content: Option<ContentInput>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub properties: BTreeMap<String, Value>,
}

impl ItemSpec {
    fn requires_child_file(&self) -> bool {
        self.content.is_some() || self.properties.values().any(|v| !v.is_null())
    }
}

#[derive(Clone, Debug, Deserialize, Serialize)]
#[serde(untagged)]
pub enum ItemInput {
    Plain(String),
    Detailed(ItemSpec),
}

#[derive(Clone, Debug, Default, Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
pub struct NodePatch {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub checked: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub content: Option<ContentInput>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub add: Option<Vec<ItemInput>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub replace: Option<ReplaceSpec>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub delete: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub move_to: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub add_to: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub force: Vec<ForceOption>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub properties: BTreeMap<String, Value>,
}

impl NodePatch {
    /// True if this patch carries properties or content that require an Option A child file.
    pub fn requires_child_file(&self) -> bool {
        self.content.is_some()
            || self.add.is_some()
            || self.replace.is_some()
            || self.properties.values().any(|v| !v.is_null())
    }
}

/// Preserves JSON key order for `{ "<tree-path>": <NodePatch> }` maps without extra crates.
#[derive(Clone, Debug, Default)]
pub struct OrderedPatches(pub Vec<(String, NodePatch)>);

impl<'de> Deserialize<'de> for OrderedPatches {
    fn deserialize<D>(deserializer: D) -> std::result::Result<Self, D::Error>
    where
        D: serde::Deserializer<'de>,
    {
        struct Visitor;
        impl<'de> serde::de::Visitor<'de> for Visitor {
            type Value = OrderedPatches;
            fn expecting(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                f.write_str("a JSON object mapping tree paths to patch objects")
            }
            fn visit_map<A>(self, mut map: A) -> std::result::Result<Self::Value, A::Error>
            where
                A: serde::de::MapAccess<'de>,
            {
                let mut entries = Vec::new();
                while let Some((key, value)) = map.next_entry::<String, NodePatch>()? {
                    entries.push((key, value));
                }
                Ok(OrderedPatches(entries))
            }
        }
        deserializer.deserialize_map(Visitor)
    }
}

impl Serialize for OrderedPatches {
    fn serialize<S>(&self, serializer: S) -> std::result::Result<S::Ok, S::Error>
    where
        S: serde::Serializer,
    {
        use serde::ser::SerializeMap;
        let mut map = serializer.serialize_map(Some(self.0.len()))?;
        for (k, v) in &self.0 {
            map.serialize_entry(k, v)?;
        }
        map.end()
    }
}

/// Parsed representation of a single list item in a Markdown note.
#[derive(Clone, Debug)]
pub struct ParsedItem {
    pub id: String,
    pub base_slug: String,
    pub duplicate_count: usize,
    pub title: String,
    pub checked: Option<bool>,
    pub marker: char,
    pub indent: usize,
    pub linked_target: Option<String>,
    pub resolved_path: Option<WorkspacePath>,
    /// Line indices in the full note (0-based, inclusive start, exclusive end) covering this item + indented branch.
    pub line_index: usize,
    pub branch_end: usize,
    pub children: Vec<ParsedItem>,
}

/// Parsed list section (either under a `## Heading` or untitled `"root"`).
#[derive(Clone, Debug)]
pub struct ParsedSection {
    pub id: String,
    pub base_slug: String,
    pub duplicate_count: usize,
    pub title: Option<String>,
    pub kind: ListKind,
    pub heading_line: Option<usize>,
    pub start_line: usize,
    pub end_line: usize,
    pub items: Vec<ParsedItem>,
}

#[derive(Clone, Debug)]
pub enum ParsedBlock {
    Prose(String),
    Section(usize), // index into DocumentOutline::sections
}

#[derive(Clone, Debug)]
pub struct DocumentOutline {
    pub path: WorkspacePath,
    pub title: Option<String>,
    pub properties: BTreeMap<String, Value>,
    pub lines: Vec<String>,
    pub body_start_line: usize,
    pub sections: Vec<ParsedSection>,
    pub blocks: Vec<ParsedBlock>,
}

/// Computes a POSIX relative path from `from_file` (e.g. `projects/spiti/work/README.md`) to
/// `to_file` (e.g. `projects/spiti/ideas/templates.md` -> `../ideas/templates.md`).
pub fn relative_posix_path(from_file: &str, to_file: &str) -> String {
    let from_dir: Vec<&str> = from_file
        .rsplit_once('/')
        .map(|(dir, _)| dir.split('/').filter(|s| !s.is_empty()).collect())
        .unwrap_or_default();
    let to_parts: Vec<&str> = to_file.split('/').filter(|s| !s.is_empty()).collect();
    if to_parts.is_empty() {
        return to_file.to_owned();
    }
    let to_dir = &to_parts[..to_parts.len() - 1];
    let common = from_dir
        .iter()
        .zip(to_dir.iter())
        .take_while(|(a, b)| a.eq_ignore_ascii_case(b))
        .count();
    let mut rel = Vec::with_capacity((from_dir.len() - common) + (to_parts.len() - common));
    for _ in common..from_dir.len() {
        rel.push("..");
    }
    rel.extend_from_slice(&to_parts[common..]);
    rel.join("/")
}

/// Computes the relative link string from `parent` to `child` (e.g. `buy-olive-oil/identify-distributors.md`
/// or `../ideas/templates.md`).
pub fn relative_link_path(parent: &WorkspacePath, child: &WorkspacePath) -> String {
    relative_posix_path(parent.as_str(), child.as_str())
}

/// Resolves a link target (`groceries/buy-cheese.md`, `/projects/workout.md`, `../other.md`, etc.)
/// relative to `source`, delegating to `PathResolver::resolve_workspace_link` when a catalog resolver
/// is provided.
pub fn resolve_link_target_with_resolver(
    source: &WorkspacePath,
    raw_target: &str,
    resolver: Option<&PathResolver>,
) -> Option<WorkspacePath> {
    if let Some(resolver) = resolver {
        resolver.resolve_note_link(raw_target, source)
    } else {
        let fallback = PathResolver::new(std::iter::once(source));
        fallback.resolve_note_link(raw_target, source)
    }
}

pub fn resolve_link_target(source: &WorkspacePath, raw_target: &str) -> Option<WorkspacePath> {
    resolve_link_target_with_resolver(source, raw_target, None)
}

/// Extracts link target and optional display label from a checklist/bullet body.
/// Supports:
/// - Title-less relative file link: `[groceries/buy-cheese.md]`
/// - Standard Markdown link: `[Title](groceries/buy-cheese.md)`
/// - Wikilink: `[[groceries/buy-cheese.md]]` or `[[groceries/buy-cheese.md|Title]]`
pub fn parse_item_link(text: &str) -> (Option<String>, Option<String>) {
    let trimmed = text.trim();
    // Wikilink: [[target]] or [[target|label]]
    if let Some(inner) = trimmed
        .strip_prefix("[[")
        .and_then(|s| s.strip_suffix("]]"))
    {
        if let Some((target, label)) = inner.split_once('|') {
            return (
                Some(target.trim().to_owned()),
                Some(label.trim().to_owned()),
            );
        }
        return (Some(inner.trim().to_owned()), None);
    }
    // Standard Markdown link: [label](target)
    if trimmed.starts_with('[')
        && trimmed.ends_with(')')
        && let Some(mid) = trimmed.find("](")
    {
        let label = trimmed[1..mid].trim();
        let target = trimmed[mid + 2..trimmed.len() - 1].trim();
        if !target.is_empty() && !target.contains("://") {
            return (
                Some(target.to_owned()),
                if label.is_empty() {
                    None
                } else {
                    Some(label.to_owned())
                },
            );
        }
    }
    // Title-less bracket link: [relPath.md]
    if let Some(inner) = trimmed.strip_prefix('[').and_then(|s| s.strip_suffix(']')) {
        let inner = inner.trim();
        if !inner.is_empty() && !inner.contains(']') && inner.to_ascii_lowercase().ends_with(".md")
        {
            return (Some(inner.to_owned()), None);
        }
    }
    (None, None)
}

/// Formats a list item line (always title-less relative link when file-backed).
pub fn format_list_item_line(
    kind: ListKind,
    checked: Option<bool>,
    title: &str,
    linked_rel_path: Option<&str>,
) -> String {
    let prefix = match kind {
        ListKind::Checkboxes => {
            if checked.unwrap_or(false) {
                "- [x] "
            } else {
                "- [ ] "
            }
        }
        ListKind::Bullets => "- ",
    };
    match linked_rel_path {
        Some(rel) => format!("{prefix}[{rel}]"),
        None => format!("{prefix}{title}"),
    }
}

/// Extracts the H1 title (`# Title`) from a Markdown document body (ignoring frontmatter).
pub fn extract_h1_title(markdown: &str) -> Option<String> {
    let body = Frontmatter::parse(markdown)
        .ok()
        .map(|fm| fm.body().to_owned())
        .unwrap_or_else(|| markdown.to_owned());
    for line in body.lines() {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        if let Some(rest) = trimmed.strip_prefix("# ") {
            let t = rest.trim();
            if !t.is_empty() {
                return Some(t.to_owned());
            }
        }
        break;
    }
    None
}

/// Maps a storage `WorkspacePath` to its canonical `/`-prefixed logical tree path using `resolver`.
pub fn canonical_tree_path_with_resolver(path: &WorkspacePath, resolver: &PathResolver) -> String {
    resolver.logical_for_storage(path).as_str().to_owned()
}

/// Fallback logical tree path when no catalog resolver is available (e.g. single-document outline).
pub fn canonical_tree_path(path: &WorkspacePath) -> String {
    let resolver = PathResolver::new(std::iter::once(path));
    resolver.logical_for_storage(path).as_str().to_owned()
}

fn stem_from_target(target: &str) -> String {
    let trimmed = target.trim().trim_matches('/');
    let (dir, leaf) = trimmed.rsplit_once('/').unwrap_or(("", trimmed));
    let stem = if leaf.eq_ignore_ascii_case("README.md") || leaf.eq_ignore_ascii_case("README") {
        dir.rsplit('/')
            .next()
            .filter(|s| !s.is_empty())
            .unwrap_or("home")
    } else {
        leaf.strip_suffix(".md")
            .or_else(|| leaf.strip_suffix(".MD"))
            .unwrap_or(leaf)
    };
    slugify_label(stem)
}

fn parse_list_line(line: &str) -> Option<(usize, char, Option<bool>, &str)> {
    let indent = line
        .bytes()
        .take_while(|&b| b == b' ' || b == b'\t')
        .count();
    let rest = &line[indent..];
    let bytes = rest.as_bytes();
    if bytes.len() < 2 {
        return None;
    }
    let marker = bytes[0] as char;
    if !matches!(marker, '-' | '*' | '+') || bytes[1] != b' ' {
        return None;
    }
    let after_marker = &rest[2..];
    if let Some(cb) = after_marker
        .strip_prefix("[ ] ")
        .or_else(|| after_marker.strip_prefix("[ ]").filter(|s| s.is_empty()))
    {
        return Some((indent, marker, Some(false), cb));
    }
    if let Some(cb) = after_marker
        .strip_prefix("[x] ")
        .or_else(|| after_marker.strip_prefix("[X] "))
        .or_else(|| after_marker.strip_prefix("[x]").filter(|s| s.is_empty()))
        .or_else(|| after_marker.strip_prefix("[X]").filter(|s| s.is_empty()))
    {
        return Some((indent, marker, Some(true), cb));
    }
    Some((indent, marker, None, after_marker))
}

fn parse_heading_line(line: &str) -> Option<(usize, &str)> {
    let trimmed = line.trim();
    let hashes = trimmed.bytes().take_while(|&b| b == b'#').count();
    if !(1..=6).contains(&hashes) {
        return None;
    }
    let rest = trimmed[hashes..].strip_prefix(' ')?;
    let title = rest.trim();
    if title.is_empty() {
        None
    } else {
        Some((hashes, title))
    }
}

impl DocumentOutline {
    pub fn parse(path: &WorkspacePath, markdown: &str) -> Result<Self> {
        Self::parse_with_resolver(path, markdown, None)
    }

    pub fn parse_with_resolver(
        path: &WorkspacePath,
        markdown: &str,
        resolver: Option<&PathResolver>,
    ) -> Result<Self> {
        let fm = Frontmatter::parse(markdown)?;
        let properties = fm.properties_map()?;
        let lines: Vec<String> = markdown.lines().map(str::to_owned).collect();

        // Compute line index where body begins (after frontmatter closing fence).
        let body_start_line = if fm.has_frontmatter() {
            let mut idx = 1;
            while idx < lines.len() {
                let t = lines[idx].trim();
                if t == "---" || t == "..." {
                    idx += 1;
                    break;
                }
                idx += 1;
            }
            idx
        } else {
            0
        };

        let mut title: Option<String> = None;
        let mut sections: Vec<ParsedSection> = Vec::new();
        let mut blocks: Vec<ParsedBlock> = Vec::new();
        let mut current_heading: Option<(usize, String)> = None;
        let mut prose_buf: Vec<String> = Vec::new();

        let flush_prose = |buf: &mut Vec<String>, blocks: &mut Vec<ParsedBlock>| {
            let joined = buf.join("\n");
            let trimmed = joined.trim();
            if !trimmed.is_empty() {
                blocks.push(ParsedBlock::Prose(trimmed.to_owned()));
            }
            buf.clear();
        };

        let mut i = body_start_line;
        while i < lines.len() {
            let line = &lines[i];
            if let Some((level, h_title)) = parse_heading_line(line) {
                if level == 1
                    && title.is_none()
                    && sections.is_empty()
                    && prose_buf.iter().all(|l| l.trim().is_empty())
                {
                    prose_buf.clear();
                    title = Some(h_title.to_owned());
                    i += 1;
                    continue;
                }
                flush_prose(&mut prose_buf, &mut blocks);
                // Look ahead to see if a list follows this heading (skipping blank lines).
                let mut look = i + 1;
                while look < lines.len() && lines[look].trim().is_empty() {
                    look += 1;
                }
                if look < lines.len() && parse_list_line(&lines[look]).is_some() {
                    current_heading = Some((i, h_title.to_owned()));
                    i = look;
                    continue;
                } else {
                    current_heading = None;
                    prose_buf.push(line.clone());
                    i += 1;
                    continue;
                }
            }

            if let Some((base_indent, _, first_checked, _)) = parse_list_line(line) {
                flush_prose(&mut prose_buf, &mut blocks);
                let kind = if first_checked.is_some() {
                    ListKind::Checkboxes
                } else {
                    ListKind::Bullets
                };
                let start_line = i;
                let (heading_line, heading_title) = match current_heading.take() {
                    Some((hl, ht)) => (Some(hl), Some(ht)),
                    None => (None, None),
                };

                // Collect all lines belonging to this list (including indented children & continuation prose).
                let mut end_line = i;
                while end_line < lines.len() {
                    let cur = &lines[end_line];
                    if cur.trim().is_empty() {
                        // Look ahead: if next non-empty line is still a list item at >= base_indent or indented continuation, keep going.
                        let mut next = end_line + 1;
                        while next < lines.len() && lines[next].trim().is_empty() {
                            next += 1;
                        }
                        if next < lines.len() {
                            let next_indent = lines[next]
                                .bytes()
                                .take_while(|&b| b == b' ' || b == b'\t')
                                .count();
                            if parse_list_line(&lines[next]).is_some()
                                && next_indent >= base_indent
                                && (parse_list_line(&lines[next]).unwrap().2.is_some()
                                    == (kind == ListKind::Checkboxes)
                                    || next_indent > base_indent)
                            {
                                end_line = next;
                                continue;
                            }
                        }
                        break;
                    }
                    if let Some((ind, _, chk, _)) = parse_list_line(cur) {
                        if ind == base_indent && (chk.is_some() != (kind == ListKind::Checkboxes)) {
                            break;
                        }
                        if ind < base_indent {
                            break;
                        }
                        end_line += 1;
                    } else {
                        let cur_indent =
                            cur.bytes().take_while(|&b| b == b' ' || b == b'\t').count();
                        if cur_indent > base_indent {
                            // Continuation prose inside the previous item's branch.
                            end_line += 1;
                        } else {
                            break;
                        }
                    }
                }

                let items =
                    parse_item_tree(path, &lines, start_line, end_line, base_indent, resolver);
                let base_slug = heading_title
                    .as_deref()
                    .map(slugify_label)
                    .unwrap_or_else(|| "root".to_owned());
                let sec_idx = sections.len();
                sections.push(ParsedSection {
                    id: base_slug.clone(),
                    base_slug,
                    duplicate_count: 1,
                    title: heading_title,
                    kind,
                    heading_line,
                    start_line,
                    end_line,
                    items,
                });
                blocks.push(ParsedBlock::Section(sec_idx));
                i = end_line;
                continue;
            }

            prose_buf.push(line.clone());
            i += 1;
        }
        flush_prose(&mut prose_buf, &mut blocks);

        // Assign deterministic duplicate suffixes (`-2`, `-3`) and record duplicate counts for sections.
        assign_section_slugs(&mut sections);

        Ok(Self {
            path: path.clone(),
            title,
            properties,
            lines,
            body_start_line,
            sections,
            blocks,
        })
    }

    pub(crate) fn render_captured_note<F>(
        path: &WorkspacePath,
        markdown: &str,
        depth: u32,
        resolver: &PathResolver,
        properties: &ReadProperties,
        is_active: &impl Fn(&WorkspacePath) -> bool,
        read_child: &F,
    ) -> Result<Value>
    where
        F: Fn(&WorkspacePath) -> Result<Option<CapturedReadNote>>,
    {
        Self::parse_with_resolver(path, markdown, Some(resolver))?
            .to_read_json(depth, resolver, properties, is_active, read_child)
    }

    /// Renders this outline into the hashless JSON object returned by `spiti read --json`.
    fn to_read_json<F>(
        &self,
        depth: u32,
        resolver: &PathResolver,
        properties: &ReadProperties,
        is_active: &impl Fn(&WorkspacePath) -> bool,
        read_child: &F,
    ) -> Result<Value>
    where
        F: Fn(&WorkspacePath) -> Result<Option<CapturedReadNote>>,
    {
        let mut obj = Map::new();
        obj.insert("ok".into(), Value::Bool(true));
        obj.insert(
            "path".into(),
            Value::String(canonical_tree_path_with_resolver(&self.path, resolver)),
        );
        if let Some(title) = &self.title {
            obj.insert("title".into(), Value::String(title.clone()));
        }
        for (key, value) in self.read_properties(properties) {
            if !is_read_field(&key) {
                obj.insert(key, value);
            }
        }
        let mut content = Vec::new();
        for block in &self.blocks {
            match block {
                ParsedBlock::Prose(text) => content.push(Value::String(text.clone())),
                ParsedBlock::Section(idx) => {
                    let sec = &self.sections[*idx];
                    let mut sec_obj = Map::new();
                    let label = sec.title.clone().unwrap_or_else(|| "root".to_owned());
                    match sec.kind {
                        ListKind::Checkboxes => {
                            sec_obj.insert("checkboxes".into(), Value::String(label));
                        }
                        ListKind::Bullets => {
                            sec_obj.insert("bullets".into(), Value::String(label));
                        }
                    }
                    sec_obj.insert("id".into(), Value::String(sec.id.clone()));
                    let mut items_json = Vec::new();
                    for item in &sec.items {
                        if let Some(item) =
                            item_to_read_json(item, depth, resolver, is_active, read_child)?
                        {
                            items_json.push(item);
                        }
                    }
                    sec_obj.insert("items".into(), Value::Array(items_json));
                    content.push(Value::Object(sec_obj));
                }
            }
        }
        obj.insert("content".into(), Value::Array(content));
        Ok(Value::Object(obj))
    }
}

fn is_read_field(key: &str) -> bool {
    matches!(
        key,
        "ok" | "path"
            | "title"
            | "content"
            | "note_id"
            | "exists"
            | "text"
            | "created_at_ms"
            | "updated_at_ms"
    )
}

type ReadProperties =
    std::collections::HashMap<String, notes_peer::property_schema::PropertyObservation>;

pub struct CapturedReadNote {
    pub markdown: String,
    pub properties: ReadProperties,
}

impl DocumentOutline {
    fn read_properties(&self, observations: &ReadProperties) -> BTreeMap<String, Value> {
        use notes_peer::property_schema::{PropertyProvider, normalize_property_key_str};
        let mut fields = BTreeMap::new();
        // Map canonical keys back to their authored spelling. The owner supplied each value.
        for key in self.properties.keys() {
            let canonical = normalize_property_key_str(key);
            if let Some(property) = observations.get(&canonical)
                && property.provider == PropertyProvider::Authored
            {
                fields.insert(key.clone(), property.json_scalar());
            }
        }
        for (key, observation) in observations {
            if matches!(
                observation.provider,
                PropertyProvider::Plugin | PropertyProvider::Presence
            ) {
                fields.insert(key.clone(), observation.json_scalar());
            }
        }
        fields
    }
}

fn item_to_read_json<F>(
    item: &ParsedItem,
    depth: u32,
    resolver: &PathResolver,
    is_active: &impl Fn(&WorkspacePath) -> bool,
    read_child: &F,
) -> Result<Option<Value>>
where
    F: Fn(&WorkspacePath) -> Result<Option<CapturedReadNote>>,
{
    if item
        .resolved_path
        .as_ref()
        .is_some_and(|path| !is_active(path))
    {
        return Ok(None);
    }
    let mut obj = Map::new();
    obj.insert("id".into(), Value::String(item.id.clone()));
    let mut display_title = item.title.clone();
    let mut child_props: BTreeMap<String, Value> = BTreeMap::new();
    let mut child_content: Option<Value> = None;

    if let Some(child_path) = &item.resolved_path {
        let loaded_child = match read_child(child_path) {
            Ok(Some(md)) => Some((child_path.clone(), md)),
            Ok(None) if !child_path.is_readme() => {
                WorkspacePath::readme_for_dir(&child_path.companion_dir())
                    .ok()
                    .and_then(|readme_path| {
                        read_child(&readme_path)
                            .ok()
                            .flatten()
                            .map(|md| (readme_path, md))
                    })
            }
            _ => None,
        };
        if let Some((actual_child_path, child_md)) = loaded_child
            && let Ok(child_outline) = DocumentOutline::parse_with_resolver(
                &actual_child_path,
                &child_md.markdown,
                Some(resolver),
            )
        {
            if let Some(h1) = &child_outline.title {
                display_title = h1.clone();
            }
            child_props = child_outline.read_properties(&child_md.properties);
            if depth > 0 {
                let nested = child_outline.to_read_json(
                    depth - 1,
                    resolver,
                    &child_md.properties,
                    is_active,
                    read_child,
                )?;
                if let Some(c) = nested.get("content") {
                    child_content = Some(c.clone());
                }
            }
        }
    }

    obj.insert("title".into(), Value::String(display_title));
    if let Some(checked) = item.checked {
        obj.insert("checked".into(), Value::Bool(checked));
    }
    for (k, v) in child_props {
        if !is_read_field(&k)
            && !matches!(
                k.as_str(),
                "id" | "title" | "checked" | "content" | "children"
            )
        {
            obj.insert(k, v);
        }
    }
    if let Some(c) = child_content {
        obj.insert("content".into(), c);
    }
    if !item.children.is_empty() {
        let mut kids = Vec::new();
        for kid in &item.children {
            if let Some(kid) = item_to_read_json(kid, depth, resolver, is_active, read_child)? {
                kids.push(kid);
            }
        }
        obj.insert("children".into(), Value::Array(kids));
    }
    Ok(Some(Value::Object(obj)))
}

fn parse_item_tree(
    source: &WorkspacePath,
    lines: &[String],
    start: usize,
    end: usize,
    base_indent: usize,
    resolver: Option<&PathResolver>,
) -> Vec<ParsedItem> {
    let mut raw_items: Vec<ParsedItem> = Vec::new();
    let mut i = start;
    while i < end {
        if let Some((indent, marker, checked, text)) = parse_list_line(&lines[i])
            && indent == base_indent
        {
            // Find end of this item's branch (any subsequent lines with indent > base_indent).
            let mut branch_end = i + 1;
            while branch_end < end {
                let line = &lines[branch_end];
                if line.trim().is_empty() {
                    // Check if the next non-empty line is still indented deeper than base_indent.
                    let mut next = branch_end + 1;
                    while next < end && lines[next].trim().is_empty() {
                        next += 1;
                    }
                    if next < end {
                        let next_ind = lines[next]
                            .bytes()
                            .take_while(|&b| b == b' ' || b == b'\t')
                            .count();
                        if next_ind > base_indent {
                            branch_end = next;
                            continue;
                        }
                    }
                    break;
                }
                let ind = line
                    .bytes()
                    .take_while(|&b| b == b' ' || b == b'\t')
                    .count();
                if ind > base_indent {
                    branch_end += 1;
                } else {
                    break;
                }
            }

            let (linked_target, label) = parse_item_link(text);
            let resolved_path = linked_target
                .as_deref()
                .and_then(|t| resolve_link_target_with_resolver(source, t, resolver));
            let title = label.unwrap_or_else(|| {
                if let Some(target) = &linked_target {
                    let trimmed = target.trim().trim_matches('/');
                    let (dir, leaf) = trimmed.rsplit_once('/').unwrap_or(("", trimmed));
                    let stem = if leaf.eq_ignore_ascii_case("README.md")
                        || leaf.eq_ignore_ascii_case("README")
                    {
                        dir.rsplit('/')
                            .next()
                            .filter(|s| !s.is_empty())
                            .unwrap_or("/")
                    } else {
                        leaf.strip_suffix(".md")
                            .or_else(|| leaf.strip_suffix(".MD"))
                            .unwrap_or(leaf)
                    };
                    stem.replace('-', " ")
                } else {
                    text.trim().to_owned()
                }
            });
            let base_slug = linked_target
                .as_deref()
                .map(stem_from_target)
                .unwrap_or_else(|| slugify_label(&title));

            // Parse nested child items if any exist within (i+1)..branch_end.
            let children = if i + 1 < branch_end {
                let first_child_indent = (i + 1..branch_end)
                    .find_map(|idx| parse_list_line(&lines[idx]).map(|(ind, _, _, _)| ind));
                if let Some(child_ind) = first_child_indent {
                    parse_item_tree(source, lines, i + 1, branch_end, child_ind, resolver)
                } else {
                    Vec::new()
                }
            } else {
                Vec::new()
            };

            raw_items.push(ParsedItem {
                id: base_slug.clone(),
                base_slug,
                duplicate_count: 1,
                title,
                checked,
                marker,
                indent,
                linked_target,
                resolved_path,
                line_index: i,
                branch_end,
                children,
            });
            i = branch_end;
        } else {
            i += 1;
        }
    }
    assign_item_slugs(&mut raw_items);
    raw_items
}

fn assign_section_slugs(sections: &mut [ParsedSection]) {
    let mut totals: HashMap<String, usize> = HashMap::new();
    for s in sections.iter() {
        *totals.entry(s.base_slug.clone()).or_insert(0) += 1;
    }
    let mut seen: HashMap<String, usize> = HashMap::new();
    for s in sections.iter_mut() {
        s.duplicate_count = *totals.get(&s.base_slug).unwrap_or(&1);
        let n = seen.entry(s.base_slug.clone()).or_insert(0);
        *n += 1;
        if *n > 1 {
            s.id = format!("{}-{n}", s.base_slug);
        }
    }
}

fn assign_item_slugs(items: &mut [ParsedItem]) {
    let mut totals: HashMap<String, usize> = HashMap::new();
    for item in items.iter() {
        *totals.entry(item.base_slug.clone()).or_insert(0) += 1;
    }
    let mut seen: HashMap<String, usize> = HashMap::new();
    for item in items.iter_mut() {
        item.duplicate_count = *totals.get(&item.base_slug).unwrap_or(&1);
        let n = seen.entry(item.base_slug.clone()).or_insert(0);
        *n += 1;
        if *n > 1 {
            item.id = format!("{}-{n}", item.base_slug);
        }
    }
}

/// Rejects YAML frontmatter fences inside `content` fields so properties are always passed
/// through structured CLI flags (`--prop` / `--prop-json`) or top-level patch keys.
///
/// When `allow_thematic_break` is true (a `# Title` or frontmatter block already precedes `md`,
/// so `md` will not start on line 1 of the file), a bare Markdown horizontal rule (`---\n\n...`)
/// is permitted while a YAML frontmatter block (`---\nkey: val\n---`) is still rejected.
pub(crate) fn ensure_no_leading_frontmatter(md: &str, allow_thematic_break: bool) -> Result<()> {
    let trimmed = md.strip_prefix('\u{feff}').unwrap_or(md).trim_start();
    let mut lines = trimmed.lines().map(|l| l.trim_end_matches('\r'));
    let first_line = lines.next().unwrap_or_default();
    if first_line != "---" {
        return Ok(());
    }
    if allow_thematic_break {
        // Distinguish a YAML frontmatter block from a thematic break (`---` followed by blank line).
        let mut saw_yaml_or_content = false;
        let mut looks_like_frontmatter = false;
        for line in lines {
            if matches!(line, "---" | "...") && saw_yaml_or_content {
                looks_like_frontmatter = true;
                break;
            }
            if line.trim().is_empty() {
                if !saw_yaml_or_content {
                    // Blank line right after `---`: Markdown horizontal rule, not frontmatter.
                    break;
                }
                continue;
            }
            saw_yaml_or_content = true;
            if let Some((k, _)) = line.split_once(':')
                && !k.trim().is_empty()
                && !k.contains(' ')
            {
                looks_like_frontmatter = true;
                break;
            }
        }
        if !looks_like_frontmatter {
            return Ok(());
        }
    }
    anyhow::bail!(
        "content must contain note body only (do not include YAML frontmatter `---`); \
         pass properties via `--prop KEY=VALUE` / `--prop-json KEY=JSON` (`spiti edit`) \
         or `\"properties\": {{...}}` (`spiti apply`)"
    );
}

/// Renders a new note + recursively collects any materialized Option A child notes.
pub fn render_note_tree(
    path: &WorkspacePath,
    properties: &BTreeMap<String, Value>,
    content: Option<&ContentInput>,
    existing_keys: &mut std::collections::HashSet<String>,
    out_notes: &mut Vec<(WorkspacePath, String)>,
) -> Result<()> {
    existing_keys.insert(path.comparison_key());
    let fm = render_frontmatter(properties)?;
    let mut parts: Vec<String> = Vec::new();
    let allow_thematic_break = !fm.is_empty();
    if let Some(content) = content {
        match content {
            ContentInput::Markdown(md) => {
                ensure_no_leading_frontmatter(md, allow_thematic_break)?;
                let trimmed = md.trim();
                if !trimmed.is_empty() {
                    parts.push(trimmed.to_owned());
                }
            }
            ContentInput::Blocks(blocks) => {
                let mut seen_body = false;
                for block in blocks {
                    match block {
                        ContentBlockInput::Markdown(md) => {
                            let trimmed = md.trim();
                            if !trimmed.is_empty() {
                                if !seen_body {
                                    ensure_no_leading_frontmatter(trimmed, allow_thematic_break)?;
                                }
                                seen_body = true;
                                parts.push(trimmed.to_owned());
                            }
                        }
                        ContentBlockInput::List(list) => {
                            let (kind, sec_title) = list.kind_and_title()?;
                            let mut sec_lines = Vec::new();
                            if !sec_title.trim().is_empty() && sec_title != "root" {
                                sec_lines.push(format!("## {}", sec_title.trim()));
                            }
                            for item in &list.items {
                                let line = materialize_item_input(
                                    path,
                                    kind,
                                    item,
                                    existing_keys,
                                    out_notes,
                                )?;
                                sec_lines.push(line);
                            }
                            if !sec_lines.is_empty() {
                                seen_body = true;
                                parts.push(sec_lines.join("\n"));
                            }
                        }
                    }
                }
            }
        }
    }
    let body = parts.join("\n\n");
    let mut full = format!("{fm}{body}");
    if !full.is_empty() && !full.ends_with('\n') {
        full.push('\n');
    }
    out_notes.push((path.clone(), full));
    Ok(())
}

/// Materializes a single `ItemInput` into a parent list line (and optional Option A child file).
pub fn materialize_item_input(
    parent: &WorkspacePath,
    kind: ListKind,
    item: &ItemInput,
    existing_keys: &mut std::collections::HashSet<String>,
    out_notes: &mut Vec<(WorkspacePath, String)>,
) -> Result<String> {
    match item {
        ItemInput::Plain(text) => {
            ensure!(!text.trim().is_empty(), "list item text cannot be empty");
            Ok(format_list_item_line(kind, Some(false), text.trim(), None))
        }
        ItemInput::Detailed(spec) => {
            let item_title = spec.title.trim();
            ensure!(
                !item_title.is_empty(),
                "structured list item requires a non-empty \"title\""
            );
            let checked = if kind == ListKind::Checkboxes {
                Some(spec.checked.unwrap_or(false))
            } else {
                None
            };
            if !spec.requires_child_file() {
                return Ok(format_list_item_line(kind, checked, item_title, None));
            }
            let companion_dir = companion_dir_with_keys(parent, existing_keys);
            let child_path = WorkspacePath::propose_child_path_in_dir(
                &companion_dir,
                item_title,
                existing_keys,
            )?;
            existing_keys.insert(child_path.comparison_key());
            let child_content = match &spec.content {
                Some(ContentInput::Markdown(md)) => {
                    let trimmed = md.trim();
                    if trimmed.starts_with("# ") {
                        ContentInput::Markdown(trimmed.to_owned())
                    } else if trimmed.is_empty() {
                        ContentInput::Markdown(format!("# {item_title}"))
                    } else {
                        ContentInput::Markdown(format!("# {item_title}\n\n{trimmed}"))
                    }
                }
                Some(ContentInput::Blocks(blocks)) => {
                    let mut all = Vec::with_capacity(blocks.len() + 1);
                    let starts_with_h1 = matches!(
                        blocks.first(),
                        Some(ContentBlockInput::Markdown(md)) if md.trim_start().starts_with("# ")
                    );
                    if !starts_with_h1 {
                        all.push(ContentBlockInput::Markdown(format!("# {item_title}")));
                    }
                    all.extend(blocks.iter().cloned());
                    ContentInput::Blocks(all)
                }
                None => ContentInput::Markdown(format!("# {item_title}")),
            };
            render_note_tree(
                &child_path,
                &spec.properties,
                Some(&child_content),
                existing_keys,
                out_notes,
            )?;
            let rel = relative_link_path(parent, &child_path);
            Ok(format_list_item_line(kind, checked, item_title, Some(&rel)))
        }
    }
}

fn companion_dir_with_keys(
    parent: &WorkspacePath,
    existing_keys: &std::collections::HashSet<String>,
) -> String {
    let raw = parent.as_str();
    if parent.is_readme() && !raw.eq_ignore_ascii_case("README.md") {
        let dir = parent.parent_dir();
        if let Ok(sibling) = WorkspacePath::parse(&format!("{dir}.md"))
            && existing_keys.contains(&sibling.comparison_key())
        {
            let leaf = raw.rsplit_once('/').map_or(raw, |(_, l)| l);
            let leaf_stem = &leaf[..leaf.len() - 3];
            return format!("{dir}/{leaf_stem}");
        }
    }
    parent.companion_dir()
}
