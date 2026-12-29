use std::collections::BTreeMap;

use anyhow::{Result, ensure};
use notes_peer::{
    markdown::{
        body_argument_has_frontmatter, leading_h1, parse_validated_frontmatter, render_frontmatter,
        write_leading_h1,
    },
    workspace_path::WorkspacePath,
};
use serde_json::Value;

use super::{
    patch::{ContentBlockInput, ContentInput, ItemInput, ListKind},
    path_helpers::{format_list_item_line, relative_link_path},
};

/// Rejects YAML frontmatter fences inside `content` fields so properties are always passed
/// through structured CLI flags (`--prop` / `--prop-json`) or top-level patch keys.
///
/// When `allow_thematic_break` is true (a `# Title` or frontmatter block already precedes `md`,
/// so `md` will not start on line 1 of the file), a bare Markdown horizontal rule (`---\n\n...`)
/// is permitted while a YAML frontmatter block (`---\nkey: val\n---`) is still rejected.
pub(crate) fn ensure_no_leading_frontmatter(md: &str, allow_thematic_break: bool) -> Result<()> {
    if !body_argument_has_frontmatter(md, allow_thematic_break) {
        return Ok(());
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
    let header = render_frontmatter(properties)?;
    let frontmatter = parse_validated_frontmatter(&header)?;
    let body = render_note_body(
        path,
        content,
        frontmatter.has_frontmatter(),
        existing_keys,
        out_notes,
    )?;
    out_notes.push((path.clone(), frontmatter.replacing_body(&body)));
    Ok(())
}

pub(crate) fn render_note_body(
    path: &WorkspacePath,
    content: Option<&ContentInput>,
    allow_thematic_break: bool,
    existing_keys: &mut std::collections::HashSet<String>,
    out_notes: &mut Vec<(WorkspacePath, String)>,
) -> Result<String> {
    let mut parts: Vec<String> = Vec::new();
    if let Some(content) = content {
        match content {
            ContentInput::Markdown(md) => {
                ensure_no_leading_frontmatter(md, allow_thematic_break)?;
                let body = md.trim_matches(['\r', '\n']);
                if !body.trim().is_empty() {
                    parts.push(body.to_owned());
                }
            }
            ContentInput::Blocks(blocks) => {
                let mut seen_body = false;
                for block in blocks {
                    match block {
                        ContentBlockInput::Markdown(md) => {
                            let body = md.trim_matches(['\r', '\n']);
                            if !body.trim().is_empty() {
                                if !seen_body {
                                    ensure_no_leading_frontmatter(body, allow_thematic_break)?;
                                }
                                seen_body = true;
                                parts.push(body.to_owned());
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
    let mut body = parts.join("\n\n");
    if !body.is_empty() && !body.ends_with('\n') {
        body.push('\n');
    }
    Ok(body)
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
                    if leading_h1(md).is_some() {
                        ContentInput::Markdown(md.clone())
                    } else {
                        ContentInput::Markdown(write_leading_h1(md, item_title, false))
                    }
                }
                Some(ContentInput::Blocks(blocks)) => {
                    let mut all = Vec::with_capacity(blocks.len() + 1);
                    let first_content = blocks.iter().find(|block| {
                        !matches!(block, ContentBlockInput::Markdown(md) if md.trim().is_empty())
                    });
                    let starts_with_h1 = matches!(
                        first_content,
                        Some(ContentBlockInput::Markdown(md)) if leading_h1(md).is_some()
                    );
                    if !starts_with_h1 {
                        all.push(ContentBlockInput::Markdown(write_leading_h1(
                            "", item_title, false,
                        )));
                    }
                    all.extend(blocks.iter().cloned());
                    ContentInput::Blocks(all)
                }
                None => ContentInput::Markdown(write_leading_h1("", item_title, false)),
            };
            let mut child_props = spec.properties.clone();
            if let Some(checked_val) = checked
                && !child_props.keys().any(|k| {
                    notes_peer::property_schema::normalize_property_key_str(k) == "checked"
                })
            {
                child_props.insert("checked".into(), Value::Bool(checked_val));
            }
            render_note_tree(
                &child_path,
                &child_props,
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
    if let Some((dir, leaf)) = raw.rsplit_once('/')
        && leaf.eq_ignore_ascii_case("readme.md")
    {
        let sibling_exists = WorkspacePath::parse(&format!("{dir}.md"))
            .ok()
            .is_some_and(|sibling| existing_keys.contains(&sibling.comparison_key()));
        if !sibling_exists {
            return dir.to_owned();
        }
        let leaf_stem = &leaf[..leaf.len() - 3];
        return format!("{dir}/{leaf_stem}");
    }
    raw[..raw.len() - 3].to_owned()
}
