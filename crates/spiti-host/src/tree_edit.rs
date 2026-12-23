use serde_json::Value;
use std::collections::{BTreeMap, HashMap, HashSet};

use anyhow::{Context, Result, bail, ensure};
use notes_peer::{
    LocalNotes,
    checkpoint::CheckpointStore,
    logical_path::{
        LogicalPath, PathResolver, ResolvedWrite, WorkspaceLinkTarget, format_markdown_destination,
    },
    markdown::{parse_validated_frontmatter, write_leading_h1},
    presence::PresenceActivity,
    workspace::{CATALOG_ROOM, Catalog},
    workspace_path::{AssetPath, WorkspacePath, slugify_label},
};
use serde::{Deserialize, Serialize};

use crate::{
    cli_path::{missing_note_error, resolve_existing_with_hint, resolve_for_write_checked},
    force::{ForceFlags, ForceOption},
    link_rewrite::{extract_internal_links, image_insertion_offset, rewrite_links_for_move},
    outline::{
        ContentInput, DocumentOutline, ItemInput, ListKind, NodePatch, OrderedPatches, ParsedItem,
        canonical_tree_path, canonical_tree_path_with_resolver, ensure_no_leading_frontmatter,
        format_list_item_line, materialize_item_input, relative_link_path, relative_posix_path,
        render_note_body, render_note_tree,
    },
    workspace_peer::FolderWorkspace,
    write_tx::{
        EditSession, ExpandedStagedWrite, NoteEdit, NoteSplice, StagedWrite, commit_staged_writes,
        expand_staged_writes_with_checked_sync, sha256_hex, validate_staged_writes,
    },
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
                "created"
                    | "applied"
                    | "deleted"
                    | "moved"
                    | "would_create"
                    | "would_apply"
                    | "would_delete"
                    | "would_move"
            )
        })
    }
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct MovedEntry {
    pub from: String,
    pub to: String,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct MoveResponse {
    pub dry_run: bool,
    pub moved: Vec<MovedEntry>,
    pub rewritten_links: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub blocked: Vec<TreeEditResult>,
}

impl MoveResponse {
    pub fn has_blocked(&self) -> bool {
        !self.blocked.is_empty()
    }
}

#[derive(Clone, Debug)]
struct StagedNote {
    original_path: Option<WorkspacePath>,
    path: WorkspacePath,
    original: Option<String>,
    current: Option<String>,
    dirty: bool,
    edits: Vec<NoteEdit>,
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

const CLI_EXTERNAL_PRESENCE_TTL_SECS: u64 = 5;

pub(crate) fn publish_session_external_presence(
    peer: &LocalNotes,
    path: &str,
    session: Option<&EditSession>,
) {
    let Some(session) = session.filter(|s| s.id != crate::hooks::HOOK_LOOPBACK_SESSION_ID) else {
        return;
    };
    let actor = session.display_actor();
    let _ = peer.publish_external_presence(
        path.to_owned(),
        actor.system,
        actor.id,
        actor.handle,
        PresenceActivity::Editing,
        CLI_EXTERNAL_PRESENCE_TTL_SECS,
    );
}

fn join_tree_path(note_path: &WorkspacePath, suffix: &str) -> String {
    let base = canonical_tree_path(note_path);
    if base == "/" {
        format!("/{suffix}")
    } else {
        format!("{base}/{suffix}")
    }
}

fn is_note_creation_patch(patch: &NodePatch) -> bool {
    patch.delete != Some(true)
        && patch.move_to.is_none()
        && patch.checked.is_none()
        && patch.replace.is_none()
        && patch.add.is_none()
        && (patch.content.is_some() || !patch.properties.is_empty())
}

fn strip_md_suffix(segment: &str) -> &str {
    segment
        .strip_suffix(".md")
        .or_else(|| segment.strip_suffix(".MD"))
        .unwrap_or(segment)
}

struct WorkspaceOverlay {
    notes: HashMap<String, StagedNote>,
    moved_destinations: HashSet<String>,
    moved_from_original: HashMap<String, (WorkspacePath, String)>,
    live_assets: Vec<(AssetPath, String)>,
    moved_assets: Vec<(AssetPath, AssetPath)>,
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
                        original_path: Some(entry.path.clone()),
                        path: entry.path.clone(),
                        original: Some(text.clone()),
                        current: Some(text),
                        dirty: false,
                        edits: Vec::new(),
                    },
                );
            }
        }
        let mut live_assets = Vec::new();
        if store.contains(notes_peer::workspace::ASSETS_ROOM)? {
            let assets_catalog = notes_peer::workspace::AssetsCatalog::load(
                &store.load(notes_peer::workspace::ASSETS_ROOM)?.document,
            )?;
            for entry in assets_catalog.entries() {
                live_assets.push((
                    entry.path.clone(),
                    blake3::Hash::from_bytes(entry.blake3_hash)
                        .to_hex()
                        .to_string(),
                ));
            }
        }
        Ok(Self {
            notes,
            moved_destinations: HashSet::new(),
            moved_from_original: HashMap::new(),
            live_assets,
            moved_assets: Vec::new(),
        })
    }

    fn path_resolver(&self) -> PathResolver {
        let active: Vec<WorkspacePath> = self
            .notes
            .values()
            .filter(|n| n.current.is_some())
            .map(|n| n.path.clone())
            .collect();
        PathResolver::new(&active)
    }

    fn post_edit_live_assets(&self) -> HashMap<String, AssetPath> {
        let moved: HashMap<String, AssetPath> = self
            .moved_assets
            .iter()
            .map(|(old, new)| (old.comparison_key(), new.clone()))
            .collect();
        self.live_assets
            .iter()
            .map(|(p, _)| {
                let current = moved.get(&p.comparison_key()).unwrap_or(p);
                (current.comparison_key(), current.clone())
            })
            .collect()
    }

    fn display_path(&self, path: &WorkspacePath) -> String {
        self.path_resolver()
            .logical_for_storage(path)
            .as_str()
            .to_owned()
    }

    fn join_path(&self, note_path: &WorkspacePath, suffix: &str) -> String {
        let base = self.display_path(note_path);
        if base == "/" {
            format!("/{suffix}")
        } else {
            format!("{base}/{suffix}")
        }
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
                entry.path = path;
                if !entry.edits.is_empty() && entry.current.as_deref() != Some(&text) {
                    entry.edits.push(NoteEdit::Markdown(text.clone()));
                }
                entry.current = Some(text);
                entry.dirty = true;
            }
            None => {
                self.notes.insert(
                    key,
                    StagedNote {
                        original_path: None,
                        path,
                        original: None,
                        current: Some(text),
                        dirty: true,
                        edits: Vec::new(),
                    },
                );
            }
        }
    }

    fn replace_text(&mut self, path: &WorkspacePath, text: String, splices: Vec<NoteSplice>) {
        let entry = self
            .notes
            .get_mut(&path.comparison_key())
            .expect("validated existing note");
        if entry.edits.is_empty()
            && entry.current != entry.original
            && let Some(previous) = &entry.current
        {
            entry.edits.push(NoteEdit::Markdown(previous.clone()));
        }
        entry
            .edits
            .extend(splices.into_iter().map(NoteEdit::Splice));
        entry.current = Some(text);
        entry.dirty = true;
    }

    fn mark_deleted(&mut self, path: &WorkspacePath) {
        if let Some(entry) = self.notes.get_mut(&path.comparison_key()) {
            entry.current = None;
            entry.edits.clear();
            entry.dirty = true;
        }
    }

    fn resolve_linked_child(&self, candidate: &WorkspacePath) -> WorkspacePath {
        if self.get_text(candidate).is_some() {
            return candidate.clone();
        }
        let resolver = self.path_resolver();
        if let Ok(lp) = LogicalPath::parse(&candidate.companion_dir())
            && let Some(existing) = resolver.resolve_existing(&lp)
        {
            return existing;
        }
        candidate.clone()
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

    fn resolve_target(
        &self,
        raw_path: &str,
        patch: &NodePatch,
        force: &ForceFlags,
        initial_resolver: &PathResolver,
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

        // Exact existing note match: check pre-existing catalog via `initial_resolver` first
        // (so creating `/rev/README` earlier in the same batch does not hijack `/rev`), then
        // check exact `storage_path_for_create()` for notes newly created earlier in this batch.
        if let Some(existing) = initial_resolver.resolve_existing(&logical)
            && self.get_text(&existing).is_some()
        {
            return ResolvedTarget::ExistingNote(existing);
        }
        if let Ok(direct_storage) = logical.storage_path_for_create()
            && self.get_text(&direct_storage).is_some()
        {
            return ResolvedTarget::ExistingNote(direct_storage);
        }
        if let Some(moved_storage) = resolver.resolve_existing(&logical)
            && self
                .moved_destinations
                .contains(&moved_storage.comparison_key())
            && self.get_text(&moved_storage).is_some()
        {
            return ResolvedTarget::ExistingNote(moved_storage);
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
                ResolvedTarget::Section { .. } if is_note_creation_patch(patch) => {}
                ResolvedTarget::Blocked {
                    status: "not_found",
                    ..
                } if is_note_creation_patch(patch) => {}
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
        // Validate against `initial_resolver` for README-collision checks so creating `/rev/README`
        // earlier in the same batch still allows creating `/rev` (`rev.md`).
        match resolve_for_write_checked(raw_path, initial_resolver, force) {
            Ok((_, ResolvedWrite::Create(new_path))) => ResolvedTarget::CreateNote(new_path),
            Ok((_, ResolvedWrite::Existing(existing))) => ResolvedTarget::ExistingNote(existing),
            Err(err) => ResolvedTarget::Blocked {
                path: display_raw,
                status: "forbidden_path",
                message: err.to_string(),
                candidates: None,
            },
        }
    }

    fn inline_item_conflicts_with_note(&self, raw_path: &str, resolver: &PathResolver) -> bool {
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

fn join_lines_with_trailing_nl(lines: &[String]) -> String {
    let mut s = lines.join("\n");
    if !s.is_empty() && !s.ends_with('\n') {
        s.push('\n');
    }
    s
}

struct PhotoAttachment {
    filename: String,
    path: std::sync::Mutex<Option<AssetPath>>,
    bytes: Vec<u8>,
    alt: String,
}

impl PhotoAttachment {
    fn new(bytes: Vec<u8>, alt: &str) -> Result<Self> {
        anyhow::ensure!(!bytes.is_empty(), "photo must not be empty");
        let extension = if bytes.starts_with(&[0xff, 0xd8, 0xff])
            && bytes.len() > 25
            && bytes.ends_with(&[0xff, 0xd9])
        {
            "jpg"
        } else if bytes.starts_with(b"\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR")
            && bytes.len() > 45
            && bytes.ends_with(b"\x00\x00\x00\x00IEND\xae\x42\x60\x82")
        {
            "png"
        } else if bytes.starts_with(b"RIFF")
            && bytes.get(8..12) == Some(b"WEBP")
            && bytes.len() > 20
            && u32::from_le_bytes(bytes[4..8].try_into()?) as usize == bytes.len() - 8
        {
            "webp"
        } else if bytes.len() > 32
            && bytes.get(4..8) == Some(b"ftyp")
            && matches!(
                bytes.get(8..12),
                Some(b"heic" | b"heix" | b"hevc" | b"hevx" | b"mif1")
            )
            && u32::from_be_bytes(bytes[..4].try_into()?) as usize <= bytes.len() - 8
        {
            "heic"
        } else {
            bail!("photo must be a complete JPEG, PNG, WebP or HEIC file");
        };
        let alt = alt.split_whitespace().collect::<Vec<_>>().join(" ");
        anyhow::ensure!(
            !alt.is_empty() && alt.len() <= 512,
            "provide 1–512 bytes of photo description"
        );
        // The note image codec recognizes single-line alt text without square brackets.
        let alt = alt.replace('[', "(").replace(']', ")");
        let slug = notes_peer::workspace_path::slugify_label(&alt);
        let filename = format!("{slug}.{extension}");
        Ok(Self {
            filename,
            path: std::sync::Mutex::new(None),
            bytes,
            alt,
        })
    }

    fn resolved_path(&self) -> Option<AssetPath> {
        self.path.lock().ok().and_then(|g| g.clone())
    }

    fn append_to(&self, overlay: &mut WorkspaceOverlay, note: &WorkspacePath) -> Result<()> {
        let companion_dir = overlay.path_resolver().companion_dir_for_storage(note);
        let hash_hex = blake3::hash(&self.bytes).to_hex().to_string();
        let existing_pairs: Vec<(String, String)> = overlay
            .live_assets
            .iter()
            .map(|(p, h)| (p.as_str().to_owned(), h.clone()))
            .collect();
        let asset_path =
            AssetPath::propose_in_dir(&companion_dir, &self.filename, &existing_pairs, &hash_hex)?;
        if !overlay
            .live_assets
            .iter()
            .any(|(p, _)| p.comparison_key() == asset_path.comparison_key())
        {
            overlay.live_assets.push((asset_path.clone(), hash_hex));
        }
        if let Ok(mut guard) = self.path.lock() {
            *guard = Some(asset_path.clone());
        }
        let text = overlay
            .get_text(note)
            .context("attachment note is missing")?;
        let relative = relative_posix_path(note.as_str(), asset_path.as_str());
        let formatted_dest = notes_peer::logical_path::format_markdown_destination(&relative);
        if let Some(offset) = image_insertion_offset(text, &relative) {
            let (before, after) = text.split_at(offset);
            let updated = format!(
                "{}\n\n![{}]({formatted_dest})\n\n{after}",
                before.trim_end_matches(['\r', '\n']),
                self.alt,
            );
            overlay.set_text(
                note.clone(),
                updated.trim_end_matches('\n').to_owned() + "\n",
            );
        }
        Ok(())
    }
}

pub async fn attach_photo(
    workspace: &FolderWorkspace,
    peer: &LocalNotes,
    edit_lock: &tokio::sync::Mutex<()>,
    path: String,
    bytes: Vec<u8>,
    alt: &str,
    session: Option<&EditSession>,
) -> Result<TreeEditResponse> {
    let photo = PhotoAttachment::new(bytes, alt)?;
    apply_tree_changes(
        workspace,
        peer,
        edit_lock,
        OrderedPatches(vec![(path, NodePatch::default())]),
        false,
        &ForceFlags::default(),
        session,
        None,
        Some(&photo),
    )
    .await
}

/// Applies a path-keyed `OrderedPatches` map atomically to the workspace.
pub async fn apply_tree_edit(
    workspace: &FolderWorkspace,
    peer: &LocalNotes,
    edit_lock: &tokio::sync::Mutex<()>,
    patches: OrderedPatches,
    dry_run: bool,
    force: &ForceFlags,
    session: Option<&EditSession>,
    baseline_session_id: Option<&str>,
) -> Result<TreeEditResponse> {
    apply_tree_changes(
        workspace,
        peer,
        edit_lock,
        patches,
        dry_run,
        force,
        session,
        baseline_session_id,
        None,
    )
    .await
}

#[allow(clippy::too_many_arguments)]
async fn apply_tree_changes(
    workspace: &FolderWorkspace,
    peer: &LocalNotes,
    edit_lock: &tokio::sync::Mutex<()>,
    patches: OrderedPatches,
    dry_run: bool,
    force: &ForceFlags,
    session: Option<&EditSession>,
    baseline_session_id: Option<&str>,
    photo: Option<&PhotoAttachment>,
) -> Result<TreeEditResponse> {
    if patches.0.is_empty() {
        bail!("edit patch map cannot be empty");
    }

    let mut edit_guard = edit_lock.lock().await;

    let commit_message = session.map(EditSession::commit_message);
    let effective_baseline_session_id = baseline_session_id
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .or_else(|| session.map(|s| s.id.trim()).filter(|s| !s.is_empty()));

    // Phase 1: Plan all mutations in-memory against the current checkpoint store.
    let plan = |pending: &[PendingPreview]| {
        workspace.with_checkpoint(|store, files| -> Result<PlanResult> {
        let mut overlay = WorkspaceOverlay::load(store)?;
        let initial_resolver = overlay.path_resolver();
        let mut blocked: Vec<TreeEditResult> = Vec::new();
        let mut touched_for_baseline_check: Vec<(WorkspacePath, &'static str, bool)> = Vec::new();
        let mut pending_add_to: Vec<(WorkspacePath, Vec<String>)> = Vec::new();
        let mut all_moved_pairs: Vec<(WorkspacePath, WorkspacePath)> = Vec::new();
        let mut pending_plugin_props: Vec<(WorkspacePath, String, String, Value)> = Vec::new();
        let mut forced_checked_targets: Vec<(WorkspacePath, bool)> = Vec::new();
        let mut allowed_broken_link_notes: HashSet<String> = HashSet::new();

        for (raw_path, patch) in &patches.0 {
            let patch_force = force.union(&patch.force);
            let skip_read_check = patch_force.has(ForceOption::SkipReadCheck);
            let allow_broken_links = patch_force.has(ForceOption::AllowBrokenLinks);
            let snapshot_before: Option<HashMap<String, Option<String>>> = if allow_broken_links {
                Some(
                    overlay
                        .notes
                        .iter()
                        .map(|(k, n)| (k.clone(), n.current.clone()))
                        .collect(),
                )
            } else {
                None
            };
            match overlay.resolve_target(raw_path, patch, &patch_force, &initial_resolver) {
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
                    if photo.is_some() {
                        bail!("attach a photo to an existing note or checklist item");
                    }
                    if allow_broken_links {
                        allowed_broken_link_notes.insert(note_path.comparison_key());
                    }
                    let (fm_props, plugin_props) = partition_properties(&patch.properties)?;
                    for (plugin_id, key, val) in plugin_props {
                        pending_plugin_props.push((note_path.clone(), plugin_id, key, val));
                    }
                    let mut existing_keys = overlay.existing_keys();
                    let mut generated = Vec::new();
                    render_note_tree(
                        &note_path,
                        &fm_props,
                        patch.content.as_ref(),
                        &mut existing_keys,
                        &mut generated,
                    )?;
                    for (p, text) in generated {
                        if allow_broken_links {
                            allowed_broken_link_notes.insert(p.comparison_key());
                        }
                        overlay.set_text(p, text);
                    }
                    if let Some(items_to_add) = &patch.add {
                        let rendered = overlay
                            .get_text(&note_path)
                            .map(str::to_owned)
                            .unwrap_or_default();
                        let updated =
                            append_items_to_note(&mut overlay, &note_path, &rendered, items_to_add)?;
                        overlay.set_text(note_path.clone(), updated);
                    }
                    if !patch.add_to.is_empty() {
                        pending_add_to.push((note_path, patch.add_to.clone()));
                    }
                }
                ResolvedTarget::ExistingNote(note_path) => {
                    if let Some(photo) = photo {
                        if overlay.inline_item_conflicts_with_note(raw_path, &initial_resolver) {
                            blocked.push(TreeEditResult {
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
                            photo.append_to(&mut overlay, &note_path)?;
                        }
                        continue;
                    }
                    let current_text = overlay
                        .get_text(&note_path)
                        .context("resolved existing note missing")?
                        .to_owned();
                    if patch.delete == Some(true) {
                        if patch.move_to.is_some() {
                            blocked.push(TreeEditResult {
                                path: overlay.display_path(&note_path),
                                status: "conflict".into(),
                                change_id: None,
                                message: Some(
                                    "move_to cannot be combined with delete: true".into(),
                                ),
                                candidates: None,
                            });
                            continue;
                        }
                        if !patch.add_to.is_empty() {
                            blocked.push(TreeEditResult {
                                path: overlay.display_path(&note_path),
                                status: "conflict".into(),
                                change_id: None,
                                message: Some(
                                    "add_to cannot be combined with delete: true".into(),
                                ),
                                candidates: None,
                            });
                            continue;
                        }
                        touched_for_baseline_check.push((
                            note_path.clone(),
                            "delete",
                            skip_read_check,
                        ));
                        overlay.mark_deleted(&note_path);
                        continue;
                    }
                    if allow_broken_links {
                        allowed_broken_link_notes.insert(note_path.comparison_key());
                    }
                    let (fm_props, plugin_props) = partition_properties(&patch.properties)?;
                    let has_note_edits = patch.content.is_some()
                        || patch.add.is_some()
                        || patch.replace.is_some()
                        || !fm_props.is_empty();
                    let blocked_before = blocked.len();
                    if has_note_edits
                        || (patch.move_to.is_none()
                            && patch.add_to.is_empty()
                            && plugin_props.is_empty())
                    {
                        apply_note_patch(
                            &mut overlay,
                            &note_path,
                            current_text,
                            patch,
                            &fm_props,
                            skip_read_check,
                            &mut touched_for_baseline_check,
                            &mut blocked,
                        )?;
                    }
                    let mut final_note_path = note_path.clone();
                    if blocked.len() == blocked_before {
                        if let Some(dst_raw) = &patch.move_to {
                            match stage_move(&mut overlay, &note_path, dst_raw, &patch_force)? {
                                Ok(outcome) => {
                                    if let Some((_, moved_to)) = outcome
                                        .moved_pairs
                                        .iter()
                                        .find(|(from, _)| from == &note_path)
                                    {
                                        final_note_path = moved_to.clone();
                                    }
                                    if allow_broken_links {
                                        for (_, new_p) in &outcome.moved_pairs {
                                            allowed_broken_link_notes
                                                .insert(new_p.comparison_key());
                                        }
                                    }
                                    if !patch.add_to.is_empty()
                                        && let Some((_, dst_storage)) = outcome.moved_pairs.first()
                                    {
                                        pending_add_to
                                            .push((dst_storage.clone(), patch.add_to.clone()));
                                    }
                                    all_moved_pairs.extend(outcome.moved_pairs);
                                }
                                Err(err_result) => blocked.push(err_result),
                            }
                        } else if !patch.add_to.is_empty() {
                            pending_add_to.push((note_path, patch.add_to.clone()));
                        }
                        if blocked.len() == blocked_before {
                            for (plugin_id, key, val) in plugin_props {
                                pending_plugin_props.push((
                                    final_note_path.clone(),
                                    plugin_id,
                                    key,
                                    val,
                                ));
                            }
                        }
                    }
                }
                ResolvedTarget::Section {
                    note: note_path,
                    section_index,
                } => {
                    if photo.is_some() {
                        bail!("attach a photo to a note or checklist item, not a section");
                    }
                    if patch.move_to.is_some() {
                        blocked.push(TreeEditResult {
                            path: raw_path.to_owned(),
                            status: "conflict".into(),
                            change_id: None,
                            message: Some(
                                "move_to must target an existing note path, not a section".into(),
                            ),
                            candidates: None,
                        });
                        continue;
                    }
                    if !patch.add_to.is_empty() {
                        blocked.push(TreeEditResult {
                            path: raw_path.to_owned(),
                            status: "conflict".into(),
                            change_id: None,
                            message: Some(
                                "add_to must target a note path, not a section".into(),
                            ),
                            candidates: None,
                        });
                        continue;
                    }
                    if !patch.properties.is_empty()
                        || patch.content.is_some()
                        || patch.replace.is_some()
                        || patch.checked.is_some()
                    {
                        bail!(
                            "section target {raw_path:?} only supports --add or --delete; \
                             pass note properties/content against the note path instead"
                        );
                    }
                    if allow_broken_links {
                        allowed_broken_link_notes.insert(note_path.comparison_key());
                    }
                    let current_text = overlay
                        .get_text(&note_path)
                        .context("resolved section note missing")?
                        .to_owned();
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
                            if allow_broken_links {
                                allowed_broken_link_notes.insert(p.comparison_key());
                            }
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
                    if patch.move_to.is_some() {
                        blocked.push(TreeEditResult {
                            path: raw_path.to_owned(),
                            status: "conflict".into(),
                            change_id: None,
                            message: Some(
                                "move_to must target an existing note path, not a list item".into(),
                            ),
                            candidates: None,
                        });
                        continue;
                    }
                    if !patch.add_to.is_empty() {
                        blocked.push(TreeEditResult {
                            path: raw_path.to_owned(),
                            status: "conflict".into(),
                            change_id: None,
                            message: Some(
                                "add_to must target a note path, not a list item".into(),
                            ),
                            candidates: None,
                        });
                        continue;
                    }
                    if allow_broken_links {
                        allowed_broken_link_notes.insert(parent_path.comparison_key());
                    }
                    let parent_text = overlay
                        .get_text(&parent_path)
                        .context("parent note missing")?
                        .to_owned();

                    // Delete item (and its indented branch + unreferenced companion child file).
                    if patch.delete == Some(true) {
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
                        continue;
                    }

                    let new_checked = patch.checked.or(item.checked);
                    let mut lines: Vec<String> = parent_text.lines().map(str::to_owned).collect();
                    let indent_prefix: String = lines[item.line_index]
                        .chars()
                        .take_while(|c| *c == ' ' || *c == '\t')
                        .collect();

                    // Case 1: Item is already backed by a linked Option A child note.
                    let resolved_child = item
                        .resolved_path
                        .as_ref()
                        .map(|p| overlay.resolve_linked_child(p));
                    if let Some(child_path) = &resolved_child {
                        if allow_broken_links {
                            allowed_broken_link_notes.insert(child_path.comparison_key());
                        }
                        if let Some(photo) = photo {
                            photo.append_to(&mut overlay, child_path)?;
                            continue;
                        }
                        let (mut fm_props, plugin_props) = partition_properties(&patch.properties)?;
                        for (plugin_id, key, val) in plugin_props {
                            pending_plugin_props.push((child_path.clone(), plugin_id, key, val));
                        }
                        let child_exists = child_path != &parent_path
                            && overlay.get_text(child_path).is_some();
                        let route_checked_to_child = patch.checked.is_some()
                            && (child_exists
                                || patch.content.is_some()
                                || patch.add.is_some()
                                || patch.replace.is_some()
                                || !fm_props.is_empty());
                        if route_checked_to_child
                            && let Some(target_checked) = patch.checked
                        {
                            if !fm_props.keys().any(|k| {
                                notes_peer::property_schema::normalize_property_key_str(k)
                                    == "checked"
                            }) {
                                fm_props.insert("checked".into(), Value::Bool(target_checked));
                            }
                            forced_checked_targets.push((child_path.clone(), target_checked));
                        }
                        let needs_child_edit = patch.content.is_some()
                            || patch.add.is_some()
                            || patch.replace.is_some()
                            || !fm_props.is_empty();
                        if needs_child_edit {
                            let child_text = overlay
                                .get_text(child_path)
                                .map(str::to_owned)
                                .unwrap_or_else(|| write_leading_h1("", &item.title, false));
                            apply_note_patch(
                                &mut overlay,
                                child_path,
                                child_text,
                                patch,
                                &fm_props,
                                skip_read_check,
                                &mut touched_for_baseline_check,
                                &mut blocked,
                            )?;
                        }
                        if patch.checked.is_some() && !route_checked_to_child {
                            let rel = relative_link_path(&parent_path, child_path);
                            lines[item.line_index] = format!(
                                "{indent_prefix}{}",
                                format_list_item_line(kind, new_checked, &item.title, Some(&rel))
                            );
                            overlay.set_text(parent_path, join_lines_with_trailing_nl(&lines));
                        }
                    } else if photo.is_some() || patch.requires_child_file() {
                        // Case 2: Transparent promotion of an inline item to an Option A child note!
                        if patch.replace.is_some() {
                            let target_display = LogicalPath::parse(raw_path)
                                .map(|l| l.as_str().to_owned())
                                .unwrap_or_else(|_| raw_path.to_owned());
                            blocked.push(TreeEditResult {
                                path: target_display,
                                status: "conflict".into(),
                                change_id: None,
                                message: Some(
                                    "replace cannot target an inline item without a body".into(),
                                ),
                                candidates: None,
                            });
                            continue;
                        }
                        let child_title = item.title.as_str();
                        let mut existing_keys = overlay.existing_keys();
                        let companion_dir = overlay
                            .path_resolver()
                            .companion_dir_for_storage(&parent_path);
                        let child_path = WorkspacePath::propose_child_path_in_dir(
                            &companion_dir,
                            child_title,
                            &existing_keys,
                        )?;
                        let (mut fm_props, plugin_props) = partition_properties(&patch.properties)?;
                        for (plugin_id, key, val) in plugin_props {
                            pending_plugin_props.push((child_path.clone(), plugin_id, key, val));
                        }
                        if new_checked == Some(true)
                            && !fm_props.keys().any(|k| {
                                notes_peer::property_schema::normalize_property_key_str(k)
                                    == "checked"
                            })
                        {
                            fm_props.insert("checked".into(), Value::Bool(true));
                        }
                        let mut generated = Vec::new();
                        let default_content = ContentInput::Markdown(write_leading_h1("", child_title, false));
                        let promoted_content = patch.content.as_ref().unwrap_or(&default_content);
                        render_note_tree(
                            &child_path,
                            &fm_props,
                            Some(promoted_content),
                            &mut existing_keys,
                            &mut generated,
                        )?;
                        for (p, text) in generated {
                            if allow_broken_links {
                                allowed_broken_link_notes.insert(p.comparison_key());
                            }
                            overlay.set_text(p, text);
                        }
                        if let Some(items_to_add) = &patch.add {
                            let child_text = overlay
                                .get_text(&child_path)
                                .map(str::to_owned)
                                .unwrap_or_else(|| write_leading_h1("", child_title, false));
                            let updated = append_items_to_note(
                                &mut overlay,
                                &child_path,
                                &child_text,
                                items_to_add,
                            )?;
                            overlay.set_text(child_path.clone(), updated);
                        }
                        if let Some(photo) = photo {
                            photo.append_to(&mut overlay, &child_path)?;
                        }
                        let rel = relative_link_path(&parent_path, &child_path);
                        lines[item.line_index] = format!(
                            "{indent_prefix}{}",
                            format_list_item_line(kind, new_checked, child_title, Some(&rel))
                        );
                        overlay.set_text(parent_path, join_lines_with_trailing_nl(&lines));
                    } else {
                        // Case 3: Pure inline item update (checked).
                        lines[item.line_index] = format!(
                            "{indent_prefix}{}",
                            format_list_item_line(kind, new_checked, &item.title, None)
                        );
                        overlay.set_text(parent_path, join_lines_with_trailing_nl(&lines));
                    }
                }
            }
            if let Some(before) = snapshot_before {
                for (key, note) in &overlay.notes {
                    if before.get(key) != Some(&note.current) {
                        allowed_broken_link_notes.insert(key.clone());
                    }
                }
            }
        }

        // Apply deferred --add-to links after all notes in the batch exist in the overlay.
        if blocked.is_empty() && !pending_add_to.is_empty() {
            let post_edit_resolver = overlay.path_resolver();
            for (note_path, targets) in pending_add_to {
                let title = note_display_title(&overlay, &note_path, &post_edit_resolver);
                for raw_parent in targets {
                    if let Err(err_result) = add_link_to_target(
                        &mut overlay,
                        &raw_parent,
                        &note_path,
                        &title,
                        &post_edit_resolver,
                    )? {
                        blocked.push(err_result);
                    }
                }
            }
        }

        // Check SQLite session baselines for whole-note overwrites/deletes (unless --force skip-read-check).
        let final_resolver = overlay.path_resolver();
        for (note_path, op_kind, skip_read_check) in &touched_for_baseline_check {
            if *skip_read_check {
                continue;
            }
            let display_note = canonical_tree_path_with_resolver(note_path, &initial_resolver);
            let original_text = overlay
                .notes
                .get(&note_path.comparison_key())
                .and_then(|n| n.original.as_deref())
                .unwrap_or("");
            let current_hash = sha256_hex(original_text);
            let baseline = match effective_baseline_session_id {
                Some(sid) => store.load_session_baseline(sid, &note_path.comparison_key())?,
                None => None,
            };
            match baseline {
                Some(recorded) if recorded == current_hash => {}
                Some(_) => {
                    blocked.push(TreeEditResult {
                        path: display_note.clone(),
                        status: "conflict".into(),
                        change_id: None,
                        message: Some(format!(
                            "note changed since last read; run `spiti read {display_note}` before {op_kind}"
                        )),
                        candidates: None,
                    });
                }
                None => {
                    let msg = if effective_baseline_session_id.is_some() {
                        format!(
                            "whole-note {op_kind} requires a prior `spiti read {display_note}` in this session (or pass --force skip-read-check)"
                        )
                    } else {
                        format!(
                            "whole-note {op_kind} requires a session identity (`SPITI_SESSION_ID` or a supported agent/terminal session) and a prior `spiti read {display_note}` (or pass --force skip-read-check)"
                        )
                    };
                    blocked.push(TreeEditResult {
                        path: display_note,
                        status: "conflict".into(),
                        change_id: None,
                        message: Some(msg),
                        candidates: None,
                    });
                }
            }
        }

        // Verify all newly written internal links resolve to existing notes or assets
        // (unless --force allow-broken-links).
        if blocked.is_empty() && !force.has(ForceOption::AllowBrokenLinks) {
            check_broken_links_in_overlay(
                &overlay,
                &final_resolver,
                &allowed_broken_link_notes,
                &mut blocked,
            );
        }

        if !blocked.is_empty() {
            return Ok(PlanResult::Blocked(blocked));
        }

        // Collect all dirty notes in deterministic path order and validate size + projection freshness.
        let mut dirty_notes: Vec<StagedNote> = overlay
            .notes
            .into_values()
            .filter(|n| {
                n.dirty
                    && (n.original != n.current
                        || n.original_path
                            .as_ref()
                            .is_some_and(|orig| orig != &n.path))
            })
            .collect();
        dirty_notes.sort_by(|a, b| a.path.as_str().cmp(b.path.as_str()));

        let raw_staged = build_staged_writes(&dirty_notes);
        let expanded_writes = expand_staged_writes_with_checked_sync(
            store,
            &raw_staged,
            &forced_checked_targets,
        )?;
        let staged: Vec<StagedWrite<'_>> = expanded_writes
            .iter()
            .map(ExpandedStagedWrite::as_staged_write)
            .collect();

        if let Some(violation) = validate_staged_writes(store, files, &staged)? {
            let resolver = if violation.is_existing {
                &initial_resolver
            } else {
                &final_resolver
            };
            return Ok(PlanResult::Blocked(vec![TreeEditResult {
                path: canonical_tree_path_with_resolver(&violation.path, resolver),
                status: "conflict".into(),
                change_id: None,
                message: Some(violation.message),
                candidates: None,
            }]));
        }

        if dry_run {
            let mut results: Vec<TreeEditResult> = expanded_writes
                .iter()
                .map(|n| {
                    let (status, display) = match (&n.original, &n.current) {
                        (None, Some(_)) => (
                            "would_create",
                            canonical_tree_path_with_resolver(&n.path, &final_resolver),
                        ),
                        (Some(_), Some(_)) => (
                            "would_apply",
                            canonical_tree_path_with_resolver(&n.path, &final_resolver),
                        ),
                        (Some(_), None) => (
                            "would_delete",
                            canonical_tree_path_with_resolver(&n.path, &initial_resolver),
                        ),
                        (None, None) => (
                            "would_apply",
                            canonical_tree_path_with_resolver(&n.path, &final_resolver),
                        ),
                    };
                    TreeEditResult {
                        path: display,
                        status: status.into(),
                        change_id: None,
                        message: None,
                        candidates: None,
                    }
                })
                .collect();
            for (path, _, _, _) in &pending_plugin_props {
                let display = canonical_tree_path_with_resolver(path, &final_resolver);
                if !results.iter().any(|r| r.path == display) {
                    results.push(TreeEditResult {
                        path: display,
                        status: "would_apply".into(),
                        change_id: None,
                        message: None,
                        candidates: None,
                    });
                }
            }
            return Ok(PlanResult::DryRun(results));
        }

        // Atomic commit inside the single CheckpointStore lock & SQLite transaction.
        let resolved_photo_path = photo.and_then(|p| p.resolved_path());
        let attachment = resolved_photo_path
            .as_ref()
            .zip(photo)
            .map(|(path, p)| (path, p.bytes.as_slice()));
        let verified_agent_npub = session
            .and_then(|s| s.agent_proof.as_ref())
            .map(|proof| {
                let now_ms = std::time::SystemTime::now()
                    .duration_since(std::time::UNIX_EPOCH)
                    .map(|d| d.as_millis() as i64)
                    .unwrap_or(0);
                proof.verify(now_ms)
            })
            .transpose()?;
        if let Some(agent) = session.filter(|s| s.id != crate::hooks::HOOK_LOOPBACK_SESSION_ID) {
            if let Some(npub) = &verified_agent_npub {
                crate::write_tx::validate_agent_membership(store, npub)?;
            }
            if let Some(outcome) = check_edit_previews(store, peer, agent, &expanded_writes, pending)? {
                return Ok(outcome);
            }
        }
        let committed = commit_staged_writes(
            store,
            files,
            &staged,
            commit_message.as_deref(),
            effective_baseline_session_id,
            attachment,
            &all_moved_pairs,
            verified_agent_npub.as_deref(),
        )?;
        if !overlay.moved_assets.is_empty() {
            notes_peer::workspace_ops::relocate_assets(store, Some(files), &overlay.moved_assets)?;
        }
        let presence_paths: Vec<String> = committed
            .iter()
            .filter(|w| w.status != "deleted")
            .map(|w| w.path.as_str().to_owned())
            .collect();
        let results = committed
            .into_iter()
            .map(|w| {
                let resolver = if w.status == "deleted" {
                    &initial_resolver
                } else {
                    &final_resolver
                };
                TreeEditResult {
                    path: canonical_tree_path_with_resolver(&w.path, resolver),
                    status: w.status.into(),
                    change_id: w.change_id,
                    message: None,
                    candidates: None,
                }
            })
            .collect();
        let plugin_mutations: Vec<(String, String, String, Value)> = pending_plugin_props
            .into_iter()
            .map(|(path, plugin_id, key, val)| {
                (
                    canonical_tree_path_with_resolver(&path, &final_resolver),
                    plugin_id,
                    key,
                    val,
                )
            })
            .collect();
        Ok(PlanResult::Committed {
            results,
            presence_paths,
            plugin_mutations,
        })
    })
    };
    let outcome = plan(&[])?;
    let plan_outcome = if let PlanResult::Preview(pending) = outcome {
        drop(edit_guard);
        if pending.iter().any(|p| p.lease.observed) {
            // Give the editor time to receive the selection and flush pending input,
            // then leave it selected for a full second. No write lock spans either wait.
            let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(1);
            while pending
                .iter()
                .any(|p| !peer.edit_preview_ready(&p.lease, &p.intent.original))
                && tokio::time::Instant::now() < deadline
            {
                tokio::time::sleep(std::time::Duration::from_millis(40)).await;
            }
            tokio::time::sleep(std::time::Duration::from_secs(1)).await;
        }
        edit_guard = edit_lock.lock().await;
        let result = plan(&pending);
        for preview in &pending {
            peer.finish_edit_preview(&preview.lease);
        }
        result?
    } else {
        outcome
    };
    let _edit_guard = edit_guard;

    match plan_outcome {
        PlanResult::Preview(_) => unreachable!("an announced edit was already replanned"),
        PlanResult::Blocked(results) => Ok(TreeEditResponse { results }),
        PlanResult::DryRun(results) => Ok(TreeEditResponse { results }),
        PlanResult::Committed {
            mut results,
            presence_paths,
            plugin_mutations,
        } => {
            if !plugin_mutations.is_empty() {
                let author = session
                    .map(|s| s.id.clone())
                    .unwrap_or_else(|| "cli".to_string());
                let role = if session.is_some() { "agent" } else { "human" }.to_string();
                for (display_path, plugin_id, key, val) in plugin_mutations {
                    let payload_json = serde_json::json!({ "key": key, "value": val }).to_string();
                    peer.invoke_plugin_note_action(
                        display_path.clone(),
                        plugin_id,
                        "set_property".to_string(),
                        payload_json,
                        author.clone(),
                        role.clone(),
                    )
                    .map_err(|e| anyhow::anyhow!("{e}"))?;
                    if !results.iter().any(|r| r.path == display_path) {
                        results.push(TreeEditResult {
                            path: display_path,
                            status: "applied".into(),
                            change_id: None,
                            message: None,
                            candidates: None,
                        });
                    }
                }
            }
            for p in presence_paths {
                publish_session_external_presence(peer, &p, session);
            }
            peer.notify_local_data_changed();
            peer.nudge_sync();
            Ok(TreeEditResponse { results })
        }
    }
}

fn partition_properties(
    properties: &BTreeMap<String, Value>,
) -> Result<(BTreeMap<String, Value>, Vec<(String, String, Value)>)> {
    let registry = notes_peer::plugins::PluginRegistry::compiled();
    let mut fm_props = BTreeMap::new();
    let mut plugin_props = Vec::new();
    for (k, v) in properties {
        ensure!(
            !notes_peer::property_schema::is_observed_metadata_key(k),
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

#[allow(clippy::too_many_arguments)]
fn apply_note_patch(
    overlay: &mut WorkspaceOverlay,
    note_path: &WorkspacePath,
    current_text: String,
    patch: &NodePatch,
    fm_props: &BTreeMap<String, Value>,
    skip_read_check: bool,
    touched_for_baseline_check: &mut Vec<(WorkspacePath, &'static str, bool)>,
    blocked: &mut Vec<TreeEditResult>,
) -> Result<()> {
    let mut updated = current_text;
    if let Some(replace) = &patch.replace {
        let fm = parse_validated_frontmatter(&updated)?;
        let body = fm.body();
        let body_offset = fm.body_start();
        let count = body.matches(&replace.old).count();
        if count == 0 {
            blocked.push(TreeEditResult {
                path: overlay.display_path(note_path),
                status: "conflict".into(),
                change_id: None,
                message: Some(current_content_message(
                    "replace.old text was not found in note body",
                    &updated,
                )),
                candidates: None,
            });
            return Ok(());
        }
        if count > 1 {
            blocked.push(TreeEditResult {
                path: overlay.display_path(note_path),
                status: "ambiguous".into(),
                change_id: None,
                message: Some(current_content_message(
                    &format!("replace.old matched {count} times; provide more surrounding context"),
                    &updated,
                )),
                candidates: None,
            });
            return Ok(());
        }
        let replaced_body = body.replacen(&replace.old, &replace.new, 1);
        ensure_no_leading_frontmatter(&replaced_body, fm.has_frontmatter())?;
        let offset = body.find(&replace.old).expect("matched one replacement");
        updated = fm.replacing_body_verbatim(&replaced_body);
        if patch.content.is_none() {
            let splices =
                NoteSplice::for_replacement(body_offset + offset, &replace.old, &replace.new);
            overlay.replace_text(note_path, updated.clone(), splices);
        }
    }
    if let Some(new_content) = &patch.content {
        let note_key = note_path.comparison_key();
        if let Some((orig_path, _)) = overlay.moved_from_original.get(&note_key).cloned() {
            touched_for_baseline_check.push((orig_path, "overwrite", skip_read_check));
        } else {
            let is_existing = overlay
                .notes
                .get(&note_key)
                .and_then(|n| n.original.as_ref())
                .is_some();
            if is_existing {
                touched_for_baseline_check.push((note_path.clone(), "overwrite", skip_read_check));
            }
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

fn current_content_message(reason: &str, markdown: &str) -> String {
    format!(
        "{reason}\nCurrent SHA-256: {}\nCurrent Markdown:\n{markdown}",
        sha256_hex(markdown)
    )
}

struct PendingPreview {
    intent: EditIntent,
    lease: notes_peer::presence::EditPreview,
}

struct EditIntent {
    path: String,
    room: String,
    original: String,
    start: u32,
    end: u32,
    first: Option<loro::ID>,
    last: Option<loro::ID>,
    removed: String,
    inserted: String,
}

impl EditIntent {
    fn same_target(&self, other: &Self) -> bool {
        self.first == other.first
            && self.last == other.last
            && self.removed == other.removed
            && self.inserted == other.inserted
    }
}

fn check_edit_previews(
    store: &CheckpointStore,
    peer: &LocalNotes,
    agent: &EditSession,
    writes: &[ExpandedStagedWrite],
    pending: &[PendingPreview],
) -> Result<Option<PlanResult>> {
    let intents = edit_intents(store, writes)?;
    if pending.is_empty() {
        let actor = agent.display_actor();
        let mut previews: Vec<PendingPreview> = Vec::new();
        for intent in intents {
            let lease = match peer.announce_edit(
                intent.room.clone(),
                actor.system.clone(),
                actor.id.clone(),
                actor.handle.clone(),
                intent.start,
                intent.end,
            ) {
                Ok(lease) => lease,
                Err(error) => {
                    for preview in previews {
                        peer.finish_edit_preview(&preview.lease);
                    }
                    return Err(error);
                }
            };
            previews.push(PendingPreview { intent, lease });
        }
        if previews.iter().any(|p| p.lease.observed) {
            return Ok(Some(PlanResult::Preview(previews)));
        }
        for preview in previews {
            peer.finish_edit_preview(&preview.lease);
        }
    } else {
        for preview in pending {
            let current = intents.iter().find(|i| i.room == preview.intent.room);
            let reason = match current {
                Some(i) if i.same_target(&preview.intent) && intents.len() == pending.len() => {
                    if peer.edit_preview_ready(&preview.lease, &i.original) {
                        continue;
                    }
                    "An editor has not confirmed that its current text is saved."
                }
                _ => "The selected passage changed during the edit preview.",
            };
            let latest = store
                .load(&preview.intent.room)?
                .document
                .get_text("content")
                .to_string();
            return Ok(Some(PlanResult::Blocked(vec![TreeEditResult {
                path: preview.intent.path.clone(),
                status: "conflict".into(),
                change_id: None,
                message: Some(current_content_message(reason, &latest)),
                candidates: None,
            }])));
        }
    }
    Ok(None)
}

fn edit_intents(
    store: &CheckpointStore,
    writes: &[ExpandedStagedWrite],
) -> Result<Vec<EditIntent>> {
    let mut intents = Vec::new();
    if !writes
        .iter()
        .any(|w| w.original.is_some() && w.current.is_some())
    {
        return Ok(intents);
    }
    let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
    let claims = catalog.claims();
    for w in writes {
        let (Some(old), Some(new)) = (&w.original, &w.current) else {
            continue;
        };
        let Some(entry) = claims.get(&w.path.comparison_key()).and_then(|v| v.first()) else {
            continue;
        };
        let body = |s: &str| match notes_peer::markdown::editor_frontmatter(s.into()) {
            notes_peer::markdown::EditorFrontmatter::Parsed { body, .. }
            | notes_peer::markdown::EditorFrontmatter::Absent { body, .. } => body,
            _ => s.into(),
        };
        let before = body(old);
        let after = body(new);
        if before == after {
            continue;
        }
        let prefix: usize = before
            .chars()
            .zip(after.chars())
            .take_while(|(a, b)| a == b)
            .map(|(c, _)| c.len_utf8())
            .sum();
        let suffix: usize = before[prefix..]
            .chars()
            .rev()
            .zip(after[prefix..].chars().rev())
            .take_while(|(a, b)| a == b)
            .map(|(c, _)| c.len_utf8())
            .sum();
        let end = before.len() - suffix;
        let base = old.len() - before.len();
        let room = format!("note/{}", entry.document);
        let checkpoint = store.load(&room)?;
        let text = checkpoint.document.get_text("content");
        let from = old[..base + prefix].chars().count();
        let to = old[..base + end].chars().count();
        let anchor = |offset: usize| {
            text.get_cursor(offset, Default::default())
                .and_then(|c| c.id)
        };
        let (first, last) = if from == to {
            (from.checked_sub(1).and_then(anchor), anchor(from))
        } else {
            (anchor(from), anchor(to - 1))
        };
        intents.push(EditIntent {
            path: canonical_tree_path(&w.path),
            room,
            original: old.clone(),
            start: before[..prefix].encode_utf16().count() as u32,
            end: before[..end].encode_utf16().count() as u32,
            first,
            last,
            removed: before[prefix..end].into(),
            inserted: after[prefix..after.len() - suffix].into(),
        });
    }
    Ok(intents)
}

enum PlanResult {
    Preview(Vec<PendingPreview>),
    Blocked(Vec<TreeEditResult>),
    DryRun(Vec<TreeEditResult>),
    Committed {
        results: Vec<TreeEditResult>,
        presence_paths: Vec<String>,
        plugin_mutations: Vec<(String, String, String, Value)>,
    },
}

fn build_staged_writes<'a>(dirty_notes: &'a [StagedNote]) -> Vec<StagedWrite<'a>> {
    let mut staged = Vec::with_capacity(dirty_notes.len());
    for n in dirty_notes {
        if let Some(orig_path) = n.original_path.as_ref()
            && orig_path != &n.path
        {
            // Case-only rename in a single comparison_key slot: emit explicit delete of old
            // casing followed by create of new casing.
            staged.push(StagedWrite {
                path: orig_path,
                original: n.original.as_deref(),
                current: None,
                edits: &[],
            });
            if let Some(curr) = n.current.as_deref() {
                staged.push(StagedWrite {
                    path: &n.path,
                    original: None,
                    current: Some(curr),
                    edits: &[],
                });
            }
        } else {
            staged.push(StagedWrite {
                path: &n.path,
                original: n.original.as_deref(),
                current: n.current.as_deref(),
                edits: &n.edits,
            });
        }
    }
    staged
}

struct StagedMoveOutcome {
    moved_pairs: Vec<(WorkspacePath, WorkspacePath)>,
    rewritten_notes: Vec<WorkspacePath>,
}

fn is_under_dir_prefix(path: &WorkspacePath, dir_prefix_lower: &str) -> bool {
    if dir_prefix_lower.is_empty() {
        return false;
    }
    let lower = path.as_str().to_ascii_lowercase();
    lower.starts_with(dir_prefix_lower)
}

fn note_display_title(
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
    // 1. Check whether the caller omitted a leading `/` for a workspace-root path
    //    (e.g. `[[projects/spiti/work/foo/bar]]` from `projects/spiti/work/foo.md`).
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

    // 2. Check LogicalPath lookup and missing-note hints (e.g. trailing `.md` or `/README`).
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

fn check_broken_links_in_overlay(
    overlay: &WorkspaceOverlay,
    final_resolver: &PathResolver,
    allowed_notes: &HashSet<String>,
    blocked: &mut Vec<TreeEditResult>,
) {
    let live_assets_by_key = overlay.post_edit_live_assets();
    let mut dirty_notes: Vec<&StagedNote> = overlay
        .notes
        .values()
        .filter(|n| {
            n.dirty
                && n.current.is_some()
                && n.original != n.current
                && !allowed_notes.contains(&n.path.comparison_key())
        })
        .collect();
    dirty_notes.sort_by(|a, b| a.path.as_str().cmp(b.path.as_str()));

    for note in dirty_notes {
        let Some(current_text) = note.current.as_deref() else {
            continue;
        };
        let prior_text = note.original.as_deref().or_else(|| {
            overlay
                .moved_from_original
                .get(&note.path.comparison_key())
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

fn add_link_to_target(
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
    let target = overlay.resolve_target(logical.as_str(), &noop, &force, post_move_resolver);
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
            if let Some(root) = outline.sections.iter().find(|s| s.id == "root") {
                (root.kind, root.end_line)
            } else if let Some(first) = outline.sections.first() {
                (first.kind, first.end_line)
            } else {
                (ListKind::Bullets, lines.len())
            }
        }
    };
    let new_line = match kind {
        ListKind::Checkboxes => format!("- [ ] {link_text}"),
        ListKind::Bullets => format!("- {link_text}"),
    };
    lines.insert(insert_at, new_line);
    overlay.set_text(parent_path, join_lines_with_trailing_nl(&lines));
    Ok(Ok(true))
}

fn stage_move(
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
        let mut children: Vec<WorkspacePath> = overlay
            .notes
            .values()
            .filter(|n| {
                n.current.is_some()
                    && n.path.comparison_key() != src_storage.comparison_key()
                    && is_under_dir_prefix(&n.path, &old_companion_prefix)
            })
            .map(|n| n.path.clone())
            .collect();
        children.sort_by(|a, b| a.as_str().cmp(b.as_str()));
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
            // Also guard against logical-path collisions (e.g. moving `a/sub.md` onto `b/sub.md`
            // when `b/sub/README.md` already claims `/b/sub`).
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
        let orig_origin = overlay.notes.get(&old_p.comparison_key()).and_then(|n| {
            n.original
                .as_ref()
                .map(|orig| (old_p.clone(), orig.clone()))
        });
        if old_p.comparison_key() == new_p.comparison_key() {
            // Case-only rename: keep original_path pointing at old_p, update path to new_p.
            if let Some(entry) = overlay.notes.get_mut(&old_p.comparison_key()) {
                entry.path = new_p.clone();
                entry.current = Some(text.clone());
                entry.dirty = true;
            }
        } else {
            overlay.mark_deleted(old_p);
            overlay.set_text(new_p.clone(), text.clone());
            if let Some(origin) = orig_origin {
                overlay
                    .moved_from_original
                    .insert(new_p.comparison_key(), origin);
            }
        }
        overlay.moved_destinations.insert(new_p.comparison_key());
    }

    // 2. Relocate companion assets via shared planner and rewrite links in moved & unmoved notes.
    let post_move_resolver = overlay.path_resolver();
    let live_assets_map: HashMap<String, AssetPath> = overlay
        .live_assets
        .iter()
        .map(|(p, _)| (p.comparison_key(), p.clone()))
        .collect();
    let planned_asset_moves = notes_peer::workspace_ops::plan_companion_asset_moves(
        &moved_pairs,
        overlay.live_assets.iter().map(|(p, _)| p),
        &pre_move_resolver,
        &post_move_resolver,
    );
    let mut moved_assets_map: HashMap<String, AssetPath> = HashMap::new();
    for (old_asset, new_asset) in planned_asset_moves {
        moved_assets_map.insert(old_asset.comparison_key(), new_asset.clone());
        overlay.moved_assets.push((old_asset, new_asset));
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
    let other_notes: Vec<(WorkspacePath, String)> = overlay
        .notes
        .values()
        .filter(|n| n.current.is_some() && !moved_new_keys.contains(&n.path.comparison_key()))
        .map(|n| (n.path.clone(), n.current.clone().unwrap_or_default()))
        .collect();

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

/// Moves a note (and any companion-directory children) atomically, rewriting incoming links
/// across the workspace.
#[allow(clippy::too_many_arguments)]
pub async fn apply_move(
    workspace: &FolderWorkspace,
    peer: &LocalNotes,
    edit_lock: &tokio::sync::Mutex<()>,
    from_raw: &str,
    to_raw: &str,
    dry_run: bool,
    force: &ForceFlags,
    session: Option<&EditSession>,
    baseline_session_id: Option<&str>,
) -> Result<MoveResponse> {
    let _edit_guard = edit_lock.lock().await;

    let commit_message = session.map(EditSession::commit_message);
    let effective_baseline_session_id = baseline_session_id
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .or_else(|| session.map(|s| s.id.trim()).filter(|s| !s.is_empty()));

    let outcome =
        workspace.with_checkpoint(|store, files| -> Result<(MoveResponse, Option<String>)> {
            let mut overlay = WorkspaceOverlay::load(store)?;
            let initial_resolver = overlay.path_resolver();

            let src_storage = match resolve_existing_with_hint(from_raw, &initial_resolver) {
                Ok((_, Some(storage), _)) if overlay.get_text(&storage).is_some() => storage,
                Ok((logical, _, hint)) => {
                    let msg = missing_note_error(&logical, hint.as_ref());
                    return Ok((
                        MoveResponse {
                            dry_run,
                            moved: Vec::new(),
                            rewritten_links: Vec::new(),
                            blocked: vec![TreeEditResult {
                                path: logical.as_str().to_owned(),
                                status: "not_found".into(),
                                change_id: None,
                                message: Some(msg),
                                candidates: None,
                            }],
                        },
                        None,
                    ));
                }
                Err(err) => {
                    return Ok((
                        MoveResponse {
                            dry_run,
                            moved: Vec::new(),
                            rewritten_links: Vec::new(),
                            blocked: vec![TreeEditResult {
                                path: from_raw.trim().to_owned(),
                                status: "not_found".into(),
                                change_id: None,
                                message: Some(err.to_string()),
                                candidates: None,
                            }],
                        },
                        None,
                    ));
                }
            };

            let staged_outcome = match stage_move(&mut overlay, &src_storage, to_raw, force)? {
                Ok(outcome) => outcome,
                Err(blocked) => {
                    return Ok((
                        MoveResponse {
                            dry_run,
                            moved: Vec::new(),
                            rewritten_links: Vec::new(),
                            blocked: vec![blocked],
                        },
                        None,
                    ));
                }
            };

            let final_resolver = overlay.path_resolver();
            let moved_entries: Vec<MovedEntry> = staged_outcome
                .moved_pairs
                .iter()
                .map(|(old_p, new_p)| MovedEntry {
                    from: canonical_tree_path_with_resolver(old_p, &initial_resolver),
                    to: canonical_tree_path_with_resolver(new_p, &final_resolver),
                })
                .collect();
            let rewritten_links: Vec<String> = staged_outcome
                .rewritten_notes
                .iter()
                .map(|p| canonical_tree_path_with_resolver(p, &final_resolver))
                .collect();

            let mut dirty_notes: Vec<StagedNote> = overlay
                .notes
                .into_values()
                .filter(|n| {
                    n.dirty
                        && (n.original != n.current
                            || n.original_path.as_ref().is_some_and(|orig| orig != &n.path))
                })
                .collect();
            dirty_notes.sort_by(|a, b| a.path.as_str().cmp(b.path.as_str()));
            let staged = build_staged_writes(&dirty_notes);

            if let Some(violation) = validate_staged_writes(store, files, &staged)? {
                let resolver = if violation.is_existing {
                    &initial_resolver
                } else {
                    &final_resolver
                };
                return Ok((
                    MoveResponse {
                        dry_run,
                        moved: Vec::new(),
                        rewritten_links: Vec::new(),
                        blocked: vec![TreeEditResult {
                            path: canonical_tree_path_with_resolver(&violation.path, resolver),
                            status: "conflict".into(),
                            change_id: None,
                            message: Some(violation.message),
                            candidates: None,
                        }],
                    },
                    None,
                ));
            }

            if dry_run {
                return Ok((
                    MoveResponse {
                        dry_run: true,
                        moved: moved_entries,
                        rewritten_links,
                        blocked: Vec::new(),
                    },
                    None,
                ));
            }

            let verified_agent_npub = session
                .and_then(|s| s.agent_proof.as_ref())
                .map(|proof| {
                    let now_ms = std::time::SystemTime::now()
                        .duration_since(std::time::UNIX_EPOCH)
                        .map(|d| d.as_millis() as i64)
                        .unwrap_or(0);
                    proof.verify(now_ms)
                })
                .transpose()?;
            let _ = commit_staged_writes(
                store,
                files,
                &staged,
                commit_message.as_deref(),
                effective_baseline_session_id,
                None,
                &staged_outcome.moved_pairs,
                verified_agent_npub.as_deref(),
            )?;
            let primary = staged_outcome
                .moved_pairs
                .first()
                .map(|(_, new_p)| new_p.as_str().to_owned());
            Ok((
                MoveResponse {
                    dry_run: false,
                    moved: moved_entries,
                    rewritten_links,
                    blocked: Vec::new(),
                },
                primary,
            ))
        })?;

    let (response, primary_path) = outcome;
    if !dry_run && !response.has_blocked() {
        if let Some(p) = primary_path {
            publish_session_external_presence(peer, &p, session);
        }
        peer.notify_local_data_changed();
        peer.nudge_sync();
    }
    Ok(response)
}

#[cfg(test)]
mod nostr_agent_tests {
    use super::*;
    use notes_peer::nostr_identity::{NostrKeypair, SignedAgentProof};
    use std::sync::Arc;
    use tempfile::tempdir;

    #[tokio::test]
    async fn observed_agent_replacement_selects_then_rechecks_the_passage() -> Result<()> {
        let dir = tempdir()?;
        let state = dir.path().join("workspace.sqlite");
        let markdown = dir.path().join("markdown");
        std::fs::create_dir_all(&markdown)?;
        let app = LocalNotes::open(state.to_string_lossy().into_owned())?;
        app.create_group_with_nostr(
            "Preview test",
            "Reader",
            &NostrKeypair::generate().nsec(),
            true,
        )?;
        let (store, host) = LocalNotes::attach_live_peer(&state, None).unwrap();
        let ws = FolderWorkspace::from_shared_store(store, &state, &markdown)?;
        let lock = tokio::sync::Mutex::new(());
        let force = ForceFlags::default();
        let agent = EditSession {
            id: "agent-a".into(),
            title: Some("Agent A".into()),
            actor: None,
            agent_proof: None,
        };
        let path = "test.md";
        let patch = |patch| OrderedPatches(vec![("/test".into(), patch)]);
        let replace = |old: &str, new: &str| {
            patch(NodePatch {
                replace: Some(crate::outline::ReplaceSpec {
                    old: old.into(),
                    new: new.into(),
                }),
                ..Default::default()
            })
        };
        let created = apply_tree_edit(
            &ws,
            &host,
            &lock,
            patch(NodePatch {
                content: Some(ContentInput::Markdown("# Test\n🍋 red boat\n".into())),
                ..Default::default()
            }),
            false,
            &force,
            None,
            None,
        )
        .await?;
        assert!(!created.has_blocked());
        app.set_open_note(Some(path.into()), "Reader".into(), false, None, None);
        for (old, new, human_old, human_new, conflict) in [
            ("red", "green", "boat", "ship", false),
            ("green", "white", "green", "blue", true),
        ] {
            let snapshots = || app.note_edit_snapshot(path.into()).unwrap().markdown;
            let original = snapshots();
            let position = original[..original.find(old).unwrap()]
                .encode_utf16()
                .count() as u32;
            let write = apply_tree_edit(
                &ws,
                &host,
                &lock,
                replace(old, new),
                false,
                &force,
                Some(&agent),
                None,
            );
            let viewer = async {
                tokio::time::timeout(std::time::Duration::from_secs(3), async {
                    loop {
                        if let Some(cursor) = app
                            .collaborators()
                            .into_iter()
                            .find(|c| c.selection_start.is_some())
                        {
                            assert_eq!(
                                (cursor.selection_start, cursor.selection_end),
                                (Some(position), Some(position + old.len() as u32))
                            );
                            assert_eq!(cursor.name, "Agent A");
                            break;
                        }
                        tokio::time::sleep(std::time::Duration::from_millis(10)).await;
                    }
                })
                .await
                .expect("editor received the preview");
                app.acknowledge_edit_preview(path.into(), original.clone());
                tokio::time::sleep(std::time::Duration::from_millis(100)).await;
                assert_eq!(snapshots(), original);
                let human = apply_tree_edit(
                    &ws,
                    &host,
                    &lock,
                    replace(human_old, human_new),
                    false,
                    &force,
                    None,
                    None,
                )
                .await
                .unwrap();
                assert!(!human.has_blocked(), "{human:?}");
                app.acknowledge_edit_preview(path.into(), snapshots());
            };
            let started = tokio::time::Instant::now();
            let (response, ()) = tokio::join!(write, viewer);
            assert!(started.elapsed() >= std::time::Duration::from_secs(1));
            let response = response?;
            assert_eq!(response.has_blocked(), conflict, "{response:?}");
            let current = snapshots();
            assert!(current.contains(human_new));
            if conflict {
                assert!(!current.contains(new));
                assert!(
                    response.results[0]
                        .message
                        .as_deref()
                        .unwrap()
                        .contains(&current)
                );
            } else {
                assert!(current.contains(new));
            }
        }
        Ok(())
    }

    #[tokio::test]
    async fn agent_cli_edits_and_filtered_list_attribute_distinctly_from_host_user() -> Result<()> {
        let dir = tempdir()?;
        let state = dir.path().join("workspace.sqlite");
        let notes_dir = dir.path().join("markdown");
        std::fs::create_dir_all(&notes_dir)?;

        let pablo_kp = NostrKeypair::generate();
        let agent_a_kp = NostrKeypair::generate();

        let mac_app = notes_peer::LocalNotes::open(state.to_string_lossy().into_owned())?;
        mac_app.create_group_with_nostr("Throwaway", "Pablo", &pablo_kp.nsec(), true)?;
        mac_app.add_nostr_member(&agent_a_kp.npub(), "Agent A", None, true)?;
        let (shared_store, live_peer) =
            notes_peer::LocalNotes::attach_live_peer(&state, None).expect("attach live peer");

        let ws = Arc::new(FolderWorkspace::from_shared_store(
            shared_store,
            &state,
            &notes_dir,
        )?);
        let peer = Arc::new(live_peer);
        let edit_lock = Arc::new(tokio::sync::Mutex::new(()));

        // 1. Human (Pablo) creates a note via spiti-host (no AGENT_NSEC)
        let pablo_patches = OrderedPatches(vec![(
            "/pablo-note".into(),
            NodePatch {
                content: Some(ContentInput::Markdown("# Pablo Note\nhello\n".into())),
                ..Default::default()
            },
        )]);
        apply_tree_edit(
            &ws,
            &peer,
            &edit_lock,
            pablo_patches,
            false,
            &Default::default(),
            None,
            None,
        )
        .await?;

        tokio::time::sleep(std::time::Duration::from_millis(15)).await;

        // 2. Agent A creates a newer note via spiti-host with SignedAgentProof
        let now_ms = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|d| d.as_millis() as i64)
            .unwrap_or(0);
        let agent_session = EditSession {
            id: "agent:a".into(),
            title: Some("Agent A".into()),
            agent_proof: Some(SignedAgentProof::sign(&agent_a_kp, now_ms)),
            actor: None,
        };
        let agent_patches = OrderedPatches(vec![(
            "/agent-note".into(),
            NodePatch {
                content: Some(ContentInput::Markdown(
                    "# Agent Note\nfrom agent A\n".into(),
                )),
                ..Default::default()
            },
        )]);
        apply_tree_edit(
            &ws,
            &peer,
            &edit_lock,
            agent_patches,
            false,
            &Default::default(),
            Some(&agent_session),
            None,
        )
        .await?;

        // Verify Agent A's note is attributed to Agent A (NOT Pablo!) in created_by, updated_by, and note_changes
        let all_notes = mac_app.notes()?;
        let pablo_note = all_notes
            .iter()
            .find(|n| n.path == "pablo-note.md")
            .expect("pablo-note");
        let agent_note = all_notes
            .iter()
            .find(|n| n.path == "agent-note.md")
            .expect("agent-note");
        assert_eq!(
            pablo_note.created_by_id.as_deref(),
            Some(pablo_kp.npub().as_str())
        );
        assert_eq!(
            agent_note.created_by_id.as_deref(),
            Some(agent_a_kp.npub().as_str())
        );
        assert_eq!(
            agent_note.updated_by_id.as_deref(),
            Some(agent_a_kp.npub().as_str())
        );
        assert_eq!(agent_note.updated_by_name.as_deref(), Some("Agent A"));
        assert!(
            !agent_note.remote_version.is_empty(),
            "Agent A edit must NOT be suppressed as Pablo's own edit"
        );

        let snapshot = mac_app.notes_for_search_request(None)?;
        let pablo_id = pablo_kp.npub();
        assert_eq!(
            snapshot
                .roster
                .as_ref()
                .and_then(|roster| roster.current_member_id.as_deref()),
            Some(pablo_id.as_str())
        );
        for (path, expected) in [
            ("pablo-note.md", pablo_id),
            ("agent-note.md", agent_a_kp.npub()),
        ] {
            let note = snapshot
                .notes
                .iter()
                .find(|note| note.path == path)
                .expect("search note");
            let creator = notes_peer::property_schema::parse_member_reference(
                &note.properties["created_by"].raw,
            )
            .expect("canonical creator observation");
            assert_eq!(creator.0, expected);
        }

        // 4. `spiti mv` preserves UUID and original `created_by`
        let orig_agent_uuid = agent_note.note_id.clone();
        apply_move(
            &ws,
            &peer,
            &edit_lock,
            "/agent-note",
            "/archive/agent-note",
            false,
            &Default::default(),
            None,
            None,
        )
        .await?;
        let moved = mac_app
            .notes()?
            .into_iter()
            .find(|n| n.path == "archive/agent-note.md")
            .expect("moved agent note");
        assert_eq!(moved.note_id, orig_agent_uuid);
        assert_eq!(
            moved.created_by_id.as_deref(),
            Some(agent_a_kp.npub().as_str())
        );

        Ok(())
    }
}
