use std::collections::{BTreeMap, HashMap};

use anyhow::{Context, Result, bail, ensure};
use notes_peer::{
    logical_path::LogicalPath,
    markdown::{parse_validated_frontmatter, write_leading_h1},
    workspace_path::WorkspacePath,
};
use serde_json::Value;

use crate::{
    force::{ForceFlags, ForceOption},
    outline::{
        ContentInput, DocumentOutline, ItemInput, ListKind, NodePatch, ParsedItem,
        ensure_no_leading_frontmatter, format_list_item_line, materialize_item_input,
        relative_link_path, render_note_body, render_note_tree,
    },
    write_tx::{LocatedReplacement, sha256_hex},
};

use super::{
    TreeEditResult,
    move_op::stage_move,
    overlay::{PlanState, WorkspaceOverlay},
    photo::PhotoAttachment,
    resolve::ResolvedTarget,
};

pub(super) struct PatchTargetContext<'a> {
    pub raw_path: &'a str,
    pub patch: &'a NodePatch,
    pub patch_force: &'a ForceFlags,
    pub offsets: &'a HashMap<String, Vec<Option<usize>>>,
    pub photo: Option<&'a PhotoAttachment>,
}

impl PatchTargetContext<'_> {
    fn skip_read_check(&self) -> bool {
        self.patch_force.has(ForceOption::SkipReadCheck)
    }

    fn allow_broken_links(&self) -> bool {
        self.patch_force.has(ForceOption::AllowBrokenLinks)
    }
}

pub(super) fn apply_resolved_target(
    overlay: &mut WorkspaceOverlay,
    state: &mut PlanState,
    ctx: &PatchTargetContext<'_>,
    target: ResolvedTarget,
) -> Result<()> {
    match target {
        ResolvedTarget::Blocked {
            path,
            status,
            message,
            candidates,
        } => {
            state.blocked.push(TreeEditResult {
                path,
                status: status.into(),
                change_id: None,
                message: Some(message),
                candidates,
            });
        }
        ResolvedTarget::CreateNote(note_path) => {
            apply_create_note(overlay, state, ctx, note_path)?;
        }
        ResolvedTarget::ExistingNote(note_path) => {
            apply_existing_note(overlay, state, ctx, note_path)?;
        }
        ResolvedTarget::Section {
            note,
            section_index,
        } => {
            apply_section_target(overlay, state, ctx, note, section_index)?;
        }
        ResolvedTarget::Item { parent, item, kind } => {
            apply_item_target(overlay, state, ctx, parent, item, kind)?;
        }
    }
    Ok(())
}

fn apply_create_note(
    overlay: &mut WorkspaceOverlay,
    state: &mut PlanState,
    ctx: &PatchTargetContext<'_>,
    note_path: WorkspacePath,
) -> Result<()> {
    if ctx.photo.is_some() {
        bail!("attach a photo to an existing note or checklist item");
    }
    if ctx.allow_broken_links() {
        state
            .allowed_broken_link_notes
            .insert(note_path.comparison_key());
    }
    let (fm_props, plugin_props) = partition_properties(&ctx.patch.properties)?;
    for (plugin_id, key, val) in plugin_props {
        state
            .pending_plugin_props
            .push((note_path.clone(), plugin_id, key, val));
    }
    let mut existing_keys = overlay.existing_keys();
    let mut generated = Vec::new();
    render_note_tree(
        &note_path,
        &fm_props,
        ctx.patch.content.as_ref(),
        &mut existing_keys,
        &mut generated,
    )?;
    for (p, text) in generated {
        if ctx.allow_broken_links() {
            state.allowed_broken_link_notes.insert(p.comparison_key());
        }
        overlay.set_text(p, text);
    }
    if let Some(items_to_add) = &ctx.patch.add {
        let rendered = overlay
            .get_text(&note_path)
            .map(str::to_owned)
            .unwrap_or_default();
        let updated = append_items_to_note(overlay, &note_path, &rendered, items_to_add)?;
        overlay.set_text(note_path.clone(), updated);
    }
    if !ctx.patch.add_to.is_empty() {
        state
            .pending_add_to
            .push((note_path, ctx.patch.add_to.clone()));
    }
    Ok(())
}

