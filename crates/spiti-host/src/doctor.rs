use std::collections::{BTreeMap, HashMap, HashSet};
use std::sync::Arc;

use anyhow::Result;
use notes_peer::LocalNotes;
use notes_peer::checkpoint::CheckpointStore;
use notes_peer::link_rewrite::{ReferencedAsset, referenced_assets_in_body, relative_posix_path};
use notes_peer::logical_path::format_markdown_destination;
use notes_peer::markdown::MarkdownRoot;
use notes_peer::workspace::{ASSETS_ROOM, AssetEntry, AssetsCatalog, CATALOG_ROOM, Catalog};
use notes_peer::workspace_ops::{
    import_asset_from_file, live_assets_in_checkpoint, relocate_assets,
};
use notes_peer::workspace_path::{AssetPath, WorkspacePath};
use serde::{Deserialize, Serialize};
use tokio::sync::Mutex;

use crate::note_edit::write_live_note_to_store;
use crate::workspace_peer::FolderWorkspace;

#[derive(Debug, Clone, Copy, Default, Serialize, Deserialize)]
pub struct DoctorOptions {
    #[serde(default)]
    pub fix: bool,
    #[serde(default)]
    pub prune_orphans: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DoctorSeverity {
    Error,
    Warning,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DoctorIssueKind {
    BrokenAttachment,
    MissingBlob,
    OrphanedAsset,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DoctorIssue {
    pub kind: DoctorIssueKind,
    pub severity: DoctorSeverity,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub note: Option<String>,
    pub asset_path: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub target: Option<String>,
    pub message: String,
    pub fixable: bool,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub candidates: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DoctorFix {
    pub kind: DoctorIssueKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub note: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub to: Option<String>,
    pub action: String,
    pub message: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DoctorReport {
    pub healthy: bool,
    pub fix_applied: bool,
    pub checked_notes: usize,
    pub checked_assets: usize,
    pub error_count: usize,
    pub warning_count: usize,
    pub fixed_count: usize,
    pub fixed: Vec<DoctorFix>,
    pub issues: Vec<DoctorIssue>,
}

#[derive(Debug, Clone)]
enum RecoveryCandidate {
    CatalogAsset(AssetPath),
    DiskFile(String),
}

struct LiveNoteSnapshot {
    storage: WorkspacePath,
    logical: String,
    companion_dir: String,
    markdown: String,
}

struct BrokenRef {
    note_storage: WorkspacePath,
    note_logical: String,
    note_companion_dir: String,
    referenced: ReferencedAsset,
}

/// Runs workspace integrity diagnostics and optional safe repairs.
pub async fn run_doctor(
    workspace: Arc<FolderWorkspace>,
    peer: &LocalNotes,
    edit_lock: &Mutex<()>,
    options: DoctorOptions,
) -> Result<DoctorReport> {
    let _guard = if options.fix {
        Some(edit_lock.lock().await)
    } else {
        None
    };

    let (report, changed) = tokio::task::spawn_blocking(move || -> Result<(DoctorReport, bool)> {
        workspace.with_checkpoint(|store, files| run_doctor_sync(store, files, options))
    })
    .await??;

    if changed {
        peer.nudge_sync();
    }

    Ok(report)
}

pub fn run_doctor_sync(
    store: &mut CheckpointStore,
    files: &MarkdownRoot,
    options: DoctorOptions,
) -> Result<(DoctorReport, bool)> {
    let mut fixed = Vec::new();
    let mut changed = false;

    if options.fix {
        changed |= apply_broken_attachment_fixes(store, files, &mut fixed)?;
        changed |= apply_missing_blob_fixes(store, files, &mut fixed)?;
        if options.prune_orphans {
            changed |= apply_prune_orphans(store, files, &mut fixed)?;
        }
    }

    let (checked_notes, checked_assets, issues) = inspect_workspace(store, files)?;
    let error_count = issues
        .iter()
        .filter(|i| i.severity == DoctorSeverity::Error)
        .count();
    let warning_count = issues
        .iter()
        .filter(|i| i.severity == DoctorSeverity::Warning)
        .count();

    let report = DoctorReport {
        healthy: error_count == 0,
        fix_applied: options.fix && !fixed.is_empty(),
        checked_notes,
        checked_assets,
        error_count,
        warning_count,
        fixed_count: fixed.len(),
        fixed,
        issues,
    };

    Ok((report, changed))
}

fn load_live_notes(store: &mut CheckpointStore) -> Result<Vec<LiveNoteSnapshot>> {
    if !store.contains(CATALOG_ROOM)? {
        return Ok(Vec::new());
    }
    let file_catalog = store.file_catalog()?;
    let resolver = file_catalog.resolver();
    let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
    let entries: Vec<_> = catalog.entries().collect();
    let rooms: Vec<String> = entries
        .iter()
        .map(|entry| format!("note/{}", entry.document))
        .collect();
    let room_refs: Vec<&str> = rooms.iter().map(String::as_str).collect();
    let mut indexed = store.read_notes_markdown_for_rooms(&room_refs)?;
    let mut notes = Vec::new();
    for (entry, room) in entries.into_iter().zip(rooms) {
        let markdown = match indexed.remove(&room) {
            Some(content) => content.markdown,
            None => store.read_note_markdown(&room)?.unwrap_or_default(),
        };
        let logical = resolver
            .logical_for_storage(&entry.path)
            .as_str()
            .to_owned();
        let companion_dir = resolver.companion_dir_for_storage(&entry.path);
        notes.push(LiveNoteSnapshot {
            storage: entry.path,
            logical,
            companion_dir,
            markdown,
        });
    }
    notes.sort_by(|a, b| a.logical.cmp(&b.logical));
    Ok(notes)
}

fn load_assets(
    store: &CheckpointStore,
) -> Result<(HashMap<String, AssetPath>, BTreeMap<String, AssetEntry>)> {
    if !store.contains(ASSETS_ROOM)? {
        return Ok((HashMap::new(), BTreeMap::new()));
    }
    let checkpoint = store.load(ASSETS_ROOM)?;
    let live = live_assets_in_checkpoint(&checkpoint)?;
    let catalog = AssetsCatalog::load(&checkpoint.document)?;
    let by_key: BTreeMap<String, AssetEntry> = catalog
        .entries()
        .map(|entry| (entry.path.comparison_key(), entry))
        .collect();
    Ok((live, by_key))
}

fn scan_references(
    store: &mut CheckpointStore,
    notes: &[LiveNoteSnapshot],
    live_assets: &HashMap<String, AssetPath>,
    assets_by_key: &BTreeMap<String, AssetEntry>,
) -> Result<(HashSet<String>, Vec<BrokenRef>)> {
    let file_catalog = store.file_catalog()?;
    let resolver = file_catalog.resolver();
    let mut referenced_keys = HashSet::new();
    let mut broken = Vec::new();

    for note in notes {
        let refs = referenced_assets_in_body(&note.markdown, &note.storage, resolver, live_assets);
        for r in refs {
            let key = r.asset_path.comparison_key();
            if assets_by_key.contains_key(&key) {
                referenced_keys.insert(key);
            } else {
                broken.push(BrokenRef {
                    note_storage: note.storage.clone(),
                    note_logical: note.logical.clone(),
                    note_companion_dir: note.companion_dir.clone(),
                    referenced: r,
                });
            }
        }
    }
    Ok((referenced_keys, broken))
}

fn asset_basename(path: &str) -> &str {
    path.rsplit('/').next().unwrap_or(path)
}

fn build_candidate_indexes(
    files: &MarkdownRoot,
    assets_by_key: &BTreeMap<String, AssetEntry>,
    referenced_keys: &HashSet<String>,
) -> Result<(
    HashMap<String, Vec<AssetPath>>,
    HashMap<String, Vec<String>>,
)> {
    let mut unreferenced_catalog: HashMap<String, Vec<AssetPath>> = HashMap::new();
    for (key, entry) in assets_by_key {
        if !referenced_keys.contains(key) {
            let bn = asset_basename(entry.path.as_str()).to_ascii_lowercase();
            unreferenced_catalog
                .entry(bn)
                .or_default()
                .push(entry.path.clone());
        }
    }

    let mut disk_by_basename: HashMap<String, Vec<String>> = HashMap::new();
    for rel in files.list_assets()? {
        if let Ok(ap) = AssetPath::parse(&rel)
            && referenced_keys.contains(&ap.comparison_key())
        {
            continue;
        }
        let bn = asset_basename(&rel).to_ascii_lowercase();
        disk_by_basename.entry(bn).or_default().push(rel);
    }

    Ok((unreferenced_catalog, disk_by_basename))
}

fn find_candidates(
    broken: &BrokenRef,
    unreferenced_catalog: &HashMap<String, Vec<AssetPath>>,
    disk_by_basename: &HashMap<String, Vec<String>>,
) -> Vec<RecoveryCandidate> {
    let bn = asset_basename(broken.referenced.asset_path.as_str()).to_ascii_lowercase();
    if let Some(matches) = unreferenced_catalog.get(&bn)
        && !matches.is_empty()
    {
        return matches
            .iter()
            .cloned()
            .map(RecoveryCandidate::CatalogAsset)
            .collect();
    }
    if let Some(matches) = disk_by_basename.get(&bn)
        && !matches.is_empty()
    {
        return matches
            .iter()
            .cloned()
            .map(RecoveryCandidate::DiskFile)
            .collect();
    }
    Vec::new()
}

fn desired_asset_target(broken: &BrokenRef) -> Result<(AssetPath, Option<(String, String)>)> {
    if broken.referenced.target.starts_with("../") {
        let bn = asset_basename(broken.referenced.asset_path.as_str());
        let companion_rel = if broken.note_companion_dir.is_empty() {
            bn.to_owned()
        } else {
            format!("{}/{bn}", broken.note_companion_dir)
        };
        let desired_ap = AssetPath::parse(&companion_rel)?;
        let new_rel = relative_posix_path(broken.note_storage.as_str(), desired_ap.as_str());
        let formatted_new = format_markdown_destination(&new_rel);
        return Ok((
            desired_ap,
            Some((broken.referenced.target.clone(), formatted_new)),
        ));
    }
    Ok((broken.referenced.asset_path.clone(), None))
}

fn apply_broken_attachment_fixes(
    store: &mut CheckpointStore,
    files: &MarkdownRoot,
    fixed: &mut Vec<DoctorFix>,
) -> Result<bool> {
    let notes = load_live_notes(store)?;
    let (live_assets, assets_by_key) = load_assets(store)?;
    let (referenced_keys, broken_refs) =
        scan_references(store, &notes, &live_assets, &assets_by_key)?;
    if broken_refs.is_empty() {
        return Ok(false);
    }

    let (unreferenced_catalog, disk_by_basename) =
        build_candidate_indexes(files, &assets_by_key, &referenced_keys)?;

    let mut changed = false;
    let mut consumed_catalog_keys: HashSet<String> = HashSet::new();
    let mut note_markdown_rewrites: HashMap<String, (WorkspacePath, Vec<(String, String)>)> =
        HashMap::new();

    for broken in &broken_refs {
        let candidates = find_candidates(broken, &unreferenced_catalog, &disk_by_basename);
        if candidates.len() != 1 {
            continue;
        }
        let (desired_ap, rewrite) = desired_asset_target(broken)?;
        match &candidates[0] {
            RecoveryCandidate::CatalogAsset(old_ap) => {
                if !consumed_catalog_keys.insert(old_ap.comparison_key()) {
                    continue;
                }
                relocate_assets(store, Some(files), &[(old_ap.clone(), desired_ap.clone())])?;
                changed = true;
                fixed.push(DoctorFix {
                    kind: DoctorIssueKind::BrokenAttachment,
                    note: Some(broken.note_logical.clone()),
                    from: Some(old_ap.as_str().to_owned()),
                    to: Some(desired_ap.as_str().to_owned()),
                    action: "relocated_asset".to_owned(),
                    message: format!(
                        "Relocated {} -> {} for {}",
                        old_ap.as_str(),
                        desired_ap.as_str(),
                        broken.note_logical
                    ),
                });
            }
            RecoveryCandidate::DiskFile(rel_disk) => {
                let full_path = files.root_path().join(rel_disk);
                if !full_path.is_file() {
                    continue;
                }
                import_asset_from_file(store, Some(files), &full_path, &desired_ap)?;
                changed = true;
                fixed.push(DoctorFix {
                    kind: DoctorIssueKind::BrokenAttachment,
                    note: Some(broken.note_logical.clone()),
                    from: Some(rel_disk.clone()),
                    to: Some(desired_ap.as_str().to_owned()),
                    action: "imported_disk_asset".to_owned(),
                    message: format!(
                        "Imported {} -> {} for {}",
                        rel_disk,
                        desired_ap.as_str(),
                        broken.note_logical
                    ),
                });
            }
        }
        if let Some((old_target, new_target)) = rewrite {
            note_markdown_rewrites
                .entry(broken.note_storage.comparison_key())
                .or_insert_with(|| (broken.note_storage.clone(), Vec::new()))
                .1
                .push((old_target, new_target));
        }
    }

    if !note_markdown_rewrites.is_empty() {
        let notes_by_key: HashMap<String, &LiveNoteSnapshot> = notes
            .iter()
            .map(|n| (n.storage.comparison_key(), n))
            .collect();
        for (key, (storage, rewrites)) in note_markdown_rewrites {
            let Some(note) = notes_by_key.get(&key) else {
                continue;
            };
            let mut updated = note.markdown.clone();
            for (old_target, new_target) in rewrites {
                let old_formatted = format_markdown_destination(&old_target);
                updated = updated.replace(&format!("({old_target})"), &format!("({new_target})"));
                if old_formatted != old_target {
                    updated =
                        updated.replace(&format!("({old_formatted})"), &format!("({new_target})"));
                }
            }
            if updated != note.markdown {
                write_live_note_to_store(store, files, &storage, &updated, Some("spiti doctor"))?;
                changed = true;
            }
        }
    }

    Ok(changed)
}

fn apply_missing_blob_fixes(
    store: &mut CheckpointStore,
    files: &MarkdownRoot,
    fixed: &mut Vec<DoctorFix>,
) -> Result<bool> {
    let (_, assets_by_key) = load_assets(store)?;
    let mut changed = false;

    for entry in assets_by_key.values() {
        if store.blob_store().has_blob(&entry.blake3_hash) {
            continue;
        }
        let Some((hash, _)) = files.fingerprint_asset(&entry.path).ok().flatten() else {
            continue;
        };
        if *hash.as_bytes() != entry.blake3_hash {
            continue;
        }
        let Some(mut file) = files.open_asset(&entry.path).ok().flatten() else {
            continue;
        };
        let _ = store.blob_store().ingest_reader(&mut file)?;
        changed = true;
        fixed.push(DoctorFix {
            kind: DoctorIssueKind::MissingBlob,
            note: None,
            from: Some(entry.path.as_str().to_owned()),
            to: Some(entry.blake3_hex()),
            action: "restored_blob".to_owned(),
            message: format!("Restored missing local blob for {}", entry.path.as_str()),
        });
    }

    if changed {
        store.record_blob_arrival()?;
    }

    Ok(changed)
}

fn apply_prune_orphans(
    store: &mut CheckpointStore,
    files: &MarkdownRoot,
    fixed: &mut Vec<DoctorFix>,
) -> Result<bool> {
    if !store.contains(ASSETS_ROOM)? {
        return Ok(false);
    }
    let notes = load_live_notes(store)?;
    let (live_assets, assets_by_key) = load_assets(store)?;
    let (referenced_keys, _) = scan_references(store, &notes, &live_assets, &assets_by_key)?;

    let orphans: Vec<AssetEntry> = assets_by_key
        .into_iter()
        .filter(|(key, _)| !referenced_keys.contains(key))
        .map(|(_, entry)| entry)
        .collect();
    if orphans.is_empty() {
        return Ok(false);
    }

    let assets_doc = store.load(ASSETS_ROOM)?;
    let catalog = AssetsCatalog::load(&assets_doc.document)?;

    for entry in &orphans {
        catalog.tombstone(&assets_doc.document, entry.document)?;
        let _ = files
            .remove_asset_if_unmodified(&entry.path, blake3::Hash::from_bytes(entry.blake3_hash));
        fixed.push(DoctorFix {
            kind: DoctorIssueKind::OrphanedAsset,
            note: None,
            from: Some(entry.path.as_str().to_owned()),
            to: None,
            action: "pruned_orphan".to_owned(),
            message: format!("Pruned unreferenced asset {}", entry.path.as_str()),
        });
    }
    store.save(ASSETS_ROOM, &assets_doc)?;
    Ok(true)
}

fn inspect_workspace(
    store: &mut CheckpointStore,
    files: &MarkdownRoot,
) -> Result<(usize, usize, Vec<DoctorIssue>)> {
    let notes = load_live_notes(store)?;
    let (live_assets, assets_by_key) = load_assets(store)?;
    let (referenced_keys, broken_refs) =
        scan_references(store, &notes, &live_assets, &assets_by_key)?;
    let (unreferenced_catalog, disk_by_basename) =
        build_candidate_indexes(files, &assets_by_key, &referenced_keys)?;

    let mut issues = Vec::new();

    for broken in &broken_refs {
        let candidates = find_candidates(broken, &unreferenced_catalog, &disk_by_basename);
        let candidate_paths: Vec<String> = candidates
            .iter()
            .map(|c| match c {
                RecoveryCandidate::CatalogAsset(ap) => ap.as_str().to_owned(),
                RecoveryCandidate::DiskFile(rel) => rel.clone(),
            })
            .collect();
        let fixable = candidate_paths.len() == 1;
        let message = if fixable {
            format!(
                "Broken attachment in {} (missing {}); recoverable from {}",
                broken.note_logical,
                broken.referenced.asset_path.as_str(),
                candidate_paths[0]
            )
        } else if candidate_paths.is_empty() {
            format!(
                "Broken attachment in {} (missing {}; no local recovery candidate found)",
                broken.note_logical,
                broken.referenced.asset_path.as_str()
            )
        } else {
            format!(
                "Broken attachment in {} (missing {}; {} ambiguous candidates)",
                broken.note_logical,
                broken.referenced.asset_path.as_str(),
                candidate_paths.len()
            )
        };
        issues.push(DoctorIssue {
            kind: DoctorIssueKind::BrokenAttachment,
            severity: DoctorSeverity::Error,
            note: Some(broken.note_logical.clone()),
            asset_path: broken.referenced.asset_path.as_str().to_owned(),
            target: Some(broken.referenced.target.clone()),
            message,
            fixable,
            candidates: candidate_paths,
        });
    }

    for entry in assets_by_key.values() {
        if !store.blob_store().has_blob(&entry.blake3_hash) {
            let disk_recoverable = files
                .fingerprint_asset(&entry.path)
                .ok()
                .flatten()
                .is_some_and(|(hash, _)| *hash.as_bytes() == entry.blake3_hash);
            let message = if disk_recoverable {
                format!(
                    "Missing local blob for {} (recoverable from matching disk file)",
                    entry.path.as_str()
                )
            } else {
                format!(
                    "Missing local blob for {} (hash {}; requires peer sync)",
                    entry.path.as_str(),
                    entry.blake3_hex()
                )
            };
            issues.push(DoctorIssue {
                kind: DoctorIssueKind::MissingBlob,
                severity: DoctorSeverity::Error,
                note: None,
                asset_path: entry.path.as_str().to_owned(),
                target: None,
                message,
                fixable: disk_recoverable,
                candidates: if disk_recoverable {
                    vec![entry.path.as_str().to_owned()]
                } else {
                    Vec::new()
                },
            });
        }
    }

    for (key, entry) in &assets_by_key {
        if !referenced_keys.contains(key) {
            issues.push(DoctorIssue {
                kind: DoctorIssueKind::OrphanedAsset,
                severity: DoctorSeverity::Warning,
                note: None,
                asset_path: entry.path.as_str().to_owned(),
                target: None,
                message: format!("Unreferenced asset in catalog: {}", entry.path.as_str()),
                fixable: true,
                candidates: Vec::new(),
            });
        }
    }

    Ok((notes.len(), assets_by_key.len(), issues))
}

#[cfg(test)]
mod tests {
    use super::*;
    use notes_peer::workspace::CATALOG_ROOM;
    use tempfile::tempdir;
    use uuid::Uuid;

    fn make_workspace() -> Result<(tempfile::TempDir, CheckpointStore, MarkdownRoot)> {
        let dir = tempdir()?;
        let state = dir.path().join("workspace.sqlite");
        let md_dir = dir.path().join("markdown");
        std::fs::create_dir_all(&md_dir)?;
        let mut store = CheckpointStore::open(&state)?;
        let cat_doc = store.load(CATALOG_ROOM)?;
        store.save(CATALOG_ROOM, &cat_doc)?;
        let files = MarkdownRoot::open(&md_dir)?;
        Ok((dir, store, files))
    }

    fn write_note(
        store: &mut CheckpointStore,
        files: &MarkdownRoot,
        path: &str,
        body: &str,
    ) -> Result<()> {
        let wp = WorkspacePath::parse(path)?;
        write_live_note_to_store(store, files, &wp, body, None)?;
        Ok(())
    }

    fn register_asset(
        store: &mut CheckpointStore,
        files: &MarkdownRoot,
        asset_path: &str,
        bytes: &[u8],
    ) -> Result<[u8; 32]> {
        let ap = AssetPath::parse(asset_path)?;
        let tmp = tempfile::NamedTempFile::new()?;
        std::fs::write(tmp.path(), bytes)?;
        import_asset_from_file(store, Some(files), tmp.path(), &ap)?;
        let hash = *blake3::hash(bytes).as_bytes();
        Ok(hash)
    }

    #[test]
    fn detects_and_relocates_orphaned_catalog_asset_after_broken_move() -> Result<()> {
        let (_dir, mut store, files) = make_workspace()?;
        // Simulate a note moved from projects/work/foo.md to projects/work/nav/foo.md
        // while its companion asset stayed at projects/work/foo/shot.png.
        register_asset(
            &mut store,
            &files,
            "projects/work/foo/shot.png",
            b"fake-png-bytes",
        )?;
        write_note(
            &mut store,
            &files,
            "projects/work/nav/foo.md",
            "# Foo\n\n![Shot](foo/shot.png)\n",
        )?;

        let (check, changed) = run_doctor_sync(&mut store, &files, DoctorOptions::default())?;
        assert!(!changed);
        assert!(!check.healthy);
        assert_eq!(check.error_count, 1);
        assert_eq!(check.warning_count, 1);
        assert_eq!(check.issues[0].kind, DoctorIssueKind::BrokenAttachment);
        assert!(check.issues[0].fixable);
        assert_eq!(
            check.issues[0].candidates,
            vec!["projects/work/foo/shot.png"]
        );

        let (repaired, changed) = run_doctor_sync(
            &mut store,
            &files,
            DoctorOptions {
                fix: true,
                prune_orphans: false,
            },
        )?;
        assert!(changed);
        assert!(repaired.healthy);
        assert_eq!(repaired.error_count, 0);
        assert_eq!(repaired.warning_count, 0);
        assert_eq!(repaired.fixed_count, 1);
        assert_eq!(repaired.fixed[0].action, "relocated_asset");
        Ok(())
    }

    #[test]
    fn imports_disk_only_asset_and_rewrites_double_move_parent_target() -> Result<()> {
        let (_dir, mut store, files) = make_workspace()?;
        // Disk file left at old path (not in AssetsCatalog) + stale ../slug/ link in note.
        let old_disk = files.root_path().join("projects/tts/desynced/proof.png");
        std::fs::create_dir_all(old_disk.parent().unwrap())?;
        std::fs::write(&old_disk, b"png-data-123")?;
        write_note(
            &mut store,
            &files,
            "projects/tts/work/sync/desynced.md",
            "# Desynced\n\n![Proof](../desynced/proof.png)\n",
        )?;

        let (repaired, changed) = run_doctor_sync(
            &mut store,
            &files,
            DoctorOptions {
                fix: true,
                prune_orphans: false,
            },
        )?;
        assert!(changed);
        assert!(repaired.healthy);
        assert_eq!(repaired.fixed_count, 1);
        assert_eq!(repaired.fixed[0].action, "imported_disk_asset");

        // Verify note markdown was rewritten to clean companion path.
        let notes = load_live_notes(&mut store)?;
        assert!(notes[0].markdown.contains("![Proof](desynced/proof.png)"));
        Ok(())
    }

    #[test]
    fn restores_missing_local_blob_from_matching_disk_file() -> Result<()> {
        let (_dir, mut store, files) = make_workspace()?;
        let hash = register_asset(&mut store, &files, "inbox/demo/pic.png", b"blob-content")?;
        write_note(
            &mut store,
            &files,
            "inbox/demo.md",
            "# Demo\n\n![Pic](demo/pic.png)\n",
        )?;
        // Delete local blob while disk projection still exists.
        std::fs::remove_file(store.blob_store().blob_path(&hash))?;
        assert!(!store.blob_store().has_blob(&hash));

        let (check, _) = run_doctor_sync(&mut store, &files, DoctorOptions::default())?;
        assert!(!check.healthy);
        assert_eq!(check.issues[0].kind, DoctorIssueKind::MissingBlob);
        assert!(check.issues[0].fixable);

        let (repaired, changed) = run_doctor_sync(
            &mut store,
            &files,
            DoctorOptions {
                fix: true,
                prune_orphans: false,
            },
        )?;
        assert!(changed);
        assert!(repaired.healthy);
        assert!(store.blob_store().has_blob(&hash));
        Ok(())
    }

    #[test]
    fn prune_orphans_removes_unreferenced_assets_only_when_requested() -> Result<()> {
        let (_dir, mut store, files) = make_workspace()?;
        register_asset(&mut store, &files, "inbox/unused/old.png", b"unused")?;
        write_note(&mut store, &files, "inbox/note.md", "# Note\n")?;

        let (check, changed) = run_doctor_sync(
            &mut store,
            &files,
            DoctorOptions {
                fix: true,
                prune_orphans: false,
            },
        )?;
        assert!(!changed);
        assert!(check.healthy);
        assert_eq!(check.warning_count, 1);

        let (pruned, changed) = run_doctor_sync(
            &mut store,
            &files,
            DoctorOptions {
                fix: true,
                prune_orphans: true,
            },
        )?;
        assert!(changed);
        assert!(pruned.healthy);
        assert_eq!(pruned.warning_count, 0);
        assert_eq!(pruned.fixed_count, 1);
        assert_eq!(pruned.fixed[0].action, "pruned_orphan");
        let _ = Uuid::new_v4();
        Ok(())
    }
}
