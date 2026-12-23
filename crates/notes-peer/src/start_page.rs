use std::collections::{BTreeMap, HashMap, HashSet};

use anyhow::{Result, ensure};
use serde_json::{Map, Value};
use uuid::Uuid;

use crate::{
    checkpoint::CheckpointStore,
    logical_path::{LogicalPath, PathResolver},
    markdown::{MarkdownRoot, SETTING_APPLY_IGNORE_RULES},
    path_scope::PathScope,
    workspace::{CATALOG_ROOM, Catalog, read_note_content},
    workspace_ops::{read_root_settings, rewrite_moved_note_links_and_save, update_root_settings},
    workspace_path::{WorkspacePath, select_note_storage_path},
};

/// Canonical default start page for newly created and migrated household groups.
pub const DEFAULT_START_PAGE: &str = "/home";

/// Key in root `.settings.json` storing the group's default start page logical path.
pub const START_PAGE_KEY: &str = "start_page";

const ROOT_README_PATH: &str = "README.md";

/// Parses a valid non-root start page logical path from a root `.settings.json` map.
pub fn read_start_page_from_map(root: &Map<String, Value>) -> Option<LogicalPath> {
    let raw = root.get(START_PAGE_KEY)?.as_str()?;
    let parsed = LogicalPath::parse(raw).ok()?;
    if parsed.is_root() {
        return None;
    }
    Some(parsed)
}

/// Validates and writes a non-root start page logical path into a root `.settings.json` map.
pub fn write_start_page_to_map(root: &mut Map<String, Value>, path: &LogicalPath) -> Result<()> {
    ensure!(
        !path.is_root(),
        "start_page must name a page, not workspace root \"/\""
    );
    root.insert(
        START_PAGE_KEY.to_owned(),
        Value::String(path.as_str().to_owned()),
    );
    Ok(())
}

/// Returns the group's configured start page logical path (defaulting to `/home`).
pub fn read_start_page(store: &CheckpointStore) -> Result<LogicalPath> {
    let root = read_root_settings(store)?.unwrap_or_default();
    Ok(read_start_page_from_map(&root).unwrap_or_else(|| {
        LogicalPath::parse(DEFAULT_START_PAGE).expect("valid default start page")
    }))
}

/// Resolves the storage path of the group's start page from existing note paths:
/// 1. Configured `start_page` (or `/home` when unset)
/// 2. Default `/home` if a custom `start_page` was deleted
/// 3. First available top-level note in sorted order (or first note overall if none at top level)
pub fn resolve_start_page_storage_path(
    configured: Option<&LogicalPath>,
    existing_paths: &[WorkspacePath],
) -> Option<WorkspacePath> {
    if existing_paths.is_empty() {
        return None;
    }
    let resolver = PathResolver::new(existing_paths);
    let default_lp = LogicalPath::parse(DEFAULT_START_PAGE).expect("valid default start page");

    if let Some(lp) = configured
        && !lp.is_root()
        && let Some(found) = resolver.resolve_existing(lp)
    {
        return Some(found);
    }
    if let Some(found) = resolver.resolve_existing(&default_lp) {
        return Some(found);
    }

    existing_paths
        .iter()
        .min_by_key(|wp| {
            let lp = resolver.logical_for_storage(wp);
            let top_level = lp.parent().is_some_and(|p| p.is_root());
            (!top_level, wp.comparison_key())
        })
        .cloned()
}

/// Resolves the active start page storage path directly from `store`.
pub fn resolve_store_start_page_storage_path(
    store: &CheckpointStore,
) -> Result<Option<WorkspacePath>> {
    if !store.contains(CATALOG_ROOM)? {
        return Ok(None);
    }
    let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
    let existing: Vec<WorkspacePath> = catalog.entries().map(|e| e.path).collect();
    let configured = read_start_page(store).ok();
    Ok(resolve_start_page_storage_path(
        configured.as_ref(),
        &existing,
    ))
}