fn apply_existing_note(
    overlay: &mut WorkspaceOverlay,
    state: &mut PlanState,
    ctx: &PatchTargetContext<'_>,
    note_path: WorkspacePath,
) -> Result<()> {
    if let Some(photo) = ctx.photo {
        if overlay.inline_item_conflicts_with_note(ctx.raw_path) {
            state.blocked.push(TreeEditResult {
                path: overlay.display_path(&note_path),
                status: "ambiguous".into(),
                change_id: None,
                message: Some(
                    "path matches both a note and an inline item; qualify the item path with its checklist section ID (root if unnamed)"
                        .into(),
                ),
                candidates: None,
            });
        } else {
            state.resolved_photo_path = Some(photo.append_to(overlay, &note_path)?);
        }
        return Ok(());
    }
    let current_text = overlay
        .get_text(&note_path)
        .context("resolved existing note missing")?
        .to_owned();
    if ctx.patch.delete == Some(true) {
        if ctx.patch.move_to.is_some() {
            state.blocked.push(TreeEditResult {
                path: overlay.display_path(&note_path),
                status: "conflict".into(),
                change_id: None,
                message: Some("move_to cannot be combined with delete: true".into()),
                candidates: None,
            });
            return Ok(());
        }
        if !ctx.patch.add_to.is_empty() {
            state.blocked.push(TreeEditResult {
                path: overlay.display_path(&note_path),
                status: "conflict".into(),
                change_id: None,
                message: Some("add_to cannot be combined with delete: true".into()),
                candidates: None,
            });
            return Ok(());
        }
        state
            .touched_for_baseline_check
            .push((note_path.clone(), "delete", ctx.skip_read_check()));
        overlay.mark_deleted(&note_path);
        return Ok(());
    }
    if ctx.allow_broken_links() {
        state
            .allowed_broken_link_notes
            .insert(note_path.comparison_key());
    }
    let (fm_props, plugin_props) = partition_properties(&ctx.patch.properties)?;
    let has_note_edits = ctx.patch.content.is_some()
        || ctx.patch.add.is_some()
        || !ctx.patch.replace.is_empty()
        || !fm_props.is_empty();
    let blocked_before = state.blocked.len();
    if has_note_edits
        || (ctx.patch.move_to.is_none() && ctx.patch.add_to.is_empty() && plugin_props.is_empty())
    {
        apply_note_patch(overlay, state, ctx, &note_path, current_text, &fm_props)?;
    }
    let mut final_note_path = note_path.clone();
    if state.blocked.len() == blocked_before {
        if let Some(dst_raw) = &ctx.patch.move_to {
            match stage_move(overlay, &note_path, dst_raw, ctx.patch_force)? {
                Ok(outcome) => {
                    if let Some((_, moved_to)) = outcome
                        .moved_pairs
                        .iter()
                        .find(|(from, _)| from == &note_path)
                    {
                        final_note_path = moved_to.clone();
                    }
                    if ctx.allow_broken_links() {
                        for (_, new_p) in &outcome.moved_pairs {
                            state
                                .allowed_broken_link_notes
                                .insert(new_p.comparison_key());
                        }
                    }
                    if !ctx.patch.add_to.is_empty()
                        && let Some((_, dst_storage)) = outcome.moved_pairs.first()
                    {
                        state
                            .pending_add_to
                            .push((dst_storage.clone(), ctx.patch.add_to.clone()));
                    }
                    state.all_moved_pairs.extend(outcome.moved_pairs);
                }
                Err(err_result) => state.blocked.push(err_result),
            }
        } else if !ctx.patch.add_to.is_empty() {
            state
                .pending_add_to
                .push((note_path, ctx.patch.add_to.clone()));
        }
        if state.blocked.len() == blocked_before {
            for (plugin_id, key, val) in plugin_props {
                state
                    .pending_plugin_props
                    .push((final_note_path.clone(), plugin_id, key, val));
            }
        }
    }
    Ok(())
}

