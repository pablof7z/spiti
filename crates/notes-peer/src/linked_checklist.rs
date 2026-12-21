//! Single shared link-only checklist parser, state differ, and backlink rewriter.

use std::collections::{BTreeMap, HashMap};

use crate::{
    frontmatter::{parse_frontmatter, set_boolean_property},
    link_rewrite::{inside_fenced_code, split_destination_and_title, split_verbatim_frontmatter},
    logical_path::PathResolver,
    property_schema::{FfiParsedPropertyValue, FfiPropertyType, parse_property_value_str},
    workspace_path::WorkspacePath,
};

pub const CHECKED_PROPERTY_KEY: &str = "checked";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ChecklistLinkLine<'a> {
    pub checked: bool,
    pub target: &'a str,
    pub label: Option<&'a str>,
}

/// Parses a single link-only checklist content payload (after `- [ ] ` / `* [x] ` / `+ [ ] `):
/// - Wikilinks: `[[target]]` or `[[target|alias]]` (rejects multi-link inline lines like `[[a]] and [[b]]`)
/// - Markdown links: `[label](target)` or `[label](<target> "title")` (rejects multi-link inline lines)
/// - Title-less bare links: `[path.md]`
pub fn parse_link_only_content(content: &str) -> Option<(&str, Option<&str>)> {
    let trimmed = content.trim();
    if trimmed.is_empty() {
        return None;
    }

    // 1. Wikilink: `[[target]]` or `[[target|alias]]`
    if let Some(inner) = trimmed
        .strip_prefix("[[")
        .and_then(|rest| rest.strip_suffix("]]"))
    {
        if inner.contains("[[") || inner.contains("]]") {
            return None;
        }
        let (target, label) = match inner.split_once('|') {
            Some((t, alias)) => (t.trim(), Some(alias.trim())),
            None => (inner.trim(), None),
        };
        if target.is_empty() || target.contains("://") {
            return None;
        }
        return Some((target, label.filter(|l| !l.is_empty())));
    }

    // 2. Markdown link: `[label](destination [title])`
    if let Some(after_open) = trimmed.strip_prefix('[')
        && let Some(mid) = after_open.find("](")
        && trimmed.ends_with(')')
    {
        let label = &after_open[..mid];
        if label.contains('[') || label.contains(']') {
            return None;
        }
        let raw_dest = &after_open[mid + 2..after_open.len() - 1];
        // Split optional `"title"` / `'title'` / `(title)` cleanly.
        let (dest_part, _title_part) = split_destination_and_title(raw_dest);
        let dest_trimmed = dest_part.trim();
        let target = if let Some(inner) = dest_trimmed
            .strip_prefix('<')
            .and_then(|s| s.strip_suffix('>'))
        {
            if inner.contains('<') || inner.contains('>') {
                return None;
            }
            inner.trim()
        } else {
            // Reject multi-link lines like `[a](x.md) and [b](y.md)` where raw_dest contains `)`.
            if dest_trimmed.contains(')')
                || dest_trimmed.contains('[')
                || dest_trimmed.contains(']')
            {
                return None;
            }
            dest_trimmed
        };
        if target.is_empty() || target.contains("://") {
            return None;
        }
        let clean_label = label.trim();
        return Some((target, (!clean_label.is_empty()).then_some(clean_label)));
    }

    // 3. Title-less bare link: `[path.md]`
    if let Some(inner) = trimmed
        .strip_prefix('[')
        .and_then(|rest| rest.strip_suffix(']'))
    {
        let target = inner.trim();
        if target.is_empty()
            || target.contains('[')
            || target.contains(']')
            || target.contains("://")
        {
            return None;
        }
        return Some((target, None));
    }

    None
}

/// Parses a single Markdown line as a link-only checklist item (`- [ ] ...`, `* [x] ...`, `+ [ ] ...`).
/// Returns `None` for non-checklist lines, plain checklist items, and inline-link items.
pub fn parse_link_only_checklist_line(line: &str) -> Option<ChecklistLinkLine<'_>> {
    let trimmed = line.trim_start_matches([' ', '\t']);
    let rest = trimmed
        .strip_prefix("- [")
        .or_else(|| trimmed.strip_prefix("* ["))
        .or_else(|| trimmed.strip_prefix("+ ["))?;
    let (checked, content) = if let Some(after) = rest.strip_prefix(" ] ") {
        (false, after)
    } else if let Some(after) = rest
        .strip_prefix("x] ")
        .or_else(|| rest.strip_prefix("X] "))
    {
        (true, after)
    } else {
        return None;
    };
    let (target, label) = parse_link_only_content(content)?;
    Some(ChecklistLinkLine {
        checked,
        target,
        label,
    })
}

