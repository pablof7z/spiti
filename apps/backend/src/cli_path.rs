use anyhow::{Result, bail};
use notes_peer::{
    checkpoint::CheckpointStore,
    workspace::{CATALOG_ROOM, Catalog},
    workspace_path::WorkspacePath,
};
use serde_json::Value;

/// Parsed addressing intent from a CLI path argument before checking workspace contents.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum CliPathIntent {
    /// Workspace root page (`"/"`, `"README"`, `"README.md"`, `"/README.md"`).
    RootReadme,
    /// Explicit folder page (`"projects/spiti/"`, `"projects/spiti/README"`, `"projects/spiti/README.md"`).
    FolderReadme(WorkspacePath),
    /// Explicit non-README `.md` note (`"projects/spiti.md"`, `"groceries.md"`).
    ExplicitNote(WorkspacePath),
    /// Bare path without `.md` and without trailing `/` (`"projects/spiti"`, `"groceries"`).
    Bare {
        bare_display: String,
        direct: WorkspacePath,
        readme: WorkspacePath,
    },
}

/// Controls how `resolve_cli_note_path` handles case sensitivity and non-existent bare paths.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct ResolveOptions {
    /// When true (guarded edits), preserve caller directory/filename case instead of silently
    /// substituting a differently cased catalog entry (except for the hidden `README.md` leaf).
    pub exact_case: bool,
    /// When true (creates), a bare path `foo` with existing notes under `foo/` resolves to
    /// `foo/README.md` instead of `foo.md`.
    pub create_folder_readme_if_dir_exists: bool,
}

impl ResolveOptions {
    pub const READ: Self = Self {
        exact_case: false,
        create_folder_readme_if_dir_exists: false,
    };

    pub const CREATE_OR_EDIT: Self = Self {
        exact_case: false,
        create_folder_readme_if_dir_exists: true,
    };

    pub const GUARDED: Self = Self {
        exact_case: true,
        create_folder_readme_if_dir_exists: true,
    };
}

/// Formats any storage path string so the internal `README.md` convention never appears in CLI output.
pub fn display_cli_path(raw: &str) -> String {
    let trimmed = raw.trim();
    if trimmed == "/" {
        return "/".to_owned();
    }
    let stripped = trimmed.trim_start_matches('/');
    if stripped.is_empty() {
        return "/".to_owned();
    }
    let (dir, leaf) = stripped.rsplit_once('/').unwrap_or(("", stripped));
    if leaf.eq_ignore_ascii_case("README.md") {
        if dir.is_empty() {
            "/".to_owned()
        } else {
            dir.to_owned()
        }
    } else {
        stripped.to_owned()
    }
}

/// Formats user-supplied input for error messages/receipts without echoing `README` or `README.md`.
pub fn display_cli_input_path(raw: &str) -> String {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return String::new();
    }
    if trimmed.chars().all(|c| c == '/') {
        return "/".to_owned();
    }
    let inner = trimmed.trim_matches('/');
    let parts: Vec<&str> = inner.split('/').collect();
    let mut filtered: Vec<&str> = Vec::with_capacity(parts.len());
    for (idx, seg) in parts.iter().enumerate() {
        let is_last = idx + 1 == parts.len();
        if seg.eq_ignore_ascii_case("README.md") || (is_last && seg.eq_ignore_ascii_case("README"))
        {
            continue;
        }
        filtered.push(seg);
    }
    if filtered.is_empty() {
        "/".to_owned()
    } else if parts
        .first()
        .is_some_and(|first| first.eq_ignore_ascii_case("README.md"))
    {
        format!("/{}", filtered.join("/"))
    } else {
        filtered.join("/")
    }
}

