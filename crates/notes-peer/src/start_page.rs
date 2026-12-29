use std::collections::{BTreeMap, HashSet};

use anyhow::{Result, ensure};
use serde_json::{Map, Value};
use uuid::Uuid;

use crate::{
    checkpoint::CheckpointStore,
    logical_path::{LogicalPath, PathResolver},
    workspace::{CATALOG_ROOM, Catalog},
    workspace_ops::read_root_settings,
    workspace_path::WorkspacePath,
};

/// Canonical default start page for household groups when present.
pub const DEFAULT_START_PAGE: &str = "/home";

/// Key in root `.settings.json` storing the group's default start page logical path.
pub const START_PAGE_KEY: &str = "start_page";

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

#[cfg(test)]
mod tests {
    use super::*;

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
}
