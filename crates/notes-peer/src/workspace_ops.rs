use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};

use anyhow::{Result, bail, ensure};
use unicode_casefold::UnicodeCaseFold;
use unicode_normalization::UnicodeNormalization;
use uuid::Uuid;

use crate::{
    checkpoint::{CheckpointRead, CheckpointStore, RoomCheckpoint},
    folder::{FolderProjection, prepare_blob_asset},
    frontmatter::set_boolean_property,
    link_rewrite::{
        note_reference_targets, referenced_asset_keys_in_body, referenced_assets_in_body,
        rewrite_links_for_move,
    },
    linked_checklist::{
        CHECKED_PROPERTY_KEY, diff_linked_checklist_states, read_checked_property,
        rewrite_backlinking_checklists,
    },
    logical_path::PathResolver,
    markdown::MarkdownRoot,
    workspace::{
        ASSETS_ROOM, AssetEntry, AssetsCatalog, CATALOG_ROOM, Catalog, SETTINGS_ROOM,
        SettingsCatalog, apply_settings_json, merge_settings_json, read_settings_json,
    },
    workspace_path::{AssetPath, AttachmentKind, SettingsPath, WorkspacePath},
};

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct WorkspaceMoveOutcome {
    pub primary_new_path: String,
    pub note_mapping: BTreeMap<String, String>,
    pub asset_mapping: BTreeMap<String, String>,
}

/// A note being deleted in a batch write that may be paired with a newly created path
/// in the same batch so `Catalog::move_path` can preserve its UUID, edit history,
/// `created_at_ms`, `created_by`, and sibling `plugin/<note_uuid>` sidecar room in place.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct DeletedNoteMoveCandidate {
    pub document: Uuid,
    pub path: WorkspacePath,
    pub content_hash: String,
}

/// Pairs newly created writes `(new_path, content_hash)` against deleted note candidates
/// in the same atomic batch, consuming each candidate at most once:
/// 1. Exact case-folded path key match (case-only rename with explicit delete + create).
/// 2. Exact content hash match (verbatim rename/move of one or more notes).
/// 3. Single-move fallback when exactly 1 deleted candidate and 1 new write remain unmatched
///    (rename paired with a simultaneous edit such as updating the note title).
///
/// Returns a map from `new_path.comparison_key()` to the matched `DeletedNoteMoveCandidate`.
pub fn match_implicit_note_moves(
    candidates: &[DeletedNoteMoveCandidate],
    new_writes: &[(WorkspacePath, String)],
) -> HashMap<String, DeletedNoteMoveCandidate> {
    let mut matched = HashMap::new();
    if candidates.is_empty() || new_writes.is_empty() {
        return matched;
    }

    let mut used_candidates = vec![false; candidates.len()];
    let mut matched_writes = vec![false; new_writes.len()];

    // Pass 1: exact case-folded key match (case-only rename with explicit delete + create).
    for (write_idx, (new_path, _)) in new_writes.iter().enumerate() {
        let new_key = new_path.comparison_key();
        if let Some((cand_idx, cand)) = candidates
            .iter()
            .enumerate()
            .find(|(idx, c)| !used_candidates[*idx] && c.path.comparison_key() == new_key)
        {
            used_candidates[cand_idx] = true;
            matched_writes[write_idx] = true;
            matched.insert(new_key, cand.clone());
        }
    }

    // Pass 2: exact content hash match.
    for (write_idx, (new_path, new_hash)) in new_writes.iter().enumerate() {
        if matched_writes[write_idx] {
            continue;
        }
        if let Some((cand_idx, cand)) = candidates
            .iter()
            .enumerate()
            .find(|(idx, c)| !used_candidates[*idx] && c.content_hash == *new_hash)
        {
            used_candidates[cand_idx] = true;
            matched_writes[write_idx] = true;
            matched.insert(new_path.comparison_key(), cand.clone());
        }
    }

    // Pass 3: single-move fallback (1 unmatched delete + 1 unmatched create in the same batch).
    let remaining_cands: Vec<usize> = used_candidates
        .iter()
        .enumerate()
        .filter_map(|(idx, used)| (!used).then_some(idx))
        .collect();
    let remaining_writes: Vec<usize> = matched_writes
        .iter()
        .enumerate()
        .filter_map(|(idx, is_matched)| (!is_matched).then_some(idx))
        .collect();
    if remaining_cands.len() == 1 && remaining_writes.len() == 1 {
        let cand = &candidates[remaining_cands[0]];
        let (new_path, _) = &new_writes[remaining_writes[0]];
        matched.insert(new_path.comparison_key(), cand.clone());
    }

    matched
}

#[derive(Clone, Debug, Eq, PartialEq, serde::Serialize, serde::Deserialize)]
pub struct ResolvedNoteAttachment {
    pub label: String,
    pub target: String,
    pub markdown: String,
    pub asset_path: String,
    pub kind: AttachmentKind,
    pub is_embed: bool,
    pub blake3_hash: Option<String>,
    pub byte_len: Option<u64>,
    pub local_path: Option<String>,
}

fn live_assets_map(store: &CheckpointStore) -> Result<HashMap<String, AssetPath>> {
    if !store.contains(ASSETS_ROOM)? {
        return Ok(HashMap::new());
    }
    live_assets_in_checkpoint(&store.load(ASSETS_ROOM)?)
}

pub fn live_assets_in_checkpoint(
    checkpoint: &RoomCheckpoint,
) -> Result<HashMap<String, AssetPath>> {
    let catalog = AssetsCatalog::load(&checkpoint.document)?;
    Ok(catalog
        .entries()
        .map(|entry| (entry.path.comparison_key(), entry.path))
        .collect())
}

/// Resolves attachments referenced in `markdown` for `note_path`, optionally filtered
/// by `kind_filter`. Materializes locally available blobs only when `materialize` is `true`.
pub fn resolve_note_attachments(
    store: &mut CheckpointStore,
    note_path: &WorkspacePath,
    markdown: &str,
    kind_filter: Option<AttachmentKind>,
    materialize: bool,
) -> Result<Vec<ResolvedNoteAttachment>> {
    let (referenced, assets_by_key) = {
        let file_catalog = store.file_catalog()?;
        let resolver = file_catalog.resolver();
        let (live_assets, assets_by_key) = if store.contains(ASSETS_ROOM)? {
            let checkpoint = store.load(ASSETS_ROOM)?;
            let live = live_assets_in_checkpoint(&checkpoint)?;
            let catalog = AssetsCatalog::load(&checkpoint.document)?;
            let by_key: HashMap<String, AssetEntry> = catalog
                .entries()
                .map(|entry| (entry.path.comparison_key(), entry))
                .collect();
            (live, by_key)
        } else {
            (HashMap::new(), HashMap::new())
        };
        let referenced = referenced_assets_in_body(markdown, note_path, resolver, &live_assets);
        (referenced, assets_by_key)
    };

    let mut out = Vec::new();
    for item in referenced {
        if let Some(filter) = kind_filter
            && item.kind != filter
        {
            continue;
        }
        let (blake3_hash, byte_len, local_path) =
            match assets_by_key.get(&item.asset_path.comparison_key()) {
                Some(entry) => {
                    let local_path = if materialize {
                        store
                            .blob_store()
                            .materialize_for_asset(&entry.path, &entry.blake3_hash)?
                            .map(|path| path.to_string_lossy().into_owned())
                    } else {
                        None
                    };
                    (Some(entry.blake3_hex()), Some(entry.byte_len), local_path)
                }
                None => (None, None, None),
            };
        out.push(ResolvedNoteAttachment {
            label: item.label,
            target: item.target,
            markdown: item.markdown,
            asset_path: item.asset_path.as_str().to_owned(),
            kind: item.kind,
            is_embed: item.is_embed,
            blake3_hash,
            byte_len,
            local_path,
        });
    }
    Ok(out)
}

fn load_all_live_notes(store: &CheckpointStore) -> Result<BTreeMap<String, String>> {
    let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
    let entries: Vec<_> = catalog.entries().collect();
    let rooms: Vec<String> = entries
        .iter()
        .map(|entry| format!("note/{}", entry.document))
        .collect();
    let room_refs: Vec<&str> = rooms.iter().map(String::as_str).collect();
    let mut indexed = store.read_notes_markdown_for_rooms(&room_refs)?;
    let mut out = BTreeMap::new();
    for (entry, room) in entries.into_iter().zip(rooms) {
        let text = match indexed.remove(&room) {
            Some(content) => content.markdown,
            None => store.read_note_markdown(&room)?.unwrap_or_default(),
        };
        out.insert(entry.path.as_str().to_owned(), text);
    }
    Ok(out)
}

