use std::{
    collections::{HashMap, HashSet},
    time::{SystemTime, UNIX_EPOCH},
};

use anyhow::{Context, Result, bail};
use loro::LoroValue;
use notes_peer::{
    LocalNotes,
    checkpoint::{CheckpointStore, FileProjection, RoomCheckpoint},
    history::format_agent_session_message,
    markdown::MarkdownRoot,
    workspace::{CATALOG_ROOM, Catalog},
    workspace_path::{WorkspacePath, slugify_label},
};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::{
    frontmatter::Frontmatter,
    live_edit::{EditSession, MAX_NOTE_BYTES, PathLocks, has_frontmatter_lock, sha256_hex},
    outline::{
        DocumentOutline, ListKind, NodePatch, OrderedPatches, ParsedItem, canonical_tree_path,
        format_list_item_line, materialize_item_input, relative_link_path, render_note_tree,
    },
    workspace_peer::FolderWorkspace,
};

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct TreeEditResult {
    pub path: String,
    pub status: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub change_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub candidates: Option<Vec<String>>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct TreeEditResponse {
    pub results: Vec<TreeEditResult>,
}

impl TreeEditResponse {
    pub fn has_blocked(&self) -> bool {
        self.results.iter().any(|r| {
            !matches!(
                r.status.as_str(),
                "created" | "applied" | "deleted" | "would_create" | "would_apply" | "would_delete"
            )
        })
    }
}

#[derive(Clone, Debug)]
struct StagedNote {
    path: WorkspacePath,
    original: Option<String>,
    current: Option<String>,
    dirty: bool,
}

#[derive(Debug)]
enum ResolvedTarget {
    CreateNote(WorkspacePath),
    ExistingNote(WorkspacePath),
    Section {
        note: WorkspacePath,
        section_index: usize,
    },
    Item {
        parent: WorkspacePath,
        item: ParsedItem,
        kind: ListKind,
    },
    Blocked {
        path: String,
        status: &'static str,
        message: String,
        candidates: Option<Vec<String>>,
    },
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

fn presence_display_name(session: Option<&EditSession>) -> String {
    let title = session
        .and_then(|s| s.title.as_deref())
        .map(str::trim)
        .filter(|t| !t.is_empty());
    match title {
        Some(title) => {
            let clean: String = title.chars().filter(|c| !c.is_control()).take(48).collect();
            if clean.is_empty() {
                "Agent".to_owned()
            } else {
                format!("Agent · {clean}")
            }
        }
        None => "Agent".to_owned(),
    }
}

fn validate_tree_path_segments(raw: &str) -> Result<Vec<String>, &'static str> {
    let trimmed = raw.trim().trim_matches('/');
    if trimmed.is_empty() {
        return Err("forbidden_path");
    }
    let mut segments = Vec::new();
    for seg in trimmed.split('/') {
        if seg.is_empty()
            || seg == "."
            || seg == ".."
            || seg.eq_ignore_ascii_case(".household.json")
            || seg.starts_with('.')
            || seg.contains(|c: char| c.is_control() || r#"\<>:"|?*"#.contains(c))
        {
            return Err("forbidden_path");
        }
        segments.push(seg.to_owned());
    }
    Ok(segments)
}

fn strip_md_suffix(segment: &str) -> &str {
    segment
        .strip_suffix(".md")
        .or_else(|| segment.strip_suffix(".MD"))
        .unwrap_or(segment)
}

struct WorkspaceOverlay {
    notes: HashMap<String, StagedNote>,
}

impl WorkspaceOverlay {
    fn load(store: &CheckpointStore) -> Result<Self> {
        let mut notes = HashMap::new();
        if store.contains(CATALOG_ROOM)? {
            let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
            for entry in catalog.entries() {
                let room = format!("note/{}", entry.document);
                if !store.contains(&room)? {
                    continue;
                }
                let text = store.load(&room)?.document.get_text("content").to_string();
                let key = entry.path.comparison_key();
                notes.insert(
                    key,
                    StagedNote {
                        path: entry.path.clone(),
                        original: Some(text.clone()),
                        current: Some(text),
                        dirty: false,
                    },
                );
            }
        }
        Ok(Self { notes })
    }

    fn existing_keys(&self) -> HashSet<String> {
        self.notes
            .iter()
            .filter(|(_, n)| n.current.is_some())
            .map(|(k, _)| k.clone())
            .collect()
    }

    fn get_text(&self, path: &WorkspacePath) -> Option<&str> {
        self.notes
            .get(&path.comparison_key())
            .and_then(|n| n.current.as_deref())
    }

    fn set_text(&mut self, path: WorkspacePath, text: String) {
        let key = path.comparison_key();
        match self.notes.get_mut(&key) {
            Some(entry) => {
                entry.current = Some(text);
                entry.dirty = true;
            }
            None => {
                self.notes.insert(
                    key,
                    StagedNote {
                        path,
                        original: None,
                        current: Some(text),
                        dirty: true,
                    },
                );
            }
        }
    }

    fn mark_deleted(&mut self, path: &WorkspacePath) {
        if let Some(entry) = self.notes.get_mut(&path.comparison_key()) {
            entry.current = None;
            entry.dirty = true;
        }
    }

    fn find_note_by_segments(&self, segments: &[String]) -> Option<WorkspacePath> {
        if segments.is_empty() {
            return None;
        }
        let mut normalized = segments.to_vec();
        if let Some(last) = normalized.last_mut() {
            *last = format!("{}.md", strip_md_suffix(last));
        }
        let candidate = WorkspacePath::parse(&normalized.join("/")).ok()?;
        self.notes
            .get(&candidate.comparison_key())
            .filter(|n| n.current.is_some())
            .map(|n| n.path.clone())
    }

    fn has_any_note_under_prefix(&self, prefix_segments: &[String]) -> bool {
        let prefix = format!("{}/", prefix_segments.join("/").to_ascii_lowercase());
        self.notes.values().any(|n| {
            n.current.is_some() && n.path.as_str().to_ascii_lowercase().starts_with(&prefix)
        })
    }

    fn count_incoming_links(
        &self,
        target: &WorkspacePath,
        exclude_parent: &WorkspacePath,
    ) -> usize {
        let target_key = target.comparison_key();
        let exclude_key = exclude_parent.comparison_key();
        let mut count = 0usize;
        for (key, note) in &self.notes {
            if key == &exclude_key {
                continue;
            }
            let Some(text) = note.current.as_deref() else {
                continue;
            };
            if let Ok(outline) = DocumentOutline::parse(&note.path, text) {
                for sec in &outline.sections {
                    if items_link_to(&sec.items, &target_key) {
                        count += 1;
                    }
                }
            }
        }
        count
    }

    fn resolve_target(&self, raw_path: &str, patch: &NodePatch) -> ResolvedTarget {
        let segments = match validate_tree_path_segments(raw_path) {
            Ok(s) => s,
            Err(code) => {
                return ResolvedTarget::Blocked {
                    path: raw_path.to_owned(),
                    status: code,
                    message: format!("invalid or forbidden path: {raw_path}"),
                    candidates: None,
                };
            }
        };

        // Find all note prefixes that exist in the workspace.
        let mut note_matches: Vec<(usize, WorkspacePath)> = Vec::new();
        for len in 1..=segments.len() {
            if let Some(note_path) = self.find_note_by_segments(&segments[..len]) {
                note_matches.push((len, note_path));
            }
        }

        // Exact note match?
        if let Some((_, exact_note)) = note_matches.iter().find(|(len, _)| *len == segments.len()) {
            // Check if a shorter parent note ALSO has a matching section/item for this exact path (ambiguity check).
            if note_matches.len() > 1 {
                // Prefer the deeper exact note only if the parent does NOT have an unrelated section colliding with the same name.
                // Note: Option A companion notes live under `<parent>/<slug>.md` AND are linked from `<parent>`, which is expected, not ambiguous.
                return ResolvedTarget::ExistingNote(exact_note.clone());
            }
            return ResolvedTarget::ExistingNote(exact_note.clone());
        }

        // No existing note matches any prefix -> creating a new note (unless delete=true).
        if note_matches.is_empty() {
            if patch.delete == Some(true) {
                return ResolvedTarget::Blocked {
                    path: raw_path.to_owned(),
                    status: "not_found",
                    message: format!("note {raw_path:?} does not exist"),
                    candidates: None,
                };
            }
            let mut normalized = segments.clone();
            if let Some(last) = normalized.last_mut() {
                *last = format!("{}.md", strip_md_suffix(last));
            }
            match WorkspacePath::parse(&normalized.join("/")) {
                Ok(new_path) => return ResolvedTarget::CreateNote(new_path),
                Err(err) => {
                    return ResolvedTarget::Blocked {
                        path: raw_path.to_owned(),
                        status: "forbidden_path",
                        message: err.to_string(),
                        candidates: None,
                    };
                }
            }
        }

        // Walk from the deepest existing note match into its sections & items (and recursively into linked child notes).
        let (matched_len, start_note) = note_matches.last().unwrap().clone();
        let remaining = &segments[matched_len..];

        // Check folder/section ambiguity at the boundary if remaining.len() == 1 and a subfolder exists with same name.
        let boundary_prefix: Vec<String> = segments[..=matched_len].to_vec();
        let has_subfolder = self.has_any_note_under_prefix(&boundary_prefix);

        self.walk_inside_note(raw_path, start_note, remaining, has_subfolder)
    }

    fn walk_inside_note(
        &self,
        raw_path: &str,
        note_path: WorkspacePath,
        remaining: &[String],
        boundary_has_subfolder: bool,
    ) -> ResolvedTarget {
        if remaining.is_empty() {
            return ResolvedTarget::ExistingNote(note_path);
        }
        let Some(text) = self.get_text(&note_path) else {
            return ResolvedTarget::Blocked {
                path: raw_path.to_owned(),
                status: "not_found",
                message: format!("note {} not found", canonical_tree_path(&note_path)),
                candidates: None,
            };
        };
        let outline = match DocumentOutline::parse(&note_path, text) {
            Ok(o) => o,
            Err(err) => {
                return ResolvedTarget::Blocked {
                    path: raw_path.to_owned(),
                    status: "conflict",
                    message: format!("could not parse {}: {err}", canonical_tree_path(&note_path)),
                    candidates: None,
                };
            }
        };

        let seg = strip_md_suffix(&remaining[0]).to_ascii_lowercase();
        let seg_slug = slugify_label(&seg);

        // 1. Try matching a section slug.
        let matching_sections: Vec<usize> = outline
            .sections
            .iter()
            .enumerate()
            .filter(|(_, s)| {
                s.id == seg || s.id == seg_slug || s.base_slug == seg || s.base_slug == seg_slug
            })
            .map(|(idx, _)| idx)
            .collect();

        if !matching_sections.is_empty() {
            if boundary_has_subfolder && remaining.len() == 1 {
                return ResolvedTarget::Blocked {
                    path: raw_path.to_owned(),
                    status: "ambiguous",
                    message: format!(
                        "segment {:?} matches both a subfolder and section in {}",
                        remaining[0],
                        canonical_tree_path(&note_path)
                    ),
                    candidates: Some(vec![
                        format!("{}/{}", canonical_tree_path(&note_path), remaining[0]),
                        format!(
                            "section {} in {}",
                            remaining[0],
                            canonical_tree_path(&note_path)
                        ),
                    ]),
                };
            }
            // Exact ID match vs ambiguous duplicate base slug.
            let exact_sec = matching_sections.iter().copied().find(|&idx| {
                outline.sections[idx].id == seg || outline.sections[idx].id == seg_slug
            });
            let sec_idx = if matching_sections.len() > 1 {
                // If caller passed the bare base slug (e.g. `things-to-buy`) when duplicates exist, fail loudly!
                if matching_sections.iter().all(|&idx| {
                    outline.sections[idx].base_slug == seg
                        || outline.sections[idx].base_slug == seg_slug
                }) && exact_sec
                    .is_some_and(|idx| outline.sections[idx].id == outline.sections[idx].base_slug)
                {
                    let cands: Vec<String> = matching_sections
                        .iter()
                        .map(|&idx| {
                            format!(
                                "{}/{}",
                                canonical_tree_path(&note_path),
                                outline.sections[idx].id
                            )
                        })
                        .collect();
                    return ResolvedTarget::Blocked {
                        path: raw_path.to_owned(),
                        status: "ambiguous",
                        message: format!(
                            "multiple sections match {:?} in {}; specify an explicit suffix",
                            remaining[0],
                            canonical_tree_path(&note_path)
                        ),
                        candidates: Some(cands),
                    };
                }
                exact_sec.unwrap()
            } else {
                matching_sections[0]
            };

            if remaining.len() == 1 {
                return ResolvedTarget::Section {
                    note: note_path,
                    section_index: sec_idx,
                };
            }
            return self.match_item_in_section(
                raw_path,
                note_path,
                &outline,
                sec_idx,
                &remaining[1..],
            );
        }

        // 2. If there is an untitled `root` section, allow addressing its items directly without `/root/`.
        if let Some(root_idx) = outline.sections.iter().position(|s| s.id == "root") {
            let res = self.match_item_in_section(
                raw_path,
                note_path.clone(),
                &outline,
                root_idx,
                remaining,
            );
            if !matches!(
                res,
                ResolvedTarget::Blocked {
                    status: "not_found",
                    ..
                }
            ) {
                return res;
            }
        }

        // 3. Otherwise, allow matching a linked child item across sections if unambiguous (e.g. `groceries/buy-olive-oil/steps/...`).
        let mut cross_matches: Vec<(usize, ParsedItem)> = Vec::new();
        for (sec_idx, sec) in outline.sections.iter().enumerate() {
            for item in &sec.items {
                if item.id == seg || item.id == seg_slug {
                    cross_matches.push((sec_idx, item.clone()));
                }
            }
        }
        if cross_matches.len() == 1 {
            let (sec_idx, item) = cross_matches.remove(0);
            if remaining.len() == 1 {
                return ResolvedTarget::Item {
                    parent: note_path,
                    item,
                    kind: outline.sections[sec_idx].kind,
                };
            }
            if let Some(child_path) = item.resolved_path {
                return self.walk_inside_note(raw_path, child_path, &remaining[1..], false);
            }
        } else if cross_matches.len() > 1 {
            let cands: Vec<String> = cross_matches
                .iter()
                .map(|(sec_idx, item)| {
                    format!(
                        "{}/{}/{}",
                        canonical_tree_path(&note_path),
                        outline.sections[*sec_idx].id,
                        item.id
                    )
                })
                .collect();
            return ResolvedTarget::Blocked {
                path: raw_path.to_owned(),
                status: "ambiguous",
                message: format!("item {:?} matches multiple sections", remaining[0]),
                candidates: Some(cands),
            };
        }

        ResolvedTarget::Blocked {
            path: raw_path.to_owned(),
            status: "not_found",
            message: format!(
                "section or item {:?} not found in {}",
                remaining[0],
                canonical_tree_path(&note_path)
            ),
            candidates: None,
        }
    }

    fn match_item_in_section(
        &self,
        raw_path: &str,
        note_path: WorkspacePath,
        outline: &DocumentOutline,
        sec_idx: usize,
        remaining: &[String],
    ) -> ResolvedTarget {
        let sec = &outline.sections[sec_idx];
        let seg = strip_md_suffix(&remaining[0]).to_ascii_lowercase();
        let seg_slug = slugify_label(&seg);

        let matching: Vec<&ParsedItem> = sec
            .items
            .iter()
            .filter(|it| {
                it.id == seg || it.id == seg_slug || it.base_slug == seg || it.base_slug == seg_slug
            })
            .collect();

        if matching.is_empty() {
            return ResolvedTarget::Blocked {
                path: raw_path.to_owned(),
                status: "not_found",
                message: format!(
                    "item {:?} not found in section {:?} of {}",
                    remaining[0],
                    sec.id,
                    canonical_tree_path(&note_path)
                ),
                candidates: None,
            };
        }

        // Fail loudly if caller passed bare base slug when duplicate items exist in this section.
        let chosen = if matching.len() > 1 {
            let exact_non_base = matching
                .iter()
                .copied()
                .find(|it| (it.id == seg || it.id == seg_slug) && it.id != it.base_slug);
            if let Some(it) = exact_non_base {
                it.clone()
            } else {
                let cands: Vec<String> = matching
                    .iter()
                    .map(|it| format!("{}/{}/{}", canonical_tree_path(&note_path), sec.id, it.id))
                    .collect();
                return ResolvedTarget::Blocked {
                    path: raw_path.to_owned(),
                    status: "ambiguous",
                    message: format!(
                        "multiple items match {:?} in {}/{}; disambiguate or rename",
                        remaining[0],
                        canonical_tree_path(&note_path),
                        sec.id
                    ),
                    candidates: Some(cands),
                };
            }
        } else {
            matching[0].clone()
        };

        if remaining.len() == 1 {
            return ResolvedTarget::Item {
                parent: note_path,
                item: chosen,
                kind: sec.kind,
            };
        }

        // More segments: descend into linked child note OR nested inline children.
        if let Some(child_path) = chosen.resolved_path {
            return self.walk_inside_note(raw_path, child_path, &remaining[1..], false);
        }
        // Try nested inline children.
        if let Some(child_item) = find_nested_child(&chosen.children, &remaining[1..]) {
            return ResolvedTarget::Item {
                parent: note_path,
                item: child_item,
                kind: sec.kind,
            };
        }
        ResolvedTarget::Blocked {
            path: raw_path.to_owned(),
            status: "not_found",
            message: format!(
                "path {:?} could not descend past inline item {:?}",
                raw_path, chosen.id
            ),
            candidates: None,
        }
    }
}

fn find_nested_child(children: &[ParsedItem], remaining: &[String]) -> Option<ParsedItem> {
    if remaining.is_empty() {
        return None;
    }
    let seg = strip_md_suffix(&remaining[0]).to_ascii_lowercase();
    let seg_slug = slugify_label(&seg);
    let matched = children.iter().find(|c| c.id == seg || c.id == seg_slug)?;
    if remaining.len() == 1 {
        Some(matched.clone())
    } else {
        find_nested_child(&matched.children, &remaining[1..])
    }
}

fn items_link_to(items: &[ParsedItem], target_key: &str) -> bool {
    for item in items {
        if item
            .resolved_path
            .as_ref()
            .is_some_and(|p| p.comparison_key() == target_key)
        {
            return true;
        }
        if items_link_to(&item.children, target_key) {
            return true;
        }
    }
    false
}

fn replace_h1_title(markdown: &str, new_title: &str) -> Result<String> {
    let fm = Frontmatter::parse(markdown)?;
    let fm_prefix = if fm.has_frontmatter() {
        let body = fm.body();
        &markdown[..markdown.len() - body.len()]
    } else {
        ""
    };
    let body = fm.body();
    let mut lines: Vec<String> = body.lines().map(str::to_owned).collect();
    let mut replaced = false;
    for line in &mut lines {
        if line.trim().is_empty() {
            continue;
        }
        if line.trim().starts_with("# ") {
            *line = format!("# {}", new_title.trim());
            replaced = true;
        }
        break;
    }
    if !replaced {
        lines.insert(0, format!("# {}", new_title.trim()));
        if lines.len() > 1 && !lines[1].trim().is_empty() {
            lines.insert(1, String::new());
        }
    }
    let mut out = format!("{fm_prefix}{}", lines.join("\n"));
    if !out.ends_with('\n') {
        out.push('\n');
    }
    Ok(out)
}

fn join_lines_with_trailing_nl(lines: &[String]) -> String {
    let mut s = lines.join("\n");
    if !s.is_empty() && !s.ends_with('\n') {
        s.push('\n');
    }
    s
}

/// Applies a path-keyed `OrderedPatches` map atomically to the workspace.
pub async fn apply_tree_edit(
    workspace: &FolderWorkspace,
    peer: &LocalNotes,
    path_locks: &PathLocks,
    patches: OrderedPatches,
    dry_run: bool,
    force: bool,
    session: Option<&EditSession>,
) -> Result<TreeEditResponse> {
    if patches.0.is_empty() {
        bail!("edit patch map cannot be empty");
    }

    // Acquire a coarse planning lock or per-path locks after planning; to prevent races with
    // concurrent `ControlRequest::Read` or other `TreeEdit`s, we serialize planning+commit via
    // a dedicated group-wide write lock key `"__tree_edit__"` plus per-path locks for touched notes.
    let tree_lock = path_locks.for_path("__tree_edit__");
    let _tree_guard = tree_lock.lock().await;

    let display_name = presence_display_name(session);
    let commit_message = session.map(|s| format_agent_session_message(&s.id, s.title.as_deref()));

    // Phase 1: Plan all mutations in-memory against the current checkpoint store.
    let plan_outcome = workspace.with_checkpoint(|store, files| -> Result<PlanResult> {
        let mut overlay = WorkspaceOverlay::load(store)?;
        let mut blocked: Vec<TreeEditResult> = Vec::new();
        let mut touched_for_baseline_check: Vec<(WorkspacePath, &'static str)> = Vec::new();

        for (raw_path, patch) in &patches.0 {
            match overlay.resolve_target(raw_path, patch) {
                ResolvedTarget::Blocked {
                    path,
                    status,
                    message,
                    candidates,
                } => {
                    blocked.push(TreeEditResult {
                        path,
                        status: status.into(),
                        change_id: None,
                        message: Some(message),
                        candidates,
                    });
                }
                ResolvedTarget::CreateNote(note_path) => {
                    let mut existing_keys = overlay.existing_keys();
                    let mut generated = Vec::new();
                    render_note_tree(
                        &note_path,
                        patch.title.as_deref(),
                        &patch.properties,
                        patch.content.as_ref(),
                        &mut existing_keys,
                        &mut generated,
                    )?;
                    for (p, text) in generated {
                        overlay.set_text(p, text);
                    }
                }
                ResolvedTarget::ExistingNote(note_path) => {
                    let current_text = overlay
                        .get_text(&note_path)
                        .context("resolved existing note missing")?
                        .to_owned();
                    if has_frontmatter_lock(&current_text) {
                        blocked.push(TreeEditResult {
                            path: note_path.as_str().to_owned(),
                            status: "locked".into(),
                            change_id: None,
                            message: Some("note has lock: true in frontmatter".into()),
                            candidates: None,
                        });
                        continue;
                    }
                    if patch.delete == Some(true) {
                        touched_for_baseline_check.push((note_path.clone(), "delete"));
                        overlay.mark_deleted(&note_path);
                        continue;
                    }
                    let mut updated = current_text;
                    if let Some(replace) = &patch.replace {
                        let count = updated.matches(&replace.old).count();
                        if count == 0 {
                            blocked.push(TreeEditResult {
                                path: note_path.as_str().to_owned(),
                                status: "conflict".into(),
                                change_id: None,
                                message: Some("replace.old text was not found in note".into()),
                                candidates: None,
                            });
                            continue;
                        }
                        if count > 1 {
                            blocked.push(TreeEditResult {
                                path: note_path.as_str().to_owned(),
                                status: "ambiguous".into(),
                                change_id: None,
                                message: Some(format!(
                                    "replace.old matched {count} times; provide more surrounding context"
                                )),
                                candidates: None,
                            });
                            continue;
                        }
                        updated = updated.replacen(&replace.old, &replace.new, 1);
                    }
                    if let Some(new_content) = &patch.content {
                        touched_for_baseline_check.push((note_path.clone(), "overwrite"));
                        let existing_fm = Frontmatter::parse(&updated)?;
                        let mut merged_props = existing_fm.properties_map()?;
                        for (k, v) in &patch.properties {
                            if v.is_null() {
                                merged_props.remove(k);
                            } else {
                                merged_props.insert(k.clone(), v.clone());
                            }
                        }
                        let existing_title = patch
                            .title
                            .clone()
                            .or_else(|| DocumentOutline::parse(&note_path, &updated).ok().and_then(|o| o.title));
                        let mut existing_keys = overlay.existing_keys();
                        let mut generated = Vec::new();
                        render_note_tree(
                            &note_path,
                            existing_title.as_deref(),
                            &merged_props,
                            Some(new_content),
                            &mut existing_keys,
                            &mut generated,
                        )?;
                        for (p, text) in generated {
                            if p != note_path && overlay.get_text(&p).is_some_and(has_frontmatter_lock) {
                                blocked.push(TreeEditResult {
                                    path: p.as_str().to_owned(),
                                    status: "locked".into(),
                                    change_id: None,
                                    message: Some("child note has lock: true in frontmatter".into()),
                                    candidates: None,
                                });
                                continue;
                            }
                            overlay.set_text(p, text);
                        }
                        continue;
                    }
                    if !patch.properties.is_empty() {
                        let fm = Frontmatter::parse(&updated)?;
                        updated = fm.apply_patches(&patch.properties)?;
                    }
                    if let Some(new_title) = &patch.title {
                        updated = replace_h1_title(&updated, new_title)?;
                    }
                    if let Some(items_to_add) = &patch.add {
                        let outline = DocumentOutline::parse(&note_path, &updated)?;
                        let mut lines = outline.lines.clone();
                        let mut existing_keys = overlay.existing_keys();
                        let mut generated_children = Vec::new();
                        let (kind, insert_at) = if let Some(root) = outline.sections.iter().find(|s| s.id == "root") {
                            (root.kind, root.end_line)
                        } else if let Some(first) = outline.sections.first() {
                            (first.kind, first.end_line)
                        } else {
                            (ListKind::Checkboxes, lines.len())
                        };
                        let mut new_lines = Vec::new();
                        for item in items_to_add {
                            new_lines.push(materialize_item_input(
                                &note_path,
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
                        updated = join_lines_with_trailing_nl(&lines);
                    }
                    overlay.set_text(note_path, updated);
                }
                ResolvedTarget::Section {
                    note: note_path,
                    section_index,
                } => {
                    let current_text = overlay
                        .get_text(&note_path)
                        .context("resolved section note missing")?
                        .to_owned();
                    if has_frontmatter_lock(&current_text) {
                        blocked.push(TreeEditResult {
                            path: note_path.as_str().to_owned(),
                            status: "locked".into(),
                            change_id: None,
                            message: Some("note has lock: true in frontmatter".into()),
                            candidates: None,
                        });
                        continue;
                    }
                    let outline = DocumentOutline::parse(&note_path, &current_text)?;
                    let sec = &outline.sections[section_index];
                    let mut lines = outline.lines.clone();
                    if patch.delete == Some(true) {
                        let del_start = sec.heading_line.unwrap_or(sec.start_line);
                        lines.drain(del_start..sec.end_line);
                        overlay.set_text(note_path, join_lines_with_trailing_nl(&lines));
                        continue;
                    }
                    if let Some(items_to_add) = &patch.add {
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
                            overlay.set_text(p, text);
                        }
                        overlay.set_text(note_path, join_lines_with_trailing_nl(&lines));
                    }
                }
                ResolvedTarget::Item {
                    parent: parent_path,
                    item,
                    kind,
                } => {
                    let parent_text = overlay
                        .get_text(&parent_path)
                        .context("parent note missing")?
                        .to_owned();
                    if has_frontmatter_lock(&parent_text) {
                        blocked.push(TreeEditResult {
                            path: parent_path.as_str().to_owned(),
                            status: "locked".into(),
                            change_id: None,
                            message: Some("parent note has lock: true in frontmatter".into()),
                            candidates: None,
                        });
                        continue;
                    }

                    // Delete item (and its indented branch + unreferenced companion child file).
                    if patch.delete == Some(true) {
                        if let Some(child_path) = &item.resolved_path
                            && overlay.get_text(child_path).is_some_and(has_frontmatter_lock)
                        {
                            blocked.push(TreeEditResult {
                                path: child_path.as_str().to_owned(),
                                status: "locked".into(),
                                change_id: None,
                                message: Some("linked child note has lock: true in frontmatter".into()),
                                candidates: None,
                            });
                            continue;
                        }
                        let mut lines: Vec<String> = parent_text.lines().map(str::to_owned).collect();
                        lines.drain(item.line_index..item.branch_end);
                        overlay.set_text(parent_path.clone(), join_lines_with_trailing_nl(&lines));
                        if let Some(child_path) = &item.resolved_path
                            && overlay.count_incoming_links(child_path, &parent_path) == 0
                        {
                            overlay.mark_deleted(child_path);
                        }
                        continue;
                    }

                    let new_checked = patch.checked.or(item.checked);
                    let mut lines: Vec<String> = parent_text.lines().map(str::to_owned).collect();
                    let indent_prefix: String = lines[item.line_index]
                        .chars()
                        .take_while(|c| *c == ' ' || *c == '\t')
                        .collect();

                    // Case 1: Item is already backed by a linked Option A child note.
                    if let Some(child_path) = &item.resolved_path {
                        let needs_child_edit = patch.title.is_some()
                            || patch.content.is_some()
                            || patch.add.is_some()
                            || patch.replace.is_some()
                            || !patch.properties.is_empty();
                        if needs_child_edit {
                            let child_text = overlay
                                .get_text(child_path)
                                .map(str::to_owned)
                                .unwrap_or_else(|| format!("# {}\n", item.title));
                            if has_frontmatter_lock(&child_text) {
                                blocked.push(TreeEditResult {
                                    path: child_path.as_str().to_owned(),
                                    status: "locked".into(),
                                    change_id: None,
                                    message: Some("linked child note has lock: true in frontmatter".into()),
                                    candidates: None,
                                });
                                continue;
                            }
                            let mut updated_child = child_text;
                            if let Some(replace) = &patch.replace {
                                let count = updated_child.matches(&replace.old).count();
                                if count != 1 {
                                    blocked.push(TreeEditResult {
                                        path: child_path.as_str().to_owned(),
                                        status: if count == 0 { "conflict" } else { "ambiguous" }.into(),
                                        change_id: None,
                                        message: Some(format!("replace.old matched {count} times")),
                                        candidates: None,
                                    });
                                    continue;
                                }
                                updated_child = updated_child.replacen(&replace.old, &replace.new, 1);
                            }
                            if let Some(new_content) = &patch.content {
                                let existing_fm = Frontmatter::parse(&updated_child)?;
                                let mut merged_props = existing_fm.properties_map()?;
                                for (k, v) in &patch.properties {
                                    if v.is_null() {
                                        merged_props.remove(k);
                                    } else {
                                        merged_props.insert(k.clone(), v.clone());
                                    }
                                }
                                let title_to_use = patch
                                    .title
                                    .clone()
                                    .or_else(|| DocumentOutline::parse(child_path, &updated_child).ok().and_then(|o| o.title))
                                    .unwrap_or_else(|| item.title.clone());
                                let mut existing_keys = overlay.existing_keys();
                                let mut generated = Vec::new();
                                render_note_tree(
                                    child_path,
                                    Some(&title_to_use),
                                    &merged_props,
                                    Some(new_content),
                                    &mut existing_keys,
                                    &mut generated,
                                )?;
                                for (p, text) in generated {
                                    overlay.set_text(p, text);
                                }
                            } else {
                                if !patch.properties.is_empty() {
                                    let fm = Frontmatter::parse(&updated_child)?;
                                    updated_child = fm.apply_patches(&patch.properties)?;
                                }
                                if let Some(new_title) = &patch.title {
                                    updated_child = replace_h1_title(&updated_child, new_title)?;
                                }
                                overlay.set_text(child_path.clone(), updated_child);
                            }
                        }
                        if patch.checked.is_some() {
                            let rel = relative_link_path(&parent_path, child_path);
                            lines[item.line_index] = format!(
                                "{indent_prefix}{}",
                                format_list_item_line(kind, new_checked, &item.title, Some(&rel))
                            );
                            overlay.set_text(parent_path, join_lines_with_trailing_nl(&lines));
                        }
                    } else if patch.requires_child_file() {
                        // Case 2: Transparent promotion of an inline item to an Option A child note!
                        let child_title = patch.title.as_deref().unwrap_or(&item.title);
                        let mut existing_keys = overlay.existing_keys();
                        let child_path = parent_path.propose_child_path(child_title, &existing_keys)?;
                        let mut generated = Vec::new();
                        render_note_tree(
                            &child_path,
                            Some(child_title),
                            &patch.properties,
                            patch.content.as_ref(),
                            &mut existing_keys,
                            &mut generated,
                        )?;
                        for (p, text) in generated {
                            overlay.set_text(p, text);
                        }
                        let rel = relative_link_path(&parent_path, &child_path);
                        lines[item.line_index] = format!(
                            "{indent_prefix}{}",
                            format_list_item_line(kind, new_checked, child_title, Some(&rel))
                        );
                        overlay.set_text(parent_path, join_lines_with_trailing_nl(&lines));
                    } else {
                        // Case 3: Pure inline item update (checked / title).
                        let new_title = patch.title.as_deref().unwrap_or(&item.title);
                        lines[item.line_index] = format!(
                            "{indent_prefix}{}",
                            format_list_item_line(kind, new_checked, new_title, None)
                        );
                        overlay.set_text(parent_path, join_lines_with_trailing_nl(&lines));
                    }
                }
            }
        }

        // Check SQLite session baselines for whole-note overwrites/deletes (unless --force).
        if !force {
            for (note_path, op_kind) in &touched_for_baseline_check {
                let original_text = overlay
                    .notes
                    .get(&note_path.comparison_key())
                    .and_then(|n| n.original.as_deref())
                    .unwrap_or("");
                let current_hash = sha256_hex(original_text);
                let baseline = match session {
                    Some(sess) => store.load_session_baseline(&sess.id, &note_path.comparison_key())?,
                    None => None,
                };
                match baseline {
                    Some(recorded) if recorded == current_hash => {}
                    Some(_) => {
                        blocked.push(TreeEditResult {
                            path: note_path.as_str().to_owned(),
                            status: "conflict".into(),
                            change_id: None,
                            message: Some(format!(
                                "note changed since last read; run `spiti read {}` before {op_kind}",
                                canonical_tree_path(note_path)
                            )),
                            candidates: None,
                        });
                    }
                    None => {
                        blocked.push(TreeEditResult {
                            path: note_path.as_str().to_owned(),
                            status: "conflict".into(),
                            change_id: None,
                            message: Some(format!(
                                "whole-note {op_kind} requires a prior `spiti read {}` in this session (or pass --force)",
                                canonical_tree_path(note_path)
                            )),
                            candidates: None,
                        });
                    }
                }
            }
        }

        if !blocked.is_empty() {
            return Ok(PlanResult::Blocked(blocked));
        }

        // Collect all dirty notes in deterministic path order and validate size + projection freshness.
        let mut dirty_notes: Vec<StagedNote> = overlay
            .notes
            .into_values()
            .filter(|n| n.dirty && n.original != n.current)
            .collect();
        dirty_notes.sort_by(|a, b| a.path.as_str().cmp(b.path.as_str()));

        for note in &dirty_notes {
            if let Some(text) = &note.current
                && text.len() > MAX_NOTE_BYTES
            {
                return Ok(PlanResult::Blocked(vec![TreeEditResult {
                    path: note.path.as_str().to_owned(),
                    status: "conflict".into(),
                    change_id: None,
                    message: Some("note exceeds 8 MiB size limit".into()),
                    candidates: None,
                }]));
            }
            // Enforce `require_projection: true` on existing notes so unreconciled disk edits are never silently lost.
            if note.original.is_some()
                && let Err(msg) = check_projection_fresh(store, files, &note.path)?
            {
                return Ok(PlanResult::Blocked(vec![TreeEditResult {
                    path: note.path.as_str().to_owned(),
                    status: "conflict".into(),
                    change_id: None,
                    message: Some(msg),
                    candidates: None,
                }]));
            }
        }

        if dry_run {
            let results = dirty_notes
                .iter()
                .map(|n| {
                    let status = match (&n.original, &n.current) {
                        (None, Some(_)) => "would_create",
                        (Some(_), Some(_)) => "would_apply",
                        (Some(_), None) => "would_delete",
                        (None, None) => "would_apply",
                    };
                    TreeEditResult {
                        path: n.path.as_str().to_owned(),
                        status: status.into(),
                        change_id: None,
                        message: None,
                        candidates: None,
                    }
                })
                .collect();
            return Ok(PlanResult::DryRun(results));
        }

        // Atomic commit inside the single CheckpointStore lock & SQLite transaction.
        let results = commit_dirty_notes_atomic(
            store,
            files,
            &dirty_notes,
            commit_message.as_deref(),
            session.map(|s| s.id.as_str()),
        )?;
        Ok(PlanResult::Committed {
            results,
            primary_path: dirty_notes.first().map(|n| n.path.as_str().to_owned()),
        })
    })?;

    match plan_outcome {
        PlanResult::Blocked(results) => Ok(TreeEditResponse { results }),
        PlanResult::DryRun(results) => Ok(TreeEditResponse { results }),
        PlanResult::Committed {
            results,
            primary_path,
        } => {
            if let Some(p) = primary_path {
                peer.set_open_note(Some(p), display_name, true, Some(0), Some(0));
                peer.set_open_note(None, String::new(), false, None, None);
            }
            peer.nudge_sync();
            Ok(TreeEditResponse { results })
        }
    }
}

enum PlanResult {
    Blocked(Vec<TreeEditResult>),
    DryRun(Vec<TreeEditResult>),
    Committed {
        results: Vec<TreeEditResult>,
        primary_path: Option<String>,
    },
}

fn check_projection_fresh(
    store: &CheckpointStore,
    files: &MarkdownRoot,
    path: &WorkspacePath,
) -> Result<Result<(), String>> {
    if !store.contains(CATALOG_ROOM)? {
        return Ok(Ok(()));
    }
    let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
    let claims = catalog.claims();
    let Some(entries) = claims.get(&path.comparison_key()) else {
        return Ok(Ok(()));
    };
    let room = format!("note/{}", entries[0].document);
    if let Some(proj) = store.projection(&room)?
        && let Some(expected_hex) = proj.expected.as_deref()
    {
        if let Some(disk_text) = files.read(path)? {
            let actual_hex = blake3::hash(disk_text.as_bytes()).to_hex().to_string();
            if actual_hex != expected_hex {
                return Ok(Err(
                    "the managed Markdown file changed on disk before reconciliation".into(),
                ));
            }
        }
    }
    Ok(Ok(()))
}

fn commit_dirty_notes_atomic(
    store: &mut CheckpointStore,
    files: &MarkdownRoot,
    dirty_notes: &[StagedNote],
    commit_message: Option<&str>,
    session_id: Option<&str>,
) -> Result<Vec<TreeEditResult>> {
    if dirty_notes.is_empty() {
        return Ok(Vec::new());
    }
    let ts = now_ms();
    let catalog_doc = store.load(CATALOG_ROOM)?;
    let catalog = Catalog::load(&catalog_doc.document)?;
    let claims = catalog.claims();

    let mut owned_checkpoints: Vec<(String, RoomCheckpoint)> = Vec::new();
    let mut projections: Vec<FileProjection> = Vec::new();
    let mut results: Vec<TreeEditResult> = Vec::new();
    let mut disk_writes: Vec<(WorkspacePath, Uuid, Option<blake3::Hash>, Option<String>)> =
        Vec::new();

    for note in dirty_notes {
        let existing_doc_id = claims
            .get(&note.path.comparison_key())
            .and_then(|entries| entries.first())
            .map(|e| e.document);

        match &note.current {
            Some(new_text) => {
                let (doc_id, is_create) = match existing_doc_id {
                    Some(id) => (id, false),
                    None => {
                        let id = Uuid::new_v4();
                        catalog.insert(&catalog_doc.document, id, &note.path)?;
                        (id, true)
                    }
                };
                let room = format!("note/{doc_id}");
                let prev_expected = store
                    .projection(&room)?
                    .and_then(|p| p.expected)
                    .and_then(|hex| blake3::Hash::from_hex(&hex).ok());
                let note_cp = store.load(&room)?;
                let text_container = note_cp.document.get_text("content");
                let existing_text = text_container.to_string();
                if existing_text != *new_text {
                    text_container.update(new_text, Default::default())?;
                }
                let meta = note_cp.document.get_map("note");
                meta.insert("updated_at_ms", LoroValue::I64(ts))?;
                if let Some(msg) = commit_message {
                    note_cp.document.set_next_commit_message(msg);
                }
                note_cp.document.commit();
                let change_id = note_cp
                    .document
                    .oplog_frontiers()
                    .iter()
                    .next()
                    .map(|id| format!("{}:{}", id.peer, id.counter));

                let job_id = Uuid::new_v4();
                let expected_hash = blake3::hash(new_text.as_bytes()).to_hex().to_string();
                projections.push(FileProjection {
                    room: room.clone(),
                    path: note.path.as_str().to_owned(),
                    job: job_id,
                    expected: Some(expected_hash),
                    expected_version: note_cp.document.oplog_vv().encode(),
                    pending: false,
                });
                owned_checkpoints.push((room, note_cp));
                disk_writes.push((
                    note.path.clone(),
                    job_id,
                    prev_expected,
                    Some(new_text.clone()),
                ));
                results.push(TreeEditResult {
                    path: note.path.as_str().to_owned(),
                    status: if is_create { "created" } else { "applied" }.into(),
                    change_id,
                    message: None,
                    candidates: None,
                });
            }
            None => {
                if let Some(doc_id) = existing_doc_id {
                    catalog.delete(&catalog_doc.document, doc_id)?;
                    let room = format!("note/{doc_id}");
                    let prev_expected = store
                        .projection(&room)?
                        .and_then(|p| p.expected)
                        .and_then(|hex| blake3::Hash::from_hex(&hex).ok());
                    let job_id = Uuid::new_v4();
                    projections.push(FileProjection {
                        room,
                        path: note.path.as_str().to_owned(),
                        job: job_id,
                        expected: None,
                        expected_version: Vec::new(),
                        pending: false,
                    });
                    disk_writes.push((note.path.clone(), job_id, prev_expected, None));
                    results.push(TreeEditResult {
                        path: note.path.as_str().to_owned(),
                        status: "deleted".into(),
                        change_id: None,
                        message: None,
                        candidates: None,
                    });
                }
            }
        }
    }

    if let Some(msg) = commit_message {
        catalog_doc.document.set_next_commit_message(msg);
    }
    catalog_doc.document.commit();

    // Commit catalog + all touched note checkpoints + all file projections in ONE SQLite transaction!
    let mut cp_refs: Vec<(&str, &RoomCheckpoint)> = Vec::with_capacity(owned_checkpoints.len() + 1);
    cp_refs.push((CATALOG_ROOM, &catalog_doc));
    for (room, cp) in &owned_checkpoints {
        cp_refs.push((room.as_str(), cp));
    }
    store.save_with_projections(&cp_refs, &projections)?;

    // Write/remove files on disk to match the committed projections.
    for (path, job_id, prev_expected, content) in &disk_writes {
        match content {
            Some(text) => {
                let _ = files.project(*job_id, path, *prev_expected, text);
            }
            None => {
                if let Some(expected) = prev_expected {
                    let _ = files.remove_if_unmodified(path, *expected);
                }
            }
        }
    }

    // Advance session read baselines for all written/deleted notes so follow-up edits don't self-conflict.
    if let Some(sid) = session_id {
        for note in dirty_notes {
            match &note.current {
                Some(text) => {
                    let _ = store.record_session_baseline(
                        sid,
                        &note.path.comparison_key(),
                        &sha256_hex(text),
                        ts,
                    );
                }
                None => {
                    let _ = store.delete_session_baseline(sid, &note.path.comparison_key());
                }
            }
        }
    }

    Ok(results)
}