fn apply_section_target(
    overlay: &mut WorkspaceOverlay,
    state: &mut PlanState,
    ctx: &PatchTargetContext<'_>,
    note_path: WorkspacePath,
    section_index: usize,
) -> Result<()> {
    if ctx.photo.is_some() {
        bail!("attach a photo to a note or checklist item, not a section");
    }
    if ctx.patch.move_to.is_some() {
        state.blocked.push(TreeEditResult {
            path: ctx.raw_path.to_owned(),
            status: "conflict".into(),
            change_id: None,
            message: Some("move_to must target an existing note path, not a section".into()),
            candidates: None,
        });
        return Ok(());
    }
    if !ctx.patch.add_to.is_empty() {
        state.blocked.push(TreeEditResult {
            path: ctx.raw_path.to_owned(),
            status: "conflict".into(),
            change_id: None,
            message: Some("add_to must target a note path, not a section".into()),
            candidates: None,
        });
        return Ok(());
    }
    if !ctx.patch.properties.is_empty()
        || ctx.patch.content.is_some()
        || !ctx.patch.replace.is_empty()
        || ctx.patch.checked.is_some()
    {
        state.blocked.push(TreeEditResult {
            path: ctx.raw_path.to_owned(),
            status: "conflict".into(),
            change_id: None,
            message: Some(format!(
                "section target {:?} only supports --add or --delete; \
                 pass note properties/content against the note path instead",
                ctx.raw_path
            )),
            candidates: None,
        });
        return Ok(());
    }
    if ctx.allow_broken_links() {
        state
            .allowed_broken_link_notes
            .insert(note_path.comparison_key());
    }
    let current_text = overlay
        .get_text(&note_path)
        .context("resolved section note missing")?
        .to_owned();
    let outline = DocumentOutline::parse(&note_path, &current_text)?;
    let sec = &outline.sections[section_index];
    let mut lines = outline.lines.clone();
    if ctx.patch.delete == Some(true) {
        let del_start = sec.heading_line.unwrap_or(sec.start_line);
        lines.drain(del_start..sec.end_line);
        overlay.set_text(note_path, join_lines_with_trailing_nl(&lines));
        return Ok(());
    }
    if let Some(items_to_add) = &ctx.patch.add {
        let mut existing_keys = overlay.existing_keys();
        let mut generated_children = Vec::new();
        let mut new_lines = Vec::new();
        for item in items_to_add {
            new_lines.push(materialize_item_input(
                &note_path,
                sec.kind,
                item,
                &mut existing_keys,
                &mut generated_children,
            )?);
        }
        for (offset, l) in new_lines.into_iter().enumerate() {
            lines.insert(sec.end_line + offset, l);
        }
        for (p, text) in generated_children {
            if ctx.allow_broken_links() {
                state.allowed_broken_link_notes.insert(p.comparison_key());
            }
            overlay.set_text(p, text);
        }
        overlay.set_text(note_path, join_lines_with_trailing_nl(&lines));
    }
    Ok(())
}