/// Return destinations with exactly one incoming link, from the supplied source.
pub(crate) fn solely_linked_notes(
    store: &impl CheckpointRead,
    source: &WorkspacePath,
    replacement: Option<&str>,
) -> Result<HashSet<WorkspacePath>> {
    let read_room = |room: &str| store.contains(room)?.then(|| store.load(room)).transpose();
    let Some(catalog) = read_room(CATALOG_ROOM)? else {
        return Ok(HashSet::new());
    };
    let catalog = Catalog::load(&catalog.document)?;
    let entries: Vec<_> = catalog.entries().collect();
    if entries.len() != catalog.claims().len() {
        return Ok(HashSet::new());
    }
    let Some(source_entry) = entries.iter().find(|entry| entry.path == *source) else {
        return Ok(HashSet::new());
    };
    let source_room = format!("note/{}", source_entry.document);
    let Some(body) = store.read_note_markdown(&source_room)? else {
        return Ok(HashSet::new());
    };
    let paths: Vec<_> = entries.iter().map(|entry| entry.path.clone()).collect();
    let resolver = PathResolver::new(&paths);
    let assets = read_room(ASSETS_ROOM)?
        .map(|checkpoint| live_assets_in_checkpoint(&checkpoint))
        .transpose()?
        .unwrap_or_default();
    let note_targets = |body: &str, from: &WorkspacePath| {
        note_reference_targets(body)
            .into_iter()
            .filter_map(|target| {
                match resolver.resolve_workspace_link(&target, Some(from), &assets) {
                    Some(crate::logical_path::WorkspaceLinkTarget::Note(path)) => Some(path),
                    _ => None,
                }
            })
            .collect::<Vec<_>>()
    };
    let mut counts = HashMap::new();
    for target in note_targets(&body, source) {
        *counts.entry(target).or_insert(0_u32) += 1;
    }
    let paths: HashSet<_> = paths.into_iter().collect();
    let mut candidates: HashSet<_> = counts
        .into_iter()
        .filter_map(|(path, count)| {
            (count == 1
                && path != *source
                && paths.contains(&path)
                && !resolver.logical_for_storage(&path).is_root())
            .then_some(path)
        })
        .collect();
    if let Some(replacement) = replacement {
        for target in note_targets(replacement, source) {
            candidates.remove(&target);
        }
    }
    if !candidates.is_empty() {
        let other_rooms: Vec<String> = entries
            .iter()
            .filter(|entry| entry.path != *source)
            .map(|entry| format!("note/{}", entry.document))
            .collect();
        let other_refs: Vec<&str> = other_rooms.iter().map(String::as_str).collect();
        let mut indexed = store.read_notes_markdown_for_rooms(&other_refs)?;
        for entry in entries {
            if candidates.is_empty() || entry.path == *source {
                continue;
            }
            let room = format!("note/{}", entry.document);
            let body = match indexed.remove(&room) {
                Some(content) => content.markdown,
                None => match store.read_note_markdown(&room)? {
                    Some(md) => md,
                    None => return Ok(HashSet::new()),
                },
            };
            for target in note_targets(&body, &entry.path) {
                if target != entry.path {
                    candidates.remove(&target);
                }
            }
        }
    }
    Ok(candidates)
}

fn key_fold(s: &str) -> String {
    s.case_fold().nfc().collect()
}

fn available_directory(
    dest_dir: &str,
    base_name: &str,
    existing_note_keys: &HashSet<String>,
    existing_asset_keys: &HashSet<String>,
) -> String {
    let prefix = if dest_dir.is_empty() {
        String::new()
    } else {
        format!("{dest_dir}/")
    };
    let collides = |dir: &str| {
        let lower = key_fold(dir);
        let lower_prefix = format!("{lower}/");
        existing_note_keys.contains(&format!("{lower}.md"))
            || existing_note_keys
                .iter()
                .any(|p| p.starts_with(&lower_prefix))
            || existing_asset_keys
                .iter()
                .any(|p| p.starts_with(&lower_prefix))
    };
    let mut candidate = format!("{prefix}{base_name}");
    let mut suffix = 2usize;
    while collides(&candidate) {
        candidate = format!("{prefix}{base_name}-{suffix}");
        suffix += 1;
    }
    candidate
}

fn available_note_path_for_move(
    dest_dir: &str,
    stem: &str,
    has_companion_items: bool,
    existing_note_keys: &HashSet<String>,
    existing_asset_keys: &HashSet<String>,
) -> String {
    let prefix = if dest_dir.is_empty() {
        String::new()
    } else {
        format!("{dest_dir}/")
    };
    let collides = |name: &str| {
        let note_key = key_fold(&format!("{prefix}{name}.md"));
        if existing_note_keys.contains(&note_key) {
            return true;
        }
        if has_companion_items {
            let dir_prefix = format!("{}/", key_fold(&format!("{prefix}{name}")));
            if existing_note_keys
                .iter()
                .any(|p| p.starts_with(&dir_prefix))
                || existing_asset_keys
                    .iter()
                    .any(|p| p.starts_with(&dir_prefix))
            {
                return true;
            }
        }
        false
    };
    let mut candidate = stem.to_owned();
    let mut suffix = 2usize;
    while collides(&candidate) {
        candidate = format!("{stem}-{suffix}");
        suffix += 1;
    }
    format!("{prefix}{candidate}.md")
}

/// Plans companion-directory asset relocations for a set of moved `(old, new)` note pairs
/// using Unicode case-folded `key_fold` matching and `PathResolver` companion directories.
/// Shared by both `move_note_tree` (mobile/desktop) and backend CLI/daemon moves.
pub fn plan_companion_asset_moves<'a>(
    moved_notes: &[(WorkspacePath, WorkspacePath)],
    live_assets: impl IntoIterator<Item = &'a AssetPath>,
    pre_resolver: &PathResolver,
    post_resolver: &PathResolver,
) -> Vec<(AssetPath, AssetPath)> {
    let assets: Vec<&AssetPath> = live_assets.into_iter().collect();
    let mut planned = Vec::new();
    for (old_p, new_p) in moved_notes {
        let old_comp = pre_resolver.companion_dir_for_storage(old_p);
        let new_comp = post_resolver.companion_dir_for_storage(new_p);
        if old_comp.is_empty() || key_fold(&old_comp) == key_fold(&new_comp) {
            continue;
        }
        let old_prefix = format!("{}/", key_fold(&old_comp));
        for asset in &assets {
            if asset.comparison_key().starts_with(&old_prefix) {
                let suffix = &asset.as_str()[old_comp.len() + 1..];
                let dst_raw = if new_comp.is_empty() {
                    suffix.to_owned()
                } else {
                    format!("{new_comp}/{suffix}")
                };
                if let Ok(dst_asset) = AssetPath::parse(&dst_raw) {
                    planned.push(((*asset).clone(), dst_asset));
                }
            }
        }
    }
    planned
}

/// Atomically relocates assets in `ASSETS_ROOM`, updates local attachment mirrors,
/// and projects the moved files into `folder` when folder-backed.
/// Shared by both `move_note_tree` (mobile/desktop) and backend CLI/daemon moves.
pub fn relocate_assets(
    store: &mut CheckpointStore,
    folder: Option<&MarkdownRoot>,
    moved_assets: &[(AssetPath, AssetPath)],
) -> Result<()> {
    if moved_assets.is_empty() || !store.contains(ASSETS_ROOM)? {
        return Ok(());
    }
    let assets_doc = store.load(ASSETS_ROOM)?;
    let assets_catalog = AssetsCatalog::load(&assets_doc.document)?;
    let asset_claims = assets_catalog.claims();
    let mut moved_blob_projections = Vec::new();
    let mut removed_blob_paths = Vec::new();

    for (old_ap, new_ap) in moved_assets {
        let old_key = old_ap.comparison_key();
        let Some(entries) = asset_claims.get(&old_key) else {
            continue;
        };
        let Some(first) = entries.first() else {
            continue;
        };
        let hash = first.blake3_hash;
        let len = first.byte_len;
        for entry in entries {
            assets_catalog.tombstone(&assets_doc.document, entry.document)?;
            removed_blob_paths.push((entry.path.clone(), entry.blake3_hash));
        }
        let new_id = Uuid::new_v4();
        AssetsCatalog::load(&assets_doc.document)?.insert(
            &assets_doc.document,
            new_id,
            new_ap,
            hash,
            len,
        )?;
        moved_blob_projections.push((new_id, new_ap.clone(), hash));
    }

    if !moved_blob_projections.is_empty() || !removed_blob_paths.is_empty() {
        store.save(ASSETS_ROOM, &assets_doc)?;
        if let Some(files) = folder {
            for (old_asset, hash) in removed_blob_paths {
                let _ =
                    files.remove_asset_if_unmodified(&old_asset, blake3::Hash::from_bytes(hash));
            }
            for (new_id, new_ap, hash) in moved_blob_projections {
                if store.blob_store().has_blob(&hash) {
                    let _ = FolderProjection::new(store, files)
                        .project_blob_asset(new_id, &new_ap, hash);
                }
            }
        }
    }
    Ok(())
}

/// Atomically moves a note (or folder subtree) and its companion-directory assets to `dest_dir`,
/// checking collisions across both notes and assets, rewriting all relative links across the
/// workspace, and updating the folder mirror when folder-backed.
pub fn move_note_tree(
    store: &mut CheckpointStore,
    folder: Option<&MarkdownRoot>,
    source_note_path: &str,
    source_dir: Option<&str>,
    is_directory: bool,
    raw_dest_dir: &str,
) -> Result<WorkspaceMoveOutcome> {
    move_note_tree_inner(
        store,
        folder,
        source_note_path,
        source_dir,
        is_directory,
        raw_dest_dir,
        None,
        None,
        None,
    )
}

/// Atomically moves or renames a single note (and its companion-directory subtree and assets)
/// to the exact `dest_note_path`, failing if another note already occupies the target.
#[allow(clippy::too_many_arguments)]
pub fn move_note_to_path(
    store: &mut CheckpointStore,
    folder: Option<&MarkdownRoot>,
    source_note_path: &str,
    dest_note_path: &WorkspacePath,
    commit_message: Option<&str>,
    loro_peer_id: Option<u64>,
) -> Result<WorkspaceMoveOutcome> {
    move_note_tree_inner(
        store,
        folder,
        source_note_path,
        None,
        false,
        "",
        Some(dest_note_path),
        commit_message,
        loro_peer_id,
    )
}

