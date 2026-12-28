use crate::force::{ForceFlags, ForceOption};
use crate::search_engine::SearchEvalResponse;
use anyhow::{Result, bail};
use notes_peer::{
    checkpoint::CheckpointStore,
    logical_path::{LogicalPath, PathResolver, ResolvedWrite},
    workspace::{CATALOG_ROOM, Catalog},
    workspace_path::WorkspacePath,
};

/// Loads all existing storage paths from the catalog room.
pub fn load_catalog_paths(store: &CheckpointStore) -> Result<Vec<WorkspacePath>> {
    if !store.contains(CATALOG_ROOM)? {
        return Ok(Vec::new());
    }
    let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
    Ok(catalog.entries().map(|entry| entry.path).collect())
}

/// Builds a `PathResolver` directly from the checkpoint store's catalog.
pub fn load_path_resolver(store: &CheckpointStore) -> Result<PathResolver> {
    let paths = load_catalog_paths(store)?;
    Ok(PathResolver::new(&paths))
}

/// Resolves a logical path for read-only lookups against `resolver`.
///
/// Returns `Ok(Some(storage))` if the note exists, or `Ok(None)` if missing (along with an
/// optional self-correcting hint when the caller passed `.md` or hidden `README`).
pub fn resolve_existing_with_hint(
    raw: &str,
    resolver: &PathResolver,
) -> Result<(LogicalPath, Option<WorkspacePath>, Option<LogicalPath>)> {
    let logical = LogicalPath::parse(raw)?;
    let existing = resolver.resolve_existing(&logical);
    let hint = if existing.is_none() {
        resolver.suggest_hint_for_missing(&logical)
    } else {
        None
    };
    Ok((logical, existing, hint))
}

/// Formats a missing-note error message, appending a self-correcting hint when available.
pub fn missing_note_error(logical: &LogicalPath, hint: Option<&LogicalPath>) -> String {
    match hint {
        Some(suggested) => {
            format!("note not found: {logical} (did you mean {suggested}? Spiti paths omit .md)")
        }
        None => format!("note not found: {logical}"),
    }
}

/// Resolves a logical path for write/create, enforcing the `accept-md-extension` guard whenever a
/// new note's logical path ends in `.md`.
pub fn resolve_for_write_checked(
    raw: &str,
    resolver: &PathResolver,
    force: &ForceFlags,
) -> Result<(LogicalPath, ResolvedWrite)> {
    let logical = LogicalPath::parse(raw)?;
    let resolved = resolver.resolve_for_write(&logical)?;
    if resolved.is_create()
        && logical.ends_with_md_extension()
        && !force.has(ForceOption::AcceptMdExtension)
    {
        let without_md = &logical.as_str()[..logical.as_str().len() - 3];
        let suggested = if without_md.is_empty() {
            "/"
        } else {
            without_md
        };
        let leaf = logical.leaf().unwrap_or(logical.as_str());
        bail!(
            "path \"{logical}\" ends in \".md\"; omit \".md\" to target \"{suggested}\", or pass --force accept-md-extension (or JSON \"force\": [\"accept-md-extension\"]) to create a note literally named \"{leaf}\" (stored as \"{}\").",
            resolved.storage_path().as_str()
        );
    }
    Ok((logical, resolved))
}

/// Formats a storage path string using `resolver` into its canonical `/`-prefixed logical path.
pub fn display_storage_path(raw: &str, resolver: &PathResolver) -> String {
    if let Ok(storage) = WorkspacePath::parse_normalized(raw) {
        return resolver.logical_for_storage(&storage).as_str().to_owned();
    }
    if let Ok(logical) = LogicalPath::parse(raw) {
        return logical.as_str().to_owned();
    }
    raw.to_owned()
}

/// Fallback display formatting when no catalog is available (e.g. historical hook logs).
pub fn display_path_without_catalog(raw: &str) -> String {
    let trimmed = raw.trim();
    if trimmed == "/" || trimmed.is_empty() {
        return "/".to_owned();
    }
    if let Ok(storage) = WorkspacePath::parse_normalized(trimmed) {
        let resolver = PathResolver::new(std::iter::once(&storage));
        return resolver.logical_for_storage(&storage).as_str().to_owned();
    }
    if let Ok(logical) = LogicalPath::parse(trimmed) {
        return logical.as_str().to_owned();
    }
    trimmed.to_owned()
}

/// Rewrites internal storage paths inside a `spiti search` response into canonical
/// `/`-prefixed logical paths using the workspace's `PathResolver`.
pub fn sanitize_search_result(result: &mut SearchEvalResponse, resolver: &PathResolver) {
    let mut rewritten: Vec<String> = result
        .matching_note_paths
        .iter()
        .map(|p| display_storage_path(p, resolver))
        .collect();
    rewritten.sort();
    rewritten.dedup();
    result.matching_note_paths = rewritten;

    for entry in &mut result.entries {
        entry.path = display_storage_path(&entry.path, resolver);
    }

    for group in &mut result.todo_groups {
        let group_storage = WorkspacePath::parse_normalized(&group.path).ok();
        group.path = display_storage_path(&group.path, resolver);
        for item in &mut group.items {
            if let Some(raw) = item.link_target.as_deref() {
                if notes_peer::logical_path::is_external_url(raw) {
                    continue;
                }
                let candidate = group_storage
                    .as_ref()
                    .and_then(|source| resolver.resolve_note_link(raw, source))
                    .or_else(|| WorkspacePath::parse_normalized(raw).ok());
                item.link_target = candidate
                    .map(|path| resolver.logical_for_storage(&path))
                    .filter(|logical| resolver.resolve_existing(logical).is_some())
                    .map(|logical| logical.as_str().to_owned());
            }
        }
    }

    for item in &mut result.calendar_items {
        item.path = display_storage_path(&item.path, resolver);
    }
}