/// Shared room-prioritization helper used by both `Catalog::note_rooms` and
/// restricted-scope `GroupMobile::note_rooms`. Missing rooms sync first, and the
/// group's resolved start page is prioritized ahead of other notes.
pub(crate) fn prioritize_note_rooms<'a>(
    entries: impl IntoIterator<Item = (Uuid, &'a WorkspacePath)>,
    present_rooms: &HashSet<String>,
    start_page_key: Option<&str>,
) -> Vec<(bool, String)> {
    let mut rooms: Vec<(bool, bool, String)> = entries
        .into_iter()
        .map(|(id, wp)| {
            let room = format!("note/{id}");
            let available = present_rooms.contains(&room);
            let is_start = start_page_key.is_some_and(|key| wp.comparison_key() == key);
            (available, !is_start, room)
        })
        .collect();
    rooms.sort_by(|a, b| (a.0, a.1, &a.2).cmp(&(b.0, b.1, &b.2)));
    rooms
        .into_iter()
        .map(|(available, _, room)| (available, room))
        .collect()
}

/// Updates `start_page` in root `.settings.json` when the current start page note is moved/renamed.
pub(crate) fn reconcile_moved_start_page(
    root: &mut Map<String, Value>,
    pre_resolver: &PathResolver,
    post_resolver: &PathResolver,
    note_mapping: &BTreeMap<String, String>,
) -> bool {
    let Some(current_lp) = read_start_page_from_map(root) else {
        return false;
    };
    let Some(old_storage) = pre_resolver.resolve_existing(&current_lp) else {
        return false;
    };
    let old_key = old_storage.comparison_key();
    let Some((_, new_storage_str)) = note_mapping.iter().find(|(old_path, _)| {
        WorkspacePath::parse(old_path)
            .ok()
            .is_some_and(|wp| wp.comparison_key() == old_key)
    }) else {
        return false;
    };
    let Ok(new_storage) = WorkspacePath::parse(new_storage_str) else {
        return false;
    };
    let new_lp = post_resolver.logical_for_storage(&new_storage);
    if new_lp.is_root() || new_lp == current_lp {
        return false;
    }
    write_start_page_to_map(root, &new_lp).is_ok()
}