#[allow(clippy::too_many_arguments)]
fn move_note_tree_inner(
    store: &mut CheckpointStore,
    folder: Option<&MarkdownRoot>,
    source_note_path: &str,
    source_dir: Option<&str>,
    is_directory: bool,
    raw_dest_dir: &str,
    explicit_dest_path: Option<&WorkspacePath>,
    commit_message: Option<&str>,
    loro_peer_id: Option<u64>,
) -> Result<WorkspaceMoveOutcome> {
    let dest_dir = raw_dest_dir.trim().trim_matches('/');
    let all_notes = load_all_live_notes(store)?;
    let existing_note_paths: Vec<WorkspacePath> = all_notes
        .keys()
        .filter_map(|p| WorkspacePath::parse(p).ok())
        .collect();
    let pre_resolver = PathResolver::new(&existing_note_paths);
    let existing_note_keys: HashSet<String> = existing_note_paths
        .iter()
        .map(WorkspacePath::comparison_key)
        .collect();

    let live_assets = live_assets_map(store)?;
    let existing_asset_keys: HashSet<String> = live_assets.keys().cloned().collect();

    let mut note_mapping = BTreeMap::<String, String>::new();
    let mut asset_mapping = BTreeMap::<String, String>::new();
    let mut dir_mapping: Option<(String, String)> = None;
    let primary_new_path: String;

    if is_directory {
        let src_dir = source_dir.unwrap_or_default().trim().trim_matches('/');
        ensure!(!src_dir.is_empty(), "cannot move root directory");
        let base_name = src_dir.rsplit('/').next().unwrap_or(src_dir);
        let target_dir = available_directory(
            dest_dir,
            base_name,
            &existing_note_keys,
            &existing_asset_keys,
        );
        dir_mapping = Some((src_dir.to_owned(), target_dir.clone()));
        let prefix = format!("{}/", key_fold(src_dir));
        for existing in all_notes.keys() {
            if key_fold(existing).starts_with(&prefix) {
                let suffix = &existing[src_dir.len() + 1..];
                note_mapping.insert(existing.clone(), format!("{target_dir}/{suffix}"));
            }
        }
        for asset in live_assets.values() {
            if asset.comparison_key().starts_with(&prefix) {
                let suffix = &asset.as_str()[src_dir.len() + 1..];
                asset_mapping.insert(asset.as_str().to_owned(), format!("{target_dir}/{suffix}"));
            }
        }
        ensure!(
            !note_mapping.is_empty(),
            "no notes found in source directory"
        );
        primary_new_path = note_mapping
            .get(source_note_path)
            .cloned()
            .or_else(|| note_mapping.values().min().cloned())
            .unwrap_or_default();
    } else {
        let src_wp = WorkspacePath::parse_normalized(source_note_path)?;
        ensure!(
            all_notes.contains_key(src_wp.as_str()),
            "source note does not exist"
        );
        let info = pre_resolver.info_for_storage(&src_wp);
        let stem = info
            .logical_path
            .leaf()
            .ok_or_else(|| anyhow::anyhow!("cannot move root note"))?
            .to_owned();
        let old_companion = info.companion_dir;
        let companion_prefix = if old_companion.is_empty() {
            None
        } else {
            Some(format!("{}/", key_fold(&old_companion)))
        };

        let child_notes: Vec<String> = companion_prefix
            .as_ref()
            .map(|pref| {
                all_notes
                    .keys()
                    .filter(|p| key_fold(p).starts_with(pref))
                    .cloned()
                    .collect()
            })
            .unwrap_or_default();
        let child_assets: Vec<String> = companion_prefix
            .as_ref()
            .map(|pref| {
                live_assets
                    .values()
                    .filter(|a| a.comparison_key().starts_with(pref))
                    .map(|a| a.as_str().to_owned())
                    .collect()
            })
            .unwrap_or_default();

        let new_note_path = if let Some(explicit) = explicit_dest_path {
            let is_case_only = src_wp.comparison_key() == explicit.comparison_key();
            if !is_case_only {
                ensure!(
                    !existing_note_keys.contains(&explicit.comparison_key()),
                    "destination already exists: {}",
                    explicit.as_str()
                );
                if let Some(ref pref) = companion_prefix {
                    ensure!(
                        !explicit.comparison_key().starts_with(pref),
                        "cannot move note into its own subtree: {}",
                        explicit.as_str()
                    );
                }
            }
            explicit.as_str().to_owned()
        } else {
            available_note_path_for_move(
                dest_dir,
                &stem,
                !child_notes.is_empty() || !child_assets.is_empty(),
                &existing_note_keys,
                &existing_asset_keys,
            )
        };
        note_mapping.insert(src_wp.as_str().to_owned(), new_note_path.clone());

        let dest_wp = WorkspacePath::parse_normalized(&new_note_path)?;
        let mut dest_paths = existing_note_paths.clone();
        dest_paths.push(dest_wp.clone());
        let dest_resolver = PathResolver::new(&dest_paths);
        let new_companion = dest_resolver.companion_dir_for_storage(&dest_wp);
        if !old_companion.is_empty() && !new_companion.is_empty() {
            dir_mapping = Some((old_companion.clone(), new_companion.clone()));
        }

        if !child_notes.is_empty() || !child_assets.is_empty() {
            for child in child_notes {
                let dst = format!("{new_companion}/{}", &child[old_companion.len() + 1..]);
                if explicit_dest_path.is_some() {
                    let dst_wp = WorkspacePath::parse(&dst)?;
                    let child_wp = WorkspacePath::parse(&child)?;
                    if child_wp.comparison_key() != dst_wp.comparison_key() {
                        ensure!(
                            !existing_note_keys.contains(&dst_wp.comparison_key()),
                            "moving companion child {child} would overwrite existing note {dst}"
                        );
                    }
                }
                note_mapping.insert(child, dst);
            }
            for (old_asset, new_asset) in plan_companion_asset_moves(
                &[(src_wp.clone(), dest_wp)],
                live_assets.values(),
                &pre_resolver,
                &dest_resolver,
            ) {
                asset_mapping.insert(old_asset.as_str().to_owned(), new_asset.as_str().to_owned());
            }
        }
        primary_new_path = new_note_path;
    }

    // Build post-move resolver and maps for link rewriting.
    let mut moved_note_wps = HashMap::<String, WorkspacePath>::new();
    for (old_p, new_p) in &note_mapping {
        moved_note_wps.insert(key_fold(old_p), WorkspacePath::parse(new_p)?);
    }
    let mut moved_asset_wps = HashMap::<String, AssetPath>::new();
    for (old_a, new_a) in &asset_mapping {
        moved_asset_wps.insert(key_fold(old_a), AssetPath::parse(new_a)?);
    }
    let post_note_paths: Vec<WorkspacePath> = existing_note_paths
        .iter()
        .map(|p| {
            moved_note_wps
                .get(&p.comparison_key())
                .cloned()
                .unwrap_or_else(|| p.clone())
        })
        .collect();
    let post_resolver = PathResolver::new(&post_note_paths);

    // Apply note catalog in-place moves/updates (preserving note UUID, history, and `created_by`).
    let catalog_doc = match loro_peer_id {
        Some(peer_id) => store.load_with_author(CATALOG_ROOM, peer_id, 0)?,
        None => store.load(CATALOG_ROOM)?,
    };
    let catalog = Catalog::load(&catalog_doc.document)?;
    let claims = catalog.claims();
    let mut deleted_note_rooms = Vec::new();
    for (old_p, new_p) in &note_mapping {
        let key = key_fold(old_p);
        let new_wp = WorkspacePath::parse(new_p)?;
        if let Some(entries) = claims.get(&key) {
            if let Some(primary) = entries.first() {
                catalog.move_path(
                    &catalog_doc.document,
                    primary.document,
                    &new_wp,
                    commit_message,
                )?;
            }
            for extra in entries.iter().skip(1) {
                catalog.delete(&catalog_doc.document, extra.document)?;
                deleted_note_rooms.push((format!("note/{}", extra.document), extra.path.clone()));
            }
        }
    }

    rewrite_moved_note_links_and_save(
        store,
        folder,
        &catalog_doc,
        &all_notes,
        &note_mapping,
        &moved_note_wps,
        &moved_asset_wps,
        &live_assets,
        &pre_resolver,
        &post_resolver,
        &deleted_note_rooms,
        dir_mapping.as_ref().map(|(s, d)| (s.as_str(), d.as_str())),
    )?;

    // Apply companion-directory asset moves via the shared relocate_assets primitive.
    let moved_asset_pairs: Vec<(AssetPath, AssetPath)> = asset_mapping
        .iter()
        .filter_map(|(old_a, new_a)| {
            Some((AssetPath::parse(old_a).ok()?, AssetPath::parse(new_a).ok()?))
        })
        .collect();
    relocate_assets(store, folder, &moved_asset_pairs)?;

    Ok(WorkspaceMoveOutcome {
        primary_new_path,
        note_mapping,
        asset_mapping,
    })
}

