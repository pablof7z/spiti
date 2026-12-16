use anyhow::{Result, bail};
use notes_peer::{
    checkpoint::CheckpointStore,
    logical_path::{LogicalPath, PathResolver, ResolvedWrite},
    workspace::{CATALOG_ROOM, Catalog},
    workspace_path::WorkspacePath,
};
use serde_json::Value;

use crate::force::{ForceFlags, ForceOption};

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
            "path \"{logical}\" ends in \".md\"; omit \".md\" to target \"{suggested}\", or pass --force accept-md-extension (or JSON \"force\": [\"accept-md-extension\"]) to create a note literally named \"{leaf}\" (stored as \"{}\"). Run \"spiti --force-help\" for all force options.",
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

/// Rewrites internal storage paths inside a `spiti search` JSON response into canonical
/// `/`-prefixed logical paths using the workspace's `PathResolver`.
pub fn sanitize_search_result(result: &mut Value, resolver: &PathResolver) {
    if let Some(paths) = result
        .get_mut("matchingNotePaths")
        .and_then(Value::as_array_mut)
    {
        let mut rewritten: Vec<String> = paths
            .iter()
            .filter_map(Value::as_str)
            .map(|p| display_storage_path(p, resolver))
            .collect();
        rewritten.sort();
        rewritten.dedup();
        *paths = rewritten.into_iter().map(Value::String).collect();
    }

    if let Some(entries) = result.get_mut("entries").and_then(Value::as_array_mut) {
        for entry in entries {
            rewrite_string_field(entry, "path", resolver);
        }
    }

    if let Some(groups) = result.get_mut("todoGroups").and_then(Value::as_array_mut) {
        for group in groups {
            let group_storage = group
                .get("path")
                .and_then(Value::as_str)
                .and_then(|raw| WorkspacePath::parse_normalized(raw).ok());
            rewrite_string_field(group, "path", resolver);
            if let Some(items) = group.get_mut("items").and_then(Value::as_array_mut) {
                for item in items {
                    rewrite_link_target_field(item, "linkTarget", group_storage.as_ref(), resolver);
                }
            }
        }
    }

    if let Some(items) = result
        .get_mut("calendarItems")
        .and_then(Value::as_array_mut)
    {
        for item in items {
            rewrite_string_field(item, "path", resolver);
        }
    }
}

fn rewrite_string_field(obj: &mut Value, key: &str, resolver: &PathResolver) {
    if let Some(val) = obj.get_mut(key)
        && let Some(raw) = val.as_str()
    {
        *val = Value::String(display_storage_path(raw, resolver));
    }
}

fn rewrite_link_target_field(
    obj: &mut Value,
    key: &str,
    from_storage: Option<&WorkspacePath>,
    resolver: &PathResolver,
) {
    if let Some(val) = obj.get_mut(key)
        && let Some(raw) = val.as_str()
    {
        let lower = raw.to_ascii_lowercase();
        if lower.starts_with("http://")
            || lower.starts_with("https://")
            || lower.starts_with("mailto:")
            || lower.starts_with("tel:")
            || lower.starts_with("spiti:")
        {
            return;
        }
        let fallback_root = WorkspacePath::parse("README.md").ok();
        if let Some(source) = from_storage.or(fallback_root.as_ref())
            && let Some(resolved) = resolver.resolve_markdown_link(raw, source)
        {
            *val = Value::String(resolver.logical_for_storage(&resolved).as_str().to_owned());
        } else if let Ok(storage) = WorkspacePath::parse_normalized(raw) {
            *val = Value::String(resolver.logical_for_storage(&storage).as_str().to_owned());
        }
    }
}