fn apply_item_target(
    overlay: &mut WorkspaceOverlay,
    state: &mut PlanState,
    ctx: &PatchTargetContext<'_>,
    parent_path: WorkspacePath,
    item: ParsedItem,
    kind: ListKind,
) -> Result<()> {
    if ctx.patch.move_to.is_some() {
        state.blocked.push(TreeEditResult {
            path: ctx.raw_path.to_owned(),
            status: "conflict".into(),
            change_id: None,
            message: Some("move_to must target an existing note path, not a list item".into()),
            candidates: None,
        });
        return Ok(());
    }
    if !ctx.patch.add_to.is_empty() {
        state.blocked.push(TreeEditResult {
            path: ctx.raw_path.to_owned(),
            status: "conflict".into(),
            change_id: None,
            message: Some("add_to must target a note path, not a list item".into()),
            candidates: None,
        });
        return Ok(());
    }
    if ctx.allow_broken_links() {
        state
            .allowed_broken_link_notes
            .insert(parent_path.comparison_key());
    }
    let parent_text = overlay
        .get_text(&parent_path)
        .context("parent note missing")?
        .to_owned();

    // Delete item (and its indented branch + unreferenced companion child file).
    if ctx.patch.delete == Some(true) {
        let resolved_child = item
            .resolved_path
            .as_ref()
            .map(|p| overlay.resolve_linked_child(p));
        let mut lines: Vec<String> = parent_text.lines().map(str::to_owned).collect();
        lines.drain(item.line_index..item.branch_end);
        overlay.set_text(parent_path.clone(), join_lines_with_trailing_nl(&lines));
        if let Some(child_path) = &resolved_child
            && overlay.count_incoming_links(child_path, &parent_path) == 0
        {
            overlay.mark_deleted(child_path);
        }
        return Ok(());
    }

    let new_checked = ctx.patch.checked.or(item.checked);
    let mut lines: Vec<String> = parent_text.lines().map(str::to_owned).collect();
    let indent_prefix: String = lines[item.line_index]
        .chars()
        .take_while(|c| *c == ' ' || *c == '\t')
        .collect();

    let resolved_child = item
        .resolved_path
        .as_ref()
        .map(|p| overlay.resolve_linked_child(p));
    let mut item_ctx = ItemEditContext {
        parent_path,
        item: &item,
        kind,
        new_checked,
        indent_prefix: &indent_prefix,
        lines: &mut lines,
    };
    if let Some(child_path) = &resolved_child {
        apply_linked_child_item(overlay, state, ctx, &mut item_ctx, child_path)?;
    } else if ctx.photo.is_some() || ctx.patch.requires_child_file() {
        promote_inline_item_to_child(overlay, state, ctx, &mut item_ctx)?;
    } else {
        // Pure inline item update (checked).
        item_ctx.lines[item_ctx.item.line_index] = format!(
            "{}{}",
            item_ctx.indent_prefix,
            format_list_item_line(
                item_ctx.kind,
                item_ctx.new_checked,
                &item_ctx.item.title,
                None,
            )
        );
        overlay.set_text(
            item_ctx.parent_path,
            join_lines_with_trailing_nl(item_ctx.lines),
        );
    }
    Ok(())
}

struct ItemEditContext<'a> {
    parent_path: WorkspacePath,
    item: &'a ParsedItem,
    kind: ListKind,
    new_checked: Option<bool>,
    indent_prefix: &'a str,
    lines: &'a mut [String],
}