/// Rewrites relative/wikilink references across moved and unmoved notes, persists the updated
/// note checkpoints alongside `catalog_doc`, reconciles root `.settings.json` layout and
/// `start_page` references, and updates the optional folder projection.
#[allow(clippy::too_many_arguments)]
pub(crate) fn rewrite_moved_note_links_and_save(
    store: &mut CheckpointStore,
    folder: Option<&MarkdownRoot>,
    catalog_doc: &crate::checkpoint::RoomCheckpoint,
    all_notes: &BTreeMap<String, String>,
    note_mapping: &BTreeMap<String, String>,
    moved_note_wps: &HashMap<String, WorkspacePath>,
    moved_asset_wps: &HashMap<String, AssetPath>,
    live_assets: &HashMap<String, AssetPath>,
    pre_resolver: &PathResolver,
    post_resolver: &PathResolver,
    deleted_note_rooms: &[(String, WorkspacePath)],
    dir_mapping: Option<(&str, &str)>,
) -> Result<()> {
    let mut note_writes = BTreeMap::<String, String>::new();
    let moved_old_keys: HashSet<String> = note_mapping.keys().map(|k| key_fold(k)).collect();
    for (old_p, new_p) in note_mapping {
        let old_wp = WorkspacePath::parse(old_p)?;
        let new_wp = WorkspacePath::parse(new_p)?;
        let original = all_notes.get(old_p).map(String::as_str).unwrap_or_default();
        let rewritten = rewrite_links_for_move(
            original,
            &old_wp,
            &new_wp,
            moved_note_wps,
            moved_asset_wps,
            live_assets,
            pre_resolver,
            post_resolver,
        );
        note_writes.insert(new_p.clone(), rewritten);
    }
    for (other_p, original) in all_notes {
        if moved_old_keys.contains(&key_fold(other_p)) {
            continue;
        }
        let wp = WorkspacePath::parse(other_p)?;
        let rewritten = rewrite_links_for_move(
            original,
            &wp,
            &wp,
            moved_note_wps,
            moved_asset_wps,
            live_assets,
            pre_resolver,
            post_resolver,
        );
        if rewritten != *original {
            note_writes.insert(other_p.clone(), rewritten);
        }
    }

    let refreshed_catalog = Catalog::load(&catalog_doc.document)?;
    let refreshed_claims = refreshed_catalog.claims();
    let mut note_checkpoints = Vec::new();
    for (path_str, markdown) in &note_writes {
        let wp = WorkspacePath::parse(path_str)?;
        let (id, is_new) = if let Some(existing) = refreshed_claims
            .get(&wp.comparison_key())
            .and_then(|g| g.first())
        {
            (existing.document, false)
        } else {
            let id = Uuid::new_v4();
            refreshed_catalog.insert(&catalog_doc.document, id, &wp)?;
            (id, true)
        };
        let room = format!("note/{id}");
        let cp = store.load(&room)?;
        let existing_text = cp.document.get_text("content").to_string();
        if is_new || existing_text != *markdown {
            if is_new {
                cp.document.get_map("note").insert("created", true)?;
            }
            if existing_text != *markdown {
                crate::workspace::write_note_content(&cp.document, markdown)?;
            }
            note_checkpoints.push((room, cp));
        }
    }
    {
        let mut batch: Vec<(&str, &crate::checkpoint::RoomCheckpoint)> =
            Vec::with_capacity(note_checkpoints.len() + 1);
        for (room, cp) in &note_checkpoints {
            batch.push((room.as_str(), cp));
        }
        batch.push((CATALOG_ROOM, catalog_doc));
        store.save_all(&batch)?;
    }

    let post_paths: Vec<WorkspacePath> = refreshed_catalog.entries().map(|e| e.path).collect();
    let refreshed_post_resolver = PathResolver::new(&post_paths);
    let _ = update_root_settings(store, folder, false, |root| {
        let layouts_changed =
            crate::layouts::reconcile_moved_paths(root, note_mapping, dir_mapping);
        let start_changed = crate::start_page::reconcile_moved_start_page(
            root,
            pre_resolver,
            &refreshed_post_resolver,
            note_mapping,
        );
        layouts_changed || start_changed
    });

    if let Some(files) = folder {
        let mut projection = FolderProjection::new(store, files);
        for (room, path) in deleted_note_rooms {
            let _ = projection.remove_deleted_note(room, path);
        }
        let _ = FolderProjection::new(store, files).reconcile_notes();
    }

    Ok(())
}

pub(crate) struct DeletedNoteAssets {
    pub checkpoint: crate::checkpoint::RoomCheckpoint,
    files: Vec<(AssetPath, [u8; 32])>,
}

impl DeletedNoteAssets {
    pub(crate) fn remove_materialized(
        self,
        _store: &CheckpointStore,
        folder: Option<&MarkdownRoot>,
    ) {
        if let Some(folder) = folder {
            for (path, hash) in self.files {
                let _ = folder.remove_asset_if_unmodified(&path, blake3::Hash::from_bytes(hash));
            }
        }
    }
}

fn plan_deleted_note_assets(
    store: &CheckpointStore,
    all_notes: &BTreeMap<String, String>,
    resolver: &PathResolver,
    deleted: &[WorkspacePath],
) -> Result<Option<DeletedNoteAssets>> {
    if !store.contains(ASSETS_ROOM)? {
        return Ok(None);
    }
    let prefixes: Vec<_> = deleted
        .iter()
        .map(|path| resolver.companion_dir_for_storage(path))
        .filter(|dir| !dir.is_empty())
        .map(|dir| format!("{}/", key_fold(&dir)))
        .collect();
    let checkpoint = store.load(ASSETS_ROOM)?;
    let catalog = AssetsCatalog::load(&checkpoint.document)?;
    let owned: Vec<_> = catalog
        .entries()
        .filter(|entry| {
            prefixes
                .iter()
                .any(|prefix| entry.path.comparison_key().starts_with(prefix))
        })
        .collect();
    if owned.is_empty() {
        return Ok(None);
    }
    let live_assets = live_assets_map(store)?;
    let deleted_keys: HashSet<_> = deleted.iter().map(WorkspacePath::comparison_key).collect();
    let mut referenced = HashSet::new();
    for (path, body) in all_notes {
        if let Ok(path) = WorkspacePath::parse(path)
            && !deleted_keys.contains(&path.comparison_key())
        {
            referenced.extend(referenced_asset_keys_in_body(
                body,
                &path,
                resolver,
                &live_assets,
            ));
        }
    }
    let mut files = Vec::new();
    for entry in owned {
        if !referenced.contains(&entry.path.comparison_key()) {
            catalog.tombstone(&checkpoint.document, entry.document)?;
            files.push((entry.path, entry.blake3_hash));
        }
    }
    Ok((!files.is_empty()).then_some(DeletedNoteAssets { checkpoint, files }))
}

pub(crate) fn plan_linked_deletion_assets(
    store: &CheckpointStore,
    source: &WorkspacePath,
    replacement: &str,
    deleted: &[WorkspacePath],
) -> Result<Option<DeletedNoteAssets>> {
    if !store.contains(ASSETS_ROOM)? {
        return Ok(None);
    }
    let mut notes = load_all_live_notes(store)?;
    let paths: Vec<_> = notes
        .keys()
        .filter_map(|path| WorkspacePath::parse(path).ok())
        .collect();
    notes.insert(source.as_str().to_owned(), replacement.to_owned());
    plan_deleted_note_assets(store, &notes, &PathResolver::new(&paths), deleted)
}

/// Tombstones companion-directory assets owned by already-deleted notes when no remaining
/// live note references them, and removes materialized disk copies when folder-backed.
pub fn delete_unreferenced_assets_for_deleted_notes(
    store: &mut CheckpointStore,
    folder: Option<&MarkdownRoot>,
    deleted: &[WorkspacePath],
) -> Result<()> {
    if deleted.is_empty() {
        return Ok(());
    }
    let all_notes = load_all_live_notes(store)?;
    let mut resolver_paths: Vec<WorkspacePath> = all_notes
        .keys()
        .filter_map(|p| WorkspacePath::parse(p).ok())
        .collect();
    resolver_paths.extend(deleted.iter().cloned());
    let resolver = PathResolver::new(&resolver_paths);
    let Some(assets) = plan_deleted_note_assets(store, &all_notes, &resolver, deleted)? else {
        return Ok(());
    };
    store.save(ASSETS_ROOM, &assets.checkpoint)?;
    assets.remove_materialized(store, folder);
    Ok(())
}