/// Parses a user-supplied CLI path into its addressing intent.
pub fn parse_cli_path_intent(raw: &str) -> Result<CliPathIntent> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        bail!("invalid note path: {raw}");
    }
    if trimmed
        .trim_start_matches('/')
        .eq_ignore_ascii_case(".household.json")
    {
        bail!("cannot access .household.json via note path");
    }
    if trimmed.chars().all(|c| c == '/') {
        return Ok(CliPathIntent::RootReadme);
    }

    let trailing_slash = trimmed.ends_with('/');
    let inner = trimmed.trim_matches('/');
    if inner.is_empty() {
        return Ok(CliPathIntent::RootReadme);
    }

    let (dir, leaf) = inner.rsplit_once('/').unwrap_or(("", inner));
    if leaf.eq_ignore_ascii_case("README.md")
        || (!trailing_slash && leaf.eq_ignore_ascii_case("README"))
    {
        if dir.is_empty() {
            return Ok(CliPathIntent::RootReadme);
        }
        return Ok(CliPathIntent::FolderReadme(WorkspacePath::readme_for_dir(
            dir,
        )?));
    }

    if trailing_slash {
        return Ok(CliPathIntent::FolderReadme(WorkspacePath::readme_for_dir(
            inner,
        )?));
    }

    if leaf
        .rsplit_once('.')
        .is_some_and(|(_, ext)| ext.eq_ignore_ascii_case("md"))
    {
        return Ok(CliPathIntent::ExplicitNote(
            WorkspacePath::parse_normalized(inner)?,
        ));
    }

    let direct = WorkspacePath::parse_normalized(&format!("{inner}.md"))?;
    let readme = WorkspacePath::readme_for_dir(inner)?;
    Ok(CliPathIntent::Bare {
        bare_display: readme.parent_dir().to_owned(),
        direct,
        readme,
    })
}

/// Resolves a CLI note path against an explicit list of existing catalog paths.
pub fn resolve_cli_note_path(
    raw: &str,
    existing: &[WorkspacePath],
    options: ResolveOptions,
) -> Result<WorkspacePath> {
    let intent = parse_cli_path_intent(raw)?;
    let find_existing = |target: &WorkspacePath| -> Option<WorkspacePath> {
        let key = target.comparison_key();
        existing
            .iter()
            .find(|entry| entry.comparison_key() == key)
            .cloned()
    };

    match intent {
        CliPathIntent::RootReadme => {
            let default_root = WorkspacePath::parse("README.md")?;
            Ok(find_existing(&default_root).unwrap_or(default_root))
        }
        CliPathIntent::FolderReadme(readme) => {
            if let Some(found) = find_existing(&readme) {
                if !options.exact_case || found.parent_dir() == readme.parent_dir() {
                    return Ok(found);
                }
            }
            Ok(readme)
        }
        CliPathIntent::ExplicitNote(note) => {
            if !options.exact_case
                && let Some(found) = find_existing(&note)
            {
                return Ok(found);
            }
            Ok(note)
        }
        CliPathIntent::Bare {
            bare_display,
            direct,
            readme,
        } => {
            let direct_match = find_existing(&direct);
            let readme_match = find_existing(&readme);
            match (direct_match, readme_match) {
                (Some(_), Some(_)) => {
                    bail!(
                        "ambiguous path '{bare_display}': both '{}' and folder page '{bare_display}/' exist; specify '{}' or '{bare_display}/'",
                        direct.as_str(),
                        direct.as_str()
                    );
                }
                (None, Some(found_readme)) => {
                    if !options.exact_case || found_readme.parent_dir() == readme.parent_dir() {
                        Ok(found_readme)
                    } else {
                        Ok(readme)
                    }
                }
                (Some(found_direct), None) => {
                    if options.exact_case {
                        Ok(direct)
                    } else {
                        Ok(found_direct)
                    }
                }
                (None, None) => {
                    if options.create_folder_readme_if_dir_exists
                        && has_descendant_under_dir(existing, readme.parent_dir())
                    {
                        Ok(readme)
                    } else {
                        Ok(direct)
                    }
                }
            }
        }
    }
}