fn apply_linked_child_item(
    overlay: &mut WorkspaceOverlay,
    state: &mut PlanState,
    ctx: &PatchTargetContext<'_>,
    item_ctx: &mut ItemEditContext<'_>,
    child_path: &WorkspacePath,
) -> Result<()> {
    if ctx.allow_broken_links() {
        state
            .allowed_broken_link_notes
            .insert(child_path.comparison_key());
    }
    if let Some(photo) = ctx.photo {
        state.resolved_photo_path = Some(photo.append_to(overlay, child_path)?);
        return Ok(());
    }
    let (mut fm_props, plugin_props) = partition_properties(&ctx.patch.properties)?;
    for (plugin_id, key, val) in plugin_props {
        state
            .pending_plugin_props
            .push((child_path.clone(), plugin_id, key, val));
    }
    let child_exists =
        child_path != &item_ctx.parent_path && overlay.get_text(child_path).is_some();
    let route_checked_to_child = ctx.patch.checked.is_some()
        && (child_exists
            || ctx.patch.content.is_some()
            || ctx.patch.add.is_some()
            || !ctx.patch.replace.is_empty()
            || !fm_props.is_empty());
    if route_checked_to_child && let Some(target_checked) = ctx.patch.checked {
        if !fm_props
            .keys()
            .any(|k| notes_peer::property_schema::normalize_property_key_str(k) == "checked")
        {
            fm_props.insert("checked".into(), Value::Bool(target_checked));
        }
    }
    let needs_child_edit = ctx.patch.content.is_some()
        || ctx.patch.add.is_some()
        || !ctx.patch.replace.is_empty()
        || !fm_props.is_empty();
    if needs_child_edit {
        let child_text = overlay
            .get_text(child_path)
            .map(str::to_owned)
            .unwrap_or_else(|| write_leading_h1("", &item_ctx.item.title, false));
        apply_note_patch(overlay, state, ctx, child_path, child_text, &fm_props)?;
    }
    if ctx.patch.checked.is_some() && !route_checked_to_child {
        let rel = relative_link_path(&item_ctx.parent_path, child_path);
        item_ctx.lines[item_ctx.item.line_index] = format!(
            "{}{}",
            item_ctx.indent_prefix,
            format_list_item_line(
                item_ctx.kind,
                item_ctx.new_checked,
                &item_ctx.item.title,
                Some(&rel),
            )
        );
        overlay.set_text(
            item_ctx.parent_path.clone(),
            join_lines_with_trailing_nl(item_ctx.lines),
        );
    }
    Ok(())
}

fn promote_inline_item_to_child(
    overlay: &mut WorkspaceOverlay,
    state: &mut PlanState,
    ctx: &PatchTargetContext<'_>,
    item_ctx: &mut ItemEditContext<'_>,
) -> Result<()> {
    if !ctx.patch.replace.is_empty() {
        let target_display = LogicalPath::parse(ctx.raw_path)
            .map(|l| l.as_str().to_owned())
            .unwrap_or_else(|_| ctx.raw_path.to_owned());
        state.blocked.push(TreeEditResult {
            path: target_display,
            status: "conflict".into(),
            change_id: None,
            message: Some("replace cannot target an inline item without a body".into()),
            candidates: None,
        });
        return Ok(());
    }
    let child_title = item_ctx.item.title.as_str();
    let mut existing_keys = overlay.existing_keys();
    let companion_dir = overlay
        .path_resolver()
        .companion_dir_for_storage(&item_ctx.parent_path)
        .to_owned();
    let child_path =
        WorkspacePath::propose_child_path_in_dir(&companion_dir, child_title, &existing_keys)?;
    let (mut fm_props, plugin_props) = partition_properties(&ctx.patch.properties)?;
    for (plugin_id, key, val) in plugin_props {
        state
            .pending_plugin_props
            .push((child_path.clone(), plugin_id, key, val));
    }
    if let Some(checked) = item_ctx.new_checked
        && !fm_props
            .keys()
            .any(|k| notes_peer::property_schema::normalize_property_key_str(k) == "checked")
    {
        fm_props.insert("checked".into(), Value::Bool(checked));
    }
    let mut generated = Vec::new();
    let default_content = ContentInput::Markdown(write_leading_h1("", child_title, false));
    let promoted_content = ctx.patch.content.as_ref().unwrap_or(&default_content);
    render_note_tree(
        &child_path,
        &fm_props,
        Some(promoted_content),
        &mut existing_keys,
        &mut generated,
    )?;
    for (p, text) in generated {
        if ctx.allow_broken_links() {
            state.allowed_broken_link_notes.insert(p.comparison_key());
        }
        overlay.set_text(p, text);
    }
    if let Some(items_to_add) = &ctx.patch.add {
        let child_text = overlay
            .get_text(&child_path)
            .map(str::to_owned)
            .unwrap_or_else(|| write_leading_h1("", child_title, false));
        let updated = append_items_to_note(overlay, &child_path, &child_text, items_to_add)?;
        overlay.set_text(child_path.clone(), updated);
    }
    if let Some(photo) = ctx.photo {
        state.resolved_photo_path = Some(photo.append_to(overlay, &child_path)?);
    }
    let rel = relative_link_path(&item_ctx.parent_path, &child_path);
    item_ctx.lines[item_ctx.item.line_index] = format!(
        "{}{}",
        item_ctx.indent_prefix,
        format_list_item_line(item_ctx.kind, item_ctx.new_checked, child_title, Some(&rel))
    );
    overlay.set_text(
        item_ctx.parent_path.clone(),
        join_lines_with_trailing_nl(item_ctx.lines),
    );
    Ok(())
}