/// Atomically tombstones the specified notes AND tombstones any companion-directory assets
/// owned by those notes that are not referenced in any remaining live note.
pub fn delete_notes_with_assets(
    store: &mut CheckpointStore,
    folder: Option<&MarkdownRoot>,
    raw_paths: &[String],
) -> Result<()> {
    let all_notes = load_all_live_notes(store)?;
    let existing_note_paths: Vec<WorkspacePath> = all_notes
        .keys()
        .filter_map(|p| WorkspacePath::parse(p).ok())
        .collect();
    let resolver = PathResolver::new(&existing_note_paths);
    let catalog_doc = store.load(CATALOG_ROOM)?;
    let catalog = Catalog::load(&catalog_doc.document)?;
    let claims = catalog.claims();

    let mut published_delete_keys = HashSet::new();
    let mut published_deleted = Vec::new();
    let mut draft_only_deletes = Vec::new();
    for raw in raw_paths {
        let Ok(wp) = WorkspacePath::parse_normalized(raw) else {
            continue;
        };
        if resolver.info_for_storage(&wp).logical_path.is_root() {
            continue;
        }
        let key = wp.comparison_key();
        if all_notes.contains_key(wp.as_str()) {
            published_delete_keys.insert(key);
            published_deleted.push(wp);
        } else if store.read_draft(&wp)?.is_some() {
            draft_only_deletes.push(wp);
        }
    }
    if published_delete_keys.is_empty() && draft_only_deletes.is_empty() {
        return Ok(());
    }

    for wp in &draft_only_deletes {
        store.discard_draft(wp)?;
    }
    if published_delete_keys.is_empty() {
        return Ok(());
    }

    let assets = plan_deleted_note_assets(store, &all_notes, &resolver, &published_deleted)?;

    // Tombstone deleted published notes.
    let mut removed_notes = Vec::new();
    for key in &published_delete_keys {
        if let Some(entries) = claims.get(key) {
            for entry in entries {
                catalog.delete(&catalog_doc.document, entry.document)?;
                removed_notes.push((format!("note/{}", entry.document), entry.path.clone()));
            }
        }
    }
    let mut writes = vec![(CATALOG_ROOM, &catalog_doc)];
    if let Some(assets) = &assets {
        writes.push((ASSETS_ROOM, &assets.checkpoint));
    }
    store.save_all(&writes)?;
    if let Some(assets) = assets {
        assets.remove_materialized(store, folder);
    }

    if !published_delete_keys.is_empty() {
        let remaining_note_keys: HashSet<String> = all_notes
            .keys()
            .map(|k| key_fold(k))
            .filter(|k| !published_delete_keys.contains(k))
            .collect();
        let _ = update_root_settings(store, folder, false, |root| {
            crate::layouts::reconcile_deleted_paths(
                root,
                &published_delete_keys,
                &remaining_note_keys,
            )
        });
    }

    if let Some(files) = folder {
        let mut projection = FolderProjection::new(store, files);
        for (room, path) in removed_notes {
            let _ = projection.remove_deleted_note(&room, &path);
        }
    }

    Ok(())
}

/// Shared boundary for reading and merging all claimed settings rooms for a scope path.
pub(crate) fn read_settings_claims(
    store: &CheckpointStore,
    entries: &[crate::workspace::SettingsEntry],
    require_all: bool,
) -> Result<serde_json::Map<String, serde_json::Value>> {
    let mut entries = entries.iter().collect::<Vec<_>>();
    entries.sort_by_key(|entry| entry.document);
    let mut primary: Option<crate::checkpoint::RoomCheckpoint> = None;
    for entry in entries {
        let room = format!("settings/{}", entry.document);
        if !store.contains(&room)? {
            if require_all {
                anyhow::bail!("missing settings room {room}");
            }
            continue;
        }
        let checkpoint = store.load(&room)?;
        if let Some(primary) = &primary {
            merge_settings_json(&primary.document, &checkpoint.document)?;
        } else {
            primary = Some(checkpoint);
        }
    }
    primary.map_or_else(
        || Ok(serde_json::Map::new()),
        |checkpoint| read_settings_json(&checkpoint.document),
    )
}

/// Shared boundary for persisting (or tombstoning) a settings map for `requested_path`,
/// deduplicating concurrent claims and projecting the updated `.settings.json` to disk.
pub(crate) fn write_settings_for_path(
    store: &mut CheckpointStore,
    folder: Option<&MarkdownRoot>,
    requested_path: SettingsPath,
    map: Option<serde_json::Map<String, serde_json::Value>>,
) -> Result<()> {
    let key = requested_path.comparison_key();
    let catalog_doc = store.load(SETTINGS_ROOM)?;
    let catalog = SettingsCatalog::load(&catalog_doc.document)?;
    let matching: Vec<_> = catalog
        .entries()
        .filter(|entry| entry.path.comparison_key() == key)
        .collect();

    let Some(map) = map else {
        if matching.is_empty() {
            return Ok(());
        }
        for entry in &matching {
            catalog.tombstone(&catalog_doc.document, entry.document)?;
        }
        store.save(SETTINGS_ROOM, &catalog_doc)?;
        if let Some(files) = folder {
            let mut projection = FolderProjection::new(store, files);
            for entry in &matching {
                let room = format!("settings/{}", entry.document);
                let _ = projection.remove_projected_settings_room(&room, &entry.path);
            }
        }
        return Ok(());
    };

    let (id, effective_path, is_new) = match matching.iter().min_by_key(|e| e.document) {
        Some(existing) => (existing.document, existing.path.clone(), false),
        None => (Uuid::new_v4(), requested_path, true),
    };
    let room = format!("settings/{id}");
    let mut catalog_changed = is_new;
    if is_new {
        catalog.insert(&catalog_doc.document, id, &effective_path)?;
    } else {
        for duplicate in &matching {
            if duplicate.document != id {
                catalog.tombstone(&catalog_doc.document, duplicate.document)?;
                catalog_changed = true;
            }
        }
    }
    let checkpoint = store.load(&room)?;
    apply_settings_json(&checkpoint.document, &map)?;
    if catalog_changed {
        store.save_all(&[(SETTINGS_ROOM, &catalog_doc), (room.as_str(), &checkpoint)])?;
    } else {
        store.save(room.as_str(), &checkpoint)?;
    }
    if let Some(files) = folder {
        let formatted = serde_json::to_string_pretty(&serde_json::Value::Object(map))?;
        let mut projection = FolderProjection::new(store, files);
        let _ = projection.project_settings_room(&room, &effective_path, &formatted);
    }
    Ok(())
}

pub fn reconcile_deleted_layout_paths(
    store: &mut CheckpointStore,
    folder: Option<&MarkdownRoot>,
    deleted_paths: &[String],
) -> Result<()> {
    let raw_delete_keys: HashSet<String> = deleted_paths
        .iter()
        .filter_map(|raw| WorkspacePath::parse_normalized(raw).ok())
        .map(|wp| wp.comparison_key())
        .collect();
    if raw_delete_keys.is_empty() || !store.contains(SETTINGS_ROOM)? {
        return Ok(());
    }
    let remaining_note_keys: HashSet<String> = store
        .file_catalog()?
        .winning_claims()
        .map(|entry| entry.path.comparison_key())
        .collect();
    let delete_note_keys: HashSet<String> = raw_delete_keys
        .into_iter()
        .filter(|key| !remaining_note_keys.contains(key))
        .collect();
    if delete_note_keys.is_empty() {
        return Ok(());
    }
    update_root_settings(store, folder, false, |root| {
        crate::layouts::reconcile_deleted_paths(root, &delete_note_keys, &remaining_note_keys)
    })
}

pub(crate) fn read_root_settings(
    store: &CheckpointStore,
) -> Result<Option<serde_json::Map<String, serde_json::Value>>> {
    if !store.contains(SETTINGS_ROOM)? {
        return Ok(None);
    }
    let root_path = SettingsPath::from_scope_path("/")?;
    let catalog_doc = store.load(SETTINGS_ROOM)?;
    let catalog = SettingsCatalog::load(&catalog_doc.document)?;
    let matching: Vec<_> = catalog
        .entries()
        .filter(|entry| entry.path.comparison_key() == root_path.comparison_key())
        .collect();
    if matching.is_empty() {
        return Ok(None);
    }
    Ok(Some(read_settings_claims(store, &matching, false)?))
}

pub(crate) fn update_root_settings(
    store: &mut CheckpointStore,
    folder: Option<&MarkdownRoot>,
    create_if_missing: bool,
    mutate: impl FnOnce(&mut serde_json::Map<String, serde_json::Value>) -> bool,
) -> Result<()> {
    let root_path = SettingsPath::from_scope_path("/")?;
    let mut root_map = match read_root_settings(store)? {
        Some(map) => map,
        None if create_if_missing => serde_json::Map::new(),
        None => return Ok(()),
    };
    if !mutate(&mut root_map) {
        return Ok(());
    }
    write_settings_for_path(store, folder, root_path, Some(root_map))
}

/// Resolves automatic folder icons (`<dir>/icon.<image-ext>`) across the workspace.
/// Resolves each directory's owning note (`<dir>.md`) via `PathResolver` and excludes
/// `icon.<ext>` when that file is referenced as a body attachment in the owning note
/// (preventing accidental icon hijacking).
pub fn folder_icon_assets(store: &CheckpointStore) -> Result<BTreeMap<String, String>> {
    if !store.contains(ASSETS_ROOM)? {
        return Ok(BTreeMap::new());
    }
    let all_notes = load_all_live_notes(store)?;
    let existing_note_paths: Vec<WorkspacePath> = all_notes
        .keys()
        .filter_map(|p| WorkspacePath::parse(p).ok())
        .collect();
    let resolver = PathResolver::new(&existing_note_paths);
    let live_assets = live_assets_map(store)?;

    let mut owner_body_refs = HashMap::<String, HashSet<String>>::new();
    let mut index = BTreeMap::<String, String>::new();

    for asset in live_assets.values() {
        if asset.kind() != AttachmentKind::Image {
            continue;
        }
        let file_name = asset.file_name();
        let Some((stem, ext)) = file_name.rsplit_once('.') else {
            continue;
        };
        if !stem.eq_ignore_ascii_case("icon") {
            continue;
        }
        let dir = asset.parent_dir();
        let dir_key = key_fold(dir);

        // Check whether the owning note for `dir` references this `icon.<ext>` as a body attachment.
        let logical_owner = if dir.is_empty() {
            crate::logical_path::LogicalPath::root()
        } else if let Ok(lp) = crate::logical_path::LogicalPath::parse(dir) {
            lp
        } else {
            continue;
        };
        if let Some(owner_storage) = resolver.resolve_existing(&logical_owner) {
            let owner_key = owner_storage.comparison_key();
            let refs = owner_body_refs.entry(owner_key).or_insert_with(|| {
                let body = all_notes
                    .get(owner_storage.as_str())
                    .map(String::as_str)
                    .unwrap_or_default();
                referenced_asset_keys_in_body(body, &owner_storage, &resolver, &live_assets)
            });
            if refs.contains(&asset.comparison_key()) {
                continue;
            }
        }

        if let Some(existing) = index.get(&dir_key) {
            if ext.eq_ignore_ascii_case("png") && !existing.to_ascii_lowercase().ends_with(".png") {
                index.insert(dir_key, asset.as_str().to_owned());
            }
        } else {
            index.insert(dir_key, asset.as_str().to_owned());
        }
    }

    Ok(index)
}

