use std::collections::{HashMap, HashSet};

use anyhow::{Context, Result};
use notes_peer::{
    logical_path::LogicalPath,
    workspace_path::{AssetPath, WorkspacePath},
};

use crate::{
    cli_path::resolve_for_write_checked, force::ForceFlags, link_rewrite::rewrite_links_for_move,
};

use super::{TreeEditResult, overlay::WorkspaceOverlay};

pub(super) struct StagedMoveOutcome {
    pub moved_pairs: Vec<(WorkspacePath, WorkspacePath)>,
    pub rewritten_notes: Vec<WorkspacePath>,
}

fn is_under_dir_prefix(path: &WorkspacePath, dir_prefix_lower: &str) -> bool {
    if dir_prefix_lower.is_empty() {
        return false;
    }
    path.as_str()
        .to_ascii_lowercase()
        .starts_with(dir_prefix_lower)
}

pub(super) fn stage_move(
    overlay: &mut WorkspaceOverlay,
    src_storage: &WorkspacePath,
    dst_raw: &str,
    force: &ForceFlags,
) -> Result<std::result::Result<StagedMoveOutcome, TreeEditResult>> {
    let pre_move_resolver = overlay.path_resolver();

    let (dst_logical, _dst_resolved) =
        match resolve_for_write_checked(dst_raw, &pre_move_resolver, force) {
            Ok(r) => r,
            Err(err) => {
                return Ok(Err(TreeEditResult {
                    path: dst_raw.trim().to_owned(),
                    status: "forbidden_path".into(),
                    change_id: None,
                    message: Some(err.to_string()),
                    candidates: None,
                }));
            }
        };
    if dst_logical.is_root() {
        return Ok(Err(TreeEditResult {
            path: "/".into(),
            status: "forbidden_path".into(),
            change_id: None,
            message: Some("cannot move a note onto the workspace root".into()),
            candidates: None,
        }));
    }
    let dst_storage = match dst_logical.storage_path_for_create() {
        Ok(p) => p,
        Err(err) => {
            return Ok(Err(TreeEditResult {
                path: dst_logical.as_str().to_owned(),
                status: "forbidden_path".into(),
                change_id: None,
                message: Some(err.to_string()),
                candidates: None,
            }));
        }
    };

    if *src_storage == dst_storage {
        return Ok(Err(TreeEditResult {
            path: dst_logical.as_str().to_owned(),
            status: "conflict".into(),
            change_id: None,
            message: Some("source and destination are the same path".into()),
            candidates: None,
        }));
    }

    let is_case_only_rename = src_storage.comparison_key() == dst_storage.comparison_key();
    if !is_case_only_rename && overlay.get_text(&dst_storage).is_some() {
        return Ok(Err(TreeEditResult {
            path: dst_logical.as_str().to_owned(),
            status: "conflict".into(),
            change_id: None,
            message: Some(format!(
                "destination already exists: {}",
                dst_logical.as_str()
            )),
            candidates: None,
        }));
    }
    if !is_case_only_rename
        && let Some(existing) = pre_move_resolver.resolve_existing(&dst_logical)
        && existing.comparison_key() != src_storage.comparison_key()
        && overlay.get_text(&existing).is_some()
    {
        return Ok(Err(TreeEditResult {
            path: dst_logical.as_str().to_owned(),
            status: "conflict".into(),
            change_id: None,
            message: Some(format!(
                "destination already exists: {}",
                dst_logical.as_str()
            )),
            candidates: None,
        }));
    }

    // Discover companion-dir children using PathResolver (handles coexisting foo.md + foo/README.md).
    let old_companion = pre_move_resolver.companion_dir_for_storage(src_storage);
    let old_companion_prefix = if old_companion.is_empty() {
        String::new()
    } else {
        format!("{}/", old_companion.to_ascii_lowercase())
    };
    let new_companion = dst_storage.companion_dir();

    if !is_case_only_rename && is_under_dir_prefix(&dst_storage, &old_companion_prefix) {
        return Ok(Err(TreeEditResult {
            path: dst_logical.as_str().to_owned(),
            status: "conflict".into(),
            change_id: None,
            message: Some(format!(
                "cannot move {} into its own subtree {}",
                pre_move_resolver.logical_for_storage(src_storage).as_str(),
                dst_logical.as_str()
            )),
            candidates: None,
        }));
    }

    let mut moved_pairs: Vec<(WorkspacePath, WorkspacePath)> =
        vec![(src_storage.clone(), dst_storage.clone())];
    if !old_companion_prefix.is_empty() {
        let children = overlay
            .active_children_under_prefix(&src_storage.comparison_key(), &old_companion_prefix);
        for child in children {
            let suffix = &child.as_str()[old_companion.len() + 1..];
            let new_child_str = format!("{new_companion}/{suffix}");
            let new_child = WorkspacePath::parse(&new_child_str)?;
            let child_case_only = child.comparison_key() == new_child.comparison_key();
            if !child_case_only && overlay.get_text(&new_child).is_some() {
                return Ok(Err(TreeEditResult {
                    path: format!("/{}", new_child.as_str()),
                    status: "conflict".into(),
                    change_id: None,
                    message: Some(format!(
                        "moving companion child {} would overwrite existing note {}",
                        child.as_str(),
                        new_child.as_str()
                    )),
                    candidates: None,
                }));
            }
            if !child_case_only {
                let candidate_logical_str = if let Some(dir) = new_child
                    .as_str()
                    .strip_suffix("/README.md")
                    .or_else(|| new_child.as_str().strip_suffix("/readme.md"))
                {
                    format!("/{dir}")
                } else {
                    format!(
                        "/{}",
                        new_child
                            .as_str()
                            .strip_suffix(".md")
                            .or_else(|| new_child.as_str().strip_suffix(".MD"))
                            .unwrap_or(new_child.as_str())
                    )
                };
                if let Ok(candidate_logical) = LogicalPath::parse(&candidate_logical_str)
                    && let Some(existing) = pre_move_resolver.resolve_existing(&candidate_logical)
                    && !is_under_dir_prefix(&existing, &old_companion_prefix)
                    && existing.comparison_key() != src_storage.comparison_key()
                    && overlay.get_text(&existing).is_some()
                {
                    return Ok(Err(TreeEditResult {
                        path: candidate_logical.as_str().to_owned(),
                        status: "conflict".into(),
                        change_id: None,
                        message: Some(format!(
                            "moving companion child {} would collide with existing logical path {}",
                            child.as_str(),
                            candidate_logical.as_str()
                        )),
                        candidates: None,
                    }));
                }
            }
            moved_pairs.push((child, new_child));
        }
    }

    // 1. Capture moved contents and apply moves in overlay.
    let mut moved_paths: HashMap<String, WorkspacePath> = HashMap::with_capacity(moved_pairs.len());
    let mut moved_contents: Vec<(WorkspacePath, WorkspacePath, String)> =
        Vec::with_capacity(moved_pairs.len());
    for (old_p, new_p) in &moved_pairs {
        let text = overlay
            .get_text(old_p)
            .context("source note disappeared during move")?
            .to_owned();
        moved_paths.insert(old_p.comparison_key(), new_p.clone());
        moved_contents.push((old_p.clone(), new_p.clone(), text));
    }

    for (old_p, new_p, text) in &moved_contents {
        let orig_origin = overlay
            .original_text(&old_p.comparison_key())
            .map(|orig| (old_p.clone(), orig.to_owned()));
        if old_p.comparison_key() == new_p.comparison_key() {
            overlay.rename_in_place(old_p, new_p.clone(), text.clone());
        } else {
            overlay.mark_deleted(old_p);
            overlay.set_text(new_p.clone(), text.clone());
            if let Some(origin) = orig_origin {
                overlay.record_moved_from_original(new_p.comparison_key(), origin);
            }
        }
        overlay.mark_moved_destination(new_p.comparison_key());
    }

    // 2. Relocate companion assets via shared planner and rewrite links in moved & unmoved notes.
    let post_move_resolver = overlay.path_resolver();
    let live_assets_map: HashMap<String, AssetPath> = overlay
        .live_assets()
        .iter()
        .map(|(p, _)| (p.comparison_key(), p.clone()))
        .collect();
    let planned_asset_moves = notes_peer::workspace_ops::plan_companion_asset_moves(
        &moved_pairs,
        overlay.live_assets().iter().map(|(p, _)| p),
        &pre_move_resolver,
        &post_move_resolver,
    );
    let mut moved_assets_map: HashMap<String, AssetPath> = HashMap::new();
    for (old_asset, new_asset) in planned_asset_moves {
        moved_assets_map.insert(old_asset.comparison_key(), new_asset.clone());
        overlay.record_moved_asset(old_asset, new_asset);
    }
    for (old_p, new_p, text) in &moved_contents {
        let rewritten = rewrite_links_for_move(
            text,
            old_p,
            new_p,
            &moved_paths,
            &moved_assets_map,
            &live_assets_map,
            &pre_move_resolver,
            &post_move_resolver,
        );
        if rewritten != *text {
            overlay.set_text(new_p.clone(), rewritten);
        }
    }

    let moved_new_keys: HashSet<String> = moved_pairs
        .iter()
        .map(|(_, new_p)| new_p.comparison_key())
        .collect();
    let other_notes = overlay.other_active_notes(&moved_new_keys);

    let mut rewritten_notes = Vec::new();
    for (other_path, other_text) in other_notes {
        let rewritten = rewrite_links_for_move(
            &other_text,
            &other_path,
            &other_path,
            &moved_paths,
            &moved_assets_map,
            &live_assets_map,
            &pre_move_resolver,
            &post_move_resolver,
        );
        if rewritten != other_text {
            overlay.set_text(other_path.clone(), rewritten);
            rewritten_notes.push(other_path);
        }
    }
    rewritten_notes.sort_by(|a, b| a.as_str().cmp(b.as_str()));

    Ok(Ok(StagedMoveOutcome {
        moved_pairs,
        rewritten_notes,
    }))
}
