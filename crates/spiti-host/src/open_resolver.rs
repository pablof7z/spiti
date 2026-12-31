use std::{
    fs,
    path::{Path, PathBuf},
};

use anyhow::{Context, Result, bail};
use notes_peer::{
    logical_path::LogicalPath,
    workspace_url::{
        FfiSpitiUrlParseResult, file_uri_to_path, parse_spiti_url,
        workspace_link_has_document_local_scheme, workspace_link_openable_uri,
    },
};
use uuid::Uuid;

/// A known synced or local workspace root on disk for canonical path-component matching.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct KnownWorkspaceRoot {
    pub canonical_root: PathBuf,
    /// Present for daemon-managed synced groups (`~/spiti/groups/<uuid>/markdown`).
    pub synced_group_id: Option<Uuid>,
}

/// Deterministic outcome of resolving `spiti open <target>`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ResolvedOpenTarget {
    /// Open a logical Spiti+ path inside a synced workspace.
    WorkspacePath {
        /// Concrete group UUID if already resolved from a known root; otherwise resolve via
        /// `selector` (or default group) on the daemon.
        group_id: Option<Uuid>,
        selector: Option<String>,
        logical_path: LogicalPath,
    },
    /// Open a local filesystem directory as a workspace (optionally focusing a file/draft path).
    LocalDirectory {
        canonical_dir: PathBuf,
        /// Optional relative path inside `canonical_dir` (e.g. `home.md` or `docs/draft.md`).
        relative_path: Option<String>,
        /// `true` when the target file does not yet exist on disk and should open as a draft buffer.
        create_if_missing: bool,
    },
    /// Open an arbitrary validated URI (`spiti://`, `https://`, plugin URIs, `mailto:`, etc.).
    Uri { uri: String },
}

pub struct OpenResolveInput<'a> {
    pub raw_target: &'a str,
    pub cwd: &'a Path,
    pub home_dir: Option<&'a Path>,
    /// Explicit CLI flag (`-w` / `--workspace` / `-g` / `--group`). Always forces logical resolution.
    pub explicit_workspace_flag: Option<&'a str>,
    /// Ambient environment selector (`SPITI_WORKSPACE` / `SPITI_GROUP`), used as default workspace
    /// for logical paths without hijacking local filesystem paths like `.` or `~/src`.
    pub env_workspace: Option<&'a str>,
    /// Known synced group markdown dirs and registered local workspace roots.
    pub known_roots: &'a [KnownWorkspaceRoot],
}