/// Imports a local file into `LocalBlobStore`, records `(path, blake3_hash, byte_len)` in
/// `ASSETS_ROOM`, and projects to the workspace folder mirror if present.
pub fn import_asset_from_file(
    store: &mut CheckpointStore,
    folder: Option<&MarkdownRoot>,
    src_file_path: &std::path::Path,
    target_asset_path: &AssetPath,
) -> Result<(Uuid, [u8; 32], u64)> {
    if let Some(files) = folder {
        files.validate_writable_asset_path(target_asset_path)?;
    }
    let blobs = store.blob_store().clone();
    let (hash, byte_len) = blobs.ingest_file(src_file_path)?;
    let prepared = prepare_blob_asset(store, target_asset_path, hash, byte_len)?;
    store.save_all(&prepared.checkpoints())?;
    if let Some(files) = folder {
        let mut projection = FolderProjection::new(store, files);
        projection.project_blob_asset(prepared.id, target_asset_path, hash)?;
    }
    Ok((prepared.id, hash, byte_len))
}

/// Two-phase, single-pass bidirectional planner for linked-note checklist `checked` sync.
///
/// - Phase A (host checklist flip -> target `checked` property): detects existing non-self
///   link-only checklist lines that flipped in `edited_notes`, and plans `checked: true|false`
///   updates on the target note (unless the target explicitly changed `checked` in `edited_notes`
///   or is staged-deleted in `staged_overrides`).
/// - Phase B (target `checked` change -> all backlinking hosts, including archived): fans out
///   every target whose `checked` property changed (from Phase A or `edited_notes`) to all live
///   backlinking notes using `search_checklist_link` U `staged_overrides`.
pub fn plan_checked_sync_updates(
    store: &mut CheckpointStore,
    edited_notes: &[(WorkspacePath, Option<String>, String)],
    staged_overrides: &BTreeMap<WorkspacePath, Option<String>>,
) -> Result<Vec<(WorkspacePath, String)>> {
    if edited_notes.is_empty() {
        return Ok(Vec::new());
    }

    // Fast path: skip catalog decode and index checks on ordinary saves that neither change
    // a note's `checked` property nor touch any note containing link-only checklist items.
    let has_potential_work = edited_notes.iter().any(|(_, before_md, after_md)| {
        let before_checked = before_md.as_deref().and_then(read_checked_property);
        let after_checked = read_checked_property(after_md);
        if (after_checked.is_some() && before_checked != after_checked)
            || (before_checked == Some(true) && after_checked.is_none())
        {
            return true;
        }
        before_md.as_deref().is_some_and(|md| {
            md.lines()
                .any(|l| crate::linked_checklist::parse_link_only_checklist_line(l).is_some())
        }) && after_md
            .lines()
            .any(|l| crate::linked_checklist::parse_link_only_checklist_line(l).is_some())
    });
    if !has_potential_work {
        return Ok(Vec::new());
    }

    let catalog = store.file_catalog()?;
    let mut room_to_path: HashMap<String, WorkspacePath> = HashMap::new();
    let mut path_to_room: HashMap<String, (WorkspacePath, String)> = HashMap::new();
    for entry in catalog.winning_claims() {
        let room = format!("note/{}", entry.document);
        path_to_room.insert(
            entry.path.comparison_key(),
            (entry.path.clone(), room.clone()),
        );
        room_to_path.insert(room, entry.path.clone());
    }

    // Build live path set incorporating staged overrides (creates/updates/deletes).
    let mut deleted_keys: HashSet<String> = HashSet::new();
    let mut live_paths_by_key: HashMap<String, WorkspacePath> = path_to_room
        .iter()
        .map(|(k, (p, _))| (k.clone(), p.clone()))
        .collect();
    for (path, body_opt) in staged_overrides {
        let key = path.comparison_key();
        if body_opt.is_some() {
            live_paths_by_key.insert(key, path.clone());
        } else {
            deleted_keys.insert(key.clone());
            live_paths_by_key.remove(&key);
        }
    }
    for (path, _, _) in edited_notes {
        let key = path.comparison_key();
        if !deleted_keys.contains(&key) {
            live_paths_by_key.insert(key, path.clone());
        }
    }

    let live_paths: Vec<WorkspacePath> = live_paths_by_key.values().cloned().collect();
    let resolver = PathResolver::new(&live_paths);

    // Track targets whose own `checked` property was explicitly changed in `edited_notes`.
    let mut explicitly_changed_targets: HashMap<String, (WorkspacePath, bool)> = HashMap::new();
    for (edited_path, before_md, after_md) in edited_notes {
        let key = edited_path.comparison_key();
        if deleted_keys.contains(&key) {
            continue;
        }
        let before_checked = before_md.as_deref().and_then(read_checked_property);
        let after_checked = read_checked_property(after_md);
        let effective_change = match (before_checked, after_checked) {
            (_, Some(c)) if before_checked != Some(c) => Some(c),
            (Some(true), None) => Some(false),
            _ => None,
        };
        if let Some(checked) = effective_change {
            explicitly_changed_targets.insert(key, (edited_path.clone(), checked));
        }
    }

    let mut planned_updates: BTreeMap<WorkspacePath, String> = BTreeMap::new();
    let mut targets_to_fan_out: BTreeMap<WorkspacePath, bool> = BTreeMap::new();

    // Helper to load the latest markdown for a live path.
    let load_latest_body = |store: &CheckpointStore,
                            path: &WorkspacePath,
                            planned: &BTreeMap<WorkspacePath, String>|
     -> Result<Option<String>> {
        let key = path.comparison_key();
        if deleted_keys.contains(&key) {
            return Ok(None);
        }
        if let Some(md) = planned.get(path) {
            return Ok(Some(md.clone()));
        }
        if let Some(ov) = staged_overrides.get(path) {
            return Ok(ov.clone());
        }
        if let Some((_, _, after_md)) = edited_notes
            .iter()
            .rev()
            .find(|(p, _, _)| p.comparison_key() == key)
        {
            return Ok(Some(after_md.clone()));
        }
        if let Some((_, room)) = path_to_room.get(&key) {
            return store.read_note_markdown(room);
        }
        Ok(None)
    };

    // Phase A: host checklist flip -> target `checked` property.
    for (edited_path, before_md, after_md) in edited_notes {
        if deleted_keys.contains(&edited_path.comparison_key()) {
            continue;
        }
        let flips =
            diff_linked_checklist_states(edited_path, before_md.as_deref(), after_md, &resolver);
        for (target_path, new_checked) in flips {
            let target_key = target_path.comparison_key();
            if deleted_keys.contains(&target_key)
                || explicitly_changed_targets.contains_key(&target_key)
            {
                continue;
            }
            let Some(canonical_target) = live_paths_by_key.get(&target_key).cloned() else {
                continue;
            };
            let Some(current_target_md) =
                load_latest_body(store, &canonical_target, &planned_updates)?
            else {
                continue;
            };
            if read_checked_property(&current_target_md) != Some(new_checked) {
                let updated_target_md =
                    set_boolean_property(&current_target_md, CHECKED_PROPERTY_KEY, new_checked);
                if updated_target_md != current_target_md {
                    planned_updates.insert(canonical_target.clone(), updated_target_md);
                    targets_to_fan_out.insert(canonical_target, new_checked);
                }
            }
        }
    }

    // Queue explicit target changes for Phase B.
    for (_, (target_path, checked)) in explicitly_changed_targets {
        targets_to_fan_out.insert(target_path, checked);
    }

    if targets_to_fan_out.is_empty() {
        return Ok(planned_updates.into_iter().collect());
    }

    // Phase B: target `checked` change -> all backlinking hosts (including archived).
    let mut candidate_hosts: BTreeMap<String, WorkspacePath> = BTreeMap::new();
    let indexed_links = store.checklist_link_candidates()?;
    for (room, raw_target) in indexed_links {
        let Some(host_path) = room_to_path.get(&room) else {
            continue;
        };
        let host_key = host_path.comparison_key();
        if deleted_keys.contains(&host_key) {
            continue;
        }
        if let Some(resolved) = resolver.resolve_note_link(&raw_target, host_path)
            && targets_to_fan_out.contains_key(&resolved)
        {
            candidate_hosts.insert(host_key, host_path.clone());
        }
    }
    // Include staged creates/updates and edited_notes in case their checklist links aren't indexed yet.
    for (path, body_opt) in staged_overrides {
        if body_opt.is_some() {
            candidate_hosts.insert(path.comparison_key(), path.clone());
        }
    }
    for (path, _, _) in edited_notes {
        if !deleted_keys.contains(&path.comparison_key()) {
            candidate_hosts.insert(path.comparison_key(), path.clone());
        }
    }

    for (_, host_path) in candidate_hosts {
        let Some(mut current_md) = load_latest_body(store, &host_path, &planned_updates)? else {
            continue;
        };
        let mut modified = false;
        for (target_path, &checked) in &targets_to_fan_out {
            if let Some(rewritten) = rewrite_backlinking_checklists(
                &host_path,
                &current_md,
                target_path,
                checked,
                &resolver,
            ) {
                current_md = rewritten;
                modified = true;
            }
        }
        if modified {
            planned_updates.insert(host_path, current_md);
        }
    }

    Ok(planned_updates.into_iter().collect())
}