/// Reads the canonical boolean `checked` property from YAML frontmatter.
pub fn read_checked_property(markdown: &str) -> Option<bool> {
    let parsed = parse_frontmatter(markdown);
    if !parsed.has_frontmatter || !parsed.valid_header {
        return None;
    }
    let entry = parsed
        .entries
        .iter()
        .find(|e| e.canonical_key == CHECKED_PROPERTY_KEY)?;
    let raw = entry.scalar_value.as_deref()?;
    match parse_property_value_str(raw, FfiPropertyType::Boolean) {
        FfiParsedPropertyValue::Boolean { value } => Some(value),
        _ => None,
    }
}

/// Sets the canonical boolean `checked` property in YAML frontmatter.
pub fn set_checked_property(markdown: &str, checked: bool) -> String {
    set_boolean_property(markdown, CHECKED_PROPERTY_KEY, checked)
}

/// Extracts all resolved `(target_path, checked)` link-only checklist occurrences from a note body
/// (excluding frontmatter, fenced code blocks, and self-links).
fn collect_resolved_checklist_states(
    host_path: &WorkspacePath,
    markdown: &str,
    resolver: &PathResolver,
) -> HashMap<WorkspacePath, Vec<bool>> {
    let (_, body) = split_verbatim_frontmatter(markdown);
    let mut open_fence = None;
    let mut out: HashMap<WorkspacePath, Vec<bool>> = HashMap::new();
    for raw in body.split_inclusive('\n') {
        let line = raw.trim_end_matches(['\r', '\n']);
        if inside_fenced_code(line, &mut open_fence) {
            continue;
        }
        let Some(parsed) = parse_link_only_checklist_line(line) else {
            continue;
        };
        let Some(target_path) = resolver.resolve_note_link(parsed.target, host_path) else {
            continue;
        };
        if &target_path == host_path {
            continue;
        }
        out.entry(target_path).or_default().push(parsed.checked);
    }
    out
}

/// Detects canonical `checked` flips caused by editing a host note's link-only checklist lines.
/// Emits `(target_path, new_checked)` only when:
/// - `before_markdown` already had at least one non-self link-only checklist line for `target_path`
///   with state `!new_checked`, AND
/// - every link-only checklist line for `target_path` in `after_markdown` agrees on `new_checked`.
/// Newly added links do NOT overwrite the target note's existing `checked` property.
pub fn diff_linked_checklist_states(
    host_path: &WorkspacePath,
    before_markdown: Option<&str>,
    after_markdown: &str,
    resolver: &PathResolver,
) -> Vec<(WorkspacePath, bool)> {
    let Some(before_md) = before_markdown else {
        return Vec::new();
    };
    let before_map = collect_resolved_checklist_states(host_path, before_md, resolver);
    if before_map.is_empty() {
        return Vec::new();
    }
    let after_map = collect_resolved_checklist_states(host_path, after_markdown, resolver);
    let mut flips = BTreeMap::new();
    for (target_path, after_states) in after_map {
        let Some(&first) = after_states.first() else {
            continue;
        };
        if !after_states.iter().all(|&s| s == first) {
            continue;
        }
        let Some(before_states) = before_map.get(&target_path) else {
            continue;
        };
        if before_states.contains(&!first) {
            flips.insert(target_path, first);
        }
    }
    flips.into_iter().collect()
}