/// Deterministic resolver for `spiti open <target>`.
///
/// Precedence:
/// 1. Explicit URI (`file://`, `spiti://`, `http://`, `https://`, custom openable schemes).
/// 2. Explicit CLI workspace flag (`-w` / `-g`): always treat `<target>` as a logical Spiti+ path.
/// 3. Bare `"/"`: always treat as the logical root of the active/default workspace (never macOS `/`).
/// 4. Local filesystem path:
///    - Existing path on disk (excluding `/`): canonicalize and match against `known_roots`.
///    - Explicit local syntax (`.`, `..`, `~`, `./`, `../`, `~/`): require existing parent dir on disk.
/// 5. Otherwise: treat `<target>` as a logical Spiti+ path in the active/default workspace.
pub fn resolve_open_target(input: &OpenResolveInput<'_>) -> Result<ResolvedOpenTarget> {
    let raw = input.raw_target.trim();
    if raw.is_empty() {
        bail!("open target cannot be empty");
    }

    let explicit_flag = input
        .explicit_workspace_flag
        .map(str::trim)
        .filter(|s| !s.is_empty());

    // 0. URI targets (`file://` local URIs and arbitrary openable URIs).
    if let Some(file_path) = file_uri_to_path(raw) {
        if explicit_flag.is_some() {
            bail!("cannot combine -w/--workspace with a URI");
        }
        if file_path == Path::new("/") {
            bail!("refusing to open filesystem root `/` as a local workspace");
        }
        if let Ok(meta) = fs::metadata(&file_path) {
            let canonical = fs::canonicalize(&file_path)
                .with_context(|| format!("could not resolve local path {}", file_path.display()))?;
            if canonical == Path::new("/") {
                bail!("refusing to open filesystem root `/` as a local workspace");
            }
            return resolve_existing_canonical(&canonical, meta.is_dir(), input.known_roots);
        }
        return resolve_missing_local_candidate(&file_path, input.known_roots, raw);
    }

    let existing_opaque_local_file = !raw.contains("://")
        && expand_fs_candidate(raw, input.cwd, input.home_dir)
            .is_some_and(|candidate| fs::metadata(&candidate).is_ok());

    if !existing_opaque_local_file {
        match parse_spiti_url(raw.to_owned()) {
            FfiSpitiUrlParseResult::Valid { .. } => {
                if explicit_flag.is_some() {
                    bail!("cannot combine -w/--workspace with a URI");
                }
                return Ok(ResolvedOpenTarget::Uri {
                    uri: raw.to_owned(),
                });
            }
            FfiSpitiUrlParseResult::InvalidSpiti => {
                bail!("unsupported or invalid URI: {raw:?}");
            }
            FfiSpitiUrlParseResult::NotSpiti => {}
        }
        if let Some(uri) = workspace_link_openable_uri(raw.to_owned()) {
            if explicit_flag.is_some() {
                bail!("cannot combine -w/--workspace with a URI");
            }
            return Ok(ResolvedOpenTarget::Uri { uri });
        }
        if workspace_link_has_document_local_scheme(raw.to_owned()) {
            bail!("unsupported or invalid URI: {raw:?}");
        }
    }

    // 1. Explicit CLI workspace selector (-w / -g) always wins for logical paths.
    if let Some(flag) = explicit_flag {
        let logical_path =
            LogicalPath::parse(raw).with_context(|| format!("invalid Spiti+ path {raw:?}"))?;
        return Ok(ResolvedOpenTarget::WorkspacePath {
            group_id: None,
            selector: Some(flag.to_owned()),
            logical_path,
        });
    }

    // 2. Bare "/" always means logical workspace root (never open macOS filesystem root `/`).
    if raw == "/" {
        let logical_path = LogicalPath::parse("/")?;
        return Ok(ResolvedOpenTarget::WorkspacePath {
            group_id: None,
            selector: input
                .env_workspace
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(str::to_owned),
            logical_path,
        });
    }

    let explicit_local_syntax = is_explicit_local_syntax(raw);
    let fs_candidate = expand_fs_candidate(raw, input.cwd, input.home_dir);

    // 3. Target exists on local disk (excluding filesystem root `/`).
    if let Some(candidate) = fs_candidate.as_deref()
        && candidate != Path::new("/")
        && let Ok(meta) = fs::metadata(candidate)
    {
        let canonical = fs::canonicalize(candidate)
            .with_context(|| format!("could not resolve local path {}", candidate.display()))?;
        if canonical == Path::new("/") {
            bail!("refusing to open filesystem root `/` as a local workspace");
        }
        return resolve_existing_canonical(&canonical, meta.is_dir(), input.known_roots);
    }

    // 4a. Explicit local filesystem syntax (`./new.md`, `~/src/new.md`, `../foo`) that doesn't exist yet.
    if explicit_local_syntax {
        let candidate = fs_candidate
            .as_deref()
            .with_context(|| format!("could not resolve local path {raw:?}"))?;
        return resolve_missing_local_candidate(candidate, input.known_roots, raw);
    }

    // 4b. Active/default workspace logical path.
    let logical_path =
        LogicalPath::parse(raw).with_context(|| format!("invalid Spiti+ path {raw:?}"))?;
    Ok(ResolvedOpenTarget::WorkspacePath {
        group_id: None,
        selector: input
            .env_workspace
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_owned),
        logical_path,
    })
}

fn is_explicit_local_syntax(raw: &str) -> bool {
    raw == "."
        || raw == ".."
        || raw == "~"
        || raw.starts_with("./")
        || raw.starts_with("../")
        || raw.starts_with("~/")
}

fn expand_fs_candidate(raw: &str, cwd: &Path, home_dir: Option<&Path>) -> Option<PathBuf> {
    if raw == "~" {
        return home_dir.map(Path::to_path_buf);
    }
    if let Some(rest) = raw.strip_prefix("~/") {
        return home_dir.map(|home| home.join(rest));
    }
    let path = Path::new(raw);
    if path.is_absolute() {
        Some(path.to_path_buf())
    } else {
        Some(cwd.join(path))
    }
}