/// Applies planned checked-sync updates directly to `CheckpointStore` and (when folder-backed)
/// projects them through a non-flushing path so disk projection cannot re-enter checked sync.
/// Returns the final `(path, markdown)` for every modified note (including any external disk merge).
pub fn apply_checked_sync_updates(
    store: &mut CheckpointStore,
    folder: Option<&MarkdownRoot>,
    updates: &[(WorkspacePath, String)],
) -> Result<Vec<(WorkspacePath, String)>> {
    if updates.is_empty() {
        return Ok(Vec::new());
    }
    let catalog_doc = store.load(CATALOG_ROOM)?;
    let catalog = Catalog::load(&catalog_doc.document)?;
    let claims = catalog.claims();

    let mut checkpoints: Vec<(
        WorkspacePath,
        String,
        crate::checkpoint::RoomCheckpoint,
        String,
    )> = Vec::new();
    for (path, markdown) in updates {
        let Some(entry) = claims.get(&path.comparison_key()).and_then(|g| g.first()) else {
            continue;
        };
        let room = format!("note/{}", entry.document);
        let cp = store.load(&room)?;
        if crate::workspace::read_note_content(&cp.document) == *markdown {
            continue;
        }
        crate::workspace::write_note_content(&cp.document, markdown)?;
        checkpoints.push((path.clone(), room, cp, markdown.clone()));
    }
    if checkpoints.is_empty() {
        return Ok(Vec::new());
    }
    {
        let refs: Vec<(&str, &crate::checkpoint::RoomCheckpoint)> = checkpoints
            .iter()
            .map(|(_, room, cp, _)| (room.as_str(), cp))
            .collect();
        store.save_all(&refs)?;
    }

    let mut applied = Vec::with_capacity(checkpoints.len());
    for (path, room, cp, mut markdown) in checkpoints {
        if let Some(files) = folder {
            let mut projection = FolderProjection::new(store, files);
            if let Some(reconciled) =
                projection.project_or_reconcile_room_at_path_no_checked_sync(&room, &path, &cp)?
            {
                markdown = reconciled;
            }
        }
        applied.push((path, markdown));
    }
    Ok(applied)
}

/// Deterministically resolves concurrent catalog conflicts (multiple active
/// UUIDs claiming the same case-folded path) by keeping the lowest UUID at
/// the original path and moving each losing note to a deterministic
/// non-colliding conflict path once its document is available locally.
pub fn resolve_catalog_conflicts(store: &mut CheckpointStore) -> Result<bool> {
    let catalog_doc = store.load(CATALOG_ROOM)?;
    let mut catalog = Catalog::load(&catalog_doc.document)?;
    resolve_catalog_conflicts_in_doc(store, &catalog_doc, &mut catalog)
}

pub fn resolve_catalog_conflicts_in_doc(
    store: &mut CheckpointStore,
    catalog_doc: &RoomCheckpoint,
    catalog: &mut Catalog,
) -> Result<bool> {
    let claims = catalog.claims();
    let mut used_keys: BTreeSet<String> = claims.keys().cloned().collect();
    let mut planned_moves: Vec<(Uuid, WorkspacePath)> = Vec::new();

    for group in claims.values() {
        if group.len() <= 1 {
            continue;
        }
        for loser in &group[1..] {
            let loser_room = format!("note/{}", loser.document);
            if !store.has_document(&loser_room)? {
                continue;
            }
            let disambiguated = disambiguated_note_path(&loser.path, loser.document, &used_keys)?;
            used_keys.insert(disambiguated.comparison_key());
            planned_moves.push((loser.document, disambiguated));
        }
    }
    if planned_moves.is_empty() {
        return Ok(false);
    }

    for (document, disambiguated) in planned_moves {
        catalog.move_path(&catalog_doc.document, document, &disambiguated, None)?;
        catalog.record_move(document, disambiguated);
    }
    store.save_all(&[(CATALOG_ROOM, catalog_doc)])?;
    Ok(true)
}

