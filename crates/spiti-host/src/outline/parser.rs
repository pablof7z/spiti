use std::collections::{BTreeMap, HashMap};

use anyhow::Result;
use notes_peer::{
    logical_path::PathResolver,
    markdown::{atx_heading, parse_validated_frontmatter},
    workspace_path::{WorkspacePath, slugify_label},
};
use serde_json::{Map, Value};

use super::{
    patch::ListKind,
    path_helpers::{
        canonical_tree_path_with_resolver, parse_item_link, resolve_link_target_with_resolver,
        stem_from_resolved_or_target,
    },
    read_json::{CapturedReadNote, ReadProperties, is_read_field, item_to_read_json},
};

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

impl DocumentOutline {
    pub fn parse(path: &WorkspacePath, markdown: &str) -> Result<Self> {
        Self::parse_with_resolver(path, markdown, None)
    }

    pub fn parse_with_resolver(
        path: &WorkspacePath,
        markdown: &str,
        resolver: Option<&PathResolver>,
    ) -> Result<Self> {
        let fm = parse_validated_frontmatter(markdown)?;
        let properties = fm.argument_properties_map()?;
        let lines: Vec<String> = markdown.lines().map(str::to_owned).collect();

        let body_start_line = fm.body_start_line();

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
            if let Some((level, h_title)) = atx_heading(line) {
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
    pub(super) fn to_read_json<F>(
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
                if let Some(wp) = &resolved_path {
                    let lp = resolver.map_or_else(
                        || {
                            let single = PathResolver::new(std::iter::once(wp));
                            single.logical_for_storage(wp)
                        },
                        |r| r.logical_for_storage(wp),
                    );
                    if let Some(leaf) = lp.leaf() {
                        return leaf.replace('-', " ");
                    }
                }
                if let Some(target) = &linked_target {
                    let trimmed = target.trim().trim_matches('/');
                    let (_, leaf) = trimmed.rsplit_once('/').unwrap_or(("", trimmed));
                    let stem = leaf
                        .strip_suffix(".md")
                        .or_else(|| leaf.strip_suffix(".MD"))
                        .unwrap_or(leaf);
                    stem.replace('-', " ")
                } else {
                    text.trim().to_owned()
                }
            });
            let base_slug = linked_target
                .as_deref()
                .map(|t| stem_from_resolved_or_target(resolved_path.as_ref(), t, resolver))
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
