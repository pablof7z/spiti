use notes_peer::{
    logical_path::PathResolver,
    markdown::{leading_h1, parse_validated_frontmatter},
    workspace_path::{WorkspacePath, slugify_label},
};

use super::patch::ListKind;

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
    match notes_peer::linked_checklist::parse_link_only_content(text) {
        Some((target, label)) => (Some(target.to_owned()), label.map(str::to_owned)),
        None => (None, None),
    }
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
    let body = parse_validated_frontmatter(markdown).map_or(markdown, |fm| fm.body());
    let title = leading_h1(body)?.text;
    (!title.is_empty()).then(|| title.to_owned())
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

pub(super) fn stem_from_resolved_or_target(
    resolved_path: Option<&WorkspacePath>,
    target: &str,
    resolver: Option<&PathResolver>,
) -> String {
    if let Some(wp) = resolved_path {
        let lp = resolver.map_or_else(
            || {
                let single = PathResolver::new(std::iter::once(wp));
                single.logical_for_storage(wp)
            },
            |r| r.logical_for_storage(wp),
        );
        if let Some(leaf) = lp.leaf() {
            return slugify_label(leaf);
        }
    }
    let trimmed = target.trim().trim_matches('/');
    let (_, leaf) = trimmed.rsplit_once('/').unwrap_or(("", trimmed));
    let stem = leaf
        .strip_suffix(".md")
        .or_else(|| leaf.strip_suffix(".MD"))
        .unwrap_or(leaf);
    slugify_label(stem)
}