fn disambiguated_note_path(
    original: &WorkspacePath,
    id: Uuid,
    used_keys: &BTreeSet<String>,
) -> Result<WorkspacePath> {
    let (stem, ext) = original
        .as_str()
        .rsplit_once('.')
        .unwrap_or((original.as_str(), "md"));
    let short = id.simple().to_string();
    let short = &short[..8];
    let first = WorkspacePath::parse(&format!("{stem}-conflict-{short}.{ext}"))?;
    if !used_keys.contains(&first.comparison_key()) {
        return Ok(first);
    }
    for n in 2..=1000 {
        let candidate = WorkspacePath::parse(&format!("{stem}-conflict-{short}-{n}.{ext}"))?;
        if !used_keys.contains(&candidate.comparison_key()) {
            return Ok(candidate);
        }
    }
    bail!("could not find a unique conflict path")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        logical_path::{format_markdown_destination, parse_standalone_attachment_line},
        workspace::CATALOG_ROOM,
    };
    use tempfile::tempdir;

    #[test]
    fn propose_asset_path_sanitizes_dedups_and_disambiguates() {
        let h1 = blake3::hash(b"same").to_hex().to_string();
        let h2 = blake3::hash(b"diff").to_hex().to_string();

        // Sanitizes forbidden chars, NFD, reserved names, rejects .md
        let p = AssetPath::propose_in_dir("path1", "Q&A?:final (1).pdf", &[], &h1).unwrap();
        assert_eq!(p.as_str(), "path1/Q&A--final (1).pdf");
        assert!(AssetPath::propose_in_dir("path1", "notes.md", &[], &h1).is_err());
        let reserved = AssetPath::propose_in_dir("", "CON.txt", &[], &h1).unwrap();
        assert_eq!(reserved.as_str(), "CON-file.txt");

        // Same hash reuses path; different hash appends -2
        let existing = vec![("path1/photo.jpg".to_owned(), h1.clone())];
        let reused = AssetPath::propose_in_dir("path1", "photo.jpg", &existing, &h1).unwrap();
        assert_eq!(reused.as_str(), "path1/photo.jpg");
        let disambig = AssetPath::propose_in_dir("path1", "photo.jpg", &existing, &h2).unwrap();
        assert_eq!(disambig.as_str(), "path1/photo-2.jpg");
    }

    #[test]
    fn angle_bracket_attachment_line_round_trips_parens_and_spaces() {
        let dest = format_markdown_destination("path1/Q3 Report (Final).pdf");
        assert_eq!(dest, "<path1/Q3 Report (Final).pdf>");
        let line = format!("![Q3 Report]({dest})");
        let parsed = parse_standalone_attachment_line(&line).unwrap();
        assert_eq!(
            parsed,
            (
                "Q3 Report".to_owned(),
                "path1/Q3 Report (Final).pdf".to_owned()
            )
        );
    }

    #[test]
    fn move_and_delete_notes_relocate_and_cleanup_companion_assets() -> Result<()> {
        let tmp = tempdir()?;
        let state = tmp.path().join("state.sqlite");
        let mut store = CheckpointStore::open(&state)?;

        let save_note = |store: &mut CheckpointStore, path: &str, body: &str| -> Result<()> {
            let wp = WorkspacePath::parse(path)?;
            let cat_doc = store.load(CATALOG_ROOM)?;
            let cat = Catalog::load(&cat_doc.document)?;
            let id = Uuid::new_v4();
            cat.insert(&cat_doc.document, id, &wp)?;
            let room = format!("note/{id}");
            let cp = store.load(&room)?;
            crate::workspace::write_note_content(&cp.document, body)?;
            store.save_all(&[(room.as_str(), &cp), (CATALOG_ROOM, &cat_doc)])?;
            Ok(())
        };

        save_note(
            &mut store,
            "path1.md",
            "# Path 1\n\n![pic](<path1/photo (1).jpg>)\n",
        )?;
        save_note(
            &mut store,
            "other.md",
            "# Other\n\nSee [pic](<path1/photo (1).jpg>) and [ref](path1/shared.pdf).\n",
        )?;

        let src_jpg = tmp.path().join("photo (1).jpg");
        std::fs::write(&src_jpg, b"jpeg-bytes")?;
        import_asset_from_file(
            &mut store,
            None,
            &src_jpg,
            &AssetPath::parse("path1/photo (1).jpg")?,
        )?;
        let src_pdf = tmp.path().join("shared.pdf");
        std::fs::write(&src_pdf, b"pdf-bytes")?;
        import_asset_from_file(
            &mut store,
            None,
            &src_pdf,
            &AssetPath::parse("path1/shared.pdf")?,
        )?;

        // Move path1.md -> archive/path1.md
        let outcome = move_note_tree(&mut store, None, "path1.md", None, false, "archive")?;
        assert_eq!(outcome.primary_new_path, "archive/path1.md");
        assert_eq!(
            outcome
                .asset_mapping
                .get("path1/photo (1).jpg")
                .map(String::as_str),
            Some("archive/path1/photo (1).jpg")
        );

        let notes = load_all_live_notes(&store)?;
        assert!(
            notes["archive/path1.md"].contains("![pic](<path1/photo (1).jpg>)"),
            "moved note link: {}",
            notes["archive/path1.md"]
        );
        assert!(
            notes["other.md"].contains("[pic](<archive/path1/photo (1).jpg>)"),
            "cross-note plain link: {}",
            notes["other.md"]
        );
        assert!(
            !notes["other.md"].contains(".jpg.md"),
            "must never append .md to asset link: {}",
            notes["other.md"]
        );

        // Delete archive/path1.md: photo (1).jpg is still referenced by other.md -> preserved;
        // add an unreferenced asset archive/path1/orphan.txt -> tombstoned on delete.
        let src_orphan = tmp.path().join("orphan.txt");
        std::fs::write(&src_orphan, b"orphan")?;
        import_asset_from_file(
            &mut store,
            None,
            &src_orphan,
            &AssetPath::parse("archive/path1/orphan.txt")?,
        )?;
        delete_notes_with_assets(&mut store, None, &["archive/path1.md".to_owned()])?;
        let live_after = live_assets_map(&store)?;
        assert!(live_after.contains_key(&key_fold("archive/path1/photo (1).jpg")));
        assert!(!live_after.contains_key(&key_fold("archive/path1/orphan.txt")));

        // Folder icon ignores icon.png when referenced in owning note body
        save_note(&mut store, "proj.md", "# Proj\n\n![Logo](proj/icon.png)\n")?;
        let src_icon = tmp.path().join("icon.png");
        std::fs::write(&src_icon, b"png")?;
        import_asset_from_file(
            &mut store,
            None,
            &src_icon,
            &AssetPath::parse("proj/icon.png")?,
        )?;
        let icons = folder_icon_assets(&store)?;
        assert!(!icons.contains_key("proj"));

        Ok(())
    }

    #[test]
    fn resolve_note_attachments_filters_kind_and_materializes_only_when_requested() -> Result<()> {
        let tmp = tempdir()?;
        let state = tmp.path().join("state.sqlite");
        let mut store = CheckpointStore::open(&state)?;

        let wp = WorkspacePath::parse("inbox/voice.md")?;
        let cat_doc = store.load(CATALOG_ROOM)?;
        let cat = Catalog::load(&cat_doc.document)?;
        let id = Uuid::new_v4();
        cat.insert(&cat_doc.document, id, &wp)?;
        let room = format!("note/{id}");
        let cp = store.load(&room)?;
        let body = "# Voice note\n\n![Clip](<voice/memo (1).m4a>)\n![Pic](voice/snap.png)\n![Remote](https://example.com/clip.m4a)\n";
        crate::workspace::write_note_content(&cp.document, body)?;
        store.save_all(&[(room.as_str(), &cp), (CATALOG_ROOM, &cat_doc)])?;

        let src_audio = tmp.path().join("memo (1).m4a");
        std::fs::write(&src_audio, b"m4a-audio-bytes")?;
        let (_, audio_hash, audio_len) = import_asset_from_file(
            &mut store,
            None,
            &src_audio,
            &AssetPath::parse("inbox/voice/memo (1).m4a")?,
        )?;
        let expected_audio_hex = blake3::Hash::from_bytes(audio_hash).to_hex().to_string();

        let src_img = tmp.path().join("snap.png");
        std::fs::write(&src_img, b"png-bytes")?;
        import_asset_from_file(
            &mut store,
            None,
            &src_img,
            &AssetPath::parse("inbox/voice/snap.png")?,
        )?;

        let without_materialize =
            resolve_note_attachments(&mut store, &wp, body, Some(AttachmentKind::Audio), false)?;
        assert_eq!(without_materialize.len(), 1);
        assert_eq!(without_materialize[0].kind, AttachmentKind::Audio);
        assert_eq!(
            without_materialize[0].asset_path,
            "inbox/voice/memo (1).m4a"
        );
        assert_eq!(
            without_materialize[0].blake3_hash.as_deref(),
            Some(expected_audio_hex.as_str())
        );
        assert_eq!(without_materialize[0].byte_len, Some(audio_len));
        assert_eq!(without_materialize[0].local_path, None);

        let with_materialize =
            resolve_note_attachments(&mut store, &wp, body, Some(AttachmentKind::Audio), true)?;
        assert_eq!(with_materialize.len(), 1);
        let local_path = with_materialize[0]
            .local_path
            .as_deref()
            .expect("expected materialized local_path");
        assert_eq!(std::fs::read(local_path)?, b"m4a-audio-bytes");

        Ok(())
    }

    #[test]
    fn resolve_catalog_conflicts_commits_multiple_conflicts_atomically() -> Result<()> {
        let tmp = tempdir()?;
        let mut store = CheckpointStore::open(&tmp.path().join("state.sqlite"))?;

        let id_a1 = Uuid::from_u128(1);
        let id_a2 = Uuid::from_u128(2);
        let id_b1 = Uuid::from_u128(3);
        let id_b2 = Uuid::from_u128(4);
        let id_b3 = Uuid::from_u128(5);
        let id_c = Uuid::from_u128(6);
        let id_missing = Uuid::from_u128(7);

        let alpha = WorkspacePath::parse("alpha.md")?;
        let alpha_upper = WorkspacePath::parse("Alpha.md")?;
        let beta = WorkspacePath::parse("nested/beta.md")?;
        let gamma = WorkspacePath::parse("gamma.md")?;

        let cat_doc = store.load(CATALOG_ROOM)?;
        let cat = Catalog::load(&cat_doc.document)?;
        cat.insert(&cat_doc.document, id_a1, &alpha)?;
        cat.insert(&cat_doc.document, id_a2, &alpha_upper)?;
        cat.insert(&cat_doc.document, id_b1, &beta)?;
        cat.insert(&cat_doc.document, id_b2, &beta)?;
        cat.insert(&cat_doc.document, id_b3, &beta)?;
        cat.insert(&cat_doc.document, id_c, &gamma)?;
        cat.insert(&cat_doc.document, id_missing, &beta)?;

        let notes = [
            (id_a1, "# Alpha 1\n"),
            (id_a2, "# Alpha 2\n"),
            (id_b1, "# Beta 1\n"),
            (id_b2, "# Beta 2\n"),
            (id_b3, "# Beta 3\n"),
            (id_c, "# Gamma\n"),
        ];
        let mut staged: Vec<(String, RoomCheckpoint)> = Vec::with_capacity(notes.len());
        for (id, body) in notes {
            let room = format!("note/{id}");
            let cp = store.load(&room)?;
            crate::workspace::write_note_content(&cp.document, body)?;
            staged.push((room, cp));
        }
        let mut writes: Vec<(&str, &RoomCheckpoint)> = staged
            .iter()
            .map(|(room, cp)| (room.as_str(), cp))
            .collect();
        writes.push((CATALOG_ROOM, &cat_doc));
        store.save_all(&writes)?;

        let commit_seq_before = store.commit_seq();
        assert!(resolve_catalog_conflicts(&mut store)?);
        assert_eq!(store.commit_seq(), commit_seq_before + 1);

        let after_catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
        let by_id: HashMap<Uuid, WorkspacePath> = after_catalog
            .entries()
            .map(|e| (e.document, e.path.clone()))
            .collect();

        // Winners and non-conflicting notes stay at their original paths.
        assert_eq!(by_id.get(&id_a1), Some(&alpha));
        assert_eq!(by_id.get(&id_b1), Some(&beta));
        assert_eq!(by_id.get(&id_c), Some(&gamma));
        // Missing local document is deferred rather than moved.
        assert_eq!(by_id.get(&id_missing), Some(&beta));

        // All three local losers moved to distinct non-colliding conflict paths.
        let moved_a2 = by_id.get(&id_a2).expect("id_a2 present");
        let moved_b2 = by_id.get(&id_b2).expect("id_b2 present");
        let moved_b3 = by_id.get(&id_b3).expect("id_b3 present");
        assert!(moved_a2.as_str().starts_with("Alpha-conflict-"));
        assert!(moved_b2.as_str().starts_with("nested/beta-conflict-"));
        assert!(moved_b3.as_str().starts_with("nested/beta-conflict-"));

        let resolved_keys: HashSet<String> = [id_a1, id_a2, id_b1, id_b2, id_b3, id_c]
            .into_iter()
            .map(|id| by_id[&id].comparison_key())
            .collect();
        assert_eq!(resolved_keys.len(), 6);

        // Every note's content is preserved untouched.
        for (id, expected_body) in notes {
            let cp = store.load(&format!("note/{id}"))?;
            assert_eq!(
                crate::workspace::read_note_content(&cp.document),
                expected_body
            );
        }

        // Idempotent second run does not touch SQLite or bump commit_seq.
        assert!(!resolve_catalog_conflicts(&mut store)?);
        assert_eq!(store.commit_seq(), commit_seq_before + 1);

        Ok(())
    }
}
