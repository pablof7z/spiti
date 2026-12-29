use notes_peer::{
    logical_path::{LogicalPath, ResolvedWrite},
    workspace_path::{WorkspacePath, slugify_label},
};

use crate::{
    cli_path::{missing_note_error, resolve_for_write_checked},
    force::ForceFlags,
    outline::{DocumentOutline, ListKind, NodePatch, ParsedItem, canonical_tree_path},
};

use super::overlay::WorkspaceOverlay;

#[derive(Debug)]
pub(super) enum ResolvedTarget {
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

fn join_tree_path(note_path: &WorkspacePath, suffix: &str) -> String {
    let base = canonical_tree_path(note_path);
    if base == "/" {
        format!("/{suffix}")
    } else {
        format!("{base}/{suffix}")
    }
}

fn strip_md_suffix(segment: &str) -> &str {
    segment
        .strip_suffix(".md")
        .or_else(|| segment.strip_suffix(".MD"))
        .unwrap_or(segment)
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

impl WorkspaceOverlay {
    pub(super) fn resolve_target(
        &self,
        raw_path: &str,
        patch: &NodePatch,
        force: &ForceFlags,
    ) -> ResolvedTarget {
        let logical = match LogicalPath::parse(raw_path) {
            Ok(lp) => lp,
            Err(err) => {
                return ResolvedTarget::Blocked {
                    path: raw_path.trim().to_owned(),
                    status: "forbidden_path",
                    message: format!("invalid or forbidden path: {raw_path} ({err})"),
                    candidates: None,
                };
            }
        };
        let display_raw = logical.as_str().to_owned();
        let resolver = self.path_resolver();

        // Direct storage match first so explicit `/dir/README` targets stay addressable even if
        // `/dir` was deleted earlier in the same atomic batch.
        let direct_storage = logical.storage_path_for_create().ok();
        if let Some(direct) = &direct_storage
            && self.get_text(direct).is_some()
        {
            return ResolvedTarget::ExistingNote(direct.clone());
        }
        // Solo-README alias match, unless that README was newly placed earlier in this batch
        // (preventing `/rev/README` followed by `/rev` from silently clobbering `/rev/README`).
        if let Some(existing) = resolver.resolve_existing(&logical)
            && self.get_text(&existing).is_some()
            && !self.was_newly_placed(&existing)
        {
            return ResolvedTarget::ExistingNote(existing);
        }

        // Workspace root (`/`): forest namespace, not an editable note.
        if logical.is_root() {
            return ResolvedTarget::Blocked {
                path: "/".to_owned(),
                status: "forbidden_path",
                message: "workspace root \"/\" is a forest namespace, not a note; target a page such as \"/home\"".into(),
                candidates: None,
            };
        }

        let segments: Vec<String> = logical.inner().split('/').map(ToOwned::to_owned).collect();

        // Collect ancestor notes that could host sections/items along this tree path.
        // PathResolver guarantees deterministic precedence (path1.md over path1/README.md).
        let mut ancestor_matches: Vec<(usize, WorkspacePath)> = Vec::new();
        if let Some(root_readme) = resolver.resolve_existing(&LogicalPath::root()) {
            ancestor_matches.push((0, root_readme));
        }
        for len in 1..segments.len() {
            if let Ok(prefix_lp) = LogicalPath::parse(&segments[..len].join("/"))
                && let Some(note_path) = resolver.resolve_existing(&prefix_lp)
            {
                ancestor_matches.push((len, note_path));
            }
        }

        if let Some((matched_len, start_note)) = ancestor_matches.pop() {
            let remaining = &segments[matched_len..];
            let has_subfolder = if matched_len == 0 {
                self.has_any_note_under_prefix(&segments[..1])
            } else {
                self.has_any_note_under_prefix(&segments[..=matched_len])
            };
            let walk = self.walk_inside_note(&display_raw, start_note, remaining, has_subfolder);
            match walk {
                ResolvedTarget::Blocked {
                    status: "not_found",
                    ..
                } if patch.can_create_note() => {}
                other => return other,
            }
        }

        // Creating a new note (unless delete=true).
        if patch.delete == Some(true) {
            let hint = resolver.suggest_hint_for_missing(&logical);
            return ResolvedTarget::Blocked {
                path: display_raw,
                status: "not_found",
                message: missing_note_error(&logical, hint.as_ref()),
                candidates: None,
            };
        }
        match resolve_for_write_checked(raw_path, &resolver, force) {
            Ok((_, ResolvedWrite::Create(new_path))) => ResolvedTarget::CreateNote(new_path),
            Ok((_, ResolvedWrite::Existing(existing)))
                if self.was_newly_placed(&existing)
                    && direct_storage.as_ref() != Some(&existing) =>
            {
                match direct_storage {
                    Some(new_path) => ResolvedTarget::CreateNote(new_path),
                    None => ResolvedTarget::ExistingNote(existing),
                }
            }
            Ok((_, ResolvedWrite::Existing(existing))) => ResolvedTarget::ExistingNote(existing),
            Err(err) => ResolvedTarget::Blocked {
                path: display_raw,
                status: "forbidden_path",
                message: err.to_string(),
                candidates: None,
            },
        }
    }

    pub(super) fn inline_item_conflicts_with_note(&self, raw_path: &str) -> bool {
        let Ok(logical) = LogicalPath::parse(raw_path) else {
            return false;
        };
        let (parent, item) = logical
            .inner()
            .rsplit_once('/')
            .unwrap_or(("", logical.inner()));
        let Ok(parent) = LogicalPath::parse(&format!("/{parent}")) else {
            return false;
        };
        let resolver = self.path_resolver();
        let Some(parent) = resolver.resolve_existing(&parent) else {
            return false;
        };
        matches!(
            self.walk_inside_note(raw_path, parent, &[item.to_owned()], false),
            ResolvedTarget::Item { item, .. } if item.resolved_path.is_none()
        )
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
                message: format!("note {} not found", self.display_path(&note_path)),
                candidates: None,
            };
        };
        let resolver = self.path_resolver();
        let outline = match DocumentOutline::parse_with_resolver(&note_path, text, Some(&resolver))
        {
            Ok(o) => o,
            Err(err) => {
                return ResolvedTarget::Blocked {
                    path: raw_path.to_owned(),
                    status: "conflict",
                    message: format!("could not parse {}: {err}", self.display_path(&note_path)),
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
                        self.display_path(&note_path)
                    ),
                    candidates: Some(vec![
                        self.join_path(&note_path, &remaining[0]),
                        format!(
                            "section {} in {}",
                            remaining[0],
                            self.display_path(&note_path)
                        ),
                    ]),
                };
            }
            let exact_sec = matching_sections.iter().copied().find(|&idx| {
                outline.sections[idx].id == seg || outline.sections[idx].id == seg_slug
            });
            let sec_idx = if matching_sections.len() > 1 {
                if matching_sections.iter().all(|&idx| {
                    outline.sections[idx].base_slug == seg
                        || outline.sections[idx].base_slug == seg_slug
                }) && exact_sec
                    .is_some_and(|idx| outline.sections[idx].id == outline.sections[idx].base_slug)
                {
                    let cands: Vec<String> = matching_sections
                        .iter()
                        .map(|&idx| self.join_path(&note_path, &outline.sections[idx].id))
                        .collect();
                    return ResolvedTarget::Blocked {
                        path: raw_path.to_owned(),
                        status: "ambiguous",
                        message: format!(
                            "multiple sections match {:?} in {}; specify an explicit suffix",
                            remaining[0],
                            self.display_path(&note_path)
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

        // 2. If there is an untitled root section, allow addressing its items directly without `/root/`.
        if let Some(root_idx) = outline
            .sections
            .iter()
            .position(|s| s.heading_line.is_none())
        {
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

        // 3. Otherwise, allow matching a linked child item across sections if unambiguous.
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
                let actual = self.resolve_linked_child(&child_path);
                return self.walk_inside_note(raw_path, actual, &remaining[1..], false);
            }
        } else if cross_matches.len() > 1 {
            let cands: Vec<String> = cross_matches
                .iter()
                .map(|(sec_idx, item)| {
                    join_tree_path(
                        &note_path,
                        &format!("{}/{}", outline.sections[*sec_idx].id, item.id),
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
                self.display_path(&note_path)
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
                    self.display_path(&note_path)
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
                    .map(|it| self.join_path(&note_path, &format!("{}/{}", sec.id, it.id)))
                    .collect();
                return ResolvedTarget::Blocked {
                    path: raw_path.to_owned(),
                    status: "ambiguous",
                    message: format!(
                        "multiple items match {:?} in {}; disambiguate or rename",
                        remaining[0],
                        self.join_path(&note_path, &sec.id)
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
            let actual = self.resolve_linked_child(&child_path);
            return self.walk_inside_note(raw_path, actual, &remaining[1..], false);
        }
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
