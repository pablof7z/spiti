use std::collections::{HashMap, HashSet};

use anyhow::Result;
use notes_peer::{
    logical_path::{LogicalPath, PathResolver, WorkspaceLinkTarget, format_markdown_destination},
    workspace_path::{AssetPath, WorkspacePath},
};

use crate::{
    force::ForceFlags,
    link_rewrite::extract_internal_links,
    outline::{
        DocumentOutline, ListKind, NodePatch, canonical_tree_path_with_resolver, relative_link_path,
    },
};

use super::{
    TreeEditResult,
    overlay::{WorkspaceOverlay, items_link_to},
    patch::join_lines_with_trailing_nl,
    resolve::ResolvedTarget,
};

pub(super) fn note_display_title(
    overlay: &WorkspaceOverlay,
    storage: &WorkspacePath,
    resolver: &PathResolver,
) -> String {
    let text = overlay.get_text(storage).unwrap_or("");
    DocumentOutline::parse(storage, text)
        .ok()
        .and_then(|o| o.title)
        .filter(|t| !t.trim().is_empty())
        .unwrap_or_else(|| {
            let logical = resolver.logical_for_storage(storage);
            logical
                .as_str()
                .rsplit('/')
                .next()
                .filter(|s| !s.is_empty())
                .unwrap_or(logical.as_str())
                .to_owned()
        })
}

fn suggest_existing_target(
    overlay: &WorkspaceOverlay,
    from_storage: &WorkspacePath,
    raw_target: &str,
    resolver: &PathResolver,
    live_assets_by_key: &HashMap<String, AssetPath>,
) -> Option<WorkspacePath> {
    let trimmed = raw_target.trim();
    if !trimmed.starts_with('/') {
        let rooted = format!("/{trimmed}");
        if let Some(WorkspaceLinkTarget::Note(candidate)) =
            resolver.resolve_workspace_link(&rooted, Some(from_storage), live_assets_by_key)
            && overlay.get_text(&candidate).is_some()
        {
            return Some(candidate);
        }
    }

    if let Ok(logical) = LogicalPath::parse(trimmed) {
        if let Some(existing) = resolver.resolve_existing(&logical)
            && overlay.get_text(&existing).is_some()
        {
            return Some(existing);
        }
        if let Some(hint) = resolver.suggest_hint_for_missing(&logical)
            && let Some(existing) = resolver.resolve_existing(&hint)
            && overlay.get_text(&existing).is_some()
        {
            return Some(existing);
        }
    }

    None
}

pub(super) fn check_broken_links_in_overlay(
    overlay: &WorkspaceOverlay,
    final_resolver: &PathResolver,
    allowed_notes: &HashSet<String>,
    blocked: &mut Vec<TreeEditResult>,
) {
    let live_assets_by_key = overlay.post_edit_live_assets();
    let dirty_notes = overlay.dirty_changed_notes_for_link_check(allowed_notes);

    for note in dirty_notes {
        let Some(current_text) = note.current.as_deref() else {
            continue;
        };
        let prior_text = note.original.as_deref().or_else(|| {
            overlay
                .moved_from_original(&note.path.comparison_key())
                .map(|(_, orig)| orig.as_str())
        });
        let mut prior_counts: HashMap<String, usize> = HashMap::new();
        if let Some(orig) = prior_text {
            for link in extract_internal_links(orig) {
                *prior_counts.entry(link.target_path).or_insert(0) += 1;
            }
        }

        let note_display = canonical_tree_path_with_resolver(&note.path, final_resolver);
        for link in extract_internal_links(current_text) {
            if let Some(remaining) = prior_counts.get_mut(&link.target_path)
                && *remaining > 0
            {
                *remaining -= 1;
                continue;
            }
            let resolved = final_resolver.resolve_workspace_link(
                &link.target_path,
                Some(&note.path),
                &live_assets_by_key,
            );
            let is_valid = match &resolved {
                Some(WorkspaceLinkTarget::External(_)) => true,
                Some(WorkspaceLinkTarget::Attachment { .. }) => true,
                Some(WorkspaceLinkTarget::Note(target_storage)) => {
                    overlay.get_text(target_storage).is_some()
                }
                None => false,
            };
            if is_valid {
                continue;
            }

            let resolved_detail = match &resolved {
                Some(WorkspaceLinkTarget::Note(missing)) => {
                    format!("(resolves to non-existent \"{}\")", missing.as_str())
                }
                _ => "(invalid internal target)".to_owned(),
            };
            let suggestion = suggest_existing_target(
                overlay,
                &note.path,
                &link.target_path,
                final_resolver,
                &live_assets_by_key,
            )
            .map(|suggested| {
                let rel = relative_link_path(&note.path, &suggested);
                let dest = format_markdown_destination(&rel);
                let label = link
                    .label
                    .clone()
                    .unwrap_or_else(|| note_display_title(overlay, &suggested, final_resolver));
                format!("; did you mean '[{label}]({dest})'?")
            })
            .unwrap_or_default();

            blocked.push(TreeEditResult {
                path: note_display.clone(),
                status: "broken_link".into(),
                change_id: None,
                message: Some(format!(
                    "broken internal link \"{}\" {resolved_detail}{suggestion}. Use --add-to to insert canonical links automatically, or pass --force allow-broken-links to write anyway.",
                    link.raw_syntax
                )),
                candidates: None,
            });
        }
    }
}