/// Rewrites `[ ]` ↔ `[x]` in place on link-only checklist lines in `host_markdown` that resolve
/// to `target_path`, preserving all link syntax (`[[...]]`, `[...](...)`, `[...]`).
/// Returns `None` when no line changes (strictly idempotent).
pub fn rewrite_backlinking_checklists(
    host_path: &WorkspacePath,
    host_markdown: &str,
    target_path: &WorkspacePath,
    checked: bool,
    resolver: &PathResolver,
) -> Option<String> {
    if host_path == target_path {
        return None;
    }
    let (frontmatter, body) = split_verbatim_frontmatter(host_markdown);
    let mut open_fence = None;
    let mut out = String::with_capacity(host_markdown.len());
    out.push_str(frontmatter);
    let mut changed = false;

    for raw in body.split_inclusive('\n') {
        let line = raw.trim_end_matches(['\r', '\n']);
        let line_ending = &raw[line.len()..];
        if !inside_fenced_code(line, &mut open_fence)
            && let Some(parsed) = parse_link_only_checklist_line(line)
            && parsed.checked != checked
            && resolver
                .resolve_note_link(parsed.target, host_path)
                .as_ref()
                == Some(target_path)
        {
            let indent_len = line.len() - line.trim_start_matches([' ', '\t']).len();
            // `<indent><marker> [<char>] <rest>` -> checkbox char is at `indent_len + 3`.
            let mark_idx = indent_len + 3;
            out.push_str(&line[..mark_idx]);
            out.push(if checked { 'x' } else { ' ' });
            out.push_str(&line[mark_idx + 1..]);
            out.push_str(line_ending);
            changed = true;
            continue;
        }
        out.push_str(raw);
    }

    changed.then_some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn resolver_with(paths: &[&str]) -> PathResolver {
        let parsed: Vec<WorkspacePath> = paths
            .iter()
            .map(|p| WorkspacePath::parse(p).unwrap())
            .collect();
        PathResolver::new(&parsed)
    }

    #[test]
    fn parses_all_link_only_forms_and_rejects_multi_link_inline_lines() {
        assert_eq!(
            parse_link_only_checklist_line("- [ ] [[/hello]]"),
            Some(ChecklistLinkLine {
                checked: false,
                target: "/hello",
                label: None
            })
        );
        assert_eq!(
            parse_link_only_checklist_line("+ [x] [[/hello|Hi]]"),
            Some(ChecklistLinkLine {
                checked: true,
                target: "/hello",
                label: Some("Hi")
            })
        );
        assert_eq!(
            parse_link_only_checklist_line("* [ ] [hello](/hello.md \"title\")"),
            Some(ChecklistLinkLine {
                checked: false,
                target: "/hello.md",
                label: Some("hello")
            })
        );
        assert_eq!(
            parse_link_only_checklist_line("- [ ] [hello](</my note.md> \"title\")"),
            Some(ChecklistLinkLine {
                checked: false,
                target: "/my note.md",
                label: Some("hello")
            })
        );
        assert_eq!(
            parse_link_only_checklist_line("- [ ] [groceries/buy-milk.md]"),
            Some(ChecklistLinkLine {
                checked: false,
                target: "groceries/buy-milk.md",
                label: None
            })
        );
        // Reject multi-link inline lines and plain text items.
        assert_eq!(
            parse_link_only_checklist_line("- [ ] [[/hello|a]] and [[/world|b]]"),
            None
        );
        assert_eq!(
            parse_link_only_checklist_line("- [ ] [hello](/hello.md) and [world](/world.md)"),
            None
        );
        assert_eq!(
            parse_link_only_checklist_line("- [ ] Review [[/hello]] with Maria"),
            None
        );
    }

    #[test]
    fn rewrites_backlinks_idempotently_and_skips_fenced_code() {
        let resolver = resolver_with(&["hello.md", "path1.md"]);
        let host = WorkspacePath::parse("path1.md").unwrap();
        let target = WorkspacePath::parse("hello.md").unwrap();
        let md =
            "# Path 1\n\n- [ ] [[/hello]]\n+ [ ] [hello](/hello.md)\n```\n- [ ] [[/hello]]\n```\n";
        let rewritten =
            rewrite_backlinking_checklists(&host, md, &target, true, &resolver).unwrap();
        assert_eq!(
            rewritten,
            "# Path 1\n\n- [x] [[/hello]]\n+ [x] [hello](/hello.md)\n```\n- [ ] [[/hello]]\n```\n"
        );
        assert_eq!(
            rewrite_backlinking_checklists(&host, &rewritten, &target, true, &resolver),
            None
        );
    }

    #[test]
    fn diff_detects_flips_and_ignores_newly_added_links() {
        let resolver = resolver_with(&["hello.md", "world.md", "path1.md"]);
        let host = WorkspacePath::parse("path1.md").unwrap();
        let before = "# Path 1\n- [ ] [[/hello]]\n";
        let after = "# Path 1\n- [x] [[/hello]]\n- [ ] [[/world]]\n";
        let flips = diff_linked_checklist_states(&host, Some(before), after, &resolver);
        assert_eq!(
            flips,
            vec![(WorkspacePath::parse("hello.md").unwrap(), true)]
        );
    }
}