/// Loads catalog entries from `store` and resolves `raw` into a storage `WorkspacePath`.
pub fn resolve_cli_note_path_in_store(
    store: &CheckpointStore,
    raw: &str,
    options: ResolveOptions,
) -> Result<WorkspacePath> {
    let existing = load_catalog_paths(store)?;
    resolve_cli_note_path(raw, &existing, options)
}

pub fn load_catalog_paths(store: &CheckpointStore) -> Result<Vec<WorkspacePath>> {
    if !store.contains(CATALOG_ROOM)? {
        return Ok(Vec::new());
    }
    let catalog = Catalog::load(&store.load(CATALOG_ROOM)?.document)?;
    Ok(catalog.entries().map(|entry| entry.path).collect())
}

fn has_descendant_under_dir(existing: &[WorkspacePath], dir: &str) -> bool {
    if dir.is_empty() {
        return !existing.is_empty();
    }
    let probe = match WorkspacePath::parse_normalized(&format!("{dir}/_.md")) {
        Ok(p) => p,
        Err(_) => return false,
    };
    let folded_key = probe.comparison_key();
    let Some(prefix) = folded_key.strip_suffix("_.md") else {
        return false;
    };
    existing
        .iter()
        .any(|entry| entry.comparison_key().starts_with(prefix))
}

/// Checks whether a note belongs under a `spiti list [PREFIX]` filter while supporting folder
/// prefixes (`projects/spiti`, `projects/spiti/`, `/`) and legacy `README.md` prefixes.
pub fn matches_list_prefix(storage_path: &WorkspacePath, prefix: Option<&str>) -> bool {
    let Some(raw_prefix) = prefix.map(str::trim).filter(|p| !p.is_empty()) else {
        return true;
    };
    if raw_prefix.chars().all(|c| c == '/') {
        return true;
    }

    let stripped = raw_prefix.trim_start_matches('/');
    let lower_prefix = stripped.to_ascii_lowercase();
    let display = storage_path.cli_display_path();
    let display_lower = display.to_ascii_lowercase();
    let storage_lower = storage_path.as_str().to_ascii_lowercase();

    if display_lower.starts_with(&lower_prefix) {
        return true;
    }
    if let Some(dir_prefix) = lower_prefix.strip_suffix('/')
        && display_lower == dir_prefix
    {
        return true;
    }
    if storage_lower.starts_with(&lower_prefix) {
        return true;
    }
    false
}

/// Rewrites internal `README.md` paths inside a `spiti search` JSON response so CLI output never
/// exposes the storage convention.
pub fn sanitize_search_result(result: &mut Value) {
    if let Some(paths) = result
        .get_mut("matchingNotePaths")
        .and_then(Value::as_array_mut)
    {
        let mut rewritten: Vec<String> = paths
            .iter()
            .filter_map(Value::as_str)
            .map(display_cli_path)
            .collect();
        rewritten.sort();
        rewritten.dedup();
        *paths = rewritten.into_iter().map(Value::String).collect();
    }

    if let Some(entries) = result.get_mut("entries").and_then(Value::as_array_mut) {
        for entry in entries {
            rewrite_string_field(entry, "path");
        }
    }

    if let Some(groups) = result.get_mut("todoGroups").and_then(Value::as_array_mut) {
        for group in groups {
            rewrite_string_field(group, "path");
            if let Some(items) = group.get_mut("items").and_then(Value::as_array_mut) {
                for item in items {
                    rewrite_readme_only_field(item, "linkTarget");
                }
            }
        }
    }

    if let Some(items) = result
        .get_mut("calendarItems")
        .and_then(Value::as_array_mut)
    {
        for item in items {
            rewrite_string_field(item, "path");
        }
    }
}

fn rewrite_string_field(obj: &mut Value, key: &str) {
    if let Some(val) = obj.get_mut(key)
        && let Some(raw) = val.as_str()
    {
        *val = Value::String(display_cli_path(raw));
    }
}