/// Idempotently migrates a root `README.md` to `/home` (or a non-colliding top-level
/// `home-N.md` if `/home` already exists), preserving the Loro document UUID and full edit
/// history, rewriting relative links, updating layout/pin references, and recording
/// `start_page: "/home"` when unset.
///
/// Skipped for local-directory checkouts (`SETTING_APPLY_IGNORE_RULES = 1`) so arbitrary local
/// git repositories never have their `README.md` renamed on disk.
pub fn migrate_root_readme_if_needed(
    store: &mut CheckpointStore,
    folder: Option<&MarkdownRoot>,
) -> Result<bool> {
    if store.setting(SETTING_APPLY_IGNORE_RULES)?.as_deref() == Some(b"1") {
        return Ok(false);
    }
    if !store.contains(CATALOG_ROOM)? {
        return Ok(false);
    }
    let catalog_doc = store.load(CATALOG_ROOM)?;
    let catalog = Catalog::load(&catalog_doc.document)?;
    let root_readme_key = WorkspacePath::parse(ROOT_README_PATH)?.comparison_key();
    let root_readme_entries: Vec<_> = catalog
        .entries()
        .filter(|entry| entry.path.comparison_key() == root_readme_key)
        .collect();
    if root_readme_entries.is_empty() {
        return Ok(false);
    }

    let existing_paths: Vec<WorkspacePath> = catalog.entries().map(|e| e.path).collect();
    let existing_keys: HashSet<String> = existing_paths
        .iter()
        .map(WorkspacePath::comparison_key)
        .collect();
    let pre_resolver = PathResolver::new(&existing_paths);
    let default_lp = LogicalPath::parse(DEFAULT_START_PAGE).expect("valid default start page");

    let target_storage_str = if pre_resolver.resolve_existing(&default_lp).is_none() {
        default_lp.storage_path_for_create()?.as_str().to_owned()
    } else {
        select_note_storage_path("", "home", &existing_keys)
    };
    let target_wp = WorkspacePath::parse(&target_storage_str)?;

    let mut all_notes = BTreeMap::new();
    for entry in catalog.entries() {
        let room = format!("note/{}", entry.document);
        let text = read_note_content(&store.load(&room)?.document);
        all_notes.insert(entry.path.as_str().to_owned(), text);
    }

    let mut note_mapping = BTreeMap::new();
    let mut moved_note_wps = HashMap::new();
    let mut deleted_note_rooms = Vec::new();
    for (idx, entry) in root_readme_entries.iter().enumerate() {
        note_mapping.insert(
            entry.path.as_str().to_owned(),
            target_wp.as_str().to_owned(),
        );
        moved_note_wps.insert(entry.path.comparison_key(), target_wp.clone());
        deleted_note_rooms.push((format!("note/{}", entry.document), entry.path.clone()));
        if idx == 0 {
            catalog.move_path(&catalog_doc.document, entry.document, &target_wp, None)?;
        } else {
            catalog.delete(&catalog_doc.document, entry.document)?;
        }
    }

    let refreshed_catalog = Catalog::load(&catalog_doc.document)?;
    let post_paths: Vec<WorkspacePath> = refreshed_catalog.entries().map(|e| e.path).collect();
    let post_resolver = PathResolver::new(&post_paths);
    let empty_assets = HashMap::new();

    rewrite_moved_note_links_and_save(
        store,
        folder,
        &catalog_doc,
        &all_notes,
        &note_mapping,
        &moved_note_wps,
        &empty_assets,
        &empty_assets,
        &pre_resolver,
        &post_resolver,
        &PathScope::unrestricted(),
        &deleted_note_rooms,
        None,
    )?;

    update_root_settings(store, folder, true, |root| {
        if read_start_page_from_map(root).is_none() {
            write_start_page_to_map(root, &default_lp).is_ok()
        } else {
            false
        }
    })?;

    Ok(true)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::workspace::write_note_content;
    use tempfile::TempDir;

    fn wp(s: &str) -> WorkspacePath {
        WorkspacePath::parse(s).unwrap()
    }

    fn lp(s: &str) -> LogicalPath {
        LogicalPath::parse(s).unwrap()
    }

    #[test]
    fn start_page_map_validation_rejects_root() {
        let mut map = Map::new();
        assert!(write_start_page_to_map(&mut map, &LogicalPath::root()).is_err());
        map.insert(START_PAGE_KEY.to_owned(), Value::String("/".to_owned()));
        assert_eq!(read_start_page_from_map(&map), None);

        write_start_page_to_map(&mut map, &lp("/dashboard")).unwrap();
        assert_eq!(read_start_page_from_map(&map), Some(lp("/dashboard")));
    }

    #[test]
    fn resolve_start_page_falls_back_gracefully() {
        let existing = vec![wp("books.md"), wp("books/dune.md"), wp("journal.md")];
        assert_eq!(
            resolve_start_page_storage_path(Some(&lp("/missing")), &existing),
            Some(wp("books.md"))
        );

        let nested = vec![wp("books/zeta.md"), wp("books/alpha.md")];
        assert_eq!(
            resolve_start_page_storage_path(None, &nested),
            Some(wp("books/alpha.md"))
        );
        let mut with_top_level = nested;
        with_top_level.push(wp("journal.md"));
        assert_eq!(
            resolve_start_page_storage_path(None, &with_top_level),
            Some(wp("journal.md"))
        );

        let with_home = vec![wp("books.md"), wp("home.md")];
        assert_eq!(
            resolve_start_page_storage_path(Some(&lp("/missing")), &with_home),
            Some(wp("home.md"))
        );
        assert_eq!(
            resolve_start_page_storage_path(Some(&lp("/books")), &with_home),
            Some(wp("books.md"))
        );
    }

    #[test]
    fn migrate_root_readme_moves_to_home_preserving_uuid_and_is_idempotent() {
        let dir = TempDir::new().unwrap();
        let mut store = CheckpointStore::open(&dir.path().join("state.sqlite")).unwrap();

        let catalog_doc = store.load(CATALOG_ROOM).unwrap();
        let catalog = Catalog::load(&catalog_doc.document).unwrap();
        let original_id = Uuid::new_v4();
        catalog
            .insert(&catalog_doc.document, original_id, &wp("README.md"))
            .unwrap();
        let note_room = format!("note/{original_id}");
        let note_doc = store.load(&note_room).unwrap();
        write_note_content(&note_doc.document, "# My Household\n\nWelcome!").unwrap();
        store
            .save_all(&[
                (note_room.as_str(), &note_doc),
                (CATALOG_ROOM, &catalog_doc),
            ])
            .unwrap();

        assert!(migrate_root_readme_if_needed(&mut store, None).unwrap());
        assert!(!migrate_root_readme_if_needed(&mut store, None).unwrap());

        let migrated_catalog = Catalog::load(&store.load(CATALOG_ROOM).unwrap().document).unwrap();
        let entries: Vec<_> = migrated_catalog.entries().collect();
        assert_eq!(entries.len(), 1);
        assert_eq!(entries[0].document, original_id);
        assert_eq!(entries[0].path, wp("home.md"));
        assert_eq!(
            read_note_content(&store.load(&note_room).unwrap().document),
            "# My Household\n\nWelcome!"
        );
        assert_eq!(read_start_page(&store).unwrap(), lp("/home"));
    }

    #[test]
    fn migrate_root_readme_does_not_overwrite_existing_home() {
        let dir = TempDir::new().unwrap();
        let mut store = CheckpointStore::open(&dir.path().join("state.sqlite")).unwrap();

        let catalog_doc = store.load(CATALOG_ROOM).unwrap();
        let catalog = Catalog::load(&catalog_doc.document).unwrap();
        let readme_id = Uuid::new_v4();
        let home_id = Uuid::new_v4();
        catalog
            .insert(&catalog_doc.document, readme_id, &wp("README.md"))
            .unwrap();
        catalog
            .insert(&catalog_doc.document, home_id, &wp("home.md"))
            .unwrap();
        let r_room = format!("note/{readme_id}");
        let h_room = format!("note/{home_id}");
        let r_doc = store.load(&r_room).unwrap();
        let h_doc = store.load(&h_room).unwrap();
        write_note_content(&r_doc.document, "# Original Root").unwrap();
        write_note_content(&h_doc.document, "# Existing Home").unwrap();
        store
            .save_all(&[
                (r_room.as_str(), &r_doc),
                (h_room.as_str(), &h_doc),
                (CATALOG_ROOM, &catalog_doc),
            ])
            .unwrap();

        assert!(migrate_root_readme_if_needed(&mut store, None).unwrap());

        let migrated_catalog = Catalog::load(&store.load(CATALOG_ROOM).unwrap().document).unwrap();
        let by_id: BTreeMap<Uuid, WorkspacePath> = migrated_catalog
            .entries()
            .map(|e| (e.document, e.path))
            .collect();
        assert_eq!(by_id.get(&home_id), Some(&wp("home.md")));
        assert_eq!(by_id.get(&readme_id), Some(&wp("home-2.md")));
        assert_eq!(
            read_note_content(&store.load(&h_room).unwrap().document),
            "# Existing Home"
        );
        assert_eq!(
            read_note_content(&store.load(&r_room).unwrap().document),
            "# Original Root"
        );
        assert_eq!(read_start_page(&store).unwrap(), lp("/home"));
    }

    #[test]
    fn migrate_root_readme_skips_local_directory_checkouts() {
        let dir = TempDir::new().unwrap();
        let mut store = CheckpointStore::open(&dir.path().join("state.sqlite")).unwrap();
        store.set_setting(SETTING_APPLY_IGNORE_RULES, b"1").unwrap();

        let catalog_doc = store.load(CATALOG_ROOM).unwrap();
        let catalog = Catalog::load(&catalog_doc.document).unwrap();
        let id = Uuid::new_v4();
        catalog
            .insert(&catalog_doc.document, id, &wp("README.md"))
            .unwrap();
        store.save(CATALOG_ROOM, &catalog_doc).unwrap();

        assert!(!migrate_root_readme_if_needed(&mut store, None).unwrap());
        let after = Catalog::load(&store.load(CATALOG_ROOM).unwrap().document).unwrap();
        assert_eq!(after.entries().next().unwrap().path, wp("README.md"));
    }
}