fn partition_properties(
    properties: &BTreeMap<String, Value>,
) -> Result<(BTreeMap<String, Value>, Vec<(String, String, Value)>)> {
    let registry = notes_peer::plugins::PluginRegistry::compiled();
    let mut fm_props = BTreeMap::new();
    let mut plugin_props = Vec::new();
    for (k, v) in properties {
        ensure!(
            !notes_peer::property_schema::is_observed_metadata_key(k)
                && !notes_peer::property_schema::is_plugin_computed_property_key_str(k),
            "property '{k}' is computed and cannot be set"
        );
        if let Some(owner) = registry.property_owner(k) {
            plugin_props.push((owner.to_string(), k.clone(), v.clone()));
        } else {
            fm_props.insert(k.clone(), v.clone());
        }
    }
    Ok((fm_props, plugin_props))
}

fn apply_note_patch(
    overlay: &mut WorkspaceOverlay,
    state: &mut PlanState,
    ctx: &PatchTargetContext<'_>,
    note_path: &WorkspacePath,
    current_text: String,
    fm_props: &BTreeMap<String, Value>,
) -> Result<()> {
    let anchored_offsets = ctx
        .offsets
        .get(&note_path.comparison_key())
        .map(Vec::as_slice);
    let patch = ctx.patch;
    let skip_read_check = ctx.skip_read_check();
    let mut updated = current_text;
    if !patch.replace.is_empty() {
        let fm = parse_validated_frontmatter(&updated)?;
        let mut replacements = Vec::new();
        for (index, replace) in patch.replace.iter().enumerate() {
            let conflict = |status: &str, detail: &str| TreeEditResult {
                path: overlay.display_path(note_path),
                status: status.into(),
                change_id: None,
                message: Some(current_content_message(
                    &format!("Replacement {}: {detail}", index + 1),
                    &updated,
                )),
                candidates: None,
            };
            if replace.old.is_empty() {
                state
                    .blocked
                    .push(conflict("ambiguous", "replace.old must contain text"));
                return Ok(());
            }
            let body = fm.body();
            let start = if let Some(offsets) = anchored_offsets {
                let Some(start) = offsets.get(index).copied().flatten().filter(|&start| {
                    start >= fm.body_start()
                        && updated
                            .get(start..)
                            .is_some_and(|s| s.starts_with(&replace.old))
                }) else {
                    state.blocked.push(conflict(
                        "conflict",
                        "the selected passage changed during the edit preview",
                    ));
                    return Ok(());
                };
                start
            } else {
                let Some(offset) = body.find(&replace.old) else {
                    state.blocked.push(conflict(
                        "conflict",
                        "replace.old text was not found in note body",
                    ));
                    return Ok(());
                };
                let next_char = offset + replace.old.chars().next().unwrap().len_utf8();
                if body[next_char..].contains(&replace.old) {
                    state.blocked.push(conflict(
                        "ambiguous",
                        "replace.old matched multiple times; provide more surrounding context",
                    ));
                    return Ok(());
                }
                fm.body_start() + offset
            };
            let end = start + replace.old.len();
            if replacements
                .iter()
                .any(|r: &LocatedReplacement| r.start < end && start < r.end())
            {
                state.blocked.push(conflict(
                    "conflict",
                    "replacement overlaps an earlier target",
                ));
                return Ok(());
            }
            replacements.push(LocatedReplacement {
                start,
                old: replace.old.clone(),
                new: replace.new.clone(),
            });
        }
        let mut result = updated.clone();
        for r in LocatedReplacement::right_to_left(&replacements) {
            result.replace_range(r.start..r.end(), &r.new);
        }
        ensure_no_leading_frontmatter(&result[fm.body_start()..], fm.has_frontmatter())?;
        updated = result;
        if patch.content.is_none() {
            overlay.replace_text(note_path, updated.clone(), replacements);
        }
    }
    if let Some(new_content) = &patch.content {
        let note_key = note_path.comparison_key();
        if let Some((orig_path, _)) = overlay.moved_from_original(&note_key).cloned() {
            state
                .touched_for_baseline_check
                .push((orig_path, "overwrite", skip_read_check));
        } else if overlay.original_text(&note_key).is_some() {
            state.touched_for_baseline_check.push((
                note_path.clone(),
                "overwrite",
                skip_read_check,
            ));
        }
        let updated =
            parse_validated_frontmatter(&updated)?.changing_argument_properties(fm_props)?;
        let frontmatter = parse_validated_frontmatter(&updated)?;
        let mut existing_keys = overlay.existing_keys();
        let mut generated = Vec::new();
        let body = render_note_body(
            note_path,
            Some(new_content),
            frontmatter.has_frontmatter(),
            &mut existing_keys,
            &mut generated,
        )?;
        for (p, text) in generated {
            overlay.set_text(p, text);
        }
        overlay.set_text(note_path.clone(), frontmatter.replacing_body(&body));
        if let Some(items_to_add) = &patch.add {
            let rendered = overlay
                .get_text(note_path)
                .map(str::to_owned)
                .unwrap_or_default();
            let updated_with_items =
                append_items_to_note(overlay, note_path, &rendered, items_to_add)?;
            overlay.set_text(note_path.clone(), updated_with_items);
        }
        return Ok(());
    }
    if !fm_props.is_empty() {
        let fm = parse_validated_frontmatter(&updated)?;
        updated = fm.changing_argument_properties(fm_props)?;
    }
    if let Some(items_to_add) = &patch.add {
        updated = append_items_to_note(overlay, note_path, &updated, items_to_add)?;
    }
    overlay.set_text(note_path.clone(), updated);
    Ok(())
}