fn rewrite_readme_only_field(obj: &mut Value, key: &str) {
    if let Some(val) = obj.get_mut(key)
        && let Some(raw) = val.as_str()
    {
        let trimmed = raw.trim().trim_start_matches('/');
        let leaf = trimmed.rsplit_once('/').map_or(trimmed, |(_, l)| l);
        if leaf.eq_ignore_ascii_case("README.md") {
            *val = Value::String(display_cli_path(raw));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn wp(path: &str) -> WorkspacePath {
        WorkspacePath::parse(path).unwrap()
    }

    #[test]
    fn display_hides_readme_and_preserves_regular_notes() {
        assert_eq!(display_cli_path("README.md"), "/");
        assert_eq!(display_cli_path("/README.md"), "/");
        assert_eq!(display_cli_path("readme.md"), "/");
        assert_eq!(display_cli_path("/"), "/");
        assert_eq!(display_cli_path("projects/README.md"), "projects");
        assert_eq!(
            display_cli_path("projects/spiti/README.md"),
            "projects/spiti"
        );
        assert_eq!(
            display_cli_path("projects/spiti/readme.md"),
            "projects/spiti"
        );
        assert_eq!(
            display_cli_path("projects/spiti/plans/cli-hide-readme-pages.md"),
            "projects/spiti/plans/cli-hide-readme-pages.md"
        );
        assert_eq!(display_cli_path("my-readme.md"), "my-readme.md");
    }

    #[test]
    fn resolve_supports_folder_root_and_legacy_inputs() {
        let existing = vec![
            wp("README.md"),
            wp("projects/README.md"),
            wp("projects/spiti/README.md"),
            wp("projects/spiti/plans/cli-hide-readme-pages.md"),
            wp("no-readme-folder/child.md"),
            wp("groceries.md"),
        ];

        assert_eq!(
            resolve_cli_note_path("/", &existing, ResolveOptions::READ).unwrap(),
            wp("README.md")
        );
        assert_eq!(
            resolve_cli_note_path("README", &existing, ResolveOptions::READ).unwrap(),
            wp("README.md")
        );
        assert_eq!(
            resolve_cli_note_path("README.md", &existing, ResolveOptions::READ).unwrap(),
            wp("README.md")
        );
        assert_eq!(
            resolve_cli_note_path("projects/spiti", &existing, ResolveOptions::READ).unwrap(),
            wp("projects/spiti/README.md")
        );
        assert_eq!(
            resolve_cli_note_path("/projects/spiti/", &existing, ResolveOptions::READ).unwrap(),
            wp("projects/spiti/README.md")
        );
        assert_eq!(
            resolve_cli_note_path("projects/spiti/README", &existing, ResolveOptions::READ)
                .unwrap(),
            wp("projects/spiti/README.md")
        );
        assert_eq!(
            resolve_cli_note_path("projects/spiti/README.md", &existing, ResolveOptions::READ)
                .unwrap(),
            wp("projects/spiti/README.md")
        );
        assert_eq!(
            resolve_cli_note_path("groceries", &existing, ResolveOptions::READ).unwrap(),
            wp("groceries.md")
        );
        assert_eq!(
            resolve_cli_note_path("groceries.md", &existing, ResolveOptions::READ).unwrap(),
            wp("groceries.md")
        );
        assert_eq!(
            resolve_cli_note_path(
                "no-readme-folder",
                &existing,
                ResolveOptions::CREATE_OR_EDIT
            )
            .unwrap(),
            wp("no-readme-folder/README.md")
        );
        assert_eq!(
            resolve_cli_note_path("brand-new", &existing, ResolveOptions::CREATE_OR_EDIT).unwrap(),
            wp("brand-new.md")
        );
        assert_eq!(
            resolve_cli_note_path("brand-new/", &existing, ResolveOptions::CREATE_OR_EDIT).unwrap(),
            wp("brand-new/README.md")
        );
    }

    #[test]
    fn resolve_detects_bare_ambiguity_between_file_and_folder_page() {
        let existing = vec![wp("notes.md"), wp("notes/README.md")];
        let err = resolve_cli_note_path("notes", &existing, ResolveOptions::READ)
            .unwrap_err()
            .to_string();
        assert!(err.contains("ambiguous"), "got: {err}");
        assert!(!err.contains("README"), "must not leak README: {err}");

        assert_eq!(
            resolve_cli_note_path("notes.md", &existing, ResolveOptions::READ).unwrap(),
            wp("notes.md")
        );
        assert_eq!(
            resolve_cli_note_path("notes/", &existing, ResolveOptions::READ).unwrap(),
            wp("notes/README.md")
        );
    }

    #[test]
    fn list_prefix_matches_folder_trailing_slash_root_and_legacy_readme() {
        let root = wp("README.md");
        let folder = wp("projects/spiti/README.md");
        let child = wp("projects/spiti/plans/a.md");
        let sibling = wp("projects/spiti-other/a.md");

        assert!(matches_list_prefix(&root, None));
        assert!(matches_list_prefix(&root, Some("/")));
        assert!(matches_list_prefix(&root, Some("README.md")));
        assert!(matches_list_prefix(&root, Some("README")));

        assert!(matches_list_prefix(&folder, Some("projects/spiti")));
        assert!(matches_list_prefix(&folder, Some("projects/spiti/")));
        assert!(matches_list_prefix(&child, Some("projects/spiti/")));
        assert!(!matches_list_prefix(&sibling, Some("projects/spiti/")));
        assert!(matches_list_prefix(
            &folder,
            Some("projects/spiti/README.md")
        ));
        assert!(!matches_list_prefix(
            &child,
            Some("projects/spiti/README.md")
        ));
    }

    #[test]
    fn sanitize_search_result_hides_readme_everywhere() {
        let mut payload = serde_json::json!({
            "matchingCount": 3,
            "matchingNotePaths": [
                "projects/spiti/plans/cli-hide-readme-pages.md",
                "projects/spiti/readme.md",
                "readme.md"
            ],
            "entries": [
                {"path": "README.md", "title": "Personal"},
                {"path": "projects/spiti/README.md", "title": "Spiti"},
                {"path": "projects/spiti/plans/cli-hide-readme-pages.md", "title": "Plan"}
            ],
            "todoGroups": [
                {
                    "path": "projects/spiti/README.md",
                    "title": "Spiti",
                    "items": [
                        {"id": "1", "text": "Task", "linkTarget": "projects/spiti/decisions/README.md"},
                        {"id": "2", "text": "Other", "linkTarget": "projects/spiti/plans/cli-hide-readme-pages.md"}
                    ]
                }
            ],
            "calendarItems": [
                {"id": "c1", "path": "journal/2026/12/README.md", "title": "Dec"}
            ]
        });

        sanitize_search_result(&mut payload);

        assert_eq!(
            payload["matchingNotePaths"],
            serde_json::json!([
                "/",
                "projects/spiti",
                "projects/spiti/plans/cli-hide-readme-pages.md"
            ])
        );
        assert_eq!(payload["entries"][0]["path"], "/");
        assert_eq!(payload["entries"][1]["path"], "projects/spiti");
        assert_eq!(
            payload["entries"][2]["path"],
            "projects/spiti/plans/cli-hide-readme-pages.md"
        );
        assert_eq!(payload["todoGroups"][0]["path"], "projects/spiti");
        assert_eq!(
            payload["todoGroups"][0]["items"][0]["linkTarget"],
            "projects/spiti/decisions"
        );
        assert_eq!(
            payload["todoGroups"][0]["items"][1]["linkTarget"],
            "projects/spiti/plans/cli-hide-readme-pages.md"
        );
        assert_eq!(payload["calendarItems"][0]["path"], "journal/2026/12");
    }
}