pub(super) fn add_link_to_target(
    overlay: &mut WorkspaceOverlay,
    raw_parent: &str,
    dst_storage: &WorkspacePath,
    dst_title: &str,
    post_move_resolver: &PathResolver,
) -> Result<std::result::Result<bool, TreeEditResult>> {
    let logical = match LogicalPath::parse(raw_parent) {
        Ok(lp) => lp,
        Err(err) => {
            return Ok(Err(TreeEditResult {
                path: raw_parent.trim().to_owned(),
                status: "forbidden_path".into(),
                change_id: None,
                message: Some(format!("invalid --add-to path: {raw_parent} ({err})")),
                candidates: None,
            }));
        }
    };
    let noop = NodePatch::default();
    let force = ForceFlags::default();
    let target = overlay.resolve_target(logical.as_str(), &noop, &force);
    let (parent_path, section_filter) = match target {
        ResolvedTarget::ExistingNote(p) => (p, None),
        ResolvedTarget::Section {
            note,
            section_index,
        } => (note, Some(section_index)),
        ResolvedTarget::Blocked {
            path,
            status,
            message,
            candidates,
        } => {
            return Ok(Err(TreeEditResult {
                path,
                status: status.into(),
                change_id: None,
                message: Some(message),
                candidates,
            }));
        }
        _ => {
            return Ok(Err(TreeEditResult {
                path: logical.as_str().to_owned(),
                status: "not_found".into(),
                change_id: None,
                message: Some(format!(
                    "--add-to target must be an existing note or section: {}",
                    logical.as_str()
                )),
                candidates: None,
            }));
        }
    };

    let Some(parent_text) = overlay.get_text(&parent_path).map(str::to_owned) else {
        return Ok(Ok(false));
    };
    let outline =
        DocumentOutline::parse_with_resolver(&parent_path, &parent_text, Some(post_move_resolver))?;
    let dst_key = dst_storage.comparison_key();

    // Idempotent check: skip if the target section (or note) already links to dst.
    let already_linked = match section_filter {
        Some(idx) => items_link_to(&outline.sections[idx].items, &dst_key),
        None => outline
            .sections
            .iter()
            .any(|s| items_link_to(&s.items, &dst_key)),
    };
    if already_linked {
        return Ok(Ok(false));
    }

    let rel = relative_link_path(&parent_path, dst_storage);
    let dest = format_markdown_destination(&rel);
    let link_text = format!("[{dst_title}]({dest})");
    let mut lines = outline.lines.clone();
    let (kind, insert_at) = match section_filter {
        Some(idx) => (outline.sections[idx].kind, outline.sections[idx].end_line),
        None => {
            if let Some(root) = outline.sections.iter().find(|s| s.heading_line.is_none()) {
                (root.kind, root.end_line)
            } else if let Some(first) = outline.sections.first() {
                (first.kind, first.end_line)
            } else {
                (ListKind::Bullets, lines.len())
            }
        }
    };
    let new_line = match kind {
        ListKind::Checkboxes => {
            let is_checked = overlay
                .get_text(dst_storage)
                .and_then(|md| DocumentOutline::parse(dst_storage, md).ok())
                .and_then(|doc| {
                    doc.properties.iter().find_map(|(k, v)| {
                        (notes_peer::property_schema::normalize_property_key_str(k) == "checked")
                            .then(|| v.as_bool())
                            .flatten()
                    })
                })
                .unwrap_or(false);
            let marker = if is_checked { "x" } else { " " };
            format!("- [{marker}] {link_text}")
        }
        ListKind::Bullets => format!("- {link_text}"),
    };
    lines.insert(insert_at, new_line);
    overlay.set_text(parent_path, join_lines_with_trailing_nl(&lines));
    Ok(Ok(true))
}