fn append_items_to_note(
    overlay: &mut WorkspaceOverlay,
    note_path: &WorkspacePath,
    note_text: &str,
    items_to_add: &[ItemInput],
) -> Result<String> {
    let outline = DocumentOutline::parse(note_path, note_text)?;
    let mut lines = outline.lines.clone();
    let mut existing_keys = overlay.existing_keys();
    let mut generated_children = Vec::new();
    let (kind, insert_at) =
        if let Some(root) = outline.sections.iter().find(|s| s.heading_line.is_none()) {
            (root.kind, root.end_line)
        } else if let Some(first) = outline.sections.first() {
            (first.kind, first.end_line)
        } else {
            (ListKind::Checkboxes, lines.len())
        };
    let mut new_lines = Vec::new();
    for item in items_to_add {
        new_lines.push(materialize_item_input(
            note_path,
            kind,
            item,
            &mut existing_keys,
            &mut generated_children,
        )?);
    }
    for (offset, l) in new_lines.into_iter().enumerate() {
        lines.insert(insert_at + offset, l);
    }
    for (p, text) in generated_children {
        overlay.set_text(p, text);
    }
    Ok(join_lines_with_trailing_nl(&lines))
}

pub(super) fn join_lines_with_trailing_nl(lines: &[String]) -> String {
    let mut s = lines.join("\n");
    if !s.is_empty() && !s.ends_with('\n') {
        s.push('\n');
    }
    s
}

pub(super) fn current_content_message(reason: &str, markdown: &str) -> String {
    format!(
        "{reason}\nCurrent SHA-256: {}\nCurrent Markdown:\n{markdown}",
        sha256_hex(markdown)
    )
}