fn longest_matching_root<'a>(
    known_roots: &'a [KnownWorkspaceRoot],
    canonical: &Path,
) -> Option<(&'a KnownWorkspaceRoot, PathBuf)> {
    let mut best: Option<(&'a KnownWorkspaceRoot, usize, PathBuf)> = None;
    for root in known_roots {
        let Ok(rel) = canonical.strip_prefix(&root.canonical_root) else {
            continue;
        };
        let depth = root.canonical_root.components().count();
        let replace = match &best {
            None => true,
            Some((_, best_depth, _)) => depth > *best_depth,
        };
        if replace {
            best = Some((root, depth, rel.to_path_buf()));
        }
    }
    best.map(|(root, _, rel)| (root, rel))
}

fn relative_path_to_slash_string(rel: &Path) -> Option<String> {
    if rel.as_os_str().is_empty() {
        return None;
    }
    Some(
        rel.components()
            .map(|c| c.as_os_str().to_string_lossy().into_owned())
            .collect::<Vec<_>>()
            .join("/"),
    )
}

fn relative_path_to_logical(rel: &Path) -> Result<LogicalPath> {
    let Some(raw) = relative_path_to_slash_string(rel) else {
        return LogicalPath::parse("/");
    };
    let trimmed = raw
        .strip_suffix(".md")
        .or_else(|| raw.strip_suffix(".MD"))
        .unwrap_or(&raw);
    LogicalPath::parse(&format!("/{trimmed}"))
}

fn resolve_existing_canonical(
    canonical: &Path,
    is_dir: bool,
    known_roots: &[KnownWorkspaceRoot],
) -> Result<ResolvedOpenTarget> {
    if let Some((root, rel)) = longest_matching_root(known_roots, canonical) {
        if let Some(group_id) = root.synced_group_id {
            let logical_path = relative_path_to_logical(&rel)?;
            return Ok(ResolvedOpenTarget::WorkspacePath {
                group_id: Some(group_id),
                selector: None,
                logical_path,
            });
        }
        return Ok(ResolvedOpenTarget::LocalDirectory {
            canonical_dir: root.canonical_root.clone(),
            relative_path: relative_path_to_slash_string(&rel),
            create_if_missing: false,
        });
    }

    if is_dir {
        return Ok(ResolvedOpenTarget::LocalDirectory {
            canonical_dir: canonical.to_path_buf(),
            relative_path: None,
            create_if_missing: false,
        });
    }

    let parent = canonical.parent().context("file has no parent directory")?;
    let file_name = canonical
        .file_name()
        .and_then(|name| name.to_str())
        .context("file name is not valid UTF-8")?;
    if parent == Path::new("/") {
        bail!("refusing to open filesystem root `/` as a local workspace");
    }
    Ok(ResolvedOpenTarget::LocalDirectory {
        canonical_dir: parent.to_path_buf(),
        relative_path: Some(file_name.to_owned()),
        create_if_missing: false,
    })
}

fn resolve_missing_local_candidate(
    candidate: &Path,
    known_roots: &[KnownWorkspaceRoot],
    raw: &str,
) -> Result<ResolvedOpenTarget> {
    let parent = candidate
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .with_context(|| format!("parent directory does not exist for {raw:?}"))?;
    let file_name = candidate
        .file_name()
        .and_then(|name| name.to_str())
        .with_context(|| format!("invalid file name in {raw:?}"))?;
    if !parent.is_dir() {
        bail!("parent directory does not exist: {}", parent.display());
    }
    let canonical_parent = fs::canonicalize(parent)
        .with_context(|| format!("could not resolve parent directory {}", parent.display()))?;
    if canonical_parent == Path::new("/") {
        bail!("refusing to open filesystem root `/` as a local workspace");
    }

    if let Some((root, rel_parent)) = longest_matching_root(known_roots, &canonical_parent) {
        let rel_file = rel_parent.join(file_name);
        if let Some(group_id) = root.synced_group_id {
            let logical_path = relative_path_to_logical(&rel_file)?;
            return Ok(ResolvedOpenTarget::WorkspacePath {
                group_id: Some(group_id),
                selector: None,
                logical_path,
            });
        }
        return Ok(ResolvedOpenTarget::LocalDirectory {
            canonical_dir: root.canonical_root.clone(),
            relative_path: relative_path_to_slash_string(&rel_file),
            create_if_missing: true,
        });
    }

    Ok(ResolvedOpenTarget::LocalDirectory {
        canonical_dir: canonical_parent,
        relative_path: Some(file_name.to_owned()),
        create_if_missing: true,
    })
}

#[cfg(test)]
mod tests {
    use std::os::unix::fs::symlink;
    use tempfile::tempdir;

    use super::*;

    #[test]
    fn explicit_workspace_flag_always_resolves_as_logical_path() {
        let tmp = tempdir().unwrap();
        let dir = tmp.path().join("projects");
        fs::create_dir_all(&dir).unwrap();

        let resolved = resolve_open_target(&OpenResolveInput {
            raw_target: "/projects",
            cwd: tmp.path(),
            home_dir: Some(tmp.path()),
            explicit_workspace_flag: Some("personal"),
            env_workspace: None,
            known_roots: &[],
        })
        .unwrap();

        assert_eq!(
            resolved,
            ResolvedOpenTarget::WorkspacePath {
                group_id: None,
                selector: Some("personal".into()),
                logical_path: LogicalPath::parse("/projects").unwrap(),
            }
        );
    }

    #[test]
    fn bare_slash_always_resolves_to_logical_workspace_root_never_macos_root() {
        let tmp = tempdir().unwrap();
        let resolved = resolve_open_target(&OpenResolveInput {
            raw_target: "/",
            cwd: tmp.path(),
            home_dir: Some(tmp.path()),
            explicit_workspace_flag: None,
            env_workspace: Some("personal"),
            known_roots: &[],
        })
        .unwrap();

        assert_eq!(
            resolved,
            ResolvedOpenTarget::WorkspacePath {
                group_id: None,
                selector: Some("personal".into()),
                logical_path: LogicalPath::parse("/").unwrap(),
            }
        );
    }

    #[test]
    fn dot_and_tilde_open_local_directory_even_with_env_group() {
        let tmp = tempdir().unwrap();
        let home = tmp.path().join("home");
        let src = home.join("src");
        fs::create_dir_all(&src).unwrap();
        let canonical_src = fs::canonicalize(&src).unwrap();

        // `spiti open .` with SPITI_GROUP set
        let dot = resolve_open_target(&OpenResolveInput {
            raw_target: ".",
            cwd: &src,
            home_dir: Some(&home),
            explicit_workspace_flag: None,
            env_workspace: Some("personal"),
            known_roots: &[],
        })
        .unwrap();
        assert_eq!(
            dot,
            ResolvedOpenTarget::LocalDirectory {
                canonical_dir: canonical_src.clone(),
                relative_path: None,
                create_if_missing: false,
            }
        );

        // `spiti open ~/src`
        let tilde = resolve_open_target(&OpenResolveInput {
            raw_target: "~/src",
            cwd: tmp.path(),
            home_dir: Some(&home),
            explicit_workspace_flag: None,
            env_workspace: Some("personal"),
            known_roots: &[],
        })
        .unwrap();
        assert_eq!(tilde, dot);
    }

    #[test]
    fn existing_file_and_explicit_local_draft_resolve_cleanly() {
        let tmp = tempdir().unwrap();
        let work = tmp.path().join("work");
        fs::create_dir_all(&work).unwrap();
        fs::write(work.join("file-here.md"), "# Here\n").unwrap();
        let canonical_work = fs::canonicalize(&work).unwrap();

        let existing = resolve_open_target(&OpenResolveInput {
            raw_target: "file-here.md",
            cwd: &work,
            home_dir: Some(tmp.path()),
            explicit_workspace_flag: None,
            env_workspace: None,
            known_roots: &[],
        })
        .unwrap();
        assert_eq!(
            existing,
            ResolvedOpenTarget::LocalDirectory {
                canonical_dir: canonical_work.clone(),
                relative_path: Some("file-here.md".into()),
                create_if_missing: false,
            }
        );

        let draft = resolve_open_target(&OpenResolveInput {
            raw_target: "./new-draft.md",
            cwd: &work,
            home_dir: Some(tmp.path()),
            explicit_workspace_flag: None,
            env_workspace: None,
            known_roots: &[],
        })
        .unwrap();
        assert_eq!(
            draft,
            ResolvedOpenTarget::LocalDirectory {
                canonical_dir: canonical_work,
                relative_path: Some("new-draft.md".into()),
                create_if_missing: true,
            }
        );
    }

    #[test]
    fn non_existent_logical_path_resolves_to_default_workspace() {
        let tmp = tempdir().unwrap();
        let logical = resolve_open_target(&OpenResolveInput {
            raw_target: "/projects/spiti/non-existent",
            cwd: tmp.path(),
            home_dir: Some(tmp.path()),
            explicit_workspace_flag: None,
            env_workspace: Some("personal"),
            known_roots: &[],
        })
        .unwrap();
        assert_eq!(
            logical,
            ResolvedOpenTarget::WorkspacePath {
                group_id: None,
                selector: Some("personal".into()),
                logical_path: LogicalPath::parse("/projects/spiti/non-existent").unwrap(),
            }
        );
    }

    #[test]
    fn canonical_component_matching_handles_symlinks_nested_roots_and_sibling_prefixes() {
        let tmp = tempdir().unwrap();
        let group_root = tmp.path().join("spiti-groups/personal/markdown");
        let group_sub = group_root.join("projects/spiti");
        let sibling_root = tmp.path().join("spiti-groups/personal/markdown-extra");
        fs::create_dir_all(&group_sub).unwrap();
        fs::create_dir_all(&sibling_root).unwrap();
        fs::write(group_sub.join("note.md"), "# Note\n").unwrap();

        let link = tmp.path().join("personal-link");
        symlink(&group_root, &link).unwrap();

        let group_id = Uuid::new_v4();
        let known = vec![KnownWorkspaceRoot {
            canonical_root: fs::canonicalize(&group_root).unwrap(),
            synced_group_id: Some(group_id),
        }];

        // Via symlink inside synced group markdown dir -> resolves to synced WorkspacePath!
        let via_link = link.join("projects/spiti/note.md");
        let matched = resolve_open_target(&OpenResolveInput {
            raw_target: via_link.to_str().unwrap(),
            cwd: tmp.path(),
            home_dir: Some(tmp.path()),
            explicit_workspace_flag: None,
            env_workspace: None,
            known_roots: &known,
        })
        .unwrap();
        assert_eq!(
            matched,
            ResolvedOpenTarget::WorkspacePath {
                group_id: Some(group_id),
                selector: None,
                logical_path: LogicalPath::parse("/projects/spiti/note").unwrap(),
            }
        );

        // Sibling with shared string prefix does NOT match synced group!
        let sibling = resolve_open_target(&OpenResolveInput {
            raw_target: sibling_root.to_str().unwrap(),
            cwd: tmp.path(),
            home_dir: Some(tmp.path()),
            explicit_workspace_flag: None,
            env_workspace: None,
            known_roots: &known,
        })
        .unwrap();
        assert_eq!(
            sibling,
            ResolvedOpenTarget::LocalDirectory {
                canonical_dir: fs::canonicalize(&sibling_root).unwrap(),
                relative_path: None,
                create_if_missing: false,
            }
        );
    }

    #[test]
    fn uris_resolve_directly_and_reject_workspace_flag() {
        let tmp = tempdir().unwrap();
        for uri in [
            "spiti://personal/projects/spiti",
            "spiti://folder?path=/tmp/foo",
            "https://example.com/docs?q=1",
            "mosaico://channel/household",
            "mailto:a@b.com",
        ] {
            let resolved = resolve_open_target(&OpenResolveInput {
                raw_target: uri,
                cwd: tmp.path(),
                home_dir: Some(tmp.path()),
                explicit_workspace_flag: None,
                env_workspace: Some("personal"),
                known_roots: &[],
            })
            .unwrap();
            assert_eq!(
                resolved,
                ResolvedOpenTarget::Uri {
                    uri: uri.to_owned()
                }
            );

            let err = resolve_open_target(&OpenResolveInput {
                raw_target: uri,
                cwd: tmp.path(),
                home_dir: Some(tmp.path()),
                explicit_workspace_flag: Some("personal"),
                env_workspace: None,
                known_roots: &[],
            })
            .unwrap_err();
            assert!(
                err.to_string()
                    .contains("cannot combine -w/--workspace with a URI"),
                "unexpected error for {uri}: {err}"
            );
        }

        let bad_err = resolve_open_target(&OpenResolveInput {
            raw_target: "spiti://g-11111111222233334444555555555555/projects/spiti",
            cwd: tmp.path(),
            home_dir: Some(tmp.path()),
            explicit_workspace_flag: None,
            env_workspace: None,
            known_roots: &[],
        })
        .unwrap_err();
        assert!(
            bad_err.to_string().contains("unsupported or invalid URI"),
            "unexpected error for malformed spiti URI: {bad_err}"
        );
    }

    #[test]
    fn file_uris_resolve_through_local_filesystem_and_reject_root_and_workspace_flag() {
        let tmp = tempdir().unwrap();
        let work = tmp.path().join("work");
        fs::create_dir_all(&work).unwrap();
        let file = work.join("hello.md");
        fs::write(&file, "# Hello\n").unwrap();
        let canonical_work = fs::canonicalize(&work).unwrap();

        let dir_uri = format!("file://{}", work.display());
        let dir_resolved = resolve_open_target(&OpenResolveInput {
            raw_target: &dir_uri,
            cwd: tmp.path(),
            home_dir: Some(tmp.path()),
            explicit_workspace_flag: None,
            env_workspace: None,
            known_roots: &[],
        })
        .unwrap();
        assert_eq!(
            dir_resolved,
            ResolvedOpenTarget::LocalDirectory {
                canonical_dir: canonical_work.clone(),
                relative_path: None,
                create_if_missing: false,
            }
        );

        let file_uri = format!("file://{}", file.display());
        let file_resolved = resolve_open_target(&OpenResolveInput {
            raw_target: &file_uri,
            cwd: tmp.path(),
            home_dir: Some(tmp.path()),
            explicit_workspace_flag: None,
            env_workspace: None,
            known_roots: &[],
        })
        .unwrap();
        assert_eq!(
            file_resolved,
            ResolvedOpenTarget::LocalDirectory {
                canonical_dir: canonical_work.clone(),
                relative_path: Some("hello.md".into()),
                create_if_missing: false,
            }
        );

        let draft_uri = format!("file://{}", work.join("draft.md").display());
        let draft_resolved = resolve_open_target(&OpenResolveInput {
            raw_target: &draft_uri,
            cwd: tmp.path(),
            home_dir: Some(tmp.path()),
            explicit_workspace_flag: None,
            env_workspace: None,
            known_roots: &[],
        })
        .unwrap();
        assert_eq!(
            draft_resolved,
            ResolvedOpenTarget::LocalDirectory {
                canonical_dir: canonical_work,
                relative_path: Some("draft.md".into()),
                create_if_missing: true,
            }
        );

        let root_err = resolve_open_target(&OpenResolveInput {
            raw_target: "file:///",
            cwd: tmp.path(),
            home_dir: Some(tmp.path()),
            explicit_workspace_flag: None,
            env_workspace: None,
            known_roots: &[],
        })
        .unwrap_err();
        assert!(root_err.to_string().contains("filesystem root"));

        let flag_err = resolve_open_target(&OpenResolveInput {
            raw_target: &file_uri,
            cwd: tmp.path(),
            home_dir: Some(tmp.path()),
            explicit_workspace_flag: Some("personal"),
            env_workspace: None,
            known_roots: &[],
        })
        .unwrap_err();
        assert!(
            flag_err
                .to_string()
                .contains("cannot combine -w/--workspace with a URI")
        );
    }

    #[test]
    fn disallowed_uri_schemes_are_rejected_and_local_colon_files_win_when_present() {
        let tmp = tempdir().unwrap();
        for bad in [
            "javascript:alert(1)",
            "data:text/html,hi",
            "blob:https://example.com/1",
            "about:blank",
        ] {
            let err = resolve_open_target(&OpenResolveInput {
                raw_target: bad,
                cwd: tmp.path(),
                home_dir: Some(tmp.path()),
                explicit_workspace_flag: None,
                env_workspace: Some("personal"),
                known_roots: &[],
            })
            .unwrap_err();
            assert!(
                err.to_string().contains("unsupported or invalid URI"),
                "expected rejection for {bad}, got: {err}"
            );
        }

        // Local file containing a colon (`foo:bar` and `./foo:bar`) resolves as local file when present on disk.
        let colon_file = tmp.path().join("foo:bar");
        fs::write(&colon_file, "# Colon\n").unwrap();
        let canonical_tmp = fs::canonicalize(tmp.path()).unwrap();

        for raw in ["foo:bar", "./foo:bar"] {
            let resolved = resolve_open_target(&OpenResolveInput {
                raw_target: raw,
                cwd: tmp.path(),
                home_dir: Some(tmp.path()),
                explicit_workspace_flag: None,
                env_workspace: None,
                known_roots: &[],
            })
            .unwrap();
            assert_eq!(
                resolved,
                ResolvedOpenTarget::LocalDirectory {
                    canonical_dir: canonical_tmp.clone(),
                    relative_path: Some("foo:bar".into()),
                    create_if_missing: false,
                }
            );
        }
    }
}
